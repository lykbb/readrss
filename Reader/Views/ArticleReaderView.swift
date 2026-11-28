import AppKit
import SwiftUI
import WebKit

struct ArticleReaderView: View {
    @Environment(AppState.self) private var appState
    @AppStorage("readingTheme") private var readingThemeRaw = ReadingTheme.sans.rawValue
    @AppStorage("readingCJKFont") private var readingCJKFontRaw = ReadingCJKFont.pingfang.rawValue
    @AppStorage("readingBodyPointSize") private var readingBodySize = Double(ReadingTokens.defaultBodySize)
    @AppStorage("readingBodyLineHeight") private var readingLineHeight = Double(ReadingTokens.defaultLineHeight)
    @AppStorage("readingParagraphSpacing") private var readingParagraphSpacing = Double(ReadingTokens.defaultParagraphSpacing)
    @AppStorage("readingMaxWidth") private var readingMaxWidth = Double(ReadingTokens.defaultMaxWidth)
    @State private var isShowingOriginal = false
    @State private var originalSession = OriginalPageSession.shared
    @State private var previewImage: NSImage?
    @State private var previewCaption = ""

    private func typography(for article: Article) -> ReadingTypography {
        ReadingTypography.current(
            themeRaw: readingThemeRaw,
            cjkRaw: readingCJKFontRaw,
            bodySize: readingBodySize,
            lineHeight: readingLineHeight,
            paragraphSpacing: readingParagraphSpacing,
            maxWidth: readingMaxWidth,
            script: ReadingScript.detect(texts: scriptTexts(for: article))
        )
    }

    private func scriptTexts(for article: Article) -> [String] {
        var texts = [article.title, article.standaloneExcerpt() ?? "", article.author]
        for block in article.blocks {
            switch block.kind {
            case .paragraph(let rich), .heading(let rich), .quote(let rich), .callout(_, let rich):
                texts.append(rich.text)
            case .bullets(let items):
                texts.append(contentsOf: items.map(\.text))
            case .cover, .image:
                break
            case .code(let code):
                texts.append(code.text)
            case .table(let table):
                texts.append(contentsOf: table.rows.flatMap { $0 })
            }
        }
        return texts
    }

    var body: some View {
        if let article = appState.selectedArticle {
            let showingOriginal = originalSession.isPresented
            ZStack(alignment: .top) {
                articlePane(article: article)
                    .opacity(showingOriginal && originalSession.showsWebContent ? 0 : 1)
                    .allowsHitTesting(!(showingOriginal && originalSession.showsWebContent))

                if showingOriginal, originalURL(for: article) != nil {
                    originalOverlay
                }

                if let previewImage {
                    ArticleImagePreview(image: previewImage, caption: previewCaption) {
                        self.previewImage = nil
                        self.previewCaption = ""
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: article.id) { _, _ in
                originalSession.leave()
                isShowingOriginal = false
                previewImage = nil
                previewCaption = ""
            }
            .onAppear { OriginalPageExercise.runIfNeeded(appState: appState) }
        } else {
            EmptyPane(message: "选择一篇文章开始阅读")
                .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func articlePane(article: Article) -> some View {
        let feed = appState.feed(for: article.feedID)
        let excerpt = article.standaloneExcerpt()
        let typography = typography(for: article)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let feed {
                    ArticleSourceBrand(feed: feed) {
                        appState.select(.feed(feed.id))
                    }
                    .padding(.bottom, ReaderTheme.readerBrandToTitle)
                }

                titleBlock(article, typography: typography)

                Text(DisplayDate.reader(article.publishedAt))
                    .font(typography.metaFont)
                    .foregroundStyle(.secondary)
                    .padding(.top, ReaderTheme.readerTitleToTime)

                if let author = authorLine(article, feed: feed) {
                    Text(author)
                        .font(typography.metaFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .padding(.top, ReaderTheme.readerTimeToMeta)
                }

                if let notice = bodyNotice(for: article) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(notice)
                            .font(typography.metaFont)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if appState.canRetryBodyExtraction(article) {
                            Button("重新提取") {
                                appState.retryBodyExtraction(id: article.id)
                            }
                            .buttonStyle(.plain)
                            .font(typography.metaFont)
                            .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.top, 8)
                }

                if let excerpt {
                    Text(excerpt)
                        .font(typography.excerptFont)
                        .foregroundStyle(.secondary)
                        .lineSpacing(typography.swiftUIBodyLineSpacing)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, ReaderTheme.readerMetaToContent)
                        .padding(.bottom, ReaderTheme.readerExcerptToBody)
                } else {
                    Color.clear.frame(height: ReaderTheme.readerMetaToContent)
                }

                ArticleStructuredBody(
                    typography: typography,
                    blocks: HTMLContent.strippingBodyResidue(excerpt == nil ? article.blocks : HTMLContent.droppingLeadingExcerpt(article.blocks, excerpt: article.excerpt)),
                    referer: article.url,
                    onPreviewImage: { image, caption in
                        previewImage = image
                        previewCaption = caption
                    }
                )
            }
            .frame(maxWidth: typography.maxWidth, alignment: .topLeading)
            .padding(.horizontal, ReaderTheme.readerHorizontalPadding)
            .padding(.top, feed == nil ? ReaderTheme.readerTopPadding : 0)
            .padding(.bottom, 56)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(ReadingScrollPreserver(token: typography.identity, resetKey: article.id.uuidString).allowsHitTesting(false))
    }

    @ViewBuilder
    private func titleBlock(_ article: Article, typography: ReadingTypography) -> some View {
        let title = Text(article.title)
            .font(typography.titleFont)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .lineSpacing(typography.swiftUITitleLineSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)

        if let _ = originalURL(for: article) {
            Button {
                openOriginal(for: article)
            } label: {
                title
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在阅读区打开原文")
        } else {
            title
        }
    }

    /// 标题下只展示作者，不再重复品牌区已有的订阅源名称。作者与来源名相同则省略。
    private func authorLine(_ article: Article, feed: Feed?) -> String? {
        let author = article.author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !author.isEmpty else { return nil }
        if let feedTitle = feed?.title.trimmingCharacters(in: .whitespacesAndNewlines),
           !feedTitle.isEmpty,
           author.caseInsensitiveCompare(feedTitle) == .orderedSame {
            return nil
        }
        return author
    }

    private func bodyNotice(for article: Article) -> String? {
        if appState.articleBodyNoticeID == article.id, let notice = appState.articleBodyNotice, !notice.isEmpty {
            return notice
        }
        switch appState.resolvedBodyStatus(for: article.id) {
        case .failed:
            return "未能提取完整正文。可以点击标题在当前阅读栏查看原网页。"
        default:
            return nil
        }
    }

    private func originalURL(for article: Article) -> URL? {
        let raw = article.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, let url = URL(string: raw), url.scheme == "http" || url.scheme == "https" else {
            return nil
        }
        return url
    }

    private func openOriginal(for article: Article) {
        guard let url = originalURL(for: article) else { return }
        isShowingOriginal = true
        originalSession.open(url)
    }

    private func closeOriginal() {
        isShowingOriginal = false
        originalSession.leave()
    }

    private func cancelOriginal() {
        let shouldClose = originalSession.cancelLoading()
        if shouldClose {
            isShowingOriginal = false
        }
    }

    private var originalOverlay: some View {
        VStack(spacing: 0) {
            originalChrome
            ZStack {
                Color(nsColor: .textBackgroundColor)
                    .opacity(originalSession.showsWebContent ? 1 : 0)
                OriginalPageHost(session: originalSession)
                    .opacity(originalSession.showsWebContent ? 1 : 0)
            }
            .allowsHitTesting(originalSession.showsWebContent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var originalChrome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    closeOriginal()
                } label: {
                    Label("返回文章", systemImage: "chevron.backward")
                        .font(.system(size: 12))
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("返回解析后的文章")

                if !originalSession.statusText.isEmpty {
                    Text(originalSession.statusText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if originalSession.isLoading {
                    Button("取消") {
                        cancelOriginal()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("取消打开原文")
                }

                if originalSession.phase == .timedOut || {
                    if case .failed = originalSession.phase { return true }
                    return false
                }() {
                    Button("重试") {
                        originalSession.retry()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("重新打开原文")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            if originalSession.isLoading {
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: max(4, geo.size.width * originalSession.progress), height: 2, alignment: .leading)
                        .frame(width: geo.size.width, height: 2, alignment: .leading)
                }
                .frame(height: 2)
            } else {
                Divider()
            }
        }
    }
}


/// 正文顶部居中的来源品牌区。只读本地已缓存的图标，不发起新的网络请求。
struct ArticleSourceBrand: View {
    let feed: Feed
    var action: () -> Void

    @Bindable private var iconStore = FeedIconStore.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                Button(action: action) {
                    HStack(spacing: ReaderTheme.readerBrandItemSpacing) {
                        logo
                        Text(feed.title)
                            .font(.system(size: ReaderTheme.readerBrandNameSize))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("查看该订阅源")
                .accessibilityLabel("查看订阅源 \(feed.title)")
                Spacer(minLength: 0)
            }
            .padding(.top, ReaderTheme.readerBrandTopPadding)
            .padding(.bottom, ReaderTheme.readerBrandVerticalPadding)

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var logo: some View {
        if let icon = iconStore.image(for: feed), icon.size.width > 0, icon.size.height > 0 {
            let aspect = icon.size.width / icon.size.height
            let height = ReaderTheme.readerBrandLogoSize
            let width = min(ReaderTheme.readerBrandLogoMaxWidth, max(height * 0.5, height * aspect))
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(aspect, contentMode: .fit)
                .frame(width: width, height: height, alignment: .center)
                .clipShape(RoundedRectangle(cornerRadius: ReaderTheme.readerBrandCorner, style: .continuous))
                .accessibilityHidden(true)
        } else {
            Text(feed.monogram)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: ReaderTheme.readerBrandLogoSize, height: ReaderTheme.readerBrandLogoSize)
                .background(
                    feed.badgeColor,
                    in: RoundedRectangle(cornerRadius: ReaderTheme.readerBrandCorner, style: .continuous)
                )
                .accessibilityHidden(true)
        }
    }
}

/// 用 NSTextView 做可拖选、可复制的正文，图片作为附件插入，避免整篇拆成不可选的 Text。
struct SelectableArticleBody: NSViewRepresentable {
    let typography: ReadingTypography
    let blocks: [ArticleBlock]
    let referer: String
    var onPreviewImage: ((NSImage, String) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> FittingTextView {
        let view = FittingTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.lineBreakMode = .byWordWrapping
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.font = typography.bodyNSFont
        view.coordinator = context.coordinator
        context.coordinator.textView = view
        apply(to: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ view: FittingTextView, context: Context) {
        view.coordinator = context.coordinator
        context.coordinator.textView = view
        apply(to: view, coordinator: context.coordinator)
    }

    private func apply(to view: FittingTextView, coordinator: Coordinator) {
        let key = blocks.map(\.id).map(\.uuidString).joined() + typography.identity
        guard coordinator.renderedKey != key else { return }
        coordinator.renderedKey = key
        coordinator.referer = referer
        coordinator.onPreviewImage = onPreviewImage
        let attributed = ArticleBodyRenderer.attributedString(
            typography: typography,
            blocks: blocks,
            referer: referer,
            onImage: { [weak coordinator] in
                Task { @MainActor in
                    coordinator?.relayoutImages()
                }
            },
            onPreview: { [weak coordinator] image, caption in
                Task { @MainActor in
                    coordinator?.requestPreview(image, caption: caption)
                }
            }
        )
        view.textStorage?.setAttributedString(attributed)
        view.invalidateIntrinsicContentSize()
    }

    /// AppKit 附件回调会从主线程或已经 hop 到主线程的任务到达；类本身只在主线程读写。
    final class Coordinator: @unchecked Sendable {
        var renderedKey = ""
        var referer = ""
        var onPreviewImage: ((NSImage, String) -> Void)?
        weak var textView: FittingTextView?

        @MainActor
        func requestPreview(_ image: NSImage, caption: String) {
            onPreviewImage?(image, caption)
        }

        @MainActor
        func relayoutImages() {
            guard let textView, let storage = textView.textStorage else { return }
            let length = storage.length
            guard length > 0 else { return }
            let range = NSRange(location: 0, length: length)
            // 附件高度在异步加载后已变，必须让 TextKit 重新生成字形和行框。
            // 只 invalidateIntrinsicContentSize 或只 invalidateLayout，行高可能仍按占位计算，图片会画到前后段落上。
            storage.beginEditing()
            storage.edited(.editedAttributes, range: range, changeInLength: 0)
            storage.endEditing()
            if let layoutManager = textView.layoutManager {
                layoutManager.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
                layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                layoutManager.invalidateDisplay(forCharacterRange: range)
                if let container = textView.textContainer {
                    layoutManager.ensureLayout(for: container)
                }
            }
            textView.invalidateIntrinsicContentSize()
            textView.superview?.invalidateIntrinsicContentSize()
            textView.needsDisplay = true
            textView.window?.invalidateCursorRects(for: textView)
        }
    }
}

final class FittingTextView: NSTextView {
    weak var coordinator: SelectableArticleBody.Coordinator?

    /// 使用 TextKit 1。默认的 `NSTextView()` 在近期系统上走 TextKit 2，增量排版在附件尺寸异步变化时
    /// 不会稳定重建行框，`NSTextAttachmentCell` 的 `cellFrame` 也会和实际绘制不一致，从而偶发盖住前后段落。
    init() {
        let container = NSTextContainer(size: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        let storage = NSTextStorage()
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        clipsToBounds = true
        isHorizontallyResizable = false
        isVerticallyResizable = true
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainerInset = .zero
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        guard let container = textContainer, let manager = layoutManager else {
            return NSSize(width: NSView.noIntrinsicMetric, height: 0)
        }
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let height = ceil(used.height + textContainerInset.height * 2)
        return NSSize(width: NSView.noIntrinsicMetric, height: max(height, 1))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = abs(bounds.width - newSize.width) > 0.5
        super.setFrameSize(newSize)
        let column = ArticleImageMetrics.sanitizedColumnWidth(newSize.width)
        textContainer?.containerSize = NSSize(width: column, height: .greatestFiniteMagnitude)
        if changed {
            invalidateIntrinsicContentSize()
        }
    }

    override func didChangeText() {
        super.didChangeText()
        invalidateIntrinsicContentSize()
    }
}

enum ArticleBodyRenderer {
    static func attributedString(
        typography: ReadingTypography,
        blocks: [ArticleBlock],
        referer: String,
        onImage: @escaping @Sendable () -> Void,
        onPreview: @escaping @Sendable (NSImage, String) -> Void = { _, _ in }
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let bodyFont = typography.bodyNSFont
        let headingFont = typography.headingNSFont
        let captionFont = typography.metaNSFont
        let bodyStyle = typography.bodyParagraphStyle
        let headingStyle = typography.headingParagraphStyle
        let quoteStyle = typography.quoteParagraphStyle
        let bodyColor = NSColor.labelColor
        let secondary = NSColor.secondaryLabelColor

        for block in blocks {
            switch block.kind {
            case .paragraph(let rich):
                appendRich(result, rich, font: bodyFont, color: bodyColor, style: bodyStyle)
            case .heading(let rich):
                appendRich(result, rich, font: headingFont, color: bodyColor, style: headingStyle)
            case .quote(let rich), .callout(_, let rich):
                appendRich(result, rich, font: bodyFont, color: secondary, style: quoteStyle)
            case .bullets(let items):
                for item in items {
                    let bullet = ArticleRichText(text: "•  " + item.text, runs: [ArticleTextRun(kind: .text, text: "•  ")] + item.resolvedRuns)
                    appendRich(result, bullet, font: bodyFont, color: bodyColor, style: bodyStyle)
                }
            case .cover:
                break
            case .code, .table:
                break
            case .image(let url, let caption):
                if HTMLContent.isEmoticonImage(url: url) { break }
                let visibleCaption = HTMLContent.usableImageCaption(caption)
                let attachment = NSTextAttachment()
                let cell = RemoteImageAttachmentCell(
                    url: url,
                    referer: referer,
                    caption: visibleCaption,
                    onUpdate: onImage,
                    onPreview: onPreview
                )
                attachment.attachmentCell = cell
                let imageString = NSMutableAttributedString(attachment: attachment)
                imageString.addAttributes([
                    .font: bodyFont,
                    .paragraphStyle: typography.imageParagraphStyle
                ], range: NSRange(location: 0, length: imageString.length))
                result.append(imageString)
                result.append(NSAttributedString(string: "\n", attributes: [
                    .font: bodyFont,
                    .paragraphStyle: typography.imageParagraphStyle
                ]))
                if !visibleCaption.isEmpty {
                    append(result, visibleCaption + "\n", font: captionFont, color: secondary, style: typography.imageCaptionParagraphStyle)
                }
            }
        }
        return result
    }

    private static func append(
        _ result: NSMutableAttributedString,
        _ text: String,
        font: NSFont,
        color: NSColor,
        style: NSParagraphStyle
    ) {
        result.append(NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]))
    }

    private static func appendRich(
        _ result: NSMutableAttributedString,
        _ rich: ArticleRichText,
        font: NSFont,
        color: NSColor,
        style: NSParagraphStyle
    ) {
        let base: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        for run in rich.resolvedRuns {
            var attrs = base
            switch run.kind {
            case .text:
                break
            case .emphasis:
                attrs[.font] = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            case .strong:
                attrs[.font] = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            case .code:
                attrs[.font] = NSFont.monospacedSystemFont(ofSize: max(11, font.pointSize * 0.92), weight: .regular)
                attrs[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.08)
                attrs[.foregroundColor] = color
            case .link(let href):
                if let url = URL(string: href) {
                    attrs[.link] = url
                }
                attrs[.foregroundColor] = NSColor.controlAccentColor
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            result.append(NSAttributedString(string: run.text, attributes: attrs))
        }
        result.append(NSAttributedString(string: "\n", attributes: base))
    }
}


/// 正文图片统一尺寸：按真实像素比适配栏宽，不放大、不裁切、不使用固定高度或宽度上限补丁。
enum ArticleImageMetrics {
    /// 栏宽一律按点计算。若误把 2× 像素宽当成点宽，图片会被放得过大并留下大片空白。
    static func sanitizedColumnWidth(_ raw: CGFloat) -> CGFloat {
        var width = max(raw, 1)
        let cap = ReaderTheme.readerMaxWidth
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        if scale > 1, width > cap + 0.5 {
            let points = width / scale
            if points >= 240, points <= cap + 8 {
                width = points
            }
        }
        return min(max(width, 1), cap)
    }

    static func fitted(pixelSize: NSSize, columnWidth: CGFloat) -> NSSize {
        let pixelWidth = max(pixelSize.width, 1)
        let pixelHeight = max(pixelSize.height, 1)
        let column = sanitizedColumnWidth(columnWidth)
        let drawWidth = min(pixelWidth, column)
        let drawHeight = drawWidth * (pixelHeight / pixelWidth)
        return NSSize(width: ceil(drawWidth), height: ceil(drawHeight))
    }

    static func pixelSize(of image: NSImage) -> NSSize {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return NSSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
        }
        var width = 0
        var height = 0
        for representation in image.representations {
            width = max(width, representation.pixelsWide)
            height = max(height, representation.pixelsHigh)
        }
        if width > 0, height > 0 {
            return NSSize(width: CGFloat(width), height: CGFloat(height))
        }
        return NSSize(width: max(image.size.width, 1), height: max(image.size.height, 1))
    }

    static func aspectFitRect(_ size: NSSize, in rect: NSRect) -> NSRect {
        let scale = min(rect.width / max(size.width, 1), rect.height / max(size.height, 1))
        let width = size.width * scale
        let height = size.height * scale
        return NSRect(
            x: rect.midX - width / 2,
            y: rect.midY - height / 2,
            width: width,
            height: height
        )
    }

    /// 将整张位图装入目标框，源矩形始终是完整像素，避免 `NSImage.size` 与像素不一致时被裁切。
    static func draw(_ image: NSImage, in rect: NSRect) {
        let dest = aspectFitRect(pixelSize(of: image), in: rect.integral)
        guard dest.width > 0, dest.height > 0 else { return }
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.translateBy(x: dest.origin.x, y: dest.origin.y + dest.height)
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: dest.width, height: dest.height))
            context.restoreGState()
            return
        }
        image.draw(
            in: dest,
            from: NSRect(origin: .zero, size: image.size),
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
        )
    }

    /// 附件 cellFrame 必须用行框局部坐标。用容器 y 会把文中位置加进行高，图越靠后空白越大。
    static func selfCheck() -> [String] {
        var failures: [String] = []
        let column: CGFloat = 760
        let imageSize = NSSize(width: 499, height: 267)
        let font = NSFont.systemFont(ofSize: 15)
        let body = NSMutableParagraphStyle()
        body.minimumLineHeight = 22.5
        body.maximumLineHeight = 22.5
        body.paragraphSpacing = 12
        body.lineBreakMode = .byWordWrapping
        let imageStyle = NSMutableParagraphStyle()
        imageStyle.minimumLineHeight = 0
        imageStyle.maximumLineHeight = 0
        imageStyle.paragraphSpacing = 0
        imageStyle.paragraphSpacingBefore = 14
        imageStyle.alignment = .center
        imageStyle.lineBreakMode = .byWordWrapping

        final class ProbeCell: NSTextAttachmentCell {
            let display: NSSize
            init(display: NSSize) {
                self.display = display
                super.init()
            }
            required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
            override func cellSize() -> NSSize { display }
            override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
                let maxWidth = ArticleImageMetrics.sanitizedColumnWidth(lineFrag.width)
                let x = max(0, (maxWidth - display.width) / 2)
                return NSRect(x: x, y: 0, width: display.width, height: display.height)
            }
            override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
        }

        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        let container = NSTextContainer(size: NSSize(width: column, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)

        var preceding = ""
        for index in 1...8 {
            preceding += "前置段落 \(index)，用来把图片推到正文更靠后的位置，验证行高不会随文中位置膨胀。\n"
        }
        storage.append(NSAttributedString(string: preceding, attributes: [
            .font: font,
            .paragraphStyle: body
        ]))
        let attachment = NSTextAttachment()
        attachment.attachmentCell = ProbeCell(display: imageSize)
        let imageString = NSMutableAttributedString(attachment: attachment)
        imageString.addAttributes([
            .font: font,
            .paragraphStyle: imageStyle
        ], range: NSRange(location: 0, length: imageString.length))
        storage.append(imageString)
        storage.append(NSAttributedString(string: "\n", attributes: [
            .font: font,
            .paragraphStyle: imageStyle
        ]))
        storage.append(NSAttributedString(string: "后接段落\n", attributes: [
            .font: font,
            .paragraphStyle: body
        ]))
        layoutManager.ensureLayout(for: container)

        var imageLine: NSRect?
        var glyphIndex = 0
        while glyphIndex < layoutManager.numberOfGlyphs {
            var lineRange = NSRange()
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineRange)
            let characters = layoutManager.characterRange(forGlyphRange: lineRange, actualGlyphRange: nil)
            if (storage.string as NSString).substring(with: characters).contains("\u{FFFC}") {
                imageLine = fragment
            }
            glyphIndex = NSMaxRange(lineRange)
        }
        guard let imageLine else {
            failures.append("image attachment line fragment missing")
            return failures
        }
        let extra = imageLine.height - imageSize.height
        if extra > 40 {
            failures.append("image line height must not include document y, got height=\(imageLine.height) extra=\(extra) originY=\(imageLine.origin.y)")
        }
        if imageLine.origin.y < 100 {
            failures.append("self-check preceding text too short, originY=\(imageLine.origin.y)")
        }
        return failures
    }

}

final class RemoteImageAttachmentCell: NSTextAttachmentCell {
    private var loaded: NSImage?
    private var failed = false
    private var loading = false
    private var waitedLong = false
    private var displaySize = NSSize(width: ReaderTheme.readerMaxWidth, height: 120)
    /// 最近一次排版时的行宽。`cellSize()` 拿不到行宽，必须靠它和 `cellFrame` 算出同一高度。
    private var lastLineWidth: CGFloat = 0
    private let urlString: String
    private let referer: String
    private let caption: String
    private let onUpdate: @Sendable () -> Void
    private let onPreview: @Sendable (NSImage, String) -> Void

    init(
        url: String,
        referer: String,
        caption: String,
        onUpdate: @escaping @Sendable () -> Void,
        onPreview: @escaping @Sendable (NSImage, String) -> Void
    ) {
        self.urlString = url
        self.referer = referer
        self.caption = caption
        self.onUpdate = onUpdate
        self.onPreview = onPreview
        super.init()
        if let remote = URL(string: url), let cached = ImageFetcher.shared.memoryCached(remote) {
            loaded = cached
            displaySize = ArticleImageMetrics.fitted(pixelSize: ArticleImageMetrics.pixelSize(of: cached), columnWidth: ReaderTheme.readerMaxWidth)
        } else {
            startLoading()
        }
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func cellSize() -> NSSize {
        let width = lastLineWidth > 1 ? lastLineWidth : ReaderTheme.readerMaxWidth
        refreshDisplaySize(maxWidth: width)
        return displaySize
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let rect = cellFrame.integral
        if let loaded {
            ArticleImageMetrics.draw(loaded, in: rect)
            return
        }
        NSColor.secondaryLabelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        let message: String
        if failed {
            message = "图片加载失败，点击重试"
        } else if waitedLong {
            message = "正在加载图片…"
        } else {
            message = ""
        }
        guard !message.isEmpty else { return }
        let text = NSAttributedString(string: message, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor
        ])
        let size = text.size()
        let origin = NSPoint(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2
        )
        text.draw(at: origin)
    }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let maxWidth = ArticleImageMetrics.sanitizedColumnWidth(lineFrag.width)
        lastLineWidth = maxWidth
        refreshDisplaySize(maxWidth: maxWidth)
        // 返回值是相对于提议行框的局部坐标。排版器会把它换算成容器坐标再交给 draw(withFrame:)。
        // 若把 y 写成 lineFrag.origin.y（容器坐标），行高会被加上图片在文中的位置，
        // 图本身仍画在正确位置，但图下会出现随前文增长的大片空白。
        let x = max(0, (maxWidth - displaySize.width) / 2)
        return NSRect(x: x, y: 0, width: displaySize.width, height: displaySize.height)
    }

    private func refreshDisplaySize(maxWidth: CGFloat) {
        let width = max(maxWidth, 1)
        if let loaded {
            displaySize = ArticleImageMetrics.fitted(pixelSize: ArticleImageMetrics.pixelSize(of: loaded), columnWidth: width)
        } else if failed {
            displaySize = NSSize(width: width, height: 72)
        } else {
            // 未得到真实像素尺寸前保持稳定占位，避免加载提示把高度再压缩一次引起跳动。
            displaySize = NSSize(width: width, height: 120)
        }
    }

    override func wantsToTrackMouse() -> Bool { true }

    override func trackMouse(with theEvent: NSEvent, in cellFrame: NSRect, of controlView: NSView?, untilMouseUp flag: Bool) -> Bool {
        if let loaded {
            onPreview(loaded, caption)
        } else if failed {
            startLoading(force: true)
        }
        return true
    }

    private func startLoading(force: Bool = false) {
        if loading && !force { return }
        loading = true
        failed = false
        waitedLong = false
        loaded = nil
        let urlString = self.urlString
        let referer = self.referer
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            if self.loading, self.loaded == nil, !self.failed {
                self.waitedLong = true
                self.onUpdate()
            }
        }
        Task {
            guard let remote = URL(string: urlString) else {
                await MainActor.run {
                    self.loading = false
                    self.failed = true
                    self.onUpdate()
                }
                return
            }
            do {
                let image = try await ImageFetcher.shared.image(for: remote, referer: referer, priority: .visible, force: force)
                await MainActor.run {
                    self.loading = false
                    if let image {
                        self.loaded = image
                        self.failed = false
                        self.waitedLong = false
                        let maxWidth = self.lastLineWidth > 1 ? self.lastLineWidth : ReaderTheme.readerMaxWidth
                        self.displaySize = ArticleImageMetrics.fitted(pixelSize: ArticleImageMetrics.pixelSize(of: image), columnWidth: maxWidth)
                    } else {
                        self.failed = true
                    }
                    self.onUpdate()
                }
            } catch {
                await MainActor.run {
                    self.loading = false
                    self.failed = true
                    self.onUpdate()
                }
            }
        }
    }
}

private enum ArticleBodySegment {
    case text([ArticleBlock])
    case code(ArticleCodeBlock)
    case table(ArticleTableBlock)
    case quote(ArticleRichText)
    case callout(ArticleCalloutStyle, ArticleRichText)
}

struct ArticleStructuredBody: View {
    let typography: ReadingTypography
    let blocks: [ArticleBlock]
    let referer: String
    var onPreviewImage: ((NSImage, String) -> Void)? = nil

    var body: some View {
        let parts = Self.segments(from: blocks)
        return VStack(alignment: .leading, spacing: typography.paragraphSpacing) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let group):
                    if !group.isEmpty {
                        SelectableArticleBody(typography: typography, blocks: group, referer: referer, onPreviewImage: onPreviewImage)
                    }
                case .code(let code):
                    ArticleCodeBlockView(code: code, typography: typography)
                case .table(let table):
                    ArticleTableBlockView(table: table, typography: typography)
                case .quote(let rich):
                    ArticleQuoteBlockView(text: rich, typography: typography, referer: referer)
                case .callout(let style, let rich):
                    ArticleCalloutBlockView(style: style, text: rich, typography: typography, referer: referer)
                }
            }
        }
    }

    private static func segments(from blocks: [ArticleBlock]) -> [ArticleBodySegment] {
        var result: [ArticleBodySegment] = []
        var text: [ArticleBlock] = []
        func flush() {
            if !text.isEmpty {
                result.append(.text(text))
                text = []
            }
        }
        for block in blocks {
            switch block.kind {
            case .code(let code):
                flush()
                result.append(.code(code))
            case .table(let table):
                flush()
                result.append(.table(table))
            case .quote(let rich):
                flush()
                result.append(.quote(rich))
            case .callout(let style, let rich):
                flush()
                result.append(.callout(style, rich))
            default:
                text.append(block)
            }
        }
        flush()
        return result
    }
}

struct ArticleCodeBlockView: View {
    let code: ArticleCodeBlock
    let typography: ReadingTypography

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if showsLanguage {
                    Text(code.language)
                        .font(typography.metaFont)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("复制") {
                    copyText()
                }
                .buttonStyle(.plain)
                .font(typography.metaFont)
                .foregroundStyle(.secondary)
                .help("复制")
            }
            ScrollView(.horizontal, showsIndicators: true) {
                Text(attributed)
                    .textSelection(.enabled)
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: true)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var showsLanguage: Bool {
        let value = code.language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !value.isEmpty && value != "ansi" && value != "plaintext" && value != "text" && value != "plain"
    }

    private var attributed: AttributedString {
        ArticleCodeStyle.attributedString(code: code, typography: typography)
    }

    private func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code.text, forType: .string)
    }
}

struct ArticleTableBlockView: View {
    let table: ArticleTableBlock
    let typography: ReadingTypography

    var body: some View {
        let rows = table.rows.filter { !$0.isEmpty }
        return ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell)
                                .font(table.hasHeader && index == 0 ? typography.bodyFont.weight(.semibold) : typography.bodyFont)
                                .textSelection(.enabled)
                                .frame(minWidth: 88, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .fixedSize(horizontal: true, vertical: true)
                        }
                    }
                    .background(table.hasHeader && index == 0 ? Color.primary.opacity(0.06) : Color.clear)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.12))
                            .frame(height: 1)
                    }
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(.vertical, 2)
    }
}

enum ArticleCodeStyle {
    static func attributedString(code: ArticleCodeBlock, typography: ReadingTypography) -> AttributedString {
        let size = typography.bodyPointSize
        let regular = Font(NSFont.monospacedSystemFont(ofSize: size, weight: .regular))
        let bold = Font(NSFont.monospacedSystemFont(ofSize: size, weight: .semibold))
        if !code.spans.contains(where: { $0.colorHex != nil }) {
            return LightweightSyntax.highlight(code.text, language: code.language, size: size)
        }
        let spans = code.spans.isEmpty ? [ArticleCodeSpan(text: code.text)] : code.spans
        var result = AttributedString()
        result.font = regular
        for span in spans {
            var piece = AttributedString(span.text)
            piece.font = span.isBold ? bold : regular
            if let hex = span.colorHex, let color = color(from: hex) {
                piece.foregroundColor = Color(nsColor: color)
            } else {
                piece.foregroundColor = Color(nsColor: .labelColor)
            }
            result += piece
        }
        return result
    }

    static func color(from raw: String) -> NSColor? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") {
            return hexColor(String(value.dropFirst()))
        }
        if let rgb = rgbColor(value) {
            return rgb
        }
        return hexColor(value)
    }

    private static func rgbColor(_ value: String) -> NSColor? {
        let lower = value.lowercased()
        guard lower.hasPrefix("rgb") else { return nil }
        let nums = lower.split { !$0.isNumber && $0 != "." }.compactMap { Double($0) }
        guard nums.count >= 3 else { return nil }
        let scale: Double = nums[0] > 1 || nums[1] > 1 || nums[2] > 1 ? 255 : 1
        return adjusted(NSColor(srgbRed: nums[0] / scale, green: nums[1] / scale, blue: nums[2] / scale, alpha: 1))
    }

    private static func hexColor(_ hex: String) -> NSColor? {
        var raw = hex
        if raw.count == 3 {
            raw = raw.map { "\($0)\($0)" }.joined()
        }
        guard raw.count == 6, let value = UInt32(raw, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        return adjusted(NSColor(srgbRed: r, green: g, blue: b, alpha: 1))
    }

    private static func adjusted(_ color: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let luma = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if dark, luma < 0.18 {
                return color.blended(withFraction: 0.55, of: .white) ?? color
            }
            if !dark, luma > 0.88 {
                return color.blended(withFraction: 0.45, of: .black) ?? color
            }
            return color
        }
    }
}



struct ArticleQuoteBlockView: View {
    let text: ArticleRichText
    let typography: ReadingTypography
    let referer: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.accentColor.opacity(0.8))
                .frame(width: 2)
            SelectableArticleBody(
                typography: typography,
                blocks: [ArticleBlock(id: UUID(), kind: .quote(text))],
                referer: referer
            )
        }
        .padding(.leading, 2)
        .padding(.vertical, 2)
    }
}

struct ArticleCalloutBlockView: View {
    let style: ArticleCalloutStyle
    let text: ArticleRichText
    let typography: ReadingTypography
    let referer: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 1)
                .fill(tint)
                .frame(width: 2)
            SelectableArticleBody(
                typography: typography,
                blocks: [ArticleBlock(id: UUID(), kind: .callout(style: style, text: text))],
                referer: referer
            )
        }
        .padding(10)
        .background(tint.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var tint: Color {
        switch style {
        case .note: Color.blue
        case .tip: Color.green
        case .warning: Color.orange
        case .important: Color.purple
        case .caution: Color.red
        }
    }
}

/// 记录阅读滚动位置，换字号时按内容高度比例恢复，避免回到篇首或重新加载文章。
struct ReadingScrollPreserver: NSViewRepresentable {
    var token: String
    var resetKey: String = ""

    func makeNSView(context: Context) -> ReadingScrollAnchorView {
        let view = ReadingScrollAnchorView()
        view.token = token
        view.resetKey = resetKey
        return view
    }

    func updateNSView(_ view: ReadingScrollAnchorView, context: Context) {
        view.apply(token: token, resetKey: resetKey)
    }
}

final class ReadingScrollAnchorView: NSView {
    var token = ""
    var resetKey = ""
    private var lastOffset: CGFloat = 0
    private var lastHeight: CGFloat = 0
    private var observing: NSClipView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        startObserving()
        record()
    }

    func apply(token newToken: String, resetKey newResetKey: String) {
        startObserving()
        // 换文章必须回到顶部。只按排版 token 记忆滚动时，上一篇的偏移会带到下一篇，
        // 长文里很小的偏移就会把标题、来源和文首配图顶出可视区，滚动条却仍靠近顶部。
        if resetKey != newResetKey {
            resetKey = newResetKey
            token = newToken
            lastOffset = 0
            lastHeight = 0
            DispatchQueue.main.async { [weak self] in
                self?.scrollToTop()
            }
            return
        }
        if token != newToken {
            let offset = lastOffset
            let height = lastHeight
            token = newToken
            DispatchQueue.main.async { [weak self] in
                self?.restore(offset: offset, height: height)
            }
        } else {
            record()
        }
    }

    private func scrollToTop() {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let document = scroll.documentView
        let flipped = clip.isFlipped || (document?.isFlipped ?? false)
        let y: CGFloat
        if flipped || document == nil {
            y = 0
        } else {
            y = max(0, document!.bounds.maxY - clip.bounds.height)
        }
        clip.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(clip)
        record()
    }

    private func startObserving() {
        guard let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        if observing !== clip {
            if let observing {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: observing)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: clip)
            observing = clip
        }
    }

    @objc private func boundsChanged() {
        record()
    }

    private func record() {
        guard let scroll = enclosingScrollView else { return }
        lastOffset = scroll.documentVisibleRect.origin.y
        lastHeight = scroll.documentView?.bounds.height ?? 0
    }

    private func restore(offset: CGFloat, height: CGFloat) {
        guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
        let newHeight = document.bounds.height
        let y: CGFloat
        if height > 1, newHeight > 1 {
            y = max(0, min(newHeight - scroll.contentView.bounds.height, offset * (newHeight / height)))
        } else {
            y = offset
        }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        record()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

/// 轻量语法着色：只识别注释、字符串、数字和常见关键字，不引入第三方高亮库，也不改写原文。
enum LightweightSyntax {
    static func highlight(_ text: String, language: String, size: CGFloat) -> AttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let result = NSMutableAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: NSColor.labelColor
        ])
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        func paint(_ range: NSRange, color: NSColor) {
            guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= result.length else { return }
            result.addAttribute(.foregroundColor, value: color, range: range)
        }

        let comment = NSColor.secondaryLabelColor
        let string = NSColor.systemOrange
        let number = NSColor.systemTeal
        let keyword = NSColor.systemPurple

        let commentPatterns = [
            #"//[^\n]*"#,
            #"#[^\n]*"#,
            #"/\*[\s\S]*?\*/"#,
            #"(?m)^\s*///[^\n]*"#
        ]
        let stringPattern = #"("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`)"#
        let numberPattern = #"\b(?:0x[0-9A-Fa-f]+|\d+(?:\.\d+)?)\b"#

        if let regex = try? NSRegularExpression(pattern: stringPattern) {
            for match in regex.matches(in: text, range: full) { paint(match.range, color: string) }
        }
        if let regex = try? NSRegularExpression(pattern: numberPattern) {
            for match in regex.matches(in: text, range: full) { paint(match.range, color: number) }
        }
        let words = keywords(for: language)
        if !words.isEmpty {
            let escaped = words.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            if let regex = try? NSRegularExpression(pattern: "\\b(?:\(escaped))\\b") {
                for match in regex.matches(in: text, range: full) { paint(match.range, color: keyword) }
            }
        }
        for pattern in commentPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                for match in regex.matches(in: text, range: full) { paint(match.range, color: comment) }
            }
        }
        return AttributedString(result)
    }

    private static func keywords(for language: String) -> [String] {
        let name = language.lowercased()
        let swift = ["associatedtype", "class", "deinit", "enum", "extension", "fileprivate", "func", "import", "init", "inout", "internal", "let", "open", "operator", "private", "protocol", "public", "rethrows", "static", "struct", "subscript", "typealias", "var", "break", "case", "continue", "default", "defer", "do", "else", "fallthrough", "for", "guard", "if", "in", "repeat", "return", "switch", "where", "while", "as", "Any", "catch", "false", "is", "nil", "super", "self", "Self", "throw", "throws", "true", "try", "async", "await", "some"]
        let python = ["and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif", "else", "except", "False", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "None", "nonlocal", "not", "or", "pass", "raise", "return", "True", "try", "while", "with", "yield"]
        let js = ["async", "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default", "delete", "do", "else", "export", "extends", "false", "finally", "for", "function", "if", "import", "in", "instanceof", "let", "new", "null", "return", "static", "super", "switch", "this", "throw", "true", "try", "typeof", "var", "void", "while", "with", "yield"]
        let go = ["break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough", "for", "func", "go", "goto", "if", "import", "interface", "map", "package", "range", "return", "select", "struct", "switch", "type", "var"]
        let rust = ["as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self", "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while"]
        let c = ["auto", "break", "case", "char", "const", "continue", "default", "do", "double", "else", "enum", "extern", "float", "for", "goto", "if", "inline", "int", "long", "register", "restrict", "return", "short", "signed", "sizeof", "static", "struct", "switch", "typedef", "union", "unsigned", "void", "volatile", "while"]
        let java = ["abstract", "assert", "boolean", "break", "byte", "case", "catch", "class", "const", "continue", "default", "do", "double", "else", "enum", "extends", "final", "finally", "float", "for", "if", "implements", "import", "instanceof", "int", "interface", "long", "native", "new", "package", "private", "protected", "public", "return", "short", "static", "strictfp", "super", "switch", "synchronized", "this", "throw", "throws", "transient", "try", "void", "volatile", "while", "true", "false", "null"]
        let sql = ["SELECT", "FROM", "WHERE", "AND", "OR", "INSERT", "INTO", "UPDATE", "SET", "DELETE", "CREATE", "TABLE", "INDEX", "JOIN", "LEFT", "RIGHT", "INNER", "ON", "AS", "NULL", "NOT", "IN", "IS", "LIKE", "GROUP", "BY", "ORDER", "LIMIT", "VALUES"]
        if name.contains("swift") { return swift }
        if name.contains("python") || name == "py" { return python }
        if name.contains("javascript") || name == "js" || name.contains("typescript") || name == "ts" { return js }
        if name == "go" || name == "golang" { return go }
        if name.contains("rust") { return rust }
        if name == "c" || name.contains("cpp") || name == "c++" || name.contains("objc") { return c }
        if name.contains("java") || name.contains("kotlin") { return java }
        if name.contains("sql") { return sql }
        if name.contains("shell") || name == "bash" || name == "zsh" || name == "sh" {
            return ["if", "then", "else", "fi", "for", "in", "do", "done", "case", "esac", "function", "return", "export", "local"]
        }
        return swift + python + js
    }
}

/// 在当前阅读栏内放大查看图片，不另开窗口。
private struct ArticleImagePreview: View {
    let image: NSImage
    let caption: String
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            VStack(spacing: 12) {
                ScrollView([.horizontal, .vertical], showsIndicators: true) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(
                            width: min(pixelWidth, 1400),
                            height: min(pixelWidth, 1400) * (pixelHeight / max(pixelWidth, 1)),
                            alignment: .center
                        )
                        .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
                        .onTapGesture(perform: onClose)
                        .accessibilityLabel("查看大图")
                }
                .frame(maxWidth: min(pixelWidth, 1400), maxHeight: min(max(pixelHeight, 1), 900))

                if !caption.isEmpty {
                    Text(caption)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.86))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 640)
                }

                Button("关闭预览", action: onClose)
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.18), in: Capsule())
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityAddTraits(.isModal)
        .onExitCommand(perform: onClose)
    }

    private var pixelWidth: CGFloat {
        let widths = image.representations.map { CGFloat($0.pixelsWide) }
        return max(widths.max() ?? image.size.width, 1)
    }

    private var pixelHeight: CGFloat {
        let heights = image.representations.map { CGFloat($0.pixelsHigh) }
        return max(heights.max() ?? image.size.height, 1)
    }
}

