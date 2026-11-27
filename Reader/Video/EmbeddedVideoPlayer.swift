import AppKit
import Foundation
import SwiftUI
import WebKit

enum VideoPlayerIdentity {
    static var bundleID: String {
        (Bundle.main.bundleIdentifier ?? "dev.local.Reader")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// 官方文档的形式：`https://<bundle id 小写>`。
    static var officialRefererURL: URL {
        URL(string: "https://\(bundleID)/")!
    }

    /// 实际用来发 Referer / origin 的地址。
    /// 若 bundle id 的最后一段不是常见公共后缀（例如 `dev.local.Reader` → 主机 `dev.local.reader`，TLD 为 `reader`），
    /// YouTube 会把「有 Referer」算过（不再 153），但在真正取流时按无效来源拒绝，表现为 150。
    /// 这时在官方身份后补上公共后缀 `.app`，既保留应用标识，又让 origin 像可验证的 HTTPS 主机。
    static var refererURL: URL {
        URL(string: "https://\(playbackHost)/")!
    }

    static var refererString: String {
        refererURL.absoluteString
    }

    static var originString: String {
        refererString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static var playbackHost: String {
        publicHost(fromBundleID: bundleID)
    }

    static func publicHost(fromBundleID bundleID: String) -> String {
        let publicSuffixes: Set<String> = [
            "com", "net", "org", "io", "app", "dev", "co", "me", "tv", "info", "edu", "gov"
        ]
        let labels = bundleID.split(separator: ".").map(String.init)
        if let last = labels.last, publicSuffixes.contains(last), labels.count >= 2 {
            return bundleID
        }
        return bundleID + ".app"
    }

    /// 与本机 Safari 主版本对齐，避免把新版 WebKit 伪装成旧 Safari 而被 YouTube 判成机器人。
    static var safariUserAgent: String {
        let version = (Bundle(path: "/Applications/Safari.app")?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? "26.0"
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(version) Safari/605.1.15"
    }

    static func isBotChallenge(_ text: String) -> Bool {
        let value = text.lowercased()
        return value.contains("sign in to confirm")
            || value.contains("not a bot")
            || value.contains("不是机器人")
    }
}

enum VideoPlayerLog {
    static var fileURL: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Reader", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("player-events.log")
    }

    static func write(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
        let url = fileURL
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

enum YouTubeLoadStyle: CustomStringConvertible {
    case iframeHTML(baseURL: URL)
    case embedRequest(referer: URL, nocookie: Bool)

    var description: String {
        switch self {
        case .iframeHTML(let baseURL):
            return "iframeHTML base=\(baseURL.absoluteString)"
        case .embedRequest(let referer, let nocookie):
            return "embedRequest nocookie=\(nocookie) referer=\(referer.absoluteString)"
        }
    }
}

protocol VideoPlayerAdapter {
    func load(into webView: WKWebView, videoID: String, startSeconds: Double)
}

struct YouTubePlayerAdapter: VideoPlayerAdapter {
    /// 默认直接打开 youtube.com/embed 主框架。Google 账户登录在独立窗口完成，不再把账户页装进此播放器。
    var style: YouTubeLoadStyle = .embedRequest(referer: VideoPlayerIdentity.refererURL, nocookie: false)

    func load(into webView: WKWebView, videoID: String, startSeconds: Double) {
        let start = max(0, Int(startSeconds.rounded()))
        switch style {
        case .iframeHTML(let baseURL):
            let html = Self.iframeHTML(videoID: videoID, start: start, baseURL: baseURL)
            VideoPlayerLog.write("youtube loadHTMLString video=\(videoID) \(style) start=\(start)")
            webView.loadHTMLString(html, baseURL: baseURL)
        case .embedRequest(let referer, let nocookie):
            let host = nocookie ? "www.youtube-nocookie.com" : "www.youtube.com"
            var components = URLComponents(string: "https://\(host)/embed/\(videoID)")!
            let origin = referer.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            components.queryItems = [
                URLQueryItem(name: "enablejsapi", value: "1"),
                URLQueryItem(name: "playsinline", value: "1"),
                URLQueryItem(name: "rel", value: "0"),
                URLQueryItem(name: "fs", value: "1"),
                URLQueryItem(name: "modestbranding", value: "1"),
                URLQueryItem(name: "autoplay", value: "0"),
                URLQueryItem(name: "origin", value: origin),
                URLQueryItem(name: "widget_referrer", value: referer.absoluteString),
                URLQueryItem(name: "start", value: "\(start)"),
            ]
            guard let url = components.url else { return }
            var request = URLRequest(url: url)
            request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
            VideoPlayerLog.write("youtube loadRequest video=\(videoID) \(style) url=\(url.absoluteString) start=\(start)")
            webView.load(request)
        }
    }

    static func iframeHTML(videoID: String, start: Int, baseURL: URL) -> String {
        let origin = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>
            html, body { margin: 0; width: 100%; height: 100%; background: #000; overflow: hidden; }
            .embed-container { position: absolute; inset: 0; }
            .embed-container iframe { position: absolute; inset: 0; width: 100% !important; height: 100% !important; border: 0; }
        </style>
        </head>
        <body>
        <div class="embed-container"><div id="player"></div></div>
        <script>
        var player = null;
        function mediaPlaybackID() {
            try {
                var p = window.player || (typeof player !== 'undefined' ? player : null);
                if (p && typeof p.getVideoData === 'function') {
                    var data = p.getVideoData();
                    if (data && data.video_id) return String(data.video_id);
                }
            } catch (e) {}
            var path = String(location.pathname || '');
            var idx = path.indexOf('/embed/');
            if (idx >= 0) {
                var id = path.substring(idx + 7).split('/')[0].split('?')[0];
                if (id) return id;
            }
            try {
                var params = new URLSearchParams(location.search || '');
                return params.get('bvid') || (params.get('aid') ? ('av' + params.get('aid')) : '') || '';
            } catch (e) { return ''; }
        }
        function post(payload) {
            try {
                if (!payload) return;
                var mediaID = mediaPlaybackID();
                if (mediaID) payload.video = mediaID;
                window.webkit.messageHandlers.player.postMessage(payload);
            } catch (e) {}
        }
        function errorText() {
            try {
                var node = document.querySelector('.ytp-error') || document.body;
                return (node && node.innerText ? node.innerText : '').slice(0, 400);
            } catch (e) { return ''; }
        }
        function iframeInfo() {
            try {
                var iframe = document.querySelector('iframe');
                return iframe ? String(iframe.src) : '';
            } catch (e) { return ''; }
        }
        post({
            type: 'debug',
            origin: String(location.origin),
            href: String(location.href),
            referrer: String(document.referrer),
            note: 'size=' + window.innerWidth + 'x' + window.innerHeight
        });
        function onYouTubeIframeAPIReady() {
            player = new YT.Player('player', {
                videoId: '\(videoID)',
                width: '100%',
                height: '100%',
                playerVars: {
                    rel: 0,
                    modestbranding: 1,
                    playsinline: 1,
                    fs: 1,
                    start: \(start),
                    origin: '\(origin)',
                    widget_referrer: '\(origin)/'
                },
                events: {
                    onReady: function(event) {
                        try { event.target.setSize(window.innerWidth, window.innerHeight); } catch (e) {}
                        try {
                            post({
                                type: 'ready',
                                current: event.target.getCurrentTime(),
                                duration: event.target.getDuration(),
                                note: 'iframeSrc=' + iframeInfo()
                            });
                        } catch (e) {
                            post({ type: 'ready', current: 0, duration: 0, note: String(e) });
                        }
                    },
                    onStateChange: function(event) {
                        try {
                            post({
                                type: 'state',
                                state: event.data,
                                current: event.target.getCurrentTime(),
                                duration: event.target.getDuration()
                            });
                        } catch (e) {
                            post({ type: 'state', state: event.data });
                        }
                    },
                    onError: function(event) {
                        post({ type: 'error', code: event.data, note: errorText() + ' iframeSrc=' + iframeInfo() });
                    }
                }
            });
        }
        var resizeTimer = null;
        window.onresize = function() {
            if (resizeTimer) clearTimeout(resizeTimer);
            resizeTimer = setTimeout(function() {
                if (player && player.setSize) {
                    try { player.setSize(window.innerWidth, window.innerHeight); } catch (e) {}
                }
            }, 160);
        };
        setInterval(function() {
            if (!player || typeof player.getCurrentTime !== 'function') return;
            try {
                post({ type: 'time', current: player.getCurrentTime(), duration: player.getDuration() });
            } catch (e) {}
        }, 1000);
        var tag = document.createElement('script');
        tag.src = 'https://www.youtube.com/iframe_api';
        tag.onerror = function() { post({ type: 'error', code: -1, note: 'iframe_api failed to load' }); };
        var first = document.getElementsByTagName('script')[0];
        first.parentNode.insertBefore(tag, first);
        </script>
        </body>
        </html>
        """
    }
}

struct BilibiliPlayerAdapter: VideoPlayerAdapter {
    func load(into webView: WKWebView, videoID: String, startSeconds: Double) {
        let start = max(0, Int(startSeconds.rounded()))
        let query: String
        if videoID.lowercased().hasPrefix("av") {
            query = "aid=\(String(videoID.dropFirst(2)))"
        } else {
            query = "bvid=\(videoID)"
        }
        let url = URL(string: "https://player.bilibili.com/player.html?\(query)&page=1&high_quality=1&danmaku=0&autoplay=0&t=\(start)")!
        var request = URLRequest(url: url)
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue(VideoPlayerIdentity.safariUserAgent, forHTTPHeaderField: "User-Agent")
        VideoPlayerLog.write("bilibili loadRequest video=\(videoID) url=\(url.absoluteString)")
        webView.load(request)
    }
}

enum VideoPlayerFactory {
    static func adapter(for platform: VideoPlatform) -> VideoPlayerAdapter {
        switch platform {
        case .youtube: YouTubePlayerAdapter()
        case .bilibili: BilibiliPlayerAdapter()
        }
    }
}

final class VideoPlayerNavigationLogger: NSObject, WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        Self.log(navigationAction)
        decisionHandler(.allow)
    }

    static func log(_ navigationAction: WKNavigationAction) {
        let request = navigationAction.request
        guard let url = request.url?.absoluteString else { return }
        let interesting = url.contains("youtube") || url.contains("googlevideo") || url.contains("ytimg")
            || url.contains("bilibili") || url.contains("dev.local") || url.contains("about:")
        guard interesting else { return }
        let referer = Self.sanitizedURLString(request.value(forHTTPHeaderField: "Referer") ?? "")
        let origin = Self.sanitizedURLString(request.value(forHTTPHeaderField: "Origin") ?? "")
        let main = navigationAction.targetFrame?.isMainFrame == true ? "main" : "sub"
        let short = Self.sanitizedURLString(url)
        VideoPlayerLog.write("nav \(main) url=\(short) referer=\(referer) origin=\(origin)")
    }

    static func sanitizedURLString(_ raw: String) -> String {
        guard !raw.isEmpty else { return raw }
        var text = raw
        if let url = URL(string: raw), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let sensitive: Set<String> = [
                "password", "passwd", "token", "access_token", "refresh_token", "id_token",
                "cookie", "code", "client_secret", "clientsecret"
            ]
            if let items = components.queryItems {
                components.queryItems = items.map { item in
                    if sensitive.contains(item.name.lowercased()) {
                        return URLQueryItem(name: item.name, value: "redacted")
                    }
                    return item
                }
            }
            text = components.string ?? raw
        }
        if text.count > 220 {
            return String(text.prefix(220)) + "…"
        }
        return text
    }
}

enum PlayerLoadState: Equatable {
    case loading
    case ready
    case failed(String)
}

struct EmbeddedVideoPlayer: NSViewRepresentable {
    let item: VideoItem
    var onProgress: (UUID, Double, Double, Bool) -> Void
    var onReady: () -> Void
    var onError: (String, Int?) -> Void
    var onLoadState: (PlayerLoadState) -> Void

    func makeNSView(context: Context) -> PlayerHostView {
        PlayerHostView()
    }

    func updateNSView(_ host: PlayerHostView, context: Context) {
        VideoPlayerSession.shared.bind(
            item: item,
            to: host,
            onProgress: onProgress,
            onReady: onReady,
            onError: onError,
            onLoadState: onLoadState
        )
    }

    static func dismantleNSView(_ host: PlayerHostView, coordinator: ()) {
        VideoPlayerSession.shared.unbind(from: host)
    }

    static func makeConfiguredWebView(messageHandler: WKScriptMessageHandler, navigationDelegate: WKNavigationDelegate?) -> WKWebView {
        let config = WKWebViewConfiguration()
        let user = WKUserContentController()
        user.add(messageHandler, name: "player")
        user.addUserScript(WKUserScript(source: youtubeHookScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        user.addUserScript(WKUserScript(source: bilibiliHookScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        user.addUserScript(WKUserScript(source: captionInterceptScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = user
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.isElementFullscreenEnabled = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = VideoPlayerSession.websiteDataStore
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = navigationDelegate
        view.setValue(false, forKey: "drawsBackground")
        view.customUserAgent = VideoPlayerIdentity.safariUserAgent
        view.allowsBackForwardNavigationGestures = true
        view.clipsToBounds = true
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        return view
    }

    /// 仅在直接打开 youtube.com/embed 主框架时挂钩，不注入到嵌套 iframe。
    static let youtubeHookScript = """
    (function() {
        if (window.__readerYTHook) return;
        if (!/(^|\\.)youtube\\.com$|(^|\\.)youtube-nocookie\\.com$/.test(location.hostname)) return;
        window.__readerYTHook = true;
        function mediaPlaybackID() {
            try {
                var p = window.player || (typeof player !== 'undefined' ? player : null);
                if (p && typeof p.getVideoData === 'function') {
                    var data = p.getVideoData();
                    if (data && data.video_id) return String(data.video_id);
                }
            } catch (e) {}
            var path = String(location.pathname || '');
            var idx = path.indexOf('/embed/');
            if (idx >= 0) {
                var id = path.substring(idx + 7).split('/')[0].split('?')[0];
                if (id) return id;
            }
            try {
                var params = new URLSearchParams(location.search || '');
                return params.get('bvid') || (params.get('aid') ? ('av' + params.get('aid')) : '') || '';
            } catch (e) { return ''; }
        }
        function post(payload) {
            try {
                if (!payload) return;
                var mediaID = mediaPlaybackID();
                if (mediaID) payload.video = mediaID;
                window.webkit.messageHandlers.player.postMessage(payload);
            } catch (e) {}
        }
        post({
            type: 'debug',
            origin: String(location.origin),
            href: String(location.href),
            referrer: String(document.referrer)
        });
        function bind(p) {
            if (!p || window.__readerYTBound) return;
            if (typeof p.getCurrentTime !== 'function') return;
            window.__readerYTBound = true;
            window.player = p;
            try {
                post({ type: 'ready', current: p.getCurrentTime(), duration: p.getDuration() });
            } catch (e) {
                post({ type: 'ready', current: 0, duration: 0, note: String(e) });
            }
            try {
                p.addEventListener('onStateChange', function(s) {
                    var state = (typeof s === 'number') ? s : (s && s.data);
                    try {
                        post({ type: 'state', state: state, current: p.getCurrentTime(), duration: p.getDuration() });
                    } catch (e) {
                        post({ type: 'state', state: state });
                    }
                });
                p.addEventListener('onError', function(e) {
                    var code = (typeof e === 'number') ? e : (e && e.data);
                    post({ type: 'error', code: code });
                });
            } catch (e) {
                post({ type: 'debug', note: 'addEventListener failed ' + String(e) });
            }
        }
        function find() {
            var p = document.getElementById('movie_player');
            if (p && typeof p.getCurrentTime === 'function') { bind(p); return true; }
            return false;
        }
        var n = 0;
        var iv = setInterval(function() {
            n += 1;
            if (find() || n > 60) clearInterval(iv);
        }, 200);
        setInterval(function() {
            if (!window.player || typeof window.player.getCurrentTime !== 'function') return;
            try {
                post({ type: 'time', current: window.player.getCurrentTime(), duration: window.player.getDuration() });
            } catch (e) {}
        }, 1000);
    })();
    """

    static let bilibiliHookScript = """
    (function() {
        if (window.__readerPlayerHook) return;
        if (!/(^|\\.)bilibili\\.com$/.test(location.hostname)) return;
        window.__readerPlayerHook = true;
        function mediaPlaybackID() {
            try {
                var p = window.player || (typeof player !== 'undefined' ? player : null);
                if (p && typeof p.getVideoData === 'function') {
                    var data = p.getVideoData();
                    if (data && data.video_id) return String(data.video_id);
                }
            } catch (e) {}
            var path = String(location.pathname || '');
            var idx = path.indexOf('/embed/');
            if (idx >= 0) {
                var id = path.substring(idx + 7).split('/')[0].split('?')[0];
                if (id) return id;
            }
            try {
                var params = new URLSearchParams(location.search || '');
                return params.get('bvid') || (params.get('aid') ? ('av' + params.get('aid')) : '') || '';
            } catch (e) { return ''; }
        }
        function post(payload) {
            try {
                if (!payload) return;
                var mediaID = mediaPlaybackID();
                if (mediaID) payload.video = mediaID;
                window.webkit.messageHandlers.player.postMessage(payload);
            } catch (e) {}
        }
        post({
            type: 'debug',
            origin: String(location.origin),
            href: String(location.href),
            referrer: String(document.referrer)
        });
        var postedReady = false;
        function tick() {
            var media = document.querySelector('video');
            if (!media) return;
            var duration = media.duration;
            var hasDuration = typeof duration === 'number' && isFinite(duration) && duration > 0;
            if (!postedReady && (hasDuration || media.readyState >= 2)) {
                postedReady = true;
                post({ type: 'ready', current: media.currentTime || 0, duration: hasDuration ? duration : 0 });
            }
            if (postedReady) {
                post({ type: 'time', current: media.currentTime || 0, duration: hasDuration ? duration : 0 });
            }
        }
        setInterval(tick, 1000);
        document.addEventListener('DOMContentLoaded', tick);
        setTimeout(tick, 1500);
    })();
    """


    /// 在播放器页面拦截 YouTube 自己的 timedtext 请求。正文往往必须带上播放器会话里的来源令牌，独立 URLSession 会得到空响应。
    static let captionInterceptScript = """
    (function() {
        if (window.__readerCaptionHook) return;
        if (!/(^|\\.)youtube\\.com$|(^|\\.)youtube-nocookie\\.com$/.test(location.hostname)) return;
        window.__readerCaptionHook = true;
        window.__readerCaptionCache = window.__readerCaptionCache || [];
        function interesting(url) {
            if (!url) return false;
            var value = String(url);
            return value.indexOf('/api/timedtext') >= 0 || value.indexOf('timedtext') >= 0;
        }
        function deliver(url, text) {
            if (!text) return;
            var entry = { url: String(url || ''), text: String(text) };
            window.__readerCaptionCache.push(entry);
            try {
                var videoID = '';
                try {
                    if (window.player && typeof window.player.getVideoData === 'function') {
                        var data = window.player.getVideoData();
                        if (data && data.video_id) videoID = String(data.video_id);
                    }
                } catch (e2) {}
                if (!videoID) {
                    var path = String(location.pathname || '');
                    var idx = path.indexOf('/embed/');
                    if (idx >= 0) videoID = path.substring(idx + 7).split('/')[0].split('?')[0];
                }
                window.webkit.messageHandlers.player.postMessage({
                    type: 'captions',
                    video: videoID,
                    url: entry.url.slice(0, 400),
                    body: entry.text
                });
            } catch (e) {}
        }
        var origFetch = window.fetch;
        if (typeof origFetch === 'function') {
            window.fetch = function() {
                var args = arguments;
                var input = args[0];
                var url = (input && input.url) ? input.url : String(input || '');
                return origFetch.apply(this, args).then(function(res) {
                    try {
                        var finalURL = (res && res.url) ? res.url : url;
                        if (interesting(url) || interesting(finalURL)) {
                            res.clone().text().then(function(text) { deliver(finalURL, text); }).catch(function() {});
                        }
                    } catch (e) {}
                    return res;
                });
            };
        }
        var XHR = window.XMLHttpRequest;
        if (XHR && XHR.prototype) {
            var open = XHR.prototype.open;
            var send = XHR.prototype.send;
            XHR.prototype.open = function(method, url) {
                this.__readerCaptionURL = String(url || '');
                return open.apply(this, arguments);
            };
            XHR.prototype.send = function() {
                var xhr = this;
                xhr.addEventListener('load', function() {
                    try {
                        var finalURL = xhr.responseURL || xhr.__readerCaptionURL || '';
                        if (interesting(xhr.__readerCaptionURL) || interesting(finalURL)) {
                            deliver(finalURL, xhr.responseText || '');
                        }
                    } catch (e) {}
                });
                return send.apply(this, arguments);
            };
        }
    })();
    """

    @MainActor
    final class PlayerCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var onProgress: (UUID, Double, Double, Bool) -> Void
        var onReady: () -> Void
        var onError: (String, Int?) -> Void
        var onLoadState: (PlayerLoadState) -> Void
        weak var webView: WKWebView?
        var currentID: UUID?
        private var lastPosition: Double = 0
        private var lastDuration: Double = 0
        private(set) var didReady = false
        private var pendingSeek: Double?
        private var tearingDown = false
        private(set) var currentVideoID = ""
        private var currentPlatform: VideoPlatform = .youtube
        private var didFallbackToEmbed = false
        private var eventGeneration: UInt64 = 0
        var documentURLOverride: URL?
        private var restoreAttempts = 0
        private var loadTimeoutTask: Task<Void, Never>?
        fileprivate var captionContinuations: [CheckedContinuation<[CaptionCue], Never>] = []
        fileprivate var lastCaptionCues: [CaptionCue] = []

        static let pauseAndTimeScript = """
        (function() {
            var current = 0, duration = 0;
            try {
                if (window.player && typeof window.player.getCurrentTime === 'function') {
                    current = window.player.getCurrentTime() || 0;
                    duration = window.player.getDuration() || 0;
                    if (typeof window.player.pauseVideo === 'function') window.player.pauseVideo();
                }
            } catch (e) {}
            try {
                document.querySelectorAll('video').forEach(function(v) {
                    if (!current) current = v.currentTime || 0;
                    if (!duration && typeof v.duration === 'number' && isFinite(v.duration)) duration = v.duration;
                    v.pause();
                });
            } catch (e) {}
            return { current: current, duration: duration };
        })();
        """

        init(
            onProgress: @escaping (UUID, Double, Double, Bool) -> Void,
            onReady: @escaping () -> Void,
            onError: @escaping (String, Int?) -> Void,
            onLoadState: @escaping (PlayerLoadState) -> Void = { _ in }
        ) {
            self.onProgress = onProgress
            self.onReady = onReady
            self.onError = onError
            self.onLoadState = onLoadState
        }

        func attachExistingOrLoad(item: VideoItem) {
            if currentID == item.id, !tearingDown, currentVideoID == item.videoID {
                if didReady, let webView, isPlayerDocument(webView.url, platform: item.platform, videoID: item.videoID) {
                    return
                }
                // 同一支视频已在加载或等待挂钩，不能因为 SwiftUI 的 updateNSView 再调一次 load()。
                if let url = webView?.url, !webView!.isLoading, !isPlayerDocument(url, platform: item.platform, videoID: item.videoID),
                   url.scheme != "about" {
                    VideoPlayerLog.write(
                        "player leftover document, reloading video=\(item.videoID) url=\(VideoPlayerNavigationLogger.sanitizedURLString(url.absoluteString))"
                    )
                } else {
                    return
                }
            }
            if currentID != nil, currentID != item.id {
                pauseAndFlush()
            }
            load(item: item)
        }

        func seek(to seconds: Double) {
            lastPosition = seconds
            emitProgress(for: currentID, position: lastPosition, duration: lastDuration)
            if !didReady || webView == nil {
                pendingSeek = seconds
                VideoPlayerLog.write("player seek queued t=\(seconds)")
                return
            }
            pendingSeek = nil
            let script = """
            (function() {
                var t = \(seconds);
                if (window.player && typeof window.player.seekTo === 'function') {
                    window.player.seekTo(t, true);
                    return 'yt';
                }
                var videos = document.querySelectorAll('video');
                if (videos.length) {
                    videos[0].currentTime = t;
                    return 'html5';
                }
                return 'none';
            })();
            """
            webView?.evaluateJavaScript(script) { _, error in
                if let error {
                    VideoPlayerLog.write("player seek failed error=\(error.localizedDescription)")
                } else {
                    VideoPlayerLog.write("player seek requested t=\(seconds)")
                }
            }
        }

        func pauseAndFlush() {
            let flushID = currentID
            let flushVideoID = currentVideoID
            let generation = eventGeneration
            if lastPosition > 0 || lastDuration > 0 {
                emitProgress(for: flushID, position: lastPosition, duration: lastDuration, flush: true)
            }
            guard let webView else { return }
            let script = Self.pauseAndTimeScript
            webView.evaluateJavaScript(script) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let error {
                        VideoPlayerLog.write("player pause failed video=\(flushVideoID) error=\(error.localizedDescription)")
                    }
                    var current = 0.0
                    var duration = 0.0
                    if let body = result as? [String: Any] {
                        current = self.doubleValue(body["current"])
                        duration = self.doubleValue(body["duration"])
                    }
                    let stale = self.eventGeneration != generation || self.currentID != flushID
                    if stale {
                        if let flushID, current > 0 || duration > 0 {
                            self.emitProgress(for: flushID, position: current, duration: duration, flush: true)
                        }
                        VideoPlayerLog.write(
                            "player pause flushed prior video=\(flushVideoID) current=\(current) duration=\(duration) stale=true active=\(self.currentVideoID)"
                        )
                        return
                    }
                    if current > 0 { self.lastPosition = current }
                    if duration > 0 { self.lastDuration = duration }
                    if self.lastPosition > 0 || self.lastDuration > 0 {
                        self.emitProgress(for: flushID, position: self.lastPosition, duration: self.lastDuration, flush: true)
                    }
                    VideoPlayerLog.write(
                        "player paused video=\(self.currentVideoID) current=\(self.lastPosition) duration=\(self.lastDuration)"
                    )
                }
            }
        }

        func load(item: VideoItem, resetRestore: Bool = true) {
            loadTimeoutTask?.cancel()
            eventGeneration += 1
            let generation = eventGeneration
            tearingDown = false
            didReady = false
            if resetRestore { restoreAttempts = 0 }
            currentID = item.id
            currentVideoID = item.videoID
            currentPlatform = item.platform
            lastPosition = item.playbackPosition
            lastDuration = item.durationSeconds ?? 0
            didFallbackToEmbed = false
            lastCaptionCues = []
            onLoadState(.loading)
            guard let webView else {
                VideoPlayerLog.write("load skipped, webView is nil id=\(item.videoID)")
                return
            }
            webView.navigationDelegate = self
            webView.uiDelegate = self
            // 不要在旧文档上改写 __readerPlaybackID。否则旧页面的计时器会带着新 ID
            // 和新文档尚未出现时的旧时长一起上报，把上一条视频的数据写到当前条目。
            VideoPlayerSession.shared.noteLoadStart()
            VideoPlayerLog.write("player load start platform=\(item.platform.rawValue) video=\(item.videoID) generation=\(generation) position=\(item.playbackPosition)")
            VideoPlayerFactory.adapter(for: item.platform).load(
                into: webView,
                videoID: item.videoID,
                startSeconds: item.playbackPosition
            )
            startLoadTimeout(generation: generation, videoID: item.videoID)
        }

        private func startLoadTimeout(generation: UInt64, videoID: String) {
            loadTimeoutTask?.cancel()
            loadTimeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled else { return }
                guard self.eventGeneration == generation, !self.didReady, !self.tearingDown else { return }
                VideoPlayerLog.write("player load timeout video=\(videoID)")
                let message = "视频加载时间过长，可以重试。"
                self.onLoadState(.failed(message))
                self.onError(message, nil)
            }
        }

        func teardown() {
            tearingDown = true
            loadTimeoutTask?.cancel()
            loadTimeoutTask = nil
            if lastPosition > 0 || lastDuration > 0 {
                emitProgress(for: currentID, position: lastPosition, duration: lastDuration, flush: true)
            }
            VideoPlayerLog.write("player dismantled video=\(currentVideoID) lastCurrent=\(lastPosition) duration=\(lastDuration)")
            webView?.stopLoading()
            webView?.navigationDelegate = nil
            webView?.configuration.userContentController.removeScriptMessageHandler(forName: "player")
            webView = nil
            currentID = nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !tearingDown else { return }
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            handlePlayerEvent(body, type: type)
        }

        var eventDocumentURL: URL? { documentURLOverride ?? webView?.url }

        func acceptsPlaybackEvent(messageVideo: String, type: String) -> Bool {
            if tearingDown { return false }
            if messageVideo.isEmpty || messageVideo != currentVideoID {
                return false
            }
            if let url = eventDocumentURL {
                return isPlayerDocument(url, platform: currentPlatform, videoID: currentVideoID)
            }
            // 单元测试没有 WKWebView 时，只按资源 ID 判断。
            return webView == nil
        }

        func handlePlayerEvent(_ body: [String: Any], type: String) {
            let messageVideo = body["video"] as? String ?? ""
            if type == "captions" {
                if !messageVideo.isEmpty, messageVideo != currentVideoID {
                    VideoPlayerLog.write("ignored stale caption event eventVideo=\(messageVideo) current=\(currentVideoID)")
                    return
                }
                if let url = eventDocumentURL, !isPlayerDocument(url, platform: currentPlatform, videoID: currentVideoID) {
                    VideoPlayerLog.write("ignored caption event on leftover document current=\(currentVideoID)")
                    return
                }
                handleCaptionPayload(body)
                return
            }
            if type == "debug" {
                let origin = body["origin"] as? String ?? ""
                let href = body["href"] as? String ?? ""
                let referrer = body["referrer"] as? String ?? ""
                let note = body["note"] as? String ?? ""
                VideoPlayerLog.write("player debug video=\(currentVideoID) origin=\(VideoPlayerNavigationLogger.sanitizedURLString(origin)) href=\(VideoPlayerNavigationLogger.sanitizedURLString(href)) referrer=\(VideoPlayerNavigationLogger.sanitizedURLString(referrer)) \(note)")
                return
            }
            if !acceptsPlaybackEvent(messageVideo: messageVideo, type: type) {
                VideoPlayerLog.write("ignored stale player event type=\(type) eventVideo=\(messageVideo) current=\(currentVideoID) document=\(VideoPlayerNavigationLogger.sanitizedURLString(eventDocumentURL?.absoluteString ?? "nil"))")
                return
            }
            let current = doubleValue(body["current"])
            let duration = doubleValue(body["duration"])
            if current > 0 { lastPosition = current }
            if duration > 0 { lastDuration = duration }
            switch type {
            case "ready":
                markReady(current: current, duration: duration, note: body["note"] as? String ?? "")
            case "time":
                if !didReady {
                    markReady(current: current, duration: duration, note: "implicit")
                }
                emitProgress(for: currentID, position: lastPosition, duration: lastDuration)
            case "state":
                let state = intValue(body["state"])
                VideoPlayerLog.write("onStateChange platform=\(currentPlatform.rawValue) video=\(currentVideoID) state=\(state) current=\(current) duration=\(duration)")
                if !didReady {
                    markReady(current: current, duration: duration, note: "implicit")
                }
                emitProgress(for: currentID, position: lastPosition, duration: lastDuration)
            case "error":
                let code = intValue(body["code"])
                let note = body["note"] as? String ?? ""
                VideoPlayerLog.write("onError platform=\(currentPlatform.rawValue) video=\(currentVideoID) code=\(code) \(note)")
                handlePlayerError(code: code, note: note)
            default:
                VideoPlayerLog.write("player message type=\(type) video=\(currentVideoID) body=\(body)")
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            VideoPlayerNavigationLogger.log(navigationAction)
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            if isMainFrame, YouTubeAccountURL.isSignInOrAccountURL(navigationAction.request.url) {
                VideoPlayerLog.write("blocked in-player account navigation url=\(navigationAction.request.url?.absoluteString ?? "nil")")
                decisionHandler(.cancel)
                presentWebsiteLogin(starting: navigationAction.request.url)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleNavigationError(error, stage: "didFail")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleNavigationError(error, stage: "didFailProvisional")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let urlText = VideoPlayerNavigationLogger.sanitizedURLString(webView.url?.absoluteString ?? "nil")
            VideoPlayerLog.write("navigation finished platform=\(currentPlatform.rawValue) video=\(currentVideoID) url=\(urlText) ready=\(didReady)")
            if webView.url?.scheme == "about" {
                return
            }
            if YouTubeAccountURL.isSignInOrAccountURL(webView.url) {
                VideoPlayerLog.write("account document finished in player, restoring video=\(currentVideoID)")
                presentWebsiteLogin(starting: webView.url)
                restoreCurrentVideo(reason: "account-document")
                return
            }
            if isPlayerDocument(webView.url, platform: currentPlatform, videoID: currentVideoID) {
                restoreAttempts = 0
                if !didReady {
                    onLoadState(.ready)
                }
                Task { @MainActor in
                    await inspectYouTubeChallenge(in: webView)
                }
                return
            }
            VideoPlayerLog.write("player left video document, will restore video=\(currentVideoID) url=\(urlText)")
            restoreCurrentVideo(reason: "left-document")
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            let url = navigationAction.request.url
            if YouTubeAccountURL.isSignInOrAccountURL(url) {
                VideoPlayerLog.write("account popup redirected to login panel url=\(url?.absoluteString ?? "nil")")
                presentWebsiteLogin(starting: url)
                return nil
            }
            VideoPlayerLog.write("ignored player popup url=\(url?.absoluteString ?? "nil")")
            return nil
        }

        func presentWebsiteLogin(starting url: URL?) {
            YouTubeWebsiteLoginSession.shared.present(starting: url) { [weak self] outcome in
                self?.restorePlayerAfterWebsiteLogin(outcome)
            }
        }

        func reloadCurrentVideo() {
            restoreCurrentVideo(reason: "manual", resetAttempts: true)
        }

        func restoreCurrentVideo(reason: String, resetAttempts: Bool = false) {
            guard !currentVideoID.isEmpty, let id = currentID else { return }
            if resetAttempts {
                restoreAttempts = 0
            } else {
                restoreAttempts += 1
                if restoreAttempts > 2 {
                    let message = "播放器离开了视频页面。可以重试，或回到视频。"
                    VideoPlayerLog.write("player restore gave up reason=\(reason) video=\(currentVideoID)")
                    onLoadState(.failed(message))
                    onError(message, nil)
                    return
                }
            }
            let item = VideoItem(
                id: id,
                platform: currentPlatform,
                videoID: currentVideoID,
                canonicalURL: "",
                originalURL: "",
                title: "",
                author: "",
                durationSeconds: lastDuration > 0 ? lastDuration : nil,
                thumbnailURL: "",
                sourceLabel: "",
                playbackPosition: lastPosition,
                lastPlayedAt: nil,
                createdAt: Date(),
                updatedAt: Date()
            )
            VideoPlayerLog.write("player restore reason=\(reason) attempt=\(restoreAttempts) video=\(currentVideoID) position=\(lastPosition)")
            load(item: item, resetRestore: resetAttempts)
        }

        private func restorePlayerAfterWebsiteLogin(_ outcome: YouTubeWebsiteLoginSession.Outcome) {
            switch outcome {
            case .completed:
                VideoPlayerLog.write("website login completed, restoring player video=\(currentVideoID)")
            case .cancelled:
                VideoPlayerLog.write("website login cancelled, restoring player video=\(currentVideoID)")
            case .failed(let message):
                VideoPlayerLog.write("website login failed, restoring player video=\(currentVideoID) error=\(message)")
            }
            restoreCurrentVideo(reason: "website-login", resetAttempts: true)
        }


        func markReady(current: Double, duration: Double, note: String) {
            if current > 0 { lastPosition = current }
            if duration > 0 { lastDuration = duration }
            let already = didReady
            didReady = true
            restoreAttempts = 0
            loadTimeoutTask?.cancel()
            if !already {
                VideoPlayerLog.write("onReady platform=\(currentPlatform.rawValue) video=\(currentVideoID) current=\(lastPosition) duration=\(lastDuration) \(note)")
            }
            onLoadState(.ready)
            if !already {
                onReady()
            }
            emitProgress(for: currentID, position: lastPosition, duration: lastDuration)
            if let pendingSeek {
                seek(to: pendingSeek)
            }
        }

        func handleCaptionPayload(_ body: [String: Any]) {
            let text = body["body"] as? String ?? ""
            let url = body["url"] as? String ?? ""
            let cues = YouTubeCaptionFetcher.parseCaptionBody(text)
            VideoPlayerLog.write("caption intercept video=\(currentVideoID) bytes=\(text.utf8.count) cues=\(cues.count) url=\(VideoPlayerNavigationLogger.sanitizedURLString(url))")
            guard !cues.isEmpty else { return }
            lastCaptionCues = cues
            finishCaptionWait(cues)
            CaptionSession.shared.ingestPlayerCaptions(videoID: currentVideoID, cues: cues, sourceURL: url)
        }

        private func finishCaptionWait(_ cues: [CaptionCue]) {
            let waiters = captionContinuations
            captionContinuations = []
            waiters.forEach { $0.resume(returning: cues) }
        }

        func requestCaptionCapture() async -> [CaptionCue] {
            if !lastCaptionCues.isEmpty { return lastCaptionCues }
            guard let webView else { return [] }
            _ = try? await webView.evaluateJavaScript(Self.enableCaptionsScript)
            try? await Task.sleep(nanoseconds: 800_000_000)
            if let cached = try? await webView.evaluateJavaScript(Self.readCaptionCacheScript) as? String,
               !cached.isEmpty {
                let cues = YouTubeCaptionFetcher.parseCaptionBody(cached)
                if !cues.isEmpty {
                    lastCaptionCues = cues
                    return cues
                }
            }
            if !lastCaptionCues.isEmpty { return lastCaptionCues }
            return await withCheckedContinuation { (continuation: CheckedContinuation<[CaptionCue], Never>) in
                self.captionContinuations.append(continuation)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                    if !self.captionContinuations.isEmpty {
                        self.finishCaptionWait(self.lastCaptionCues)
                    }
                }
            }
        }

        static let enableCaptionsScript = """
        (function() {
            try {
                if (window.player && typeof window.player.loadModule === 'function') {
                    try { window.player.loadModule('captions'); } catch (e) {}
                    try { window.player.setOption('captions', 'track', { languageCode: 'en' }); } catch (e) {}
                    try { window.player.setOption('captions', 'reload', true); } catch (e) {}
                }
            } catch (e) {}
            try {
                var button = document.querySelector('.ytp-subtitles-button');
                if (button && button.getAttribute('aria-pressed') === 'false') { button.click(); }
            } catch (e) {}
            return true;
        })();
        """

        static let readCaptionCacheScript = """
        (function() {
            var cache = window.__readerCaptionCache || [];
            for (var i = cache.length - 1; i >= 0; i--) {
                if (cache[i] && cache[i].text) return cache[i].text;
            }
            return '';
        })();
        """

        func emitProgress(for id: UUID?, position: Double, duration: Double, flush: Bool = false) {
            guard let id else { return }
            onProgress(id, position, duration, flush)
        }

        func isPlayerDocument(_ url: URL?, platform: VideoPlatform, videoID: String) -> Bool {
            guard let url, !videoID.isEmpty else { return false }
            let host = (url.host ?? "").lowercased()
            let path = url.path
            let query = url.query ?? ""
            switch platform {
            case .youtube:
                let youtubeHost = host == "www.youtube.com" || host == "youtube.com"
                    || host == "www.youtube-nocookie.com" || host == "youtube-nocookie.com"
                return youtubeHost && path.contains("/embed/") && path.contains(videoID)
            case .bilibili:
                let playerHost = host == "player.bilibili.com" || host.hasSuffix(".bilibili.com")
                if !playerHost { return false }
                if query.contains("bvid=\(videoID)") { return true }
                if videoID.lowercased().hasPrefix("av"), query.contains("aid=\(videoID.dropFirst(2))") { return true }
                if query.contains("aid=\(videoID)") { return true }
                return path.contains("player") && query.contains(videoID)
            }
        }

        private func handlePlayerError(code: Int?, note: String) {
            if currentPlatform == .youtube, code == 150 || code == 153 || VideoPlayerIdentity.isBotChallenge(note) {
                recoverYouTubeIfNeeded(note: note)
                return
            }
            onError(Self.message(forErrorCode: code, platform: currentPlatform), code)
        }

        private func recoverYouTubeIfNeeded(note: String) {
            let compact = note.replacingOccurrences(of: "\n", with: " ")
            guard !didFallbackToEmbed, let webView, !currentVideoID.isEmpty else {
                VideoPlayerLog.write("youtube challenge kept in-player video=\(currentVideoID) note=\(compact)")
                return
            }
            didFallbackToEmbed = true
            VideoPlayerLog.write("youtube fallback to top-level embed video=\(currentVideoID)")
            YouTubePlayerAdapter(style: .embedRequest(referer: VideoPlayerIdentity.refererURL, nocookie: false))
                .load(into: webView, videoID: currentVideoID, startSeconds: lastPosition)
        }

        private func inspectYouTubeChallenge(in webView: WKWebView) async {
            guard currentPlatform == .youtube, !tearingDown else { return }
            let script = "(function(){ var node = document.querySelector('.ytp-error') || document.body; return (node && node.innerText ? node.innerText : '').slice(0, 400); })()"
            let raw = try? await webView.evaluateJavaScript(script) as? String
            guard let raw, VideoPlayerIdentity.isBotChallenge(raw) else { return }
            let compact = raw.replacingOccurrences(of: "\n", with: " ")
            VideoPlayerLog.write("youtube challenge visible video=\(currentVideoID) text=\(compact)")
        }

        private func handleNavigationError(_ error: Error, stage: String) {
            guard !tearingDown else { return }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                VideoPlayerLog.write("\(stage) cancelled video=\(currentVideoID) (ignored)")
                return
            }
            VideoPlayerLog.write("\(stage) video=\(currentVideoID) error=\(nsError.domain) code=\(nsError.code) \(error.localizedDescription)")
            if didReady { return }
            onError("播放器页面加载失败：\(error.localizedDescription)", nsError.code)
        }

        private func doubleValue(_ raw: Any?) -> Double {
            if let value = raw as? Double { return value }
            if let value = raw as? Int { return Double(value) }
            if let value = raw as? NSNumber { return value.doubleValue }
            if let value = raw as? String, let number = Double(value) { return number }
            return 0
        }

        private func intValue(_ raw: Any?) -> Int? {
            if let value = raw as? Int { return value }
            if let value = raw as? Double { return Int(value) }
            if let value = raw as? NSNumber { return value.intValue }
            if let value = raw as? String, let number = Int(value) { return number }
            return nil
        }

        static func message(forErrorCode code: Int?, platform: VideoPlatform) -> String {
            switch (platform, code) {
            case (.youtube, 153):
                return "YouTube 错误 153：嵌入请求缺少有效的应用身份（HTTP Referer）。"
            case (.youtube, 101), (.youtube, 150):
                return "该视频不允许被嵌入播放，或需要 YouTube 账户验证。请使用独立的登录窗口完成播放验证。验证只针对播放，不能用来获取任意视频的字幕。"
            case (.youtube, 100):
                return "找不到这段 YouTube 视频。"
            case (.youtube, 2):
                return "YouTube 视频参数无效。"
            case (.youtube, 5):
                return "YouTube HTML5 播放器出错。"
            default:
                if let code {
                    return "播放器无法嵌入这段视频（错误码 \(code)）。"
                }
                return "播放器无法嵌入这段视频。"
            }
        }
    }
}

enum VideoPlayerProbe {
    @MainActor
    static func runIfRequested() {
        guard CommandLine.arguments.contains("--test-youtube-player") else { return }
        Task { @MainActor in
            await run()
        }
    }

    @MainActor
    private static func run() async {
        VideoPlayerLog.write("probe start official=\(VideoPlayerIdentity.officialRefererURL.absoluteString) playback=\(VideoPlayerIdentity.refererString) host=\(VideoPlayerIdentity.playbackHost) ua=\(VideoPlayerIdentity.safariUserAgent)")
        let official = VideoPlayerIdentity.officialRefererURL
        let playback = VideoPlayerIdentity.refererURL
        let trials: [(String, YouTubeLoadStyle)] = [
            ("iframe-official", .iframeHTML(baseURL: official)),
            ("iframe-playback", .iframeHTML(baseURL: playback)),
            ("embed-official", .embedRequest(referer: official, nocookie: false)),
            ("embed-playback", .embedRequest(referer: playback, nocookie: false)),
            ("nocookie-playback", .embedRequest(referer: playback, nocookie: true)),
        ]
        var winner: YouTubeLoadStyle?
        for (name, style) in trials {
            let result = await probeYouTube(videoID: "jNQXAC9IVRw", style: style, autoPlay: true)
            VideoPlayerLog.write("probe trial name=\(name) video=jNQXAC9IVRw \(result)")
            if result.contains("ready=true"), result.contains("error=none"), result.contains("played=true") {
                winner = style
                VideoPlayerLog.write("probe winner=\(name)")
                break
            }
        }
        let confirmed = winner ?? .iframeHTML(baseURL: playback)
        if winner == nil {
            VideoPlayerLog.write("probe no full winner, falling back to playback identity for remaining checks")
        }
        for id in ["jNQXAC9IVRw", "M7lc1UVf-VE"] {
            let result = await probeYouTube(videoID: id, style: confirmed, autoPlay: true)
            VideoPlayerLog.write("probe confirm platform=youtube video=\(id) style=\(confirmed) \(result)")
        }
        let bili = await probeInWindow(platform: .bilibili, videoID: "BV1xx411c7mD", autoPlay: true, load: { webView in
            VideoPlayerFactory.adapter(for: .bilibili).load(into: webView, videoID: "BV1xx411c7mD", startSeconds: 0)
        })
        VideoPlayerLog.write("probe result platform=bilibili video=BV1xx411c7mD \(bili)")
        VideoPlayerLog.write("probe finished")
    }

    @MainActor
    private static func probeYouTube(videoID: String, style: YouTubeLoadStyle, autoPlay: Bool) async -> String {
        await probeInWindow(platform: .youtube, videoID: videoID, autoPlay: autoPlay, load: { webView in
            YouTubePlayerAdapter(style: style).load(into: webView, videoID: videoID, startSeconds: 0)
        })
    }

    @MainActor
    private static func probeInWindow(platform: VideoPlatform, videoID: String, autoPlay: Bool, load: (WKWebView) -> Void) async -> String {
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 640, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "Player Probe \(videoID)"
        let collector = ProbeCollector()
        let webView = EmbeddedVideoPlayer.makeConfiguredWebView(messageHandler: collector, navigationDelegate: collector)
        webView.uiDelegate = collector
        webView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        window.contentView = webView
        window.makeKeyAndOrderFront(nil)
        load(webView)
        let readyDeadline = Date().addingTimeInterval(12)
        while Date() < readyDeadline && !collector.ready && collector.errorCode == nil {
            try? await Task.sleep(for: .milliseconds(200))
        }
        if collector.ready && collector.errorCode == nil {
            try? await Task.sleep(for: .seconds(3))
        }
        if autoPlay, collector.ready, collector.errorCode == nil, collector.currentTime <= 0.2, !(collector.note.map(VideoPlayerIdentity.isBotChallenge) ?? false) {
            let playResult = try? await webView.evaluateJavaScript("""
            (function() {
                if (window.player && typeof window.player.playVideo === 'function') {
                    try { window.player.playVideo(); return 'playVideo'; } catch (e) { return 'playVideo-error ' + String(e); }
                }
                var media = document.querySelector('video');
                if (media) { media.play(); return 'video.play'; }
                var btn = document.querySelector('.ytp-large-play-button, button.ytp-play-button');
                if (btn) { btn.click(); return 'click-play'; }
                return 'no-player';
            })()
            """)
            VideoPlayerLog.write("probe play invoke video=\(videoID) result=\(String(describing: playResult))")
            try? await Task.sleep(for: .seconds(4))
        }
        if let errorText = try? await webView.evaluateJavaScript("""
        (function() {
            var iframe = document.querySelector('iframe');
            var node = document.querySelector('.ytp-error') || document.querySelector('.ytp-error-content-wrap') || document.body;
            return JSON.stringify({
                iframeSrc: iframe ? iframe.src : '',
                text: (node && node.innerText ? node.innerText : '').slice(0, 300)
            });
        })()
        """) as? String {
            collector.note = (collector.note.map { $0 + " | " } ?? "") + errorText.replacingOccurrences(of: "\n", with: " ")
        }
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "player")
        window.close()
        let played = collector.states.contains(1) || collector.currentTime > 0.2
        var parts = [
            "ready=\(collector.ready)",
            "error=\(collector.errorCode.map(String.init) ?? "none")",
            "states=\(collector.states.map(String.init).joined(separator: ","))",
            "current=\(collector.currentTime)",
            "duration=\(collector.duration)",
            "played=\(played)"
        ]
        if let note = collector.note, !note.isEmpty {
            parts.append("note=\(note)")
        }
        return parts.joined(separator: " ")
    }
}

@MainActor
final class ProbeCollector: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // 探测视图同样不得把弹窗页面装进自身，以免登录页撑破容器。
        return nil
    }

    var ready = false
    var errorCode: Int?
    var states: [Int] = []
    var currentTime: Double = 0
    var duration: Double = 0
    var note: String?

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        VideoPlayerNavigationLogger.log(navigationAction)
        decisionHandler(.allow)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        if let current = body["current"] as? Double { currentTime = current }
        if let current = body["current"] as? Int { currentTime = Double(current) }
        if let value = body["duration"] as? Double { duration = value }
        if let value = body["duration"] as? Int { duration = Double(value) }
        switch type {
        case "ready":
            ready = true
            if let readyNote = body["note"] as? String, !readyNote.isEmpty {
                note = readyNote
            }
            VideoPlayerLog.write("probe onReady current=\(currentTime) duration=\(duration) \(note ?? "")")
        case "state":
            if let state = body["state"] as? Int {
                states.append(state)
                VideoPlayerLog.write("probe onStateChange state=\(state) current=\(currentTime)")
            } else if let state = body["state"] as? Double {
                states.append(Int(state))
                VideoPlayerLog.write("probe onStateChange state=\(Int(state)) current=\(currentTime)")
            }
        case "error":
            if let code = body["code"] as? Int {
                errorCode = code
            } else if let code = body["code"] as? Double {
                errorCode = Int(code)
            }
            if let errorNote = body["note"] as? String, !errorNote.isEmpty {
                note = errorNote
            }
            VideoPlayerLog.write("probe onError code=\(errorCode ?? -1) note=\(note ?? "")")
        case "debug":
            let origin = body["origin"] as? String ?? ""
            let href = body["href"] as? String ?? ""
            let referrer = body["referrer"] as? String ?? ""
            let note = body["note"] as? String ?? ""
            VideoPlayerLog.write("probe debug origin=\(origin) href=\(href) referrer=\(referrer) \(note)")
        default:
            break
        }
    }
}
