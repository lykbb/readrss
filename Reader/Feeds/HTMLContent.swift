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
                let cleaned = usableImageCaption(caption)
                return cleaned.isEmpty ? [] : [cleaned]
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
        inferStatus(blocks: blocks(from: html), usedFullContentField: usedFullContentField, rawHTML: html)
    }

    static func inferStatus(blocks: [ArticleBlock], usedFullContentField: Bool, rawHTML: String? = nil) -> ArticleBodyStatus {
        let trimmed = plainText(from: blocks).trimmingCharacters(in: .whitespacesAndNewlines)
        let images = imageCount(in: blocks)
        let hasStructure = hasCodeOrTable(in: blocks)
        if trimmed.isEmpty && images == 0 {
            let html = rawHTML?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return html.isEmpty ? .failed : .summary
        }
        // 仅图片或几乎没有文字的配图帖，仍是完整正文，不能因字数判失败。
        if images > 0 && (trimmed.isEmpty || looksLikeMediaFilenameStub(trimmed)) {
            return .complete
        }
        if usedFullContentField {
            // 已使用完整正文栏时，只在文末带有「阅读全文」一类明确截断标记时才判为摘要。
            if hasExplicitTruncationMark(trimmed) { return .summary }
            return .complete
        }
        if looksTruncated(trimmed) && images == 0 && !hasStructure { return .summary }
        if looksLikeMediaFilenameStub(trimmed) && images == 0 { return .summary }
        if isTeaserLike(text: trimmed, imageCount: images, hasStructure: hasStructure) { return .summary }
        return .complete
    }

    static func imageCount(in blocks: [ArticleBlock]) -> Int {
        blocks.reduce(0) { count, block in
            if case .image = block.kind { return count + 1 }
            if case .cover = block.kind { return count + 1 }
            return count
        }
    }

    static func imageCount(in html: String, baseURL: URL? = nil) -> Int {
        imageCount(in: blocks(from: html, baseURL: baseURL))
    }

    static func hasCodeOrTable(in blocks: [ArticleBlock]) -> Bool {
        blocks.contains { block in
            switch block.kind {
            case .code, .table: return true
            default: return false
            }
        }
    }

    static func hasDisplayableBody(_ blocks: [ArticleBlock]) -> Bool {
        if imageCount(in: blocks) > 0 { return true }
        if hasCodeOrTable(in: blocks) { return true }
        return !plainText(from: blocks).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isTeaserLike(text: String, imageCount: Int, hasStructure: Bool) -> Bool {
        if imageCount > 0 || hasStructure { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        if looksLikeMediaFilenameStub(trimmed) { return true }
        return trimmed.count < 400
    }

    static func looksLikeChromeText(_ text: String) -> Bool {
        let tokens = [
            "隐藏勋章", "隐藏头衔", "成长值", "条回复", "发表回复",
            "leave a reply", "add a comment", "post a comment", "leave a comment",
            "欢迎留言一起参与讨论", "跳转微信打开", "扫码关注", "关注公众号",
            "转载请注明"
        ]
        let lower = text.lowercased()
        return tokens.contains { lower.contains($0.lowercased()) }
    }

    static func looksLikeNavigationStub(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 16 else { return false }
        let tokens = ["返回", "首页", "上一页", "下一页", "上一篇", "下一篇", "目录", "分享", "收藏", "关注我们", "回到顶部", "展开全文", "阅读原文", "查看更多", "精选", "来源", "发布时间", "查看原推", "在 X 查看原推"]
        if tokens.contains(trimmed) { return true }
        return trimmed.range(of: #"^\d+\s*(分钟前|小时前|天前)$"#, options: .regularExpression) != nil
    }

    static func looksLikeChromeElement(name: String, attributes: [String: String]) -> Bool {
        if ["nav", "header", "footer", "button", "form"].contains(name) { return true }
        if (attributes["role"] ?? "").lowercased() == "navigation" { return true }
        let hay = ((attributes["class"] ?? "") + " " + (attributes["id"] ?? "")).lowercased()
        guard !hay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let hints = [
            "advert", "adsbox", "ad-slot", "adslot", "ad-container", "sponsored",
            "related-posts", "relatedposts", "recommend-wrap", "qrcode",
            "breadcrumb", "share-box", "social-share", "sharebar", "site-header",
            "site-footer", "cookie-banner", "footer-bar", "post-nav", "postnav",
            "article-nav", "weixin-open"
        ]
        return hints.contains { hay.contains($0) }
    }

    static func shouldDropAsBodyResidue(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return looksLikeChromeText(trimmed)
            || looksLikeMediaFilenameStub(trimmed)
            || isGenericImageLabel(trimmed)
            || looksLikeNavigationStub(trimmed)
    }

    static func droppingLeadingExcerpt(_ blocks: [ArticleBlock], excerpt: String) -> [ArticleBlock] {
        let needle = normalizeForExcerptCompare(excerpt)
        guard !needle.isEmpty else { return blocks }
        var result = blocks
        while let first = result.first {
            let text: String?
            switch first.kind {
            case .paragraph(let rich), .quote(let rich), .heading(let rich), .callout(_, let rich):
                text = rich.text
            default:
                return result
            }
            let value = normalizeForExcerptCompare(text ?? "")
            if value.isEmpty {
                result.removeFirst()
                continue
            }
            if isLeadDuplicate(value, excerpt: needle) {
                result.removeFirst()
            }
            return result
        }
        return result
    }

    private static func normalizeForExcerptCompare(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasSuffix("...") { value = String(value.dropLast(3)) }
        if value.hasSuffix("…") { value.removeLast() }
        return strippingGenericImageLabels(value)
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
    }

    private static func isLeadDuplicate(_ text: String, excerpt: String) -> Bool {
        if text == excerpt { return true }
        if excerpt.hasPrefix(text), text.count >= 20 { return true }
        if text.hasPrefix(excerpt), excerpt.count >= 20 { return true }
        return false
    }

    static func looksLikeMediaFilenameStub(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let pattern = #"^(?i)[\w.-]+\.(jpg|jpeg|png|gif|webp|avif|svg|bmp)(\s+[\w.-]+\.(jpg|jpeg|png|gif|webp|avif|svg|bmp))*$"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    /// 通用文件名或占位 alt（如 image、picture.png），不应进入简介、正文或图说。
    static func isGenericImageLabel(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if looksLikeMediaFilenameStub(trimmed) { return true }
        let lower = trimmed.lowercased()
        let exact = [
            "image", "img", "images", "photo", "picture", "pic", "untitled", "file", "attachment",
            "图片", "圖片", "插图", "插圖", "图像", "圖像"
        ]
        return exact.contains(lower)
    }

    static func usableImageCaption(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenericImageLabel(trimmed) else { return "" }
        return trimmed
    }

    /// 去掉夹在正文里的占位 alt / 文件名，避免「试用 image 点开」这种泄漏。
    static func strippingGenericImageLabels(_ text: String) -> String {
        let pattern = #"(?i)(?<![A-Za-z0-9])(?:image|img|images|photo|picture|pic|untitled|file|attachment)(?:[-_]?\d*)?(?:\.(?:jpg|jpeg|png|gif|webp|avif|svg|bmp))?(?![A-Za-z0-9])"#
        var value = text
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(value.startIndex..., in: value)
            value = regex.stringByReplacingMatches(in: value, options: [], range: range, withTemplate: " ")
        }
        let filename = #"(?i)(?<![A-Za-z0-9])[\w.-]+\.(?:jpg|jpeg|png|gif|webp|avif|svg|bmp)(?![A-Za-z0-9])"#
        if let regex = try? NSRegularExpression(pattern: filename) {
            let range = NSRange(value.startIndex..., in: value)
            value = regex.stringByReplacingMatches(in: value, options: [], range: range, withTemplate: " ")
        }
        return value
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 论坛表情、短 emoji 图不应作为正文配图块，否则会拆开句子并把 alt 当成图说。
    static func isEmoticonImage(url: String, className: String = "", width: CGFloat? = nil, height: CGFloat? = nil) -> Bool {
        let lowerClass = className.lowercased()
        let classHints = ["smoji", "emoji", "emote", "smilie", "smiley", "wp-smiley"]
        if classHints.contains(where: { lowerClass.contains($0) }) {
            return true
        }
        let lowerURL = url.lowercased()
        let pathHints = ["/smoji/", "/emoticons/", "/smilies/", "/emotes/"]
        if pathHints.contains(where: { lowerURL.contains($0) }) { return true }
        if let width, let height, width > 0, height > 0, width <= 48, height <= 48 {
            return true
        }
        return false
    }

    static func storedBlocksNeedImageCleanup(_ blocks: [ArticleBlock]) -> Bool {
        blocks.contains { block in
            guard case .image(let url, let caption) = block.kind else { return false }
            return isEmoticonImage(url: url) || (!caption.isEmpty && isGenericImageLabel(caption))
        }
    }

    static func storedBlocksNeedTextCleanup(_ blocks: [ArticleBlock]) -> Bool {
        blocks.contains { block in
            switch block.kind {
            case .paragraph(let rich), .heading(let rich), .quote(let rich), .callout(_, let rich):
                return shouldDropAsBodyResidue(rich.text)
            default:
                return false
            }
        }
    }

    static func storedBlocksNeedCleanup(_ blocks: [ArticleBlock]) -> Bool {
        storedBlocksNeedImageCleanup(blocks) || storedBlocksNeedTextCleanup(blocks)
    }

    static func strippingBodyResidue(_ blocks: [ArticleBlock]) -> [ArticleBlock] {
        blocks.filter { block in
            switch block.kind {
            case .paragraph(let rich), .heading(let rich), .quote(let rich), .callout(_, let rich):
                return !shouldDropAsBodyResidue(rich.text)
            default:
                return true
            }
        }
    }

    static func shouldReplaceStoredBlocks(stored: [ArticleBlock], parsed: [ArticleBlock]) -> Bool {
        if stored.isEmpty, !parsed.isEmpty { return true }
        if imageCount(in: parsed) > imageCount(in: stored) { return true }
        if storedBlocksNeedImageCleanup(stored), !storedBlocksNeedImageCleanup(parsed) { return true }
        if storedBlocksNeedTextCleanup(stored), !storedBlocksNeedTextCleanup(parsed), hasDisplayableBody(parsed) { return true }
        return false
    }

    static func shouldExpandFromOriginal(
        status: ArticleBodyStatus,
        source: ArticleContentSource,
        blocks: [ArticleBlock],
        hasURL: Bool,
        force: Bool = false
    ) -> Bool {
        guard hasURL else { return false }
        if force { return true }
        if source == .page && (status == .complete || status == .failed) { return false }
        let text = plainText(from: blocks)
        let images = imageCount(in: blocks)
        let structured = hasCodeOrTable(in: blocks)
        let displayable = hasDisplayableBody(blocks)
        if status == .summary { return true }
        if !displayable { return true }
        if status == .failed && source != .page { return true }
        if source == .rss, isTeaserLike(text: text, imageCount: images, hasStructure: structured) {
            return true
        }
        if source == .rss, looksLikeMediaFilenameStub(text), images == 0 {
            return true
        }
        return false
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
        let newBlocks = blocks(from: candidate)
        let oldLooksHTML = existing.localizedCaseInsensitiveContains("<")
        let oldBlocks = oldLooksHTML ? blocks(from: existing) : []
        let newText = plainText(from: newBlocks)
        let oldText = oldLooksHTML ? plainText(from: oldBlocks) : existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let newImages = imageCount(in: newBlocks)
        let oldImages = imageCount(in: oldBlocks)
        if newText.isEmpty && newImages == 0 { return false }
        if oldText.isEmpty && oldImages == 0 { return true }
        if looksLikeChromeText(oldText) && !looksLikeChromeText(newText) && (!newText.isEmpty || newImages > 0) {
            return true
        }
        if newImages > oldImages && !looksLikeChromeText(newText) { return true }
        if hasStructuralMarkup(candidate) && !hasStructuralMarkup(existing) && (newText.count >= oldText.count || newImages >= oldImages) {
            return true
        }
        if newText.isEmpty { return false }
        if oldText.isEmpty { return true }
        return newText.count >= max(oldText.count + 80, Int(Double(oldText.count) * 1.25))
    }

    static func hasStructuralMarkup(_ html: String) -> Bool {
        let lower = html.lowercased()
        for token in ["<pre", "<table", "<blockquote", "<ul", "<ol", "<code", "<h1", "<h2", "<h3", "<img", "<figure", "<picture"] {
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
        var lastPictureSource: String? = nil
        var pendingFigcaption: String? = nil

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
            let flushed = rich.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if flushed.isEmpty, rich.runs.isEmpty {
                current = ""
                return
            }
            if shouldDropAsBodyResidue(flushed) {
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
                    if !isClose, looksLikeChromeElement(name: name, attributes: parsed.attributes), let close = findClose(html, from: parsed.end, name: name) {
                        flushParagraph()
                        flushBullets()
                        index = close
                        continue
                    }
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
                    case "figcaption":
                        if !isClose {
                            flushParagraph()
                            if let close = findClose(html, from: parsed.end, name: "figcaption") {
                                let inner = innerHTML(of: "figcaption", in: html, openEnd: parsed.end, closeEnd: close)
                                let caption = collapseParagraph(plainText(from: inner))
                                if !caption.isEmpty {
                                    pendingFigcaption = caption
                                }
                                index = close
                                continue
                            }
                        }
                    case "p", "div", "section", "article", "tr", "figure", "aside":
                        if isClose, name == "figure" {
                            flushParagraph()
                            attachFigcaption(&result, caption: pendingFigcaption)
                            pendingFigcaption = nil
                            currentKind = "p"
                            currentCallout = nil
                        } else if !isClose, let style = calloutStyle(from: parsed.attributes) {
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
                    case "picture":
                        if isClose { lastPictureSource = nil }
                    case "source":
                        if !isClose, let source = imageSource(from: parsed.attributes) {
                            lastPictureSource = source
                        }
                    case "img":
                        var attributes = parsed.attributes
                        if let lastPictureSource {
                            if attributes["srcset"] == nil && attributes["data-srcset"] == nil {
                                attributes["data-srcset"] = lastPictureSource
                            } else if attributes["data-src"] == nil {
                                attributes["data-src"] = lastPictureSource
                            }
                        }
                        if let source = imageSource(from: attributes), let url = resolveURL(source, base: baseURL) {
                            let className = attributes["class"] ?? parsed.attributes["class"] ?? ""
                            let width = dimension(attributes["width"] ?? attributes["data-width"])
                            let height = dimension(attributes["height"] ?? attributes["data-height"])
                            if isEmoticonImage(url: url, className: className, width: width, height: height) {
                                lastPictureSource = nil
                                index = parsed.end
                                continue
                            }
                            let rawCaption = attributes["alt"] ?? attributes["title"] ?? parsed.attributes["alt"] ?? parsed.attributes["title"] ?? ""
                            let caption = usableImageCaption(decodeEntities(rawCaption))
                            flushParagraph()
                            result.append(ArticleBlock(id: UUID(), kind: .image(url: url, caption: caption)))
                        }
                        lastPictureSource = nil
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
        attachFigcaption(&result, caption: pendingFigcaption)
        return result
    }

    private static func attachFigcaption(_ result: inout [ArticleBlock], caption: String?) {
        guard let caption, !caption.isEmpty else { return }
        guard let last = result.indices.last, case .image(let url, let existing) = result[last].kind else { return }
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result[last] = ArticleBlock(id: result[last].id, kind: .image(url: url, caption: caption))
        }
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

    static func imageSource(from attributes: [String: String]) -> String? {
        var candidates: [(String, Int)] = []
        func consider(_ raw: String?, bonus: Int) {
            guard let raw else { return }
            let normalized = unwrapResizedCDNURL(raw)
            guard isResolvableImageURL(normalized) else { return }
            var score = bonus
            if isPlaceholderImageURL(normalized) { score -= 120 }
            if isLikelyOriginalImageURL(normalized) { score += 8 }
            candidates.append((normalized, score))
        }
        if let attrs = decodeDataAttrs(attributes["data-attrs"]) {
            consider(attrs["srcNoWatermark"], bonus: 50)
            consider(attrs["src"], bonus: 45)
        }
        let lazyKeys = ["data-src", "data-original", "data-lazy-src", "data-actualsrc", "data-url", "data-original-src"]
        for key in lazyKeys {
            consider(attributes[key], bonus: 30)
        }
        consider(bestSrcsetURL(attributes["data-srcset"]), bonus: 25)
        consider(bestSrcsetURL(attributes["srcset"]), bonus: 20)
        consider(attributes["src"], bonus: 18)
        return candidates.max(by: { $0.1 < $1.1 })?.0
    }

    /// 按 srcset 语法拆候选，不把 URL 内部的逗号（如 Substack `w_1456,c_limit`）当成条目分隔。
    static func bestSrcsetURL(_ srcset: String?) -> String? {
        srcsetCandidates(srcset).max(by: { $0.1 < $1.1 })?.0
    }

    static func srcsetCandidates(_ srcset: String?) -> [(String, Int)] {
        guard let srcset else { return [] }
        let text = srcset.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        var result: [(String, Int)] = []
        var index = text.startIndex
        func skipSeparators() {
            while index < text.endIndex, text[index].isWhitespace || text[index] == "," {
                index = text.index(after: index)
            }
        }
        while index < text.endIndex {
            skipSeparators()
            guard index < text.endIndex else { break }
            let urlStart = index
            var urlEnd = index
            var width = 0
            var advanced = false
            while index < text.endIndex {
                let ch = text[index]
                if ch.isWhitespace {
                    let after = text.index(after: index)
                    let rest = text[after...]
                    if let descriptor = srcsetDescriptor(rest) {
                        width = descriptor.width
                        urlEnd = index
                        index = descriptor.end
                        advanced = true
                        break
                    }
                    urlEnd = index
                    advanced = true
                    break
                }
                if ch == ",", looksLikeSrcsetURLStart(text[text.index(after: index)...]) {
                    urlEnd = index
                    advanced = true
                    break
                }
                index = text.index(after: index)
                urlEnd = index
                advanced = true
            }
            if !advanced { break }
            let url = String(text[urlStart..<urlEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            if isResolvableImageURL(url) {
                result.append((unwrapResizedCDNURL(url), width))
            }
        }
        return result
    }

    private static func srcsetDescriptor(_ rest: Substring) -> (width: Int, end: String.Index)? {
        var index = rest.startIndex
        while index < rest.endIndex, rest[index].isWhitespace {
            index = rest.index(after: index)
        }
        guard index < rest.endIndex else { return nil }
        var tokenEnd = index
        while tokenEnd < rest.endIndex, !rest[tokenEnd].isWhitespace, rest[tokenEnd] != "," {
            tokenEnd = rest.index(after: tokenEnd)
        }
        let token = rest[index..<tokenEnd].lowercased()
        let width: Int
        if token.hasSuffix("w"), let value = Int(token.dropLast()) {
            width = value
        } else if token.hasSuffix("x"), let value = Double(token.dropLast()) {
            width = Int(value * 1000)
        } else {
            return nil
        }
        return (width, tokenEnd)
    }

    private static func looksLikeSrcsetURLStart(_ rest: Substring) -> Bool {
        let trimmed = rest.drop(while: { $0.isWhitespace || $0 == "," }).drop(while: { $0.isWhitespace })
        return looksLikeResolvableImageURL(String(trimmed))
    }

    static func decodeDataAttrs(_ raw: String?) -> [String: String]? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var result: [String: String] = [:]
        for (key, value) in object {
            if let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result[key] = text
            }
        }
        return result.isEmpty ? nil : result
    }

    /// 从带变换参数的 CDN 包装里取出原始地址，避免只用缩略图。
    static func unwrapResizedCDNURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let markers = ["/image/fetch/", "/image/upload/"]
        guard let marker = markers.first(where: { trimmed.localizedCaseInsensitiveContains($0) }) else {
            return trimmed
        }
        guard let range = trimmed.range(of: marker, options: .caseInsensitive) else { return trimmed }
        let tail = trimmed[range.upperBound...]
        if let encoded = tail.range(of: "https%3A%2F%2F", options: .caseInsensitive) {
            let decoded = tail[encoded.lowerBound...].removingPercentEncoding ?? String(tail[encoded.lowerBound...])
            if isResolvableImageURL(decoded) { return decoded }
        }
        if let plain = tail.range(of: "https://", options: .caseInsensitive) {
            let value = String(tail[plain.lowerBound...])
            if isResolvableImageURL(value) { return value }
        }
        if let plain = tail.range(of: "http://", options: .caseInsensitive) {
            let value = String(tail[plain.lowerBound...])
            if isResolvableImageURL(value) { return value }
        }
        return trimmed
    }

    private static func dimension(_ raw: String?) -> CGFloat? {
        guard let raw else { return nil }
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasSuffix("px") { value = String(value.dropLast(2)) }
        guard let number = Double(value), number > 0 else { return nil }
        return CGFloat(number)
    }

    static func isLikelyOriginalImageURL(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        if lower.contains("/image/fetch/") || lower.contains("/image/upload/") { return false }
        if lower.contains("w_") && lower.contains("c_limit") { return false }
        return true
    }

    static func isUsableImageURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("data:") || trimmed == "#" || trimmed.lowercased().hasPrefix("about:") { return false }
        if isPlaceholderImageURL(trimmed) && !looksLikeAbsoluteImageURL(trimmed) { return false }
        return true
    }

    static func isResolvableImageURL(_ raw: String) -> Bool {
        guard isUsableImageURL(raw) else { return false }
        return looksLikeResolvableImageURL(raw)
    }

    private static func looksLikeResolvableImageURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if looksLikeAbsoluteImageURL(trimmed) { return true }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("./") || trimmed.hasPrefix("../") { return true }
        return false
    }

    static func isPlaceholderImageURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("data:") { return true }
        let tokens = ["spacer.", "blank.", "pixel.", "1x1", "1px", "lazyload", "loading.", "placeholder", "transparent.gif", "transparent.png", "spinner.", "dummy.", "default_image", "grey.gif", "gray.gif"]
        return tokens.contains { lower.contains($0) }
    }

    private static func looksLikeAbsoluteImageURL(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("//")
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

        let imageOnly = "<p><img src=\"https://example.com/shot.png\" alt=\"\"></p>"
        if inferStatus(html: imageOnly, usedFullContentField: false) != .complete {
            failures.append("image-only post should be complete")
        }
        if inferStatus(html: "", usedFullContentField: false) != .failed {
            failures.append("empty html should be failed")
        }
        let teaser = "<p>GPT-6 models design protein structures and sequences using reasoning and code.</p>"
        if inferStatus(html: teaser, usedFullContentField: false) != .summary {
            failures.append("short description-only teaser should be summary")
        }
        if inferStatus(html: "<p>短帖完整结束。</p>", usedFullContentField: false) != .summary {
            failures.append("short description-only forum post is eligible for expand (summary)")
        }
        if inferStatus(html: "<p>短帖完整结束。</p>", usedFullContentField: true) != .complete {
            failures.append("short complete body in a full-content field should stay complete")
        }
        if !looksLikeMediaFilenameStub("image.webp 满屏都是你") {
            failures.append("image filename stub not detected")
        }
        if inferStatus(html: "<p>image.jpg 水一贴</p>", usedFullContentField: false) != .summary {
            failures.append("filename-only image stub should be summary")
        }

        let lazy = imageSource(from: [
            "src": "data:image/svg+xml,%3Csvg%3E",
            "data-src": "https://cdn.example.com/real.png"
        ])
        if lazy != "https://cdn.example.com/real.png" {
            failures.append("lazy data-src should win over data URI src: \(lazy ?? "nil")")
        }
        let srcset = imageSource(from: [
            "srcset": "https://cdn.example.com/small.jpg 320w, https://cdn.example.com/large.jpg 1200w"
        ])
        if srcset != "https://cdn.example.com/large.jpg" {
            failures.append("srcset should pick the widest candidate: \(srcset ?? "nil")")
        }
        if !isRicher("<p>image.webp</p><img src=\"https://sb.example/attachments/image.webp\">", than: "image.webp 满屏都是你") {
            failures.append("page with a real image should be richer than a filename stub")
        }
        if isRicher("<p>短帖完整结束。</p>", than: "短帖完整结束。") {
            failures.append("same short post should not be treated as richer")
        }

        let commaSrcset = imageSource(from: [
            "src": "https://substackcdn.com/image/fetch/$s_!gYZ5!,w_1456,c_limit,f_auto,q_auto:good,fl_progressive:steep/https%3A%2F%2Fsubstack-post-media.s3.amazonaws.com%2Fpublic%2Fimages%2Fb343d48c-52e2-4566-a3e0-76fcc458bd90_1100x1120.gif",
            "srcset": "https://substackcdn.com/image/fetch/$s_!gYZ5!,w_424,c_limit,f_auto,q_auto:good,fl_progressive:steep/https%3A%2F%2Fsubstack-post-media.s3.amazonaws.com%2Fpublic%2Fimages%2Fb343d48c-52e2-4566-a3e0-76fcc458bd90_1100x1120.gif 424w, https://substackcdn.com/image/fetch/$s_!gYZ5!,w_1456,c_limit,f_auto,q_auto:good,fl_progressive:steep/https%3A%2F%2Fsubstack-post-media.s3.amazonaws.com%2Fpublic%2Fimages%2Fb343d48c-52e2-4566-a3e0-76fcc458bd90_1100x1120.gif 1456w",
            "data-attrs": "{\"src\":\"https://substack-post-media.s3.amazonaws.com/public/images/b343d48c-52e2-4566-a3e0-76fcc458bd90_1100x1120.gif\",\"srcNoWatermark\":null}"
        ])
        if commaSrcset != "https://substack-post-media.s3.amazonaws.com/public/images/b343d48c-52e2-4566-a3e0-76fcc458bd90_1100x1120.gif" {
            failures.append("substack srcset with commas should prefer the original image, got \(commaSrcset ?? "nil")")
        }
        let fragment = bestSrcsetURL("https://cdn.example.com/image/fetch/$s_!x!,w_424,c_limit,f_auto/https%3A%2F%2Fcdn.example.com%2Fa.gif 424w, https://cdn.example.com/image/fetch/$s_!x!,w_1456,c_limit,f_auto/https%3A%2F%2Fcdn.example.com%2Fa.gif 1456w")
        if fragment != "https://cdn.example.com/a.gif" {
            failures.append("srcset comma-in-url should unwrap the widest original, got \(fragment ?? "nil")")
        }

        let figureHTML = #"""
        <p>intro</p><div class="captioned-image-container"><figure><picture><source type="image/webp" srcset="https://substackcdn.com/image/fetch/$s_!gYZ5!,w_424,c_limit,f_webp,q_auto:good,fl_progressive:steep/https%3A%2F%2Fsubstack-post-media.s3.amazonaws.com%2Fpublic%2Fimages%2Fchart_1100x588.png 424w, https://substackcdn.com/image/fetch/$s_!gYZ5!,w_1456,c_limit,f_webp,q_auto:good,fl_progressive:steep/https%3A%2F%2Fsubstack-post-media.s3.amazonaws.com%2Fpublic%2Fimages%2Fchart_1100x588.png 1456w" sizes="100vw"><img src="https://substackcdn.com/image/fetch/$s_!gYZ5!,w_1456,c_limit,f_auto,q_auto:good,fl_progressive:steep/https%3A%2F%2Fsubstack-post-media.s3.amazonaws.com%2Fpublic%2Fimages%2Fchart_1100x588.png" width="1100" height="588" data-attrs='{"src":"https://substack-post-media.s3.amazonaws.com/public/images/chart_1100x588.png"}' alt=""></picture><figcaption class="image-caption">图表排版示意</figcaption></figure></div>
        """#
        let figureBlocks = blocks(from: figureHTML)
        let figureImages = figureBlocks.compactMap { block -> (String, String)? in
            if case .image(let url, let caption) = block.kind { return (url, caption) }
            return nil
        }
        if figureImages.count != 1 {
            failures.append("figure sample should yield one image, got \(figureImages.count) of \(figureBlocks.count)")
        } else if figureImages[0].0 != "https://substack-post-media.s3.amazonaws.com/public/images/chart_1100x588.png" {
            failures.append("figure sample should use the original image URL, got \(figureImages[0].0)")
        } else if figureImages[0].1 != "图表排版示意" {
            failures.append("figure caption should be kept, got \(figureImages[0].1)")
        }

        let forum = "<div class=\"post-content\"><p><img src=\"https://sb.sb.sb/smoji/bilibili-television/kjbmclnpcanc.webp\" alt=\"目瞪口呆\" class=\"smoji\">我靠我本来看到有个 ChatGPT Team 5 席位试用<p><img src=\"https://example.com/shot.png\" alt=\"image\" class=\"post-image\"><p>点开看到没 PayPal 了就死马当活马医</div>"
        let forumBlocks = blocks(from: forum, baseURL: URL(string: "https://sb.sb/t/24034/"))
        let forumImages = forumBlocks.compactMap { block -> (String, String)? in
            if case .image(let url, let caption) = block.kind { return (url, caption) }
            return nil
        }
        if forumImages.count != 1 {
            failures.append("forum smoji should not become body images, got \(forumImages.count)")
        } else if !forumImages[0].1.isEmpty {
            failures.append("generic alt leaked as caption: \(forumImages[0].1)")
        } else if forumImages[0].0.contains("/smoji/") {
            failures.append("smoji url kept as body image")
        }
        let forumText = plainText(from: forumBlocks)
        if forumText.contains("image") || forumText.contains("目瞪口呆") {
            failures.append("alt leaked into plain text: \(forumText)")
        }
        if !forumText.contains("我靠我本来看到有个 ChatGPT Team 5 席位试用") {
            failures.append("forum paragraph missing: \(forumText)")
        }
        let cleaned = strippingGenericImageLabels("我靠我本来看到有个 ChatGPT Team 5 席位试用 image 点开看到没 PayPal 了")
        if cleaned.contains("image") {
            failures.append("strippingGenericImageLabels failed: \(cleaned)")
        }
        let chrome = "<nav><a>首页</a></nav><div class=\"social-share\">分享</div><p>真正的正文</p><p>image.png</p><p>返回</p><p>欢迎留言一起参与讨论~</p>"
        let chromeText = plainText(from: blocks(from: chrome))
        if chromeText.contains("首页") || chromeText.contains("分享") || chromeText.contains("返回") || chromeText.contains("欢迎留言") || chromeText.contains("image.png") {
            failures.append("chrome/filename leaked: \(chromeText)")
        }
        if !chromeText.contains("真正的正文") {
            failures.append("real body dropped: \(chromeText)")
        }
        let lead = droppingLeadingExcerpt(
            [
                ArticleBlock(id: UUID(), kind: .paragraph(.plain("这是简介原文，用来核对重复"))),
                ArticleBlock(id: UUID(), kind: .paragraph(.plain("这是正文第二段")))
            ],
            excerpt: "这是简介原文，用来核对重复"
        )
        if lead.count != 1 {
            failures.append("leading excerpt should be dropped, got \(lead.count)")
        } else if plainText(from: lead) != "这是正文第二段" {
            failures.append("wrong block kept after excerpt drop: \(plainText(from: lead))")
        }
        return failures
    }
}
