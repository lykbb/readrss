import Foundation

enum HTMLContent {
    static func plainText(from html: String) -> String {
        plainText(from: blocks(from: html))
    }

    static func plainText(from blocks: [ArticleBlock]) -> String {
        let collapsed = blocks.flatMap { block -> [String] in
            switch block.kind {
            case .paragraph(let rich), .heading(let rich), .quote(let rich), .callout(_, let rich):
                return [rich.text]
            case .bullets(let items):
                return items.map(\.text)
            case .cover(let cover):
                return [cover.caption]
            case .image(_, let caption):
                return [caption]
            case .code(let code):
                return [code.text]
            case .table(let table):
                return table.rows.map { $0.joined(separator: " ") }
            }
        }
        return collapsed
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func excerpt(from html: String, limit: Int = 80) -> String {
        let text = plainText(from: html)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > limit else { return text }
        let end = text.index(text.startIndex, offsetBy: limit)
        return String(text[..<end]) + "…"
    }

    static func blocks(from html: String, baseURL: URL? = nil) -> [ArticleBlock] {
        parse(html, baseURL: baseURL)
    }

    static func inferStatus(html: String, usedFullContentField: Bool) -> ArticleBodyStatus {
        inferStatus(plainText: plainText(from: html), html: html, usedFullContentField: usedFullContentField)
    }

    static func inferStatus(plainText text: String, html: String, usedFullContentField: Bool) -> ArticleBodyStatus {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .failed : .summary
        }
        if usedFullContentField {
            // 已使用完整正文栏时，只在文末带有「阅读全文」一类明确截断标记时才判为摘要。
            if hasExplicitTruncationMark(trimmed) { return .summary }
            return .complete
        }
        if looksTruncated(trimmed) { return .summary }
        return .complete
    }

    private static func hasExplicitTruncationMark(_ text: String) -> Bool {
        let lower = text.lowercased()
        let marks = ["阅读全文", "查看全文", "read more", "continue reading", "原文链接"]
        return marks.contains(where: { lower.hasSuffix($0) || lower.contains($0 + "…") || lower.contains($0 + "...") })
    }

    static func looksTruncated(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        let suffixes = ["...", "…", "[...]", "……", "阅读全文", "查看全文", "read more", "continue reading"]
        if suffixes.contains(where: { lower.hasSuffix($0) }) { return true }
        let count = trimmed.count
        let last = trimmed.unicodeScalars.last
        let sentenceEnd = CharacterSet(charactersIn: "。！？.!?;；…」』”'")
        let endsMid = last.map { !sentenceEnd.contains($0) } ?? true
        let commonCaps: Set<Int> = [200, 201, 202, 203, 240, 250, 255, 256, 300, 400, 500, 512]
        if commonCaps.contains(count) && endsMid { return true }
        if count >= 180 && count <= 260 && endsMid { return true }
        return false
    }

    static func isRicher(_ candidate: String, than existing: String) -> Bool {
        let newText = plainText(from: candidate)
        let oldText = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        if newText.isEmpty { return false }
        if oldText.isEmpty { return true }
        if hasStructuralMarkup(candidate) && !hasStructuralMarkup(existing) && newText.count >= oldText.count {
            return true
        }
        return newText.count >= max(oldText.count + 80, Int(Double(oldText.count) * 1.25))
    }

    static func hasStructuralMarkup(_ html: String) -> Bool {
        let lower = html.lowercased()
        for token in ["<pre", "<table", "<blockquote", "<ul", "<ol", "<code", "<h1", "<h2", "<h3"] {
            if lower.contains(token) { return true }
        }
        return false
    }

    private static func parse(_ html: String, baseURL: URL?) -> [ArticleBlock] {
        var result: [ArticleBlock] = []
        var index = html.startIndex
        var current = ""
        var currentKind = "p"
        var currentCallout: ArticleCalloutStyle? = nil
        var bullets: [String] = []

        func collapseParagraph(_ raw: String) -> String {
            let marker = "\u{E000}"
            return raw
                .replacingOccurrences(of: "\u{2028}", with: marker)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .replacingOccurrences(of: marker, with: "\u{2028}")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{2028}")))
        }

        func flushParagraph() {
            var rich = parseInlines(current, baseURL: baseURL)
            rich = ArticleRichText(text: collapseParagraph(rich.text), runs: rich.runs.map { run in
                let value = run.kind == .code ? run.text : collapseParagraph(run.text)
                return ArticleTextRun(kind: run.kind, text: value)
            }.filter { !$0.text.isEmpty })
            if rich.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, rich.runs.isEmpty {
                current = ""
                return
            }
            if currentKind == "q" || currentKind == "c", let typora = typoraCallout(rich) {
                result.append(ArticleBlock(id: UUID(), kind: .callout(style: typora.style, text: typora.text)))
            } else {
                switch currentKind {
                case "h":
                    result.append(ArticleBlock(id: UUID(), kind: .heading(rich)))
                case "q":
                    result.append(ArticleBlock(id: UUID(), kind: .quote(rich)))
                case "c":
                    result.append(ArticleBlock(id: UUID(), kind: .callout(style: currentCallout ?? .note, text: rich)))
                default:
                    result.append(ArticleBlock(id: UUID(), kind: .paragraph(rich)))
                }
            }
            current = ""
        }

        func flushBullets() {
            let items = bullets.map { parseInlines($0, baseURL: baseURL) }.compactMap { rich -> ArticleRichText? in
                let cleaned = ArticleRichText(
                    text: collapseParagraph(rich.text),
                    runs: rich.runs.map { ArticleTextRun(kind: $0.kind, text: $0.kind == .code ? $0.text : collapseParagraph($0.text)) }.filter { !$0.text.isEmpty }
                )
                return cleaned.isEmpty ? nil : cleaned
            }
            if !items.isEmpty {
                result.append(ArticleBlock(id: UUID(), kind: .bullets(items)))
            }
            bullets = []
        }

        while index < html.endIndex {
            if html[index] == "<" {
                if let parsed = readTag(html, from: index) {
                    let name = parsed.name
                    let isClose = parsed.isClose
                    if let title = parsed.attributes["data-tab-title"], !isClose, !title.isEmpty {
                        flushParagraph()
                        flushBullets()
                        result.append(ArticleBlock(id: UUID(), kind: .heading(.plain(decodeEntities(title)))))
                    }
                    switch name {
                    case "script", "style", "noscript", "iframe", "object", "svg":
                        flushParagraph()
                        if !isClose, let close = findClose(html, from: parsed.end, name: name) {
                            index = close
                            continue
                        }
                    case "pre":
                        if !isClose {
                            flushParagraph()
                            flushBullets()
                            if let close = findClose(html, from: parsed.end, name: "pre") {
                                let innerHTML = innerHTML(of: "pre", in: html, openEnd: parsed.end, closeEnd: close)
                                result.append(ArticleBlock(id: UUID(), kind: .code(parseCode(innerHTML, attributes: parsed.attributes))))
                                index = close
                                continue
                            }
                        }
                    case "table":
                        if !isClose {
                            flushParagraph()
                            flushBullets()
                            if let close = findClose(html, from: parsed.end, name: "table") {
                                let innerHTML = innerHTML(of: "table", in: html, openEnd: parsed.end, closeEnd: close)
                                if let table = parseTable(innerHTML) {
                                    result.append(ArticleBlock(id: UUID(), kind: .table(table)))
                                }
                                index = close
                                continue
                            }
                        }
                    case "br":
                        current.append("\u{2028}")
                    case "p", "div", "section", "article", "tr", "figure", "aside":
                        if !isClose, let style = calloutStyle(from: parsed.attributes) {
                            flushParagraph()
                            currentKind = "c"
                            currentCallout = style
                        } else if isClose || !parsed.isEmptyElement {
                            flushParagraph()
                            currentKind = "p"
                            currentCallout = nil
                        }
                    case "h1", "h2", "h3", "h4", "h5", "h6":
                        flushParagraph()
                        currentKind = isClose ? "p" : "h"
                        currentCallout = nil
                    case "blockquote":
                        flushParagraph()
                        if isClose {
                            currentKind = "p"
                            currentCallout = nil
                        } else if let style = calloutStyle(from: parsed.attributes) {
                            currentKind = "c"
                            currentCallout = style
                        } else {
                            currentKind = "q"
                            currentCallout = nil
                        }
                    case "li":
                        if isClose {
                            let text = current
                            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                bullets.append(text)
                            }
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
                        if let source = imageSource(from: parsed.attributes), let url = resolveURL(source, base: baseURL) {
                            let caption = parsed.attributes["alt"] ?? parsed.attributes["title"] ?? ""
                            flushParagraph()
                            result.append(ArticleBlock(id: UUID(), kind: .image(url: url, caption: decodeEntities(caption))))
                        }
                    case "a", "code", "kbd", "em", "i", "strong", "b":
                        // Keep inline markup in the current buffer so links and code survive flush.
                        current.append(String(html[index..<parsed.end]))
                    default:
                        break
                    }
                    index = parsed.end
                    continue
                }
            }
            current.append(html[index])
            index = html.index(after: index)
        }
        flushParagraph()
        flushBullets()
        return result
    }

    private struct ParsedTag {
        var name: String
        var isClose: Bool
        var isEmptyElement: Bool
        var attributes: [String: String]
        var end: String.Index
    }

    private static func readTag(_ html: String, from start: String.Index) -> ParsedTag? {
        guard html[start] == "<", let gt = html[start...].firstIndex(of: ">") else { return nil }
        let raw = String(html[html.index(after: start)..<gt])
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isClose = trimmed.hasPrefix("/")
        let isEmpty = trimmed.hasSuffix("/")
        let body = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/")).trimmingCharacters(in: .whitespacesAndNewlines)
        let name = tagName(body)
        return ParsedTag(
            name: name,
            isClose: isClose,
            isEmptyElement: isEmpty || ["br", "img", "hr", "meta", "input", "source", "link"].contains(name),
            attributes: attributes(from: body),
            end: html.index(after: gt)
        )
    }

    private static func innerHTML(of name: String, in html: String, openEnd: String.Index, closeEnd: String.Index) -> String {
        let needle = "</\(name)"
        if let range = html.range(of: needle, options: [.caseInsensitive, .backwards], range: openEnd..<closeEnd) {
            return String(html[openEnd..<range.lowerBound])
        }
        return String(html[openEnd..<closeEnd])
    }

    static func parseCode(_ html: String, attributes: [String: String] = [:]) -> ArticleCodeBlock {
        var inner = html
        if let codeOpen = inner.range(of: "<code", options: .caseInsensitive),
           let gt = inner[codeOpen.lowerBound...].firstIndex(of: ">"),
           let codeClose = inner.range(of: "</code", options: [.caseInsensitive, .backwards]) {
            let codeTag = String(inner[codeOpen.lowerBound..<gt])
            let merged = attributes.merging(self.attributes(from: codeTag)) { _, new in new }
            inner = String(inner[inner.index(after: gt)..<codeClose.lowerBound])
            return parseCodeFragments(inner, attributes: merged)
        }
        return parseCodeFragments(inner, attributes: attributes)
    }

    private static func parseCodeFragments(_ html: String, attributes: [String: String]) -> ArticleCodeBlock {
        var spans: [ArticleCodeSpan] = []
        var stack: [(color: String?, bold: Bool)] = [(color(from: attributes), isBold(attributes))]
        var index = html.startIndex
        var buffer = ""

        func flush() {
            guard !buffer.isEmpty else { return }
            let style = stack.last ?? (nil, false)
            spans.append(ArticleCodeSpan(text: decodeEntitiesPreservingWhitespace(buffer), colorHex: style.color, isBold: style.bold))
            buffer = ""
        }

        while index < html.endIndex {
            if html[index] == "<" {
                if let parsed = readTag(html, from: index) {
                    if parsed.name == "br" {
                        buffer.append("\n")
                        index = parsed.end
                        continue
                    }
                    flush()
                    if parsed.name == "span" || parsed.name == "font" || parsed.name == "strong" || parsed.name == "b" {
                        if parsed.isClose {
                            if stack.count > 1 { stack.removeLast() }
                        } else {
                            let parent = stack.last ?? (nil, false)
                            let color = self.color(from: parsed.attributes) ?? parent.color
                            let bold = parent.bold || isBold(parsed.attributes) || parsed.name == "strong" || parsed.name == "b"
                            stack.append((color, bold))
                        }
                    }
                    index = parsed.end
                    continue
                }
            }
            buffer.append(html[index])
            index = html.index(after: index)
        }
        flush()
        // Normalize leading/trailing extra newlines but keep internal spaces and indentation.
        var text = spans.map(\.text).joined()
        while text.hasPrefix("\n") { text.removeFirst() }
        while text.hasSuffix("\n") { text.removeLast() }
        if spans.isEmpty {
            spans = [ArticleCodeSpan(text: text)]
        }
        let language = language(from: attributes)
        return ArticleCodeBlock(language: language, text: text, spans: spans)
    }

    private static func parseTable(_ html: String) -> ArticleTableBlock? {
        var rows: [[String]] = []
        var hasHeader = false
        var index = html.startIndex
        var currentRow: [String]?
        var cell = ""
        var inCell = false
        while index < html.endIndex {
            if html[index] == "<" {
                if let parsed = readTag(html, from: index) {
                    switch parsed.name {
                    case "script", "style":
                        if !parsed.isClose, let close = findClose(html, from: parsed.end, name: parsed.name) {
                            index = close
                            continue
                        }
                    case "tr":
                        if parsed.isClose {
                            if let row = currentRow {
                                let cleaned = row.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                if cleaned.contains(where: { !$0.isEmpty }) {
                                    rows.append(cleaned)
                                }
                            }
                            currentRow = nil
                        } else {
                            currentRow = []
                        }
                    case "td", "th":
                        if parsed.isClose {
                            currentRow?.append(decodeEntities(cell).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression))
                            cell = ""
                            inCell = false
                        } else {
                            if currentRow == nil { currentRow = [] }
                            if parsed.name == "th" { hasHeader = true }
                            cell = ""
                            inCell = true
                        }
                    case "br":
                        if inCell { cell.append(" ") }
                    default:
                        break
                    }
                    index = parsed.end
                    continue
                }
            }
            if inCell {
                cell.append(html[index])
            }
            index = html.index(after: index)
        }
        guard !rows.isEmpty else { return nil }
        return ArticleTableBlock(rows: rows, hasHeader: hasHeader)
    }

    private static func color(from attributes: [String: String]) -> String? {
        if let style = attributes["style"] {
            if let hex = hexColor(inStyle: style) { return hex }
        }
        if let direct = attributes["color"], let hex = normalizeHex(direct) { return hex }
        let classes = (attributes["class"] ?? "").split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for item in classes {
            let lower = item.lowercased()
            if lower.hasPrefix("ansi-fg-"), let value = Int(lower.dropFirst(8)), let hex = ansiForeground(value) {
                return hex
            }
            if lower.hasPrefix("ansi-bright-fg-"), let value = Int(lower.dropFirst(15)), let hex = ansiForeground(value + 8) {
                return hex
            }
        }
        return nil
    }

    private static func isBold(_ attributes: [String: String]) -> Bool {
        let classes = (attributes["class"] ?? "").lowercased()
        if classes.split(whereSeparator: { $0.isWhitespace }).contains("ansi-bold") { return true }
        if let weight = attributes["style"], weight.lowercased().contains("font-weight") {
            if weight.lowercased().contains("bold") || weight.contains("600") || weight.contains("700") {
                return true
            }
        }
        return false
    }

    private static func language(from attributes: [String: String]) -> String {
        let classes = (attributes["class"] ?? "").split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for item in classes {
            let lower = item.lowercased()
            if lower.hasPrefix("language-") { return String(lower.dropFirst(9)) }
            if lower.hasPrefix("lang-") { return String(lower.dropFirst(5)) }
        }
        return attributes["data-lang"] ?? ""
    }

    private static func hexColor(inStyle style: String) -> String? {
        let pattern = "color\\s*:\\s*([^;]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: style, range: NSRange(style.startIndex..., in: style)),
              let range = Range(match.range(at: 1), in: style) else { return nil }
        return normalizeHex(String(style[range]).trimmingCharacters(in: .whitespaces))
    }

    static func normalizeHex(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("#") {
            let hex = String(value.dropFirst()).filter { $0.isHexDigit }
            if hex.count == 3 {
                return "#" + hex.map { "\($0)\($0)" }.joined()
            }
            if hex.count == 6 { return "#" + hex }
            return nil
        }
        if let regex = try? NSRegularExpression(pattern: "rgba?\\(\\s*(\\d+)\\s*,\\s*(\\d+)\\s*,\\s*(\\d+)", options: .caseInsensitive),
           let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) {
            let parts = (1...3).compactMap { index -> Int? in
                guard let range = Range(match.range(at: index), in: value) else { return nil }
                return Int(value[range])
            }
            if parts.count == 3 {
                return String(format: "#%02x%02x%02x", min(parts[0], 255), min(parts[1], 255), min(parts[2], 255))
            }
        }
        return nil
    }

    static func ansiForeground(_ index: Int) -> String? {
        let colors = [
            "#6B6B6B", "#C41A1A", "#1B7F2A", "#9A6B00",
            "#1D4ED8", "#A21CAF", "#0F766E", "#4B5563",
            "#9CA3AF", "#DC2626", "#16A34A", "#CA8A04",
            "#2563EB", "#C026D3", "#0D9488", "#111827"
        ]
        guard index >= 0, index < colors.count else { return nil }
        return colors[index]
    }

    private static func tagName(_ tag: String) -> String {
        let slice = tag.hasPrefix("/") ? String(tag.dropFirst()) : tag
        let name = slice.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).first.map(String.init) ?? ""
        return name.lowercased()
    }

    private static func attributes(from tag: String) -> [String: String] {
        var result: [String: String] = [:]
        let pattern = "([A-Za-z_:][\\w:.-]*)\\s*=\\s*(\"[^\"]*\"|'[^']*'|\\S+)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return result }
        let ns = tag as NSString
        for match in regex.matches(in: tag, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges >= 3 {
            let key = ns.substring(with: match.range(at: 1)).lowercased()
            var value = ns.substring(with: match.range(at: 2))
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            result[key] = decodeEntities(value)
        }
        return result
    }

    private static func imageSource(from attributes: [String: String]) -> String? {
        let keys = ["src", "data-src", "data-original", "data-lazy-src", "data-actualsrc", "data-url", "data-original-src"]
        for key in keys {
            if let value = attributes[key], isUsableImageURL(value) {
                return value
            }
        }
        if let srcset = attributes["srcset"] ?? attributes["data-srcset"] {
            if let first = srcset.split(whereSeparator: { $0 == "," }).first {
                let url = first.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
                if isUsableImageURL(url) { return url }
            }
        }
        return nil
    }

    private static func isUsableImageURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("data:") || trimmed == "#" { return false }
        if trimmed.contains("spacer.") || trimmed.contains("blank.") { return false }
        return true
    }

    private static func resolveURL(_ raw: String, base: URL?) -> String? {
        let trimmed = decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") {
            return trimmed
        }
        if trimmed.hasPrefix("//") {
            return "https:" + trimmed
        }
        if let base, let resolved = URL(string: trimmed, relativeTo: base) {
            let absolute = resolved.absoluteString
            if absolute.hasPrefix("http://") || absolute.hasPrefix("https://") {
                return absolute
            }
        }
        return nil
    }

    private static func findClose(_ html: String, from: String.Index, name: String) -> String.Index? {
        var depth = 1
        var index = from
        while index < html.endIndex {
            guard html[index] == "<", let parsed = readTag(html, from: index) else {
                index = html.index(after: index)
                continue
            }
            if parsed.name == name {
                if parsed.isClose {
                    depth -= 1
                    if depth == 0 { return parsed.end }
                } else if !parsed.isEmptyElement {
                    depth += 1
                }
            }
            index = parsed.end
        }
        return nil
    }

    private static func parseInlines(_ raw: String, baseURL: URL?) -> ArticleRichText {
        var runs: [ArticleTextRun] = []
        var index = raw.startIndex
        var buffer = ""
        var stack: [ArticleTextRun.Kind] = [.text]

        func currentKind() -> ArticleTextRun.Kind {
            for kind in stack.reversed() {
                if kind != .text { return kind }
            }
            return .text
        }

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            let decoded = decodeEntitiesPreservingWhitespace(buffer)
            if let last = runs.last, last.kind == currentKind() {
                runs[runs.count - 1] = ArticleTextRun(kind: last.kind, text: last.text + decoded)
            } else {
                runs.append(ArticleTextRun(kind: currentKind(), text: decoded))
            }
            buffer = ""
        }

        while index < raw.endIndex {
            if raw[index] == "<", let parsed = readTag(raw, from: index) {
                let name = parsed.name
                if ["a", "code", "kbd", "em", "i", "strong", "b"].contains(name) {
                    flushBuffer()
                    if parsed.isClose {
                        if name == "a" {
                            if let idx = stack.lastIndex(where: { if case .link = $0 { return true }; return false }) {
                                stack.remove(at: idx)
                            }
                        } else if name == "code" || name == "kbd" {
                            if let idx = stack.lastIndex(of: .code) { stack.remove(at: idx) }
                        } else if name == "strong" || name == "b" {
                            if let idx = stack.lastIndex(of: .strong) { stack.remove(at: idx) }
                        } else if let idx = stack.lastIndex(of: .emphasis) {
                            stack.remove(at: idx)
                        }
                    } else if !parsed.isEmptyElement {
                        switch name {
                        case "a":
                            if let href = sanitizedLink(parsed.attributes["href"], base: baseURL) {
                                stack.append(.link(href))
                            }
                        case "code", "kbd":
                            stack.append(.code)
                        case "strong", "b":
                            stack.append(.strong)
                        default:
                            stack.append(.emphasis)
                        }
                    }
                    index = parsed.end
                    continue
                }
                index = parsed.end
                continue
            }
            buffer.append(raw[index])
            index = raw.index(after: index)
        }
        flushBuffer()
        let text = runs.map(\.text).joined()
        return ArticleRichText(text: text, runs: runs)
    }

    private static func sanitizedLink(_ raw: String?, base: URL?) -> String? {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let lower = value.lowercased()
        if lower.hasPrefix("javascript:") || lower.hasPrefix("data:") || lower.hasPrefix("file:") || lower.hasPrefix("vbscript:") {
            return nil
        }
        if let base, let url = URL(string: value, relativeTo: base) {
            let absolute = url.absoluteString
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https" || scheme == "mailto" {
                return absolute
            }
            return nil
        }
        if let url = URL(string: value) {
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https" || scheme == "mailto" {
                return url.absoluteString
            }
        }
        return nil
    }

    private static func calloutStyle(from attributes: [String: String]) -> ArticleCalloutStyle? {
        var tokens: [String] = []
        for key in ["class", "id", "role", "data-callout", "data-type", "data-alert"] {
            if let value = attributes[key] {
                tokens.append(contentsOf: value.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_" }.map(String.init))
            }
        }
        func has(_ names: [String]) -> Bool {
            names.contains { token in
                tokens.contains(token)
                    || tokens.contains(where: { $0 == "markdown-alert-\(token)" || $0.hasSuffix("-\(token)") || $0.hasSuffix("_\(token)") || $0.hasPrefix("\(token)-") })
            }
        }

        if has(["caution", "danger", "error"]) { return .caution }
        if has(["warning", "warn"]) { return .warning }
        if has(["important"]) { return .important }
        if has(["tip", "success", "hint"]) { return .tip }
        if has(["note", "info", "notice", "callout", "admonition", "alert"]) { return .note }
        return nil
    }

    private static func typoraCallout(_ rich: ArticleRichText) -> (style: ArticleCalloutStyle, text: ArticleRichText)? {
        let trimmed = rich.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^\[!(NOTE|TIP|HINT|WARNING|WARN|CAUTION|DANGER|IMPORTANT|INFO)\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, range: range),
              let tokenRange = Range(match.range(at: 1), in: trimmed),
              let fullRange = Range(match.range, in: trimmed) else { return nil }
        let style = calloutStyle(from: ["data-callout": String(trimmed[tokenRange])]) ?? .note
        let remainder = trimmed[fullRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        var runs = rich.runs
        if !runs.isEmpty {
            var first = runs[0].text
            if let mark = first.range(of: String(trimmed[fullRange]), options: .caseInsensitive) {
                first = String(first[mark.upperBound...])
                runs[0] = ArticleTextRun(kind: runs[0].kind, text: first)
            }
            runs = runs.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        let text = remainder.isEmpty ? ArticleRichText.plain("") : ArticleRichText(text: remainder, runs: runs)
        if text.isEmpty { return (style, ArticleRichText.plain(remainder)) }
        return (style, text)
    }

    static func decodeEntitiesPreservingWhitespace(_ raw: String) -> String {
        decodeEntities(raw)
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

    static func selfCheck() -> [String] {
        var failures: [String] = []
        let truncated = looksTruncated(String(repeating: "a", count: 200) + " mid")
        if !truncated { failures.append("200-char mid-sentence should be summary") }
        if looksTruncated("短帖完整结束。") { failures.append("short complete sentence marked truncated") }

        let pre = "<p>intro</p><pre class=\"ansi\"><code class=\"language-ansi\"><span class=\"ansi-fg-2\">ok</span>\n    indent</code></pre>"
        let parsed = blocks(from: pre)
        let codes = parsed.compactMap { block -> ArticleCodeBlock? in
            if case .code(let code) = block.kind { return code }
            return nil
        }
        if codes.count != 1 { failures.append("expected one code block, got \(codes.count) of \(parsed.count)") }
        if let code = codes.first {
            if !code.text.contains("    indent") { failures.append("code indent lost: \(code.text)") }
            if !code.spans.contains(where: { $0.colorHex != nil && $0.text.contains("ok") }) {
                failures.append("ansi color span missing")
            }
        }
        if parsed.contains(where: { if case .paragraph = $0.kind { return true }; return false }) == false {
            failures.append("intro paragraph missing")
        }

        let many = (0..<120).map { "<p>段落\($0)</p>" }.joined()
        if blocks(from: many).count < 120 { failures.append("long article truncated") }

        let table = "<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>"
        let tables = blocks(from: table).compactMap { block -> ArticleTableBlock? in
            if case .table(let value) = block.kind { return value }
            return nil
        }
        if tables.first?.rows.count != 2 { failures.append("table rows missing") }

        let inlineHTML = "<p>see <a href=\"https://example.com/x\">link</a> and <code>let x</code> plus <em>ok</em></p>"
        let inlines = blocks(from: inlineHTML)
        if let first = inlines.first, case .paragraph(let rich) = first.kind {
            if !rich.runs.contains(where: { if case .link(let href) = $0.kind { return href.contains("example.com") && $0.text == "link" }; return false }) {
                failures.append("link run missing: \(rich.runs)")
            }
            if !rich.runs.contains(where: { $0.kind == .code && $0.text == "let x" }) {
                failures.append("inline code run missing")
            }
        } else {
            failures.append("inline paragraph missing")
        }

        let calloutHTML = "<blockquote class=\"warning\">careful</blockquote>"
        let callouts = blocks(from: calloutHTML)
        if callouts.contains(where: { if case .callout(let style, let rich) = $0.kind { return style == .warning && rich.text.contains("careful") }; return false }) == false {
            failures.append("warning callout missing")
        }
        return failures
    }
}
