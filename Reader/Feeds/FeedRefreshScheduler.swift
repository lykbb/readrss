import AppKit
import Darwin
import Foundation
import Network

enum RefreshIntervalOption: Int, CaseIterable, Identifiable, Sendable {
    case minutes15 = 15
    case minutes30 = 30
    case minutes60 = 60

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .minutes15: "每 15 分钟"
        case .minutes30: "每 30 分钟"
        case .minutes60: "每小时"
        }
    }

    var timeInterval: TimeInterval { TimeInterval(rawValue * 60) }
}

@MainActor
@Observable
final class RefreshPreferences {
    static let shared = RefreshPreferences()

    private static let enabledKey = "feedAutoRefreshEnabled"
    private static let intervalKey = "feedAutoRefreshIntervalMinutes"
    private static let lastSuccessKey = "feedLastSuccessfulRefreshAt"
    private static let lastFailureCountKey = "feedLastRefreshFailureCount"
    private static let lastFailureSummaryKey = "feedLastRefreshFailureSummary"
    private static let lastAttemptKey = "feedLastRefreshAttemptAt"

    var autoRefreshEnabled: Bool {
        didSet { UserDefaults.standard.set(autoRefreshEnabled, forKey: Self.enabledKey) }
    }

    var intervalMinutes: Int {
        didSet { UserDefaults.standard.set(intervalMinutes, forKey: Self.intervalKey) }
    }

    var lastSuccessfulRefreshAt: Date? {
        didSet {
            if let lastSuccessfulRefreshAt {
                UserDefaults.standard.set(lastSuccessfulRefreshAt.timeIntervalSince1970, forKey: Self.lastSuccessKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.lastSuccessKey)
            }
        }
    }

    var lastAttemptAt: Date? {
        didSet {
            if let lastAttemptAt {
                UserDefaults.standard.set(lastAttemptAt.timeIntervalSince1970, forKey: Self.lastAttemptKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.lastAttemptKey)
            }
        }
    }

    var lastFailureCount: Int {
        didSet { UserDefaults.standard.set(lastFailureCount, forKey: Self.lastFailureCountKey) }
    }

    var lastFailureSummary: String {
        didSet { UserDefaults.standard.set(lastFailureSummary, forKey: Self.lastFailureSummaryKey) }
    }

    var interval: RefreshIntervalOption {
        get { RefreshIntervalOption(rawValue: intervalMinutes) ?? .minutes15 }
        set { intervalMinutes = newValue.rawValue }
    }

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.enabledKey) == nil {
            autoRefreshEnabled = true
        } else {
            autoRefreshEnabled = defaults.bool(forKey: Self.enabledKey)
        }
        let storedInterval = defaults.integer(forKey: Self.intervalKey)
        intervalMinutes = RefreshIntervalOption(rawValue: storedInterval)?.rawValue ?? RefreshIntervalOption.minutes15.rawValue
        if let timestamp = defaults.object(forKey: Self.lastSuccessKey) as? Double {
            lastSuccessfulRefreshAt = Date(timeIntervalSince1970: timestamp)
        } else {
            lastSuccessfulRefreshAt = nil
        }
        if let timestamp = defaults.object(forKey: Self.lastAttemptKey) as? Double {
            lastAttemptAt = Date(timeIntervalSince1970: timestamp)
        } else {
            lastAttemptAt = nil
        }
        lastFailureCount = defaults.integer(forKey: Self.lastFailureCountKey)
        lastFailureSummary = defaults.string(forKey: Self.lastFailureSummaryKey) ?? ""
    }

    func record(result: RefreshResult) {
        lastAttemptAt = Date()
        if result.fetchedFeeds > 0 {
            lastSuccessfulRefreshAt = lastAttemptAt
        }
        lastFailureCount = result.failedFeeds
        if result.failedFeeds == 0 {
            lastFailureSummary = ""
        } else {
            let names = result.failures.prefix(3).map(\.title)
            let more = result.failedFeeds > names.count ? " 等" : ""
            lastFailureSummary = names.joined(separator: "、") + more
        }
    }

    var lastSuccessText: String {
        guard let lastSuccessfulRefreshAt else { return "尚未成功刷新" }
        return DisplayDate.list(lastSuccessfulRefreshAt)
    }

    var failureText: String {
        if lastFailureCount == 0 {
            return "没有失败的订阅源"
        }
        if lastFailureSummary.isEmpty {
            return "\(lastFailureCount) 个订阅源上次刷新失败"
        }
        return "\(lastFailureCount) 个订阅源上次刷新失败：\(lastFailureSummary)"
    }
}

@MainActor
final class FeedRefreshScheduler {
    static let shared = FeedRefreshScheduler()

    private weak var appState: AppState?
    private var timer: Timer?
    private var pathMonitor: NWPathMonitor?
    private var pathQueue: DispatchQueue?
    private var lastPathSatisfied = true
    private var observers: [NSObjectProtocol] = []
    private var started = false

    private init() {}

    func start(appState: AppState) {
        self.appState = appState
        guard !started else {
            reschedule()
            consider(reason: "launch")
            return
        }
        started = true
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.consider(reason: "wake")
                }
            }
        )
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.consider(reason: "foreground")
                }
            }
        )
        observers.append(
            NotificationCenter.default.addObserver(
                forName: .NSCalendarDayChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.appState?.calendarDayDidChange()
                }
            }
        )
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "dev.local.Reader.feed-path")
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.pathChanged(path)
            }
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
        pathQueue = queue
        lastPathSatisfied = true
        reschedule()
        consider(reason: "launch")
    }

    func reschedule() {
        timer?.invalidate()
        timer = nil
        guard RefreshPreferences.shared.autoRefreshEnabled else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.consider(reason: "timer")
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func consider(reason: String, force: Bool = false) {
        guard let appState else { return }
        guard !Self.shouldSkipForExercise else { return }
        guard RefreshPreferences.shared.autoRefreshEnabled || force else { return }
        guard !appState.isRefreshing else { return }
        if !force, !shouldRefreshNow() { return }
        appState.refresh(reason: .automatic)
    }

    func shouldRefreshNow(at now: Date = .now) -> Bool {
        let preferences = RefreshPreferences.shared
        guard preferences.autoRefreshEnabled else { return false }
        let last = preferences.lastAttemptAt ?? preferences.lastSuccessfulRefreshAt
        guard let last else { return true }
        return now.timeIntervalSince(last) >= preferences.interval.timeInterval
    }

    private func pathChanged(_ path: NWPath) {
        let satisfied = path.status == .satisfied
        let recovered = satisfied && !lastPathSatisfied
        lastPathSatisfied = satisfied
        if recovered {
            consider(reason: "network")
        }
    }

    static var shouldSkipForExercise: Bool {
        let args = CommandLine.arguments
        return args.contains("--exercise-article-switch")
            || args.contains("--exercise-feed-refresh")
            || args.contains("--exercise-content-pipeline")
            || args.contains("--exercise-typography")
            || args.contains("--exercise-split-drag")
            || args.contains("--exercise-player-isolation")
            || args.contains("--exercise-login-restore")
            || args.contains("--exercise-video-module")
            || args.contains("--exercise-video-layout")
            || args.contains("--exercise-captions")
            || args.contains("--exercise-original-load")
            || args.contains("--exercise-t329")
            || args.contains("--test-library-management")
            || args.contains("--test-feed-icons")
            || args.contains("--test-youtube-player")
            || args.contains("--quit-after-screenshot")
    }
}

@MainActor
enum FeedRefreshExercise {
    private static var didRun = false

    static func runIfNeeded(appState: AppState) {
        guard CommandLine.arguments.contains("--exercise-feed-refresh") else { return }
        guard !didRun else { return }
        didRun = true
        let quit = CommandLine.arguments.contains("--quit-after-exercise")
        Task { @MainActor in
            let report = await run(appState: appState)
            FileHandle.standardError.write(Data((report + "\n").utf8))
            if let index = CommandLine.arguments.firstIndex(of: "--feed-refresh-report"),
               CommandLine.arguments.indices.contains(index + 1) {
                try? report.write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]), atomically: true, encoding: .utf8)
            }
            let fallback = FileManager.default.temporaryDirectory.appendingPathComponent("feed-refresh-exercise.txt")
            try? report.write(to: fallback, atomically: true, encoding: .utf8)
            if quit {
                try? await Task.sleep(nanoseconds: 200_000_000)
                NSApp.terminate(nil)
            }
        }
    }

    private static func run(appState: AppState) async -> String {
        var lines: [String] = ["FeedRefreshExercise start"]
        var failed = 0
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !appState.isLibraryReady {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let feeds = appState.feeds.filter { LibraryImport.isNetworkFeed($0) }
        lines.append("library feeds=\(feeds.count) articles=\(appState.articles.count)")
        if feeds.count < 50 || appState.articles.count < 5000 {
            failed += 1
            lines.append("library-size FAIL feeds=\(feeds.count) articles=\(appState.articles.count)")
        } else {
            lines.append("library-size PASS")
        }

        let interval = RefreshPreferences.shared.interval.timeInterval
        let stale = FeedRefreshScheduler.shared.shouldRefreshNow()
        lines.append("launch-due \(stale ? "yes" : "no") interval=\(Int(interval))s lastSuccess=\(RefreshPreferences.shared.lastSuccessText)")

        let selected = appState.selectedArticleID
        let cacheBefore = selected.map { appState.debugHasBody($0) } ?? false
        let memoryBefore = residentMemoryBytes()
        let usageBefore = cpuUsage()
        let started = Date()
        await appState.refreshAndWait(reason: .manual)
        let duration = Date().timeIntervalSince(started)
        let memoryAfter = residentMemoryBytes()
        let usageAfter = cpuUsage()
        let result = appState.lastRefreshResult

        lines.append(
            "manual-refresh fetched=\(result?.fetchedFeeds ?? -1) notModified=\(result?.notModifiedFeeds ?? -1) failed=\(result?.failedFeeds ?? -1) skipped=\(result?.skippedFeeds ?? -1) new=\(result?.newArticles ?? -1) duration=\(String(format: "%.2f", duration))s"
        )
        lines.append(
            "resource rss-before=\(formatBytes(memoryBefore)) rss-after=\(formatBytes(memoryAfter)) delta=\(formatBytes(Int64(memoryAfter) - Int64(memoryBefore))) cpu-user=\(String(format: "%.2f", usageAfter.user - usageBefore.user))s cpu-system=\(String(format: "%.2f", usageAfter.system - usageBefore.system))s"
        )
        if appState.selectedArticleID != selected {
            failed += 1
            lines.append("selection FAIL changed during refresh")
        } else {
            lines.append("selection PASS")
        }
        if let selected, cacheBefore, !appState.debugHasBody(selected) {
            failed += 1
            lines.append("body-cache FAIL cleared selected article body")
        } else {
            lines.append("body-cache PASS")
        }

        let secondStart = Date()
        await appState.refreshAndWait(reason: .manual)
        let secondDuration = Date().timeIntervalSince(secondStart)
        let second = appState.lastRefreshResult
        lines.append(
            "second-refresh fetched=\(second?.fetchedFeeds ?? -1) notModified=\(second?.notModifiedFeeds ?? -1) failed=\(second?.failedFeeds ?? -1) new=\(second?.newArticles ?? -1) duration=\(String(format: "%.2f", secondDuration))s"
        )
        if RefreshPreferences.shared.lastSuccessfulRefreshAt == nil {
            failed += 1
            lines.append("status FAIL missing last success")
        } else {
            lines.append("status lastSuccess=\(RefreshPreferences.shared.lastSuccessText) failures=\(RefreshPreferences.shared.failureText)")
        }

        // 刚刷新成功后，定时器按间隔不应立即再刷。
        if FeedRefreshScheduler.shared.shouldRefreshNow() {
            failed += 1
            lines.append("interval-gate FAIL would refresh again immediately")
        } else {
            lines.append("interval-gate PASS")
        }

        lines.append("FeedRefreshExercise done failed=\(failed)")
        return lines.joined(separator: "\n")
    }

    private static func residentMemoryBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return UInt64(info.resident_size)
    }

    private static func cpuUsage() -> (user: Double, system: Double) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return (timevalSeconds(usage.ru_utime), timevalSeconds(usage.ru_stime))
    }

    private static func timevalSeconds(_ value: timeval) -> Double {
        Double(value.tv_sec) + Double(value.tv_usec) / 1_000_000
    }

    private static func formatBytes(_ value: UInt64) -> String {
        String(format: "%.1fMB", Double(value) / 1_048_576)
    }

    private static func formatBytes(_ value: Int64) -> String {
        String(format: "%+.1fMB", Double(value) / 1_048_576)
    }
}

