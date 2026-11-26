import AppKit
import SwiftUI

struct ArticleListView: View {
    @Environment(AppState.self) private var appState
    @AppStorage("showExcerpt") private var showExcerpt = true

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
                List(appState.visibleArticles, selection: $appState.selectedArticleID) { article in
                    ArticleRow(
                        article: article,
                        feed: appState.feed(for: article.feedID),
                        isSelected: article.id == appState.selectedArticleID,
                        showExcerpt: showExcerpt
                    )
                    .tag(article.id)
                    .listRowInsets(EdgeInsets(top: ReaderTheme.listRowVerticalPadding, leading: 8, bottom: ReaderTheme.listRowVerticalPadding, trailing: 10))
                    .listRowSeparator(.hidden)
                    .listRowBackground(rowBackground(isSelected: article.id == appState.selectedArticleID))
                    .contextMenu {
                        articleMenu(article)
                    }
                }
                .listStyle(.plain)
                .alternatingRowBackgrounds(.disabled)
            }
        }
        .navigationTitle(appState.currentTitle)
    }

    @ViewBuilder
    private func rowBackground(isSelected: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.accentColor)
        } else {
            Color.clear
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

struct ArticleRow: View {
    let article: Article
    let feed: Feed?
    let isSelected: Bool
    var showExcerpt: Bool

    @Environment(\.controlActiveState) private var controlActiveState

    private var inverted: Bool {
        isSelected && controlActiveState == .key
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            UnreadDot(isUnread: article.isUnread, inverted: inverted)
                .padding(.top, 6)

            if let feed {
                SourceBadge(feed: feed)
                    .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(article.title)
                    .font(.system(size: 13.5, weight: article.isUnread ? .semibold : .regular))
                    .foregroundStyle(inverted ? Color.white : Color.primary)
                    .lineLimit(2)

                Text(metaLine)
                    .font(.system(size: 11.5))
                    .foregroundStyle(inverted ? Color.white.opacity(0.86) : Color.secondary)
                    .lineLimit(1)

                if showExcerpt, !article.excerpt.isEmpty {
                    Text(article.excerpt)
                        .font(.system(size: 12))
                        .foregroundStyle(inverted ? Color.white.opacity(0.8) : Color.secondary)
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.vertical, 1)
    }

    private var metaLine: String {
        let source = feed?.title ?? ""
        let time = DisplayDate.list(article.publishedAt)
        if source.isEmpty { return time }
        return "\(source)  ·  \(time)"
    }
}
