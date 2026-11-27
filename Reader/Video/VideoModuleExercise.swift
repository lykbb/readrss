import AppKit
import Foundation
import Darwin
import WebKit

@MainActor
enum VideoModuleExercise {
    private static var didRun = false

    static func runIfNeeded(appState: AppState) {
        guard CommandLine.arguments.contains("--exercise-video-module") else { return }
        guard !didRun else { return }
        didRun = true
        let quit = CommandLine.arguments.contains("--quit-after-exercise")
        Task { @MainActor in
            let report = await run(appState: appState)
            log(report)
            writeReport(report)
            if quit {
                try? await Task.sleep(nanoseconds: 200_000_000)
                NSApp.terminate(nil)
            }
        }
    }

    private static func run(appState: AppState) async -> String {
        var lines: [String] = ["VideoModuleExercise start"]
        var failed = 0

        let isolation = PlayerIntegrityExercise.testIsolation()
        if isolation.isEmpty {
            lines.append("isolation PASS")
        } else {
            failed += 1
            lines.append("isolation FAIL \(isolation.joined(separator: "; "))")
        }

        let switchErrors = testSwitchTwentyTimes()
        if switchErrors.isEmpty {
            lines.append("switch-20 PASS")
        } else {
            failed += 1
            lines.append("switch-20 FAIL \(switchErrors.joined(separator: "; "))")
        }

        let layoutErrors = testLayoutDoesNotReload()
        if layoutErrors.isEmpty {
            lines.append("layout-resize-no-reload PASS")
        } else {
            failed += 1
            lines.append("layout-resize-no-reload FAIL \(layoutErrors.joined(separator: "; "))")
        }

        let memoryBefore = residentMemoryBytes()
        let fullscreenErrors = testFullscreenBindTwentyTimes()
        let memoryAfterFullscreen = residentMemoryBytes()
        if fullscreenErrors.isEmpty {
            lines.append("fullscreen-20 PASS")
        } else {
            failed += 1
            lines.append("fullscreen-20 FAIL \(fullscreenErrors.joined(separator: "; "))")
        }
        lines.append(
            "memory fullscreen cycle before=\(formatBytes(memoryBefore)) after=\(formatBytes(memoryAfterFullscreen)) delta=\(formatBytes(Int64(memoryAfterFullscreen) - Int64(memoryBefore)))"
        )

        let restoreErrors = testStoreRestore()
        if restoreErrors.isEmpty {
            lines.append("store-restore PASS")
        } else {
            failed += 1
            lines.append("store-restore FAIL \(restoreErrors.joined(separator: "; "))")
        }

        let beforeRows = VideoStore.shared.loadAll()
        lines.append("library videos before repair=\(beforeRows.count)")
        for item in beforeRows {
            lines.append(
                "  stored \(item.platform.rawValue) \(item.videoID) duration=\(describe(item.durationSeconds)) position=\(String(format: "%.3f", item.playbackPosition)) title=\(item.title)"
            )
        }
        let repairs = await appState.refreshVideoMetadataFromSource()
        for repair in repairs {
            let previous = describe(repair.previousDuration)
            let source = describe(repair.sourceDuration)
            let flag = repair.didUpdateDuration || repair.didUpdateTitle ? "updated" : "unchanged"
            lines.append(
                "  source \(repair.platform) \(repair.videoID) previous=\(previous) source=\(source) \(flag) title=\(repair.title)"
            )
            if repair.sourceDuration == nil {
                lines.append("  warning source duration missing for \(repair.videoID)")
            }
        }
        let afterRows = VideoStore.shared.loadAll()
        let durationGroups = Dictionary(grouping: afterRows.compactMap(\.durationSeconds)) { Int($0.rounded()) }
        if let leaked = durationGroups.first(where: { $0.value.count > 1 && $0.key == 5926 }) {
            failed += 1
            lines.append("duration-isolation FAIL still share duration 5926 count=\(leaked.value.count)")
        } else {
            lines.append("duration-isolation PASS stored durations no longer share leaked 5926")
        }

        let webkit = webKitProcessSummary()
        if !webkit.isEmpty {
            lines.append("webkit processes: \(webkit)")
        }

        lines.append("VideoModuleExercise done failed=\(failed)")
        return lines.joined(separator: "\n")
    }

    private static func testSwitchTwentyTimes() -> [String] {
        var errors: [String] = []
        var events: [(UUID, String, Double)] = []
        let coordinator = EmbeddedVideoPlayer.PlayerCoordinator(
            onProgress: { id, _, duration, _ in
                events.append((id, "", duration))
            },
            onReady: {},
            onError: { _, _ in },
            onLoadState: { _ in }
        )
        let youtubeID = UUID()
        let bilibiliID = UUID()
        let zooID = UUID()
        let youtube = PlayerIntegrityExercise.testItem(id: youtubeID, platform: .youtube, videoID: "SyHM5hNPAEo", duration: 0)
        let bilibili = PlayerIntegrityExercise.testItem(id: bilibiliID, platform: .bilibili, videoID: "BV1xx411c7mD", duration: 0)
        let zoo = PlayerIntegrityExercise.testItem(id: zooID, platform: .youtube, videoID: "jNQXAC9IVRw", duration: 0)
        let items = [
            (youtube, "SyHM5hNPAEo", URL(string: "https://www.youtube.com/embed/SyHM5hNPAEo")!, 5926.0),
            (bilibili, "BV1xx411c7mD", URL(string: "https://player.bilibili.com/player.html?bvid=BV1xx411c7mD")!, 2056.0),
            (zoo, "jNQXAC9IVRw", URL(string: "https://www.youtube.com/embed/jNQXAC9IVRw")!, 19.0),
        ]
        var previous = items[0]
        coordinator.documentURLOverride = previous.2
        coordinator.load(item: previous.0)
        coordinator.handlePlayerEvent(
            ["type": "ready", "video": previous.1, "current": 1, "duration": previous.3],
            type: "ready"
        )
        for index in 0..<20 {
            let next = items[(index + 1) % items.count]
            coordinator.attachExistingOrLoad(item: next.0)
            coordinator.handlePlayerEvent(
                ["type": "time", "video": next.1, "current": 2, "duration": previous.3],
                type: "time"
            )
            coordinator.documentURLOverride = next.2
            coordinator.handlePlayerEvent(
                ["type": "ready", "video": next.1, "current": 3, "duration": next.3],
                type: "ready"
            )
            previous = next
        }
        func leaked(id: UUID, forbidden: Double) -> Bool {
            events.contains { $0.0 == id && abs($0.2 - forbidden) < 0.1 }
        }
        if leaked(id: bilibiliID, forbidden: 5926) || leaked(id: bilibiliID, forbidden: 19) {
            errors.append("bilibili received another video duration during 20 switches")
        }
        if leaked(id: zooID, forbidden: 5926) || leaked(id: zooID, forbidden: 2056) {
            errors.append("zoo received another video duration during 20 switches")
        }
        if leaked(id: youtubeID, forbidden: 2056) || leaked(id: youtubeID, forbidden: 19) {
            errors.append("long youtube received another video duration during 20 switches")
        }
        let youtubeHasOwn = events.contains { $0.0 == youtubeID && abs($0.2 - 5926) < 0.1 }
        let biliHasOwn = events.contains { $0.0 == bilibiliID && abs($0.2 - 2056) < 0.1 }
        let zooHasOwn = events.contains { $0.0 == zooID && abs($0.2 - 19) < 0.1 }
        if !youtubeHasOwn || !biliHasOwn || !zooHasOwn {
            errors.append("missing own durations after 20 switches")
        }
        return errors
    }

    private static func testLayoutDoesNotReload() -> [String] {
        var errors: [String] = []
        let host = PlayerHostView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let window = offscreenWindow(host: host)
        let item = PlayerIntegrityExercise.testItem(
            id: UUID(),
            platform: .youtube,
            videoID: "jNQXAC9IVRw",
            duration: 19
        )
        let session = VideoPlayerSession.shared
        bind(session, item: item, host: host)
        let loads = session.loadStartCount
        let creates = session.webViewCreateCount
        for index in 0..<20 {
            let width: CGFloat = 480 + CGFloat((index % 5) * 40)
            host.frame = NSRect(x: 0, y: 0, width: width, height: width * 9 / 16)
            host.layoutSubtreeIfNeeded()
            bind(session, item: item, host: host)
        }
        if session.loadStartCount != loads {
            errors.append("layout/resize reloaded player loads \(loads)->\(session.loadStartCount)")
        }
        if session.webViewCreateCount != creates {
            errors.append("layout/resize recreated webview")
        }
        session.unbind(from: host)
        window.close()
        return errors
    }

    private static func testFullscreenBindTwentyTimes() -> [String] {
        var errors: [String] = []
        let host = PlayerHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 450))
        let window = offscreenWindow(host: host)
        let item = PlayerIntegrityExercise.testItem(
            id: UUID(),
            platform: .youtube,
            videoID: "jNQXAC9IVRw",
            duration: 19
        )
        let session = VideoPlayerSession.shared
        bind(session, item: item, host: host)
        guard let webView = session.attachedWebView else {
            window.close()
            return ["missing webview for fullscreen exercise"]
        }
        let loads = session.loadStartCount
        let creates = session.webViewCreateCount
        for index in 0..<20 {
            PlayerFullscreenSession.shared.enter(webView: webView, homeHost: host, fullScreen: false)
            if webView.superview === host {
                errors.append("fullscreen \(index + 1): webview stayed in host")
                break
            }
            bind(session, item: item, host: host)
            if webView.superview === host {
                errors.append("fullscreen \(index + 1): bind reparented webview back to host")
                PlayerFullscreenSession.shared.exit()
                break
            }
            PlayerFullscreenSession.shared.exit()
            if webView.superview !== host {
                errors.append("fullscreen \(index + 1): webview not restored to host")
                break
            }
        }
        if session.loadStartCount != loads {
            errors.append("fullscreen cycle reloaded player loads \(loads)->\(session.loadStartCount)")
        }
        if session.webViewCreateCount != creates {
            errors.append("fullscreen cycle recreated webview")
        }
        if PlayerFullscreenSession.shared.isActive {
            PlayerFullscreenSession.shared.exit()
        }
        session.unbind(from: host)
        window.close()
        return errors
    }

    private static func testStoreRestore() -> [String] {
        var errors: [String] = []
        let items = VideoStore.shared.loadAll()
        guard let sample = items.first else {
            return ["no stored videos to test restore"]
        }
        let originalPosition = sample.playbackPosition
        let originalDuration = sample.durationSeconds
        let marked = min(max(originalPosition, 1), 12)
        VideoStore.shared.updatePlayback(id: sample.id, position: marked, duration: originalDuration)
        guard let reloaded = VideoStore.shared.loadAll().first(where: { $0.id == sample.id }) else {
            return ["reload missing video \(sample.videoID)"]
        }
        if abs(reloaded.playbackPosition - marked) > 0.05 {
            errors.append("position not restored \(reloaded.playbackPosition) != \(marked)")
        }
        VideoStore.shared.updatePlayback(id: sample.id, position: originalPosition, duration: originalDuration)
        return errors
    }

    private static func bind(_ session: VideoPlayerSession, item: VideoItem, host: NSView) {
        session.bind(
            item: item,
            to: host,
            onProgress: { _, _, _, _ in },
            onReady: {},
            onError: { _, _ in },
            onLoadState: { _ in }
        )
    }

    private static func offscreenWindow(host: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -2000, y: -2000))
        window.orderBack(nil)
        return window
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

    private static func webKitProcessSummary() -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,rss=,comm="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return "" }
        var parts: [String] = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().contains("webkit") || trimmed.contains("WebContent") || trimmed.contains("WebKit") else {
                continue
            }
            parts.append(trimmed)
        }
        return parts.joined(separator: " | ")
    }

    private static func describe(_ value: Double?) -> String {
        guard let value else { return "nil" }
        return String(format: "%.3f", value)
    }

    private static func formatBytes(_ value: UInt64) -> String {
        String(format: "%.1fMB", Double(value) / 1_048_576)
    }

    private static func formatBytes(_ value: Int64) -> String {
        String(format: "%+.1fMB", Double(value) / 1_048_576)
    }

    private static func log(_ report: String) {
        FileHandle.standardError.write(Data((report + "\n").utf8))
        VideoPlayerLog.write(report)
    }

    private static func writeReport(_ report: String) {
        if let index = CommandLine.arguments.firstIndex(of: "--video-module-report"),
           CommandLine.arguments.indices.contains(index + 1) {
            let url = URL(fileURLWithPath: CommandLine.arguments[index + 1])
            try? report.write(to: url, atomically: true, encoding: .utf8)
        }
        let fallback = FileManager.default.temporaryDirectory.appendingPathComponent("video-module-exercise.txt")
        try? report.write(to: fallback, atomically: true, encoding: .utf8)
    }
}
