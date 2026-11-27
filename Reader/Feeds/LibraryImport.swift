import AppKit
import Foundation

enum LibraryImport {
    static let importedFeedURL = "reader://imported-articles"
    static let importedFeedTitle = "导入的文章"

    static func isNetworkURL(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        return scheme == "http" || scheme == "https"
    }

    static func isNetworkFeed(_ feed: Feed) -> Bool {
        guard let url = URL(string: feed.feedURL) else { return false }
        return isNetworkURL(url)
    }

    static func normalizeURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("view-source:") {
            text = String(text.dropFirst("view-source:".count))
        }
        if !text.contains("://") {
            text = "https://" + text
        }
        guard let url = URL(string: text), isNetworkURL(url), url.host != nil else {
            return nil
        }
        return url
    }

    static func addSubscription(from raw: String, store: LibraryStore) async throws -> (feed: Feed, isNew: Bool) {
        guard let startURL = normalizeURL(raw) else {
            throw FeedError.network("请输入有效的网址")
        }
        if let existing = store.feed(withURL: startURL.absoluteString) {
            return (existing, false)
        }
        let fetched = try await fetch(startURL)
        if let parsed = try? FeedParser.parse(data: fetched.data, responseURL: fetched.finalURL) {
            return try insertParsedFeed(parsed, feedURL: fetched.finalURL, store: store)
        }
        let html = String(data: fetched.data, encoding: .utf8)
            ?? String(data: fetched.data, encoding: .isoLatin1)
            ?? String(decoding: fetched.data, as: UTF8.self)
        let discovered = discoverFeedURLs(in: html, base: fetched.finalURL)
        for candidate in discovered {
            if let existing = store.feed(withURL: candidate.absoluteString) {
                return (existing, false)
            }
            do {
                let feedData = try await fetch(candidate)
                let parsed = try FeedParser.parse(data: feedData.data, responseURL: feedData.finalURL)
                return try insertParsedFeed(parsed, feedURL: feedData.finalURL, store: store)
            } catch {
                continue
            }
        }
        throw FeedError.notAFeed
    }

    static func importArticle(from raw: String, store: LibraryStore) async throws -> ImportedArticleResult {
        guard let startURL = normalizeURL(raw) else {
            throw FeedError.network("请输入有效的网址")
        }
        if let existing = store.articleID(matchingURL: startURL.absoluteString) {
            return ImportedArticleResult(articleID: existing.id, feedID: existing.feedID, isNew: false)
        }
        let fetched = try await fetch(startURL)
        if (try? FeedParser.parse(data: fetched.data, responseURL: fetched.finalURL)) != nil {
            throw FeedError.network("这是订阅源地址，请改用「添加订阅源」")
        }
        let html = String(data: fetched.data, encoding: .utf8)
            ?? String(data: fetched.data, encoding: .isoLatin1)
            ?? String(decoding: fetched.data, as: UTF8.self)
        let page = WebPageExtractor.extract(html: html, url: fetched.finalURL)
        let canonical = fetched.finalURL.absoluteString
        if let existing = store.articleID(matchingURL: canonical) {
            return ImportedArticleResult(articleID: existing.id, feedID: existing.feedID, isNew: false)
        }
        let feed = try store.importedArticlesFeed()
        let inserted = try store.insertImportedArticle(
            feed: feed,
            url: canonical,
            title: page.title,
            author: page.author,
            publishedAt: page.publishedAt,
            excerpt: page.excerpt,
            html: page.contentHTML
        )
        return ImportedArticleResult(articleID: inserted.id, feedID: feed.id, isNew: inserted.isNew)
    }

    private static func insertParsedFeed(_ parsed: ParsedFeed, feedURL: URL, store: LibraryStore) throws -> (feed: Feed, isNew: Bool) {
        let urlString = feedURL.absoluteString
        if let existing = store.feed(withURL: urlString) {
            return (existing, false)
        }
        let title = (parsed.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? feedURL.host
            ?? "未命名订阅源"
        let color = StableID.mutedColor(from: urlString)
        let feed = Feed(
            id: StableID.uuid("feed", urlString),
            folderID: nil,
            title: title,
            feedURL: urlString,
            siteURL: parsed.siteURL ?? defaultSiteURL(from: feedURL),
            monogram: StableID.monogram(for: title),
            colorRed: color.0,
            colorGreen: color.1,
            colorBlue: color.2
        )
        try store.insertFeed(feed)
        return (feed, true)
    }

    private static func defaultSiteURL(from feedURL: URL) -> String {
        var components = URLComponents(url: feedURL, resolvingAgainstBaseURL: false)
        components?.path = ""
        components?.query = nil
        components?.fragment = nil
        return components?.url?.absoluteString ?? feedURL.absoluteString
    }

    static func discoverFeedURLs(in html: String, base: URL) -> [URL] {
        var result: [URL] = []
        let pattern = try! NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive])
        let range = NSRange(html.startIndex..., in: html)
        pattern.enumerateMatches(in: html, options: [], range: range) { match, _, _ in
            guard let match, let swiftRange = Range(match.range, in: html) else { return }
            let tag = String(html[swiftRange])
            let rel = attribute(tag, "rel")?.lowercased() ?? ""
            let type = attribute(tag, "type")?.lowercased() ?? ""
            let href = attribute(tag, "href") ?? ""
            let isAlternate = rel.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init).contains("alternate")
            let isFeedType = type.contains("rss") || type.contains("atom") || type.contains("json") || type == "text/xml" || type == "application/xml"
            let looksLikeFeed = href.contains("rss") || href.contains("atom") || href.contains("feed")
            guard (isAlternate && (isFeedType || looksLikeFeed)) || (isFeedType && !href.isEmpty) else { return }
            if let url = URL(string: href, relativeTo: base)?.absoluteURL, isNetworkURL(url) {
                if !result.contains(url) {
                    result.append(url)
                }
            }
        }
        return result
    }

    private static func attribute(_ tag: String, _ name: String) -> String? {
        let pattern = try! NSRegularExpression(
            pattern: name + "\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))",
            options: [.caseInsensitive]
        )
        let range = NSRange(tag.startIndex..., in: tag)
        guard let match = pattern.firstMatch(in: tag, options: [], range: range) else { return nil }
        for index in 1..<match.numberOfRanges {
            let r = match.range(at: index)
            if r.location != NSNotFound, let swift = Range(r, in: tag) {
                let value = String(tag[swift]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return HTMLContent.decodeEntities(value) }
            }
        }
        return nil
    }

    struct Fetched {
        var data: Data
        var finalURL: URL
    }

    static func fetch(_ url: URL) async throws -> Fetched {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,application/feed+json,application/json;q=0.8,*/*;q=0.7", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
            throw FeedError.http(http.statusCode)
        }
        if data.isEmpty {
            throw FeedError.empty
        }
        let finalURL = response.url ?? url
        return Fetched(data: data, finalURL: finalURL)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .onlyFromMainDocumentDomain
        return URLSession(configuration: configuration)
    }()
}

struct ImportedArticleResult: Sendable {
    var articleID: UUID
    var feedID: UUID
    var isNew: Bool
}

enum WebPageExtractor {
    struct Page {
        var title: String
        var author: String
        var publishedAt: Date?
        var excerpt: String
        var contentHTML: String
    }

    static func extract(html: String, url: URL) -> Page {
        let title = firstNonEmpty(
            meta(html, names: ["og:title", "twitter:title"]),
            tagContent(html, "title"),
            url.deletingPathExtension().lastPathComponent,
            url.host ?? "未命名文章"
        )
        let author = firstNonEmpty(
            meta(html, names: ["author", "article:author", "og:article:author", "twitter:creator", "byl"]),
            ""
        )
        let published = parseDate(meta(html, names: ["article:published_time", "og:updated_time", "pubdate", "date"]))
        let cleaned = stripChrome(html)
        let content = bestContent(from: cleaned) ?? body(from: cleaned) ?? cleaned
        let excerpt = HTMLContent.excerpt(from: content)
        let resolvedTitle = HTMLContent.decodeEntities(title).trimmingCharacters(in: .whitespacesAndNewlines)
        return Page(
            title: resolvedTitle.isEmpty ? (url.host ?? "未命名文章") : resolvedTitle,
            author: HTMLContent.decodeEntities(author).trimmingCharacters(in: .whitespacesAndNewlines),
            publishedAt: published,
            excerpt: excerpt,
            contentHTML: content
        )
    }

    private static func bestContent(from html: String) -> String? {
        let candidates: [(String, String)] = [
            ("article", tagBlocks(html, named: "article")),
            ("main", tagBlocks(html, named: "main")),
            ("role=main", attributeBlocks(html, idOrClassOrRole: "main")),
            ("entry-content", attributeBlocks(html, idOrClassOrRole: "entry-content")),
            ("post-content", attributeBlocks(html, idOrClassOrRole: "post-content")),
            ("topic-content", attributeBlocks(html, idOrClassOrRole: "topic-content")),
            ("markdown-body", attributeBlocks(html, idOrClassOrRole: "markdown-body")),
            ("post_content", attributeBlocks(html, idOrClassOrRole: "post_content")),
            ("article-content", attributeBlocks(html, idOrClassOrRole: "article-content")),
            ("article-body", attributeBlocks(html, idOrClassOrRole: "article-body")),
            ("article-text", attributeBlocks(html, idOrClassOrRole: "article-text")),
            ("rich-content", attributeBlocks(html, idOrClassOrRole: "rich-content")),
            ("blog-content", attributeBlocks(html, idOrClassOrRole: "blog-content")),
            ("topic_content", attributeBlocks(html, idOrClassOrRole: "topic_content")),
            ("post-body", attributeBlocks(html, idOrClassOrRole: "post-body")),
            ("postbody", attributeBlocks(html, idOrClassOrRole: "postbody")),
            ("markdown-content", attributeBlocks(html, idOrClassOrRole: "markdown-content")),
            ("content", attributeBlocks(html, idOrClassOrRole: "content"))
        ].flatMap { name, blocks in blocks.map { (name, $0) } }

        let tight: Set<String> = [
            "entry-content", "post-content", "topic-content", "markdown-body",
            "post_content", "article-content", "article-body", "article-text", "rich-content",
            "blog-content", "topic_content", "markdown-content"
        ]
        let usable = candidates.filter { _, html in
            !HTMLContent.plainText(from: html).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || HTMLContent.imageCount(in: html) > 0
        }
        let preferred = usable.filter { tight.contains($0.0) }
        if !preferred.isEmpty {
            // 同名正文容器可能出现多次（例如论坛主帖与回复）。用该名称第一次出现的块，避免把回帖或整页导航当成正文。
            let grouped = Dictionary(grouping: preferred, by: { $0.0 })
            var bestName: String?
            var bestNameScore = 0
            for (name, blocks) in grouped {
                guard let first = blocks.first else { continue }
                let score = contentScore(name: name, html: first.1)
                if score > bestNameScore {
                    bestNameScore = score
                    bestName = name
                }
            }
            if let bestName, let first = grouped[bestName]?.first {
                return first.1
            }
        }
        var best: String?
        var bestScore = 80
        for (name, block) in usable {
            let score = contentScore(name: name, html: block)
            if score > bestScore {
                bestScore = score
                best = block
            }
        }
        return best
    }

    private static func contentScore(name: String, html: String) -> Int {
        let text = HTMLContent.plainText(from: html)
        let images = HTMLContent.imageCount(in: html)
        guard text.count > 0 || images > 0 else { return 0 }
        var score = text.count + images * 180
        if HTMLContent.hasStructuralMarkup(html) {
            score += 200
        }
        if html.count > 0 {
            score += Int((Double(text.count) / Double(html.count)) * 400)
        }
        let lower = text.lowercased()
        let chrome = ["登录后回复", "请登录后", "发表回复", "leave a reply", "add a comment", "log in to reply", "cookie policy"]
        for token in chrome where lower.contains(token) {
            score -= 120
        }
        let specific = [
            "entry-content", "post-content", "topic-content", "markdown-body",
            "post_content", "article-content", "article-body", "article-text", "rich-content",
            "blog-content", "topic_content", "post-body", "postbody", "markdown-content"
        ]
        if specific.contains(name) {
            score += 240
        }
        if name == "main" || name == "role=main" || name == "content" {
            score -= 80
        }
        return score
    }

    private static func body(from html: String) -> String? {
        tagBlocks(html, named: "body").first
    }

    private static func stripChrome(_ html: String) -> String {
        var result = html
        let patterns = [
            #"(?is)<script\b[^>]*>.*?</script>"#,
            #"(?is)<style\b[^>]*>.*?</style>"#,
            #"(?is)<noscript\b[^>]*>.*?</noscript>"#,
            #"(?is)<svg\b[^>]*>.*?</svg>"#,
            #"(?is)<iframe\b[^>]*>.*?</iframe>"#,
            #"(?is)<nav\b[^>]*>.*?</nav>"#,
            #"(?is)<footer\b[^>]*>.*?</footer>"#,
            #"(?is)<form\b[^>]*>.*?</form>"#,
            #"(?is)<!--.*?-->"#
        ]
        for pattern in patterns {
            result = result.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return result
    }

    private static func tagContent(_ html: String, _ name: String) -> String? {
        let pattern = try! NSRegularExpression(pattern: "<\(name)\\b[^>]*>(.*?)</\(name)>", options: [.caseInsensitive, .dotMatchesLineSeparators])
        let range = NSRange(html.startIndex..., in: html)
        guard let match = pattern.firstMatch(in: html, options: [], range: range),
              match.numberOfRanges > 1,
              let swift = Range(match.range(at: 1), in: html) else { return nil }
        return HTMLContent.decodeEntities(String(html[swift])).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func tagBlocks(_ html: String, named name: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: "<\(name)\\b[^>]*>.*?</\(name)>", options: [.caseInsensitive, .dotMatchesLineSeparators])
        return matches(pattern, in: html)
    }

    private static func attributeBlocks(_ html: String, idOrClassOrRole token: String) -> [String] {
        let escaped = NSRegularExpression.escapedPattern(for: token)
        let pattern = try! NSRegularExpression(
            pattern: "<([a-z0-9]+)[^>]*(?:id|class|role)\\s*=\\s*[\"'][^\"']*(?<![A-Za-z0-9_-])\(escaped)(?![A-Za-z0-9_-])[^\"']*[\"'][^>]*>",
            options: [.caseInsensitive]
        )
        let range = NSRange(html.startIndex..., in: html)
        var result: [String] = []
        pattern.enumerateMatches(in: html, options: [], range: range) { match, _, _ in
            guard let match, let start = Range(match.range, in: html),
                  let nameRange = Range(match.range(at: 1), in: html) else { return }
            let name = String(html[nameRange])
            if let block = extractElement(html, from: start.lowerBound, name: name) {
                result.append(block)
            }
        }
        return result
    }

    private static func extractElement(_ html: String, from start: String.Index, name: String) -> String? {
        let lower = html.lowercased()
        let startOffset = html.distance(from: html.startIndex, to: start)
        let open = "<" + name.lowercased()
        let close = "</" + name.lowercased() + ">"
        var depth = 0
        var index = startOffset
        let chars = Array(lower.utf8) // not used; scan with ranges
        _ = chars
        var search = start
        while search < html.endIndex {
            let remaining = lower[search...]
            if remaining.hasPrefix(close), depth <= 1 {
                let end = html.index(search, offsetBy: close.count, limitedBy: html.endIndex) ?? html.endIndex
                return String(html[start..<end])
            }
            if remaining.hasPrefix(close) {
                depth -= 1
                search = html.index(search, offsetBy: close.count, limitedBy: html.endIndex) ?? html.endIndex
                if depth <= 0 {
                    return String(html[start..<search])
                }
                continue
            }
            if remaining.hasPrefix(open) {
                let after = html.index(search, offsetBy: open.count, limitedBy: html.endIndex) ?? html.endIndex
                let next = after < html.endIndex ? lower[after] : " "
                if next == ">" || next == " " || next == "\n" || next == "\t" || next == "/" {
                    depth += 1
                }
            }
            search = html.index(after: search)
            // Safety: don't scan forever
            index += 1
            if index > startOffset + 400_000 { break }
        }
        return nil
    }

    private static func matches(_ pattern: NSRegularExpression, in html: String) -> [String] {
        let range = NSRange(html.startIndex..., in: html)
        return pattern.matches(in: html, options: [], range: range).compactMap { match in
            guard let swift = Range(match.range, in: html) else { return nil }
            return String(html[swift])
        }
    }

    private static func meta(_ html: String, names: [String]) -> String? {
        let pattern = try! NSRegularExpression(
            pattern: "<meta\\b[^>]*>",
            options: [.caseInsensitive]
        )
        let range = NSRange(html.startIndex..., in: html)
        var map: [String: String] = [:]
        pattern.enumerateMatches(in: html, options: [], range: range) { match, _, _ in
            guard let match, let swift = Range(match.range, in: html) else { return }
            let tag = String(html[swift])
            let key = (attr(tag, "property") ?? attr(tag, "name") ?? attr(tag, "itemprop") ?? "").lowercased()
            let content = attr(tag, "content") ?? attr(tag, "value") ?? ""
            if !key.isEmpty, !content.isEmpty {
                map[key] = content
            }
        }
        for name in names {
            if let value = map[name.lowercased()], !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func attr(_ tag: String, _ name: String) -> String? {
        let pattern = try! NSRegularExpression(
            pattern: name + "\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))",
            options: [.caseInsensitive]
        )
        let range = NSRange(tag.startIndex..., in: tag)
        guard let match = pattern.firstMatch(in: tag, options: [], range: range) else { return nil }
        for index in 1..<match.numberOfRanges {
            let r = match.range(at: index)
            if r.location != NSNotFound, let swift = Range(r, in: tag) {
                let value = String(tag[swift]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return HTMLContent.decodeEntities(value) }
            }
        }
        return nil
    }

    private static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: raw) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: raw) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd", "yyyy/MM/dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }

    private static func firstNonEmpty(_ values: String?...) -> String {
        for value in values {
            if let value {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return ""
    }
}

enum URLPrompt {
    @MainActor
    static func run(title: String, message: String, confirm: String, placeholder: String = "https://") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "取消")
        let field = NSTextField(string: "")
        field.placeholderString = placeholder
        field.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        field.isAutomaticTextCompletionEnabled = false
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    @MainActor
    static func inform(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
