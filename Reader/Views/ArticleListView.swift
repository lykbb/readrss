import AppKit
import SwiftUI

/// 文章列表显示模式。两种模式复用同一行组件，各自对应一套轻量布局参数与统一行高。
enum ArticleListDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case compact
    case excerpt

    static let defaultsKey = "articleListDisplayMode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: "简洁"
        case .excerpt: "摘要"
        }
    }

    var showsExcerpt: Bool { self == .excerpt }

    var layout: ArticleListLayout {
        switch self {
        case .compact: .compact
        case .excerpt: .excerpt
        }
    }
}

struct ArticleListView: View {
    @Environment(AppState.self) private var appState
    @AppStorage(ArticleListDisplayMode.defaultsKey) private var displayModeRaw = ArticleListDisplayMode.compact.rawValue
    @State private var firstVisibleArticleID: UUID?

    private var displayMode: ArticleListDisplayMode {
        ArticleListDisplayMode(rawValue: displayModeRaw) ?? .compact
    }

    var body: some View {
        @Bindable var appState = appState
        Group {
                if case .smart(.notes) = appState.selection {
                    EmptyPane(message: "笔记功能将在后续版本提供")
                } else if appState.visibleArticles.isEmpty {
                    EmptyPane(message: appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "这个列表里还没有文章"
                        : "未找到相关文章")
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(appState.visibleArticles) { article in
                                    ArticleRow(
                                        article: article,
                                        feed: appState.feed(for: article.feedID),
                                        isSelected: article.id == appState.selectedArticleID,
                                        layout: displayMode.layout,
                                        showsSeparator: showsSeparator(after: article),
                                        calendarDay: appState.calendarDay
                                    )
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        appState.selectedArticleID = article.id
                                    }
                                    .contextMenu {
                                        articleMenu(article)
                                    }
                                    .id(article.id)
                                    .background {
                                        GeometryReader { geo in
                                            Color.clear.preference(
                                                key: ArticleListMinYKey.self,
                                                value: [ArticleListMinY(id: article.id, minY: geo.frame(in: .named("articleList")).minY)]
                                            )
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                        }
                        .coordinateSpace(name: "articleList")
                        .focusable()
                        .focusEffectDisabled()
                        .onMoveCommand { direction in
                            moveSelection(direction)
                            if let id = appState.selectedArticleID {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                        .onPreferenceChange(ArticleListMinYKey.self) { values in
                            firstVisibleArticleID = values
                                .filter { $0.minY >= -1 }
                                .min(by: { $0.minY < $1.minY })?
                                .id
                        }
                        .onChange(of: displayModeRaw) { _, _ in
                            restoreListPosition(proxy)
                        }
                        .onChange(of: appState.listStabilityToken) { _, _ in
                            restoreListPosition(proxy)
                        }
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func restoreListPosition(_ proxy: ScrollViewProxy) {
        let anchor = firstVisibleArticleID ?? appState.selectedArticleID
        // 插入新文章或切换行高时，滚回原先最先可见的条目，避免列表跳到顶部。
        if let anchor {
            DispatchQueue.main.async {
                proxy.scrollTo(anchor, anchor: .top)
            }
        }
    }

    private func showsSeparator(after article: Article) -> Bool {
        let articles = appState.visibleArticles
        guard let index = articles.firstIndex(where: { $0.id == article.id }),
              index < articles.count - 1 else { return false }
        if article.id == appState.selectedArticleID { return false }
        if articles[index + 1].id == appState.selectedArticleID { return false }
        return true
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        let articles = appState.visibleArticles
        guard !articles.isEmpty else { return }
        let current = appState.selectedArticleID.flatMap { id in articles.firstIndex(where: { $0.id == id }) }
        let next: Int?
        switch direction {
        case .up:
            next = current.map { max(0, $0 - 1) } ?? 0
        case .down:
            next = current.map { min(articles.count - 1, $0 + 1) } ?? 0
        default:
            next = nil
        }
        if let next {
            appState.selectedArticleID = articles[next].id
        }
    }

    @ViewBuilder
    private func articleMenu(_ article: Article) -> some View {
        Button(article.isUnread ? "标记为已读" : "标记为未读") {
            appState.toggleUnread(id: article.id)
        }
        Button(article.isStarred ? "取消收藏" : "收藏") {
            appState.toggleStar(id: article.id)
        }
        Button(article.isLater ? "从稍后阅读移除" : "加入稍后阅读") {
            appState.toggleLater(id: article.id)
        }
        Divider()
        Button("复制标题") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(article.title, forType: .string)
        }
        Button("在浏览器中打开") {
            if let url = URL(string: article.url), !article.url.isEmpty {
                NSWorkspace.shared.open(url)
            }
        }
        .disabled(article.url.isEmpty)
    }
}

private struct ArticleListMinY: Equatable {
    var id: UUID
    var minY: CGFloat
}

private struct ArticleListMinYKey: PreferenceKey {
    static let defaultValue: [ArticleListMinY] = []

    static func reduce(value: inout [ArticleListMinY], nextValue: () -> [ArticleListMinY]) {
        value.append(contentsOf: nextValue())
    }
}

struct ArticleRow: View {
    let article: Article
    let feed: Feed?
    let isSelected: Bool
    var layout: ArticleListLayout
    var showsSeparator: Bool = true
    var calendarDay: Date = .now

    @Environment(\.controlActiveState) private var controlActiveState

    private var inverted: Bool {
        isSelected && controlActiveState == .key
    }

    private var separatorLeadingInset: CGFloat {
        layout.rowHorizontalPadding
            + layout.unreadDotSize
            + layout.unreadToLogoSpacing
            + layout.logoSize
            + layout.logoTextSpacing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            UnreadDot(isUnread: article.isUnread, inverted: inverted)
                .frame(width: layout.unreadDotSize, height: layout.unreadDotSize)

            logo
                .padding(.leading, layout.unreadToLogoSpacing)

            VStack(alignment: .leading, spacing: layout.textStackSpacing) {
                Text(article.title)
                    .font(.system(size: layout.titleSize, weight: .semibold))
                    .foregroundStyle(inverted ? Color.white : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, minHeight: layout.titleLineHeight, maxHeight: layout.titleLineHeight, alignment: .leading)
                    .help(article.title)

                if layout.showsExcerpt {
                    Text(article.listExcerpt)
                        .font(.system(size: layout.excerptSize, weight: .regular))
                        .foregroundStyle(inverted ? Color.white.opacity(0.8) : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, minHeight: layout.excerptLineHeight, maxHeight: layout.excerptLineHeight, alignment: .leading)
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(feed?.title ?? "")
                        .font(.system(size: layout.metaSize, weight: .regular))
                        .foregroundStyle(inverted ? Color.white.opacity(0.86) : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(DisplayDate.list(article.publishedAt, now: calendarDay))
                        .font(.system(size: layout.metaSize, weight: .regular))
                        .foregroundStyle(inverted ? Color.white.opacity(0.86) : Color.secondary)
                        .lineLimit(1)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .frame(maxWidth: .infinity, minHeight: layout.metaLineHeight, maxHeight: layout.metaLineHeight, alignment: .leading)
            }
            .padding(.leading, layout.logoTextSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, layout.rowHorizontalPadding)
        .padding(.vertical, layout.rowVerticalPadding)
        .frame(maxWidth: .infinity, minHeight: layout.rowHeight, maxHeight: layout.rowHeight, alignment: .center)
        .background {
            RoundedRectangle(cornerRadius: layout.rowCorner, style: .continuous)
                .fill(isSelected ? Color.accentColor : Color.clear)
        }
        .contentShape(RoundedRectangle(cornerRadius: layout.rowCorner, style: .continuous))
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: ReaderTheme.listHairline)
                    .padding(.leading, separatorLeadingInset)
                    .padding(.trailing, layout.rowHorizontalPadding)
            }
        }
        .animation(.easeInOut(duration: 0.14), value: isSelected)
        .animation(.easeInOut(duration: 0.14), value: article.isUnread)
    }

    @ViewBuilder
    private var logo: some View {
        Group {
            if let feed {
                SourceBadge(feed: feed, size: layout.logoSize)
            } else {
                Color.clear
            }
        }
        .frame(width: layout.logoSize, height: layout.logoSize)
    }
}
