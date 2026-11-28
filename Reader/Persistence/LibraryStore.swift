import Foundation
import SQLite3

struct LibrarySnapshot: Sendable {
    var folders: [Folder]
    var feeds: [Feed]
    var articles: [Article]
}

final class LibraryStore: Sendable {
    static let shared = LibraryStore()
    private let database = Database.shared

    var hasFeeds: Bool {
        let count: Int = (try? database.read { db in
            let statement = try SQL.prepare(db, "SELECT COUNT(*) FROM feeds")
            defer { sqlite3_finalize(statement) }
            _ = sqlite3_step(statement)
            return SQL.int(statement, 0)
        }) ?? 0
        return count > 0
    }

    var articleCount: Int {
        (try? database.read { db in
            let statement = try SQL.prepare(db, "SELECT COUNT(*) FROM articles")
            defer { sqlite3_finalize(statement) }
            _ = sqlite3_step(statement)
            return SQL.int(statement, 0)
        }) ?? 0
    }

    func loadSnapshot() -> LibrarySnapshot {
        let folders = (try? loadFolders()) ?? []
        let feeds = (try? loadFeeds()) ?? []
        let articles = (try? loadArticles()) ?? []
        return LibrarySnapshot(folders: folders, feeds: feeds, articles: articles)
    }

    func importDocument(_ document: OPMLDocument) throws {
        try database.write { db in
            sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil)
            do {
                let now = Date().timeIntervalSince1970
                for folder in document.folders {
                    let sql = """
                    INSERT INTO folders(id, name, sort_index, created_at, updated_at)
                    VALUES(?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET name=excluded.name, sort_index=excluded.sort_index, updated_at=excluded.updated_at
                    """
                    let statement = try SQL.prepare(db, sql)
                    defer { sqlite3_finalize(statement) }
                    SQL.bind(statement, 1, folder.id.uuidString)
                    SQL.bind(statement, 2, folder.name)
                    SQL.bind(statement, 3, folder.sortIndex)
                    SQL.bind(statement, 4, now)
                    SQL.bind(statement, 5, now)
                    sqlite3_step(statement)
                }
                for feed in document.feeds {
                    let sql = """
                    INSERT INTO feeds(id, folder_id, title, feed_url, site_url, monogram, color_red, color_green, color_blue, created_at, updated_at)
                    VALUES(?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(feed_url) DO UPDATE SET
                        title=excluded.title,
                        folder_id=excluded.folder_id,
                        site_url=excluded.site_url,
                        monogram=excluded.monogram,
                        color_red=excluded.color_red,
                        color_green=excluded.color_green,
                        color_blue=excluded.color_blue,
                        updated_at=excluded.updated_at
                    """
                    let statement = try SQL.prepare(db, sql)
                    defer { sqlite3_finalize(statement) }
                    SQL.bind(statement, 1, feed.id.uuidString)
                    SQL.bind(statement, 2, feed.folderID?.uuidString)
                    SQL.bind(statement, 3, feed.title)
                    SQL.bind(statement, 4, feed.feedURL)
                    SQL.bind(statement, 5, feed.siteURL)
                    SQL.bind(statement, 6, feed.monogram)
                    SQL.bind(statement, 7, feed.colorRed)
                    SQL.bind(statement, 8, feed.colorGreen)
                    SQL.bind(statement, 9, feed.colorBlue)
                    SQL.bind(statement, 10, now)
                    SQL.bind(statement, 11, now)
                    sqlite3_step(statement)
                }
                sqlite3_exec(db, "COMMIT", nil, nil, nil)
            } catch {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                throw error
            }
        }
    }

    func upsert(feed: Feed, parsed: ParsedFeed, etag: String? = nil, lastModified: String? = nil) -> [UUID] {
        var newIDs: [UUID] = []
        try? database.write { db in
            sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil)
            let now = Date().timeIntervalSince1970
            do {
                let feedSQL = """
                UPDATE feeds
                SET last_refreshed_at=?, last_error=NULL, site_url=COALESCE(NULLIF(site_url, ''), ?),
                    updated_at=?, etag=?, last_modified=?, refresh_failures=0, refresh_failed_at=NULL
                WHERE id=?
                """
                let feedStatement = try SQL.prepare(db, feedSQL)
                defer { sqlite3_finalize(feedStatement) }
                SQL.bind(feedStatement, 1, now)
                SQL.bind(feedStatement, 2, parsed.siteURL ?? feed.siteURL)
                SQL.bind(feedStatement, 3, now)
                SQL.bind(feedStatement, 4, etag)
                SQL.bind(feedStatement, 5, lastModified)
                SQL.bind(feedStatement, 6, feed.id.uuidString)
                sqlite3_step(feedStatement)

                if let iconURL = parsed.iconURL?.trimmingCharacters(in: .whitespacesAndNewlines), !iconURL.isEmpty {
                    let iconSQL = """
                    INSERT INTO feed_icons(feed_id, declared_url)
                    VALUES(?,?)
                    ON CONFLICT(feed_id) DO UPDATE SET declared_url=excluded.declared_url
                    """
                    let iconStatement = try SQL.prepare(db, iconSQL)
                    SQL.bind(iconStatement, 1, feed.id.uuidString)
                    SQL.bind(iconStatement, 2, iconURL)
                    sqlite3_step(iconStatement)
                    sqlite3_finalize(iconStatement)
                }

                for item in parsed.items {
                    let key = item.uniqueKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty else { continue }
                    let articleID = StableID.uuid("article", feed.id.uuidString, key)
                    let published = item.publishedAt?.timeIntervalSince1970
                    let insert = """
                    INSERT INTO articles(id, feed_id, unique_key, title, author, url, published_at, excerpt, is_unread, is_starred, is_later, created_at, updated_at)
                    VALUES(?,?,?,?,?,?,?,?,1,0,0,?,?)
                    ON CONFLICT(feed_id, unique_key) DO UPDATE SET
                        title=excluded.title,
                        author=excluded.author,
                        url=excluded.url,
                        published_at=COALESCE(excluded.published_at, articles.published_at),
                        excerpt=excluded.excerpt,
                        updated_at=excluded.updated_at
                    """
                    let statement = try SQL.prepare(db, insert)
                    SQL.bind(statement, 1, articleID.uuidString)
                    SQL.bind(statement, 2, feed.id.uuidString)
                    SQL.bind(statement, 3, key)
                    SQL.bind(statement, 4, item.title)
                    SQL.bind(statement, 5, item.author)
                    SQL.bind(statement, 6, item.url)
                    SQL.bind(statement, 7, published)
                    SQL.bind(statement, 8, item.excerpt)
                    SQL.bind(statement, 9, now)
                    SQL.bind(statement, 10, now)
                    let existed = Self.articleExists(db, feedID: feed.id, uniqueKey: key)
                    sqlite3_step(statement)
                    sqlite3_finalize(statement)
                    if !existed {
                        newIDs.append(articleID)
                    }
                    let base = URL(string: item.url) ?? URL(string: parsed.siteURL ?? "") ?? URL(string: feed.siteURL) ?? URL(string: feed.feedURL)
                    try Self.writeArticleContent(
                        db,
                        articleID: articleID,
                        html: item.contentHTML,
                        baseURL: base,
                        status: HTMLContent.inferStatus(html: item.contentHTML, usedFullContentField: item.usedFullContentField),
                        source: .rss,
                        tags: item.tags
                    )
                }
                sqlite3_exec(db, "COMMIT", nil, nil, nil)
            } catch {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            }
        }
        return newIDs
    }

    func markFeedNotModified(_ feed: Feed, etag: String?, lastModified: String?) {
        try? database.write { db in
            let now = Date().timeIntervalSince1970
            let sql = """
            UPDATE feeds
            SET last_refreshed_at=?, last_error=NULL, updated_at=?,
                etag=COALESCE(?, etag), last_modified=COALESCE(?, last_modified),
                refresh_failures=0, refresh_failed_at=NULL
            WHERE id=?
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, now)
            SQL.bind(statement, 2, now)
            SQL.bind(statement, 3, etag)
            SQL.bind(statement, 4, lastModified)
            SQL.bind(statement, 5, feed.id.uuidString)
            sqlite3_step(statement)
        }
    }

    func markFeed(_ feed: Feed, error: String) {
        try? database.write { db in
            let now = Date().timeIntervalSince1970
            let sql = """
            UPDATE feeds
            SET last_error=?, updated_at=?, refresh_failures=refresh_failures+1, refresh_failed_at=?
            WHERE id=?
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, error)
            SQL.bind(statement, 2, now)
            SQL.bind(statement, 3, now)
            SQL.bind(statement, 4, feed.id.uuidString)
            sqlite3_step(statement)
        }
    }

    private static func articleExists(_ db: OpaquePointer, feedID: UUID, uniqueKey: String) -> Bool {
        guard let statement = try? SQL.prepare(db, "SELECT 1 FROM articles WHERE feed_id=? AND unique_key=? LIMIT 1") else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        SQL.bind(statement, 1, feedID.uuidString)
        SQL.bind(statement, 2, uniqueKey)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    func loadArticles(ids: [UUID]) -> [Article] {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [] }
        return (try? database.read { db in
            let placeholders = Array(repeating: "?", count: unique.count).joined(separator: ",")
            let sql = """
            SELECT a.id, a.feed_id, a.title, a.author, a.url, a.published_at, a.excerpt, a.is_unread, a.is_starred, a.is_later,
                   c.content_status, a.tags
            FROM articles a
            LEFT JOIN article_contents c ON c.article_id = a.id
            WHERE a.id IN (\(placeholders))
            ORDER BY a.published_at DESC, a.created_at DESC
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            for (index, id) in unique.enumerated() {
                SQL.bind(statement, Int32(index + 1), id.uuidString)
            }
            var rows: [Article] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let article = Self.article(from: statement) {
                    rows.append(article)
                }
            }
            return rows
        }) ?? []
    }

    func updateReadingState(id: UUID, isUnread: Bool? = nil, isStarred: Bool? = nil, isLater: Bool? = nil) {
        try? database.write { db in
            var assignments: [String] = ["updated_at=?"]
            if isUnread != nil { assignments.append("is_unread=?") }
            if isStarred != nil { assignments.append("is_starred=?") }
            if isLater != nil { assignments.append("is_later=?") }
            let sql = "UPDATE articles SET \(assignments.joined(separator: ", ")) WHERE id=?"
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            var index: Int32 = 1
            SQL.bind(statement, index, Date().timeIntervalSince1970)
            index += 1
            if let isUnread { SQL.bind(statement, index, isUnread ? 1 : 0); index += 1 }
            if let isStarred { SQL.bind(statement, index, isStarred ? 1 : 0); index += 1 }
            if let isLater { SQL.bind(statement, index, isLater ? 1 : 0); index += 1 }
            SQL.bind(statement, index, id.uuidString)
            sqlite3_step(statement)
        }
    }

    func markRead(ids: [UUID], unread: Bool) {
        guard !ids.isEmpty else { return }
        try? database.write { db in
            for id in ids {
                let statement = try SQL.prepare(db, "UPDATE articles SET is_unread=?, updated_at=? WHERE id=?")
                SQL.bind(statement, 1, unread ? 1 : 0)
                SQL.bind(statement, 2, Date().timeIntervalSince1970)
                SQL.bind(statement, 3, id.uuidString)
                sqlite3_step(statement)
                sqlite3_finalize(statement)
            }
        }
    }

    func loadContent(articleID: UUID) -> [ArticleBlock] {
        loadBody(articleID: articleID).blocks
    }

    func loadBody(articleID: UUID) -> ArticleBodyRecord {
        struct Row {
            var json: String
            var html: String?
            var status: String
            var source: String
            var url: URL?
        }
        // 只在资料库队列上做 SQL。HTML 解析若有必要，必须在队列外进行，以免卡住主线程的已读写入。
        let row = try? database.read { db -> Row? in
            let statement = try SQL.prepare(db, "SELECT body_json, content_status, content_source, content_html FROM article_contents WHERE article_id=?")
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, articleID.uuidString)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return Row(
                json: SQL.string(statement, 0) ?? "[]",
                html: SQL.string(statement, 3),
                status: SQL.string(statement, 1) ?? "",
                source: SQL.string(statement, 2) ?? "",
                url: articleURL(db, articleID: articleID)
            )
        }
        guard let row else { return ArticleBodyRecord.empty }
        var blocks = ArticleBlockCodec.decode(row.json)
        var healedBlocks = false
        if let html = row.html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let storedImages = HTMLContent.imageCount(in: blocks)
            let htmlHasImages = html.range(of: "<img", options: .caseInsensitive) != nil
            let needsCleanup = HTMLContent.storedBlocksNeedImageCleanup(blocks)
            if blocks.isEmpty || (htmlHasImages && storedImages == 0) || needsCleanup {
                let parsed = HTMLContent.blocks(from: html, baseURL: row.url)
                if HTMLContent.shouldReplaceStoredBlocks(stored: blocks, parsed: parsed) {
                    blocks = parsed
                    healedBlocks = true
                }
            }
        }
        if healedBlocks, let html = row.html {
            let persistBlocks = blocks
            let status = ArticleBodyStatus(rawValue: row.status) ?? .unknown
            let source = ArticleContentSource(rawValue: row.source) ?? .rss
            try? database.write { db in
                try Self.updateStoredBlocks(
                    db,
                    articleID: articleID,
                    blocks: persistBlocks,
                    html: html,
                    status: status,
                    source: source
                )
            }
        }
        return ArticleBodyRecord(
            blocks: blocks,
            status: ArticleBodyStatus(rawValue: row.status) ?? .unknown,
            source: ArticleContentSource(rawValue: row.source) ?? .rss,
            html: row.html
        )
    }

    private func articleURL(_ db: OpaquePointer, articleID: UUID) -> URL? {
        guard let statement = try? SQL.prepare(db, "SELECT url FROM articles WHERE id=?") else { return nil }
        defer { sqlite3_finalize(statement) }
        SQL.bind(statement, 1, articleID.uuidString)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        let raw = (SQL.string(statement, 0) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, let url = URL(string: raw), url.scheme == "http" || url.scheme == "https" else { return nil }
        return url
    }

    func markBodyStatus(articleID: UUID, status: ArticleBodyStatus) {
        try? database.write { db in
            let statement = try SQL.prepare(db, "UPDATE article_contents SET content_status=? WHERE article_id=?")
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, status.rawValue)
            SQL.bind(statement, 2, articleID.uuidString)
            sqlite3_step(statement)
        }
    }

    func markPageExtractAttempt(articleID: UUID, status: ArticleBodyStatus) {
        try? database.write { db in
            let statement = try SQL.prepare(db, "UPDATE article_contents SET content_status=?, content_source=? WHERE article_id=?")
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, status.rawValue)
            SQL.bind(statement, 2, ArticleContentSource.page.rawValue)
            SQL.bind(statement, 3, articleID.uuidString)
            sqlite3_step(statement)
        }
    }

        func saveExpandedBody(articleID: UUID, html: String, baseURL: URL?, status: ArticleBodyStatus) throws {
        try database.write { db in
            try Self.writeArticleContent(
                db,
                articleID: articleID,
                html: html,
                baseURL: baseURL,
                status: status,
                source: .page,
                tags: nil,
                overwriteProtected: false
            )
        }
    }

    func imageResources(articleID: UUID, referer: String, limit: Int = ImageSession.imagesPerArticle) -> [(URL, String)] {
        // 只解码已保存的 body_json，避免为预取再次解析整篇 HTML。
        let json = (try? database.read { db -> String? in
            let statement = try SQL.prepare(db, "SELECT body_json FROM article_contents WHERE article_id=?")
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, articleID.uuidString)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return SQL.string(statement, 0)
        }) ?? nil
        guard let json else { return [] }
        var result: [(URL, String)] = []
        for block in ArticleBlockCodec.decode(json) {
            if result.count >= limit { break }
            if case .image(let raw, _) = block.kind, let url = URL(string: raw), url.scheme == "http" || url.scheme == "https" {
                result.append((url, referer))
            }
        }
        return result
    }

    private func loadFolders() throws -> [Folder] {
        try database.read { db in
            let statement = try SQL.prepare(db, "SELECT id, name, sort_index, parent_id FROM folders ORDER BY sort_index, name")
            defer { sqlite3_finalize(statement) }
            var rows: [Folder] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)),
                      let name = SQL.string(statement, 1) else { continue }
                rows.append(Folder(
                    id: id,
                    name: name,
                    sortIndex: SQL.int(statement, 2),
                    parentID: SQL.string(statement, 3).flatMap(UUID.init(uuidString:))
                ))
            }
            return rows
        }
    }

    private func loadFeeds() throws -> [Feed] {
        try database.read { db in
            let sql = """
            SELECT id, folder_id, title, feed_url, site_url, monogram, color_red, color_green, color_blue,
                   last_refreshed_at, last_error, sort_index, unsubscribed, etag, last_modified,
                   refresh_failures, refresh_failed_at
            FROM feeds
            ORDER BY sort_index, title
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            var rows: [Feed] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)),
                      let title = SQL.string(statement, 2),
                      let feedURL = SQL.string(statement, 3),
                      let monogram = SQL.string(statement, 5) else { continue }
                let refreshed = SQL.double(statement, 9).map { Date(timeIntervalSince1970: $0) }
                rows.append(
                    Feed(
                        id: id,
                        folderID: SQL.string(statement, 1).flatMap(UUID.init(uuidString:)),
                        title: title,
                        feedURL: feedURL,
                        siteURL: SQL.string(statement, 4) ?? "",
                        monogram: monogram,
                        colorRed: SQL.double(statement, 6) ?? 0.3,
                        colorGreen: SQL.double(statement, 7) ?? 0.3,
                        colorBlue: SQL.double(statement, 8) ?? 0.3,
                        lastRefreshedAt: refreshed,
                        lastError: SQL.string(statement, 10),
                        etag: SQL.string(statement, 13),
                        lastModified: SQL.string(statement, 14),
                        refreshFailures: SQL.int(statement, 15),
                        refreshFailedAt: SQL.double(statement, 16).map { Date(timeIntervalSince1970: $0) },
                        sortIndex: SQL.int(statement, 11),
                        unsubscribed: SQL.int(statement, 12) != 0
                    )
                )
            }
            return rows
        }
    }

    private static func article(from statement: OpaquePointer) -> Article? {
        guard let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)),
              let feedID = SQL.string(statement, 1).flatMap(UUID.init(uuidString:)),
              let title = SQL.string(statement, 2) else { return nil }
        let published = SQL.double(statement, 5).map { Date(timeIntervalSince1970: $0) } ?? .distantPast
        return Article(
            id: id,
            feedID: feedID,
            title: title,
            author: SQL.string(statement, 3) ?? "",
            publishedAt: published,
            url: SQL.string(statement, 4) ?? "",
            excerpt: SQL.string(statement, 6) ?? "",
            blocks: [],
            isUnread: SQL.int(statement, 7) != 0,
            isStarred: SQL.int(statement, 8) != 0,
            isLater: SQL.int(statement, 9) != 0,
            bodyStatus: ArticleBodyStatus(rawValue: SQL.string(statement, 10) ?? "") ?? .unknown,
            tags: decodeTags(SQL.string(statement, 11))
        )
    }

    private func loadArticles() throws -> [Article] {

        try database.read { db in
            let sql = """
            SELECT a.id, a.feed_id, a.title, a.author, a.url, a.published_at, a.excerpt, a.is_unread, a.is_starred, a.is_later,
                   c.content_status, a.tags
            FROM articles a
            LEFT JOIN article_contents c ON c.article_id = a.id
            ORDER BY a.published_at DESC, a.created_at DESC
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            var rows: [Article] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let article = Self.article(from: statement) {
                    rows.append(article)
                }
            }
            return rows
        }
    }

    func feed(withURL url: String) -> Feed? {
        (try? loadFeeds())?.first { $0.feedURL == url }
    }

    func insertFeed(_ feed: Feed) throws {
        try database.write { db in
            let now = Date().timeIntervalSince1970
            let sql = """
            INSERT INTO feeds(id, folder_id, title, feed_url, site_url, monogram, color_red, color_green, color_blue, created_at, updated_at, sort_index, unsubscribed)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,0)
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, feed.id.uuidString)
            SQL.bind(statement, 2, feed.folderID?.uuidString)
            SQL.bind(statement, 3, feed.title)
            SQL.bind(statement, 4, feed.feedURL)
            SQL.bind(statement, 5, feed.siteURL)
            SQL.bind(statement, 6, feed.monogram)
            SQL.bind(statement, 7, feed.colorRed)
            SQL.bind(statement, 8, feed.colorGreen)
            SQL.bind(statement, 9, feed.colorBlue)
            SQL.bind(statement, 10, now)
            SQL.bind(statement, 11, now)
            let sortIndex = feed.sortIndex == 0 ? LibraryStore.nextSortIndex(db, folderID: feed.folderID) : feed.sortIndex
            SQL.bind(statement, 12, sortIndex)
            if sqlite3_step(statement) != SQLITE_DONE {
                throw FeedError.parse("无法保存订阅源")
            }
        }
    }

    func importedArticlesFeed() throws -> Feed {
        if let existing = feed(withURL: LibraryImport.importedFeedURL) {
            return existing
        }
        let color = StableID.mutedColor(from: LibraryImport.importedFeedURL)
        let feed = Feed(
            id: StableID.uuid("feed", LibraryImport.importedFeedURL),
            folderID: nil,
            title: LibraryImport.importedFeedTitle,
            feedURL: LibraryImport.importedFeedURL,
            siteURL: "",
            monogram: "导",
            colorRed: color.0,
            colorGreen: color.1,
            colorBlue: color.2
        )
        try insertFeed(feed)
        return feed
    }

    func articleID(matchingURL url: String) -> (id: UUID, feedID: UUID)? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            return try database.read { db in
                let sql = "SELECT id, feed_id FROM articles WHERE url = ? OR unique_key = ? LIMIT 1"
                let statement = try SQL.prepare(db, sql)
                defer { sqlite3_finalize(statement) }
                SQL.bind(statement, 1, trimmed)
                SQL.bind(statement, 2, trimmed)
                guard sqlite3_step(statement) == SQLITE_ROW,
                      let id = UUID(uuidString: SQL.string(statement, 0) ?? ""),
                      let feedID = UUID(uuidString: SQL.string(statement, 1) ?? "") else {
                    return nil
                }
                return (id, feedID)
            }
        } catch {
            return nil
        }
    }

    func insertImportedArticle(
        feed: Feed,
        url: String,
        title: String,
        author: String,
        publishedAt: Date?,
        excerpt: String,
        html: String
    ) throws -> (id: UUID, isNew: Bool) {
        let key = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let articleID = StableID.uuid("article", feed.id.uuidString, key)
        let now = Date().timeIntervalSince1970
        var isNew = false
        try database.write { db in
            sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil)
            do {
                let insert = """
                INSERT INTO articles(id, feed_id, unique_key, title, author, url, published_at, excerpt, is_unread, is_starred, is_later, created_at, updated_at)
                VALUES(?,?,?,?,?,?,?,?,1,0,0,?,?)
                ON CONFLICT(feed_id, unique_key) DO UPDATE SET
                    title=excluded.title,
                    author=excluded.author,
                    url=excluded.url,
                    published_at=COALESCE(excluded.published_at, articles.published_at),
                    excerpt=excluded.excerpt,
                    updated_at=excluded.updated_at
                """
                let statement = try SQL.prepare(db, insert)
                SQL.bind(statement, 1, articleID.uuidString)
                SQL.bind(statement, 2, feed.id.uuidString)
                SQL.bind(statement, 3, key)
                SQL.bind(statement, 4, title)
                SQL.bind(statement, 5, author)
                SQL.bind(statement, 6, url)
                SQL.bind(statement, 7, publishedAt?.timeIntervalSince1970)
                SQL.bind(statement, 8, excerpt)
                SQL.bind(statement, 9, now)
                SQL.bind(statement, 10, now)
                let changesBefore = sqlite3_total_changes(db)
                sqlite3_step(statement)
                sqlite3_finalize(statement)
                isNew = sqlite3_total_changes(db) - changesBefore == 1
                try Self.writeArticleContent(
                    db,
                    articleID: articleID,
                    html: html,
                    baseURL: URL(string: url),
                    status: .complete,
                    source: .page,
                    tags: []
                )
                sqlite3_exec(db, "COMMIT", nil, nil, nil)
            } catch {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                throw error
            }
        }
        return (articleID, isNew)
    }
}

enum ArticleBlockCodec {
    static func encode(_ blocks: [ArticleBlock]) -> String {
        let payload: [[String: Any]] = blocks.map { block in
            var item: [String: Any] = ["id": block.id.uuidString]
            switch block.kind {
            case .paragraph(let rich):
                item["type"] = "paragraph"; encodeRich(rich, into: &item)
            case .heading(let rich):
                item["type"] = "heading"; encodeRich(rich, into: &item)
            case .quote(let rich):
                item["type"] = "quote"; encodeRich(rich, into: &item)
            case .callout(let style, let rich):
                item["type"] = "callout"; item["style"] = style.rawValue; encodeRich(rich, into: &item)
            case .bullets(let items):
                item["type"] = "bullets"
                item["items"] = items.map { encodeRichItem($0) }
            case .cover(let cover):
                item["type"] = "cover"
                item["caption"] = cover.caption
                item["symbol"] = cover.symbolName
                item["r"] = cover.colorRed
                item["g"] = cover.colorGreen
                item["b"] = cover.colorBlue
            case .image(let url, let caption):
                item["type"] = "image"; item["url"] = url; item["caption"] = caption
            case .code(let code):
                item["type"] = "code"
                item["language"] = code.language
                item["text"] = code.text
                item["spans"] = code.spans.map { span in
                    var value: [String: Any] = ["text": span.text, "bold": span.isBold]
                    if let color = span.colorHex { value["color"] = color }
                    return value
                }
            case .table(let table):
                item["type"] = "table"
                item["rows"] = table.rows
                item["header"] = table.hasHeader
            }
            return item
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    static func decode(_ json: String) -> [ArticleBlock] {
        guard let data = json.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return payload.compactMap { item in
            let id = (item["id"] as? String).flatMap(UUID.init(uuidString:)) ?? UUID()
            let type = item["type"] as? String
            let kind: ArticleBlock.Kind?
            switch type {
            case "paragraph":
                kind = .paragraph(decodeRich(item))
            case "heading":
                kind = .heading(decodeRich(item))
            case "quote":
                kind = .quote(decodeRich(item))
            case "callout":
                let style = ArticleCalloutStyle(rawValue: item["style"] as? String ?? "") ?? .note
                kind = .callout(style: style, text: decodeRich(item))
            case "bullets":
                kind = .bullets(decodeRichItems(item["items"]))
            case "image":
                kind = .image(url: item["url"] as? String ?? "", caption: item["caption"] as? String ?? "")
            case "cover":
                kind = .cover(MockCover(
                    caption: item["caption"] as? String ?? "",
                    symbolName: item["symbol"] as? String ?? "photo",
                    colorRed: item["r"] as? Double ?? 0.3,
                    colorGreen: item["g"] as? Double ?? 0.3,
                    colorBlue: item["b"] as? Double ?? 0.3
                ))
            case "code":
                let spans = (item["spans"] as? [[String: Any]] ?? []).map { span in
                    ArticleCodeSpan(
                        text: span["text"] as? String ?? "",
                        colorHex: span["color"] as? String,
                        isBold: span["bold"] as? Bool ?? false
                    )
                }
                let text = item["text"] as? String ?? spans.map(\.text).joined()
                kind = .code(ArticleCodeBlock(language: item["language"] as? String ?? "", text: text, spans: spans))
            case "table":
                kind = .table(ArticleTableBlock(rows: item["rows"] as? [[String]] ?? [], hasHeader: item["header"] as? Bool ?? false))
            default:
                kind = nil
            }
            guard let kind else { return nil }
            return ArticleBlock(id: id, kind: kind)
        }
    }

    private static func encodeRich(_ rich: ArticleRichText, into item: inout [String: Any]) {
        item["text"] = rich.text
        let runs = encodeRuns(rich)
        if !runs.isEmpty {
            item["runs"] = runs
        }
    }

    private static func encodeRichItem(_ rich: ArticleRichText) -> [String: Any] {
        var item: [String: Any] = ["text": rich.text]
        let runs = encodeRuns(rich)
        if !runs.isEmpty {
            item["runs"] = runs
        }
        return item
    }

    private static func encodeRuns(_ rich: ArticleRichText) -> [[String: Any]] {
        guard rich.runs.contains(where: { $0.kind != .text }) else { return [] }
        return rich.runs.map { run in
            var value: [String: Any] = ["text": run.text, "kind": kindName(run.kind)]
            if case .link(let href) = run.kind {
                value["href"] = href
            }
            return value
        }
    }

    private static func kindName(_ kind: ArticleTextRun.Kind) -> String {
        switch kind {
        case .text: return "text"
        case .emphasis: return "emphasis"
        case .strong: return "strong"
        case .code: return "code"
        case .link: return "link"
        }
    }

    private static func decodeRich(_ item: [String: Any]) -> ArticleRichText {
        ArticleRichText(text: item["text"] as? String ?? "", runs: decodeRuns(item["runs"]))
    }

    private static func decodeRichItems(_ raw: Any?) -> [ArticleRichText] {
        if let strings = raw as? [String] {
            return strings.map(ArticleRichText.plain)
        }
        if let items = raw as? [[String: Any]] {
            return items.map { decodeRich($0) }
        }
        return []
    }

    private static func decodeRuns(_ raw: Any?) -> [ArticleTextRun] {
        guard let items = raw as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            let text = item["text"] as? String ?? ""
            guard !text.isEmpty else { return nil }
            let kindName = item["kind"] as? String ?? "text"
            let kind: ArticleTextRun.Kind
            switch kindName {
            case "emphasis": kind = .emphasis
            case "strong": kind = .strong
            case "code": kind = .code
            case "link": kind = .link(item["href"] as? String ?? "")
            default: kind = .text
            }
            return ArticleTextRun(kind: kind, text: text)
        }
    }
}

extension LibraryStore {
    fileprivate static let knownTables: Set<String> = [
        "folders", "feeds", "articles", "article_contents", "videos", "feed_icons",
        "sqlite_sequence", "sqlite_master"
    ]

    fileprivate static func nextSortIndex(_ db: OpaquePointer, folderID: UUID?) -> Int {
        nextIndex(
            db,
            sql: folderID == nil
                ? "SELECT COALESCE(MAX(sort_index), -1) + 1 FROM feeds WHERE folder_id IS NULL AND unsubscribed=0"
                : "SELECT COALESCE(MAX(sort_index), -1) + 1 FROM feeds WHERE folder_id=? AND unsubscribed=0",
            bind: folderID
        )
    }

    fileprivate static func nextFolderSortIndex(_ db: OpaquePointer, parentID: UUID?) -> Int {
        nextIndex(
            db,
            sql: parentID == nil
                ? "SELECT COALESCE(MAX(sort_index), -1) + 1 FROM folders WHERE parent_id IS NULL"
                : "SELECT COALESCE(MAX(sort_index), -1) + 1 FROM folders WHERE parent_id=?",
            bind: parentID
        )
    }

    fileprivate static func nextIndex(_ db: OpaquePointer, sql: String, bind: UUID?) -> Int {
        guard let statement = try? SQL.prepare(db, sql) else { return 0 }
        defer { sqlite3_finalize(statement) }
        if sql.contains("?") {
            SQL.bind(statement, 1, bind?.uuidString)
        }
        if sqlite3_step(statement) == SQLITE_ROW {
            return SQL.int(statement, 0)
        }
        return 0
    }

    func createFolder(name: String, parentID: UUID?) throws -> Folder {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FeedError.parse("请输入文件夹名称") }
        if let parentID, folder(parentID) == nil {
            throw FeedError.parse("找不到上级文件夹")
        }
        let folder = Folder(id: UUID(), name: trimmed, sortIndex: 0, parentID: parentID)
        try database.write { db in
            let now = Date().timeIntervalSince1970
            let sort = LibraryStore.nextFolderSortIndex(db, parentID: parentID)
            let sql = "INSERT INTO folders(id, name, sort_index, created_at, updated_at, parent_id) VALUES(?,?,?,?,?,?)"
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, folder.id.uuidString)
            SQL.bind(statement, 2, trimmed)
            SQL.bind(statement, 3, sort)
            SQL.bind(statement, 4, now)
            SQL.bind(statement, 5, now)
            SQL.bind(statement, 6, parentID?.uuidString)
            if sqlite3_step(statement) != SQLITE_DONE {
                throw FeedError.parse("无法创建文件夹")
            }
        }
        var saved = folder
        saved.sortIndex = (try? database.read { db in
            LibraryStore.nextFolderSortIndex(db, parentID: parentID) - 1
        }) ?? 0
        return Folder(id: folder.id, name: trimmed, sortIndex: saved.sortIndex, parentID: parentID)
    }

    func renameFolder(id: UUID, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FeedError.parse("请输入文件夹名称") }
        try database.write { db in
            let statement = try SQL.prepare(db, "UPDATE folders SET name=?, updated_at=? WHERE id=?")
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, trimmed)
            SQL.bind(statement, 2, Date().timeIntervalSince1970)
            SQL.bind(statement, 3, id.uuidString)
            if sqlite3_step(statement) != SQLITE_DONE {
                throw FeedError.parse("无法重命名文件夹")
            }
        }
    }

    func deleteFolder(id: UUID, keepFeeds: Bool, keepPersonalAssets: Bool) throws {
        try database.write { db in
            let parentID = folderParentID(db, id: id)
            if keepFeeds {
                for feedID in subscribedFeedIDs(db, in: id) {
                    try setFeedFolderLocked(db, feedID: feedID, folderID: parentID)
                }
                try moveFoldersLocked(db, ids: childFolderIDs(db, parentID: id), to: parentID)
                try deleteFolderRows(db, ids: [id])
            } else {
                let descendantFolders = folderDescendants(db, of: id) + [id]
                for feedID in feedIDs(db, inFolders: descendantFolders) {
                    try unsubscribeLocked(db, feedID: feedID, keepPersonalAssets: keepPersonalAssets)
                }
                try deleteFolderRows(db, ids: descendantFolders)
            }
        }
    }

    func reparentFolder(id: UUID, parentID: UUID?) throws {
        try database.write { db in
            if let parentID {
                guard parentID != id else { throw FeedError.parse("不能把文件夹移入自身") }
                guard folderExists(db, id: parentID) else { throw FeedError.parse("找不到目标文件夹") }
                if folderDescendants(db, of: id).contains(parentID) {
                    throw FeedError.parse("不能把文件夹移入它的子文件夹")
                }
            }
            try moveFoldersLocked(db, ids: [id], to: parentID)
        }
    }

    func updateFeed(id: UUID, title: String, feedURL: String) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let feedURL = feedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw FeedError.parse("请输入订阅名称") }
        guard !feedURL.isEmpty else { throw FeedError.parse("请输入 RSS 地址") }
        try database.write { db in
            if let existing = Self.feedID(db, withURL: feedURL), existing != id {
                throw FeedError.parse("这个 RSS 地址已经订阅过了")
            }
            let sql = """
            UPDATE feeds
            SET title=?, feed_url=?, monogram=?, etag=NULL, last_modified=NULL, last_error=NULL, updated_at=?
            WHERE id=?
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, title)
            SQL.bind(statement, 2, feedURL)
            SQL.bind(statement, 3, Self.monogram(from: title))
            SQL.bind(statement, 4, Date().timeIntervalSince1970)
            SQL.bind(statement, 5, id.uuidString)
            if sqlite3_step(statement) != SQLITE_DONE {
                throw FeedError.parse("无法保存订阅源")
            }
        }
    }

    func moveFeeds(_ ids: [UUID], toFolder folderID: UUID?, before targetID: UUID?) throws {
        guard !ids.isEmpty else { return }
        try database.write { db in
            if let folderID, folderExists(db, id: folderID) == false {
                throw FeedError.parse("找不到目标文件夹")
            }
            var order = subscribedFeedIDs(db, in: folderID).filter { !ids.contains($0) }
            if let targetID, let index = order.firstIndex(of: targetID) {
                order.insert(contentsOf: ids, at: index)
            } else {
                order.append(contentsOf: ids)
            }
            for id in ids {
                try setFeedFolderLocked(db, feedID: id, folderID: folderID)
            }
            try writeFeedOrder(db, folderID: folderID, ids: order)
        }
    }

    func reorderFeeds(in folderID: UUID?, ids: [UUID]) throws {
        try database.write { db in
            try writeFeedOrder(db, folderID: folderID, ids: ids)
        }
    }

    func markFeedsRead(_ feedIDs: [UUID]) throws {
        guard !feedIDs.isEmpty else { return }
        try database.write { db in
            let now = Date().timeIntervalSince1970
            for feedID in feedIDs {
                let statement = try SQL.prepare(db, "UPDATE articles SET is_unread=0, updated_at=? WHERE feed_id=? AND is_unread=1")
                defer { sqlite3_finalize(statement) }
                SQL.bind(statement, 1, now)
                SQL.bind(statement, 2, feedID.uuidString)
                sqlite3_step(statement)
            }
        }
    }

    func unsubscribe(feedID: UUID, keepPersonalAssets: Bool) throws {
        try database.write { db in
            try unsubscribeLocked(db, feedID: feedID, keepPersonalAssets: keepPersonalAssets)
        }
    }

    private func unsubscribeLocked(_ db: OpaquePointer, feedID: UUID, keepPersonalAssets: Bool) throws {
        let keep = keepPersonalAssets ? personalArticleIDs(db, feedID: feedID) : []
        let all = articleIDs(db, feedID: feedID)
        let drop = all.subtracting(keep)
        try deleteArticles(db, ids: drop)
        if keep.isEmpty {
            execLocked(db, "DELETE FROM feed_icons WHERE feed_id='\(feedID.uuidString)'")
            execLocked(db, "DELETE FROM feeds WHERE id='\(feedID.uuidString)'")
        } else {
            let statement = try SQL.prepare(db, "UPDATE feeds SET unsubscribed=1, updated_at=? WHERE id=?")
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, Date().timeIntervalSince1970)
            SQL.bind(statement, 2, feedID.uuidString)
            sqlite3_step(statement)
        }
    }

    private func personalArticleIDs(_ db: OpaquePointer, feedID: UUID) -> Set<UUID> {
        var ids: Set<UUID> = []
        if let statement = try? SQL.prepare(db, "SELECT id FROM articles WHERE feed_id=? AND (is_starred=1 OR is_later=1)") {
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, feedID.uuidString)
            while sqlite3_step(statement) == SQLITE_ROW {
                if let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)) {
                    ids.insert(id)
                }
            }
        }
        ids.formUnion(annotationArticleIDs(db, feedID: feedID))
        return ids
    }

    /// 若日后出现划线、笔记等表，按 article_id 一并保留，不在界面假装这些功能已经存在。
    private func annotationArticleIDs(_ db: OpaquePointer, feedID: UUID) -> Set<UUID> {
        var tables: [String] = []
        if let statement = try? SQL.prepare(db, "SELECT name FROM sqlite_master WHERE type='table'") {
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW {
                if let name = SQL.string(statement, 0), !Self.knownTables.contains(name), !name.hasPrefix("sqlite_") {
                    tables.append(name)
                }
            }
        }
        var ids: Set<UUID> = []
        for table in tables {
            guard table.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }
            var hasArticleID = false
            if let info = try? SQL.prepare(db, "PRAGMA table_info(\(table))") {
                defer { sqlite3_finalize(info) }
                while sqlite3_step(info) == SQLITE_ROW {
                    if (SQL.string(info, 1) ?? "").lowercased() == "article_id" {
                        hasArticleID = true
                    }
                }
            }
            guard hasArticleID else { continue }
            let sql = """
            SELECT DISTINCT a.article_id FROM \(table) AS a
            JOIN articles ON articles.id = a.article_id
            WHERE articles.feed_id=?
            """
            if let statement = try? SQL.prepare(db, sql) {
                defer { sqlite3_finalize(statement) }
                SQL.bind(statement, 1, feedID.uuidString)
                while sqlite3_step(statement) == SQLITE_ROW {
                    if let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)) {
                        ids.insert(id)
                    }
                }
            }
        }
        return ids
    }

    private func articleIDs(_ db: OpaquePointer, feedID: UUID) -> Set<UUID> {
        var ids: Set<UUID> = []
        if let statement = try? SQL.prepare(db, "SELECT id FROM articles WHERE feed_id=?") {
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, feedID.uuidString)
            while sqlite3_step(statement) == SQLITE_ROW {
                if let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)) {
                    ids.insert(id)
                }
            }
        }
        return ids
    }

    private func deleteArticles(_ db: OpaquePointer, ids: Set<UUID>) throws {
        for id in ids {
            let contents = try SQL.prepare(db, "DELETE FROM article_contents WHERE article_id=?")
            SQL.bind(contents, 1, id.uuidString)
            sqlite3_step(contents)
            sqlite3_finalize(contents)
            let articles = try SQL.prepare(db, "DELETE FROM articles WHERE id=?")
            SQL.bind(articles, 1, id.uuidString)
            sqlite3_step(articles)
            sqlite3_finalize(articles)
        }
    }

    private func setFeedFolderLocked(_ db: OpaquePointer, feedID: UUID, folderID: UUID?) throws {
        let statement = try SQL.prepare(db, "UPDATE feeds SET folder_id=?, updated_at=? WHERE id=?")
        defer { sqlite3_finalize(statement) }
        SQL.bind(statement, 1, folderID?.uuidString)
        SQL.bind(statement, 2, Date().timeIntervalSince1970)
        SQL.bind(statement, 3, feedID.uuidString)
        if sqlite3_step(statement) != SQLITE_DONE {
            throw FeedError.parse("无法移动订阅源")
        }
    }

    private func writeFeedOrder(_ db: OpaquePointer, folderID: UUID?, ids: [UUID]) throws {
        let now = Date().timeIntervalSince1970
        for (index, id) in ids.enumerated() {
            let statement = try SQL.prepare(db, "UPDATE feeds SET sort_index=?, folder_id=?, updated_at=? WHERE id=?")
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, index + 1)
            SQL.bind(statement, 2, folderID?.uuidString)
            SQL.bind(statement, 3, now)
            SQL.bind(statement, 4, id.uuidString)
            sqlite3_step(statement)
        }
    }

    private func subscribedFeedIDs(_ db: OpaquePointer, in folderID: UUID?) -> [UUID] {
        let sql = folderID == nil
            ? "SELECT id FROM feeds WHERE folder_id IS NULL AND unsubscribed=0 ORDER BY sort_index, title"
            : "SELECT id FROM feeds WHERE folder_id=? AND unsubscribed=0 ORDER BY sort_index, title"
        guard let statement = try? SQL.prepare(db, sql) else { return [] }
        defer { sqlite3_finalize(statement) }
        if let folderID { SQL.bind(statement, 1, folderID.uuidString) }
        var ids: [UUID] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)) {
                ids.append(id)
            }
        }
        return ids
    }

    private func folder(_ id: UUID) -> Folder? {
        (try? loadFolders())?.first { $0.id == id }
    }

    private func folderExists(_ db: OpaquePointer, id: UUID) -> Bool {
        guard let statement = try? SQL.prepare(db, "SELECT 1 FROM folders WHERE id=?") else { return false }
        defer { sqlite3_finalize(statement) }
        SQL.bind(statement, 1, id.uuidString)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private func folderParentID(_ db: OpaquePointer, id: UUID) -> UUID? {
        guard let statement = try? SQL.prepare(db, "SELECT parent_id FROM folders WHERE id=?") else { return nil }
        defer { sqlite3_finalize(statement) }
        SQL.bind(statement, 1, id.uuidString)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return SQL.string(statement, 0).flatMap(UUID.init(uuidString:))
    }

    private func childFolderIDs(_ db: OpaquePointer, parentID: UUID?) -> [UUID] {
        let sql = parentID == nil
            ? "SELECT id FROM folders WHERE parent_id IS NULL ORDER BY sort_index, name"
            : "SELECT id FROM folders WHERE parent_id=? ORDER BY sort_index, name"
        guard let statement = try? SQL.prepare(db, sql) else { return [] }
        defer { sqlite3_finalize(statement) }
        if let parentID { SQL.bind(statement, 1, parentID.uuidString) }
        var ids: [UUID] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)) {
                ids.append(id)
            }
        }
        return ids
    }

    private func folderDescendants(_ db: OpaquePointer, of id: UUID) -> [UUID] {
        var result: [UUID] = []
        var queue = childFolderIDs(db, parentID: id)
        var seen: Set<UUID> = []
        while let current = queue.first {
            queue.removeFirst()
            guard seen.insert(current).inserted else { continue }
            result.append(current)
            queue.append(contentsOf: childFolderIDs(db, parentID: current))
        }
        return result
    }

    private func feedIDs(_ db: OpaquePointer, inFolders folderIDs: [UUID]) -> [UUID] {
        var ids: [UUID] = []
        for folderID in folderIDs {
            ids.append(contentsOf: subscribedFeedIDs(db, in: folderID))
        }
        return ids
    }

    private func moveFoldersLocked(_ db: OpaquePointer, ids: [UUID], to parentID: UUID?) throws {
        let now = Date().timeIntervalSince1970
        var sort = LibraryStore.nextFolderSortIndex(db, parentID: parentID)
        for id in ids {
            let statement = try SQL.prepare(db, "UPDATE folders SET parent_id=?, sort_index=?, updated_at=? WHERE id=?")
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, parentID?.uuidString)
            SQL.bind(statement, 2, sort)
            SQL.bind(statement, 3, now)
            SQL.bind(statement, 4, id.uuidString)
            sqlite3_step(statement)
            sort += 1
        }
    }

    private func deleteFolderRows(_ db: OpaquePointer, ids: [UUID]) throws {
        for id in ids {
            let statement = try SQL.prepare(db, "DELETE FROM folders WHERE id=?")
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, id.uuidString)
            sqlite3_step(statement)
        }
    }

    private static func feedID(_ db: OpaquePointer, withURL url: String) -> UUID? {
        guard let statement = try? SQL.prepare(db, "SELECT id FROM feeds WHERE feed_url=?") else { return nil }
        defer { sqlite3_finalize(statement) }
        SQL.bind(statement, 1, url)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return SQL.string(statement, 0).flatMap(UUID.init(uuidString:))
    }

    private static func monogram(from title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "订" }
        return String(first)
    }

    private func execLocked(_ db: OpaquePointer, _ sql: String) {
        sqlite3_exec(db, sql, nil, nil, nil)
    }
}

struct ArticleBodyRecord {
    var blocks: [ArticleBlock]
    var status: ArticleBodyStatus
    var source: ArticleContentSource
    var html: String?

    static let empty = ArticleBodyRecord(blocks: [], status: .unknown, source: .rss, html: nil)
}

extension LibraryStore {
    fileprivate static func decodeTags(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        if let data = raw.data(using: .utf8),
           let values = try? JSONSerialization.jsonObject(with: data) as? [String] {
            return values.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    fileprivate static func encodeTags(_ tags: [String]) -> String? {
        let values = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !values.isEmpty else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: values),
              let text = String(data: data, encoding: .utf8) else { return values.joined(separator: ",") }
        return text
    }

    fileprivate static func updateStoredBlocks(
        _ db: OpaquePointer,
        articleID: UUID,
        blocks: [ArticleBlock],
        html: String,
        status: ArticleBodyStatus,
        source: ArticleContentSource
    ) throws {
        let sql = """
        UPDATE article_contents
        SET plain_text=?, body_json=?, content_html=?, content_status=?, content_source=?
        WHERE article_id=?
        """
        let statement = try SQL.prepare(db, sql)
        defer { sqlite3_finalize(statement) }
        SQL.bind(statement, 1, HTMLContent.plainText(from: blocks))
        SQL.bind(statement, 2, ArticleBlockCodec.encode(blocks))
        SQL.bind(statement, 3, html)
        SQL.bind(statement, 4, status.rawValue)
        SQL.bind(statement, 5, source.rawValue)
        SQL.bind(statement, 6, articleID.uuidString)
        sqlite3_step(statement)
    }

    fileprivate static func writeArticleContent(
        _ db: OpaquePointer,
        articleID: UUID,
        html: String,
        baseURL: URL?,
        status: ArticleBodyStatus,
        source: ArticleContentSource,
        tags: [String]?,
        overwriteProtected: Bool = true
    ) throws {
        if overwriteProtected, source == .rss {
            let check = try SQL.prepare(db, "SELECT content_status, content_source FROM article_contents WHERE article_id=?")
            defer { sqlite3_finalize(check) }
            SQL.bind(check, 1, articleID.uuidString)
            if sqlite3_step(check) == SQLITE_ROW {
                let existingStatus = SQL.string(check, 0)
                let existingSource = SQL.string(check, 1)
                if existingSource == ArticleContentSource.page.rawValue, existingStatus == ArticleBodyStatus.complete.rawValue, status != .complete {
                    return
                }
            }
        }
        let blocks = HTMLContent.blocks(from: html, baseURL: baseURL)
        let bodyJSON = ArticleBlockCodec.encode(blocks)
        let sql = """
        INSERT INTO article_contents(article_id, plain_text, body_json, content_html, content_status, content_source)
        VALUES(?,?,?,?,?,?)
        ON CONFLICT(article_id) DO UPDATE SET
            plain_text=excluded.plain_text,
            body_json=excluded.body_json,
            content_html=excluded.content_html,
            content_status=excluded.content_status,
            content_source=excluded.content_source
        """
        let statement = try SQL.prepare(db, sql)
        defer { sqlite3_finalize(statement) }
        SQL.bind(statement, 1, articleID.uuidString)
        SQL.bind(statement, 2, HTMLContent.plainText(from: blocks))
        SQL.bind(statement, 3, bodyJSON)
        SQL.bind(statement, 4, html)
        SQL.bind(statement, 5, status.rawValue)
        SQL.bind(statement, 6, source.rawValue)
        sqlite3_step(statement)
        if let tags {
            let tagSQL = "UPDATE articles SET tags=?, updated_at=? WHERE id=?"
            let tagStatement = try SQL.prepare(db, tagSQL)
            defer { sqlite3_finalize(tagStatement) }
            SQL.bind(tagStatement, 1, encodeTags(tags))
            SQL.bind(tagStatement, 2, Date().timeIntervalSince1970)
            SQL.bind(tagStatement, 3, articleID.uuidString)
            sqlite3_step(tagStatement)
        }
    }
}

