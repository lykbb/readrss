import AppKit
import SwiftUI

/// 文章列表显示模式。两种模式复用同一行组件，各自使用独立的统一行高。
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
        VStack(spacing: 0) {
            listHeader
            Divider()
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
                                        showExcerpt: displayMode.showsExcerpt,
                                        showsSeparator: showsSeparator(after: article)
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
                            let anchor = firstVisibleArticleID ?? appState.selectedArticleID
                            // 选中项不变；行高切换后再滚回切换前最先可见的条目，避免列表跳回顶部。
                            if let anchor {
                                DispatchQueue.main.async {
                                    proxy.scrollTo(anchor, anchor: .top)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var listHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(appState.currentTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                let total = appState.visibleArticles.count
                let unread = appState.visibleArticles.reduce(0) { $0 + ($1.isUnread ? 1 : 0) }
                if total > 0 {
                    Text(unread > 0 ? "\(unread) 篇未读" : "\(total) 篇")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
    var showExcerpt: Bool
    var showsSeparator: Bool = true

    @Environment(\.controlActiveState) private var controlActiveState

    private var inverted: Bool {
        isSelected && controlActiveState == .key
    }

    private var rowHeight: CGFloat {
        ReaderTheme.listRowHeight(showsExcerpt: showExcerpt)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            UnreadDot(isUnread: article.isUnread, inverted: inverted)
                .padding(.top, unreadDotTopPadding)
                .frame(width: ReaderTheme.unreadDot, alignment: .top)

            VStack(alignment: .leading, spacing: ReaderTheme.listRowMetaSpacing) {
                HStack(alignment: .top, spacing: 8) {
                    logo
                    VStack(alignment: .leading, spacing: ReaderTheme.listRowInnerSpacing) {
                        Text(article.title)
                            .font(.system(size: ReaderTheme.listTitleSize, weight: article.isUnread ? .semibold : .regular))
                            .foregroundStyle(inverted ? Color.white : Color.primary)
                            .lineLimit(ReaderTheme.listRowTitleLines)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: ReaderTheme.listTitleBlockHeight, maxHeight: ReaderTheme.listTitleBlockHeight, alignment: .topLeading)

                        if showExcerpt {
                            Text(article.listExcerpt)
                                .font(.system(size: ReaderTheme.listExcerptSize))
                                .foregroundStyle(inverted ? Color.white.opacity(0.8) : Color.secondary)
                                .lineLimit(ReaderTheme.listRowExcerptLines)
                                .truncationMode(.tail)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: ReaderTheme.listExcerptBlockHeight, maxHeight: ReaderTheme.listExcerptBlockHeight, alignment: .topLeading)
                        }
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(feed?.title ?? "")
                        .font(.system(size: ReaderTheme.listMetaSize))
                        .foregroundStyle(inverted ? Color.white.opacity(0.86) : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, minHeight: ReaderTheme.listMetaLineHeight, alignment: .leading)
                    Text(DisplayDate.list(article.publishedAt))
                        .font(.system(size: ReaderTheme.listMetaSize))
                        .foregroundStyle(inverted ? Color.white.opacity(0.86) : Color.secondary)
                        .lineLimit(1)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .frame(height: ReaderTheme.listMetaLineHeight, alignment: .center)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, ReaderTheme.listRowVerticalPadding)
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: ReaderTheme.listRowCorner, style: .continuous)
                .fill(isSelected ? Color.accentColor : Color.clear)
        }
        .contentShape(RoundedRectangle(cornerRadius: ReaderTheme.listRowCorner, style: .continuous))
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 1)
                    .padding(.leading, 8 + ReaderTheme.unreadDot + 8)
                    .padding(.trailing, 8)
            }
        }
        .animation(.easeInOut(duration: 0.14), value: isSelected)
        .animation(.easeInOut(duration: 0.14), value: article.isUnread)
    }

    @ViewBuilder
    private var logo: some View {
        Group {
            if let feed {
                SourceBadge(feed: feed)
            } else {
                Color.clear
            }
        }
        .frame(width: ReaderTheme.sourceBadge, height: ReaderTheme.sourceBadge, alignment: .top)
    }

    /// 未读点与标题首行/来源 Logo 光学对齐，各行位置一致。
    private var unreadDotTopPadding: CGFloat {
        max(0, (ReaderTheme.sourceBadge - ReaderTheme.unreadDot) / 2)
    }
}
