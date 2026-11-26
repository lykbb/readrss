import Foundation

struct RefreshResult: Sendable {
    var fetchedFeeds: Int
    var failedFeeds: Int
    var newArticles: Int
    var failures: [FeedFailure]
}

struct FeedFailure: Sendable, Identifiable {
    var id: UUID { feedID }
    var feedID: UUID
    var title: String
    var url: String
    var reason: String
}

actor FeedRefreshService {
    static let shared = FeedRefreshService()

    private let session: URLSession
    private let limit = 6
    private var inFlight: Task<RefreshResult, Never>?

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

    func refresh(feeds: [Feed], store: LibraryStore, progress: @escaping @Sendable (String) -> Void) async -> RefreshResult {
        if let inFlight {
            return await inFlight.value
        }
        let task = Task<RefreshResult, Never> {
            await self.run(feeds: feeds, store: store, progress: progress)
        }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }

    func cancel() {
        inFlight?.cancel()
    }

    private func run(feeds: [Feed], store: LibraryStore, progress: @escaping @Sendable (String) -> Void) async -> RefreshResult {
        var fetched = 0
        var failed = 0
        var newArticles = 0
        var failures: [FeedFailure] = []
        var index = 0
        let total = feeds.count

        while index < feeds.count, !Task.isCancelled {
            let batch = Array(feeds[index..<min(index + limit, feeds.count)])
            await withTaskGroup(of: FeedOutcome.self) { group in
                for feed in batch {
                    group.addTask {
                        await self.fetch(feed)
                    }
                }
                for await outcome in group {
                    switch outcome {
                    case .success(let feed, let parsed):
                        fetched += 1
                        newArticles += store.upsert(feed: feed, parsed: parsed)
                    case .failure(let feed, let reason):
                        failed += 1
                        store.markFeed(feed, error: reason)
                        failures.append(FeedFailure(feedID: feed.id, title: feed.title, url: feed.feedURL, reason: reason))
                    }
                    progress("已刷新 \(fetched + failed)/\(total)")
                }
            }
            index += limit
        }
        return RefreshResult(fetchedFeeds: fetched, failedFeeds: failed, newArticles: newArticles, failures: failures)
    }

    private enum FeedOutcome {
        case success(Feed, ParsedFeed)
        case failure(Feed, String)
    }

    private func fetch(_ feed: Feed) async -> FeedOutcome {
        guard let url = URL(string: feed.feedURL) else {
            return .failure(feed, "地址无效")
        }
        do {
            let data = try await download(url)
            let parsed = try FeedParser.parse(data: data, responseURL: url)
            if parsed.items.isEmpty {
                return .failure(feed, "没有条目")
            }
            return .success(feed, parsed)
        } catch {
            return .failure(feed, Self.describe(error))
        }
    }

    private func download(_ url: URL) async throws -> Data {
        do {
            return try await request(url)
        } catch {
            if Task.isCancelled { throw error }
            if shouldRetry(error) {
                try await Task.sleep(for: .milliseconds(400))
                return try await request(url)
            }
            throw error
        }
    }

    private func request(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
            throw FeedError.http(http.statusCode)
        }
        if data.isEmpty {
            throw FeedError.empty
        }
        return data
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
