import SwiftUI

enum SmartList: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case today
    case unread
    case starred
    case later
    case notes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部文章"
        case .today: "今天"
        case .unread: "未读"
        case .starred: "收藏"
        case .later: "稍后阅读"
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

struct ArticleBlock: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case paragraph(String)
        case heading(String)
        case quote(String)
        case bullets([String])
        case cover(MockCover)
        case image(url: String, caption: String)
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

    var searchableText: String {
        var parts = [title, author, excerpt]
        for block in blocks {
            switch block.kind {
            case .paragraph(let text), .heading(let text), .quote(let text):
                parts.append(text)
            case .bullets(let items):
                parts.append(contentsOf: items)
            case .cover(let cover):
                parts.append(cover.caption)
            case .image(_, let caption):
                parts.append(caption)
            }
        }
        return parts.joined(separator: " ")
    }
}
