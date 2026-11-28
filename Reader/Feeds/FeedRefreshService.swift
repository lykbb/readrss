import Foundation

struct RefreshResult: Sendable {
    var fetchedFeeds: Int
    var notModifiedFeeds: Int
    var failedFeeds: Int
    var skippedFeeds: Int
    var newArticles: Int
    var newArticleIDs: [UUID]
    var updatedFeeds: [FeedRefreshUpdate]
    var failures: [FeedFailure]
    var duration: TimeInterval
}

struct FeedRefreshUpdate: Sendable {
    var feedID: UUID
    var siteURL: String?
    var lastRefreshedAt: Date?
    var lastError: String?
    var etag: String?
    var lastModified: String?
    var refreshFailures: Int
    var refreshFailedAt: Date?
}

struct FeedFailure: Sendable, Identifiable {
    var id: UUID { feedID }
    var feedID: UUID
    var title: String
    var url: String
    var reason: String
}

enum RefreshTrigger: String, Sendable {
    case manual
    case automatic
}

actor FeedRefreshService {
    static let shared = FeedRefreshService()

    private let session: URLSession
    private let limit = 6
    private var inFlight: Task<RefreshResult, Never>?
    private var pending: [Feed] = []
    private var pendingRespectBackoff = true

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 25
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Reader/0.1 (macOS; RSS Reader)",
            "Accept": "application/atom+xml, application/rss+xml, application/feed+json, application/json, application/xml, text/xml, */*"
        ]
        session = URLSession(configuration: configuration)
    }

    func refresh(
        feeds: [Feed],
        store: LibraryStore,
        respectBackoff: Bool,
        progress: @escaping @Sendable (String) -> Void
    ) async -> RefreshResult {
        if inFlight != nil {
            mergePending(feeds, respectBackoff: respectBackoff)
            return await inFlight!.value
        }
        let task = Task<RefreshResult, Never> {
            var combined = RefreshResult(
                fetchedFeeds: 0,
                notModifiedFeeds: 0,
                failedFeeds: 0,
                skippedFeeds: 0,
                newArticles: 0,
                newArticleIDs: [],
                updatedFeeds: [],
                failures: [],
                duration: 0
            )
            var next = feeds
            var useBackoff = respectBackoff
            let started = Date()
            repeat {
                let result = await self.run(feeds: next, store: store, respectBackoff: useBackoff, progress: progress)
                combined = Self.merge(combined, result)
                let leftover = self.takePending()
                next = leftover.feeds
                useBackoff = leftover.respectBackoff
            } while !next.isEmpty && !Task.isCancelled
            combined.duration = Date().timeIntervalSince(started)
            return combined
        }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }

    func cancel() {
        inFlight?.cancel()
        pending = []
    }

    static func backoffInterval(failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        let minutes = min(60, 1 << min(failures - 1, 6))
        return TimeInterval(minutes * 60)
    }

    static func isInBackoff(_ feed: Feed, now: Date = .now) -> Bool {
        guard feed.refreshFailures > 0, let failedAt = feed.refreshFailedAt ?? nil else {
            return false
        }
        return now < failedAt.addingTimeInterval(backoffInterval(failures: feed.refreshFailures))
    }

    private func mergePending(_ feeds: [Feed], respectBackoff: Bool) {
        var seen = Set(pending.map(\.id))
        for feed in feeds where seen.insert(feed.id).inserted {
            pending.append(feed)
        }
        if !respectBackoff {
            pendingRespectBackoff = false
        }
    }

    private func takePending() -> (feeds: [Feed], respectBackoff: Bool) {
        let feeds = pending
        let backoff = pendingRespectBackoff
        pending = []
        pendingRespectBackoff = true
        return (feeds, backoff)
    }

    private func run(
        feeds: [Feed],
        store: LibraryStore,
        respectBackoff: Bool,
        progress: @escaping @Sendable (String) -> Void
    ) async -> RefreshResult {
        var fetched = 0
        var notModified = 0
        var failed = 0
        var skipped = 0
        var newArticleIDs: [UUID] = []
        var updates: [FeedRefreshUpdate] = []
        var failures: [FeedFailure] = []
        let now = Date()
        let due: [Feed]
        if respectBackoff {
            let split = feeds.reduce(into: (due: [Feed](), skipped: [Feed]())) { result, feed in
                if Self.isInBackoff(feed, now: now) {
                    result.skipped.append(feed)
                } else {
                    result.due.append(feed)
                }
            }
            due = split.due
            skipped = split.skipped.count
        } else {
            due = feeds
        }

        var index = 0
        let total = due.count
        while index < due.count, !Task.isCancelled {
            let batch = Array(due[index..<min(index + limit, due.count)])
            await withTaskGroup(of: FeedOutcome.self) { group in
                for feed in batch {
                    group.addTask {
                        await self.fetch(feed)
                    }
                }
                for await outcome in group {
                    switch outcome {
                    case .notModified(let feed, let etag, let lastModified):
                        fetched += 1
                        notModified += 1
                        store.markFeedNotModified(feed, etag: etag, lastModified: lastModified)
                        updates.append(
                            FeedRefreshUpdate(
                                feedID: feed.id,
                                siteURL: feed.siteURL,
                                lastRefreshedAt: Date(),
                                lastError: nil,
                                etag: etag ?? feed.etag,
                                lastModified: lastModified ?? feed.lastModified,
                                refreshFailures: 0,
                                refreshFailedAt: nil
                            )
                        )
                    case .success(let feed, let parsed, let etag, let lastModified):
                        fetched += 1
                        let ids = store.upsert(feed: feed, parsed: parsed, etag: etag, lastModified: lastModified)
                        newArticleIDs.append(contentsOf: ids)
                        updates.append(
                            FeedRefreshUpdate(
                                feedID: feed.id,
                                siteURL: parsed.siteURL ?? feed.siteURL,
                                lastRefreshedAt: Date(),
                                lastError: nil,
                                etag: etag,
                                lastModified: lastModified,
                                refreshFailures: 0,
                                refreshFailedAt: nil
                            )
                        )
                    case .failure(let feed, let reason):
                        failed += 1
                        store.markFeed(feed, error: reason)
                        failures.append(FeedFailure(feedID: feed.id, title: feed.title, url: feed.feedURL, reason: reason))
                        updates.append(
                            FeedRefreshUpdate(
                                feedID: feed.id,
                                siteURL: feed.siteURL,
                                lastRefreshedAt: feed.lastRefreshedAt,
                                lastError: reason,
                                etag: feed.etag,
                                lastModified: feed.lastModified,
                                refreshFailures: feed.refreshFailures + 1,
                                refreshFailedAt: Date()
                            )
                        )
                    }
                    progress("已刷新 \(fetched + failed)/\(total)")
                }
            }
            index += limit
        }
        return RefreshResult(
            fetchedFeeds: fetched,
            notModifiedFeeds: notModified,
            failedFeeds: failed,
            skippedFeeds: skipped,
            newArticles: newArticleIDs.count,
            newArticleIDs: newArticleIDs,
            updatedFeeds: updates,
            failures: failures,
            duration: 0
        )
    }

    private enum FeedOutcome {
        case success(Feed, ParsedFeed, String?, String?)
        case notModified(Feed, String?, String?)
        case failure(Feed, String)
    }

    private func fetch(_ feed: Feed) async -> FeedOutcome {
        guard let url = URL(string: feed.feedURL) else {
            return .failure(feed, "地址无效")
        }
        do {
            switch try await download(url, feed: feed) {
            case .notModified(let etag, let lastModified):
                return .notModified(feed, etag, lastModified)
            case .data(let data, let etag, let lastModified):
                let parsed = try FeedParser.parse(data: data, responseURL: url)
                if parsed.items.isEmpty {
                    return .failure(feed, "没有条目")
                }
                return .success(feed, parsed, etag, lastModified)
            }
        } catch {
            return .failure(feed, Self.describe(error))
        }
    }

    private enum Download {
        case notModified(String?, String?)
        case data(Data, String?, String?)
    }

    private func download(_ url: URL, feed: Feed) async throws -> Download {
        do {
            return try await request(url, feed: feed)
        } catch {
            if Task.isCancelled { throw error }
            if shouldRetry(error) {
                try await Task.sleep(for: .milliseconds(400))
                return try await request(url, feed: feed)
            }
            throw error
        }
    }

    private func request(_ url: URL, feed: Feed) async throws -> Download {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        if let etag = feed.etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified = feed.lastModified, !lastModified.isEmpty {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        let etag = header(http, "Etag") ?? header(http, "ETag")
        let lastModified = header(http, "Last-Modified")
        if let http, http.statusCode == 304 {
            return .notModified(etag, lastModified)
        }
        if let http, !(200..<400).contains(http.statusCode) {
            throw FeedError.http(http.statusCode)
        }
        if data.isEmpty {
            throw FeedError.empty
        }
        return .data(data, etag, lastModified)
    }

    private func header(_ response: HTTPURLResponse?, _ name: String) -> String? {
        guard let response else { return nil }
        if let value = response.value(forHTTPHeaderField: name)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            return value
        }
        return nil
    }

    private func shouldRetry(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost:
                return true
            default:
                return false
            }
        }
        return false
    }

    private static func merge(_ lhs: RefreshResult, _ rhs: RefreshResult) -> RefreshResult {
        var merged = lhs
        merged.fetchedFeeds += rhs.fetchedFeeds
        merged.notModifiedFeeds += rhs.notModifiedFeeds
        merged.failedFeeds += rhs.failedFeeds
        merged.skippedFeeds += rhs.skippedFeeds
        merged.newArticles += rhs.newArticles
        merged.newArticleIDs.append(contentsOf: rhs.newArticleIDs)
        merged.updatedFeeds.append(contentsOf: rhs.updatedFeeds)
        merged.failures.append(contentsOf: rhs.failures)
        return merged
    }

    static func describe(_ error: Error) -> String {
        if let feed = error as? FeedError {
            return feed.localizedDescription
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "请求超时"
            case .cannotFindHost: return "找不到主机"
            case .cannotConnectToHost: return "无法连接"
            case .notConnectedToInternet: return "无网络连接"
            case .appTransportSecurityRequiresSecureConnection: return "不安全的连接被拦截"
            case .cancelled: return "已取消"
            default: return urlError.localizedDescription
            }
        }
        return error.localizedDescription
    }
}
