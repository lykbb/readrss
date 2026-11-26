import AppKit
import SwiftUI

@main
struct ReaderApp: App {
    @State private var appState = AppState()
    @AppStorage("appearance") private var appearanceRaw = AppearancePreference.system.rawValue

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appState)
                .preferredColorScheme(resolvedScheme)
                .onAppear {
                    applyLaunchAppearance()
                    NSApp.activate()
                    LaunchScreenshot.captureIfRequested(appState: appState, scheme: resolvedScheme)
                }
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            ReaderCommands(appState: appState)
        }

        Settings {
            SettingsView()
        }
    }

    private var resolvedScheme: ColorScheme? {
        if CommandLine.arguments.contains("--appearance-light") { return .light }
        if CommandLine.arguments.contains("--appearance-dark") { return .dark }
        return AppearancePreference(rawValue: appearanceRaw)?.colorScheme
    }

    private func applyLaunchAppearance() {
        if CommandLine.arguments.contains("--appearance-light") {
            NSApp.appearance = NSAppearance(named: .aqua)
        } else if CommandLine.arguments.contains("--appearance-dark") {
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

struct ReaderCommands: Commands {
    @Bindable var appState: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("添加订阅源…") {}
                .disabled(true)
            Button("导入文章链接…") {}
                .disabled(true)
        }

        CommandMenu("阅读") {
            Button("刷新") {
                appState.refresh()
            }
            .keyboardShortcut("r", modifiers: .command)

            Divider()

            Button(appState.selectedArticle?.isUnread == true ? "标记为已读" : "标记为未读") {
                appState.toggleUnread()
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(appState.selectedArticle == nil)

            Button(appState.selectedArticle?.isStarred == true ? "取消收藏" : "收藏") {
                appState.toggleStar()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(appState.selectedArticle == nil)

            Button(appState.selectedArticle?.isLater == true ? "从稍后阅读移除" : "加入稍后阅读") {
                appState.toggleLater()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(appState.selectedArticle == nil)

            Divider()

            Button("将此列表标为已读") {
                appState.markAllVisibleRead()
            }
        }

        CommandGroup(after: .sidebar) {
            ForEach(SmartList.allCases) { list in
                Button(list.title) {
                    appState.select(.smart(list))
                }
                .keyboardShortcut(list.shortcutKey, modifiers: .command)
            }
        }
    }
}

/// A 阶段截图辅助。系统截屏需要屏幕录制权限，这里改用同一套界面视图做离屏渲染。
enum LaunchScreenshot {
    @MainActor
    static func captureIfRequested(appState: AppState, scheme: ColorScheme?) {
        let jobs = requestedShots(defaultScheme: scheme ?? .light)
        guard !jobs.isEmpty else { return }
        let shouldQuit = CommandLine.arguments.contains("--quit-after-screenshot")
        Task { @MainActor in
            appState.startLibrary()
            let deadline = Date().addingTimeInterval(240)
            while Date() < deadline {
                if appState.isLibraryReady && !appState.isRefreshing {
                    try? await Task.sleep(for: .milliseconds(500))
                    if appState.isLibraryReady && !appState.isRefreshing { break }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            appState.revealSelectedArticle()
            try? await Task.sleep(for: .milliseconds(400))
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            appState.writeRefreshReport(to: folder.appendingPathComponent("refresh-report.json"))
            FileHandle.standardError.write(Data("refresh report written\n".utf8))
            for job in jobs {
                do {
                    let url = try render(appState: appState, scheme: job.scheme, name: job.name)
                    FileHandle.standardError.write(Data("screenshot written: \(url.path)\n".utf8))
                } catch {
                    FileHandle.standardError.write(Data("screenshot failed: \(error)\n".utf8))
                }
            }
            if shouldQuit {
                NSApp.terminate(nil)
            }
        }
    }

    private static func requestedShots(defaultScheme: ColorScheme) -> [(scheme: ColorScheme, name: String)] {
        var jobs: [(ColorScheme, String)] = []
        if let index = CommandLine.arguments.firstIndex(of: "--screenshot-light"),
           CommandLine.arguments.indices.contains(index + 1) {
            jobs.append((.light, CommandLine.arguments[index + 1]))
        }
        if let index = CommandLine.arguments.firstIndex(of: "--screenshot-dark"),
           CommandLine.arguments.indices.contains(index + 1) {
            jobs.append((.dark, CommandLine.arguments[index + 1]))
        }
        if jobs.isEmpty,
           let index = CommandLine.arguments.firstIndex(of: "--screenshot-name"),
           CommandLine.arguments.indices.contains(index + 1) {
            jobs.append((defaultScheme, CommandLine.arguments[index + 1]))
        }
        return jobs
    }

    @MainActor
    private static func render(appState: AppState, scheme: ColorScheme, name: String) throws -> URL {
        NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let renderer = ImageRenderer(
            content: SnapshotScene(scheme: scheme)
                .environment(appState)
                .environment(\.colorScheme, scheme)
        )
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(width: 1280, height: 800)
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else {
            throw ScreenshotError.noPNG
        }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    enum ScreenshotError: Error {
        case noPNG
    }
}

/// 仅用于 A 阶段设计确认图。不用 List，避免离屏渲染时被系统替换成占位图。
struct SnapshotScene: View {
    var scheme: ColorScheme

    var body: some View {
        VStack(spacing: 0) {
            snapshotChrome
            Divider()
            HStack(alignment: .top, spacing: 0) {
                SnapshotSidebar()
                    .frame(width: 220)
                    .frame(maxHeight: .infinity, alignment: .top)
                Divider()
                SnapshotArticleList()
                    .frame(width: 340)
                    .frame(maxHeight: .infinity, alignment: .top)
                Divider()
                SnapshotReader()
            }
        }
        .frame(width: 1280, height: 800)
        .preferredColorScheme(scheme)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.35 : 0.12), lineWidth: 1)
        )
    }

    private var snapshotChrome: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(Color(red: 0.99, green: 0.38, blue: 0.35))
                Circle().fill(Color(red: 1.0, green: 0.75, blue: 0.18))
                Circle().fill(Color(red: 0.21, green: 0.79, blue: 0.35))
            }
            .frame(width: 52, height: 12)
            .padding(.leading, 8)

            Image(systemName: "sidebar.left")
                .foregroundStyle(.secondary)

            SnapshotChromeTitle()
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 12)

            Image(systemName: "arrow.clockwise")
            Image(systemName: "envelope.open")
            Image(systemName: "star")
            Image(systemName: "clock")

            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                Text("搜索文章")
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.7), in: Capsule())
            .padding(.trailing, 10)
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .frame(height: 48)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct SnapshotChromeTitle: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Text(appState.currentTitle)
    }
}

private struct SnapshotSidebar: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                    sectionTitle("资料库")
                    ForEach(SmartList.allCases) { list in
                        row(
                            title: list.title,
                            symbol: list.symbolName,
                            count: appState.count(for: .smart(list)),
                            hideZero: false,
                            selected: appState.selection == .smart(list)
                        )
                    }
                    sectionTitle("订阅源")
                    ForEach(appState.folders) { folder in
                        row(
                            title: folder.name,
                            symbol: "folder",
                            count: appState.unreadCount(forFolder: folder.id),
                            hideZero: true,
                            selected: appState.selection == .folder(folder.id)
                        )
                        ForEach(appState.feeds(in: folder.id)) { feed in
                            feedRow(feed, selected: appState.selection == .feed(feed.id))
                        }
                    }
                    ForEach(appState.ungroupedFeeds) { feed in
                        feedRow(feed, selected: appState.selection == .feed(feed.id), indented: false)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            Divider()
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
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    private func row(title: String, symbol: String, count: Int, hideZero: Bool, selected: Bool) -> some View {
        HStack {
            Label(title, systemImage: symbol)
                .font(.system(size: 13))
                .labelStyle(.titleAndIcon)
            Spacer(minLength: 6)
            if count > 0 || !hideZero, count > 0 {
                Text("\(count)")
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
            }
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor)
            }
        }
    }

    private func feedRow(_ feed: Feed, selected: Bool, indented: Bool = true) -> some View {
        HStack(spacing: 8) {
            SourceBadge(feed: feed)
            Text(feed.title)
                .font(.system(size: 13))
                .lineLimit(1)
            if feed.lastError != nil {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? Color.white.opacity(0.9) : Color.secondary)
            }
            Spacer(minLength: 6)
            let unread = appState.unreadCount(forFeed: feed.id)
            if unread > 0 {
                Text("\(unread)")
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(selected ? Color.white.opacity(0.9) : Color.secondary)
            }
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.leading, indented ? 16 : 8)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor)
            }
        }
    }
}

private struct SnapshotArticleList: View {
    @Environment(AppState.self) private var appState
    @AppStorage("showExcerpt") private var showExcerpt = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(appState.currentTitle)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Divider()
            if case .smart(.notes) = appState.selection {
                EmptyPane(message: "笔记功能将在后续版本提供")
            } else if appState.visibleArticles.isEmpty {
                EmptyPane(message: "这个列表里还没有文章")
            } else {
                VStack(spacing: 0) {
                        ForEach(Array(appState.visibleArticles.prefix(10))) { article in
                            ArticleRow(
                                article: article,
                                feed: appState.feed(for: article.feedID),
                                isSelected: article.id == appState.selectedArticleID,
                                showExcerpt: showExcerpt
                            )
                            .padding(.horizontal, 8)
                            .padding(.vertical, ReaderTheme.listRowVerticalPadding)
                            .background {
                                if article.id == appState.selectedArticleID {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color.accentColor)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
            }
        }
    }
}

private struct SnapshotReader: View {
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
                    ForEach(Array(article.blocks.prefix(8))) { block in
                        blockView(block)
                    }
                }
            }
            .frame(maxWidth: ReaderTheme.readerMaxWidth, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.top, 24)
            .padding(.bottom, 24)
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
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let text):
            Text(text)
                .font(.system(size: size.bodyPointSize, design: fontStyle.design))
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
        case .image(_, let caption):
            SnapshotImageBlock(caption: caption)
        }
    }
}

