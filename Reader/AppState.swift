import SwiftUI

/// A 阶段应用状态。文章与订阅源全部来自内存中的模拟数据；阅读状态的改动不会在退出后保留。
@MainActor
@Observable
final class AppState {
    var folders: [Folder]
    var feeds: [Feed]
    var articles: [Article]

    var selection: SidebarItem = .smart(.today)
    var selectedArticleID: Article.ID?
    var searchText = ""
    var columnVisibility: NavigationSplitViewVisibility = .all
    var isRefreshing = false
    var refreshHint: String?

    init(library: MockLibrary = .sample) {
        self.folders = library.folders
        self.feeds = library.feeds
        self.articles = library.articles
        self.selectedArticleID = Self.filtered(
            articles: library.articles,
            feeds: library.feeds,
            selection: .smart(.today),
            searchText: ""
        ).first?.id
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
    }

    func revealSelectedArticle() {
        let list = visibleArticles
        if let selectedArticleID, list.contains(where: { $0.id == selectedArticleID }) {
            return
        }
        selectedArticleID = list.first?.id
    }

    func toggleUnread(id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isUnread.toggle()
    }

    func markUnread(_ unread: Bool, id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isUnread = unread
    }

    func toggleStar(id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isStarred.toggle()
    }

    func toggleLater(id: UUID? = nil) {
        guard let index = index(for: id) else { return }
        articles[index].isLater.toggle()
    }

    func markAllVisibleRead() {
        let ids = Set(visibleArticles.map(\.id))
        for index in articles.indices where ids.contains(articles[index].id) {
            articles[index].isUnread = false
        }
    }

    /// 只演示刷新按钮的进行中状态，不会发起网络请求。
    func simulateRefresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        refreshHint = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            isRefreshing = false
            refreshHint = "当前为模拟数据，尚未接入订阅源"
            try? await Task.sleep(for: .seconds(3.5))
            if refreshHint == "当前为模拟数据，尚未接入订阅源" {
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
