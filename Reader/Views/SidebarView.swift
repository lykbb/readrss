import SwiftUI

struct SidebarView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        List(selection: selectionBinding) {
            Section("资料库") {
                ForEach(SmartList.allCases) { list in
                    Label {
                        countLabel(list.title, count: appState.count(for: .smart(list)))
                    } icon: {
                        Image(systemName: list.symbolName)
                    }
                    .tag(SidebarItem.smart(list))
                }
            }

            Section("订阅源") {
                ForEach(appState.folders) { folder in
                    Label {
                        countLabel(folder.name, count: appState.unreadCount(forFolder: folder.id), zeroHidden: true)
                    } icon: {
                        Image(systemName: "folder")
                    }
                    .tag(SidebarItem.folder(folder.id))
                    .contextMenu {
                        Button("刷新此文件夹") {
                            appState.refresh(only: appState.feeds(in: folder.id).map(\.id))
                        }
                    }

                    ForEach(appState.feeds(in: folder.id)) { feed in
                        feedRow(feed)
                            .padding(.leading, 8)
                            .tag(SidebarItem.feed(feed.id))
                            .contextMenu {
                                feedMenu(feed)
                            }
                    }
                }

                ForEach(appState.ungroupedFeeds) { feed in
                    feedRow(feed)
                        .tag(SidebarItem.feed(feed.id))
                        .contextMenu {
                            feedMenu(feed)
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 7) {
                Circle()
                    .fill(ReaderTheme.brandOrange)
                    .frame(width: 8, height: 8)
                Text("阅读器")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .overlay(alignment: .top) {
                Divider()
            }
        }
    }

    private var selectionBinding: Binding<SidebarItem?> {
        Binding(
            get: { appState.selection },
            set: { item in
                if let item {
                    appState.select(item)
                }
            }
        )
    }

    private func countLabel(_ title: String, count: Int, zeroHidden: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            if count > 0 || !zeroHidden {
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    private func feedRow(_ feed: Feed) -> some View {
        HStack(spacing: 8) {
            SourceBadge(feed: feed)
            Text(feed.title)
                .lineLimit(1)
            if feed.lastError != nil {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                    .help(feed.lastError ?? "刷新失败")
            }
            Spacer(minLength: 8)
            let unread = appState.unreadCount(forFeed: feed.id)
            if unread > 0 {
                Text("\(unread)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private func feedMenu(_ feed: Feed) -> some View {
        Button("刷新") {
            appState.refresh(only: [feed.id])
        }
        if let error = feed.lastError, !error.isEmpty {
            Text(error)
        }
        Button("编辑…") {}
            .disabled(true)
        Button("取消订阅…") {}
            .disabled(true)
    }
}
