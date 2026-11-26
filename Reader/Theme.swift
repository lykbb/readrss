import SwiftUI

enum ReaderTheme {
    /// 品牌点缀色。只用于极小标记，不得作为选中色或大面积背景。
    static let brandOrange = Color(red: 0.86, green: 0.45, blue: 0.18)

    static let sidebarMin: CGFloat = 180
    static let sidebarIdeal: CGFloat = 220
    static let sidebarMax: CGFloat = 280

    static let listMin: CGFloat = 260
    static let listIdeal: CGFloat = 340
    static let listMax: CGFloat = 440

    static let readerMin: CGFloat = 420
    static let readerMaxWidth: CGFloat = 680
    static let readerHorizontalPadding: CGFloat = 48
    static let readerTopPadding: CGFloat = 28

    static let unreadDot: CGFloat = 8
    static let sourceBadge: CGFloat = 18
    static let sourceBadgeCorner: CGFloat = 4
    static let listRowVerticalPadding: CGFloat = 8
    static let coverCorner: CGFloat = 6
}

enum ReadingFontStyle: String, CaseIterable, Identifiable, Sendable {
    case system
    case serif

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "系统字体"
        case .serif: "衬线字体"
        }
    }

    var design: Font.Design {
        switch self {
        case .system: .default
        case .serif: .serif
        }
    }
}

enum ReadingSize: String, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }

    var titlePointSize: CGFloat {
        switch self {
        case .small: 24
        case .medium: 28
        case .large: 34
        }
    }

    var bodyPointSize: CGFloat {
        switch self {
        case .small: 16
        case .medium: 17.5
        case .large: 20
        }
    }

    var headingPointSize: CGFloat {
        switch self {
        case .small: 18
        case .medium: 20
        case .large: 23
        }
    }

    var paragraphSpacing: CGFloat {
        switch self {
        case .small: 12
        case .medium: 14
        case .large: 16
        }
    }

    var lineSpacing: CGFloat {
        switch self {
        case .small: 5
        case .medium: 7
        case .large: 8
        }
    }
}

enum AppearancePreference: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum DisplayDate {
    private static let locale = Locale(identifier: "zh_CN")

    static func list(_ date: Date, now: Date = .now) -> String {
        if date.timeIntervalSince1970 < 1 {
            return "日期未知"
        }
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = locale
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "今天 HH:mm"
        } else if calendar.isDateInYesterday(date) {
            formatter.dateFormat = "昨天 HH:mm"
        } else if let weekAgo = calendar.date(byAdding: .day, value: -6, to: now), date >= weekAgo {
            formatter.dateFormat = "EEEE HH:mm"
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            formatter.dateFormat = "M月d日"
        } else {
            formatter.dateFormat = "yyyy年M月d日"
        }
        return formatter.string(from: date)
    }

    static func reader(_ date: Date) -> String {
        if date.timeIntervalSince1970 < 1 {
            return "日期未知"
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter.string(from: date)
    }
}
