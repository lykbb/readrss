import AppKit

enum FolderDeleteChoice {
    case keepFeeds
    case unsubscribeFeeds
}

/// 原生 NSAlert 对话框，供展开侧栏、迷你侧栏和菜单共用。
enum LibraryDialogs {
    @MainActor
    static func editFeed(title: String, feedURL: String) -> (title: String, feedURL: String)? {
        let alert = NSAlert()
        alert.messageText = "编辑订阅源"
        alert.informativeText = "修改订阅名称和 RSS 地址。地址变更后会重新刷新该订阅源。"
        alert.addButton(withTitle: "存储")
        alert.addButton(withTitle: "取消")

        let nameLabel = makeLabel("名称")
        let nameField = NSTextField(string: title)
        nameField.isAutomaticTextCompletionEnabled = false
        nameField.placeholderString = "订阅名称"

        let urlLabel = makeLabel("RSS 地址")
        let urlField = NSTextField(string: feedURL)
        urlField.isAutomaticTextCompletionEnabled = false
        urlField.placeholderString = "https://"

        let stack = NSStackView(views: [nameLabel, nameField, urlLabel, urlField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 108)
        nameField.translatesAutoresizingMaskIntoConstraints = false
        urlField.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            nameField.widthAnchor.constraint(equalToConstant: 380),
            urlField.widthAnchor.constraint(equalToConstant: 380)
        ])
        alert.accessoryView = stack
        alert.window.initialFirstResponder = nameField
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let newTitle = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let newURL = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newTitle.isEmpty, !newURL.isEmpty else { return nil }
        return (newTitle, newURL)
    }

    @MainActor
    static func promptName(title: String, message: String, confirm: String, initial: String = "") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "取消")
        let field = NSTextField(string: initial)
        field.isAutomaticTextCompletionEnabled = false
        field.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// 默认保留已收藏和稍后阅读的文章。不在界面里假装划线或笔记已经可用。
    @MainActor
    static func confirmUnsubscribe(feedTitle: String) -> Bool? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "取消订阅「\(feedTitle)」？"
        alert.informativeText = "默认会保留已收藏和稍后阅读的文章。其余文章将从资料库中删除。"
        alert.addButton(withTitle: "取消订阅并保留收藏")
        alert.addButton(withTitle: "取消订阅并删除全部文章")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return true
        case .alertSecondButtonReturn:
            return false
        default:
            return nil
        }
    }

    /// 默认保留文件夹中的订阅源，这是更安全的选项。
    @MainActor
    static func confirmDeleteFolder(name: String, feedCount: Int, childFolderCount: Int) -> FolderDeleteChoice? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除文件夹「\(name)」？"
        var detail = "默认将其中的订阅源留在列表里，不会一并取消订阅。"
        if feedCount > 0 {
            detail += "当前文件夹中有 \(feedCount) 个订阅源。"
        }
        if childFolderCount > 0 {
            detail += "子文件夹会移到上一级。"
        }
        alert.informativeText = detail
        alert.addButton(withTitle: "保留订阅源")
        alert.addButton(withTitle: "同时取消其中的订阅源")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .keepFeeds
        case .alertSecondButtonReturn:
            return .unsubscribeFeeds
        default:
            return nil
        }
    }

    private static func makeLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        return label
    }
}

enum SidebarDragPayload {
    static func feed(_ id: UUID) -> String { "feed:\(id.uuidString)" }
    static func folder(_ id: UUID) -> String { "folder:\(id.uuidString)" }

    static func parse(_ raw: String) -> (feed: UUID?, folder: UUID?) {
        if raw.hasPrefix("feed:"), let id = UUID(uuidString: String(raw.dropFirst(5))) {
            return (id, nil)
        }
        if raw.hasPrefix("folder:"), let id = UUID(uuidString: String(raw.dropFirst(7))) {
            return (nil, id)
        }
        return (nil, nil)
    }
}

enum SidebarDropTarget {
    case folder(UUID)
    case feed(UUID)
    case ungrouped
}

/// 对真实本地库做一轮可回滚的管理功能测试，测试数据一律带「测试·管理」前缀，结束时删除。
enum LibraryManagementProbe {
    private static let prefix = "测试·管理"
    private static let urlA = "reader-test://management.example/rss-a"
    private static let urlB = "reader-test://management.example/rss-b"

    @MainActor
    static func runIfRequested() {
        guard CommandLine.arguments.contains("--test-library-management") else { return }
        Task { @MainActor in
            do {
                try await run()
                FileHandle.standardError.write(Data("library management test passed\n".utf8))
            } catch {
                FileHandle.standardError.write(Data("library management test failed: \(error.localizedDescription)\n".utf8))
            }
            if CommandLine.arguments.contains("--quit-after-library-test") {
                NSApp.terminate(nil)
            }
        }
    }

    @MainActor
    private static func run() async throws {
        let store = LibraryStore.shared
        cleanup(store)
        let parent = try store.createFolder(name: "\(prefix)-父", parentID: nil)
        try store.renameFolder(id: parent.id, name: "\(prefix)-父已改名")
        let child = try store.createFolder(name: "\(prefix)-子", parentID: parent.id)

        let feedA = makeFeed(url: urlA, title: "\(prefix)-源A")
        let feedB = makeFeed(url: urlB, title: "\(prefix)-源B")
        try store.insertFeed(feedA)
        try store.insertFeed(feedB)
        try store.moveFeeds([feedA.id, feedB.id], toFolder: parent.id, before: nil)
        try store.moveFeeds([feedB.id], toFolder: parent.id, before: feedA.id)

        _ = try store.insertImportedArticle(
            feed: feedA,
            url: "\(urlA)/kept",
            title: "\(prefix)-收藏文",
            author: "",
            publishedAt: Date(),
            excerpt: "保留",
            html: "<p>保留</p>"
        )
        _ = try store.insertImportedArticle(
            feed: feedA,
            url: "\(urlA)/drop",
            title: "\(prefix)-普通文",
            author: "",
            publishedAt: Date(),
            excerpt: "删除",
            html: "<p>删除</p>"
        )
        if let kept = store.articleID(matchingURL: "\(urlA)/kept") {
            store.updateReadingState(id: kept.id, isStarred: true)
        }

        try store.markFeedsRead([feedA.id])
        try store.unsubscribe(feedID: feedA.id, keepPersonalAssets: true)
        try store.deleteFolder(id: parent.id, keepFeeds: true, keepPersonalAssets: true)

        let snapshot = store.loadSnapshot()
        let folders = snapshot.folders
        let feeds = snapshot.feeds
        let articles = snapshot.articles

        guard folders.contains(where: { $0.id == child.id && $0.parentID == nil && $0.name == "\(prefix)-子" }) else {
            throw FeedError.parse("子文件夹未提升到顶层")
        }
        guard !folders.contains(where: { $0.id == parent.id }) else {
            throw FeedError.parse("父文件夹删除后仍在")
        }
        guard let moved = feeds.first(where: { $0.id == feedB.id }), moved.folderID == nil, moved.unsubscribed == false else {
            throw FeedError.parse("保留的订阅源未回到未分组")
        }
        guard let hidden = feeds.first(where: { $0.id == feedA.id }), hidden.unsubscribed else {
            throw FeedError.parse("退订并保留收藏后，源应被标记为已退订")
        }
        guard articles.contains(where: { $0.title == "\(prefix)-收藏文" && $0.isStarred }) else {
            throw FeedError.parse("收藏文章未被保留")
        }
        guard !articles.contains(where: { $0.title == "\(prefix)-普通文" }) else {
            throw FeedError.parse("未收藏文章未被删除")
        }

        cleanup(store)
        let after = store.loadSnapshot()
        if after.folders.contains(where: { $0.name.hasPrefix(prefix) })
            || after.feeds.contains(where: { $0.title.hasPrefix(prefix) || $0.feedURL.hasPrefix("reader-test://management.example") })
            || after.articles.contains(where: { $0.title.hasPrefix(prefix) }) {
            throw FeedError.parse("测试数据未能清理干净")
        }
    }

    private static func makeFeed(url: String, title: String) -> Feed {
        Feed(
            id: UUID(),
            folderID: nil,
            title: title,
            feedURL: url,
            siteURL: "",
            monogram: "测",
            colorRed: 0.5,
            colorGreen: 0.5,
            colorBlue: 0.5
        )
    }

    private static func cleanup(_ store: LibraryStore) {
        let snapshot = store.loadSnapshot()
        for feed in snapshot.feeds where feed.title.hasPrefix(prefix) || feed.feedURL.hasPrefix("reader-test://management.example") {
            try? store.unsubscribe(feedID: feed.id, keepPersonalAssets: false)
        }
        for folder in snapshot.folders.reversed() where folder.name.hasPrefix(prefix) {
            try? store.deleteFolder(id: folder.id, keepFeeds: false, keepPersonalAssets: false)
        }
    }
}
