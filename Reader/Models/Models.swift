import SwiftUI

enum SmartList: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case today
    case unread
    case starred
    case later
    case videos
    case notes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部文章"
        case .today: "今天"
        case .unread: "未读"
        case .starred: "收藏"
        case .later: "稍后阅读"
        case .videos: "视频"
        case .notes: "笔记"
        }
    }

    var symbolName: String {
        switch self {
        case .all: "tray.full"
        case .today: "sun.max"
        case .unread: "circle.inset.filled"
        case .starred: "star"
        case .later: "clock"
        case .videos: "play.rectangle"
        case .notes: "note.text"
        }
    }

    var shortcutKey: KeyEquivalent {
        switch self {
        case .all: "1"
        case .today: "2"
        case .unread: "3"
        case .starred: "4"
        case .later: "5"
        case .videos: "7"
        case .notes: "6"
        }
    }
}

enum SidebarItem: Hashable, Sendable {
    case smart(SmartList)
    case folder(UUID)
    case feed(UUID)
}

struct Folder: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var sortIndex: Int
    var parentID: UUID? = nil
}

struct Feed: Identifiable, Hashable, Sendable {
    let id: UUID
    var folderID: UUID?
    var title: String
    var feedURL: String = ""
    var siteURL: String = ""
    var monogram: String
    var colorRed: Double
    var colorGreen: Double
    var colorBlue: Double
    var lastRefreshedAt: Date? = nil
    var lastError: String? = nil
    var etag: String? = nil
    var lastModified: String? = nil
    var refreshFailures: Int = 0
    var refreshFailedAt: Date? = nil
    var sortIndex: Int = 0
    var unsubscribed: Bool = false

    var badgeColor: Color {
        Color(red: colorRed, green: colorGreen, blue: colorBlue)
    }
}

struct MockCover: Hashable, Sendable {
    var caption: String
    var symbolName: String
    var colorRed: Double
    var colorGreen: Double
    var colorBlue: Double

    var color: Color {
        Color(red: colorRed, green: colorGreen, blue: colorBlue)
    }
}

enum ArticleBodyStatus: String, Sendable {
    case complete
    case summary
    case failed
    case unknown
}

enum ArticleContentSource: String, Sendable {
    case rss
    case page
}

struct ArticleCodeSpan: Hashable, Sendable {
    var text: String
    var colorHex: String? = nil
    var isBold: Bool = false
}

struct ArticleCodeBlock: Hashable, Sendable {
    var language: String = ""
    var text: String
    var spans: [ArticleCodeSpan]
}

struct ArticleTableBlock: Hashable, Sendable {
    var rows: [[String]]
    var hasHeader: Bool = false
}

struct ArticleTextRun: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case text
        case emphasis
        case strong
        case code
        case link(String)
    }

    var kind: Kind
    var text: String
}

struct ArticleRichText: Hashable, Sendable {
    var text: String
    var runs: [ArticleTextRun] = []

    static func plain(_ text: String) -> ArticleRichText {
        ArticleRichText(text: text, runs: [])
    }

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var resolvedRuns: [ArticleTextRun] {
        if runs.isEmpty, !text.isEmpty {
            return [ArticleTextRun(kind: .text, text: text)]
        }
        return runs.filter { !$0.text.isEmpty }
    }
}

extension ArticleRichText: ExpressibleByStringLiteral {
    init(stringLiteral value: String) {
        self = .plain(value)
    }
}

enum ArticleCalloutStyle: String, Hashable, Sendable {
    case note
    case tip
    case warning
    case important
    case caution
}

struct ArticleBlock: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case paragraph(ArticleRichText)
        case heading(ArticleRichText)
        case quote(ArticleRichText)
        case callout(style: ArticleCalloutStyle, text: ArticleRichText)
        case bullets([ArticleRichText])
        case cover(MockCover)
        case image(url: String, caption: String)
        case code(ArticleCodeBlock)
        case table(ArticleTableBlock)
    }

    let id: UUID
    let kind: Kind
}

struct Article: Identifiable, Hashable, Sendable {
    let id: UUID
    var feedID: UUID
    var title: String
    var author: String
    var publishedAt: Date
    var url: String = ""
    var excerpt: String
    var blocks: [ArticleBlock]
    var isUnread: Bool
    var isStarred: Bool
    var isLater: Bool
    var bodyStatus: ArticleBodyStatus = .unknown
    var tags: [String] = []

    var searchableText: String {
        var parts = [title, author, excerpt]
        for block in blocks {
            switch block.kind {
            case .paragraph(let rich), .heading(let rich), .quote(let rich):
                parts.append(rich.text)
            case .callout(_, let rich):
                parts.append(rich.text)
            case .bullets(let items):
                parts.append(contentsOf: items.map(\.text))
            case .cover(let cover):
                parts.append(cover.caption)
            case .image(_, let caption):
                parts.append(caption)
            case .code(let code):
                parts.append(code.text)
            case .table(let table):
                parts.append(contentsOf: table.rows.flatMap { $0 })
            }
        }
        return parts.joined(separator: " ")
    }

    /// 列表可用的简介（允许来自摘要字段或正文截取）。空则缺省。去掉泄漏的图片 alt / 文件名。
    var listExcerpt: String {
        HTMLContent.strippingGenericImageLabels(excerpt)
    }

    /// 正文区只在有独立简介、且与正文开头不是同一段时展示。不把首段再当简介，也不生成新简介。
    func standaloneExcerpt() -> String? {
        let trimmed = HTMLContent.strippingGenericImageLabels(excerpt)
        guard !trimmed.isEmpty else { return nil }
        let body = firstBodyPlainText()
        guard !body.isEmpty else { return nil }
        if Self.isDerivedExcerpt(trimmed, from: body) {
            return nil
        }
        if Self.isDerivedExcerpt(excerpt, from: body) {
            return nil
        }
        return trimmed
    }

    private func firstBodyPlainText() -> String {
        var parts: [String] = []
        for block in blocks {
            switch block.kind {
            case .paragraph(let rich), .heading(let rich), .quote(let rich), .callout(_, let rich):
                let value = rich.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { parts.append(value) }
            case .bullets(let items):
                parts.append(contentsOf: items.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            default:
                break
            }
            if parts.joined().count > 240 { break }
        }
        return parts.joined(separator: " ")
    }

    private static func isDerivedExcerpt(_ excerpt: String, from body: String) -> Bool {
        let needle = normalizeForCompare(excerpt)
        let haystack = normalizeForCompare(body)
        guard !needle.isEmpty, !haystack.isEmpty else { return false }
        if haystack.hasPrefix(needle) { return true }
        if needle.count >= 16, haystack.contains(needle) { return true }
        return false
    }

    private static func normalizeForCompare(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasSuffix("...") { value = String(value.dropLast(3)) }
        if value.hasSuffix("…") { value.removeLast() }
        return HTMLContent.strippingGenericImageLabels(value)
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
    }
}
