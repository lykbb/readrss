import AppKit
import Foundation
import WebKit

/// YouTube / Google 账户页识别。只匹配登录与账户主机，不拦截播放器、googlevideo 或接口请求。
enum YouTubeAccountURL {
    static func isSignInOrAccountURL(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased() else { return false }
        if host == "accounts.google.com" || host.hasSuffix(".accounts.google.com") {
            return true
        }
        if host == "accounts.youtube.com" || host.hasSuffix(".accounts.youtube.com") {
            return true
        }
        let youtubeHosts: Set<String> = [
            "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"
        ]
        guard youtubeHosts.contains(host) else { return false }
        let path = url.path.lowercased()
        return path.contains("/signin")
            || path.contains("/login")
            || path.hasPrefix("/account")
            || path.contains("/servicelogin")
    }
}

/// 网站账户登录（播放验证 / 机器人确认 / Error 150），与 Data API 授权、字幕权限分开。
/// 使用独立窗口，不占用嵌入播放器；与播放器共用默认 WKWebsiteDataStore，不读取系统浏览器 Cookie，不采集密码。
@MainActor
final class YouTubeWebsiteLoginSession: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    static let shared = YouTubeWebsiteLoginSession()

    enum Outcome {
        case completed
        case cancelled
        case failed(String)
    }

    private var panel: NSPanel?
    private var webView: WKWebView?
    private var onFinished: ((Outcome) -> Void)?
    private var didFinish = false

    private override init() {
        super.init()
    }

    var isPresented: Bool { panel?.isVisible == true }

    func present(starting url: URL?, onFinished: @escaping (Outcome) -> Void) {
        if let existing = panel, existing.isVisible {
            if let url {
                webView?.load(URLRequest(url: url))
            }
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        self.onFinished = onFinished
        didFinish = false
        let panel = makePanel()
        self.panel = panel
        let start = url ?? URL(string: "https://www.youtube.com/signin")!
        webView?.load(URLRequest(url: start))
        position(panel)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        VideoPlayerLog.write("website login panel presented url=\(start.absoluteString)")
    }

    func cancel() {
        dismiss(.cancelled)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        dismiss(.cancelled)
        return false
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // 登录窗口内的后续弹层仍留在本窗口，避免再开一个不受约束的 WebView。
        if navigationAction.request.url != nil {
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        logNavigationError(error, stage: "login didFail")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        logNavigationError(error, stage: "login didFailProvisional")
    }

    private func logNavigationError(_ error: Error, stage: String) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        VideoPlayerLog.write("\(stage) error=\(nsError.domain) code=\(nsError.code) \(error.localizedDescription)")
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 720),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "登录 YouTube 账户"
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 640, height: 520)
        panel.delegate = self
        panel.level = .floating

        let root = NSView(frame: panel.contentView!.bounds)
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.clipsToBounds = true

        let header = makeHeader()
        header.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(header)

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.wantsLayer = true
        container.clipsToBounds = true
        container.layer?.masksToBounds = true
        container.layer?.cornerRadius = 6
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.separatorColor.cgColor
        root.addSubview(container)

        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = VideoPlayerSession.websiteDataStore
        config.preferences.isElementFullscreenEnabled = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.clipsToBounds = true
        webView.wantsLayer = true
        webView.layer?.masksToBounds = true
        webView.allowsBackForwardNavigationGestures = true
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        self.webView = webView

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor),

            container.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            container.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),

            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        panel.contentView = root
        return panel
    }

    private func makeHeader() -> NSView {
        let header = NSView()
        let label = NSTextField(wrappingLabelWithString: "此窗口用于 YouTube 播放验证（例如确认不是机器人）。登录完成后点「完成」，取消则回到原来的播放界面。这不会自动提供任意视频的字幕。")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let cancel = NSButton(title: "取消", target: self, action: #selector(tapCancel))
        cancel.bezelStyle = .rounded
        cancel.translatesAutoresizingMaskIntoConstraints = false

        let done = NSButton(title: "完成", target: self, action: #selector(tapComplete))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        done.translatesAutoresizingMaskIntoConstraints = false

        header.addSubview(label)
        header.addSubview(cancel)
        header.addSubview(done)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            label.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -8),
            done.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            done.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            cancel.trailingAnchor.constraint(equalTo: done.leadingAnchor, constant: -8),
            cancel.centerYAnchor.constraint(equalTo: done.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cancel.leadingAnchor, constant: -16),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        ])
        return header
    }

    private func position(_ panel: NSPanel) {
        if let parent = NSApp.keyWindow ?? NSApp.mainWindow {
            let parentFrame = parent.frame
            var frame = panel.frame
            frame.origin.x = parentFrame.midX - frame.width / 2
            frame.origin.y = parentFrame.midY - frame.height / 2
            panel.setFrame(frame, display: false)
        } else {
            panel.center()
        }
    }

    @objc private func tapCancel() {
        dismiss(.cancelled)
    }

    @objc private func tapComplete() {
        dismiss(.completed)
    }

    private func dismiss(_ outcome: Outcome) {
        guard !didFinish else { return }
        didFinish = true
        let callback = onFinished
        onFinished = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView = nil
        if let panel {
            panel.delegate = nil
            panel.orderOut(nil)
        }
        panel = nil
        VideoPlayerLog.write("website login panel dismissed outcome=\(String(describing: outcome))")
        callback?(outcome)
    }
}
