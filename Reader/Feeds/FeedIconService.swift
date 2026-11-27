import AppKit
import Foundation
import SQLite3

/// 订阅源图标的拉取、缓存与展示入口。侧栏展开/迷你态和文章列表共用同一份图标数据。
@MainActor
@Observable
final class FeedIconStore {
    static let shared = FeedIconStore()

    private(set) var images: [UUID: NSImage] = [:]
    private(set) var lastSummary: FeedIconSummary = .empty

    private var inFlight: Set<UUID> = []
    private let fetcher = FeedIconFetcher()
    private let fileManager = FileManager.default

    var cacheDirectory: URL {
        let folder = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Reader", isDirectory: true)
            .appendingPathComponent("FeedIcons", isDirectory: true)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    var logURL: URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Reader", isDirectory: true)
            .appendingPathComponent("feed-icon-log.txt")
    }

    private init() {
        FeedIconSchema.migrate()
    }

    func image(for feed: Feed) -> NSImage? {
        images[feed.id]
    }

    func prefetch(feeds: [Feed], articleURLs: [UUID: [String]]) {
        for feed in feeds {
            Task { await refresh(feed: feed, articleURLs: articleURLs[feed.id] ?? [], force: false) }
        }
    }

    func resetSummary() {
        lastSummary = .empty
    }

    func refresh(feed: Feed, articleURLs: [String], force: Bool) async {
        if inFlight.contains(feed.id) {
            if !force { return }
            let deadline = Date().addingTimeInterval(30)
            while inFlight.contains(feed.id), Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        inFlight.insert(feed.id)
        defer { inFlight.remove(feed.id) }

        let record = FeedIconSchema.record(for: feed.id)
        if !force, let fileName = record?.fileName, record?.status == "success" {
            let file = cacheDirectory.appendingPathComponent(fileName)
            if let image = NSImage(contentsOf: file), image.size.width > 0 {
                images[feed.id] = image
                return
            }
        }
        if !force, let failedAt = record?.failedAt, Date().timeIntervalSince(failedAt) < 7 * 24 * 60 * 60 {
            return
        }

        let declared = record?.declaredURL
        let result = await fetcher.fetch(feed: feed, articleURLs: articleURLs, declaredIconURL: declared)
        switch result {
        case .success(let data, let source, let url, let ext):
            guard let image = NSImage(data: data), image.size.width > 0 else {
                FeedIconLog.write("fail feed=\"\(feed.title)\" reason=decode-failed")
                lastSummary.failed += 1
                lastSummary.total += 1
                return
            }
            let name = "\(feed.id.uuidString).\(ext)"
            let file = cacheDirectory.appendingPathComponent(name)
            try? data.write(to: file, options: .atomic)
            images[feed.id] = image
            FeedIconSchema.upsert(
                feedID: feed.id,
                declaredURL: declared,
                sourceURL: url.absoluteString,
                fileName: name,
                status: "success",
                error: nil,
                fetchedAt: Date(),
                failedAt: nil
            )
            FeedIconLog.write("success feed=\"\(feed.title)\" source=\(source) url=\(url.absoluteString) bytes=\(data.count)")
            lastSummary.success += 1
            lastSummary.total += 1
        case .failure(let reason):
            FeedIconSchema.upsert(
                feedID: feed.id,
                declaredURL: declared,
                sourceURL: record?.sourceURL,
                fileName: record?.fileName,
                status: "failed",
                error: reason,
                fetchedAt: record?.fetchedAt,
                failedAt: Date()
            )
            FeedIconLog.write("fail feed=\"\(feed.title)\" reason=\(reason)")
            lastSummary.failed += 1
            lastSummary.total += 1
        }
    }

    func waitForIdle(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !inFlight.isEmpty, Date() < deadline {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        FeedIconLog.write("summary success=\(lastSummary.success) fail=\(lastSummary.failed) total=\(lastSummary.total) rate=\(lastSummary.rateString)")
        lastSummary.finished = true
    }
}

struct FeedIconSummary: Sendable {
    var success = 0
    var failed = 0
    var total = 0
    var finished = false

    static let empty = FeedIconSummary()

    var rateString: String {
        guard total > 0 else { return "n/a" }
        return String(format: "%.1f%%", Double(success) / Double(total) * 100)
    }
}

enum FeedIconFetchResult: Sendable {
    case success(Data, source: String, url: URL, ext: String)
    case failure(String)
}

actor FeedIconFetcher {
    private var active = 0
    private let maxConcurrent = 3
    private var inFlightDownloads: [URL: Task<(Data, URLResponse)?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            "Accept": "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8"
        ]
        return URLSession(configuration: config)
    }()

    func fetch(feed: Feed, articleURLs: [String], declaredIconURL: String?) async -> FeedIconFetchResult {
        await acquire()
        defer { release() }

        var candidates: [(String, URL)] = []
        if let raw = declaredIconURL, let url = URL(string: raw), url.scheme == "http" || url.scheme == "https" {
            candidates.append(("feed-icon", url))
        }
        if let parsed = await parseDeclaredIcon(from: feed.feedURL) {
            if !candidates.contains(where: { $0.1 == parsed }) {
                candidates.append(("feed-icon", parsed))
            }
        }

        let site = FeedIconOrigin.siteURL(feed: feed, articleURLs: articleURLs)
        if let site {
            if let html = await loadHTML(site) {
                for (source, url) in FeedIconHTML.iconURLs(in: html, base: site) {
                    if !candidates.contains(where: { $0.1 == url }) {
                        candidates.append((source, url))
                    }
                }
            }
            if let favicon = URL(string: "/favicon.ico", relativeTo: site.originURL)?.absoluteURL {
                if !candidates.contains(where: { $0.1 == favicon }) {
                    candidates.append(("favicon-ico", favicon))
                }
            }
        }

        // 先尝试栅格图，SVG 放到后面（系统 NSImage 对 SVG 支持不稳定）。
        let ordered = candidates.sorted { lhs, rhs in
            score(lhs) > score(rhs)
        }
        for (source, url) in ordered {
            if let result = await downloadImage(url, source: source) {
                return result
            }
        }
        return .failure(candidates.isEmpty ? "no-candidate" : "decode-failed")
    }

    private func score(_ item: (String, URL)) -> Int {
        let (source, url) = item
        let ext = url.pathExtension.lowercased()
        var value = 0
        if source == "feed-icon" { value += 100 }
        if source.contains("apple-touch") { value += 80 }
        if source == "html-icon" { value += 50 }
        if source == "favicon-ico" { value += 20 }
        if ["png", "jpg", "jpeg", "webp", "ico"].contains(ext) { value += 10 }
        if ext == "svg" { value -= 15 }
        return value
    }

    private func acquire() async {
        while active >= maxConcurrent {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        active += 1
    }

    private func release() {
        active = max(0, active - 1)
    }

    private func parseDeclaredIcon(from feedURL: String) async -> URL? {
        guard let url = URL(string: feedURL), url.scheme == "http" || url.scheme == "https" else { return nil }
        guard let (data, _) = await download(url) else { return nil }
        guard let parsed = try? FeedParser.parse(data: data, responseURL: url) else { return nil }
        guard let raw = parsed.iconURL, let icon = URL(string: raw) else { return nil }
        return icon
    }

    private func loadHTML(_ site: URL) async -> String? {
        var request = URLRequest(url: site.originURL)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request) else { return nil }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private func downloadImage(_ url: URL, source: String) async -> FeedIconFetchResult? {
        guard let (data, response) = await download(url), data.count > 16, data.count < 2_000_000 else { return nil }
        if let http = response as? HTTPURLResponse {
            if !(200...299).contains(http.statusCode) { return nil }
            if let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() {
                if type.contains("text/html") || type.contains("application/json") || type.contains("text/plain") {
                    return nil
                }
            }
        }
        let ext = Self.fileExtension(url: url, response: response, data: data)
        if ext == "svg" {
            return nil
        }
        // 在主线程解码，避免把 NSImage 当作 Sendable 传来传去。
        if data.starts(with: [0x3C, 0x73, 0x76, 0x67]) || data.starts(with: [0x3C, 0x3F]) && (String(data: data.prefix(80), encoding: .utf8)?.contains("<svg") == true) {
            return nil
        }
        return .success(data, source: source, url: url, ext: ext)
    }

    private func download(_ url: URL) async -> (Data, URLResponse)? {
        if let existing = inFlightDownloads[url] {
            return await existing.value
        }
        let task = Task<(Data, URLResponse)?, Never> {
            guard let result = try? await session.data(from: url) else { return nil }
            return result
        }
        inFlightDownloads[url] = task
        let result = await task.value
        inFlightDownloads[url] = nil
        return result
    }

    private static func fileExtension(url: URL, response: URLResponse, data: Data) -> String {
        let type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if type.contains("png") { return "png" }
        if type.contains("jpeg") || type.contains("jpg") { return "jpg" }
        if type.contains("webp") { return "webp" }
        if type.contains("gif") { return "gif" }
        if type.contains("svg") { return "svg" }
        if type.contains("icon") || type.contains("ico") { return "ico" }
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "webp", "gif", "ico", "svg"].contains(ext) {
            return ext == "jpeg" ? "jpg" : ext
        }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if data.starts(with: [0x00, 0x00, 0x01, 0x00]) { return "ico" }
        return "png"
    }
}

enum FeedIconOrigin {
    static let relayHosts: Set<String> = [
        "rsshub.app",
        "rsshub.rssforever.com",
        "feedburner.com",
        "feeds.feedburner.com",
        "feeds2.feedburner.com",
        "feedburner.google.com",
        "feedproxy.google.com",
        "blogs.feedburner.com",
        "inoreader.com",
        "feedly.com",
        "newsblur.com",
        "theoldreader.com",
        "rss.com",
        "feedbin.com",
        "reederapp.com",
        "netnewswire.com",
        "pubsubhubbub.appspot.com",
        "feed43.com",
        "fetchrss.com"
    ]

    static func isRelay(_ host: String) -> Bool {
        let value = host.lowercased()
        return relayHosts.contains { value == $0 || value.hasSuffix("." + $0) }
    }

    static func registrableDomain(_ host: String) -> String {
        let parts = host.lowercased().split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return host.lowercased() }
        let multi = ["co.uk", "com.au", "co.jp", "com.cn", "com.hk", "co.kr", "com.tw"]
        let lastTwo = parts.suffix(2).joined(separator: ".")
        if multi.contains(lastTwo), parts.count >= 3 {
            return parts.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    static func siteURL(feed: Feed, articleURLs: [String]) -> URL? {
        if let site = URL(string: feed.siteURL), let host = site.host, !isRelay(host) {
            return site
        }
        var counts: [String: (URL, Int)] = [:]
        for raw in articleURLs {
            guard let url = URL(string: raw), let host = url.host, !isRelay(host) else { continue }
            let key = registrableDomain(host)
            if let existing = counts[key] {
                counts[key] = (existing.0, existing.1 + 1)
            } else {
                counts[key] = (url, 1)
            }
        }
        if let best = counts.max(by: { $0.value.1 < $1.value.1 }) {
            return best.value.0
        }
        if let feedURL = URL(string: feed.feedURL), let host = feedURL.host, !isRelay(host) {
            return feedURL
        }
        return nil
    }
}

extension URL {
    var originURL: URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.path = "/"
        return components.url ?? self
    }
}

enum FeedIconHTML {
    static func iconURLs(in html: String, base: URL) -> [(String, URL)] {
        let pattern = try? NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive])
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        let matches = pattern?.matches(in: html, range: range) ?? []
        var found: [(Int, String, URL)] = []
        for match in matches {
            guard let swiftRange = Range(match.range, in: html) else { continue }
            let tag = String(html[swiftRange])
            let rel = attribute(tag, "rel")?.lowercased() ?? ""
            let href = attribute(tag, "href") ?? ""
            guard !href.isEmpty else { continue }
            let kind: String?
            if rel.contains("apple-touch-icon") {
                kind = "html-apple-touch"
            } else if rel == "icon" || rel.contains("shortcut") || rel.split(whereSeparator: { $0 == " " || $0 == "\t" }).contains("icon") {
                kind = "html-icon"
            } else if rel.contains("mask-icon") {
                kind = "html-mask"
            } else {
                kind = nil
            }
            guard let kind else { continue }
            guard let url = URL(string: href, relativeTo: base.originURL)?.absoluteURL,
                  url.scheme == "http" || url.scheme == "https" else { continue }
            let size = maxSize(attribute(tag, "sizes"))
            var score = size
            if kind == "html-apple-touch" { score += 1000 }
            if kind == "html-icon" { score += 100 }
            found.append((score, kind, url))
        }
        return found.sorted { $0.0 > $1.0 }.map { ($0.1, $0.2) }
    }

    private static func maxSize(_ raw: String?) -> Int {
        guard let raw else { return 0 }
        let parts = raw.lowercased().split(separator: " ").map(String.init)
        var best = 0
        for part in parts {
            let nums = part.split(separator: "x")
            if let first = nums.first, let value = Int(first) {
                best = max(best, value)
            }
        }
        return best
    }

    private static func attribute(_ tag: String, _ name: String) -> String? {
        let pattern = try? NSRegularExpression(
            pattern: #"\#(name)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
            options: [.caseInsensitive]
        )
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        guard let match = pattern?.firstMatch(in: tag, range: range) else { return nil }
        for index in 2..<match.numberOfRanges {
            if let swiftRange = Range(match.range(at: index), in: tag), !swiftRange.isEmpty {
                return String(tag[swiftRange])
            }
        }
        return nil
    }
}

enum FeedIconSchema {
    static func migrate() {
        _ = Database.shared.exec("""
        CREATE TABLE IF NOT EXISTS feed_icons (
            feed_id TEXT PRIMARY KEY,
            declared_url TEXT,
            source_url TEXT,
            file_name TEXT,
            status TEXT,
            error TEXT,
            fetched_at REAL,
            failed_at REAL
        );
        """)
    }

    struct Record {
        var declaredURL: String?
        var sourceURL: String?
        var fileName: String?
        var status: String?
        var error: String?
        var fetchedAt: Date?
        var failedAt: Date?
    }

    static func record(for feedID: UUID) -> Record? {
        try? Database.shared.read { db in
            let sql = "SELECT declared_url, source_url, file_name, status, error, fetched_at, failed_at FROM feed_icons WHERE feed_id=?"
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, feedID.uuidString)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return Record(
                declaredURL: SQL.string(statement, 0),
                sourceURL: SQL.string(statement, 1),
                fileName: SQL.string(statement, 2),
                status: SQL.string(statement, 3),
                error: SQL.string(statement, 4),
                fetchedAt: SQL.double(statement, 5).map { Date(timeIntervalSince1970: $0) },
                failedAt: SQL.double(statement, 6).map { Date(timeIntervalSince1970: $0) }
            )
        }
    }

    static func upsert(feedID: UUID, declaredURL: String?, sourceURL: String?, fileName: String?, status: String?, error: String?, fetchedAt: Date?, failedAt: Date?) {
        try? Database.shared.write { db in
            let sql = """
            INSERT INTO feed_icons(feed_id, declared_url, source_url, file_name, status, error, fetched_at, failed_at)
            VALUES(?,?,?,?,?,?,?,?)
            ON CONFLICT(feed_id) DO UPDATE SET
                declared_url=COALESCE(excluded.declared_url, feed_icons.declared_url),
                source_url=excluded.source_url,
                file_name=excluded.file_name,
                status=excluded.status,
                error=excluded.error,
                fetched_at=excluded.fetched_at,
                failed_at=excluded.failed_at
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, feedID.uuidString)
            SQL.bind(statement, 2, declaredURL)
            SQL.bind(statement, 3, sourceURL)
            SQL.bind(statement, 4, fileName)
            SQL.bind(statement, 5, status)
            SQL.bind(statement, 6, error)
            SQL.bind(statement, 7, fetchedAt?.timeIntervalSince1970)
            SQL.bind(statement, 8, failedAt?.timeIntervalSince1970)
            sqlite3_step(statement)
        }
    }
}

enum FeedIconLog {
    static func write(_ message: String) {
        let line = "[FeedIcon] \(message)"
        fputs(line + "\n", stderr)
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Reader", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("feed-icon-log.txt")
        let stamped = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        if let data = stamped.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: url.path) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                }
            } else {
                try? data.write(to: url)
            }
        }
    }
}

enum FeedIconProbe {
    @MainActor
    static func runIfRequested(appState: AppState) {
        guard CommandLine.arguments.contains("--test-feed-icons") else { return }
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(90)
            while (!appState.isLibraryReady || appState.feeds.isEmpty) && Date() < deadline {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            var map: [UUID: [String]] = [:]
            for article in appState.articles {
                if map[article.feedID, default: []].count < 20 {
                    map[article.feedID, default: []].append(article.url)
                }
            }
            FeedIconLog.write("probe start feeds=\(appState.feeds.count)")
            FeedIconStore.shared.resetSummary()
            for feed in appState.feeds {
                await FeedIconStore.shared.refresh(feed: feed, articleURLs: map[feed.id] ?? [], force: true)
            }
            await FeedIconStore.shared.waitForIdle(timeout: 90)
            let summary = FeedIconStore.shared.lastSummary
            FeedIconLog.write("probe finished success=\(summary.success) fail=\(summary.failed) total=\(summary.total) rate=\(summary.rateString)")
            if CommandLine.arguments.contains("--quit-after-feed-icons") {
                NSApp.terminate(nil)
            }
        }
    }
}
