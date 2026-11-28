import AppKit
import SwiftUI

enum ReaderTheme {
    /// 品牌点缀色。只用于极小标记，不得作为选中色或大面积背景。
    static let brandOrange = Color(red: 0.86, green: 0.45, blue: 0.18)

    static let sidebarMin: CGFloat = 200
    static let sidebarIdeal: CGFloat = 220
    static let sidebarMax: CGFloat = 320
    /// 侧边栏迷你（仅图标）宽度。折叠吸附到这里，不再收到 0。约 76pt，优先留白舒适，不追求极限紧凑。
    static let sidebarMiniWidth: CGFloat = 76
    /// 迷你侧栏图标绘制尺寸。
    static let sidebarMiniIconSize: CGFloat = 24
    /// 迷你侧栏点击区域与选中底尺寸，选中背景不铺满整栏。
    static let sidebarMiniHitSize: CGFloat = 44
    /// 迷你侧栏图标点击区域之间的间距。
    static let sidebarMiniIconSpacing: CGFloat = 10
    /// 迷你侧栏「资料库」与「订阅源」分组之间的留白。
    static let sidebarMiniGroupSpacing: CGFloat = 24
    /// 迷你选中底圆角。
    static let sidebarMiniSelectionCorner: CGFloat = 10
    /// 仅用于松手后的判定：过渡区内松开则吸附到迷你宽度，否则弹回展开态最小宽度。拖动过程不使用该值夹紧分隔线。
    static let sidebarCollapseThreshold: CGFloat = 140

    static let listMin: CGFloat = 280
    static let listIdeal: CGFloat = 360
    static let listMax: CGFloat = 620
    /// 仅用于松手后的判定，含义同 sidebarCollapseThreshold。拖动过程不使用该值夹紧分隔线。
    static let listCollapseThreshold: CGFloat = 160

    static let readerMin: CGFloat = 360
    static let windowMinHeight: CGFloat = 440

    /// 窗口最小宽度：迷你侧栏 + 列表下限 + 阅读区下限 + 两根分隔线。
    static func windowMinWidth(divider: CGFloat = 1) -> CGFloat {
        sidebarMiniWidth + listMin + readerMin + 2 * divider
    }

    /// 正文栏默认最大宽度。实际阅读宽度以 ReadingTokens / 用户偏好为准，避免各处再散写字号或栏宽。
    static let defaultReaderMaxWidth: CGFloat = ReadingTokens.defaultMaxWidth
    static var readerMaxWidth: CGFloat { ReadingPreferences.maxWidth }
    /// 对照 Biblioteca body padding 20px。
    static let readerHorizontalPadding: CGFloat = 20
    static let readerTopPadding: CGFloat = 20
    /// 正文顶部来源品牌区：Logo 高度 32 点，过宽时按比例限制宽度，不强制裁成方形。
    static let readerBrandLogoSize: CGFloat = 32
    static let readerBrandLogoMaxWidth: CGFloat = 64
    static let readerBrandNameSize: CGFloat = 13
    static let readerBrandItemSpacing: CGFloat = 8
    static let readerBrandTopPadding: CGFloat = 12
    static let readerBrandVerticalPadding: CGFloat = 8
    static let readerBrandToTitle: CGFloat = 14
    static let readerBrandCorner: CGFloat = 6

    static let unreadDot: CGFloat = 8
    static let sourceBadge: CGFloat = 18
    static let sourceBadgeCorner: CGFloat = 4
    static let listRowCorner: CGFloat = 8
    static let coverCorner: CGFloat = 6

    /// 系统字体一行的排版高度。取 defaultLineHeight 与字形上下延伸的较大值并向上取整，避免下行字母被裁切。
    static func listLineHeight(size: CGFloat, weights: [NSFont.Weight] = [.regular]) -> CGFloat {
        let manager = NSLayoutManager()
        let heights = weights.map { weight -> CGFloat in
            let font = NSFont.systemFont(ofSize: size, weight: weight)
            let natural = font.ascender - font.descender + font.leading
            return max(manager.defaultLineHeight(for: font), natural)
        }
        return ceil(heights.max() ?? size)
    }

    /// 列表分隔线高度：1 个物理像素。
    static var listHairline: CGFloat {
        1 / max(NSScreen.main?.backingScaleFactor ?? 2, 1)
    }

    /// 正文区：发布时间与标题的间距、元信息、简介与正文之间的统一节奏。
    static let readerTitleToTime: CGFloat = 10
    static let readerTimeToMeta: CGFloat = 4
    static let readerMetaToContent: CGFloat = 18
    static let readerExcerptToBody: CGFloat = 18
}

/// 文章列表两种显示模式共用同一行组件，只替换这一组轻量布局参数。
/// 行高由真实字体度量、层间距与上下 10pt 内边距算出，简洁模式不含摘要占位。
struct ArticleListLayout: Equatable, Sendable {
    var showsExcerpt: Bool
    var titleSize: CGFloat
    var excerptSize: CGFloat
    var metaSize: CGFloat
    var logoSize: CGFloat
    var logoTextSpacing: CGFloat
    var unreadDotSize: CGFloat
    var unreadToLogoSpacing: CGFloat
    var textStackSpacing: CGFloat
    var rowVerticalPadding: CGFloat
    var rowHorizontalPadding: CGFloat
    var rowCorner: CGFloat

    static let compact = ArticleListLayout(
        showsExcerpt: false,
        titleSize: 16,
        excerptSize: 11.5,
        metaSize: 10.5,
        logoSize: 26,
        logoTextSpacing: 10,
        unreadDotSize: ReaderTheme.unreadDot,
        unreadToLogoSpacing: 8,
        textStackSpacing: 4,
        rowVerticalPadding: 10,
        rowHorizontalPadding: 8,
        rowCorner: 6
    )

    static let excerpt = ArticleListLayout(
        showsExcerpt: true,
        titleSize: 16,
        excerptSize: 11.5,
        metaSize: 10.5,
        logoSize: 26,
        logoTextSpacing: 10,
        unreadDotSize: ReaderTheme.unreadDot,
        unreadToLogoSpacing: 8,
        textStackSpacing: 4,
        rowVerticalPadding: 10,
        rowHorizontalPadding: 8,
        rowCorner: 6
    )

    var titleLineHeight: CGFloat {
        ReaderTheme.listLineHeight(size: titleSize, weights: [.semibold])
    }

    var excerptLineHeight: CGFloat {
        ReaderTheme.listLineHeight(size: excerptSize)
    }

    var metaLineHeight: CGFloat {
        ReaderTheme.listLineHeight(size: metaSize)
    }

    /// 文字区高度：标题（+ 可选摘要）+ 来源/时间，不含 Logo 与外边距。
    var textBlockHeight: CGFloat {
        var height = titleLineHeight + textStackSpacing + metaLineHeight
        if showsExcerpt {
            height += textStackSpacing + excerptLineHeight
        }
        return height
    }

    /// 同一显示模式下所有条目共用的固定高度，已包含上下内边距。
    var rowHeight: CGFloat {
        rowVerticalPadding * 2 + max(logoSize, textBlockHeight)
    }
}


/// 阅读排版的单一数据源，语义类似 CSS Variables。View 与渲染器只从这里取值，不再平行维护另一套字号、行高或段距。
enum ReadingTokens {
    static let defaultBodySize: CGFloat = 15
    static let minBodySize: CGFloat = 12
    static let maxBodySize: CGFloat = 26
    static let defaultLineHeight: CGFloat = 1.5
    static let minLineHeight: CGFloat = 1.30
    static let maxLineHeight: CGFloat = 1.90
    static let defaultParagraphSpacing: CGFloat = 12
    static let minParagraphSpacing: CGFloat = 6
    static let maxParagraphSpacing: CGFloat = 28
    static let defaultMaxWidth: CGFloat = 760
    static let minMaxWidth: CGFloat = 560
    static let maxMaxWidth: CGFloat = 1000
    static let defaultTitleSize: CGFloat = 25
    static let metaSize: CGFloat = 12

    static let bodySizeKey = "readingBodyPointSize"
    static let lineHeightKey = "readingBodyLineHeight"
    static let paragraphSpacingKey = "readingParagraphSpacing"
    static let maxWidthKey = "readingMaxWidth"

    static func clampedBodySize(_ value: CGFloat) -> CGFloat {
        min(maxBodySize, max(minBodySize, value.rounded()))
    }

    static func clampedLineHeight(_ value: CGFloat) -> CGFloat {
        let stepped = (value * 100).rounded() / 100
        return min(maxLineHeight, max(minLineHeight, stepped))
    }

    static func clampedParagraphSpacing(_ value: CGFloat) -> CGFloat {
        min(maxParagraphSpacing, max(minParagraphSpacing, value.rounded()))
    }

    static func clampedMaxWidth(_ value: CGFloat) -> CGFloat {
        min(maxMaxWidth, max(minMaxWidth, value.rounded()))
    }

    static func titleSize(forBody body: CGFloat) -> CGFloat {
        (body * (defaultTitleSize / defaultBodySize)).rounded()
    }

    static func headingSize(forBody body: CGFloat) -> CGFloat {
        (body * (18.0 / defaultBodySize)).rounded()
    }
}

/// 旧版离散字号，仅用于迁移对照，不再作为实时设置。
enum ReadingSize: String, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var mappedBodyPointSize: CGFloat {
        switch self {
        case .small: 16
        case .medium: 18
        case .large: 20
        }
    }
}

/// 阅读主题只作用于右侧正文，不改变侧栏、列表和工具栏。
enum ReadingTheme: String, CaseIterable, Identifiable, Sendable {
    case serif
    case sans

    var id: String { rawValue }

    var title: String {
        switch self {
        case .serif: "衬线"
        case .sans: "无衬线"
        }
    }
}

/// 中文正文可选字体。衬线主题下西文仍用 Charter，只切换汉字。
enum ReadingCJKFont: String, CaseIterable, Identifiable, Sendable {
    case songti
    case pingfang

    var id: String { rawValue }

    var title: String {
        switch self {
        case .songti: "宋体-简"
        case .pingfang: "苹方"
        }
    }
}

/// 旧版正文字体键，仅用于迁移，不再出现在设置里。
enum ReadingFontFamily: String, Sendable {
    case pingfang
    case sfProText
    case georgia

    static func resolved(_ raw: String?) -> ReadingFontFamily {
        guard let raw, !raw.isEmpty else { return .pingfang }
        if let value = ReadingFontFamily(rawValue: raw) { return value }
        switch raw {
        case "system": return .pingfang
        case "serif": return .georgia
        default: return .pingfang
        }
    }
}

enum ReadingTypographyMigration {
    static let themeKey = "readingTheme"
    static let cjkKey = "readingCJKFont"
    static let sizeKey = "readingSize"
    static let lineSpacingKey = "readingLineSpacing"
    static let t345Key = "readingTypographyT345Applied"

    static func applyIfNeeded() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: t345Key) == false {
            // 旧的「小/中/大」映射为 16/18/20，但本轮按用户要求把当前默认改成 15 点，避免仍停在「大」=20。
            _ = ReadingSize(rawValue: defaults.string(forKey: sizeKey) ?? "")?.mappedBodyPointSize
            defaults.set(Double(ReadingTokens.defaultBodySize), forKey: ReadingTokens.bodySizeKey)
            defaults.set(Double(ReadingTokens.defaultLineHeight), forKey: ReadingTokens.lineHeightKey)
            defaults.set(Double(ReadingTokens.defaultParagraphSpacing), forKey: ReadingTokens.paragraphSpacingKey)
            defaults.set(Double(ReadingTokens.defaultMaxWidth), forKey: ReadingTokens.maxWidthKey)
            defaults.set(ReadingTheme.sans.rawValue, forKey: themeKey)
            defaults.set(ReadingCJKFont.pingfang.rawValue, forKey: cjkKey)
            defaults.set(true, forKey: t345Key)
        }
        if defaults.object(forKey: ReadingTokens.bodySizeKey) == nil {
            defaults.set(Double(ReadingTokens.defaultBodySize), forKey: ReadingTokens.bodySizeKey)
        }
        if defaults.object(forKey: ReadingTokens.lineHeightKey) == nil {
            defaults.set(Double(ReadingTokens.defaultLineHeight), forKey: ReadingTokens.lineHeightKey)
        }
        if defaults.object(forKey: ReadingTokens.paragraphSpacingKey) == nil {
            defaults.set(Double(ReadingTokens.defaultParagraphSpacing), forKey: ReadingTokens.paragraphSpacingKey)
        }
        if defaults.object(forKey: ReadingTokens.maxWidthKey) == nil {
            defaults.set(Double(ReadingTokens.defaultMaxWidth), forKey: ReadingTokens.maxWidthKey)
        }
        if defaults.string(forKey: themeKey) == nil {
            defaults.set(ReadingTheme.sans.rawValue, forKey: themeKey)
        }
        if defaults.string(forKey: cjkKey) == nil {
            defaults.set(ReadingCJKFont.pingfang.rawValue, forKey: cjkKey)
        }
    }

    static func resolvedTheme(_ raw: String?) -> ReadingTheme {
        ReadingTheme(rawValue: raw ?? "") ?? .sans
    }

    static func resolvedCJK(_ raw: String?) -> ReadingCJKFont {
        ReadingCJKFont(rawValue: raw ?? "") ?? .pingfang
    }
}

/// 读写同一套阅读排版偏好，供快捷键、「显示」菜单、Aa 面板和设置页共用。
enum ReadingPreferences {
    static var theme: ReadingTheme {
        get { ReadingTypographyMigration.resolvedTheme(UserDefaults.standard.string(forKey: ReadingTypographyMigration.themeKey)) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: ReadingTypographyMigration.themeKey) }
    }

    static var cjkFont: ReadingCJKFont {
        get { ReadingTypographyMigration.resolvedCJK(UserDefaults.standard.string(forKey: ReadingTypographyMigration.cjkKey)) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: ReadingTypographyMigration.cjkKey) }
    }

    static var bodySize: CGFloat {
        get {
            let raw = UserDefaults.standard.object(forKey: ReadingTokens.bodySizeKey) as? Double ?? Double(ReadingTokens.defaultBodySize)
            return ReadingTokens.clampedBodySize(CGFloat(raw))
        }
        set { UserDefaults.standard.set(Double(ReadingTokens.clampedBodySize(newValue)), forKey: ReadingTokens.bodySizeKey) }
    }

    static var lineHeight: CGFloat {
        get {
            let raw = UserDefaults.standard.object(forKey: ReadingTokens.lineHeightKey) as? Double ?? Double(ReadingTokens.defaultLineHeight)
            return ReadingTokens.clampedLineHeight(CGFloat(raw))
        }
        set { UserDefaults.standard.set(Double(ReadingTokens.clampedLineHeight(newValue)), forKey: ReadingTokens.lineHeightKey) }
    }

    static var paragraphSpacing: CGFloat {
        get {
            let raw = UserDefaults.standard.object(forKey: ReadingTokens.paragraphSpacingKey) as? Double ?? Double(ReadingTokens.defaultParagraphSpacing)
            return ReadingTokens.clampedParagraphSpacing(CGFloat(raw))
        }
        set { UserDefaults.standard.set(Double(ReadingTokens.clampedParagraphSpacing(newValue)), forKey: ReadingTokens.paragraphSpacingKey) }
    }

    static var maxWidth: CGFloat {
        get {
            let raw = UserDefaults.standard.object(forKey: ReadingTokens.maxWidthKey) as? Double ?? Double(ReadingTokens.defaultMaxWidth)
            return ReadingTokens.clampedMaxWidth(CGFloat(raw))
        }
        set { UserDefaults.standard.set(Double(ReadingTokens.clampedMaxWidth(newValue)), forKey: ReadingTokens.maxWidthKey) }
    }

    static func increaseBodySize() {
        bodySize = min(ReadingTokens.maxBodySize, bodySize + 1)
    }

    static func decreaseBodySize() {
        bodySize = max(ReadingTokens.minBodySize, bodySize - 1)
    }

    static func resetBodySize() {
        bodySize = ReadingTokens.defaultBodySize
    }
}

/// 按正文主导文字判断行高补偿、标题字重和字体主次。不是按订阅源写死样式。
enum ReadingScript: String, Sendable {
    case latin
    case cjk

    static func detect(texts: [String]) -> ReadingScript {
        var cjk = 0
        var latin = 0
        for text in texts {
            for character in text {
                if character.isASCII, character.isLetter {
                    latin += 1
                } else if isCJK(character) {
                    cjk += 1
                }
            }
        }
        if cjk == 0, latin == 0 {
            return .cjk
        }
        // 中文文章常夹杂英文术语；汉字达到字母总数约 20% 即按中文处理。
        if cjk * 4 >= cjk + latin {
            return .cjk
        }
        return .latin
    }

    private static func isCJK(_ character: Character) -> Bool {
        for scalar in character.unicodeScalars {
            let value = scalar.value
            if (0x3400...0x9FFF).contains(value)
                || (0xF900...0xFAFF).contains(value)
                || (0x3040...0x30FF).contains(value)
                || (0xAC00...0xD7AF).contains(value) {
                return true
            }
        }
        return false
    }
}

/// 统一的阅读排版规范。正文、标题、时间、来源与简介都从这里取字体和段落样式，View 里不再散写字号与字重。
struct ReadingTypography: Equatable {
    var theme: ReadingTheme
    var cjkFont: ReadingCJKFont
    var bodyPointSize: CGFloat
    var bodyLineHeight: CGFloat
    var paragraphSpacing: CGFloat
    var maxWidth: CGFloat
    var script: ReadingScript

    static func current(
        themeRaw: String? = nil,
        cjkRaw: String? = nil,
        bodySize: Double? = nil,
        lineHeight: Double? = nil,
        paragraphSpacing: Double? = nil,
        maxWidth: Double? = nil,
        script: ReadingScript = .cjk
    ) -> ReadingTypography {
        ReadingTypographyMigration.applyIfNeeded()
        return ReadingTypography(
            theme: ReadingTypographyMigration.resolvedTheme(themeRaw ?? UserDefaults.standard.string(forKey: ReadingTypographyMigration.themeKey)),
            cjkFont: ReadingTypographyMigration.resolvedCJK(cjkRaw ?? UserDefaults.standard.string(forKey: ReadingTypographyMigration.cjkKey)),
            bodyPointSize: ReadingTokens.clampedBodySize(CGFloat(bodySize ?? Double(ReadingPreferences.bodySize))),
            bodyLineHeight: ReadingTokens.clampedLineHeight(CGFloat(lineHeight ?? Double(ReadingPreferences.lineHeight))),
            paragraphSpacing: ReadingTokens.clampedParagraphSpacing(CGFloat(paragraphSpacing ?? Double(ReadingPreferences.paragraphSpacing))),
            maxWidth: ReadingTokens.clampedMaxWidth(CGFloat(maxWidth ?? Double(ReadingPreferences.maxWidth))),
            script: script
        )
    }

    var titlePointSize: CGFloat { ReadingTokens.titleSize(forBody: bodyPointSize) }
    var headingPointSize: CGFloat { ReadingTokens.headingSize(forBody: bodyPointSize) }
    var metaPointSize: CGFloat { ReadingTokens.metaSize }
    var excerptPointSize: CGFloat { bodyPointSize }

    var titleFont: Font { Font(titleNSFont) }
    var headingFont: Font { Font(headingNSFont) }
    var bodyFont: Font { Font(bodyNSFont) }
    var excerptFont: Font { Font(excerptNSFont) }
    var metaFont: Font { Font(metaNSFont) }

    var titleNSFont: NSFont {
        ReadingFontFactory.font(theme: theme, cjkFont: cjkFont, script: script, role: .title, size: titlePointSize)
    }

    var headingNSFont: NSFont {
        ReadingFontFactory.font(theme: theme, cjkFont: cjkFont, script: script, role: .heading, size: headingPointSize)
    }

    var bodyNSFont: NSFont {
        ReadingFontFactory.font(theme: theme, cjkFont: cjkFont, script: script, role: .body, size: bodyPointSize)
    }

    var excerptNSFont: NSFont {
        let base = ReadingFontFactory.font(theme: theme, cjkFont: cjkFont, script: script, role: .body, size: excerptPointSize)
        return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    }

    /// 图片上下留白，落在 12–16 点之间，并跟随用户段距微调。
    var imageBlockSpacing: CGFloat {
        min(16, max(12, paragraphSpacing))
    }

    /// 时间、作者、来源始终使用系统无衬线字体。
    var metaNSFont: NSFont {
        ReadingFontFactory.font(theme: theme, cjkFont: cjkFont, script: script, role: .meta, size: metaPointSize)
    }

    var titleParagraphStyle: NSParagraphStyle {
        paragraphStyle(font: titleNSFont, cssLineHeight: titleLineHeight, paragraphSpacing: 0, indent: 0)
    }

    var headingParagraphStyle: NSParagraphStyle {
        paragraphStyle(
            font: headingNSFont,
            cssLineHeight: 1.25,
            paragraphSpacing: max(8, (bodyPointSize * 0.35).rounded()),
            indent: 0
        )
    }

    var bodyParagraphStyle: NSParagraphStyle {
        paragraphStyle(font: bodyNSFont, cssLineHeight: bodyLineHeight, paragraphSpacing: paragraphSpacing, indent: 0)
    }

    var excerptParagraphStyle: NSParagraphStyle {
        paragraphStyle(font: excerptNSFont, cssLineHeight: bodyLineHeight, paragraphSpacing: paragraphSpacing * 0.7, indent: 0)
    }

    var quoteParagraphStyle: NSParagraphStyle {
        paragraphStyle(font: bodyNSFont, cssLineHeight: bodyLineHeight, paragraphSpacing: paragraphSpacing, indent: 0)
    }

    var metaParagraphStyle: NSParagraphStyle {
        paragraphStyle(font: metaNSFont, cssLineHeight: 1.35, paragraphSpacing: 0, indent: 0)
    }

    var imageParagraphStyle: NSParagraphStyle {
        // 正文段落会锁定 min/maxLineHeight；图片行必须放开，否则附件高度被压成正文字高，只露出一条而被裁切。
        // 连续图片只靠段前 12–16 点间距，不再叠加段后间距。
        paragraphStyle(
            font: bodyNSFont,
            cssLineHeight: 1,
            paragraphSpacing: 0,
            indent: 0,
            alignment: .center,
            paragraphSpacingBefore: imageBlockSpacing,
            lockLineHeight: false
        )
    }

    var imageCaptionParagraphStyle: NSParagraphStyle {
        paragraphStyle(
            font: metaNSFont,
            cssLineHeight: 1.35,
            paragraphSpacing: imageBlockSpacing,
            indent: 0,
            alignment: .center,
            paragraphSpacingBefore: 6
        )
    }

    var titleLineHeight: CGFloat {
        script == .cjk ? 1.30 : 1.20
    }

    /// 仅给 SwiftUI 预览用的「额外行距」：等于目标行高减去字体固有行高，避免再叠一层倍数。
    var swiftUIBodyLineSpacing: CGFloat {
        extraLineSpacing(for: bodyNSFont, cssLineHeight: bodyLineHeight)
    }

    var swiftUITitleLineSpacing: CGFloat {
        extraLineSpacing(for: titleNSFont, cssLineHeight: titleLineHeight)
    }

    var identity: String {
        "\(theme.rawValue)|\(cjkFont.rawValue)|\(bodyPointSize)|\(bodyLineHeight)|\(paragraphSpacing)|\(maxWidth)|\(script.rawValue)"
    }

    static func selfCheck() -> [String] {
        var failures: [String] = []
        let typography = ReadingTypography.current(
            themeRaw: ReadingTheme.sans.rawValue,
            cjkRaw: ReadingCJKFont.pingfang.rawValue,
            bodySize: 15,
            lineHeight: 1.5,
            paragraphSpacing: 12,
            maxWidth: 760,
            script: .latin
        )
        if typography.bodyPointSize != 15 { failures.append("default body should be 15, got \(typography.bodyPointSize)") }
        if typography.titlePointSize < 24 || typography.titlePointSize > 26 {
            failures.append("default title should be 24-26, got \(typography.titlePointSize)")
        }
        if typography.bodyLineHeight != 1.5 { failures.append("default line-height should be 1.5, got \(typography.bodyLineHeight)") }
        if typography.paragraphSpacing != 12 { failures.append("default paragraph spacing should be 12, got \(typography.paragraphSpacing)") }
        if typography.metaPointSize != 12 { failures.append("meta should be 12, got \(typography.metaPointSize)") }
        if typography.maxWidth != 760 { failures.append("default max width should be 760, got \(typography.maxWidth)") }
        if ReadingTokens.clampedBodySize(11) != 12 || ReadingTokens.clampedBodySize(30) != 26 {
            failures.append("body size clamp failed")
        }
        if typography.imageParagraphStyle.maximumLineHeight != 0 || typography.imageParagraphStyle.minimumLineHeight != 0 {
            failures.append("image paragraph must not lock line height, got min=\(typography.imageParagraphStyle.minimumLineHeight) max=\(typography.imageParagraphStyle.maximumLineHeight)")
        }
        return failures
    }

    private func extraLineSpacing(for font: NSFont, cssLineHeight: CGFloat) -> CGFloat {
        let desired = max(font.pointSize * cssLineHeight, naturalLineHeight(font))
        return max(0, desired - naturalLineHeight(font))
    }

    /// 用 min/maxLineHeight 实现 CSS 式行高，不再设置 lineHeightMultiple，以免叠在字体固有行高之上。
    private func paragraphStyle(
        font: NSFont,
        cssLineHeight: CGFloat,
        paragraphSpacing: CGFloat,
        indent: CGFloat,
        alignment: NSTextAlignment = .left,
        paragraphSpacingBefore: CGFloat = 0,
        lockLineHeight: Bool = true
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        if lockLineHeight {
            let lineHeight = max(font.pointSize * cssLineHeight, naturalLineHeight(font))
            style.minimumLineHeight = lineHeight
            style.maximumLineHeight = lineHeight
        } else {
            style.minimumLineHeight = 0
            style.maximumLineHeight = 0
        }
        style.lineHeightMultiple = 1
        style.lineSpacing = 0
        style.paragraphSpacing = paragraphSpacing
        style.paragraphSpacingBefore = paragraphSpacingBefore
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        style.alignment = alignment
        style.lineBreakMode = .byWordWrapping
        style.hyphenationFactor = 0
        return style
    }

    private func naturalLineHeight(_ font: NSFont) -> CGFloat {
        font.ascender - font.descender + font.leading
    }
}

enum ReadingFontRole {
    case title
    case heading
    case body
    case meta
}

enum ReadingFontFactory {
    static func font(
        theme: ReadingTheme,
        cjkFont: ReadingCJKFont,
        script: ReadingScript,
        role: ReadingFontRole,
        size: CGFloat
    ) -> NSFont {
        let cjk = asianFont(cjkFont, size: size, weight: cjkWeight(role: role))
        if role == .meta {
            return withCascade(primary: systemSans(size: size, weight: .regular), fallback: pingFang(size: size, weight: .regular), size: size)
        }
        // Biblioteca：文章标题用衬线，正文小标题用无衬线。
        if role == .heading {
            let sansWeight: NSFont.Weight = script == .cjk ? .medium : .semibold
            return withCascade(primary: systemSans(size: size, weight: sansWeight), fallback: cjk, size: size)
        }
        switch theme {
        case .sans:
            let weight: NSFont.Weight = role == .title ? .semibold : .regular
            if script == .cjk {
                return withCascade(primary: cjk, fallback: systemSans(size: size, weight: weight), size: size)
            }
            return withCascade(primary: systemSans(size: size, weight: weight), fallback: cjk, size: size)
        case .serif:
            let latinWeight: NSFont.Weight = role == .title ? .bold : .regular
            let latin = charter(size: size, weight: latinWeight) ?? uiSerif(size: size, weight: latinWeight) ?? systemSans(size: size, weight: latinWeight)
            if script == .cjk {
                return withCascade(primary: cjk, fallback: latin, size: size)
            }
            return withCascade(primary: latin, fallback: cjk, size: size)
        }
    }

    private static func cjkWeight(role: ReadingFontRole) -> NSFont.Weight {
        switch role {
        case .title: .semibold
        case .heading: .medium
        case .body, .meta: .regular
        }
    }

    private static func asianFont(_ family: ReadingCJKFont, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        switch family {
        case .songti:
            return songti(size: size, weight: weight) ?? pingFang(size: size, weight: weight)
        case .pingfang:
            return pingFang(size: size, weight: weight)
        }
    }

    private static func charter(size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        let name = weight >= .bold ? "Charter-Bold" : "Charter-Roman"
        return NSFont(name: name, size: size)
    }

    /// Charter 不可用时的衬线回退。不通过私有名去取 New York，以免落到 Times New Roman。
    private static func uiSerif(size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        let iowan = weight >= .bold ? "IowanOldStyle-Bold" : "IowanOldStyle-Roman"
        let palatino = weight >= .bold ? "Palatino-Bold" : "Palatino-Roman"
        return NSFont(name: iowan, size: size)
            ?? NSFont(name: palatino, size: size)
            ?? NSFont(name: weight >= .bold ? "Georgia-Bold" : "Georgia", size: size)
    }

    private static func songti(size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        let name = weight >= .bold ? "STSongti-SC-Bold" : "STSongti-SC-Regular"
        return NSFont(name: name, size: size) ?? NSFont(name: "Songti SC", size: size)
    }

    private static func pingFang(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let name: String
        if weight >= .semibold {
            name = "PingFangSC-Semibold"
        } else if weight >= .medium {
            name = "PingFangSC-Medium"
        } else if weight <= .light {
            name = "PingFangSC-Light"
        } else {
            name = "PingFangSC-Regular"
        }
        return NSFont(name: name, size: size) ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    private static func systemSans(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    private static func withCascade(primary: NSFont, fallback: NSFont, size: CGFloat) -> NSFont {
        let descriptor = primary.fontDescriptor.addingAttributes([
            .cascadeList: [fallback.fontDescriptor]
        ])
        return NSFont(descriptor: descriptor, size: size) ?? primary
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

/// 「今天」等日历判断一律用洛杉矶时区，不随系统时区漂移。
enum ReaderCalendar {
    static let timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    static func startOfDay(for date: Date = Date()) -> Date {
        calendar.startOfDay(for: date)
    }

    static func isPublishedToday(_ date: Date, now: Date = Date()) -> Bool {
        calendar.isDate(date, inSameDayAs: now)
    }
}

enum DisplayDate {
    private static let locale = Locale(identifier: "zh_CN")

    static func list(_ date: Date, now: Date = .now) -> String {
        if date.timeIntervalSince1970 < 1 {
            return "日期未知"
        }
        let calendar = ReaderCalendar.calendar
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = ReaderCalendar.timeZone
        if calendar.isDate(date, inSameDayAs: now) {
            formatter.dateFormat = "今天 HH:mm"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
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
        formatter.timeZone = ReaderCalendar.timeZone
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter.string(from: date)
    }
}
