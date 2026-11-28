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
    var calendarDay = Calendar.current.startOfDay(for: Date())
    var listStabilityToken: UInt64 = 0
    private var refreshTask: Task<Void, Never>?
    private var pendingRefreshIDs: Set<UUID>?
    private var pendingRefreshRespectBackoff = true
    private var pendingRefreshContinuations: [CheckedContinuation<Void, Never>] = []

    private let store = LibraryStore.shared
    var expandedFolderIDs: Set<UUID> = []
    private var didStart = false
    private var hintToken = 0
    private var contentCache: [UUID: [ArticleBlock]] = [:]
    private var bodyStatuses: [UUID: ArticleBodyStatus] = [:]
    private var bodySources: [UUID: ArticleContentSource] = [:]
    private var bodyLoadGeneration: UInt64 = 0
    private var prefetchGeneration: UInt64 = 0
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
        Task { _ = await refreshVideoMetadataFromSource() }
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
    private var handledSelectionID: UUID?
    private func openArticle(_ id: UUID?) {
        if handledSelectionID == id {
            // 避免列表与 onChange 重复打开；若正文已被清掉（刷新或测试清缓存），仍要重新加载。
            if id == nil { return }
            if contentCache[id!] != nil { return }
            if let index = articleIndex[id!], !articles[index].blocks.isEmpty { return }
        }
        handledSelectionID = id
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
        // 已读位先改内存并刷新列表，资料库写入放到后台，避免等上一篇的解析/预取占着队列时卡住主线程。
        Task.detached { [store] in
            store.updateReadingState(id: id, isUnread: false)
        }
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
        prefetchGeneration += 1
        let generation = prefetchGeneration
        var ordered: [(UUID, String)] = []
        func append(_ id: UUID, _ referer: String) {
            guard !ordered.contains(where: { $0.0 == id }) else { return }
            ordered.append((id, referer))
        }
        if let selectedID = selectedArticleID, let index = articleIndex[selectedID] {
            append(selectedID, articles[index].url)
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
        Task.detached(priority: .utility) { [store] in
            var items: [(URL, String)] = []
            for (id, referer) in batch {
                if Task.isCancelled { return }
                let stillCurrent = await MainActor.run { generation == self.prefetchGeneration }
                guard stillCurrent else { return }
                items.append(contentsOf: store.imageResources(articleID: id, referer: referer))
            }
            let stillCurrent = await MainActor.run { generation == self.prefetchGeneration }
            guard stillCurrent else { return }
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

    func refresh(only feedIDs: [UUID]? = nil, reason: RefreshTrigger = .manual) {
        let selected: [Feed]
        if let feedIDs {
            let set = Set(feedIDs)
            selected = feeds.filter { set.contains($0.id) }
        } else {
            selected = feeds
        }
        let targets = selected.filter { LibraryImport.isNetworkFeed($0) }
        guard !targets.isEmpty else { return }
        enqueueRefresh(targets, respectBackoff: reason == .automatic)
    }

    func refreshAndWait(only feedIDs: [UUID]? = nil, reason: RefreshTrigger) async {
        refresh(only: feedIDs, reason: reason)
        if refreshTask == nil, pendingRefreshIDs == nil { return }
        await withCheckedContinuation { continuation in
            pendingRefreshContinuations.append(continuation)
            if refreshTask == nil {
                startRefreshLoopIfNeeded()
            }
        }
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
        if let duration, duration.isFinite, duration > 0 {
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

    /// 用平台来源重新核实时长等元数据。不硬编码数值，也不改写播放进度。
    @discardableResult
    func refreshVideoMetadataFromSource() async -> [VideoMetadataRepair] {
        let items = videos
        var repairs: [VideoMetadataRepair] = []
        var changedIDs: Set<UUID> = []
        for item in items {
            let link = VideoLinkParser.parse(item.canonicalURL) ?? VideoLinkParser.parse(item.originalURL)
            guard let link else {
                repairs.append(
                    VideoMetadataRepair(
                        videoID: item.videoID,
                        platform: item.platform.rawValue,
                        title: item.title,
                        previousDuration: item.durationSeconds,
                        sourceDuration: nil,
                        didUpdateDuration: false,
                        didUpdateTitle: false
                    )
                )
                continue
            }
            let metadata = await VideoMetadataService.fetch(for: link)
            var updated = item
            var didDuration = false
            var didTitle = false
            if let duration = metadata.durationSeconds, duration.isFinite, duration > 0 {
                let differs = item.durationSeconds.map { abs($0 - duration) >= 1 } ?? true
                if differs {
                    updated.durationSeconds = duration
                    didDuration = true
                }
            }
            let placeholders: Set<String> = ["YouTube 视频", "哔哩哔哩视频"]
            if placeholders.contains(item.title), !metadata.title.isEmpty, metadata.title != item.title {
                updated.title = metadata.title
                didTitle = true
            }
            if item.author.isEmpty, !metadata.author.isEmpty {
                updated.author = metadata.author
            }
            if item.thumbnailURL.isEmpty, !metadata.thumbnailURL.isEmpty {
                updated.thumbnailURL = metadata.thumbnailURL
            }
            if didDuration || didTitle || updated.author != item.author || updated.thumbnailURL != item.thumbnailURL {
                updated.updatedAt = Date()
                try? VideoStore.shared.replaceMetadata(updated)
                changedIDs.insert(item.id)
            }
            repairs.append(
                VideoMetadataRepair(
                    videoID: item.videoID,
                    platform: item.platform.rawValue,
                    title: didTitle ? updated.title : item.title,
                    previousDuration: item.durationSeconds,
                    sourceDuration: metadata.durationSeconds,
                    didUpdateDuration: didDuration,
                    didUpdateTitle: didTitle
                )
            )
        }
        if !changedIDs.isEmpty {
            reloadVideos()
        }
        return repairs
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
            showHint("已导入 OPML，正在刷新…")
            refresh()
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
                await refreshAndWait(only: [result.feed.id], reason: .manual)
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
            if CommandLine.arguments.contains("--exercise-article-switch") {
                await ArticleSwitchExercise.run(appState: self)
                return
            }
            if CommandLine.arguments.contains("--exercise-content-pipeline") {
                await ContentPipelineExercise.run(appState: self)
                return
            }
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
            prefetchFeedIcons()
            FeedRefreshScheduler.shared.start(appState: self)
            if needsRefresh || articles.isEmpty {
                await refreshAndWait(reason: .automatic)
            }
        } catch {
            isLibraryReady = true
            showHint(error.localizedDescription, persistent: true)
        }
    }

    private func enqueueRefresh(_ targets: [Feed], respectBackoff: Bool) {
        if pendingRefreshIDs == nil {
            pendingRefreshIDs = Set(targets.map(\.id))
        } else {
            pendingRefreshIDs?.formUnion(targets.map(\.id))
        }
        if !respectBackoff {
            pendingRefreshRespectBackoff = false
        }
        startRefreshLoopIfNeeded()
    }

    private func startRefreshLoopIfNeeded() {
        guard refreshTask == nil else { return }
        refreshTask = Task { @MainActor [weak self] in
            await self?.runPendingRefreshes()
        }
    }

    private func runPendingRefreshes() async {
        while let targets = takePendingRefreshTargets() {
            await refreshFeeds(targets, respectBackoff: pendingRefreshRespectBackoff)
            pendingRefreshRespectBackoff = true
        }
        refreshTask = nil
        let waiters = pendingRefreshContinuations
        pendingRefreshContinuations = []
        waiters.forEach { $0.resume() }
    }

    private func takePendingRefreshTargets() -> [Feed]? {
        guard let ids = pendingRefreshIDs, !ids.isEmpty else {
            pendingRefreshIDs = nil
            return nil
        }
        pendingRefreshIDs = nil
        let targets = feeds.filter { ids.contains($0.id) && LibraryImport.isNetworkFeed($0) }
        return targets.isEmpty ? nil : targets
    }

    private func refreshFeeds(_ targets: [Feed], respectBackoff: Bool) async {
        isRefreshing = true
        refreshHint = "正在刷新订阅源…"
        let result = await FeedRefreshService.shared.refresh(
            feeds: targets,
            store: store,
            respectBackoff: respectBackoff
        ) { [weak self] hint in
            Task { @MainActor in
                self?.refreshHint = hint
            }
        }
        applyRefreshResult(result)
        isRefreshing = false

        let automatic = respectBackoff
        if !automatic || result.newArticles > 0 || result.failedFeeds > 0 {
            if result.failedFeeds == 0 {
                showHint("已更新 \(result.fetchedFeeds) 个订阅源，新增 \(result.newArticles) 篇")
            } else {
                showHint("成功 \(result.fetchedFeeds) 个，失败 \(result.failedFeeds) 个，新增 \(result.newArticles) 篇")
            }
        } else {
            refreshHint = nil
        }
        prefetchFeedIcons()
    }

    private func applyRefreshResult(_ result: RefreshResult) {
        lastRefreshResult = result
        lastFailures = result.failures
        RefreshPreferences.shared.record(result: result)
        applyFeedUpdates(result.updatedFeeds)
        let newIDs = result.newArticleIDs.filter { articleIndex[$0] == nil }
        if !newIDs.isEmpty {
            insertArticles(store.loadArticles(ids: newIDs))
        }
        if case .smart(.today) = selection, visibleArticles.isEmpty, !articles.isEmpty {
            selection = .smart(.all)
            rebuildVisible()
        }
    }

    private func applyFeedUpdates(_ updates: [FeedRefreshUpdate]) {
        guard !updates.isEmpty else { return }
        var byID = Dictionary(uniqueKeysWithValues: updates.map { ($0.feedID, $0) })
        for index in feeds.indices {
            guard let update = byID[feeds[index].id] else { continue }
            feeds[index].siteURL = update.siteURL?.isEmpty == false ? update.siteURL! : feeds[index].siteURL
            feeds[index].lastRefreshedAt = update.lastRefreshedAt
            feeds[index].lastError = update.lastError
            feeds[index].etag = update.etag
            feeds[index].lastModified = update.lastModified
            feeds[index].refreshFailures = update.refreshFailures
            feeds[index].refreshFailedAt = update.refreshFailedAt
            feedsByID[feeds[index].id] = feeds[index]
        }
    }

    private func insertArticles(_ incoming: [Article]) {
        let fresh = incoming.filter { articleIndex[$0.id] == nil }
        guard !fresh.isEmpty else { return }
        let calendar = Calendar.current
        var insertedVisible = false
        for article in fresh {
            let index = Self.insertionIndex(for: article, in: articles)
            articles.insert(article, at: index)
            let feedIndex = Self.insertionIndex(for: article, in: articlesByFeed[article.feedID] ?? [])
            articlesByFeed[article.feedID, default: []].insert(article, at: feedIndex)
            if article.isUnread {
                unreadByFeed[article.feedID, default: 0] += 1
                addUnread(1, toFolderOfFeed: article.feedID)
                smartCounts[.unread, default: 0] += 1
            }
            if article.isStarred { smartCounts[.starred, default: 0] += 1 }
            if article.isLater { smartCounts[.later, default: 0] += 1 }
            if calendar.isDateInToday(article.publishedAt) { smartCounts[.today, default: 0] += 1 }
            if Self.matchesVisibleFilter(
                article,
                selection: selection,
                searchText: searchText,
                articlesByFeed: articlesByFeed,
                feedsByFolder: feedsByFolder,
                folders: folders
            ) {
                let visibleIndex = Self.insertionIndex(for: article, in: visibleArticles)
                visibleArticles.insert(article, at: visibleIndex)
                insertedVisible = true
            }
        }
        smartCounts[.all] = articles.count
        rebuildArticleIndex()
        if insertedVisible {
            listStabilityToken &+= 1
        }
    }

    private func rebuildArticleIndex() {
        var indexMap: [UUID: Int] = [:]
        indexMap.reserveCapacity(articles.count)
        for (offset, article) in articles.enumerated() {
            indexMap[article.id] = offset
        }
        articleIndex = indexMap
    }

    private func addUnread(_ delta: Int, toFolderOfFeed feedID: UUID) {
        guard delta != 0, var folderID = feedsByID[feedID]?.folderID else { return }
        var seen: Set<UUID> = []
        while seen.insert(folderID).inserted {
            unreadByFolder[folderID, default: 0] = max(0, (unreadByFolder[folderID] ?? 0) + delta)
            guard let parent = folder(for: folderID)?.parentID else { break }
            folderID = parent
        }
    }

    private static func insertionIndex(for article: Article, in list: [Article]) -> Int {
        list.firstIndex { item in
            if article.publishedAt != item.publishedAt {
                return article.publishedAt > item.publishedAt
            }
            return true
        } ?? list.count
    }

    private static func matchesVisibleFilter(
        _ article: Article,
        selection: SidebarItem,
        searchText: String,
        articlesByFeed: [UUID: [Article]],
        feedsByFolder: [UUID: [Feed]],
        folders: [Folder]
    ) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty, !article.searchableText.localizedCaseInsensitiveContains(query) {
            return false
        }
        switch selection {
        case .smart(.all):
            return true
        case .smart(.today):
            return Calendar.current.isDateInToday(article.publishedAt)
        case .smart(.unread):
            return article.isUnread
        case .smart(.starred):
            return article.isStarred
        case .smart(.later):
            return article.isLater
        case .smart(.videos), .smart(.notes):
            return false
        case .folder(let folderID):
            let tree = folderTreeIDs(folderID, folders: folders)
            let feedIDs = Set(tree.flatMap { feedsByFolder[$0] ?? [] }.map(\.id))
            return feedIDs.contains(article.feedID)
        case .feed(let feedID):
            return article.feedID == feedID
        }
    }

    func calendarDayDidChange() {
        calendarDay = Calendar.current.startOfDay(for: Date())
        var today = 0
        let calendar = Calendar.current
        for article in articles where calendar.isDateInToday(article.publishedAt) {
            today += 1
        }
        smartCounts[.today] = today
        if case .smart(.today) = selection {
            rebuildVisible()
        }
    }

    private func reloadFromStore() {
        let selected = selectedArticleID
        let snapshot = store.loadSnapshot()
        folders = snapshot.folders
        unsubscribedFeeds = snapshot.feeds.filter(\.unsubscribed)
        feeds = snapshot.feeds.filter { !$0.unsubscribed }
        articles = snapshot.articles
        contentCache.removeAll(keepingCapacity: true)
        bodyStatuses.removeAll(keepingCapacity: true)
        bodySources.removeAll(keepingCapacity: true)
        selectedArticleID = selected
        handledSelectionID = nil
        reloadVideos()
        rebuildDerived()
        if selectedArticleID != nil {
            loadSelectedContent()
        }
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
        bodyLoadGeneration += 1
        let generation = bodyLoadGeneration
        if articleBodyNoticeID != id {
            articleBodyNotice = nil
            articleBodyNoticeID = nil
        }
        if contentCache[id] != nil {
            expandFromOriginalIfNeeded(id, generation: generation)
            return
        }
        if let index = articleIndex[id], !articles[index].blocks.isEmpty {
            contentCache[id] = articles[index].blocks
            expandFromOriginalIfNeeded(id, generation: generation)
            return
        }
        Task.detached(priority: .userInitiated) { [store] in
            let record = store.loadBody(articleID: id)
            if Task.isCancelled { return }
            await MainActor.run {
                self.rememberLoadedBody(id, record)
                guard generation == self.bodyLoadGeneration, self.selectedArticleID == id else { return }
                self.prefetchNearbyArticleImages()
                self.expandFromOriginalIfNeeded(id, generation: generation)
            }
        }
    }

    private func rememberLoadedBody(_ id: UUID, _ record: ArticleBodyRecord) {
        contentCache[id] = record.blocks
        bodyStatuses[id] = record.status
        bodySources[id] = record.source
    }

    private func bodyStatus(for id: UUID, fallback article: Article) -> ArticleBodyStatus {
        bodyStatuses[id] ?? article.bodyStatus
    }

    func resolvedBodyStatus(for id: UUID) -> ArticleBodyStatus {
        if let status = bodyStatuses[id] { return status }
        if let index = articleIndex[id] { return articles[index].bodyStatus }
        return .unknown
    }

    func canRetryBodyExtraction(_ article: Article) -> Bool {
        let raw = article.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, let url = URL(string: raw), url.scheme == "http" || url.scheme == "https" else {
            return false
        }
        if expandingArticleIDs.contains(article.id) { return false }
        let status = resolvedBodyStatus(for: article.id)
        return status == .failed || status == .summary
    }

    func retryBodyExtraction(id: UUID) {
        bodyLoadGeneration += 1
        let generation = bodyLoadGeneration
        expandingArticleIDs.remove(id)
        expandFromOriginalIfNeeded(id, generation: generation, force: true)
    }

    private func expandFromOriginalIfNeeded(_ id: UUID, generation: UInt64, force: Bool = false) {
        guard selectedArticleID == id, generation == bodyLoadGeneration else { return }
        guard let index = articleIndex[id] else { return }
        let article = articles[index]
        let blocks = contentCache[id] ?? article.blocks
        let status = bodyStatus(for: id, fallback: article)
        let source = bodySources[id] ?? .rss
        let raw = article.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, let url = URL(string: raw), url.scheme == "http" || url.scheme == "https" else { return }
        guard HTMLContent.shouldExpandFromOriginal(
            status: status,
            source: source,
            blocks: blocks,
            hasURL: true,
            force: force
        ) else { return }
        guard expandingArticleIDs.insert(id).inserted else { return }
        articleBodyNoticeID = id
        if HTMLContent.hasDisplayableBody(blocks) {
            articleBodyNotice = "正在尝试获取更完整的正文…"
        } else {
            articleBodyNotice = "这篇目前只有摘要，正在获取完整正文…"
        }
        Task.detached { [store] in
            defer {
                Task { @MainActor in
                    self.expandingArticleIDs.remove(id)
                }
            }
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
                    await MainActor.run {
                        self.rememberLoadedBody(id, record)
                        if let index = self.articleIndex[id] {
                            self.articles[index].bodyStatus = .complete
                        }
                        guard generation == self.bodyLoadGeneration, self.selectedArticleID == id else { return }
                        self.articleBodyNoticeID = id
                        self.articleBodyNotice = "已获取完整正文。"
                    }
                } else if HTMLContent.hasDisplayableBody(existing.blocks) {
                    // 已有可展示正文（短帖、纯图片帖或摘要）时，页面没有明显增益也不降级为失败。
                    let kept: ArticleBodyStatus = existing.status == .failed ? .complete : existing.status
                    if existing.status == .failed {
                        store.markBodyStatus(articleID: id, status: .complete)
                    }
                    await MainActor.run {
                        self.bodyStatuses[id] = kept
                        if let index = self.articleIndex[id] {
                            self.articles[index].bodyStatus = kept
                        }
                        guard generation == self.bodyLoadGeneration, self.selectedArticleID == id else { return }
                        self.articleBodyNoticeID = id
                        self.articleBodyNotice = "未能取得更完整的正文。可以点击标题在当前阅读栏查看原网页。"
                    }
                } else {
                    store.markPageExtractAttempt(articleID: id, status: .failed)
                    await MainActor.run {
                        self.bodyStatuses[id] = .failed
                        self.bodySources[id] = .page
                        if let index = self.articleIndex[id] {
                            self.articles[index].bodyStatus = .failed
                        }
                        guard generation == self.bodyLoadGeneration, self.selectedArticleID == id else { return }
                        self.articleBodyNoticeID = id
                        self.articleBodyNotice = "未能提取完整正文。可以点击标题在当前阅读栏查看原网页。"
                    }
                }
            } catch {
                await MainActor.run {
                    guard generation == self.bodyLoadGeneration, self.selectedArticleID == id else { return }
                    self.articleBodyNoticeID = id
                    self.articleBodyNotice = "未能提取完整正文。可以点击标题在当前阅读栏查看原网页。"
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


extension AppState {
    func debugHasBody(_ id: UUID) -> Bool {
        if contentCache[id] != nil { return true }
        if let index = articleIndex[id], !articles[index].blocks.isEmpty { return true }
        return false
    }

    func debugClearBodyCache() {
        contentCache.removeAll()
        bodyStatuses.removeAll()
        bodySources.removeAll()
        handledSelectionID = nil
        for index in articles.indices {
            articles[index].blocks = []
        }
    }

    func debugBodyLoadMilliseconds(_ id: UUID) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        _ = store.loadBody(articleID: id)
        return (CFAbsoluteTimeGetCurrent() - start) * 1000
    }

    func debugWriteReadStateMilliseconds(_ id: UUID) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        store.updateReadingState(id: id, isStarred: nil)
        return (CFAbsoluteTimeGetCurrent() - start) * 1000
    }
}

@MainActor
enum ArticleSwitchExercise {
    static func run(appState: AppState) async {
        if appState.selection != .smart(.all) {
            appState.select(.smart(.all))
        }
        let output = reportURL()
        var lines: [String] = []
        func log(_ line: String) {
            lines.append(line)
            FileHandle.standardError.write(Data((line + "\n").utf8))
        }

        let total = appState.articles.count
        log("ArticleSwitchExercise start articles=\(total)")
        guard total >= 20 else {
            log("ArticleSwitchExercise failed: library too small (\(total))")
            writeReport(lines, to: output)
            terminateIfNeeded()
            return
        }

        let samples = sampleArticles(from: appState)
        log("sample_count=\(samples.count)")
        for item in samples {
            log("sample id=\(item.id.uuidString) title=\(item.title.replacingOccurrences(of: "\n", with: " "))")
        }

        // Primitive: loadBody on a cold cache path (store has no in-memory cache).
        log("=== loadBody primitives ===")
        var loadTimes: [Double] = []
        for item in samples {
            let ms = appState.debugBodyLoadMilliseconds(item.id)
            loadTimes.append(ms)
            log(String(format: "loadBody ms=%.2f id=%@ ", ms, item.id.uuidString as CVarArg))
        }
        log(summary("loadBody", loadTimes))

        // Sequential switch: wait for body after each selection, like a deliberate click.
        appState.debugClearBodyCache()
        log("=== sequential switch ===")
        var selectTimes: [Double] = []
        var bodyTimes: [Double] = []
        var clickToBodyTimes: [Double] = []
        var mismatches = 0
        for item in samples {
            let t0 = CFAbsoluteTimeGetCurrent()
            appState.selectedArticleID = item.id
            appState.noteSelectionChanged()
            let selectMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            selectTimes.append(selectMs)
            let bodyMs = await waitForBody(appState, id: item.id, timeout: 2)
            bodyTimes.append(bodyMs ?? -1)
            let clickToBody = bodyMs.map { selectMs + $0 }
            if let clickToBody { clickToBodyTimes.append(clickToBody) }
            let matches = appState.selectedArticleID == item.id && appState.debugHasBody(item.id)
            if !matches { mismatches += 1 }
            log(String(format: "sequential select_ms=%.2f body_after_select_ms=%@ click_to_body_ms=%@ match=%@ id=%@", selectMs, bodyMs.map { String(format: "%.2f", $0) } ?? "timeout", clickToBody.map { String(format: "%.2f", $0) } ?? "timeout", matches ? "true" : "false", item.id.uuidString))
        }
        log(summary("sequential_select", selectTimes))
        log(summary("sequential_body_after_select", bodyTimes.filter { $0 >= 0 }))
        log(summary("sequential_click_to_body", clickToBodyTimes))
        log("sequential_mismatch=\(mismatches)")

        // Rapid switch: change selection as fast as possible, then confirm the last article wins.
        appState.debugClearBodyCache()
        log("=== rapid switch ===")
        let rapidStart = CFAbsoluteTimeGetCurrent()
        var lastSelectMs: Double = 0
        for item in samples {
            let t0 = CFAbsoluteTimeGetCurrent()
            appState.selectedArticleID = item.id
            appState.noteSelectionChanged()
            lastSelectMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        }
        let rapidSwitchMs = (CFAbsoluteTimeGetCurrent() - rapidStart) * 1000
        let last = samples.last!
        let lastBodyMs = await waitForBody(appState, id: last.id, timeout: 3)
        // Give stale tasks a moment, then confirm the visible body is still the last selection.
        try? await Task.sleep(for: .milliseconds(200))
        let stillSelected = appState.selectedArticleID == last.id
        let hasBody = appState.debugHasBody(last.id)
        let finalMatches = stillSelected && hasBody
        log(String(format: "rapid_total_ms=%.2f last_select_ms=%.2f last_body_ms=%@ final_match=%@ still_selected=%@ has_body=%@ last_id=%@ selected=%@", rapidSwitchMs, lastSelectMs, lastBodyMs.map { String(format: "%.2f", $0) } ?? "timeout", finalMatches ? "true" : "false", stillSelected ? "true" : "false", hasBody ? "true" : "false", last.id.uuidString, appState.selectedArticleID?.uuidString ?? "nil"))

        // Keyboard-style: 16 ms gap between moves.
        appState.debugClearBodyCache()
        log("=== keyboard-style 16ms ===")
        var keySelect: [Double] = []
        var keyBody: [Double] = []
        for item in samples {
            let t0 = CFAbsoluteTimeGetCurrent()
            appState.selectedArticleID = item.id
            appState.noteSelectionChanged()
            keySelect.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            let bodyMs = await waitForBody(appState, id: item.id, timeout: 2)
            if let bodyMs { keyBody.append(bodyMs) }
            let matches = appState.selectedArticleID == item.id && appState.debugHasBody(item.id)
            log(String(format: "keyboard select_ms=%.2f body_after_select_ms=%@ match=%@ id=%@", keySelect.last ?? 0, bodyMs.map { String(format: "%.2f", $0) } ?? "timeout", matches ? "true" : "false", item.id.uuidString))
            try? await Task.sleep(for: .milliseconds(16))
        }
        log(summary("keyboard_select", keySelect))
        log(summary("keyboard_body", keyBody))
        log("keyboard_final_match=\(appState.selectedArticleID == samples.last?.id && appState.debugHasBody(samples.last!.id))")

        writeReport(lines, to: output)
        log("ArticleSwitchExercise wrote \(output.path)")
        terminateIfNeeded()
    }

    private static func sampleArticles(from appState: AppState) -> [Article] {
        let all = appState.articles
        guard all.count >= 20 else { return all }
        var seen = Set<UUID>()
        var picks: [Article] = []
        func add(_ article: Article) {
            guard seen.insert(article.id).inserted else { return }
            picks.append(article)
        }
        // Newest, mid, oldest, plus a stride across the library.
        add(all[0])
        add(all[all.count / 5])
        add(all[all.count / 2])
        add(all[(all.count * 4) / 5])
        add(all[all.count - 1])
        let step = max(1, all.count / 20)
        var index = 0
        while picks.count < 20 && index < all.count {
            add(all[index])
            index += step
        }
        var fallback = 0
        while picks.count < 20 && fallback < all.count {
            add(all[fallback])
            fallback += 1
        }
        return Array(picks.prefix(20))
    }

    private static func waitForBody(_ appState: AppState, id: UUID, timeout: Double) async -> Double? {
        let t0 = CFAbsoluteTimeGetCurrent()
        if appState.debugHasBody(id) {
            return 0
        }
        let deadline = t0 + timeout
        while CFAbsoluteTimeGetCurrent() < deadline {
            if appState.debugHasBody(id) {
                return (CFAbsoluteTimeGetCurrent() - t0) * 1000
            }
            try? await Task.sleep(for: .milliseconds(4))
        }
        return appState.debugHasBody(id) ? (CFAbsoluteTimeGetCurrent() - t0) * 1000 : nil
    }

    private static func summary(_ name: String, _ values: [Double]) -> String {
        guard !values.isEmpty else { return "\(name) count=0" }
        let sorted = values.sorted()
        let avg = values.reduce(0, +) / Double(values.count)
        let p50 = sorted[sorted.count / 2]
        let maxV = sorted.last!
        let minV = sorted.first!
        return String(format: "%@ count=%d min=%.2f p50=%.2f avg=%.2f max=%.2f", name, values.count, minV, p50, avg, maxV)
    }

    private static func reportURL() -> URL {
        if let index = CommandLine.arguments.firstIndex(of: "--article-switch-report"),
           CommandLine.arguments.indices.contains(index + 1) {
            return URL(fileURLWithPath: CommandLine.arguments[index + 1])
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("article-switch-exercise.txt")
    }

    private static func writeReport(_ lines: [String], to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private static func terminateIfNeeded() {
        if CommandLine.arguments.contains("--quit-after-article-switch") {
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }
}

@MainActor
enum ContentPipelineExercise {
    private struct Sample {
        var id: String
        var category: String
        var expand: Bool
    }

    static func run(appState: AppState) async {
        var lines: [String] = []
        func log(_ line: String) {
            lines.append(line)
            FileHandle.standardError.write(Data((line + "\n").utf8))
        }

        log("ContentPipelineExercise start articles=\(appState.articles.count)")
        let check = HTMLContent.selfCheck()
        log("selfCheck failures=\(check.count)")
        for item in check { log("selfCheck fail: \(item)") }

        let samples: [Sample] = [
            .init(id: "4A63C34F-53BD-55B7-AF82-1353028E4EBA", category: "纯图片帖（曾误判失败）", expand: true),
            .init(id: "07BB0931-88ED-5996-A318-D99CD8921D76", category: "纯图片帖（曾误判失败）", expand: false),
            .init(id: "9D6E6873-1A37-552A-B884-0E6339F247F9", category: "论坛配图帖（RSS 仅文件名）", expand: true),
            .init(id: "ECF53997-EBD7-59C6-BB91-B7B51A48398B", category: "论坛 WebP 配图帖（RSS 仅文件名）", expand: true),
            .init(id: "2CCF7568-D844-54C4-8BEC-F45E17CDB889", category: "论坛短帖含图", expand: false),
            .init(id: "B5AB6605-6C7D-5756-B390-A83995173B10", category: "论坛长文/代码块", expand: false),
            .init(id: "DBE3F5EC-198B-506B-AE70-4D8DFD359E84", category: "技术博客/代码块", expand: false),
            .init(id: "1303B6E8-BE3D-530F-80A1-06D53D3C9D9B", category: "技术博客（RSS 无正文）", expand: true),
            .init(id: "13A0C5C6-89E8-5AF3-A5AA-98500080BD3C", category: "长技术文", expand: false),
            .init(id: "81B64D17-AE14-5316-AD38-355BA1E51FEB", category: "长文", expand: false),
            .init(id: "91B85EAB-B2A3-5A88-A668-7BBE6B6B547D", category: "普通资讯/技术通讯", expand: false),
            .init(id: "86919BC7-3867-508A-9BB7-D08A6904A713", category: "普通资讯（RSS 仅为导语）", expand: true),
            .init(id: "DD4CBD8B-CF83-5CCC-81CB-22195A27DBED", category: "原网页懒加载图片", expand: false),
            .init(id: "6C9C056B-9ABE-54DE-BB75-50C7B6E58E3B", category: "普通资讯/代理图片", expand: false)
        ]

        let store = LibraryStore.shared
        for sample in samples {
            guard let id = UUID(uuidString: sample.id) else {
                log("missing-id \(sample.id)")
                continue
            }
            let before = store.loadBody(articleID: id)
            let article = appState.articles.first(where: { $0.id == id })
            let should = HTMLContent.shouldExpandFromOriginal(
                status: before.status,
                source: before.source,
                blocks: before.blocks,
                hasURL: article.flatMap { URL(string: $0.url) } != nil,
                force: false
            )
            log(summaryLine(prefix: "before", sample: sample, article: article, record: before, shouldExpand: should))
            guard sample.expand else { continue }
            let started = CFAbsoluteTimeGetCurrent()
            var after = before
            do {
                guard let raw = article?.url, let url = URL(string: raw) else {
                    log("expand skip no-url id=\(sample.id)")
                    continue
                }
                let fetched = try await LibraryImport.fetch(url)
                let html = String(data: fetched.data, encoding: .utf8)
                    ?? String(data: fetched.data, encoding: .isoLatin1)
                    ?? String(decoding: fetched.data, as: UTF8.self)
                let page = WebPageExtractor.extract(html: html, url: fetched.finalURL)
                let baseline = before.html ?? HTMLContent.plainText(from: before.blocks)
                let richer = HTMLContent.isRicher(page.contentHTML, than: baseline)
                let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
                log(String(format: "expand fetched=true richer=%@ html_len=%d ms=%.0f id=%@", richer ? "true" : "false", page.contentHTML.count, ms, sample.id))
                if richer {
                    try store.saveExpandedBody(articleID: id, html: page.contentHTML, baseURL: fetched.finalURL, status: .complete)
                    after = store.loadBody(articleID: id)
                }
            } catch {
                let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
                log(String(format: "expand fetched=false error=%@ ms=%.0f id=%@", String(describing: error), ms, sample.id))
            }
            log(summaryLine(prefix: "after", sample: sample, article: article, record: after, shouldExpand: false))
        }

        await probeImages(log)

        let output = FileManager.default.temporaryDirectory.appendingPathComponent("content-pipeline-exercise.txt")
        try? (lines.joined(separator: "\n") + "\n").write(to: output, atomically: true, encoding: .utf8)
        log("ContentPipelineExercise wrote \(output.path)")
        if CommandLine.arguments.contains("--quit-after-content-pipeline") {
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private static func summaryLine(prefix: String, sample: Sample, article: Article?, record: ArticleBodyRecord, shouldExpand: Bool) -> String {
        let text = HTMLContent.plainText(from: record.blocks)
        let images = HTMLContent.imageCount(in: record.blocks)
        let title = article?.title.replacingOccurrences(of: "\n", with: " ") ?? "missing"
        return "\(prefix) cat=\(sample.category) status=\(record.status.rawValue) source=\(record.source.rawValue) text=\(text.count) images=\(images) blocks=\(record.blocks.count) expand=\(shouldExpand) title=\(title) id=\(sample.id)"
    }

    private static func probeImages(_ log: (String) -> Void) async {
        let probes: [(String, String, String)] = [
            ("png", "https://pic2.ziyuan.wang/user/biu/2026/11/a92c7dd3a39c60e1f18241a4611e62fd_f9203bf79384b.png", "https://www.v2ex.com/t/1260128"),
            ("avif", "https://source.hex2077.dev/media/3b3b403c1612139845703b56589908724ef5a54d251ca9aa709c6324c30b95af.avif", "https://hex2077.dev"),
            ("webp-proxy", "https://i0.wp.com/longreads.com/wp-content/uploads/2026/10/GettyImages-874136516-scaled.jpg?fit=1024%2C711&ssl=1", "https://longreads.com")
        ]
        for (tag, raw, referer) in probes {
            guard let url = URL(string: raw) else { continue }
            let cached = ImageFetcher.shared.cached(url) != nil
            let started = CFAbsoluteTimeGetCurrent()
            let image = try? await ImageFetcher.shared.image(for: url, referer: referer, priority: .visible, force: true)
            let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
            log(String(format: "image tag=%@ cached=%@ ok=%@ size=%.0fx%.0f ms=%.0f", tag, cached ? "true" : "false", image != nil ? "true" : "false", image?.size.width ?? 0, image?.size.height ?? 0, ms))
        }
    }
}
