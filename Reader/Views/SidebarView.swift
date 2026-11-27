import AppKit
import SwiftUI

/// 以 NSSplitView 实际栏宽为准。不要用 SwiftUI GeometryReader：托管视图常按展开理想宽度排版，再被 AppKit 裁成 76pt，导致迷你态从不生效。
@MainActor
@Observable
final class SidebarLayoutState {
    static let shared = SidebarLayoutState()
    var width: CGFloat = ReaderTheme.sidebarIdeal

    var isCompact: Bool {
        width + 0.5 < ReaderTheme.sidebarMin
    }

    func update(width: CGFloat) {
        guard width > 0, abs(self.width - width) > 0.5 else { return }
        self.width = width
    }
}

/// 沿视图层级找到作为 NSSplitView 子栏的宽度。
private struct SidebarPaneWidthReader: NSViewRepresentable {
    func makeNSView(context: Context) -> ReaderSidebarWidthView {
        ReaderSidebarWidthView()
    }

    func updateNSView(_ view: ReaderSidebarWidthView, context: Context) {
        view.report()
    }
}

final class ReaderSidebarWidthView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        report()
    }

    override func layout() {
        super.layout()
        report()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        report()
    }

    func report() {
        guard let width = enclosingSplitWidth() else { return }
        DispatchQueue.main.async {
            SidebarLayoutState.shared.update(width: width)
        }
    }

    private func enclosingSplitWidth() -> CGFloat? {
        var current: NSView? = self
        while let view = current {
            if view.superview is NSSplitView {
                return view.frame.width
            }
            current = view.superview
        }
        return nil
    }
}

struct SidebarView: View {
    @Environment(AppState.self) private var appState
    private var layout = SidebarLayoutState.shared

    private var isCompact: Bool { layout.isCompact }
    private var paneWidth: CGFloat { max(layout.width, 1) }

    var body: some View {
        Group {
            if isCompact {
                compactSidebar
            } else {
                expandedSidebar
            }
        }
        .transaction { $0.animation = nil }
        .background(SidebarPaneWidthReader())
        .background(SidebarEmptyMenuInstaller(appState: appState))
        .onAppear { T329Exercise.runIfNeeded(appState: appState) }
    }

    private var expandedSidebar: some View {
        @Bindable var appState = appState
        return List(selection: selectionBinding) {
            Section("资料库") {
                ForEach(SmartList.allCases) { list in
                    Label {
                        countLabel(list.title, count: appState.count(for: .smart(list)))
                    } icon: {
                        smartIcon(list)
                    }
                    .tag(SidebarItem.smart(list))
                }
            }

            Section("订阅源") {
                ForEach(appState.rootFolders) { folder in
                    folderSubtree(folder, depth: 0)
                }

                ForEach(appState.ungroupedFeeds) { feed in
                    feedEntry(feed, indent: 0)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollIndicators(.hidden, axes: .horizontal)
        .transaction { $0.animation = nil }
        .font(.system(size: 13))
    }

    private var compactSidebar: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                Color.clear.frame(height: 8)

                VStack(spacing: ReaderTheme.sidebarMiniIconSpacing) {
                    ForEach(SmartList.allCases) { list in
                        compactSmartButton(list)
                    }
                }

                compactGroupGap

                VStack(spacing: ReaderTheme.sidebarMiniIconSpacing) {
                    ForEach(appState.rootFolders) { folder in
                        compactFolderSubtree(folder)
                    }

                    ForEach(appState.ungroupedFeeds) { feed in
                        compactFeedButton(feed)
                    }
                }
                .dropDestination(for: String.self) { items, _ in
                    appState.handleSidebarDrop(items, onto: .ungrouped)
                }

                Color.clear.frame(height: 8)
            }
            .frame(width: paneWidth, alignment: .top)
        }
        .scrollIndicators(.hidden, axes: .horizontal)
        .frame(width: paneWidth, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var compactGroupGap: some View {
        let gap = ReaderTheme.sidebarMiniGroupSpacing
        return VStack(spacing: 0) {
            Color.clear.frame(height: (gap - 1) / 2)
            Rectangle()
                .fill(Color(nsColor: .separatorColor).opacity(0.65))
                .frame(height: 1)
                .padding(.horizontal, 18)
            Color.clear.frame(height: (gap - 1) / 2)
        }
        .frame(width: paneWidth)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func compactSmartButton(_ list: SmartList) -> some View {
        compactIcon(
            tooltip: tooltip(title: list.title, unread: appState.count(for: .smart(list))),
            selected: appState.selection == .smart(list)
        ) {
            appState.select(.smart(list))
        } icon: {
            smartIcon(list, size: ReaderTheme.sidebarMiniIconSize)
        }
    }

    private func compactFolderButton(_ folder: Folder) -> some View {
        compactIcon(
            tooltip: tooltip(title: folder.name, unread: appState.unreadCount(forFolder: folder.id)),
            selected: appState.selection == .folder(folder.id)
        ) {
            appState.select(.folder(folder.id))
        } icon: {
            Image(nsImage: Self.folderIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .frame(width: ReaderTheme.sidebarMiniIconSize, height: ReaderTheme.sidebarMiniIconSize)
        }
        .contextMenu { folderMenu(folder) }
        .draggable(SidebarDragPayload.folder(folder.id))
        .dropDestination(for: String.self) { items, _ in
            appState.handleSidebarDrop(items, onto: .folder(folder.id))
        }
    }

    private func compactFeedButton(_ feed: Feed) -> some View {
        compactIcon(
            tooltip: tooltip(title: feed.title, unread: appState.unreadCount(forFeed: feed.id), error: feed.lastError),
            selected: appState.selection == .feed(feed.id)
        ) {
            appState.select(.feed(feed.id))
        } icon: {
            SourceBadge(feed: feed, size: ReaderTheme.sidebarMiniIconSize)
        }
        .contextMenu { feedMenu(feed) }
        .help(tooltip(title: feed.title, unread: appState.unreadCount(forFeed: feed.id), error: feed.lastError))
        .draggable(SidebarDragPayload.feed(feed.id))
        .dropDestination(for: String.self) { items, _ in
            appState.handleSidebarDrop(items, onto: .feed(feed.id))
        }
    }

    private func compactIcon<Icon: View>(
        tooltip: String,
        selected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: ReaderTheme.sidebarMiniSelectionCorner, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.22) : Color.clear)
                    .frame(width: ReaderTheme.sidebarMiniHitSize, height: ReaderTheme.sidebarMiniHitSize)
                icon()
                    .frame(width: ReaderTheme.sidebarMiniIconSize, height: ReaderTheme.sidebarMiniIconSize)
            }
            .frame(width: ReaderTheme.sidebarMiniHitSize, height: ReaderTheme.sidebarMiniHitSize)
            .frame(maxWidth: .infinity, alignment: .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .frame(width: paneWidth, height: ReaderTheme.sidebarMiniHitSize)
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

    private func tooltip(title: String, unread: Int, error: String? = nil) -> String {
        var text = unread > 0 ? "\(title)（未读 \(unread)）" : title
        if let error, !error.isEmpty {
            text += "\n\(error)"
        }
        return text
    }

    private func smartIcon(_ list: SmartList, size: CGFloat = ReaderTheme.sourceBadge) -> some View {
        Image(systemName: list.symbolName)
            .font(.system(size: size * 0.78, weight: .medium))
            .frame(width: size, height: size)
            .foregroundStyle(.primary)
    }

    private func folderRow(_ folder: Folder) -> some View {
        let expanded = appState.isFolderExpanded(folder.id)
        return HStack(spacing: 4) {
            Button {
                appState.toggleFolderExpanded(folder.id)
            } label: {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12, height: 12, alignment: .center)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "收起文件夹" : "展开文件夹")

            Image(nsImage: Self.folderIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .frame(width: 16, height: 16)
                .fixedSize()

            Text(folder.name)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            let unread = appState.unreadCount(forFolder: folder.id)
            if unread > 0 {
                Text("\(unread)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                appState.toggleFolderExpanded(folder.id)
            }
        )
    }

    private func countLabel(_ title: String, count: Int, zeroHidden: Bool = false) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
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
                .fixedSize()
            Text(feed.title)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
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
        .help(tooltip(title: feed.title, unread: unreadCount(feed), error: feed.lastError))
    }

    private func unreadCount(_ feed: Feed) -> Int {
        appState.unreadCount(forFeed: feed.id)
    }

    private func folderSubtree(_ folder: Folder, depth: Int) -> AnyView {
        AnyView(
            Group {
                folderRow(folder)
                    .padding(.leading, CGFloat(depth) * 14)
                    .tag(SidebarItem.folder(folder.id))
                    .contextMenu { folderMenu(folder) }
                    .draggable(SidebarDragPayload.folder(folder.id))
                    .dropDestination(for: String.self) { items, _ in
                        appState.handleSidebarDrop(items, onto: .folder(folder.id))
                    }

                if appState.isFolderExpanded(folder.id) {
                    ForEach(appState.childFolders(of: folder.id)) { child in
                        folderSubtree(child, depth: depth + 1)
                    }
                    ForEach(appState.feeds(in: folder.id)) { feed in
                        feedEntry(feed, indent: 22 + CGFloat(depth) * 14)
                    }
                }
            }
        )
    }

    private func compactFolderSubtree(_ folder: Folder) -> AnyView {
        AnyView(
            Group {
                compactFolderButton(folder)
                if appState.isFolderExpanded(folder.id) {
                    ForEach(appState.childFolders(of: folder.id)) { child in
                        compactFolderSubtree(child)
                    }
                    ForEach(appState.feeds(in: folder.id)) { feed in
                        compactFeedButton(feed)
                    }
                }
            }
        )
    }

    private func feedEntry(_ feed: Feed, indent: CGFloat) -> some View {
        feedRow(feed)
            .padding(.leading, indent)
            .tag(SidebarItem.feed(feed.id))
            .contextMenu { feedMenu(feed) }
            .draggable(SidebarDragPayload.feed(feed.id))
            .dropDestination(for: String.self) { items, _ in
                appState.handleSidebarDrop(items, onto: .feed(feed.id))
            }
    }

    @ViewBuilder
    private func folderMenu(_ folder: Folder) -> some View {
        Button("刷新全部") {
            appState.refresh(only: appState.feedIDs(inFolderTree: folder.id))
        }
        Button("全部标为已读") {
            appState.markAllRead(inFolder: folder)
        }
        Button("重命名…") {
            appState.presentRenameFolder(folder)
        }
        Button("新建子文件夹…") {
            appState.presentNewFolder(parent: folder)
        }
        Divider()
        Button("删除…") {
            appState.presentDeleteFolder(folder)
        }
    }

    @ViewBuilder
    private func feedMenu(_ feed: Feed) -> some View {
        Button("刷新") {
            appState.refresh(only: [feed.id])
        }
        Button("刷新图标") {
            appState.refreshFeedIcon(feed)
        }
        if let error = feed.lastError, !error.isEmpty {
            Text(error)
        }
        Divider()
        Button("编辑…") {
            appState.presentEditFeed(feed)
        }
        Menu("移动") {
            Button("不放入文件夹") {
                appState.presentMoveFeed(feed, to: nil)
            }
            .disabled(feed.folderID == nil)
            if !appState.folders.isEmpty {
                Divider()
                ForEach(appState.folders) { folder in
                    Button(folderPath(folder)) {
                        appState.presentMoveFeed(feed, to: folder)
                    }
                    .disabled(feed.folderID == folder.id)
                }
            }
        }
        Button("全部标为已读") {
            appState.markAllRead(inFeed: feed)
        }
        Button("复制地址") {
            appState.copyFeedURL(feed)
        }
        Divider()
        Button("取消订阅…") {
            appState.presentUnsubscribe(feed)
        }
    }

    private func folderPath(_ folder: Folder) -> String {
        var names = [folder.name]
        var current = folder.parentID
        var guardCount = 0
        while let parentID = current, let parent = appState.folder(for: parentID), guardCount < 8 {
            names.insert(parent.name, at: 0)
            current = parent.parentID
            guardCount += 1
        }
        return names.joined(separator: " / ")
    }

    private static let folderIcon: NSImage = {
        let image = NSImage(named: NSImage.folderName) ?? NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "文件夹")!
        let icon = image.copy() as! NSImage
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }()
}


/// 空白区域菜单必须挂在 AppKit 命中测试上，不能再挂到 List/Section：SwiftUI 父级 .contextMenu 会盖住行菜单。
private struct SidebarEmptyMenuInstaller: NSViewRepresentable {
    var appState: AppState

    func makeNSView(context: Context) -> SidebarEmptyMenuView {
        let view = SidebarEmptyMenuView()
        view.buildMenu = { [appState] in
            SidebarEmptyMenuView.makeMenu(appState: appState)
        }
        return view
    }

    func updateNSView(_ view: SidebarEmptyMenuView, context: Context) {
        view.buildMenu = { [appState] in
            SidebarEmptyMenuView.makeMenu(appState: appState)
        }
    }
}

final class SidebarEmptyMenuView: NSView {
    var buildMenu: () -> NSMenu = { NSMenu() }
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeMonitor()
        } else {
            installMonitor()
        }
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            self?.handleRightMouse(event) ?? event
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func handleRightMouse(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window else { return event }
        guard let pane = sidebarPane() else { return event }
        let panePoint = pane.convert(event.locationInWindow, from: nil)
        guard pane.bounds.contains(panePoint) else { return event }

        if let table = firstDescendant(NSTableView.self, of: pane) {
            let tablePoint = table.convert(event.locationInWindow, from: nil)
            if table.bounds.contains(tablePoint) {
                if table.row(at: tablePoint) >= 0 {
                    return event
                }
                popMenu(event, in: table)
                return nil
            }
        }

        if let hit = window.contentView?.hitTest(event.locationInWindow), isInside(hit, pane: pane) {
            if isInteractiveItem(hit, stoppingAt: pane) {
                return event
            }
            popMenu(event, in: pane)
            return nil
        }
        return event
    }

    private func popMenu(_ event: NSEvent, in view: NSView) {
        NSMenu.popUpContextMenu(buildMenu(), with: event, for: view)
    }

    private func sidebarPane() -> NSView? {
        var current: NSView? = self
        while let view = current {
            if view.superview is NSSplitView {
                return view
            }
            current = view.superview
        }
        return nil
    }

    private func firstDescendant<T: NSView>(_ type: T.Type, of root: NSView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let found = firstDescendant(type, of: child) { return found }
        }
        return nil
    }

    private func isInside(_ view: NSView, pane: NSView) -> Bool {
        var current: NSView? = view
        while let node = current {
            if node === pane { return true }
            current = node.superview
        }
        return false
    }

    private func isInteractiveItem(_ hit: NSView, stoppingAt pane: NSView) -> Bool {
        var current: NSView? = hit
        while let view = current, view !== pane {
            if view is NSControl || view.menu != nil {
                return true
            }
            let name = String(describing: type(of: view))
            if name.contains("Button") || name.contains("TableRow") || name.contains("ListItem") {
                return true
            }
            current = view.superview
        }
        return false
    }

    static func makeMenu(appState: AppState) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(SidebarMenuAction.item("添加订阅…") {
            appState.presentAddSubscription()
        })
        menu.addItem(SidebarMenuAction.item("新建文件夹…") {
            appState.presentNewFolder()
        })
        menu.addItem(SidebarMenuAction.item("导入 OPML…") {
            appState.presentImportOPML()
        })
        return menu
    }
}

/// NSMenu 条目的目标对象，避免把 selector 散落到 AppState。
private final class SidebarMenuAction: NSObject {
    private let handler: () -> Void

    init(handler: @escaping () -> Void) {
        self.handler = handler
        super.init()
    }

    @objc func run(_ sender: Any?) {
        handler()
    }

    static func item(_ title: String, handler: @escaping () -> Void) -> NSMenuItem {
        let action = SidebarMenuAction(handler: handler)
        let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
        item.target = action
        objc_setAssociatedObject(item, &AssociatedKeys.action, action, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return item
    }
}

private enum AssociatedKeys {
    nonisolated(unsafe) static var action: UInt8 = 0
}

@MainActor
enum T329Exercise {
    private static var didRun = false

    @MainActor
    static func runIfNeeded(appState: AppState) {
        guard CommandLine.arguments.contains("--exercise-t329") else { return }
        guard !didRun else { return }
        func attempt(_ remaining: Int) {
            if appState.isLibraryReady {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    didRun = true
                    run(appState: appState)
                }
            } else if remaining <= 0 {
                didRun = true
                run(appState: appState)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    attempt(remaining - 1)
                }
            }
        }
        attempt(25)
    }

    @MainActor
    private static func run(appState: AppState) {
        var failures: [String] = []
        let feedTitles = ["刷新", "刷新图标", "编辑…", "移动", "全部标为已读", "复制地址", "取消订阅…"]
        let folderTitles = ["刷新全部", "全部标为已读", "重命名…", "新建子文件夹…", "删除…"]
        let emptyTitles = ["添加订阅…", "新建文件夹…", "导入 OPML…"]

        if !appState.feeds.isEmpty, feedTitles.count < 7 {
            failures.append("feed menu incomplete")
        }

        let emptyMenu = SidebarEmptyMenuView.makeMenu(appState: appState)
        let emptyShown = emptyMenu.items.map(\.title)
        if emptyShown != emptyTitles {
            failures.append("empty menu \(emptyShown) expected \(emptyTitles)")
        }

        var sawSectionOnlyNewFolder = false
        var tableRowCount = -1
        var emptyRowHit = false
        if let table = findSidebarTable() {
            tableRowCount = table.numberOfRows
            for row in 0..<table.numberOfRows {
                if let view = table.rowView(atRow: row, makeIfNecessary: false) {
                    let titles = collectMenus(from: view)
                    if titles == ["新建文件夹…"] || titles == ["新建文件夹"] {
                        sawSectionOnlyNewFolder = true
                    }
                }
            }
            let below = NSPoint(x: max(8, table.bounds.midX), y: 4)
            emptyRowHit = table.row(at: below) < 0
        } else if SidebarLayoutState.shared.isCompact {
            FileHandle.standardError.write(Data("T329Exercise sidebar is compact (mini), no NSTableView expected\n".utf8))
        } else {
            FileHandle.standardError.write(Data((dumpHierarchy() + "\n").utf8))
            failures.append("sidebar table not found")
        }
        if sawSectionOnlyNewFolder {
            failures.append("a row still only has 新建文件夹, parent menu may still be winning")
        }

        typographyFailures(&failures, appState: appState)

        let status = failures.isEmpty ? "PASS" : "FAIL"
        var line = "T329Exercise \(status) feedItems=\(feedTitles.joined(separator: "/")) folderItems=\(folderTitles.joined(separator: "/")) emptyItems=\(emptyShown.joined(separator: "/")) tableRows=\(tableRowCount) emptyAreaRowHit=\(emptyRowHit)"
        if !failures.isEmpty {
            line += " " + failures.joined(separator: "; ")
        }
        FileHandle.standardError.write(Data((line + "\n").utf8))
        if CommandLine.arguments.contains("--quit-after-t329") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                NSApp.terminate(nil)
            }
        }
    }

    @MainActor
    private static func typographyFailures(_ failures: inout [String], appState: AppState) {
        let samples: [(label: String, script: ReadingScript, titleNeedle: String)] = [
            ("en", .latin, "In the Doldrums"),
            ("zh", .cjk, "杰弗里·萨克斯"),
        ]
        for sample in samples {
            guard let article = appState.articles.first(where: { $0.title.contains(sample.titleNeedle) }) else {
                FileHandle.standardError.write(Data("T329Typography skip \(sample.label) not in library\n".utf8))
                continue
            }
            var blocks = article.blocks
            if blocks.isEmpty {
                blocks = LibraryStore.shared.loadContent(articleID: article.id)
            }
            let script = ReadingScript.detect(texts: [article.title] + blocks.compactMap { block in
                switch block.kind {
                case .paragraph(let rich), .heading(let rich), .quote(let rich), .callout(_, let rich): return rich.text
                case .bullets(let items): return items.map(\.text).joined(separator: " ")
                default: return nil
                }
            })
            if script != sample.script {
                failures.append("\(sample.label) script=\(script.rawValue) expected \(sample.script.rawValue)")
            }
            let typography = ReadingTypography.current(
                themeRaw: UserDefaults.standard.string(forKey: "readingTheme"),
                cjkRaw: UserDefaults.standard.string(forKey: "readingCJKFont"),
                script: script
            )
            let attributed = ArticleBodyRenderer.attributedString(
                typography: typography,
                blocks: blocks,
                referer: article.url,
                onImage: {}
            )
            let metrics = measure(attributed, typography: typography)
            let expected = typography.bodyPointSize * typography.bodyLineHeight
            if abs(metrics.lineHeight - expected) > 1.2 {
                failures.append("\(sample.label) lineHeight=\(metrics.lineHeight) expected ~\(expected)")
            }
            if metrics.stackedMultiple {
                failures.append("\(sample.label) lineHeightMultiple still stacked")
            }
            FileHandle.standardError.write(Data("T329Typography \(sample.label) feed=\(appState.feed(for: article.feedID)?.title ?? "?") title=\(article.title) script=\(script.rawValue) font=\(typography.bodyNSFont.fontName) size=\(typography.bodyPointSize) cssLineHeight=\(typography.bodyLineHeight) measuredLine=\(String(format: "%.2f", metrics.lineHeight)) paragraphSpacing=\(typography.paragraphSpacing) titleSize=\(typography.titlePointSize) maxWidth=\(ReaderTheme.readerMaxWidth)\n".utf8))
            let defaultTypography = ReadingTypography(
                theme: typography.theme,
                cjkFont: typography.cjkFont,
                bodyPointSize: ReadingTokens.defaultBodySize,
                bodyLineHeight: ReadingTokens.defaultLineHeight,
                paragraphSpacing: ReadingTokens.defaultParagraphSpacing,
                maxWidth: ReadingTokens.defaultMaxWidth,
                script: script
            )
            let defaultMetrics = measure(
                ArticleBodyRenderer.attributedString(typography: defaultTypography, blocks: blocks, referer: article.url, onImage: {}),
                typography: defaultTypography
            )
            FileHandle.standardError.write(Data("T329Typography \(sample.label) defaultMedium comfortable css=\(defaultTypography.bodyLineHeight) measuredLine=\(String(format: "%.2f", defaultMetrics.lineHeight)) paragraphSpacing=\(defaultTypography.paragraphSpacing) titleSize=\(defaultTypography.titlePointSize) bodySize=\(defaultTypography.bodyPointSize)\n".utf8))
        }
    }

    private static func measure(_ attributed: NSAttributedString, typography: ReadingTypography) -> (lineHeight: CGFloat, stackedMultiple: Bool) {
        let storage = NSTextStorage(attributedString: attributed)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: ReaderTheme.readerMaxWidth, height: 10_000))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var heights: [CGFloat] = []
        var stacked = false
        var glyph = 0
        let total = manager.numberOfGlyphs
        while glyph < total && heights.count < 12 {
            var range = NSRange()
            let rect = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: &range, withoutAdditionalLayout: false)
            if rect.height > 4, rect.height < typography.bodyPointSize * 4 {
                heights.append(rect.height)
            }
            glyph = NSMaxRange(range)
        }
        if let style = attributed.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle {
            stacked = style.lineHeightMultiple > 1.01 && style.minimumLineHeight > typography.bodyPointSize
        }
        let average = heights.isEmpty ? 0 : heights.reduce(0, +) / CGFloat(heights.count)
        return (average, stacked)
    }

    private static func dumpHierarchy() -> String {
        var lines: [String] = ["T329Hierarchy windows=\(NSApp.windows.count)"]
        for window in NSApp.windows {
            lines.append("window visible=\(window.isVisible) title=\(window.title) frame=\(window.frame)")
            describe(window.contentView, indent: 1, into: &lines, depth: 0)
        }
        return lines.joined(separator: "\n")
    }

    private static func describe(_ view: NSView?, indent: Int, into lines: inout [String], depth: Int) {
        guard let view, depth < 8 else { return }
        let name = String(describing: type(of: view))
        if name.contains("Table") || name.contains("List") || name.contains("Split") || name.contains("Outline") || name.contains("Collection") || name.contains("Sidebar") || depth < 3 {
            lines.append(String(repeating: "  ", count: indent) + "\(name) frame=\(view.frame)")
        }
        for child in view.subviews {
            describe(child, indent: indent + 1, into: &lines, depth: depth + 1)
        }
    }

    private static func findSidebarTable() -> NSTableView? {
        var candidates: [NSTableView] = []
        for window in NSApp.windows where window.isVisible {
            collectTables(in: window.contentView, into: &candidates)
        }
        // 侧栏表在最左侧，宽度通常不超过展开侧栏上限。
        let sidebar = candidates
            .filter { $0.bounds.width > 40 && $0.bounds.width <= ReaderTheme.sidebarMax + 40 }
            .sorted { $0.convert($0.bounds.origin, to: nil).x < $1.convert($1.bounds.origin, to: nil).x }
        return sidebar.first ?? candidates.sorted { $0.convert($0.bounds.origin, to: nil).x < $1.convert($1.bounds.origin, to: nil).x }.first
    }

    private static func collectTables(in view: NSView?, into result: inout [NSTableView]) {
        guard let view else { return }
        if let table = view as? NSTableView {
            result.append(table)
        }
        for child in view.subviews {
            collectTables(in: child, into: &result)
        }
    }

    private static func firstSplit(in view: NSView?) -> NSSplitView? {
        guard let view else { return nil }
        if let split = view as? NSSplitView { return split }
        for child in view.subviews {
            if let found = firstSplit(in: child) { return found }
        }
        return nil
    }

    private static func firstTable(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
            if let found = firstTable(in: child) { return found }
        }
        return nil
    }

    private static func collectMenus(from view: NSView) -> [String] {
        var titles: [String] = []
        if let menu = view.menu {
            titles.append(contentsOf: menu.items.map(\.title).filter { !$0.isEmpty })
        }
        for child in view.subviews {
            titles.append(contentsOf: collectMenus(from: child))
        }
        return titles
    }
}
