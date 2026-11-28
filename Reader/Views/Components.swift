import AppKit
import CryptoKit
import SwiftUI

struct UnreadDot: View {
    var isUnread: Bool
    var inverted: Bool = false

    var body: some View {
        Circle()
            .fill(isUnread ? (inverted ? Color.white : Color.accentColor) : Color.clear)
            .frame(width: ReaderTheme.unreadDot, height: ReaderTheme.unreadDot)
            .aspectRatio(1, contentMode: .fit)
            .fixedSize()
    }
}

struct SourceBadge: View {
    let feed: Feed
    var size: CGFloat = ReaderTheme.sourceBadge

    private var corner: CGFloat {
        size >= 22 ? 6 : ReaderTheme.sourceBadgeCorner
    }

    var body: some View {
        let icon = FeedIconStore.shared.image(for: feed)
        ZStack {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Text(feed.monogram)
                    .font(.system(size: size >= 22 ? 12 : 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(feed.badgeColor)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .aspectRatio(1, contentMode: .fit)
        .fixedSize()
        .clipped()
        .accessibilityLabel(feed.title)
    }
}

struct MockCoverView: View {
    let cover: MockCover

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: ReaderTheme.coverCorner, style: .continuous)
                    .fill(cover.color)
                Image(systemName: cover.symbolName)
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16 / 9, contentMode: .fit)
            Text(cover.caption)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }
}

struct EmptyPane: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct OpenOriginalButton: View {
    var url: String
    var compact: Bool = false
    var action: () -> Void

    private var enabled: Bool {
        let raw = url.trimmingCharacters(in: .whitespacesAndNewlines)
        return !raw.isEmpty && URL(string: raw) != nil
    }

    var body: some View {
        Button(action: action) {
            Label("打开原文", systemImage: "safari")
                .font(.system(size: compact ? 12 : 13, weight: .medium))
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
        .disabled(!enabled)
        .help(enabled ? "在浏览器中打开原文" : "这篇文章没有原文地址")
        .fixedSize()
    }
}


struct ArticleImageBlock: View {
    let url: String
    let caption: String
    var referer: String = ""

    @State private var image: NSImage?
    @State private var failed = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else if failed {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
            if !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            await load()
        }
    }

    private func load() async {
        failed = false
        guard let remote = URL(string: url) else {
            image = nil
            failed = true
            return
        }
        if let cached = ImageFetcher.shared.memoryCached(remote) {
            image = cached
            return
        }
        do {
            let loaded = try await ImageFetcher.shared.image(for: remote, referer: referer)
            image = loaded
            failed = loaded == nil
        } catch {
            failed = true
        }
    }
}

enum ImageFetcher {
    static let shared = ImageSession()
}

/// 正文图片缓存：内存 + 应用容器内磁盘，默认上限 250MB，按最近使用淘汰。
/// 只为正在阅读、刚看过、以及当前列表即将看到的少量文章预取，不会把整个库的图片都下载下来。
final class ImageSession: @unchecked Sendable {
    static let defaultLimitBytes: Int64 = 250 * 1024 * 1024
    static let nearbyListLimit = 8
    static let imagesPerArticle = 6

    private let limitBytes: Int64
    private let session: URLSession
    private let memory = NSCache<NSURL, NSImage>()
    private let folder: URL
    private let indexURL: URL
    private let lock = NSLock()
    private var records: [String: Record] = [:]
    private var inflight: [String: Task<NSImage?, Error>] = [:]
    private var activeVisible = 0
    private var activePrefetch = 0
    private let maxVisible = 4
    private let maxPrefetch = 2
    private var failures: [String: Date] = [:]
    private var indexDirty = false

    private struct Record: Codable {
        var fileName: String
        var bytes: Int64
        var accessedAt: TimeInterval
    }

    var directoryURL: URL { folder }

    init(limitBytes: Int64 = ImageSession.defaultLimitBytes) {
        self.limitBytes = limitBytes
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Reader", isDirectory: true)
            .appendingPathComponent("ArticleImages", isDirectory: true)
        folder = support
        indexURL = support.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 0)
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.4 Safari/605.1.15",
            "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8"
        ]
        session = URLSession(configuration: configuration)
        memory.countLimit = 80
        memory.totalCostLimit = 32 * 1024 * 1024
        lock.lock()
        loadIndexLocked()
        lock.unlock()
    }

    func memoryCached(_ url: URL) -> NSImage? {
        if let image = memory.object(forKey: url as NSURL) {
            touch(url)
            return image
        }
        return nil
    }

    func hasDiskCache(_ url: URL) -> Bool {
        let key = Self.key(for: url)
        return syncLock { records[key] != nil }
    }

    /// 仅查内存缓存。磁盘读取与解码必须走 `image(for:)`，避免在主线程做 I/O。
    func cached(_ url: URL) -> NSImage? {
        memoryCached(url)
    }

    enum LoadPriority: Sendable {
        case visible
        case prefetch
    }

    func image(for url: URL, referer: String, priority: LoadPriority = .visible, force: Bool = false) async throws -> NSImage? {
        if let image = memoryCached(url) { return image }
        let key = Self.key(for: url)
        if force { clearFailure(key) }
        let task = scheduledDownload(url: url, referer: referer, key: key, priority: priority, force: force)
        defer { clearInflight(key) }
        return try await task.value
    }

    func retry(_ url: URL, referer: String) async throws -> NSImage? {
        try await image(for: url, referer: referer, priority: .visible, force: true)
    }

    func clearFailure(_ url: URL) {
        clearFailure(Self.key(for: url))
    }

    /// 小范围预取：调用方只应传入当前文章、最近阅读和当前列表即将看到的条目。
    func prefetch(_ items: [(URL, String)]) async {
        var unique: [(URL, String)] = []
        var seen = Set<String>()
        for item in items {
            let key = Self.key(for: item.0)
            if seen.contains(key) { continue }
            seen.insert(key)
            if memoryCached(item.0) != nil || hasDiskCache(item.0) { continue }
            unique.append(item)
        }
        guard !unique.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for item in unique {
                group.addTask {
                    _ = try? await self.image(for: item.0, referer: item.1, priority: .prefetch)
                }
            }
        }
        persistIndexIfNeeded()
    }

    var usageBytes: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return records.values.reduce(0) { $0 + $1.bytes }
    }

    private func download(url: URL, referer: String, key: String, force: Bool) async throws -> NSImage? {
        let trimmed = referer.trimmingCharacters(in: .whitespacesAndNewlines)
        if let result = try await fetchImageData(url: url, referer: trimmed) {
            store(data: result.data, image: result.image, url: url, key: key)
            return result.image
        }
        // 带 Referer 失败时再试一次不带 Referer，避开一部分防盗链。
        if !trimmed.isEmpty, let result = try await fetchImageData(url: url, referer: "") {
            store(data: result.data, image: result.image, url: url, key: key)
            return result.image
        }
        noteFailure(key)
        return nil
    }

    private func fetchImageData(url: URL, referer: String) async throws -> (data: Data, image: NSImage)? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        if let refererURL = URL(string: referer), !referer.isEmpty {
            request.setValue(refererURL.absoluteString, forHTTPHeaderField: "Referer")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
            return nil
        }
        guard !data.isEmpty else { return nil }
        return await Self.decodeImage(data)
    }

    private static func decodeImage(_ data: Data) async -> (data: Data, image: NSImage)? {
        await Task.detached(priority: .userInitiated) {
            guard let image = NSImage(data: data), image.isValid, image.size.width > 0, image.size.height > 0 else {
                return nil
            }
            return (data, image)
        }.value
    }

    private func loadDiskCachedAsync(_ url: URL) async -> NSImage? {
        if let image = memoryCached(url) { return image }
        let key = Self.key(for: url)
        let file: URL? = syncLock {
            records[key].map { folder.appendingPathComponent($0.fileName) }
        }
        guard let file else { return nil }
        let loaded = await Task.detached(priority: .userInitiated) { () -> (NSImage, Int)? in
            guard let data = try? Data(contentsOf: file), let image = NSImage(data: data), image.isValid else {
                return nil
            }
            return (image, data.count)
        }.value
        guard let loaded else {
            syncLock {
                records.removeValue(forKey: key)
                indexDirty = true
            }
            return nil
        }
        memory.setObject(loaded.0, forKey: url as NSURL, cost: loaded.1)
        touch(url)
        return loaded.0
    }

    private func store(data: Data, image: NSImage, url: URL, key: String) {
        let name = key + Self.fileExtension(data)
        let file = folder.appendingPathComponent(name)
        try? data.write(to: file, options: .atomic)
        memory.setObject(image, forKey: url as NSURL, cost: data.count)
        lock.lock()
        records[key] = Record(fileName: name, bytes: Int64(data.count), accessedAt: Date().timeIntervalSince1970)
        evictIfNeededLocked()
        indexDirty = true
        let total = records.values.reduce(Int64(0)) { $0 + $1.bytes }
        lock.unlock()
        persistIndexIfNeeded()
        let megabytes = Double(total) / (1024 * 1024)
        fputs("[ArticleImage] stored bytes=\(data.count) total=\(String(format: "%.1f", megabytes))MB url=\(url.absoluteString)\n", stderr)
    }

    private func touch(_ url: URL) {
        let key = Self.key(for: url)
        lock.lock()
        records[key]?.accessedAt = Date().timeIntervalSince1970
        indexDirty = true
        lock.unlock()
    }

    private func noteFailure(_ key: String) {
        lock.lock()
        failures[key] = Date()
        lock.unlock()
    }

    private func clearFailure(_ key: String) {
        lock.lock()
        failures.removeValue(forKey: key)
        lock.unlock()
    }

    private func evictIfNeededLocked() {
        var total = records.values.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > limitBytes else { return }
        let target = (limitBytes * 85) / 100
        let ordered = records.sorted { $0.value.accessedAt < $1.value.accessedAt }
        for (key, record) in ordered {
            if total <= target { break }
            let file = folder.appendingPathComponent(record.fileName)
            try? FileManager.default.removeItem(at: file)
            records.removeValue(forKey: key)
            total -= record.bytes
            indexDirty = true
        }
        fputs(String(format: "[ArticleImage] evicted to %.1fMB (limit %.0fMB)\n", Double(total) / (1024 * 1024), Double(limitBytes) / (1024 * 1024)), stderr)
    }

    private func scheduledDownload(url: URL, referer: String, key: String, priority: LoadPriority, force: Bool) -> Task<NSImage?, Error> {
        syncLock {
            if !force, let existing = inflight[key] {
                return existing
            }
            let task = Task<NSImage?, Error> { [weak self] in
                guard let self else { return nil }
                if !force, let disk = await self.loadDiskCachedAsync(url) {
                    return disk
                }
                if !force && self.isCoolingDown(key, priority: priority) {
                    return nil
                }
                await self.acquire(priority)
                defer { self.release(priority) }
                return try await self.download(url: url, referer: referer, key: key, force: force)
            }
            inflight[key] = task
            return task
        }
    }

    private func isCoolingDown(_ key: String, priority: LoadPriority) -> Bool {
        syncLock {
            guard let failedAt = failures[key] else { return false }
            let elapsed = Date().timeIntervalSince(failedAt)
            // 预取继续遵守 6 小时冷却；正文里可见的图片 2 分钟后可自动再试，用户点重试则强制忽略。
            let window: TimeInterval = priority == .prefetch ? 6 * 60 * 60 : 2 * 60
            return elapsed < window
        }
    }

    private func clearInflight(_ key: String) {
        syncLock { inflight[key] = nil }
    }

    private func syncLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func acquire(_ priority: LoadPriority) async {
        while true {
            if tryAcquire(priority) { return }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    private func tryAcquire(_ priority: LoadPriority) -> Bool {
        syncLock {
            switch priority {
            case .visible:
                if activeVisible < maxVisible {
                    activeVisible += 1
                    return true
                }
            case .prefetch:
                if activePrefetch < maxPrefetch {
                    activePrefetch += 1
                    return true
                }
            }
            return false
        }
    }

    private func release(_ priority: LoadPriority) {
        lock.lock()
        switch priority {
        case .visible:
            activeVisible = max(0, activeVisible - 1)
        case .prefetch:
            activePrefetch = max(0, activePrefetch - 1)
        }
        lock.unlock()
    }

    private func loadIndexLocked() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([String: Record].self, from: data) else { return }
        var existing: [String: Record] = [:]
        for (key, record) in decoded {
            let file = folder.appendingPathComponent(record.fileName)
            if FileManager.default.fileExists(atPath: file.path) {
                existing[key] = record
            }
        }
        records = existing
    }

    private func persistIndexIfNeeded() {
        lock.lock()
        guard indexDirty else {
            lock.unlock()
            return
        }
        indexDirty = false
        let snapshot = records
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private static func key(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func fileExtension(_ data: Data) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return ".png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return ".jpg" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return ".gif" }
        if data.count >= 12, data[0...3] == Data("RIFF".utf8), data[8...11] == Data("WEBP".utf8) { return ".webp" }
        return ".img"
    }
}

struct SnapshotImageBlock: View {
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
                .frame(maxWidth: .infinity, minHeight: 90)
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
            if !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
