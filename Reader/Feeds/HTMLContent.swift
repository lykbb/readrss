import Foundation

enum HTMLContent {
    static func plainText(from html: String) -> String {
        let collapsed = blocks(from: html)
            .flatMap { block -> [String] in
                switch block.kind {
                case .paragraph(let text), .heading(let text), .quote(let text):
                    return [text]
                case .bullets(let items):
                    return items
                case .cover(let cover):
                    return [cover.caption]
                case .image(_, let caption):
                    return [caption]
                }
            }
            .joined(separator: " ")
        return collapsed
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func excerpt(from html: String, limit: Int = 80) -> String {
        let text = plainText(from: html)
        guard text.count > limit else { return text }
        let end = text.index(text.startIndex, offsetBy: limit)
        return String(text[..<end]) + "…"
    }

    static func blocks(from html: String) -> [ArticleBlock] {
        let decoded = decodeEntities(html)
        var result: [ArticleBlock] = []
        var index = decoded.startIndex
        var current = ""
        var currentKind = "p"
        var bullets: [String] = []

        func flushParagraph() {
            let text = current
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                switch currentKind {
                case "h":
                    result.append(ArticleBlock(id: UUID(), kind: .heading(text)))
                case "q":
                    result.append(ArticleBlock(id: UUID(), kind: .quote(text)))
                default:
                    result.append(ArticleBlock(id: UUID(), kind: .paragraph(text)))
                }
            }
            current = ""
        }

        func flushBullets() {
            let items = bullets.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !items.isEmpty {
                result.append(ArticleBlock(id: UUID(), kind: .bullets(items)))
            }
            bullets = []
        }

        while index < decoded.endIndex {
            if decoded[index] == "<" {
                if let gt = decoded[index...].firstIndex(of: ">") {
                    let rawTag = String(decoded[decoded.index(after: index)..<gt])
                    let tag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = tagName(tag)
                    let isClose = tag.hasPrefix("/")
                    switch name {
                    case "script", "style", "noscript":
                        flushParagraph()
                        if !isClose, let close = findClose(decoded, from: decoded.index(after: gt), name: name) {
                            index = close
                            continue
                        }
                    case "p", "div", "section", "article", "br", "tr":
                        flushParagraph()
                        currentKind = "p"
                    case "h1", "h2", "h3", "h4":
                        flushParagraph()
                        currentKind = isClose ? "p" : "h"
                    case "blockquote":
                        flushParagraph()
                        currentKind = isClose ? "p" : "q"
                    case "li":
                        if isClose {
                            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !text.isEmpty { bullets.append(text) }
                            current = ""
                        } else {
                            flushParagraph()
                        }
                    case "ul", "ol":
                        if isClose {
                            flushParagraph()
                            flushBullets()
                        } else {
                            flushParagraph()
                        }
                    case "img":
                        if let source = attribute(tag, "src"), let url = sanitizeURL(source) {
                            let caption = attribute(tag, "alt") ?? ""
                            result.append(ArticleBlock(id: UUID(), kind: .image(url: url, caption: caption)))
                        }
                    default:
                        break
                    }
                    index = decoded.index(after: gt)
                    continue
                }
            }
            current.append(decoded[index])
            index = decoded.index(after: index)
        }
        flushParagraph()
        flushBullets()
        if result.count > 80 {
            result = Array(result.prefix(80))
        }
        return result
    }

    private static func tagName(_ tag: String) -> String {
        let slice = tag.hasPrefix("/") ? String(tag.dropFirst()) : tag
        let name = slice.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).first.map(String.init) ?? ""
        return name.lowercased()
    }

    private static func attribute(_ tag: String, _ key: String) -> String? {
        let pattern = "\\b\(key)\\s*=\\s*(\"[^\"]*\"|'[^']*'|\\S+)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              let range = Range(match.range(at: 1), in: tag) else { return nil }
        return String(tag[range]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }

    private static func sanitizeURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") {
            return trimmed
        }
        return nil
    }

    private static func findClose(_ html: String, from: String.Index, name: String) -> String.Index? {
        let needle = "</\(name)"
        guard let range = html.range(of: needle, options: .caseInsensitive, range: from..<html.endIndex),
              let gt = html[range.upperBound...].firstIndex(of: ">") else { return nil }
        return html.index(after: gt)
    }

    static func decodeEntities(_ raw: String) -> String {
        var text = raw
        let named: [String: String] = [
            "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
            "&#39;": "'", "&apos;": "'", "&mdash;": "—", "&ndash;": "–", "&hellip;": "…"
        ]
        for (entity, replacement) in named {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        if let regex = try? NSRegularExpression(pattern: "&#(x?[0-9a-fA-F]+);") {
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed()
            for match in matches {
                guard let range = Range(match.range(at: 1), in: text),
                      let full = Range(match.range, in: text) else { continue }
                let token = String(text[range])
                let value: UInt32?
                if token.lowercased().hasPrefix("x") {
                    value = UInt32(token.dropFirst(), radix: 16)
                } else {
                    value = UInt32(token)
                }
                if let value, let scalar = UnicodeScalar(value) {
                    text.replaceSubrange(full, with: String(Character(scalar)))
                }
            }
        }
        return text
    }
}
