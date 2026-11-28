import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        ReaderSplitView()
            .background(WindowTitleSync(title: appState.currentTitle, hidesSystemTitle: true))
            .searchable(text: $appState.searchText, placement: .toolbar, prompt: appState.selection == .smart(.videos) ? "搜索视频" : "搜索文章")
            .toolbar {
                toolbarContent
            }
            .onAppear {
                appState.startLibrary()
            }
            .onChange(of: appState.searchText) {
                appState.searchTextDidChange()
            }
            .onChange(of: appState.selectedArticleID) {
                appState.noteSelectionChanged()
            }
            .frame(minWidth: 900, minHeight: 560)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                appState.toggleSidebar()
            } label: {
                Label("折叠侧边栏", systemImage: "sidebar.left")
            }
            .help("展开或折叠为迷你侧边栏")
        }

        ToolbarItem(placement: .navigation) {
            Button {
                appState.presentImportLink()
            } label: {
                Label("导入链接", systemImage: "plus")
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .help("导入文章或视频链接")
        }

        ToolbarItem(placement: .navigation) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(appState.currentTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let toolbarListStatus {
                    Text(toolbarListStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                appState.refresh()
            } label: {
                if appState.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
            }
            .help("刷新订阅源")
            .disabled(appState.isRefreshing)

            Button {
                appState.toggleUnread()
            } label: {
                Label(
                    appState.selectedArticle?.isUnread == true ? "标记为已读" : "标记为未读",
                    systemImage: appState.selectedArticle?.isUnread == true ? "envelope.open" : "envelope.badge"
                )
            }
            .help(appState.selectedArticle?.isUnread == true ? "标记为已读" : "标记为未读")
            .disabled(appState.selectedArticle == nil)

            Button {
                appState.toggleStar()
            } label: {
                Label(
                    appState.selectedArticle?.isStarred == true ? "取消收藏" : "收藏",
                    systemImage: appState.selectedArticle?.isStarred == true ? "star.fill" : "star"
                )
            }
            .help(appState.selectedArticle?.isStarred == true ? "取消收藏" : "收藏")
            .disabled(appState.selectedArticle == nil)

            Button {
                appState.toggleLater()
            } label: {
                Label(
                    appState.selectedArticle?.isLater == true ? "从稍后阅读移除" : "稍后阅读",
                    systemImage: appState.selectedArticle?.isLater == true ? "clock.fill" : "clock"
                )
            }
            .help(appState.selectedArticle?.isLater == true ? "从稍后阅读移除" : "加入稍后阅读")
            .disabled(appState.selectedArticle == nil)

            ReadingAppearanceButton()
        }

        if let hint = appState.refreshHint {
            ToolbarItem(placement: .status) {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    /// 与原先列表头部同一套计数：有未读则显示「N 篇未读」，否则显示「N 篇」；空列表不显示。
    private var toolbarListStatus: String? {
        if case .smart(.videos) = appState.selection {
            return nil
        }
        let total = appState.visibleArticles.count
        let unread = appState.visibleArticles.reduce(0) { $0 + ($1.isUnread ? 1 : 0) }
        guard total > 0 else { return nil }
        return unread > 0 ? "\(unread) 篇未读" : "\(total) 篇"
    }
}

#Preview {
    ContentView()
        .environment(AppState())
        .frame(width: 1280, height: 800)
}
