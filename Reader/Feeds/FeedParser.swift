import Foundation

struct ParsedItem: Sendable {
    var title: String
    var url: String
    var uniqueKey: String
    var author: String
    var publishedAt: Date?
    var excerpt: String
    var contentHTML: String
    var usedFullContentField: Bool = false
    var tags: [String] = []
}

struct ParsedFeed: Sendable {
    var title: String?
    var siteURL: String?
    var iconURL: String? = nil
    var items: [ParsedItem]
}

enum FeedParser {
    static func parse(data: Data, responseURL: URL?) throws -> ParsedFeed {
        let trimmed = Self.trim(data)
        let sample = sampleText(trimmed)
        if sample.hasPrefix("{") {
            return try parseJSON(trimmed)
        }
        if sample.contains("<rss") || sample.contains("<feed") || sample.contains("<rdf") || sample.contains("<?xml") || sample.contains("<item") || sample.contains("<entry") {
            return try parseXML(trimmed)
        }
        throw FeedError.notAFeed
    }


    private static func sampleText(_ data: Data, limit: Int = 512) -> String {
        var slice = Data(data.prefix(limit))
        while !slice.isEmpty, String(data: slice, encoding: .utf8) == nil {
            slice.removeLast()
        }
        return (String(data: slice, encoding: .utf8) ?? String(decoding: slice, as: UTF8.self))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func trim(_ data: Data) -> Data {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes = bytes.dropFirst(3)
        }
        return Data(bytes)
    }

    private static func parseJSON(_ data: Data) throws -> ParsedFeed {
        let object = try JSONSerialization.jsonObject(with: data)
        guard let root = object as? [String: Any], let items = root["items"] as? [[String: Any]] else {
            throw FeedError.notAFeed
        }
        let parsed = items.compactMap { item -> ParsedItem? in
            let title = stringValue(item["title"]).trimmingCharacters(in: .whitespacesAndNewlines)
            let url = firstNonEmpty(stringValue(item["url"]), stringValue(item["external_url"]))
            let id = firstNonEmpty(stringValue(item["id"]), url, title)
            if title.isEmpty && url.isEmpty { return nil }
            let html = firstNonEmpty(stringValue(item["content_html"]), stringValue(item["content_text"]))
            let summary = stringValue(item["summary"])
            let usedFull = !stringValue(item["content_html"]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            var tags: [String] = []
            if let rawTags = item["tags"] as? [String] {
                tags = rawTags
            } else if let rawTags = item["tags"] as? [[String: Any]] {
                tags = rawTags.compactMap { $0["name"] as? String ?? $0["title"] as? String }
            }
            let author: String
            if let authors = item["authors"] as? [[String: Any]], let name = authors.first?["name"] as? String {
                author = name
            } else if let authorObject = item["author"] as? [String: Any] {
                author = stringValue(authorObject["name"])
            } else {
                author = stringValue(item["author"])
            }
            return ParsedItem(
                title: title.isEmpty ? url : title,
                url: url,
                uniqueKey: id.isEmpty ? title : id,
                author: author,
                publishedAt: FeedDate.parse(firstNonEmpty(stringValue(item["date_published"]), stringValue(item["published"]))),
                excerpt: summary.isEmpty ? HTMLContent.excerpt(from: html) : HTMLContent.excerpt(from: summary),
                contentHTML: html.isEmpty ? summary : html,
                usedFullContentField: usedFull && !html.isEmpty,
                tags: tags
            )
        }
        let icon = firstNonEmpty(stringValue(root["icon"]), stringValue(root["favicon"]))
        return ParsedFeed(
            title: stringValue(root["title"]),
            siteURL: stringValue(root["home_page_url"]),
            iconURL: icon.isEmpty ? nil : icon,
            items: parsed
        )
    }

    private static func parseXML(_ data: Data) throws -> ParsedFeed {
        let parser = XMLParser(data: data)
        let delegate = XMLDelegate()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        guard parser.parse() else {
            throw FeedError.parse(parser.parserError?.localizedDescription ?? "无法解析订阅源")
        }
        guard !delegate.items.isEmpty || delegate.channelTitle != nil else {
            throw FeedError.notAFeed
        }
        return ParsedFeed(title: delegate.channelTitle, siteURL: delegate.channelLink, iconURL: delegate.channelIcon, items: delegate.items)
    }

    private static func stringValue(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    private static func firstNonEmpty(_ values: String...) -> String {
        values.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
    }
}

enum FeedDate {
    static func parse(_ raw: String) -> Date? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: value) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: value) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let zoned = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, dd MMM yyyy HH:mm:ss z",
            "dd MMM yyyy HH:mm:ss Z",
            "yyyy-MM-dd'T'HH:mm:ssZ"
        ]
        for format in zoned {
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        // 无时区的日期按洛杉矶日历日解释，避免把「今天」判到相邻一天。
        formatter.timeZone = ReaderCalendar.timeZone
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }
}

private final class XMLDelegate: NSObject, XMLParserDelegate {
    var items: [ParsedItem] = []
    var channelTitle: String?
    var channelLink: String?
    var channelIcon: String?

    private var path: [String] = []
    private var text = ""
    private var currentTitle = ""
    private var currentLink = ""
    private var currentGUID = ""
    private var currentAuthor = ""
    private var currentDate = ""
    private var currentSummary = ""
    private var currentContent = ""
    private var currentTags: [String] = []
    private var currentLinkHref = ""
    private var currentLinkRel = ""
    private var currentMediaURLs: [String] = []
    private var insideItem = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
        let name = normalized(elementName)
        path.append(name)
        text = ""
        if name == "item" || name == "entry" {
            insideItem = true
            currentTitle = ""; currentLink = ""; currentGUID = ""; currentAuthor = ""
            currentDate = ""; currentSummary = ""; currentContent = ""; currentTags = []
            currentMediaURLs = []
        }
        if !insideItem {
            let href = attributes["href"] ?? attributes["url"]
            if channelIcon == nil, let href, !href.isEmpty {
                if name == "icon" || name == "logo" || name == "image" {
                    channelIcon = href
                }
            }
        }
        if name == "link" {
            currentLinkHref = attributes["href"] ?? attributes["url"] ?? ""
            currentLinkRel = attributes["rel"] ?? ""
            if let href = attributes["href"], currentLink.isEmpty || currentLinkRel == "alternate" {
                if currentLinkRel.isEmpty || currentLinkRel == "alternate" || currentLinkRel == "self" && currentLink.isEmpty {
                    if insideItem {
                        if currentLinkRel != "self" || currentLink.isEmpty {
                            if currentLinkRel == "alternate" || currentLink.isEmpty {
                                currentLink = href
                            }
                        }
                    } else if currentLinkRel != "self" && channelLink == nil {
                        channelLink = href
                    }
                }
            }
        }
        if insideItem, let mediaURL = mediaURL(from: name, attributes: attributes) {
            if !currentMediaURLs.contains(mediaURL) {
                currentMediaURLs.append(mediaURL)
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let string = String(data: CDATABlock, encoding: .utf8) {
            text += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = normalized(elementName)
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if insideItem {
            switch name {
            case "title":
                currentTitle = HTMLContent.decodeEntities(value)
            case "link":
                if currentLink.isEmpty && !value.isEmpty { currentLink = value }
            case "guid", "id":
                currentGUID = value
            case "author", "creator", "name":
                if currentAuthor.isEmpty && !isAuthorContainer(value) {
                    currentAuthor = value
                }
            case "pubdate", "published", "updated", "date", "dc:date":
                if currentDate.isEmpty || name == "published" || name == "pubdate" {
                    currentDate = value
                }
            case "description", "summary", "subtitle":
                if currentSummary.isEmpty { currentSummary = value }
            case "encoded", "content", "content:encoded":
                currentContent = value
            case "category", "tag":
                if !value.isEmpty, !currentTags.contains(value) {
                    currentTags.append(value)
                }
            default:
                break
            }
        } else {
            if name == "title", channelTitle == nil {
                channelTitle = HTMLContent.decodeEntities(value)
            }
            if name == "link", channelLink == nil, !value.isEmpty {
                channelLink = value
            }
            if channelIcon == nil, !value.isEmpty {
                let pathString = path.joined(separator: "/")
                if name == "icon" || name == "logo" || (name == "url" && pathString.contains("image")) {
                    channelIcon = HTMLContent.decodeEntities(value)
                }
            }
        }
        if name == "item" || name == "entry" {
            let usedFull = !currentContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            var html = usedFull ? currentContent : currentSummary
            html = appendMediaImages(to: html, urls: currentMediaURLs)
            let title = currentTitle.isEmpty ? currentLink : currentTitle
            if !title.isEmpty || !currentLink.isEmpty {
                let key = firstNonEmpty(currentGUID, currentLink, title)
                items.append(
                    ParsedItem(
                        title: title,
                        url: currentLink,
                        uniqueKey: key,
                        author: currentAuthor,
                        publishedAt: FeedDate.parse(currentDate),
                        excerpt: currentSummary.isEmpty ? HTMLContent.excerpt(from: html) : HTMLContent.excerpt(from: currentSummary),
                        contentHTML: html,
                        usedFullContentField: usedFull,
                        tags: currentTags
                    )
                )
            }
            insideItem = false
        }
        if !path.isEmpty { path.removeLast() }
        text = ""
    }


    private func mediaURL(from name: String, attributes: [String: String]) -> String? {
        let url = (attributes["url"] ?? attributes["href"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return nil }
        let type = (attributes["type"] ?? attributes["medium"] ?? "").lowercased()
        let isImageType = type.contains("image") || type.hasPrefix("image/")
        let looksLikeImage = url.range(of: #"(?i)\.(jpg|jpeg|png|gif|webp|avif|svg)(\?|$)"#, options: .regularExpression) != nil
        if name == "enclosure" { return (isImageType || (type.isEmpty && looksLikeImage)) ? url : nil }
        if name == "thumbnail" || name.hasSuffix(":thumbnail") { return url }
        if name.hasSuffix(":content") || name == "mediacontent" {
            return (isImageType || looksLikeImage) ? url : nil
        }
        if name == "content", attributes["url"] != nil, isImageType || looksLikeImage {
            return url
        }
        return nil
    }

    private func appendMediaImages(to html: String, urls: [String]) -> String {
        guard !urls.isEmpty else { return html }
        var result = html
        for url in urls {
            if result.contains(url) { continue }
            result += "<img src=\"\(url)\">"
        }
        return result
    }

    private func normalized(_ name: String) -> String {
        let lower = name.lowercased()
        if let index = lower.lastIndex(of: ":") {
            return String(lower[lower.index(after: index)...])
        }
        return lower
    }

    private func isAuthorContainer(_ value: String) -> Bool {
        value.contains("<") || value.count > 120
    }

    private func firstNonEmpty(_ values: String...) -> String {
        values.first { !$0.isEmpty } ?? UUID().uuidString
    }
}
