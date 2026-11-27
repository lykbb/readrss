import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// 从 NetNewsWire 订阅列表导入源，拉取真实文章，并用本地 SQLite 保存。
@MainActor
@Observable
final class AppState {
    var folders: [Folder] = []
    var feeds: [Feed] = []
    var articles: [Article] = []
    private(set) var visibleArticles: [Article] = []

    var selection: SidebarItem = .smart(.today)
    var selectedArticleID: Article.ID?
    var selectedVideoID: UUID?
    var videos: [VideoItem] = []
    private(set) var visibleVideos: [VideoItem] = []
    var searchText = ""
    var isRefreshing = false
    var isLibraryReady = false
    var refreshHint: String?
    var lastRefreshResult: RefreshResult?
    var lastFailures: [FeedFailure] = []

    private let store = LibraryStore.shared
    var expandedFolderIDs: Set<UUID> = []
    private var didStart = false
    private var hintToken = 0
    private var contentCache: [UUID: [ArticleBlock]] = [:]
    private var expandingArticleIDs: Set<UUID> = []
    var articleBodyNotice: String? = nil
    var articleBodyNoticeID: UUID? = nil
    private var feedsByID: [UUID: Feed] = [:]
    private var articlesByFeed: [UUID: [Article]] = [:]
    private var articleIndex: [UUID: Int] = [:]
    private var unreadByFeed: [UUID: Int] = [:]
    private var unreadByFolder: [UUID: Int] = [:]
    private var smartCounts: [SmartList: Int] = [:]
    private var feedsByFolder: [UUID: [Feed]] = [:]
    var ungroupedFeeds: [Feed] = []
    private var unsubscribedFeeds: [Feed] = []
    private var recentArticleIDs: [UUID] = []

    init() {
        loadExpandedFolders()
        reloadFromStore()
        if visibleArticles.isEmpty, !articles.isEmpty {
            selection = .smart(.all)
            rebuildVisible()
        }
        revealSelectedArticle()
        loadSelectedContent()
    }

    func startLibrary() {
        guard !didStart else { return }
        didStart = true
        Task { await bootstrap() }
    }

    func feed(for id: UUID) -> Feed? {
        feedsByID[id]
    }

    func folder(for id: UUID) -> Folder? {
        folders.first { $0.id == id }
    }

    var rootFolders: [Folder] {
        folders.filter { $0.parentID == nil }
    }

    func childFolders(of id: UUID) -> [Folder] {
        folders.filter { $0.parentID == id }
    }

    var selectedFeed: Feed? {
        if case .feed(let id) = selection { return feed(for: id) }
        return nil
    }

    var selectedFolder: Folder? {
        if case .folder(let id) = selection { return folder(for: id) }
        return nil
    }

    func descendantFolderIDs(of id: UUID) -> [UUID] {
        var result: [UUID] = []
        var queue = childFolders(of: id).map(\.id)
        var seen: Set<UUID> = []
        while let current = queue.first {
            queue.removeFirst()
            guard seen.insert(current).inserted else { continue }
            result.append(current)
            queue.append(contentsOf: childFolders(of: current).map(\.id))
        }
        return result
    }

    func feedIDs(inFolderTree id: UUID) -> [UUID] {
        ([id] + descendantFolderIDs(of: id)).flatMap { feeds(in: $0).map(\.id) }
    }

    func isFolder(_ id: UUID, descendantOf ancestor: UUID) -> Bool {
        descendantFolderIDs(of: ancestor).contains(id)
    }

    var currentTitle: String {
        switch selection {
        case .smart(.videos):
            "全部视频"
        case .smart(let list):
            list.title
        case .folder(let id):
            folder(for: id)?.name ?? "文件夹"
        case .feed(let id):
            feed(for: id)?.title ?? "订阅源"
        }
    }

    var selectedArticle: Article? {
        guard let selectedArticleID,
              let index = articleIndex[selectedArticleID] else { return nil }
        let article = articles[index]
        var result = article
        if result.blocks.isEmpty, let blocks = contentCache[result.id] {
            result.blocks = blocks
        }
        return result
    }

    func feeds(in folderID: UUID) -> [Feed] {
        feedsByFolder[folderID] ?? []
    }

    func count(for item: SidebarItem) -> Int {
        switch item {
        case .smart(let list):
            smartCounts[list] ?? 0
        case .folder(let folderID):
            feedIDs(inFolderTree: folderID).reduce(0) { $0 + (articlesByFeed[$1]?.count ?? 0) }
        case .feed(let feedID):
            articlesByFeed[feedID]?.count ?? 0
        }
    }

    func unreadCount(forFeed feedID: UUID) -> Int {
        unreadByFeed[feedID] ?? 0
    }

    func unreadCount(forFolder folderID: UUID) -> Int {
        unreadByFolder[folderID] ?? 0
    }

    func select(_ item: SidebarItem) {
        guard selection != item else { return }
        selection = item
        rebuildVisible()
        rebuildVisibleVideos()
        if case .smart(.videos) = item {
            if selectedVideoID == nil {
                selectedVideoID = visibleVideos.first?.id
            }
            return
        }
        if VideoStudyPreferences.shared.isFocusMode {
            VideoStudyPreferences.shared.setFocusMode(false)
        }
        VideoPlayerSession.shared.noteLeftVideoLibrary()
        revealSelectedArticle()
    }

    func revealSelectedArticle() {
        let list = visibleArticles
        if let selectedArticleID, list.contains(where: { $0.id == selectedArticleID }) {
            openArticle(selectedArticleID)
            return
        }
        selectedArticleID = list.first?.id
        openArticle(selectedArticleID)
    }

    func noteSelectionChanged() {
        openArticle(selectedArticleID)
    }

    /// 选中或打开一篇文章时立即标为已读：未读点消失，侧边栏计数更新，并写入本地库。
    private func openArticle(_ id: UUID?) {
        if let id { rememberOpenedArticle(id) }
        loadSelectedContent()
        prefetchNearbyArticleImages()
        guard let id, let index = articleIndex[id], articles[index].isUnread else { return }
        articles[index].isUnread = false
        if let visibleIndex = visibleArticles.firstIndex(where: { $0.id == id }) {
            visibleArticles[visibleIndex].isUnread = false
        }
        let feedID = articles[index].feedID
        unreadByFeed[feedID] = max(0, (unreadByFeed[feedID] ?? 1) - 1)
        if let folderID = feedsByID[feedID]?.folderID {
            unreadByFolder[folderID] = max(0, (unreadByFolder[folderID] ?? 1) - 1)
        }
        smartCounts[.unread] = max(0, (smartCounts[.unread] ?? 1) - 1)
        store.updateReadingState(id: id, isUnread: false)
    }

    func searchTextDidChange() {
        rebuildVisible()
        rebuildVisibleVideos()
        if case .smart(.videos) = selection { return }
        revealSelectedArticle()
    }

    func toggleSidebar() {
        NSApp.sendAction(NSSelectorFromString("toggleReaderSidebar:"), to: nil, from: nil)
    }

    func isFolderExpanded(_ id: UUID) -> Bool {
        expandedFolderIDs.contains(id)
    }

    func toggleFolderExpanded(_ id: UUID) {
        if expandedFolderIDs.contains(id) {
            expandedFolderIDs.remove(id)
        } else {
            expandedFolderIDs.insert(id)
        }
        persistExpandedFolders()
    }

    private func loadExpandedFolders() {
        let raw = UserDefaults.standard.stringArray(forKey: "expandedFolderIDs") ?? []
        expandedFolderIDs = Set(raw.compactMap(UUID.init(uuidString:)))
    }

    private func persistExpandedFolders() {
        UserDefaults.standard.set(expandedFolderIDs.map(\.uuidString), forKey: "expandedFolderIDs")
    }

    func toggleUnread(id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isUnread.toggle()
        store.updateReadingState(id: articles[index].id, isUnread: articles[index].isUnread)
        rebuildDerived()
    }

    func markUnread(_ unread: Bool, id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isUnread = unread
        store.updateReadingState(id: articles[index].id, isUnread: unread)
        rebuildDerived()
    }

    func toggleStar(id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isStarred.toggle()
        store.updateReadingState(id: articles[index].id, isStarred: articles[index].isStarred)
        rebuildDerived()
    }

    func toggleLater(id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isLater.toggle()
        store.updateReadingState(id: articles[index].id, isLater: articles[index].isLater)
        rebuildDerived()
    }

    func markAllVisibleRead() {
        let ids = visibleArticles.map(\.id)
        let idSet = Set(ids)
        for index in articles.indices where idSet.contains(articles[index].id) {
            articles[index].isUnread = false
        }
        store.markRead(ids: ids, unread: false)
        rebuildDerived()
    }

    func refreshFeedIcon(_ feed: Feed) {
        Task { await FeedIconStore.shared.refresh(feed: feed, articleURLs: articleURLs(for: feed.id), force: true) }
    }

    func prefetchFeedIcons() {
        FeedIconStore.shared.prefetch(feeds: feeds, articleURLs: articleURLMap())
    }

    /// 只预取正在看、刚看过、以及当前列表里即将看到的少量文章图片，绝不遍历整个库。
    func prefetchNearbyArticleImages() {
        var ordered: [(UUID, String)] = []
        func append(_ id: UUID, _ referer: String) {
            guard !ordered.contains(where: { $0.0 == id }) else { return }
            ordered.append((id, referer))
        }
        if let selected = selectedArticle {
            append(selected.id, selected.url)
        }
        for id in recentArticleIDs {
            if let index = articleIndex[id] {
                append(id, articles[index].url)
            }
        }
        for article in visibleArticles.prefix(ImageSession.nearbyListLimit) {
            append(article.id, article.url)
        }
        let batch = ordered
        Task.detached { [store] in
            var items: [(URL, String)] = []
            for (id, referer) in batch {
                items.append(contentsOf: store.imageResources(articleID: id, referer: referer))
            }
            await ImageFetcher.shared.prefetch(items)
        }
    }

    private func rememberOpenedArticle(_ id: UUID) {
        recentArticleIDs.removeAll { $0 == id }
        recentArticleIDs.insert(id, at: 0)
        if recentArticleIDs.count > 8 {
            recentArticleIDs = Array(recentArticleIDs.prefix(8))
        }
    }

    private func articleURLs(for feedID: UUID) -> [String] {
        articles.filter { $0.feedID == feedID }.prefix(20).map(\.url)
    }

    private func articleURLMap() -> [UUID: [String]] {
        var map: [UUID: [String]] = [:]
        for article in articles {
            if map[article.feedID, default: []].count < 20 {
                map[article.feedID, default: []].append(article.url)
            }
        }
        return map
    }

    func refresh(only feedIDs: [UUID]? = nil) {
        let selected: [Feed]
        if let feedIDs {
            let set = Set(feedIDs)
            selected = feeds.filter { set.contains($0.id) }
        } else {
            selected = feeds
        }
        let targets = selected.filter { LibraryImport.isNetworkFeed($0) }
        guard !targets.isEmpty else { return }
        Task { await refreshFeeds(targets) }
    }

    func cancelRefresh() {
        Task { await FeedRefreshService.shared.cancel() }
    }

    var canOpenOriginal: Bool {
        if case .smart(.videos) = selection {
            return selectedVideo.flatMap { URL(string: $0.canonicalURL) } != nil
        }
        guard let raw = selectedArticle?.url.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        return URL(string: raw) != nil
    }

    func openOriginal(id: UUID? = nil) {
        if case .smart(.videos) = selection {
            openVideoOriginal(id: id ?? selectedVideoID)
            return
        }
        let raw: String?
        if let id, let index = articleIndex[id] {
            raw = articles[index].url
        } else {
            raw = selectedArticle?.url
        }
        guard let raw, let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        NSWorkspace.shared.open(url)
    }

    var selectedVideo: VideoItem? {
        guard let selectedVideoID else { return nil }
        return videos.first { $0.id == selectedVideoID } ?? visibleVideos.first { $0.id == selectedVideoID }
    }

    func openVideoOriginal(id: UUID? = nil) {
        let target = id ?? selectedVideoID
        guard let target, let video = videos.first(where: { $0.id == target }),
              let url = URL(string: video.canonicalURL) else { return }
        NSWorkspace.shared.open(url)
    }

    private var lastPlaybackPersist: [UUID: (position: Double, at: Date)] = [:]

    func updateVideoPlayback(id: UUID, position: Double, duration: Double?, immediate: Bool = false) {
        guard let index = videos.firstIndex(where: { $0.id == id }) else { return }
        let now = Date()
        let previous = lastPlaybackPersist[id]
        let jumped = previous.map { abs($0.position - position) >= 1.5 } ?? true
        let due = previous.map { now.timeIntervalSince($0.at) >= 5 } ?? true
        let finished = duration.map { $0 > 1 && position >= $0 - 0.75 } ?? false
        guard immediate || jumped || due || finished else { return }
        lastPlaybackPersist[id] = (position, now)
        if position >= 0 {
            videos[index].playbackPosition = position
        }
        if let duration, duration > 0 {
            videos[index].durationSeconds = duration
        }
        videos[index].lastPlayedAt = now
        if let visible = visibleVideos.firstIndex(where: { $0.id == id }) {
            visibleVideos[visible].playbackPosition = videos[index].playbackPosition
            visibleVideos[visible].durationSeconds = videos[index].durationSeconds
            visibleVideos[visible].lastPlayedAt = videos[index].lastPlayedAt
        }
        VideoStore.shared.updatePlayback(id: id, position: position, duration: duration)
    }

    func presentNewFolder(parent: Folder? = nil) {
        let title = parent == nil ? "新建文件夹" : "新建子文件夹"
        let message = parent == nil ? "输入文件夹名称。" : "在「\(parent!.name)」中新建子文件夹。"
        guard let name = LibraryDialogs.promptName(title: title, message: message, confirm: "创建") else { return }
        do {
            let folder = try store.createFolder(name: name, parentID: parent?.id)
            if let parent {
                expandedFolderIDs.insert(parent.id)
                persistExpandedFolders()
            }
            reloadFromStore()
            select(.folder(folder.id))
        } catch {
            URLPrompt.inform(title: "无法创建文件夹", message: error.localizedDescription)
        }
    }

    func presentRenameFolder(_ folder: Folder) {
        guard let name = LibraryDialogs.promptName(
            title: "重命名文件夹",
            message: "输入新的文件夹名称。",
            confirm: "存储",
            initial: folder.name
        ) else { return }
        do {
            try store.renameFolder(id: folder.id, name: name)
            reloadFromStore()
        } catch {
            URLPrompt.inform(title: "无法重命名", message: error.localizedDescription)
        }
    }

    func presentDeleteFolder(_ folder: Folder) {
        let feedCount = feedIDs(inFolderTree: folder.id).count
        let childCount = childFolders(of: folder.id).count
        guard let choice = LibraryDialogs.confirmDeleteFolder(
            name: folder.name,
            feedCount: feedCount,
            childFolderCount: childCount
        ) else { return }
        do {
            try store.deleteFolder(
                id: folder.id,
                keepFeeds: choice == .keepFeeds,
                keepPersonalAssets: true
            )
            reloadFromStore()
            sanitizeSelection()
            showHint(choice == .keepFeeds ? "已删除文件夹，订阅源已保留" : "已删除文件夹及其中的订阅源")
        } catch {
            URLPrompt.inform(title: "无法删除文件夹", message: error.localizedDescription)
        }
    }

    func presentEditFeed(_ feed: Feed) {
        guard let edited = LibraryDialogs.editFeed(title: feed.title, feedURL: feed.feedURL) else { return }
        do {
            try store.updateFeed(id: feed.id, title: edited.title, feedURL: edited.feedURL)
            reloadFromStore()
            if edited.feedURL != feed.feedURL {
                refresh(only: [feed.id])
            }
            showHint("已更新「\(edited.title)」")
        } catch {
            URLPrompt.inform(title: "无法编辑订阅源", message: error.localizedDescription)
        }
    }

    func presentUnsubscribe(_ feed: Feed) {
        guard let keepAssets = LibraryDialogs.confirmUnsubscribe(feedTitle: feed.title) else { return }
        do {
            try store.unsubscribe(feedID: feed.id, keepPersonalAssets: keepAssets)
            reloadFromStore()
            sanitizeSelection()
            showHint(keepAssets ? "已取消订阅，已收藏和稍后阅读的文章已保留" : "已取消订阅并删除文章")
        } catch {
            URLPrompt.inform(title: "无法取消订阅", message: error.localizedDescription)
        }
    }

    func presentMoveFeed(_ feed: Feed, to folder: Folder?) {
        do {
            try store.moveFeeds([feed.id], toFolder: folder?.id, before: nil)
            if let folder {
                expandedFolderIDs.insert(folder.id)
                persistExpandedFolders()
            }
            reloadFromStore()
            if selection == .feed(feed.id) {
                // stay on the feed
            }
            showHint(folder == nil ? "已移出文件夹" : "已移到「\(folder!.name)」")
        } catch {
            URLPrompt.inform(title: "无法移动订阅源", message: error.localizedDescription)
        }
    }

    func markAllRead(inFeed feed: Feed) {
        let ids = articles.filter { $0.feedID == feed.id && $0.isUnread }.map(\.id)
        store.markRead(ids: ids, unread: false)
        reloadFromStore()
    }

    func markAllRead(inFolder folder: Folder) {
        let feedSet = Set(feedIDs(inFolderTree: folder.id))
        let ids = articles.filter { feedSet.contains($0.feedID) && $0.isUnread }.map(\.id)
        store.markRead(ids: ids, unread: false)
        reloadFromStore()
    }

    func copyFeedURL(_ feed: Feed) {
        guard !feed.feedURL.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(feed.feedURL, forType: .string)
        showHint("已复制 RSS 地址")
    }

    func handleSidebarDrop(_ payloads: [String], onto target: SidebarDropTarget) -> Bool {
        guard let raw = payloads.first else { return false }
        let parsed = SidebarDragPayload.parse(raw)
        do {
            if let feedID = parsed.feed {
                guard let moved = feed(for: feedID), !moved.unsubscribed else { return false }
                switch target {
                case .folder(let folderID):
                    try store.moveFeeds([feedID], toFolder: folderID, before: nil)
                    expandedFolderIDs.insert(folderID)
                    persistExpandedFolders()
                case .feed(let targetID):
                    guard let destination = feed(for: targetID), !destination.unsubscribed else { return false }
                    try store.moveFeeds([feedID], toFolder: destination.folderID, before: targetID)
                case .ungrouped:
                    try store.moveFeeds([feedID], toFolder: nil, before: nil)
                }
            } else if let folderID = parsed.folder {
                let newParent: UUID?
                switch target {
                case .folder(let destination):
                    guard destination != folderID, !isFolder(destination, descendantOf: folderID) else { return false }
                    newParent = destination
                    expandedFolderIDs.insert(destination)
                    persistExpandedFolders()
                case .ungrouped:
                    newParent = nil
                case .feed:
                    return false
                }
                try store.reparentFolder(id: folderID, parentID: newParent)
            } else {
                return false
            }
            reloadFromStore()
            return true
        } catch {
            URLPrompt.inform(title: "无法完成移动", message: error.localizedDescription)
            return false
        }
    }

    private func sanitizeSelection() {
        switch selection {
        case .feed(let id):
            if feeds.contains(where: { $0.id == id }) {
                revealSelectedArticle()
                return
            }
            if let folderID = feedsByID[id]?.folderID, folders.contains(where: { $0.id == folderID }) {
                select(.folder(folderID))
            } else {
                select(.smart(.all))
            }
        case .folder(let id):
            if folders.contains(where: { $0.id == id }) {
                revealSelectedArticle()
                return
            }
            select(.smart(.all))
        default:
            revealSelectedArticle()
        }
        if let selectedArticleID, articleIndex[selectedArticleID] == nil {
            self.selectedArticleID = visibleArticles.first?.id
        }
    }

    func presentImportLink() {
        guard let raw = URLPrompt.run(
            title: "导入链接",
            message: "请输入文章、YouTube 或哔哩哔哩链接。视频会进入「视频」分类，文章会尽量抽出正文。",
            confirm: "导入"
        ) else { return }
        Task { await importLink(from: raw) }
    }

    func importLink(from raw: String) async {
        if VideoLinkParser.isVideoURL(raw) || (raw.lowercased().contains("b23.tv")) {
            await importVideo(from: raw)
            return
        }
        await importArticle(from: raw)
    }

    func importVideo(from raw: String) async {
        showHint("正在导入视频…", persistent: true)
        do {
            let link = try await VideoLinkParser.parseResolving(raw)
            let metadata = await VideoMetadataService.fetch(for: link)
            let result = try VideoStore.shared.upsert(link: link, metadata: metadata)
            reloadVideos()
            select(.smart(.videos))
            selectedVideoID = result.item.id
            showHint(result.isNew ? "视频已导入，可在线播放" : "这个视频已经导入过了")
        } catch {
            showHint("导入视频失败")
            URLPrompt.inform(title: "无法导入视频", message: error.localizedDescription)
        }
    }

    func presentAddSubscription() {
        guard let raw = URLPrompt.run(
            title: "添加订阅源",
            message: "请输入 RSS、Atom 或 JSON Feed 地址。若粘贴的是网站首页，会尝试自动发现订阅源。",
            confirm: "添加"
        ) else { return }
        Task { await addSubscription(from: raw) }
    }

    func presentImportOPML() {
        let panel = NSOpenPanel()
        panel.message = "选择要导入的 OPML 文件"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.xml]
        if let opml = UTType(filenameExtension: "opml") {
            types.insert(opml, at: 0)
        }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let document = try OPMLParser.parse(data: data)
            try store.importDocument(document)
            reloadFromStore()
            showHint("已导入 OPML")
        } catch {
            URLPrompt.inform(title: "无法导入 OPML", message: error.localizedDescription)
        }
    }

    func presentImportArticle() {
        guard let raw = URLPrompt.run(
            title: "导入文章链接",
            message: "请输入网页地址。阅读器会尽量抽出标题和正文，并保存原文链接。",
            confirm: "导入"
        ) else { return }
        Task { await importLink(from: raw) }
    }

    func addSubscription(from raw: String) async {
        showHint("正在添加订阅源…", persistent: true)
        do {
            let result = try await LibraryImport.addSubscription(from: raw, store: store)
            reloadFromStore()
            select(.feed(result.feed.id))
            if result.isNew {
                showHint("已添加「\(result.feed.title)」，正在刷新…", persistent: true)
                await refreshFeeds([result.feed])
            } else {
                showHint("已订阅「\(result.feed.title)」")
            }
        } catch {
            showHint("添加订阅源失败")
            URLPrompt.inform(title: "无法添加订阅源", message: error.localizedDescription)
        }
    }

    func importArticle(from raw: String) async {
        showHint("正在导入文章…", persistent: true)
        do {
            let result = try await LibraryImport.importArticle(from: raw, store: store)
            reloadFromStore()
            select(.feed(result.feedID))
            selectedArticleID = result.articleID
            noteSelectionChanged()
            showHint(result.isNew ? "文章已导入" : "这篇文章已经导入过了")
        } catch {
            showHint("导入文章失败")
            URLPrompt.inform(title: "无法导入文章", message: error.localizedDescription)
        }
    }

    func writeRefreshReport(to url: URL) {
        let snapshot = lastRefreshResult
        let payload: [String: Any] = [
            "folderCount": folders.count,
            "feedCount": feeds.count,
            "articleCount": articles.count,
            "fetchedFeeds": snapshot?.fetchedFeeds ?? 0,
            "failedFeeds": snapshot?.failedFeeds ?? 0,
            "newArticles": snapshot?.newArticles ?? 0,
            "failures": lastFailures.map { failure in
                [
                    "title": failure.title,
                    "url": failure.url,
                    "reason": failure.reason
                ]
            }
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
        }
    }

    private func importDebugLinksIfRequested() async {
        let args = CommandLine.arguments
        var links: [String] = []
        var index = 0
        while index < args.count {
            if args[index] == "--import-link", args.indices.contains(index + 1) {
                links.append(args[index + 1])
                index += 2
                continue
            }
            index += 1
        }
        for link in links {
            await importLink(from: link)
        }
    }

    private func bootstrap() async {
        do {
            var needsRefresh = false
            if !store.hasFeeds, let document = try OPMLParser.parseBundledNetNewsWire() {
                refreshHint = "正在导入订阅列表…"
                try store.importDocument(document)
                needsRefresh = true
            }
            reloadFromStore()
            isLibraryReady = true
            await importDebugLinksIfRequested()
            if visibleArticles.isEmpty, !articles.isEmpty {
                selection = .smart(.all)
                rebuildVisible()
            }
            revealSelectedArticle()
            if feeds.isEmpty {
                refreshHint = "订阅列表是空的"
                return
            }
            if needsRefresh || articles.isEmpty {
                await refreshFeeds(feeds)
            }
            prefetchFeedIcons()
        } catch {
            isLibraryReady = true
            showHint(error.localizedDescription, persistent: true)
        }
    }

    private func refreshFeeds(_ targets: [Feed]) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        refreshHint = "正在刷新订阅源…"
        let result = await FeedRefreshService.shared.refresh(feeds: targets, store: store) { [weak self] hint in
            Task { @MainActor in
                self?.refreshHint = hint
            }
        }
        reloadFromStore()
        lastRefreshResult = result
        lastFailures = result.failures
        if case .smart(.today) = selection, visibleArticles.isEmpty {
            selection = .smart(.all)
            rebuildVisible()
        }
        revealSelectedArticle()
        isRefreshing = false

        if result.failedFeeds == 0 {
            showHint("已更新 \(result.fetchedFeeds) 个订阅源，新增 \(result.newArticles) 篇")
        } else {
            showHint("成功 \(result.fetchedFeeds) 个，失败 \(result.failedFeeds) 个，新增 \(result.newArticles) 篇")
        }
        prefetchFeedIcons()
        prefetchNearbyArticleImages()
    }

    private func reloadFromStore() {
        let selected = selectedArticleID
        let snapshot = store.loadSnapshot()
        folders = snapshot.folders
        unsubscribedFeeds = snapshot.feeds.filter(\.unsubscribed)
        feeds = snapshot.feeds.filter { !$0.unsubscribed }
        articles = snapshot.articles
        contentCache.removeAll(keepingCapacity: true)
        selectedArticleID = selected
        reloadVideos()
        rebuildDerived()
    }

    private func rebuildDerived() {
        var byID: [UUID: Feed] = [:]
        byID.reserveCapacity(feeds.count)
        var byFolder: [UUID: [Feed]] = [:]
        var ungrouped: [Feed] = []
        for feed in feeds {
            byID[feed.id] = feed
            if let folderID = feed.folderID, folders.contains(where: { $0.id == folderID }) {
                byFolder[folderID, default: []].append(feed)
            } else {
                ungrouped.append(feed)
            }
        }
        for feed in unsubscribedFeeds {
            byID[feed.id] = feed
        }
        for key in byFolder.keys {
            byFolder[key]?.sort { lhs, rhs in
                if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
        ungrouped.sort { lhs, rhs in
            if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        feedsByID = byID
        feedsByFolder = byFolder
        ungroupedFeeds = ungrouped

        var byFeed: [UUID: [Article]] = [:]
        var indexMap: [UUID: Int] = [:]
        var unreadFeed: [UUID: Int] = [:]
        var unread = 0
        var starred = 0
        var later = 0
        var today = 0
        let calendar = Calendar.current
        indexMap.reserveCapacity(articles.count)
        for (offset, article) in articles.enumerated() {
            indexMap[article.id] = offset
            byFeed[article.feedID, default: []].append(article)
            if article.isUnread {
                unread += 1
                unreadFeed[article.feedID, default: 0] += 1
            }
            if article.isStarred { starred += 1 }
            if article.isLater { later += 1 }
            if calendar.isDateInToday(article.publishedAt) { today += 1 }
        }
        articlesByFeed = byFeed
        articleIndex = indexMap
        unreadByFeed = unreadFeed
        var unreadFolder: [UUID: Int] = [:]
        for feed in feeds {
            if let folderID = feed.folderID {
                unreadFolder[folderID, default: 0] += unreadFeed[feed.id, default: 0]
            }
        }
        let childrenByParent = Dictionary(grouping: folders, by: { $0.parentID })
        var remaining = Set(folders.map(\.id))
        while !remaining.isEmpty {
            guard let leaf = remaining.first(where: { id in
                let kids = childrenByParent[id] ?? []
                return kids.allSatisfy { !remaining.contains($0.id) }
            }) else { break }
            remaining.remove(leaf)
            if let parentID = folder(for: leaf)?.parentID {
                unreadFolder[parentID, default: 0] += unreadFolder[leaf] ?? 0
            }
        }
        unreadByFolder = unreadFolder
        smartCounts = [
            .all: articles.count,
            .today: today,
            .unread: unread,
            .starred: starred,
            .later: later,
            .videos: videos.count,
            .notes: 0
        ]
        rebuildVisible()
    }

    private func rebuildVisible() {
        visibleArticles = Self.filtered(
            articles: articles,
            articlesByFeed: articlesByFeed,
            feedsByFolder: feedsByFolder,
            folders: folders,
            selection: selection,
            searchText: searchText
        )
        rebuildVisibleVideos()
        prefetchNearbyArticleImages()
    }

    private func reloadVideos() {
        videos = VideoStore.shared.loadAll()
        rebuildVisibleVideos()
        if selectedVideoID == nil {
            selectedVideoID = videos.first?.id
        }
        smartCounts[.videos] = videos.count
    }

    private func rebuildVisibleVideos() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            visibleVideos = videos
        } else {
            visibleVideos = videos.filter {
                $0.title.localizedCaseInsensitiveContains(query)
                    || $0.author.localizedCaseInsensitiveContains(query)
                    || $0.sourceLabel.localizedCaseInsensitiveContains(query)
            }
        }
    }

    private func loadSelectedContent() {
        guard let id = selectedArticleID else { return }
        if articleBodyNoticeID != id {
            articleBodyNotice = nil
            articleBodyNoticeID = nil
        }
        if contentCache[id] != nil {
            expandFromOriginalIfNeeded(id)
            return
        }
        if let index = articleIndex[id], !articles[index].blocks.isEmpty {
            contentCache[id] = articles[index].blocks
            expandFromOriginalIfNeeded(id)
            return
        }
        Task.detached { [store] in
            let record = store.loadBody(articleID: id)
            await MainActor.run {
                self.applyLoadedBody(id, record)
                self.prefetchNearbyArticleImages()
                self.expandFromOriginalIfNeeded(id)
            }
        }
    }

    private func applyLoadedBody(_ id: UUID, _ record: ArticleBodyRecord) {
        contentCache[id] = record.blocks
        if let index = articleIndex[id] {
            articles[index].blocks = record.blocks
            articles[index].bodyStatus = record.status
        }
        if let visible = visibleArticles.firstIndex(where: { $0.id == id }) {
            visibleArticles[visible].bodyStatus = record.status
        }
    }

    private func expandFromOriginalIfNeeded(_ id: UUID) {
        guard let index = articleIndex[id] else { return }
        let article = articles[index]
        let status = article.bodyStatus
        let looksShort = article.blocks.count <= 2 && HTMLContent.looksTruncated(
            HTMLContent.plainText(from: article.blocks).isEmpty ? article.excerpt : HTMLContent.plainText(from: article.blocks)
        )
        guard status == .summary || (status == .unknown && looksShort) else { return }
        let raw = article.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty,
              let url = URL(string: raw), url.scheme == "http" || url.scheme == "https" else { return }
        guard expandingArticleIDs.insert(id).inserted else { return }
        articleBodyNoticeID = id
        articleBodyNotice = "这篇目前只有摘要，正在获取完整正文…"
        Task { @MainActor in
            defer { expandingArticleIDs.remove(id) }
            do {
                let fetched = try await LibraryImport.fetch(url)
                let html = String(data: fetched.data, encoding: .utf8)
                    ?? String(data: fetched.data, encoding: .isoLatin1)
                    ?? String(decoding: fetched.data, as: UTF8.self)
                let page = WebPageExtractor.extract(html: html, url: fetched.finalURL)
                let existing = store.loadBody(articleID: id)
                let baseline = existing.html ?? HTMLContent.plainText(from: existing.blocks)
                if HTMLContent.isRicher(page.contentHTML, than: baseline) {
                    try store.saveExpandedBody(articleID: id, html: page.contentHTML, baseURL: fetched.finalURL, status: .complete)
                    let record = store.loadBody(articleID: id)
                    applyLoadedBody(id, record)
                    if selectedArticleID == id {
                        articleBodyNoticeID = id
                        articleBodyNotice = "已获取完整正文。"
                    }
                } else {
                    store.markBodyStatus(articleID: id, status: .failed)
                    if let index = articleIndex[id] { articles[index].bodyStatus = .failed }
                    if selectedArticleID == id {
                        articleBodyNoticeID = id
                        articleBodyNotice = "未能提取完整正文。可以点击标题在当前阅读栏查看原网页。"
                    }
                }
            } catch {
                if selectedArticleID == id {
                    articleBodyNoticeID = id
                    articleBodyNotice = "未能提取完整正文。可以点击标题在当前阅读栏查看原网页。"
                }
            }
        }
    }

    private func showHint(_ text: String, persistent: Bool = false) {
        hintToken += 1
        let token = hintToken
        refreshHint = text
        guard !persistent else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            if hintToken == token {
                refreshHint = nil
            }
        }
    }

    private func index(for id: UUID?) -> Int? {
        let target = id ?? selectedArticleID
        guard let target else { return nil }
        return articleIndex[target]
    }

    private static func folderTreeIDs(_ id: UUID, folders: [Folder]) -> [UUID] {
        let children = Dictionary(grouping: folders, by: { $0.parentID })
        var result = [id]
        var queue = children[id]?.map(\.id) ?? []
        var seen: Set<UUID> = [id]
        while let current = queue.first {
            queue.removeFirst()
            guard seen.insert(current).inserted else { continue }
            result.append(current)
            queue.append(contentsOf: children[current]?.map(\.id) ?? [])
        }
        return result
    }

    private static func filtered(
        articles: [Article],
        articlesByFeed: [UUID: [Article]],
        feedsByFolder: [UUID: [Feed]],
        folders: [Folder],
        selection: SidebarItem,
        searchText: String
    ) -> [Article] {
        let calendar = Calendar.current
        var result: [Article]
        switch selection {
        case .smart(.all):
            result = articles
        case .smart(.today):
            result = articles.filter { calendar.isDateInToday($0.publishedAt) }
        case .smart(.unread):
            result = articles.filter(\.isUnread)
        case .smart(.starred):
            result = articles.filter(\.isStarred)
        case .smart(.later):
            result = articles.filter(\.isLater)
        case .smart(.videos), .smart(.notes):
            result = []
        case .folder(let folderID):
            let treeIDs = folderTreeIDs(folderID, folders: folders)
            let feeds = treeIDs.flatMap { feedsByFolder[$0] ?? [] }
            result = feeds.flatMap { articlesByFeed[$0.id] ?? [] }
            result.sort { $0.publishedAt > $1.publishedAt }
        case .feed(let feedID):
            result = articlesByFeed[feedID] ?? []
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter { $0.searchableText.localizedCaseInsensitiveContains(query) }
        }
        if case .folder = selection, query.isEmpty {
            return result
        }
        if case .feed = selection, query.isEmpty {
            return result
        }
        if case .smart(.all) = selection, query.isEmpty {
            // 入库时已按时间倒序
            return result
        }
        if case .smart(.notes) = selection {
            return result
        }
        return result.sorted { $0.publishedAt > $1.publishedAt }
    }
}
