import Foundation
import WebKit

struct YouTubeCaptionListing: Sendable {
    var tracks: [YouTubeCaptionTrackInfo]
    var hasTranscriptButton: Bool
    var botWall: Bool
}

struct YouTubeCaptionTrackInfo: Sendable {
    var languageCode: String
    var kind: String
    var name: String
    var baseURL: URL
}

enum YouTubeCaptionFetcher {
    static let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    static func fetchEnglishCues(videoID: String) async throws -> (cues: [CaptionCue], info: YouTubeCaptionTrackInfo) {
        var listing = YouTubeCaptionListing(tracks: [], hasTranscriptButton: false, botWall: false)
        do {
            listing = try await listTracks(videoID: videoID)
        } catch {
            CaptionFetchLog.write("listTracks failed video=\(videoID) error=\(error.localizedDescription)")
        }
        let preferred = preferredEnglishTrack(listing.tracks)
        if let preferred {
            let downloaded = await downloadTrackResult(preferred)
            CaptionFetchLog.write(
                "urlSession track video=\(videoID) lang=\(preferred.languageCode) kind=\(preferred.kind) http=\(downloaded.statusCode) bytes=\(downloaded.byteCount) cues=\(downloaded.cues.count) type=\(downloaded.contentType)"
            )
            if !downloaded.cues.isEmpty {
                return (downloaded.cues, preferred)
            }
        }

        let playerCues = await VideoPlayerSession.shared.captureCaptions(videoID: videoID)
        if !playerCues.isEmpty {
            let info = preferred ?? YouTubeCaptionTrackInfo(
                languageCode: "en",
                kind: "",
                name: "播放器字幕",
                baseURL: URL(string: "https://www.youtube.com/api/timedtext")!
            )
            CaptionFetchLog.write("player intercept video=\(videoID) cues=\(playerCues.count)")
            return (playerCues, info)
        }

        if let cues = await PageCaptionProbe.shared.collect(videoID: videoID), !cues.isEmpty {
            let info = preferred ?? YouTubeCaptionTrackInfo(
                languageCode: "en",
                kind: "",
                name: "页面字幕",
                baseURL: URL(string: "https://www.youtube.com/api/timedtext")!
            )
            return (cues, info)
        }
        if listing.botWall && listing.tracks.isEmpty && playerCues.isEmpty {
            throw CaptionFetchFailure.botOrSignInWall
        }
        if let preferred {
            throw CaptionFetchFailure.downloadBlocked(
                trackCount: listing.tracks.count,
                language: preferred.languageCode,
                kind: preferred.kind
            )
        }
        throw listing.tracks.isEmpty ? CaptionFetchFailure.noTracks : CaptionFetchFailure.emptyResult
    }

    static func listTracks(videoID: String) async throws -> YouTubeCaptionListing {
        guard let url = URL(string: "https://www.youtube.com/watch?v=\(videoID)") else {
            throw CaptionFetchFailure.network("地址无效")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
                throw CaptionFetchFailure.network("HTTP \(http.statusCode)")
            }
            data = body
        } catch let failure as CaptionFetchFailure {
            throw failure
        } catch {
            throw CaptionFetchFailure.network(error.localizedDescription)
        }
        let html = String(data: data, encoding: .utf8) ?? ""
        let botWall = html.localizedCaseInsensitiveContains("Sign in to confirm you’re not a bot")
            || html.localizedCaseInsensitiveContains("Sign in to confirm you're not a bot")
        let tracks = parseTracks(from: html)
        return YouTubeCaptionListing(tracks: tracks, hasTranscriptButton: html.contains("getTranscriptEndpoint"), botWall: botWall)
    }

    static func preferredEnglishTrack(_ tracks: [YouTubeCaptionTrackInfo]) -> YouTubeCaptionTrackInfo? {
        let english = tracks.filter { $0.languageCode.lowercased().hasPrefix("en") }
        if let manual = english.first(where: { $0.kind != "asr" }) {
            return manual
        }
        return english.first ?? tracks.first
    }

    static func parseTracks(from html: String) -> [YouTubeCaptionTrackInfo] {
        guard let json = extractPlayerResponse(html) else { return [] }
        let captions = json["captions"] as? [String: Any]
        let renderer = captions?["playerCaptionsTracklistRenderer"] as? [String: Any]
        let list = renderer?["captionTracks"] as? [[String: Any]] ?? []
        var tracks: [YouTubeCaptionTrackInfo] = []
        for item in list {
            guard let urlString = item["baseUrl"] as? String, let url = URL(string: urlString) else { continue }
            let nameObject = item["name"] as? [String: Any]
            tracks.append(
                YouTubeCaptionTrackInfo(
                    languageCode: (item["languageCode"] as? String) ?? "",
                    kind: (item["kind"] as? String) ?? "",
                    name: (nameObject?["simpleText"] as? String) ?? "",
                    baseURL: url
                )
            )
        }
        return tracks
    }

    static func extractPlayerResponse(_ html: String) -> [String: Any]? {
        let markers = ["ytInitialPlayerResponse = ", "var ytInitialPlayerResponse = "]
        for marker in markers {
            guard let start = html.range(of: marker)?.upperBound,
                  let firstBrace = html[start...].firstIndex(of: "{") else { continue }
            var depth = 0
            var inString = false
            var escape = false
            var endIndex: String.Index?
            var index = firstBrace
            while index < html.endIndex {
                let ch = html[index]
                if inString {
                    if escape {
                        escape = false
                    } else if ch == "\\" {
                        escape = true
                    } else if ch == "\"" {
                        inString = false
                    }
                } else if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        endIndex = index
                        break
                    }
                }
                index = html.index(after: index)
            }
            guard let endIndex else { continue }
            let slice = String(html[firstBrace...endIndex])
            if let data = slice.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return json
            }
        }
        return nil
    }

    struct TrackDownloadResult: Sendable {
        var statusCode: Int
        var contentType: String
        var byteCount: Int
        var cues: [CaptionCue]
    }

    static func downloadTrack(_ track: YouTubeCaptionTrackInfo) async throws -> [CaptionCue] {
        let result = await downloadTrackResult(track)
        return result.cues
    }

    static func downloadTrackResult(_ track: YouTubeCaptionTrackInfo) async -> TrackDownloadResult {
        var last = TrackDownloadResult(statusCode: 0, contentType: "", byteCount: 0, cues: [])
        for format in ["vtt", "json3", "srv3"] {
            var url = track.baseURL
            if url.absoluteString.contains("fmt=") == false {
                let joiner = url.absoluteString.contains("?") ? "&" : "?"
                if let patched = URL(string: url.absoluteString + joiner + "fmt=\(format)") {
                    url = patched
                }
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
            request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""
                last = TrackDownloadResult(statusCode: status, contentType: type, byteCount: data.count, cues: parseCaptionData(data))
                if !last.cues.isEmpty { return last }
            } catch {
                last = TrackDownloadResult(statusCode: -1, contentType: error.localizedDescription, byteCount: 0, cues: [])
            }
        }
        return last
    }

    static func parseCaptionBody(_ text: String) -> [CaptionCue] {
        parseCaptionData(Data(text.utf8))
    }

    static func parseCaptionData(_ data: Data) -> [CaptionCue] {
        guard !data.isEmpty else { return [] }
        if let jsonCues = parseJSON3(data), !jsonCues.isEmpty {
            return jsonCues
        }
        if let parsed = try? SubtitleParser.parse(data: data, filenameHint: "track.vtt"), !parsed.cues.isEmpty {
            return parsed.cues
        }
        if let text = String(data: data, encoding: .utf8) {
            let xml = parseTimedTextXML(text)
            if !xml.isEmpty { return xml }
        }
        return []
    }

    static func parseJSON3(_ data: Data) -> [CaptionCue]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = object["events"] as? [[String: Any]] else { return nil }
        var cues: [CaptionCue] = []
        for event in events {
            let startValue = (event["tStartMs"] as? Double) ?? Double(event["tStartMs"] as? Int ?? 0)
            let durationValue = (event["dDurationMs"] as? Double) ?? Double(event["dDurationMs"] as? Int ?? 0)
            let segs = event["segs"] as? [[String: Any]] ?? []
            let text = segs.compactMap { $0["utf8"] as? String }
                .joined()
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            let start = Int(startValue.rounded())
            let end = start + Int(max(durationValue, 0).rounded())
            cues.append(
                CaptionCue(
                    id: UUID(),
                    index: cues.count,
                    startMilliseconds: start,
                    endMilliseconds: max(end, start),
                    text: text,
                    translation: nil
                )
            )
        }
        for i in cues.indices where i + 1 < cues.count && cues[i].endMilliseconds <= cues[i].startMilliseconds {
            cues[i].endMilliseconds = cues[i + 1].startMilliseconds
        }
        return cues
    }

    static func parseTimedTextXML(_ xml: String) -> [CaptionCue] {
        var cues: [CaptionCue] = []
        let pattern = #"<text[^>]*\bstart="([^"]+)"[^>]*\bdur="([^"]+)"[^>]*>([\s\S]*?)</text>"#
        let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        let altPattern = #"<text[^>]*\bstart="([^"]+)"[^>]*>([\s\S]*?)</text>"#
        let alt = try? NSRegularExpression(pattern: altPattern, options: [.caseInsensitive])
        let ns = xml as NSString
        let matches = regex?.matches(in: xml, range: NSRange(location: 0, length: ns.length)) ?? []
        if !matches.isEmpty {
            for (index, match) in matches.enumerated() {
                guard match.numberOfRanges >= 4 else { continue }
                let start = (Double(ns.substring(with: match.range(at: 1))) ?? 0) * 1000
                let duration = (Double(ns.substring(with: match.range(at: 2))) ?? 0) * 1000
                let raw = ns.substring(with: match.range(at: 3))
                let text = SubtitleParser.stripWebVTTTags(decodeXML(raw)).trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { continue }
                cues.append(
                    CaptionCue(
                        id: UUID(),
                        index: index,
                        startMilliseconds: Int(start.rounded()),
                        endMilliseconds: Int((start + max(duration, 0)).rounded()),
                        text: text,
                        translation: nil
                    )
                )
            }
            return cues
        }
        let altMatches = alt?.matches(in: xml, range: NSRange(location: 0, length: ns.length)) ?? []
        for (index, match) in altMatches.enumerated() {
            guard match.numberOfRanges >= 3 else { continue }
            let start = (Double(ns.substring(with: match.range(at: 1))) ?? 0) * 1000
            let raw = ns.substring(with: match.range(at: 2))
            let text = SubtitleParser.stripWebVTTTags(decodeXML(raw)).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            cues.append(
                CaptionCue(
                    id: UUID(),
                    index: index,
                    startMilliseconds: Int(start.rounded()),
                    endMilliseconds: Int(start.rounded()),
                    text: text,
                    translation: nil
                )
            )
        }
        for i in cues.indices where i + 1 < cues.count && cues[i].endMilliseconds <= cues[i].startMilliseconds {
            cues[i].endMilliseconds = cues[i + 1].startMilliseconds
        }
        return cues
    }

    private static func decodeXML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "\n", with: " ")
    }
}

/// 在与播放器相同的默认 Website Data Store 中打开 YouTube 页面，尝试用页面自身的会话读取字幕或官方转写面板。
@MainActor
final class PageCaptionProbe: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    static let shared = PageCaptionProbe()

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<[CaptionCue]?, Never>?
    private var timeoutTask: Task<Void, Never>?

    func collect(videoID: String) async -> [CaptionCue]? {
        if continuation != nil { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            start(videoID: videoID)
        }
    }

    private func start(videoID: String) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = VideoPlayerSession.websiteDataStore
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let user = WKUserContentController()
        user.add(self, name: "captions")
        config.userContentController = user
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
        view.navigationDelegate = self
        view.customUserAgent = YouTubeCaptionFetcher.safariUserAgent
        webView = view
        if let url = URL(string: "https://www.youtube.com/watch?v=\(videoID)") {
            view.load(URLRequest(url: url))
        }
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 22_000_000_000)
            await MainActor.run {
                self?.finish(cues: nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            self?.inject()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(cues: nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(cues: nil)
    }

    private func inject() {
        let script = """
        (function() {
          const post = (obj) => { try { window.webkit.messageHandlers.captions.postMessage(obj); } catch (e) {} };
          (async function() {
            const body = (document.body && document.body.innerText) ? document.body.innerText.slice(0, 800) : '';
            const bot = /Sign in to confirm you’re not a bot|Sign in to confirm you're not a bot/i.test(body);
            let fetchHead = '';
            let fetchLen = 0;
            let cues = [];
            try {
              const list = (window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.captions &&
                window.ytInitialPlayerResponse.captions.playerCaptionsTracklistRenderer &&
                window.ytInitialPlayerResponse.captions.playerCaptionsTracklistRenderer.captionTracks) || [];
              let chosen = list.find(t => (t.languageCode||'').startsWith('en') && t.kind !== 'asr')
                        || list.find(t => (t.languageCode||'').startsWith('en'))
                        || list[0];
              if (chosen && chosen.baseUrl) {
                let url = chosen.baseUrl;
                if (url.indexOf('fmt=') < 0) url += (url.indexOf('?') >= 0 ? '&' : '?') + 'fmt=vtt';
                const res = await fetch(url, {credentials:'include'});
                const text = await res.text();
                fetchLen = text.length;
                fetchHead = text.slice(0, 200);
                if (text.length > 20) {
                  post({type:'vtt', bot: bot, text: text});
                  return;
                }
              }
            } catch (e) {}
            const btn = Array.from(document.querySelectorAll('button, yt-button-shape button')).find(b => {
              const label = ((b.getAttribute('aria-label')||'') + ' ' + (b.innerText||'')).trim();
              return /Show transcript|显示转写|显示文字记录/i.test(label);
            });
            if (btn) { try { btn.click(); } catch (e) {} }
            await new Promise(r => setTimeout(r, 2800));
            const nodes = Array.from(document.querySelectorAll('ytd-transcript-segment-renderer'));
            cues = nodes.map(n => {
              const time = (n.querySelector('[id="segment-timestamp"], .segment-timestamp, div:first-child') && n.querySelector('[id="segment-timestamp"], .segment-timestamp, div:first-child').innerText) || '';
              const text = (n.querySelector('[id="segment-text"], .segment-text') && n.querySelector('[id="segment-text"], .segment-text').innerText) || n.innerText || '';
              return {time: String(time).trim(), text: String(text).trim()};
            });
            post({type:'panel', bot: bot, fetchLen: fetchLen, fetchHead: fetchHead, cues: cues});
          })().catch(function(e) { post({type:'error', message: String(e)}); });
        })();
        """
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else {
            finish(cues: nil)
            return
        }
        let type = body["type"] as? String ?? ""
        if type == "vtt", let text = body["text"] as? String, let data = text.data(using: .utf8),
           let parsed = try? SubtitleParser.parse(data: data, filenameHint: "track.vtt"), !parsed.cues.isEmpty {
            finish(cues: parsed.cues)
            return
        }
        if type == "panel", let items = body["cues"] as? [[String: Any]] {
            let cues = parsePanelCues(items)
            finish(cues: cues.isEmpty ? nil : cues)
            return
        }
        finish(cues: nil)
    }

    private func parsePanelCues(_ items: [[String: Any]]) -> [CaptionCue] {
        var parsed: [(Int, String)] = []
        for item in items {
            let timeRaw = item["time"] as? String ?? ""
            var text = item["text"] as? String ?? ""
            let firstLine = timeRaw.split(separator: "\n").first.map(String.init) ?? timeRaw
            var stamp = firstLine.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix(stamp) {
                text = String(text.dropFirst(stamp.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if stamp.contains(":") == false, let maybe = text.split(separator: "\n").first, maybe.contains(":") {
                stamp = String(maybe)
                text = text.split(separator: "\n").dropFirst().joined(separator: " ")
            }
            // Accept 0:12 or 00:00:12
            let normalized = stamp.count <= 5 ? "00:" + stamp : stamp
            guard let start = SubtitleParser.parseTimestamp(normalized + (normalized.contains(".") ? "" : ".000")) else { continue }
            text = SubtitleParser.stripWebVTTTags(text).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            parsed.append((start, text))
        }
        var cues: [CaptionCue] = []
        for (index, item) in parsed.enumerated() {
            let end = index + 1 < parsed.count ? parsed[index + 1].0 : item.0 + 2000
            cues.append(
                CaptionCue(
                    id: UUID(),
                    index: index,
                    startMilliseconds: item.0,
                    endMilliseconds: max(end, item.0),
                    text: item.1,
                    translation: nil
                )
            )
        }
        return cues
    }

    private func finish(cues: [CaptionCue]?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "captions")
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        continuation?.resume(returning: cues)
        continuation = nil
    }
}

enum CaptionFetchLog {
    static func write(_ message: String) {
        VideoPlayerLog.write("caption \(message)")
    }
}

