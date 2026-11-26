import SwiftUI

struct ArticleReaderView: View {
    @Environment(AppState.self) private var appState
    @AppStorage("readingFont") private var readingFontRaw = ReadingFontStyle.serif.rawValue
    @AppStorage("readingSize") private var readingSizeRaw = ReadingSize.medium.rawValue

    private var fontStyle: ReadingFontStyle {
        ReadingFontStyle(rawValue: readingFontRaw) ?? .serif
    }

    private var size: ReadingSize {
        ReadingSize(rawValue: readingSizeRaw) ?? .medium
    }

    var body: some View {
        if let article = appState.selectedArticle {
            let feed = appState.feed(for: article.feedID)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Spacer(minLength: 0)
                        ReadingModeControl()
                    }
                    .padding(.bottom, 20)

                    Text(article.title)
                        .font(.system(size: size.titlePointSize, weight: .semibold, design: fontStyle.design))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(metaLine(article, feed: feed))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .padding(.bottom, 16)

                    VStack(alignment: .leading, spacing: size.paragraphSpacing) {
                        ForEach(article.blocks) { block in
                            blockView(block)
                        }
                    }
                }
                .frame(maxWidth: ReaderTheme.readerMaxWidth, alignment: .topLeading)
                .padding(.horizontal, ReaderTheme.readerHorizontalPadding)
                .padding(.top, ReaderTheme.readerTopPadding)
                .padding(.bottom, 56)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .defaultScrollAnchor(.top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor))
        } else {
            EmptyPane(message: "选择一篇文章开始阅读")
                .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func metaLine(_ article: Article, feed: Feed?) -> String {
        var parts: [String] = []
        if !article.author.isEmpty { parts.append(article.author) }
        if let feed { parts.append(feed.title) }
        parts.append(DisplayDate.reader(article.publishedAt))
        return parts.joined(separator: "  ·  ")
    }

    @ViewBuilder
    private func blockView(_ block: ArticleBlock) -> some View {
        switch block.kind {
        case .cover(let cover):
            MockCoverView(cover: cover)
                .padding(.bottom, 6)
        case .heading(let text):
            Text(text)
                .font(.system(size: size.headingPointSize, weight: .semibold, design: fontStyle.design))
                .foregroundStyle(.primary)
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let text):
            Text(text)
                .font(.system(size: size.bodyPointSize, design: fontStyle.design))
                .foregroundStyle(.primary)
                .lineSpacing(size.lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
        case .quote(let text):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.secondary.opacity(0.6))
                    .frame(width: 2)
                Text(text)
                    .font(.system(size: size.bodyPointSize, design: fontStyle.design))
                    .foregroundStyle(.secondary)
                    .lineSpacing(size.lineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 4)
        case .bullets(let items):
            VStack(alignment: .leading, spacing: size.paragraphSpacing - 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•")
                            .font(.system(size: size.bodyPointSize, design: fontStyle.design))
                        Text(item)
                            .font(.system(size: size.bodyPointSize, design: fontStyle.design))
                            .lineSpacing(size.lineSpacing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .image(let url, let caption):
            ArticleImageBlock(url: url, caption: caption)
        }
    }
}
