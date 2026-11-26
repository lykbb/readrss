import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        NavigationSplitView(columnVisibility: $appState.columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: ReaderTheme.sidebarMin, ideal: ReaderTheme.sidebarIdeal, max: ReaderTheme.sidebarMax)
        } detail: {
            NavigationSplitView {
                ArticleListView()
                    .navigationSplitViewColumnWidth(min: ReaderTheme.listMin, ideal: ReaderTheme.listIdeal, max: ReaderTheme.listMax)
            } detail: {
                ArticleReaderView()
                    .navigationSplitViewColumnWidth(min: ReaderTheme.readerMin, ideal: 720)
            }
        }
        .searchable(text: $appState.searchText, placement: .toolbar, prompt: "搜索文章")
        .toolbar {
            toolbarContent
        }
        .onAppear {
            appState.columnVisibility = .all
            appState.startLibrary()
        }
        .onChange(of: appState.searchText) {
            appState.revealSelectedArticle()
        }
        .onChange(of: appState.selectedArticleID) {
            appState.noteSelectionChanged()
        }
        .frame(minWidth: 900, minHeight: 560)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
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
        }

        if let hint = appState.refreshHint {
            ToolbarItem(placement: .status) {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(AppState())
        .frame(width: 1280, height: 800)
}
