import AppKit
import Foundation
import SwiftUI
import WebKit

/// 全应用只保留一个原文 WKWebView。点击标题不新建、不销毁；加载完成前尽量保留正文，避免长时间白屏。
/// 使用系统默认 `WKWebsiteDataStore`（与视频播放器相同的持久化仓库，不另开 identifier，以免丢掉已有 Cookie）。
/// 使用独立的 `WKProcessPool`，不与视频播放器共用进程，避免互相干扰。
@MainActor
@Observable
final class OriginalPageSession {
    static let shared = OriginalPageSession()
    static let timeoutInterval: TimeInterval = 25

    enum Phase: Equatable {
        case idle
        case loading
        case committed
        case finished
        case failed(String)
        case timedOut
    }

    var phase: Phase = .idle
    var progress: Double = 0
    var requestedURL: URL?
    var isPresented = false
    private(set) var redirectCount = 0
    private(set) var hasPaintedContent = false

    /// 是否已把可视内容交给网页（didCommit 之后）。此前应继续显示文章正文。
    var showsWebContent: Bool {
        switch phase {
        case .committed, .finished:
            return true
        case .failed, .timedOut:
            return hasPaintedContent
        default:
            return false
        }
    }

    var isLoading: Bool {
        if case .loading = phase { return true }
        if case .committed = phase { return progress < 0.999 }
        return false
    }

    var statusText: String {
        switch phase {
        case .loading:
            return "正在打开原文…"
        case .timedOut:
            return "打开原文超时"
        case .failed(let message):
            return message
        default:
            return ""
        }
    }

    fileprivate var lastMetrics: OriginalLoadMetrics?
    fileprivate var loadWaiter: CheckedContinuation<OriginalLoadMetrics, Never>?

    private var webView: WKWebView?
    private var progressObservation: NSKeyValueObservation?
    private var timeoutTask: Task<Void, Never>?
    private var loadGeneration = 0
    private var loadStartedAt: Date?
    private var startProvisionalAt: Date?
    private var firstRedirectAt: Date?
    private var commitAt: Date?
    private var firstPaintAt: Date?
    private var finishAt: Date?
    private let coordinator = OriginalPageCoordinator()
    private static let processPool = WKProcessPool()

    private init() {
        coordinator.session = self
    }

    func webViewInstance() -> WKWebView {
        if let webView {
            return webView
        }
        let config = WKWebViewConfiguration()
        config.processPool = Self.processPool
        config.websiteDataStore = WKWebsiteDataStore.default()
        config.suppressesIncrementalRendering = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.isElementFullscreenEnabled = true
        let user = WKUserContentController()
        user.add(coordinator, name: "originalPage")
        user.addUserScript(WKUserScript(source: Self.paintScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController = user
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = coordinator
        view.customUserAgent = Self.safariUserAgent
        view.allowsBackForwardNavigationGestures = true
        view.allowsMagnification = true
        if view.responds(to: NSSelectorFromString("setDrawsBackground:")) {
            view.setValue(true, forKey: "drawsBackground")
        }
        progressObservation = view.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
            let value = webView.estimatedProgress
            Task { @MainActor in
                self?.progress = min(1, max(0, value))
            }
        }
        webView = view
        return view
    }

    func attach(to host: NSView) {
        let view = webViewInstance()
        if view.superview !== host {
            view.removeFromSuperview()
            view.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                view.topAnchor.constraint(equalTo: host.topAnchor),
                view.bottomAnchor.constraint(equalTo: host.bottomAnchor)
            ])
        }
        host.needsLayout = true
    }

    func open(_ url: URL, reuseIfPossible: Bool = true) {
        isPresented = true
        let view = webViewInstance()
        if reuseIfPossible, canReuseCurrentPage(for: url) {
            phase = .finished
            progress = 1
            hasPaintedContent = true
            requestedURL = url
            recordInstantReuse()
            return
        }
        beginLoad(url, in: view)
    }

    func retry() {
        guard let url = requestedURL else { return }
        beginLoad(url, in: webViewInstance())
    }

    /// 取消当前加载。尚未出现网页内容时回到正文；已出现内容则只停止加载。
    @discardableResult
    func cancelLoading() -> Bool {
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        finishWaiterIfNeeded(reason: "cancelled")
        let hadContent = hasPaintedContent
        if !hadContent {
            phase = .idle
            progress = 0
            isPresented = false
        } else if phase == .loading {
            phase = .committed
        }
        return !hadContent
    }

    /// 离开原文模式：停止未完成的加载，但保留 WebView 实例和缓存页。
    func leave() {
        if isLoading {
            webView?.stopLoading()
            timeoutTask?.cancel()
            timeoutTask = nil
            finishWaiterIfNeeded(reason: "cancelled")
        }
        isPresented = false
        if !hasPaintedContent, phase != .finished, phase != .committed {
            phase = .idle
            progress = 0
        }
    }

    // MARK: - Navigation callbacks

    fileprivate func navigationStarted() {
        if startProvisionalAt == nil {
            startProvisionalAt = Date()
        }
    }

    fileprivate func receivedRedirect() {
        redirectCount += 1
        if firstRedirectAt == nil {
            firstRedirectAt = Date()
        }
    }

    fileprivate func navigationCommitted() {
        guard phase == .loading || phase == .committed else { return }
        if commitAt == nil {
            commitAt = Date()
        }
        hasPaintedContent = true
        phase = .committed
        timeoutTask?.cancel()
        timeoutTask = nil
    }

    fileprivate func navigationFinished() {
        finishAt = Date()
        hasPaintedContent = true
        progress = 1
        phase = .finished
        timeoutTask?.cancel()
        timeoutTask = nil
        finishWaiterIfNeeded(reason: "finished")
    }

    fileprivate func navigationFailed(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            return
        }
        if hasPaintedContent {
            // 已有内容时，后续资源失败不把页面打回白屏。
            finishWaiterIfNeeded(reason: "finished")
            return
        }
        timeoutTask?.cancel()
        timeoutTask = nil
        phase = .failed(friendlyMessage(error))
        finishWaiterIfNeeded(reason: "failed")
    }

    fileprivate func receivedPaint(milliseconds: Double) {
        guard firstPaintAt == nil, let start = loadStartedAt else { return }
        // performance paint 是相对导航开始的毫秒。若脚本迟到，则退回当前时间。
        if milliseconds > 0, milliseconds < 120_000 {
            firstPaintAt = start.addingTimeInterval(milliseconds / 1000)
        } else if firstPaintAt == nil {
            firstPaintAt = Date()
        }
        if phase == .loading {
            hasPaintedContent = true
            phase = .committed
            timeoutTask?.cancel()
            timeoutTask = nil
        }
    }

    // MARK: - Private

    private func beginLoad(_ url: URL, in view: WKWebView) {
        timeoutTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        requestedURL = url
        redirectCount = 0
        hasPaintedContent = false
        progress = 0
        phase = .loading
        loadStartedAt = Date()
        startProvisionalAt = nil
        firstRedirectAt = nil
        commitAt = nil
        firstPaintAt = nil
        finishAt = nil
        lastMetrics = nil

        var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 30)
        request.attribution = .user
        view.load(request)

        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.timeoutInterval))
            guard let self, !Task.isCancelled, self.loadGeneration == generation else { return }
            if self.phase == .loading, !self.hasPaintedContent {
                view.stopLoading()
                self.phase = .timedOut
                self.finishWaiterIfNeeded(reason: "timeout")
            }
        }
    }

    private func canReuseCurrentPage(for url: URL) -> Bool {
        guard hasPaintedContent, phase == .finished || phase == .committed else { return false }
        let loaded = webView?.url ?? requestedURL
        return Self.samePage(loaded, url)
    }

    private static func samePage(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs else { return false }
        return normalized(lhs) == normalized(rhs)
    }

    private static func normalized(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.url?.absoluteString ?? url.absoluteString
    }

    private func recordInstantReuse() {
        let now = Date()
        loadStartedAt = now
        startProvisionalAt = now
        commitAt = now
        firstPaintAt = now
        finishAt = now
        redirectCount = 0
        lastMetrics = metrics(reason: "reused")
        // 立即满足等待者（例如再次打开同一篇）。
        if let waiter = loadWaiter {
            loadWaiter = nil
            waiter.resume(returning: lastMetrics!)
        }
    }

    fileprivate func finishWaiterIfNeeded(reason: String) {
        guard let waiter = loadWaiter else { return }
        loadWaiter = nil
        lastMetrics = metrics(reason: reason)
        waiter.resume(returning: lastMetrics!)
    }

    private func metrics(reason: String) -> OriginalLoadMetrics {
        let start = loadStartedAt ?? Date()
        func ms(_ date: Date?) -> Int? {
            guard let date else { return nil }
            return Int((date.timeIntervalSince(start) * 1000).rounded())
        }
        return OriginalLoadMetrics(
            url: requestedURL,
            finalURL: webView?.url,
            reason: reason,
            redirects: redirectCount,
            startProvisionalMS: ms(startProvisionalAt),
            firstRedirectMS: ms(firstRedirectAt),
            commitMS: ms(commitAt),
            firstPaintMS: ms(firstPaintAt),
            finishMS: ms(finishAt),
            elapsedMS: Int((Date().timeIntervalSince(start) * 1000).rounded())
        )
    }

    private func friendlyMessage(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorTimedOut:
                return "打开原文超时"
            case NSURLErrorNotConnectedToInternet:
                return "网络不可用，无法打开原文"
            case NSURLErrorCannotFindHost:
                return "找不到原文网站"
            default:
                break
            }
        }
        return "无法打开原文"
    }

    private static var safariUserAgent: String {
        let version = (Bundle(path: "/Applications/Safari.app")?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? "26.0"
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version) Safari/605.1.15"
    }

    private static let paintScript = """
    (function() {
      function post(payload) {
        try { window.webkit.messageHandlers.originalPage.postMessage(payload); } catch (e) {}
      }
      function report() {
        var paint = 0, name = '';
        try {
          var entries = performance.getEntriesByType('paint') || [];
          for (var i = 0; i < entries.length; i++) {
            if (entries[i].name === 'first-contentful-paint') {
              paint = entries[i].startTime;
              name = entries[i].name;
              break;
            }
            if (!paint && entries[i].name === 'first-paint') {
              paint = entries[i].startTime;
              name = entries[i].name;
            }
          }
        } catch (e) {}
        post({ type: 'paint', paint: paint, name: name, href: String(location.href) });
      }
      function arm() {
        requestAnimationFrame(function() { requestAnimationFrame(report); });
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', arm, { once: true });
      } else {
        arm();
      }
    })();
    """
}

struct OriginalLoadMetrics: Sendable {
    var url: URL?
    var finalURL: URL?
    var reason: String
    var redirects: Int
    var startProvisionalMS: Int?
    var firstRedirectMS: Int?
    var commitMS: Int?
    var firstPaintMS: Int?
    var finishMS: Int?
    var elapsedMS: Int
}

@MainActor
private final class OriginalPageCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    weak var session: OriginalPageSession?

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        session?.navigationStarted()
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        session?.receivedRedirect()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        session?.navigationCommitted()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        session?.navigationFinished()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        session?.navigationFailed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        session?.navigationFailed(error)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 30))
        }
        return nil
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "originalPage" else { return }
        guard let body = message.body as? [String: Any], (body["type"] as? String) == "paint" else { return }
        let paint = (body["paint"] as? Double) ?? 0
        session?.receivedPaint(milliseconds: paint)
    }
}

/// 把已有的原文 WKWebView 挂到阅读区，不在这里创建或发起加载。
struct OriginalPageHost: NSViewRepresentable {
    var session: OriginalPageSession

    func makeNSView(context: Context) -> NSView {
        let host = NSView(frame: .zero)
        host.translatesAutoresizingMaskIntoConstraints = false
        session.attach(to: host)
        return host
    }

    func updateNSView(_ host: NSView, context: Context) {
        session.attach(to: host)
    }
}

@MainActor
enum OriginalPageExercise {
    private static var didRun = false

    @MainActor
    static func runIfNeeded(appState: AppState) {
        guard CommandLine.arguments.contains("--exercise-original-load") else { return }
        guard !didRun else { return }
        func attempt(_ remaining: Int) {
            if appState.isLibraryReady {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    didRun = true
                    Task { await run(appState: appState) }
                }
            } else if remaining <= 0 {
                didRun = true
                Task { await run(appState: appState) }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    attempt(remaining - 1)
                }
            }
        }
        attempt(25)
    }

    @MainActor
    private static func run(appState: AppState) async {
        let samples: [(source: String, needle: String)] = [
            ("量子位", "www.qbitai.com/2026/11/512916.html"),
            ("V2EX", "www.v2ex.com/t/1260050"),
            ("Hacker News", "chipsandcheese.com/p/qualcomms-oryon-3-reaches-the-top")
        ]
        let session = OriginalPageSession.shared
        var lines: [String] = []
        for sample in samples {
            guard let article = appState.articles.first(where: { $0.url.contains(sample.needle) }),
                  let url = URL(string: article.url) else {
                let line = "OriginalLoad \(sample.source) SKIP not in library"
                lines.append(line)
                FileHandle.standardError.write(Data((line + "\n").utf8))
                continue
            }
            appState.selectedArticleID = article.id
            try? await Task.sleep(for: .milliseconds(500))
            let first = await load(url, in: session, reuseIfPossible: false)
            lines.append(format(source: sample.source, pass: "first", title: article.title, metrics: first))
            FileHandle.standardError.write(Data((lines[lines.count-1] + "\n").utf8))
            try? await Task.sleep(for: .milliseconds(300))
            let revisit = await load(url, in: session, reuseIfPossible: false)
            lines.append(format(source: sample.source, pass: "revisit", title: article.title, metrics: revisit))
            FileHandle.standardError.write(Data((lines[lines.count-1] + "\n").utf8))
            let reopen = await load(url, in: session, reuseIfPossible: true)
            lines.append(format(source: sample.source, pass: "reopen", title: article.title, metrics: reopen))
            FileHandle.standardError.write(Data((lines[lines.count-1] + "\n").utf8))
        }
        FileHandle.standardError.write(Data("OriginalLoadExercise PASS samples=\(lines.count)\n".utf8))
        if CommandLine.arguments.contains("--quit-after-original-load") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                NSApp.terminate(nil)
            }
        }
    }

    @MainActor
    private static func load(_ url: URL, in session: OriginalPageSession, reuseIfPossible: Bool) async -> OriginalLoadMetrics {
        await withCheckedContinuation { continuation in
            session.loadWaiter = continuation
            session.open(url, reuseIfPossible: reuseIfPossible)
        }
    }

    private static func format(source: String, pass: String, title: String, metrics: OriginalLoadMetrics) -> String {
        func ms(_ value: Int?) -> String { value.map(String.init) ?? "-" }
        return "OriginalLoad source=\(source) pass=\(pass) reason=\(metrics.reason) redirects=\(metrics.redirects) start=\(ms(metrics.startProvisionalMS)) redirect=\(ms(metrics.firstRedirectMS)) commit=\(ms(metrics.commitMS)) paint=\(ms(metrics.firstPaintMS)) finish=\(ms(metrics.finishMS)) elapsed=\(metrics.elapsedMS) url=\(metrics.url?.absoluteString ?? "") final=\(metrics.finalURL?.absoluteString ?? "") title=\(title)"
    }
}
