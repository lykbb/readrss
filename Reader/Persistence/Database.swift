import Foundation
import SQLite3

/// 使用系统 SQLite 3。未引入 GRDB，避免在未核对其与本机 Xcode 26 / Swift 6.3 兼容性之前写死第三方版本。
final class Database: @unchecked Sendable {
    static let shared = Database()

    private let queue = DispatchQueue(label: "dev.local.Reader.database")
    private var handle: OpaquePointer?

    private init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Reader", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("library.sqlite")
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, let db else {
            fatalError("无法打开本地数据库")
        }
        handle = db
        sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        sqlite3_exec(db, "PRAGMA foreign_keys=ON;", nil, nil, nil)
        migrate()
    }

    private func migrate() {
        let sql = """
        CREATE TABLE IF NOT EXISTS folders (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            sort_index INTEGER NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS feeds (
            id TEXT PRIMARY KEY,
            folder_id TEXT,
            title TEXT NOT NULL,
            feed_url TEXT NOT NULL UNIQUE,
            site_url TEXT,
            monogram TEXT NOT NULL,
            color_red REAL NOT NULL,
            color_green REAL NOT NULL,
            color_blue REAL NOT NULL,
            last_refreshed_at REAL,
            last_error TEXT,
            etag TEXT,
            last_modified TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS articles (
            id TEXT PRIMARY KEY,
            feed_id TEXT NOT NULL,
            unique_key TEXT NOT NULL,
            title TEXT NOT NULL,
            author TEXT,
            url TEXT,
            published_at REAL,
            excerpt TEXT,
            is_unread INTEGER NOT NULL DEFAULT 1,
            is_starred INTEGER NOT NULL DEFAULT 0,
            is_later INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            UNIQUE(feed_id, unique_key)
        );
        CREATE TABLE IF NOT EXISTS article_contents (
            article_id TEXT PRIMARY KEY,
            plain_text TEXT,
            body_json TEXT
        );
        CREATE INDEX IF NOT EXISTS articles_feed_published ON articles(feed_id, published_at DESC);
        CREATE INDEX IF NOT EXISTS articles_published ON articles(published_at DESC);
        """
        exec(sql)
    }

    @discardableResult
    func exec(_ sql: String) -> Bool {
        queue.sync {
            guard let handle else { return false }
            return sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK
        }
    }

    func transaction(_ work: () throws -> Void) throws {
        try queue.sync {
            execLocked("BEGIN IMMEDIATE")
            do {
                try work()
                execLocked("COMMIT")
            } catch {
                execLocked("ROLLBACK")
                throw error
            }
        }
    }

    func write(_ work: (OpaquePointer) throws -> Void) rethrows {
        try queue.sync {
            guard let handle else { return }
            try work(handle)
        }
    }

    func read<T>(_ work: (OpaquePointer) throws -> T) rethrows -> T {
        try queue.sync {
            guard let handle else { throw DatabaseError.closed }
            return try work(handle)
        }
    }

    private func execLocked(_ sql: String) {
        guard let handle else { return }
        sqlite3_exec(handle, sql, nil, nil, nil)
    }
}

enum DatabaseError: Error {
    case closed
    case prepare(String)
    case step(String)
}

enum SQL {
    static func error(_ db: OpaquePointer?) -> String {
        if let db, let cString = sqlite3_errmsg(db) {
            return String(cString: cString)
        }
        return "未知数据库错误"
    }

    static func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw DatabaseError.prepare(error(db))
        }
        return statement
    }

    static func bind(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    static func bind(_ statement: OpaquePointer, _ index: Int32, _ value: Double?) {
        if let value {
            sqlite3_bind_double(statement, index, value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    static func bind(_ statement: OpaquePointer, _ index: Int32, _ value: Int) {
        sqlite3_bind_int(statement, index, Int32(value))
    }

    static func string(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: pointer)
    }

    static func double(_ statement: OpaquePointer, _ index: Int32) -> Double? {
        if sqlite3_column_type(statement, index) == SQLITE_NULL { return nil }
        return sqlite3_column_double(statement, index)
    }

    static func int(_ statement: OpaquePointer, _ index: Int32) -> Int {
        Int(sqlite3_column_int(statement, index))
    }
}
