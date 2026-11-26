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

    func upsert(feed: Feed, parsed: ParsedFeed) -> Int {
        var newCount = 0
        try? database.write { db in
            sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil)
            let now = Date().timeIntervalSince1970
            do {
                let feedSQL = """
                UPDATE feeds SET last_refreshed_at=?, last_error=NULL, site_url=COALESCE(NULLIF(site_url, ''), ?), updated_at=?
                WHERE id=?
                """
                let feedStatement = try SQL.prepare(db, feedSQL)
                defer { sqlite3_finalize(feedStatement) }
                SQL.bind(feedStatement, 1, now)
                SQL.bind(feedStatement, 2, parsed.siteURL ?? feed.siteURL)
                SQL.bind(feedStatement, 3, now)
                SQL.bind(feedStatement, 4, feed.id.uuidString)
                sqlite3_step(feedStatement)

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
                    let changesBefore = sqlite3_total_changes(db)
                    sqlite3_step(statement)
                    sqlite3_finalize(statement)
                    if sqlite3_total_changes(db) - changesBefore == 1 {
                        newCount += 1
                    }
                    let blocks = HTMLContent.blocks(from: item.contentHTML)
                    let bodyJSON = ArticleBlockCodec.encode(blocks)
                    let contentSQL = """
                    INSERT INTO article_contents(article_id, plain_text, body_json)
                    VALUES(?,?,?)
                    ON CONFLICT(article_id) DO UPDATE SET plain_text=excluded.plain_text, body_json=excluded.body_json
                    """
                    let content = try SQL.prepare(db, contentSQL)
                    SQL.bind(content, 1, articleID.uuidString)
                    SQL.bind(content, 2, HTMLContent.plainText(from: item.contentHTML))
                    SQL.bind(content, 3, bodyJSON)
                    sqlite3_step(content)
                    sqlite3_finalize(content)
                }
                sqlite3_exec(db, "COMMIT", nil, nil, nil)
            } catch {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            }
        }
        return newCount
    }

    func markFeed(_ feed: Feed, error: String) {
        try? database.write { db in
            let sql = "UPDATE feeds SET last_error=?, updated_at=? WHERE id=?"
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, error)
            SQL.bind(statement, 2, Date().timeIntervalSince1970)
            SQL.bind(statement, 3, feed.id.uuidString)
            sqlite3_step(statement)
        }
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
        (try? database.read { db -> [ArticleBlock] in
            let statement = try SQL.prepare(db, "SELECT body_json FROM article_contents WHERE article_id=?")
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, articleID.uuidString)
            guard sqlite3_step(statement) == SQLITE_ROW, let json = SQL.string(statement, 0) else { return [] }
            return ArticleBlockCodec.decode(json)
        }) ?? []
    }

    private func loadFolders() throws -> [Folder] {
        try database.read { db in
            let statement = try SQL.prepare(db, "SELECT id, name, sort_index FROM folders ORDER BY sort_index, name")
            defer { sqlite3_finalize(statement) }
            var rows: [Folder] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)),
                      let name = SQL.string(statement, 1) else { continue }
                rows.append(Folder(id: id, name: name, sortIndex: SQL.int(statement, 2)))
            }
            return rows
        }
    }

    private func loadFeeds() throws -> [Feed] {
        try database.read { db in
            let sql = "SELECT id, folder_id, title, feed_url, site_url, monogram, color_red, color_green, color_blue, last_refreshed_at, last_error FROM feeds ORDER BY title"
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
                        lastError: SQL.string(statement, 10)
                    )
                )
            }
            return rows
        }
    }

    private func loadArticles() throws -> [Article] {
        try database.read { db in
            let sql = """
            SELECT id, feed_id, title, author, url, published_at, excerpt, is_unread, is_starred, is_later
            FROM articles
            ORDER BY published_at DESC, created_at DESC
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            var rows: [Article] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)),
                      let feedID = SQL.string(statement, 1).flatMap(UUID.init(uuidString:)),
                      let title = SQL.string(statement, 2) else { continue }
                let published = SQL.double(statement, 5).map { Date(timeIntervalSince1970: $0) } ?? .distantPast
                rows.append(
                    Article(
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
                        isLater: SQL.int(statement, 9) != 0
                    )
                )
            }
            return rows
        }
    }
}

enum ArticleBlockCodec {
    static func encode(_ blocks: [ArticleBlock]) -> String {
        let payload: [[String: Any]] = blocks.map { block in
            var item: [String: Any] = ["id": block.id.uuidString]
            switch block.kind {
            case .paragraph(let text):
                item["type"] = "paragraph"; item["text"] = text
            case .heading(let text):
                item["type"] = "heading"; item["text"] = text
            case .quote(let text):
                item["type"] = "quote"; item["text"] = text
            case .bullets(let items):
                item["type"] = "bullets"; item["items"] = items
            case .cover(let cover):
                item["type"] = "cover"
                item["caption"] = cover.caption
                item["symbol"] = cover.symbolName
                item["r"] = cover.colorRed
                item["g"] = cover.colorGreen
                item["b"] = cover.colorBlue
            case .image(let url, let caption):
                item["type"] = "image"; item["url"] = url; item["caption"] = caption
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
                kind = .paragraph(item["text"] as? String ?? "")
            case "heading":
                kind = .heading(item["text"] as? String ?? "")
            case "quote":
                kind = .quote(item["text"] as? String ?? "")
            case "bullets":
                kind = .bullets(item["items"] as? [String] ?? [])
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
            default:
                kind = nil
            }
            guard let kind else { return nil }
            return ArticleBlock(id: id, kind: kind)
        }
    }
}
