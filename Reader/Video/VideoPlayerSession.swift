import AppKit
import Foundation
import WebKit

extension Notification.Name {
    static let readerPlayerFullscreenDidChange = Notification.Name("readerPlayerFullscreenDidChange")
}

/// 全应用只保留一个视频 WKWebView：短时间切换时复用并暂停，闲置过久再释放。
/// 网站登录在独立窗口中进行，与播放器共用默认 Website Data Store；不把 Google 账户页装进嵌入播放器。
@MainActor
final class VideoPlayerSession {
    static let shared = VideoPlayerSession()

    /// 离开视频区后，超过此时长再释放 WebView。Cookie 仍留在持久化 Website Data Store 中。
    static let idleReleaseInterval: TimeInterval = 15 * 60

    /// 沿用 WebKit 默认持久化仓库，避免换成新的 identifier 后丢掉已经写下的登录 Cookie。
    /// 不自行保存账号密码。
    static var websiteDataStore: WKWebsiteDataStore { .default() }

    private var webView: WKWebView?
    private var coordinator: EmbeddedVideoPlayer.PlayerCoordinator?
    private weak var hostView: NSView?
    private var idleTask: Task<Void, Never>?
    private(set) var webViewCreateCount = 0
    private(set) var bindCount = 0
    private(set) var loadStartCount = 0

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                VideoPlayerSession.shared.prepareForTermination()
            }
        }
    }

    func bind(
        item: VideoItem,
        to host: NSView,
        onProgress: @escaping (UUID, Double, Double, Bool) -> Void,
        onReady: @escaping () -> Void,
        onError: @escaping (String, Int?) -> Void,
        onLoadState: @escaping (PlayerLoadState) -> Void
    ) {
        idleTask?.cancel()
        idleTask = nil
        bindCount += 1

        let fullscreenActive = PlayerFullscreenSession.shared.isActive

        if let coordinator, let view = webView, coordinator.currentID == item.id,
           coordinator.currentVideoID == item.videoID {
            coordinator.onProgress = onProgress
            coordinator.onReady = onReady
            coordinator.onError = onError
            coordinator.onLoadState = onLoadState
            hostView = host
            if fullscreenActive, view.superview !== host {
                VideoPlayerLog.write("bind skipped reparent during fullscreen video=\(item.videoID)")
                return
            }
            if view.superview === host {
                if PlayerGeometry.framesDiffer(view.frame, host.bounds) {
                    view.frame = host.bounds
                }
                if !coordinator.didReady {
                    coordinator.attachExistingOrLoad(item: item)
                }
                return
            }
        }

        let coordinator = self.coordinator ?? EmbeddedVideoPlayer.PlayerCoordinator(
            onProgress: onProgress,
            onReady: onReady,
            onError: onError,
            onLoadState: onLoadState
        )
        coordinator.onProgress = onProgress
        coordinator.onReady = onReady
        coordinator.onError = onError
        coordinator.onLoadState = onLoadState
        self.coordinator = coordinator

        let view = webView ?? EmbeddedVideoPlayer.makeConfiguredWebView(
            messageHandler: coordinator,
            navigationDelegate: coordinator
        )
        if webView == nil {
            webViewCreateCount += 1
            VideoPlayerLog.write("player webview created store=default persistent count=\(webViewCreateCount)")
        }
        webView = view
        coordinator.webView = view

        host.wantsLayer = true
        host.clipsToBounds = true
        host.layer?.masksToBounds = true
        view.clipsToBounds = true
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        hostView = host
        if fullscreenActive, view.superview !== host, coordinator.currentID == item.id,
           coordinator.currentVideoID == item.videoID {
            VideoPlayerLog.write("bind kept fullscreen webview video=\(item.videoID)")
            return
        }
        if view.superview !== host {
            view.removeFromSuperview()
            view.frame = host.bounds
            view.autoresizingMask = [.width, .height]
            host.addSubview(view)
        }
        coordinator.attachExistingOrLoad(item: item)
    }

    func unbind(from host: NSView) {
        guard hostView === host || webView?.superview === host else { return }
        if PlayerFullscreenSession.shared.isActive, webView?.superview !== host {
            if hostView === host {
                hostView = nil
            }
            VideoPlayerLog.write("player host unbound during fullscreen, webview kept")
            return
        }
        coordinator?.pauseAndFlush()
        if webView?.superview === host {
            webView?.removeFromSuperview()
        }
        hostView = nil
        scheduleIdleRelease()
        VideoPlayerLog.write("player detached, kept for reuse until idle release")
    }

    /// 侧边栏已离开「视频」时立即暂停，不必等 SwiftUI 拆视图。
    func seek(to seconds: Double) {
        coordinator?.seek(to: max(0, seconds))
    }

    func presentWebsiteLogin(starting url: URL? = nil) {
        coordinator?.presentWebsiteLogin(starting: url)
    }

    func reloadCurrentVideo() {
        coordinator?.reloadCurrentVideo()
    }

    var isFullscreen: Bool { PlayerFullscreenSession.shared.isActive }

    var attachedWebView: WKWebView? { webView }

    func toggleFullscreen() {
        PlayerFullscreenSession.shared.toggle(webView: webView, homeHost: hostView)
    }

    func captureCaptions(videoID: String) async -> [CaptionCue] {
        guard let coordinator, coordinator.currentVideoID == videoID else { return [] }
        return await coordinator.requestCaptionCapture()
    }

    func noteLeftVideoLibrary() {
        coordinator?.pauseAndFlush()
        if hostView == nil, webView != nil {
            scheduleIdleRelease()
        }
    }

    func prepareForTermination() {
        idleTask?.cancel()
        idleTask = nil
        coordinator?.pauseAndFlush()
        releasePlayer(reason: "app terminated")
    }

    func noteLoadStart() {
        loadStartCount += 1
    }

    private func scheduleIdleRelease() {
        idleTask?.cancel()
        idleTask = Task { @MainActor in
            let nanos = UInt64(Self.idleReleaseInterval * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            guard hostView == nil else { return }
            releasePlayer(reason: "idle timeout")
        }
    }

    private func releasePlayer(reason: String) {
        VideoPlayerLog.write("player released reason=\(reason) video=\(coordinator?.currentVideoID ?? "")")
        coordinator?.teardown()
        webView?.removeFromSuperview()
        webView = nil
        coordinator = nil
        hostView = nil
    }
}

final class PlayerHostView: NSView {
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureClipping()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureClipping()
    }

    private func configureClipping() {
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
    }

    override func layout() {
        super.layout()
        clipsToBounds = true
        layer?.masksToBounds = true
        for subview in subviews {
            if PlayerGeometry.framesDiffer(subview.frame, bounds) {
                subview.frame = bounds
            }
            subview.clipsToBounds = true
        }
    }
}

enum PlayerGeometry {
    static func framesDiffer(_ left: NSRect, _ right: NSRect) -> Bool {
        abs(left.minX - right.minX) > 0.5
            || abs(left.minY - right.minY) > 0.5
            || abs(left.width - right.width) > 0.5
            || abs(left.height - right.height) > 0.5
    }
}

@MainActor
enum PlayerIntegrityExercise {
    static func runIfNeeded() {
        let isolation = CommandLine.arguments.contains("--exercise-player-isolation")
        let login = CommandLine.arguments.contains("--exercise-login-restore")
        let quit = CommandLine.arguments.contains("--quit-after-exercise")
        guard isolation || login else { return }
        Task { @MainActor in
            var failed = false
            if isolation {
                let errors = testIsolation()
                if errors.isEmpty {
                    VideoPlayerLog.write("PlayerIntegrityExercise isolation PASS")
                } else {
                    failed = true
                    VideoPlayerLog.write("PlayerIntegrityExercise isolation FAIL \(errors.joined(separator: "; "))")
                }
            }
            if login {
                let errors = await testLoginCancelRestore()
                if errors.isEmpty {
                    VideoPlayerLog.write("PlayerIntegrityExercise login-cancel PASS")
                } else {
                    failed = true
                    VideoPlayerLog.write("PlayerIntegrityExercise login-cancel FAIL \(errors.joined(separator: "; "))")
                }
            }
            if quit {
                VideoPlayerLog.write("PlayerIntegrityExercise done failed=\(failed)")
                NSApp.terminate(nil)
            }
        }
    }

    static func testItem(id: UUID, platform: VideoPlatform, videoID: String, duration: Double) -> VideoItem {
        VideoItem(
            id: id,
            platform: platform,
            videoID: videoID,
            canonicalURL: "",
            originalURL: "",
            title: videoID,
            author: "",
            durationSeconds: duration,
            thumbnailURL: "",
            sourceLabel: "",
            playbackPosition: 0,
            lastPlayedAt: nil,
            createdAt: Date(),
            updatedAt: Date()
        )
    }

    static func testIsolation() -> [String] {
        var events: [(UUID, Double, Double)] = []
        let coordinator = EmbeddedVideoPlayer.PlayerCoordinator(
            onProgress: { id, position, duration, _ in
                events.append((id, position, duration))
            },
            onReady: {},
            onError: { _, _ in },
            onLoadState: { _ in }
        )
        let youtubeID = UUID()
        let bilibiliID = UUID()
        let youtube = testItem(id: youtubeID, platform: .youtube, videoID: "SyHM5hNPAEo", duration: 5926)
        let bilibili = testItem(id: bilibiliID, platform: .bilibili, videoID: "BV1xx411c7mD", duration: 2056)
        coordinator.load(item: youtube)
        coordinator.handlePlayerEvent(["type": "ready", "video": "SyHM5hNPAEo", "current": 0, "duration": 5926], type: "ready")
        coordinator.handlePlayerEvent(["type": "time", "video": "SyHM5hNPAEo", "current": 12, "duration": 5926], type: "time")
        coordinator.attachExistingOrLoad(item: bilibili)
        coordinator.handlePlayerEvent(["type": "time", "video": "SyHM5hNPAEo", "current": 30, "duration": 5926], type: "time")
        coordinator.handlePlayerEvent(["type": "ready", "video": "BV1xx411c7mD", "current": 0, "duration": 2056], type: "ready")
        coordinator.handlePlayerEvent(["type": "time", "video": "BV1xx411c7mD", "current": 8, "duration": 2056], type: "time")

        var errors: [String] = []
        let youtubeDurations = events.filter { $0.0 == youtubeID }.map(\.2)
        let bilibiliEvents = events.filter { $0.0 == bilibiliID }
        if !youtubeDurations.contains(5926) {
            errors.append("youtube progress missing")
        }
        if bilibiliEvents.contains(where: { abs($0.2 - 5926) < 0.1 }) {
            errors.append("bilibili received youtube duration 5926")
        }
        if !bilibiliEvents.contains(where: { abs($0.2 - 2056) < 0.1 }) {
            errors.append("bilibili missing own duration")
        }

        // 旧文档尚未离开时，即使事件已带上新资源 ID，也不得把旧时长写给新条目。
        let spoofEvents: [(UUID, Double, Double)] = {
            var captured: [(UUID, Double, Double)] = []
            let isolated = EmbeddedVideoPlayer.PlayerCoordinator(
                onProgress: { id, position, duration, _ in
                    captured.append((id, position, duration))
                },
                onReady: {},
                onError: { _, _ in },
                onLoadState: { _ in }
            )
            isolated.documentURLOverride = URL(string: "https://www.youtube.com/embed/SyHM5hNPAEo?start=0")
            isolated.load(item: youtube)
            isolated.handlePlayerEvent(["type": "ready", "video": "SyHM5hNPAEo", "current": 10, "duration": 5926], type: "ready")
            isolated.attachExistingOrLoad(item: bilibili)
            isolated.handlePlayerEvent(["type": "time", "video": "BV1xx411c7mD", "current": 30, "duration": 5926], type: "time")
            isolated.handlePlayerEvent(["type": "time", "video": "", "current": 31, "duration": 5926], type: "time")
            isolated.documentURLOverride = URL(string: "https://player.bilibili.com/player.html?bvid=BV1xx411c7mD")
            isolated.handlePlayerEvent(["type": "ready", "video": "BV1xx411c7mD", "current": 0, "duration": 2056], type: "ready")
            isolated.handlePlayerEvent(["type": "time", "video": "BV1xx411c7mD", "current": 8, "duration": 2056], type: "time")
            return captured
        }()
        let spoofedBilibili = spoofEvents.filter { $0.0 == bilibiliID }
        if spoofedBilibili.contains(where: { abs($0.2 - 5926) < 0.1 }) {
            errors.append("bilibili received youtube duration 5926 from spoofed ID on leftover document")
        }
        if !spoofedBilibili.contains(where: { abs($0.2 - 2056) < 0.1 }) {
            errors.append("bilibili missing own duration after document matched")
        }

        let leftover = coordinator.isPlayerDocument(URL(string: "https://www.youtube.com/"), platform: .youtube, videoID: "SyHM5hNPAEo")
        let embed = coordinator.isPlayerDocument(URL(string: "https://www.youtube.com/embed/SyHM5hNPAEo?start=0"), platform: .youtube, videoID: "SyHM5hNPAEo")
        if leftover { errors.append("homepage treated as player document") }
        if !embed { errors.append("embed not treated as player document") }
        return errors
    }

    private static func testLoginCancelRestore() async -> [String] {
        var errors: [String] = []
        var outcome: YouTubeWebsiteLoginSession.Outcome?
        YouTubeWebsiteLoginSession.shared.present(starting: URL(string: "about:blank")) { result in
            outcome = result
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        if !YouTubeWebsiteLoginSession.shared.isPresented {
            errors.append("login panel did not present")
        }
        YouTubeWebsiteLoginSession.shared.cancel()
        try? await Task.sleep(nanoseconds: 200_000_000)
        if YouTubeWebsiteLoginSession.shared.isPresented {
            errors.append("login panel still visible after cancel")
        }
        if case .cancelled = outcome {
            // ok
        } else {
            errors.append("cancel did not report cancelled")
        }
        return errors
    }
}

@MainActor
final class PlayerFullscreenSession: NSObject, NSWindowDelegate {
    static let shared = PlayerFullscreenSession()

    private var window: NSWindow?
    private weak var homeHost: NSView?
    private weak var webView: WKWebView?
    private var isExiting = false

    var isActive: Bool { window != nil }

    func toggle(webView: WKWebView?, homeHost: NSView?) {
        if isActive {
            exit()
        } else {
            enter(webView: webView, homeHost: homeHost)
        }
    }

    func enter(webView: WKWebView?, homeHost: NSView?, fullScreen: Bool = true) {
        guard let webView, !isActive else { return }
        self.webView = webView
        self.homeHost = homeHost
        let screen = homeHost?.window?.screen ?? NSScreen.main
        let frame = screen?.visibleFrame ?? NSRect(x: 80, y: 80, width: 1280, height: 720)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: max(800, frame.width * 0.8), height: max(450, frame.width * 0.8 * 9 / 16)),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "阅读器"
        window.delegate = self
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false
        let container = NSView(frame: window.contentView?.bounds ?? .zero)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.autoresizingMask = [.width, .height]
        window.contentView = container
        webView.removeFromSuperview()
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
        container.layoutSubtreeIfNeeded()
        if !container.bounds.isEmpty {
            webView.frame = container.bounds
        }
        self.window = window
        window.acceptsMouseMovedEvents = true
        if fullScreen {
            window.center()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(webView)
            window.toggleFullScreen(nil)
        } else {
            window.setFrameOrigin(NSPoint(x: -2400, y: -2400))
            window.orderBack(nil)
        }
        NotificationCenter.default.post(name: .readerPlayerFullscreenDidChange, object: true)
        VideoPlayerLog.write("player entered fullscreen animated=\(fullScreen)")
    }

    func exit() {
        guard !isExiting else { return }
        isExiting = true
        defer { isExiting = false }
        guard let webView else {
            window?.orderOut(nil)
            window = nil
            NotificationCenter.default.post(name: .readerPlayerFullscreenDidChange, object: false)
            return
        }
        if let homeHost, homeHost.window != nil {
            webView.removeFromSuperview()
            webView.frame = homeHost.bounds
            webView.autoresizingMask = [.width, .height]
            homeHost.addSubview(webView)
        }
        window?.delegate = nil
        if window?.styleMask.contains(.fullScreen) == true {
            window?.toggleFullScreen(nil)
        }
        window?.orderOut(nil)
        window = nil
        NotificationCenter.default.post(name: .readerPlayerFullscreenDidChange, object: false)
        VideoPlayerLog.write("player exited fullscreen")
    }

    func windowWillClose(_ notification: Notification) {
        exit()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        guard let webView, let container = webView.superview else { return }
        container.layoutSubtreeIfNeeded()
        if !container.bounds.isEmpty, PlayerGeometry.framesDiffer(webView.frame, container.bounds) {
            webView.frame = container.bounds
        }
        window?.makeFirstResponder(webView)
        VideoPlayerLog.write(
            "player fullscreen settled size=\(Int(container.bounds.width))x\(Int(container.bounds.height))"
        )
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if window != nil {
            exit()
        }
    }
}

