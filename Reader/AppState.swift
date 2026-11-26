import Foundation
import SwiftUI

/// 从 NetNewsWire 订阅列表导入源，拉取真实文章，并用本地 SQLite 保存。
@MainActor
@Observable
final class AppState {
    var folders: [Folder] = []
    var feeds: [Feed] = []
    var articles: [Article] = []

    var selection: SidebarItem = .smart(.today)
    var selectedArticleID: Article.ID?
    var searchText = ""
    var columnVisibility: NavigationSplitViewVisibility = .all
    var isRefreshing = false
    var isLibraryReady = false
    var refreshHint: String?
    var lastRefreshResult: RefreshResult?
    var lastFailures: [FeedFailure] = []

    private let store = LibraryStore.shared
    private var didStart = false
    private var hintToken = 0

    init() {
        reloadFromStore()
        if visibleArticles.isEmpty, !articles.isEmpty {
            selection = .smart(.all)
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
        feeds.first { $0.id == id }
    }

    func folder(for id: UUID) -> Folder? {
        folders.first { $0.id == id }
    }

    var currentTitle: String {
        switch selection {
        case .smart(let list):
            list.title
        case .folder(let id):
            folder(for: id)?.name ?? "文件夹"
        case .feed(let id):
            feed(for: id)?.title ?? "订阅源"
        }
    }

    var visibleArticles: [Article] {
        Self.filtered(articles: articles, feeds: feeds, selection: selection, searchText: searchText)
    }

    var selectedArticle: Article? {
        guard let selectedArticleID else { return nil }
        return articles.first { $0.id == selectedArticleID }
    }

    var ungroupedFeeds: [Feed] {
        feeds.filter { $0.folderID == nil }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func feeds(in folderID: UUID) -> [Feed] {
        feeds.filter { $0.folderID == folderID }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func count(for item: SidebarItem) -> Int {
        if case .smart(.notes) = item { return 0 }
        return Self.filtered(articles: articles, feeds: feeds, selection: item, searchText: "").count
    }

    func unreadCount(forFeed feedID: UUID) -> Int {
        articles.filter { $0.feedID == feedID && $0.isUnread }.count
    }

    func unreadCount(forFolder folderID: UUID) -> Int {
        let feedIDs = Set(feeds.filter { $0.folderID == folderID }.map(\.id))
        return articles.filter { feedIDs.contains($0.feedID) && $0.isUnread }.count
    }

    func select(_ item: SidebarItem) {
        selection = item
        revealSelectedArticle()
        loadSelectedContent()
    }

    func revealSelectedArticle() {
        let list = visibleArticles
        if let selectedArticleID, list.contains(where: { $0.id == selectedArticleID }) {
            loadSelectedContent()
            return
        }
        selectedArticleID = list.first?.id
        loadSelectedContent()
    }

    func noteSelectionChanged() {
        loadSelectedContent()
    }

    func toggleUnread(id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isUnread.toggle()
        store.updateReadingState(id: articles[index].id, isUnread: articles[index].isUnread)
    }

    func markUnread(_ unread: Bool, id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isUnread = unread
        store.updateReadingState(id: articles[index].id, isUnread: unread)
    }

    func toggleStar(id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isStarred.toggle()
        store.updateReadingState(id: articles[index].id, isStarred: articles[index].isStarred)
    }

    func toggleLater(id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isLater.toggle()
        store.updateReadingState(id: articles[index].id, isLater: articles[index].isLater)
    }

    func markAllVisibleRead() {
        let ids = visibleArticles.map(\.id)
        let idSet = Set(ids)
        for index in articles.indices where idSet.contains(articles[index].id) {
            articles[index].isUnread = false
        }
        store.markRead(ids: ids, unread: false)
    }

    func refresh(only feedIDs: [UUID]? = nil) {
        let targets: [Feed]
        if let feedIDs {
            let set = Set(feedIDs)
            targets = feeds.filter { set.contains($0.id) }
        } else {
            targets = feeds
        }
        guard !targets.isEmpty else { return }
        Task { await refreshFeeds(targets) }
    }

    func cancelRefresh() {
        Task { await FeedRefreshService.shared.cancel() }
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

    private func bootstrap() async {
        do {
            var needsRefresh = false
            if !store.hasFeeds {
                refreshHint = "正在导入订阅列表…"
                let document = try OPMLParser.parseBundledNetNewsWire()
                try store.importDocument(document)
                needsRefresh = true
            }
            reloadFromStore()
            isLibraryReady = true
            if visibleArticles.isEmpty, !articles.isEmpty {
                selection = .smart(.all)
            }
            revealSelectedArticle()
            if feeds.isEmpty {
                refreshHint = "订阅列表是空的"
                return
            }
            // 已有本地文章时先展示缓存，刷新由工具栏手动触发。
            if needsRefresh || articles.isEmpty {
                await refreshFeeds(feeds)
            }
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
        }
        revealSelectedArticle()
        isRefreshing = false

        if result.failedFeeds == 0 {
            showHint("已更新 \(result.fetchedFeeds) 个订阅源，新增 \(result.newArticles) 篇")
        } else {
            showHint("成功 \(result.fetchedFeeds) 个，失败 \(result.failedFeeds) 个，新增 \(result.newArticles) 篇")
        }
    }

    private func reloadFromStore() {
        let selected = selectedArticleID
        let snapshot = store.loadSnapshot()
        folders = snapshot.folders
        feeds = snapshot.feeds
        articles = snapshot.articles
        selectedArticleID = selected
    }

    private func loadSelectedContent() {
        guard let id = selectedArticleID,
              let index = articles.firstIndex(where: { $0.id == id }) else { return }
        if articles[index].blocks.isEmpty {
            articles[index].blocks = store.loadContent(articleID: id)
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
        return articles.firstIndex(where: { $0.id == target })
    }

    private static func filtered(
        articles: [Article],
        feeds: [Feed],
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
        case .smart(.notes):
            result = []
        case .folder(let folderID):
            let feedIDs = Set(feeds.filter { $0.folderID == folderID }.map(\.id))
            result = articles.filter { feedIDs.contains($0.feedID) }
        case .feed(let feedID):
            result = articles.filter { $0.feedID == feedID }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            result = result.filter { $0.searchableText.localizedCaseInsensitiveContains(query) }
        }
        return result.sorted { $0.publishedAt > $1.publishedAt }
    }
}
