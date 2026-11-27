import Foundation

enum VideoLinkParser {
    static func isVideoURL(_ raw: String) -> Bool {
        parse(raw) != nil
    }

    static func parse(_ raw: String) -> ParsedVideoLink? {
        guard let url = LibraryImport.normalizeURL(raw) ?? URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return parse(url)
    }

    static func parse(_ url: URL) -> ParsedVideoLink? {
        if let youtube = parseYouTube(url) { return youtube }
        if let bili = parseBilibili(url) { return bili }
        return nil
    }

    static func resolveIfNeeded(_ url: URL) async throws -> URL {
        let host = url.host?.lowercased() ?? ""
        guard host == "b23.tv" || host.hasSuffix(".b23.tv") else {
            return url
        }
        let fetched = try await LibraryImport.fetch(url)
        return fetched.finalURL
    }

    static func parseResolving(_ raw: String) async throws -> ParsedVideoLink {
        guard let start = LibraryImport.normalizeURL(raw) else {
            throw FeedError.network("请输入有效的视频链接")
        }
        if let parsed = parse(start) {
            return parsed
        }
        let resolved = try await resolveIfNeeded(start)
        if let parsed = parse(resolved) {
            return parsed
        }
        throw FeedError.network("暂时只支持 YouTube 和哔哩哔哩链接")
    }

    private static func parseYouTube(_ url: URL) -> ParsedVideoLink? {
        let host = url.host?.lowercased() ?? ""
        let path = url.path
        var videoID: String?
        if host == "youtu.be" || host == "www.youtu.be" {
            videoID = path.split(separator: "/").first.map(String.init)
        } else if isYouTubeHost(host) {
            if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
               let value = query.first(where: { $0.name == "v" })?.value {
                videoID = value
            } else {
                let parts = path.split(separator: "/").map(String.init)
                if let index = parts.firstIndex(where: { ["embed", "shorts", "live", "v"].contains($0) }),
                   parts.indices.contains(index + 1) {
                    videoID = parts[index + 1]
                }
            }
        }
        guard let id = normalizeYouTubeID(videoID) else { return nil }
        let canonical = URL(string: "https://www.youtube.com/watch?v=\(id)")!
        return ParsedVideoLink(platform: .youtube, videoID: id, canonicalURL: canonical, originalURL: url)
    }

    private static func parseBilibili(_ url: URL) -> ParsedVideoLink? {
        let host = url.host?.lowercased() ?? ""
        guard isBilibiliHost(host) else { return nil }
        let path = url.path
        let combined = path + "?" + (url.query ?? "")
        if let bv = firstMatch(combined, pattern: #"BV[0-9A-Za-z]{10}"#) {
            let canonical = URL(string: "https://www.bilibili.com/video/\(bv)")!
            return ParsedVideoLink(platform: .bilibili, videoID: bv, canonicalURL: canonical, originalURL: url)
        }
        if let av = firstMatch(combined, pattern: #"(?:av|aid=)(\d+)"#, group: 1) {
            let videoID = "av" + av
            let canonical = URL(string: "https://www.bilibili.com/video/\(videoID)")!
            return ParsedVideoLink(platform: .bilibili, videoID: videoID, canonicalURL: canonical, originalURL: url)
        }
        return nil
    }

    private static func isYouTubeHost(_ host: String) -> Bool {
        host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be" || host.hasSuffix(".youtu.be") || host == "youtube-nocookie.com" || host.hasSuffix(".youtube-nocookie.com")
    }

    private static func isBilibiliHost(_ host: String) -> Bool {
        host == "bilibili.com" || host.hasSuffix(".bilibili.com") || host == "b23.tv" || host.hasSuffix(".b23.tv") || host == "player.bilibili.com"
    }

    private static func normalizeYouTubeID(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if let cut = value.firstIndex(where: { $0 == "?" || $0 == "&" || $0 == "#" }) {
            value = String(value[..<cut])
        }
        guard value.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    private static func firstMatch(_ text: String, pattern: String, group: Int = 0) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > group,
              let swift = Range(match.range(at: group), in: text) else { return nil }
        return String(text[swift])
    }
}

enum VideoMetadataService {
    static func fetch(for link: ParsedVideoLink) async -> VideoMetadata {
        switch link.platform {
        case .youtube:
            return await youtube(link)
        case .bilibili:
            return await bilibili(link)
        }
    }

    private static func youtube(_ link: ParsedVideoLink) async -> VideoMetadata {
        var title = "YouTube 视频"
        var author = ""
        var thumbnail = "https://i.ytimg.com/vi/\(link.videoID)/hqdefault.jpg"
        var duration: Double?
        if let url = URL(string: "https://www.youtube.com/oembed?format=json&url=\(link.canonicalURL.absoluteString)"),
           let data = try? await LibraryImport.fetch(url).data,
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            title = string(object["title"], fallback: title)
            author = string(object["author_name"], fallback: author)
            thumbnail = string(object["thumbnail_url"], fallback: thumbnail)
        }
        if let page = try? await LibraryImport.fetch(link.canonicalURL).data,
           let html = String(data: page, encoding: .utf8) {
            if let seconds = firstGroup(html, pattern: #""lengthSeconds"\s*:\s*"(\d+)""#) ?? firstGroup(html, pattern: #""approxDurationMs"\s*:\s*"(\d+)""#) {
                if html.contains("approxDurationMs"), let ms = Double(seconds), html.contains("\"approxDurationMs\"") && (firstGroup(html, pattern: #""lengthSeconds"\s*:\s*"(\d+)""#) == nil) {
                    duration = ms / 1000
                } else if let value = Double(seconds) {
                    duration = html.contains("approxDurationMs") && seconds.count > 5 ? value / 1000 : value
                }
            }
            if let seconds = firstGroup(html, pattern: #""lengthSeconds"\s*:\s*"(\d+)""#), let value = Double(seconds) {
                duration = value
            } else if let ms = firstGroup(html, pattern: #""approxDurationMs"\s*:\s*"(\d+)""#), let value = Double(ms) {
                duration = value / 1000
            }
        }
        return VideoMetadata(title: title, author: author, durationSeconds: duration, thumbnailURL: thumbnail)
    }

    private static func bilibili(_ link: ParsedVideoLink) async -> VideoMetadata {
        var title = "哔哩哔哩视频"
        var author = ""
        var thumbnail = ""
        var duration: Double?
        let query: String
        if link.videoID.lowercased().hasPrefix("av") {
            query = "aid=\(link.videoID.dropFirst(2))"
        } else {
            query = "bvid=\(link.videoID)"
        }
        if let url = URL(string: "https://api.bilibili.com/x/web-interface/view?\(query)"),
           let data = try? await LibraryImport.fetch(url).data,
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let dataObject = object["data"] as? [String: Any] {
            title = string(dataObject["title"], fallback: title)
            if let owner = dataObject["owner"] as? [String: Any] {
                author = string(owner["name"], fallback: author)
            }
            thumbnail = string(dataObject["pic"], fallback: thumbnail)
            if let value = dataObject["duration"] as? Double {
                duration = value
            } else if let value = dataObject["duration"] as? Int {
                duration = Double(value)
            }
        }
        if title == "哔哩哔哩视频" || thumbnail.isEmpty {
            if let data = try? await LibraryImport.fetch(link.canonicalURL).data,
               let html = String(data: data, encoding: .utf8) {
                if let ogTitle = firstGroup(html, pattern: #"<meta[^>]+property="og:title"[^>]+content="([^"]+)""#) {
                    title = HTMLContent.decodeEntities(ogTitle)
                }
                if let ogImage = firstGroup(html, pattern: #"<meta[^>]+property="og:image"[^>]+content="([^"]+)""#) {
                    thumbnail = HTMLContent.decodeEntities(ogImage)
                }
            }
        }
        return VideoMetadata(title: title, author: author, durationSeconds: duration, thumbnailURL: thumbnail)
    }

    private static func string(_ value: Any?, fallback: String) -> String {
        if let value = value as? String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? fallback : trimmed
        }
        return fallback
    }

    private static func firstGroup(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let swift = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[swift])
    }
}
