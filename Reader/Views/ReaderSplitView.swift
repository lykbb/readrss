import AppKit
import SwiftUI

/// 原生 NSSplitView：三栏宽度由同一套 `ReaderSplitLayout` 求解，再用 `setPosition` 一次写下两根分隔线。
/// 不叠自定义分隔线，也不在拖动中途只夹紧一根线。
struct ReaderSplitView: NSViewControllerRepresentable {
    @Environment(AppState.self) private var appState

    func makeNSViewController(context: Context) -> ReaderSplitController {
        let controller = ReaderSplitController()
        controller.install(appState: appState)
        return controller
    }

    func updateNSViewController(_ controller: ReaderSplitController, context: Context) {
        controller.install(appState: appState)
    }
}

/// 按约束把三栏宽度算成一套结果。拖动 2 号或 3 号线、窗口缩放都走这里，文章和视频列表共用。
struct ReaderSplitLayout: Equatable {
    var sidebar: CGFloat
    var list: CGFloat
    var reader: CGFloat

    func line2(divider: CGFloat) -> CGFloat { sidebar }
    func line3(divider: CGFloat) -> CGFloat { sidebar + divider + list }

    static func windowResize(total: CGFloat, divider: CGFloat, preferredSidebar: CGFloat, preferredList: CGFloat) -> ReaderSplitLayout {
        let bounds = bounds(total: total, divider: divider)
        var sidebar = min(max(preferredSidebar, bounds.sidebarMin), bounds.sidebarMax)
        var list = min(max(preferredList, ReaderTheme.listMin), ReaderTheme.listMax)
        var reader = total - sidebar - list - 2 * divider
        if reader < ReaderTheme.readerMin {
            let need = ReaderTheme.readerMin - reader
            let fromSidebar = min(need, sidebar - ReaderTheme.sidebarMiniWidth)
            sidebar -= fromSidebar
            reader += fromSidebar
        }
        if reader < ReaderTheme.readerMin {
            let need = ReaderTheme.readerMin - reader
            let fromList = min(need, list - ReaderTheme.listMin)
            list -= fromList
            reader += fromList
        }
        return finalize(total: total, divider: divider, sidebar: sidebar, list: list)
    }

    /// 拖动 2 号线（订阅栏与列表之间）。`holdLine3` 是按下时 3 号线的位置：能固定则固定，列表碰到下限后再联动。
    static func dragLine2(total: CGFloat, divider: CGFloat, proposedLine2: CGFloat, holdLine3: CGFloat) -> ReaderSplitLayout {
        let bounds = bounds(total: total, divider: divider)
        var sidebar = min(max(proposedLine2, bounds.sidebarMin), bounds.sidebarMax)
        var list = holdLine3 - sidebar - divider
        if list < ReaderTheme.listMin {
            list = ReaderTheme.listMin
        }
        return finalize(total: total, divider: divider, sidebar: sidebar, list: list)
    }

    /// 拖动 3 号线（列表与正文之间）。`holdLine2` 是按下时 2 号线的位置：列表未到下限时只动 3 号线，到下限后两线一起走。
    static func dragLine3(total: CGFloat, divider: CGFloat, proposedLine3: CGFloat, holdLine2: CGFloat) -> ReaderSplitLayout {
        let bounds = bounds(total: total, divider: divider)
        let line3 = min(max(proposedLine3, bounds.line3Min), bounds.line3Max)
        var sidebar = holdLine2
        var list = line3 - sidebar - divider
        if list < ReaderTheme.listMin {
            list = ReaderTheme.listMin
            sidebar = line3 - divider - list
        }
        return finalize(total: total, divider: divider, sidebar: sidebar, list: list)
    }

    static func finalize(total: CGFloat, divider: CGFloat, sidebar: CGFloat, list: CGFloat) -> ReaderSplitLayout {
        let bounds = bounds(total: total, divider: divider)
        var sidebar = min(max(sidebar, bounds.sidebarMin), bounds.sidebarMax)
        var list = min(max(list, ReaderTheme.listMin), ReaderTheme.listMax)
        var reader = total - sidebar - list - 2 * divider
        if reader < ReaderTheme.readerMin {
            let need = ReaderTheme.readerMin - reader
            let fromSidebar = min(need, sidebar - ReaderTheme.sidebarMiniWidth)
            sidebar -= fromSidebar
            reader += fromSidebar
        }
        if reader < ReaderTheme.readerMin {
            let need = ReaderTheme.readerMin - reader
            let fromList = min(need, list - ReaderTheme.listMin)
            list -= fromList
            reader += fromList
        }
        reader = total - sidebar - list - 2 * divider
        return ReaderSplitLayout(sidebar: sidebar, list: list, reader: reader)
    }

    struct Bounds {
        var sidebarMin: CGFloat
        var sidebarMax: CGFloat
        var line3Min: CGFloat
        var line3Max: CGFloat
    }

    static func bounds(total: CGFloat, divider: CGFloat) -> Bounds {
        let sidebarMin = ReaderTheme.sidebarMiniWidth
        let sidebarMax = min(ReaderTheme.sidebarMax, max(sidebarMin, total - 2 * divider - ReaderTheme.listMin - ReaderTheme.readerMin))
        let line3Min = sidebarMin + divider + ReaderTheme.listMin
        let line3Max = max(line3Min, total - divider - ReaderTheme.readerMin)
        return Bounds(sidebarMin: sidebarMin, sidebarMax: sidebarMax, line3Min: line3Min, line3Max: line3Max)
    }
}

/// 识别分隔线并跟踪拖动，但只把鼠标位置交给统一求解器，再用 setPosition 更新，不另画分隔线。
final class ReaderPaneSplitView: NSSplitView {
    var onDividerDragBegan: ((Int) -> Void)?
    var onDividerDragChanged: ((Int, CGFloat) -> Void)?
    var onDividerDragEnded: ((Int) -> Void)?
    var onDividerDoubleClicked: ((Int) -> Void)?
    private(set) var isTrackingDivider = false
    private(set) var trackedDividerIndex: Int?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyWindowMinimum()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        applyWindowMinimum()
    }

    func applyWindowMinimum() {
        guard let window else { return }
        let width = ReaderTheme.windowMinWidth(divider: dividerThickness)
        let height = ReaderTheme.windowMinHeight
        if window.minSize.width != width || window.minSize.height != height {
            window.minSize = NSSize(width: width, height: height)
            window.contentMinSize = NSSize(width: width, height: height)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = indexOfDivider(at: point)
        if let index, event.clickCount >= 2 {
            onDividerDoubleClicked?(index)
            return
        }
        if let index {
            trackDivider(index, startingAt: event)
            return
        }
        super.mouseDown(with: event)
    }

    private func trackDivider(_ index: Int, startingAt event: NSEvent) {
        isTrackingDivider = true
        trackedDividerIndex = index
        onDividerDragBegan?(index)
        let start = convert(event.locationInWindow, from: nil)
        onDividerDragChanged?(index, start.x)
        while isTrackingDivider {
            guard let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { break }
            let current = convert(next.locationInWindow, from: nil)
            onDividerDragChanged?(index, current.x)
            if next.type == .leftMouseUp {
                break
            }
        }
        let ended = trackedDividerIndex
        isTrackingDivider = false
        trackedDividerIndex = nil
        if let ended {
            onDividerDragEnded?(ended)
        }
    }

    /// 专注模式下资料库竖向分隔线必须连同热区一起消失，不能只把线改透明。
    var allowsLibraryDividers = true

    override func drawDivider(in rect: NSRect) {
        guard allowsLibraryDividers else { return }
        super.drawDivider(in: rect)
    }

    func indexOfDivider(at point: NSPoint) -> Int? {
        guard allowsLibraryDividers, arrangedSubviews.count >= 3 else { return nil }
        let slop: CGFloat = 4
        let count = max(0, arrangedSubviews.count - 1)
        for index in 0..<count {
            let pane = arrangedSubviews[index]
            if pane.isHidden { continue }
            var rect = bounds
            rect.origin.x = pane.frame.maxX
            rect.size.width = max(dividerThickness, 1)
            if rect.insetBy(dx: -slop, dy: 0).contains(point) {
                return index
            }
        }
        return nil
    }
}

final class ReaderSplitController: NSViewController, @preconcurrency NSSplitViewDelegate {
    private let split = ReaderPaneSplitView()
    private var installed = false
    private var sidebarView: NSView?
    private var listView: NSView?
    private var readerView: NSView?
    private var savedSidebarWidth: CGFloat = ReaderTheme.sidebarIdeal
    private var savedListWidth: CGFloat = ReaderTheme.listIdeal
    private var sidebarCollapsed = false
    private var isAnimating = false
    private var isApplyingPositions = false
    private var positionAnimation: Timer?
    private var positionAnimationToken = 0
    private var dragHoldLine2: CGFloat = ReaderTheme.sidebarIdeal
    private var dragHoldLine3: CGFloat = ReaderTheme.sidebarIdeal + 1 + ReaderTheme.listIdeal
    private var isFocusMode = false
    private var preFocusSidebar: CGFloat?
    private var preFocusList: CGFloat?
    private var focusObserver: NSObjectProtocol?

    private enum DefaultsKey {
        static let sidebarWidth = "Reader.SavedSidebarWidth"
        static let listWidth = "Reader.SavedListWidth"
        static let sidebarCollapsed = "Reader.SidebarCollapsed"
    }

    override func loadView() {
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.autosaveName = nil
        split.onDividerDragBegan = { [weak self] index in
            self?.dividerDragBegan(index)
        }
        split.onDividerDragChanged = { [weak self] index, position in
            self?.dividerDragChanged(index, position: position)
        }
        split.onDividerDragEnded = { [weak self] index in
            self?.finalizeDividerDrag(index)
        }
        split.onDividerDoubleClicked = { [weak self] index in
            self?.togglePane(at: index)
        }
        view = split
        let defaults = UserDefaults.standard
        let sidebar = defaults.double(forKey: DefaultsKey.sidebarWidth)
        let list = defaults.double(forKey: DefaultsKey.listWidth)
        if sidebar >= ReaderTheme.sidebarMin {
            savedSidebarWidth = min(sidebar, ReaderTheme.sidebarMax)
        }
        if list >= ReaderTheme.listMin {
            savedListWidth = min(list, ReaderTheme.listMax)
        }
        sidebarCollapsed = defaults.bool(forKey: DefaultsKey.sidebarCollapsed)
    }

    func install(appState: AppState) {
        guard !installed else { return }
        installed = true

        let sidebar = hosting(SidebarView().environment(appState))
        let list = hosting(LibraryListPane().environment(appState))
        let reader = hosting(LibraryDetailPane().environment(appState))
        sidebarView = sidebar.view
        listView = list.view
        readerView = reader.view

        for controller in [sidebar, list, reader] {
            addChild(controller)
            split.addArrangedSubview(controller.view)
        }

        if focusObserver == nil {
            focusObserver = NotificationCenter.default.addObserver(
                forName: .readerVideoFocusModeDidChange,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let flagged = note.object as? Bool
                Task { @MainActor in
                    let on = flagged ?? VideoStudyPreferences.shared.isFocusMode
                    self?.applyFocusMode(on)
                }
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.sanitizeAndApplyInitialLayout()
            self?.split.applyWindowMinimum()
            self?.exerciseSplitDragIfRequested()
        }
    }

    @objc func toggleReaderSidebar(_ sender: Any?) {
        if isFocusMode {
            VideoStudyPreferences.shared.setFocusMode(false)
            return
        }
        togglePane(at: 0)
    }

    @objc func toggleVideoFocusMode(_ sender: Any?) {
        VideoStudyPreferences.shared.setFocusMode(!VideoStudyPreferences.shared.isFocusMode)
    }

    func splitView(_ splitView: NSSplitView, canCollapse subview: NSView) -> Bool {
        false
    }

    func splitView(_ splitView: NSSplitView, shouldCollapseSubview subview: NSView, forDoubleClickOnDividerAt dividerIndex: Int) -> Bool {
        false
    }

    func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
        isFocusMode
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let bounds = ReaderSplitLayout.bounds(total: splitView.bounds.width, divider: splitView.dividerThickness)
        return dividerIndex == 0 ? bounds.sidebarMin : bounds.line3Min
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let bounds = ReaderSplitLayout.bounds(total: splitView.bounds.width, divider: splitView.dividerThickness)
        return dividerIndex == 0 ? bounds.sidebarMax : bounds.line3Max
    }

    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if isApplyingPositions { return proposedPosition }
        let bounds = ReaderSplitLayout.bounds(total: splitView.bounds.width, divider: splitView.dividerThickness)
        if dividerIndex == 0 {
            return min(max(proposedPosition, bounds.sidebarMin), bounds.sidebarMax)
        }
        return min(max(proposedPosition, bounds.line3Min), bounds.line3Max)
    }

    /// 窗口缩放时尽量保住侧栏和中栏，剩余给阅读区；不够时由同一套求解器回收宽度。
    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        if split.isTrackingDivider || isAnimating || isApplyingPositions {
            return true
        }
        return view !== sidebarView && view !== listView
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard split.arrangedSubviews.count == 3 else { return }
        if isFocusMode {
            publishSidebarWidth()
            return
        }
        publishSidebarWidth()
        if split.isTrackingDivider || isAnimating || isApplyingPositions { return }
        applyWindowResizeIfNeeded()
        rememberSidebarWidthIfExpanded()
        rememberListWidthIfExpanded()
        persistCollapsedState()
        split.applyWindowMinimum()
    }

    func publishSidebarWidth() {
        guard split.arrangedSubviews.count == 3 else { return }
        SidebarLayoutState.shared.update(width: split.arrangedSubviews[0].frame.width)
    }

    private func dividerDragBegan(_ index: Int) {
        guard split.arrangedSubviews.count == 3, !isFocusMode else { return }
        let sidebar = split.arrangedSubviews[0].frame.width
        let list = split.arrangedSubviews[1].frame.width
        dragHoldLine2 = sidebar
        dragHoldLine3 = sidebar + split.dividerThickness + list
        if index == 0, sidebar >= ReaderTheme.sidebarMin {
            savedSidebarWidth = sidebar
            UserDefaults.standard.set(sidebar, forKey: DefaultsKey.sidebarWidth)
        } else if index == 1, list >= ReaderTheme.listMin {
            savedListWidth = list
            UserDefaults.standard.set(list, forKey: DefaultsKey.listWidth)
        }
    }

    private func dividerDragChanged(_ index: Int, position: CGFloat) {
        guard split.arrangedSubviews.count == 3, !isFocusMode else { return }
        let total = split.bounds.width
        let divider = split.dividerThickness
        let layout: ReaderSplitLayout
        if index == 0 {
            layout = .dragLine2(total: total, divider: divider, proposedLine2: position, holdLine3: dragHoldLine3)
        } else {
            layout = .dragLine3(total: total, divider: divider, proposedLine3: position, holdLine2: dragHoldLine2)
        }
        setDividerPositions(sidebar: layout.sidebar, list: layout.list)
    }

    private func finalizeDividerDrag(_ index: Int) {
        guard split.arrangedSubviews.count == 3, !isFocusMode else { return }
        let total = split.bounds.width
        let divider = split.dividerThickness
        var sidebar = split.arrangedSubviews[0].frame.width
        var list = split.arrangedSubviews[1].frame.width
        if index == 0 {
            sidebar = Self.settledSidebarWidth(current: sidebar)
        } else {
            list = min(max(list, ReaderTheme.listMin), ReaderTheme.listMax)
        }
        let layout = ReaderSplitLayout.finalize(total: total, divider: divider, sidebar: sidebar, list: list)
        applyPositions(sidebar: layout.sidebar, list: layout.list, animated: true)
    }

    private func applyFocusMode(_ on: Bool) {
        guard isFocusMode != on else { return }
        guard let sidebarView, let listView, let readerView else { return }
        if on {
            if split.arrangedSubviews.count == 3 {
                preFocusSidebar = sidebarView.frame.width
                preFocusList = listView.frame.width
            }
            isFocusMode = true
            split.allowsLibraryDividers = false
            // 从 NSSplitView 的 arranged 列表和视图层级里拿掉两栏，分隔线、占位和拖动热区才会一起消失。
            if sidebarView.superview === split || split.arrangedSubviews.contains { $0 === sidebarView } {
                split.removeArrangedSubview(sidebarView)
                sidebarView.removeFromSuperview()
            }
            if listView.superview === split || split.arrangedSubviews.contains { $0 === listView } {
                split.removeArrangedSubview(listView)
                listView.removeFromSuperview()
            }
            sidebarView.isHidden = true
            listView.isHidden = true
            if readerView.superview !== split {
                split.addArrangedSubview(readerView)
            }
            readerView.isHidden = false
            readerView.frame = split.bounds
            readerView.autoresizingMask = [.width, .height]
            split.adjustSubviews()
            split.needsDisplay = true
            split.displayIfNeeded()
            publishSidebarWidth()
        } else {
            isFocusMode = false
            split.allowsLibraryDividers = true
            sidebarView.isHidden = false
            listView.isHidden = false
            if split.arrangedSubviews.contains { $0 === sidebarView } == false {
                split.insertArrangedSubview(sidebarView, at: 0)
            }
            if split.arrangedSubviews.contains { $0 === listView } == false {
                split.insertArrangedSubview(listView, at: 1)
            }
            if split.arrangedSubviews.contains { $0 === readerView } == false {
                split.addArrangedSubview(readerView)
            }
            let total = split.bounds.width
            let divider = split.dividerThickness
            let sidebar = preFocusSidebar ?? savedSidebarWidth
            let list = preFocusList ?? savedListWidth
            let layout = ReaderSplitLayout.windowResize(
                total: total,
                divider: divider,
                preferredSidebar: sidebar,
                preferredList: list
            )
            applyPositions(sidebar: layout.sidebar, list: layout.list, animated: false)
            preFocusSidebar = nil
            preFocusList = nil
            split.needsDisplay = true
            split.displayIfNeeded()
        }
    }

    private func togglePane(at index: Int) {
        guard split.arrangedSubviews.count == 3 else { return }
        if index == 0 {
            if isSidebarMini {
                animateSidebar(to: clampedSidebarWidth(savedSidebarWidth))
            } else {
                rememberSidebarWidthIfExpanded()
                animateSidebar(to: ReaderTheme.sidebarMiniWidth)
            }
        }
        // 中栏不再折叠到 0，双击 3 号线不隐藏列表。
    }

    /// 松手后的侧栏目标：过渡区及以下吸附到迷你宽度，过渡区到展开下限之间弹回下限，否则夹在展开区间内。
    static func settledSidebarWidth(current: CGFloat) -> CGFloat {
        if current <= ReaderTheme.sidebarCollapseThreshold {
            return ReaderTheme.sidebarMiniWidth
        }
        if current < ReaderTheme.sidebarMin {
            return ReaderTheme.sidebarMin
        }
        return min(max(current, ReaderTheme.sidebarMin), ReaderTheme.sidebarMax)
    }

    private var isSidebarMini: Bool {
        sidebarCollapsed || split.arrangedSubviews[0].frame.width < ReaderTheme.sidebarMin - 0.5
    }

    private func animateSidebar(to width: CGFloat) {
        let total = split.bounds.width
        let divider = split.dividerThickness
        let list = split.arrangedSubviews[1].frame.width
        let layout = ReaderSplitLayout.finalize(total: total, divider: divider, sidebar: width, list: list)
        applyPositions(sidebar: layout.sidebar, list: layout.list, animated: true)
    }

    private func clampedSidebarWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, ReaderTheme.sidebarMin), ReaderTheme.sidebarMax)
    }

    private func rememberSidebarWidthIfExpanded() {
        guard !isFocusMode, split.arrangedSubviews.count == 3 else { return }
        let width = split.arrangedSubviews[0].frame.width
        guard width >= ReaderTheme.sidebarMin else { return }
        savedSidebarWidth = min(width, ReaderTheme.sidebarMax)
        UserDefaults.standard.set(savedSidebarWidth, forKey: DefaultsKey.sidebarWidth)
    }

    private func rememberListWidthIfExpanded() {
        guard !isFocusMode, split.arrangedSubviews.count == 3 else { return }
        let width = split.arrangedSubviews[1].frame.width
        guard width >= ReaderTheme.listMin else { return }
        savedListWidth = min(width, ReaderTheme.listMax)
        UserDefaults.standard.set(savedListWidth, forKey: DefaultsKey.listWidth)
    }

    private func sanitizeAndApplyInitialLayout() {
        guard split.arrangedSubviews.count == 3 else { return }
        split.applyWindowMinimum()
        let total = max(split.bounds.width, ReaderTheme.windowMinWidth(divider: split.dividerThickness))
        let divider = split.dividerThickness
        let preferredSidebar = sidebarCollapsed ? ReaderTheme.sidebarMiniWidth : clampedSidebarWidth(savedSidebarWidth)
        let layout = ReaderSplitLayout.windowResize(
            total: total,
            divider: divider,
            preferredSidebar: preferredSidebar,
            preferredList: min(max(savedListWidth, ReaderTheme.listMin), ReaderTheme.listMax)
        )
        applyPositions(sidebar: layout.sidebar, list: layout.list, animated: false)
        split.layoutSubtreeIfNeeded()
        persistCollapsedState()
        publishSidebarWidth()
        logLayoutIfNeeded()
    }

    private func applyWindowResizeIfNeeded() {
        guard split.arrangedSubviews.count == 3, !isFocusMode else { return }
        let total = split.bounds.width
        let divider = split.dividerThickness
        let currentSidebar = split.arrangedSubviews[0].frame.width
        let currentList = split.arrangedSubviews[1].frame.width
        let layout = ReaderSplitLayout.windowResize(
            total: total,
            divider: divider,
            preferredSidebar: currentSidebar,
            preferredList: currentList
        )
        if abs(layout.sidebar - currentSidebar) > 0.5 || abs(layout.list - currentList) > 0.5 {
            setDividerPositions(sidebar: layout.sidebar, list: layout.list)
        }
    }

    private func persistCollapsedState() {
        guard !isFocusMode, split.arrangedSubviews.count == 3, layoutDesyncIssues().isEmpty else { return }
        sidebarCollapsed = split.arrangedSubviews[0].frame.width < ReaderTheme.sidebarMin - 0.5
        UserDefaults.standard.set(sidebarCollapsed, forKey: DefaultsKey.sidebarCollapsed)
    }

    private func logLayoutIfNeeded() {
        guard split.arrangedSubviews.count == 3 else { return }
        let frames = split.arrangedSubviews.map { NSStringFromRect($0.frame) }.joined(separator: " | ")
        let issues = layoutDesyncIssues()
        let line = [
            "SplitLayout",
            "sidebarCollapsed=\(sidebarCollapsed)",
            "frames=\(frames)",
            "savedSidebar=\(savedSidebarWidth)",
            "savedList=\(savedListWidth)",
            "aligned=\(issues.isEmpty)",
            issues.isEmpty ? "" : "desync=\(issues.joined(separator: ","))"
        ].filter { !$0.isEmpty }.joined(separator: " ")
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// 唯一的程序化布局入口：两根分隔线都由 NSSplitView.setPosition 写下。
    private func applyPositions(sidebar: CGFloat, list: CGFloat, animated: Bool) {
        guard split.arrangedSubviews.count == 3 else { return }
        let layout = ReaderSplitLayout.finalize(
            total: split.bounds.width,
            divider: split.dividerThickness,
            sidebar: sidebar,
            list: list
        )
        let targetSidebar = layout.sidebar
        let targetList = layout.list
        positionAnimation?.invalidate()
        positionAnimation = nil
        if animated {
            let fromSidebar = split.arrangedSubviews[0].frame.width
            let fromList = split.arrangedSubviews[1].frame.width
            if abs(fromSidebar - targetSidebar) < 0.5, abs(fromList - targetList) < 0.5 {
                setDividerPositions(sidebar: targetSidebar, list: targetList)
                finishPositionAnimation()
                return
            }
            isAnimating = true
            positionAnimationToken += 1
            let token = positionAnimationToken
            let start = CACurrentMediaTime()
            let duration: TimeInterval = 0.2
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
                guard let self, token == self.positionAnimationToken else {
                    timer.invalidate()
                    return
                }
                let progress = min(1, (CACurrentMediaTime() - start) / duration)
                let eased = 0.5 - 0.5 * cos(progress * .pi)
                self.setDividerPositions(
                    sidebar: fromSidebar + (targetSidebar - fromSidebar) * eased,
                    list: fromList + (targetList - fromList) * eased
                )
                if progress >= 1 {
                    timer.invalidate()
                    self.positionAnimation = nil
                    self.setDividerPositions(sidebar: targetSidebar, list: targetList)
                    self.finishPositionAnimation()
                }
            }
            positionAnimation = timer
            RunLoop.main.add(timer, forMode: .common)
            timer.fire()
        } else {
            setDividerPositions(sidebar: targetSidebar, list: targetList)
            persistCollapsedState()
        }
    }

    private func setDividerPositions(sidebar: CGFloat, list: CGFloat) {
        let divider = split.dividerThickness
        let first = max(ReaderTheme.sidebarMiniWidth, sidebar)
        let second = first + divider + max(ReaderTheme.listMin, list)
        isApplyingPositions = true
        split.setPosition(second, ofDividerAt: 1)
        split.setPosition(first, ofDividerAt: 0)
        split.setPosition(second, ofDividerAt: 1)
        isApplyingPositions = false
        split.layoutSubtreeIfNeeded()
        publishSidebarWidth()
    }

    private func finishPositionAnimation() {
        isAnimating = false
        guard split.arrangedSubviews.count == 3 else { return }
        if split.arrangedSubviews[0].frame.width >= ReaderTheme.sidebarMin {
            savedSidebarWidth = split.arrangedSubviews[0].frame.width
            UserDefaults.standard.set(savedSidebarWidth, forKey: DefaultsKey.sidebarWidth)
        }
        if split.arrangedSubviews[1].frame.width >= ReaderTheme.listMin {
            savedListWidth = split.arrangedSubviews[1].frame.width
            UserDefaults.standard.set(savedListWidth, forKey: DefaultsKey.listWidth)
        }
        persistCollapsedState()
        publishSidebarWidth()
        logLayoutIfNeeded()
    }

    /// 检查分隔线与内容边界是否重合：相邻栏之间只能隔着 dividerThickness，不能重叠或留缝。
    func layoutDesyncIssues() -> [String] {
        let views = split.arrangedSubviews
        guard views.count == 3 else { return ["expected 3 panes"] }
        let divider = split.dividerThickness
        let total = split.bounds.width
        let height = split.bounds.height
        var issues: [String] = []
        let sidebar = views[0].frame
        let list = views[1].frame
        let reader = views[2].frame
        if abs(sidebar.minX) > 0.5 {
            issues.append("sidebarOrigin=\(sidebar.minX)")
        }
        if abs(list.minX - (sidebar.maxX + divider)) > 0.5 {
            issues.append("listOrigin=\(list.minX) expected=\(sidebar.maxX + divider)")
        }
        if abs(reader.minX - (list.maxX + divider)) > 0.5 {
            issues.append("readerOrigin=\(reader.minX) expected=\(list.maxX + divider)")
        }
        if abs(reader.maxX - total) > 0.5 {
            issues.append("readerMaxX=\(reader.maxX) total=\(total)")
        }
        if sidebar.width + 0.5 < ReaderTheme.sidebarMiniWidth {
            issues.append("sidebarBelowMini=\(sidebar.width)")
        }
        if list.width + 0.5 < ReaderTheme.listMin {
            issues.append("listBelowMin=\(list.width)")
        }
        if reader.width + 0.5 < ReaderTheme.readerMin, total + 0.5 >= ReaderTheme.windowMinWidth(divider: divider) {
            issues.append("readerBelowMin=\(reader.width)")
        }
        if sidebar.maxX > list.minX + 0.5 {
            issues.append("sidebarOverlapsList")
        }
        if list.maxX > reader.minX + 0.5 {
            issues.append("listOverlapsReader")
        }
        for (name, frame) in [("sidebar", sidebar), ("list", list), ("reader", reader)] {
            if abs(frame.minY) > 0.5 || abs(frame.height - height) > 0.5 {
                issues.append("\(name)Height=\(frame.height) y=\(frame.minY) expectedH=\(height)")
            }
        }
        return issues
    }

    private func hosting<Content: View>(_ root: Content) -> NSHostingController<AnyView> {
        let controller = NSHostingController(
            rootView: AnyView(
                root
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            )
        )
        controller.sizingOptions = []
        controller.view.clipsToBounds = true
        controller.view.focusRingType = .none
        controller.view.translatesAutoresizingMaskIntoConstraints = true
        controller.view.autoresizingMask = [.height]
        return controller
    }

    /// 先验证求解器的联动规则，再在真实 NSSplitView 上套用结果，确认分隔线对齐。
    private func exerciseSplitDragIfRequested() {
        guard CommandLine.arguments.contains("--exercise-split-drag") else { return }
        guard split.arrangedSubviews.count == 3 else { return }
        var failures: [String] = []
        failures.append(contentsOf: Self.exerciseSolver())

        let divider = split.dividerThickness
        let startSidebar: CGFloat = 220
        let startList: CGFloat = 360
        applyPositions(sidebar: startSidebar, list: startList, animated: false)
        split.layoutSubtreeIfNeeded()
        if let issues = nonEmpty(layoutDesyncIssues()) {
            failures.append("initial \(issues)")
        }

        let total = split.bounds.width
        let hold2 = startSidebar
        let hold3 = startSidebar + divider + startList
        var lastSidebar = startSidebar
        var lastList = startList
        // 向左拖 3 号线：先只缩列表，到下限后两线一起走，侧栏到迷你后一起停。
        var line3 = hold3
        while line3 >= ReaderSplitLayout.bounds(total: total, divider: divider).line3Min - 1 {
            let layout = ReaderSplitLayout.dragLine3(total: total, divider: divider, proposedLine3: line3, holdLine2: hold2)
            applyPositions(sidebar: layout.sidebar, list: layout.list, animated: false)
            split.layoutSubtreeIfNeeded()
            if let issues = nonEmpty(layoutDesyncIssues()) {
                failures.append("line3 left \(line3) \(issues)")
                break
            }
            if lastList > ReaderTheme.listMin + 0.5, layout.list + 0.5 < lastList, abs(layout.sidebar - lastSidebar) > 0.5 {
                failures.append("line3 moved line2 before list min list=\(layout.list) sidebar=\(layout.sidebar)")
                break
            }
            if abs(layout.list - ReaderTheme.listMin) < 0.5, layout.sidebar + 0.5 < lastSidebar, lastList > ReaderTheme.listMin + 0.5 {
                // first cascade frame: list just hit min
            }
            lastSidebar = layout.sidebar
            lastList = layout.list
            line3 -= 8
        }
        if lastList + 0.5 < ReaderTheme.listMin {
            failures.append("list compressed below min \(lastList)")
        }
        let atMini = ReaderSplitLayout.dragLine3(
            total: total,
            divider: divider,
            proposedLine3: 0,
            holdLine2: hold2
        )
        if abs(atMini.sidebar - ReaderTheme.sidebarMiniWidth) > 0.5 || abs(atMini.list - ReaderTheme.listMin) > 0.5 {
            failures.append("cascade stop sidebar=\(atMini.sidebar) list=\(atMini.list)")
        }
        applyPositions(sidebar: atMini.sidebar, list: atMini.list, animated: false)
        split.layoutSubtreeIfNeeded()
        if let issues = nonEmpty(layoutDesyncIssues()) {
            failures.append("at mini \(issues)")
        }

        // 反向：先恢复侧栏到按下时的宽度，列表保持下限，然后只动 3 号线。
        var reverse = atMini.line3(divider: divider)
        var restoredSidebar = false
        while reverse <= hold3 + 1 {
            let layout = ReaderSplitLayout.dragLine3(total: total, divider: divider, proposedLine3: reverse, holdLine2: hold2)
            applyPositions(sidebar: layout.sidebar, list: layout.list, animated: false)
            split.layoutSubtreeIfNeeded()
            if let issues = nonEmpty(layoutDesyncIssues()) {
                failures.append("line3 right \(reverse) \(issues)")
                break
            }
            if !restoredSidebar, abs(layout.sidebar - hold2) < 0.5 {
                restoredSidebar = true
                if abs(layout.list - ReaderTheme.listMin) > 0.5 {
                    failures.append("list grew before sidebar restored list=\(layout.list)")
                }
            }
            reverse += 8
        }

        // 单独拖 2 号线，列表撞下限后应推动 3 号线，阅读区不再被单边挤压到低于下限。
        applyPositions(sidebar: startSidebar, list: startList, animated: false)
        let line2Hold3 = startSidebar + divider + startList
        var line2 = startSidebar
        while line2 <= ReaderTheme.sidebarMax {
            let layout = ReaderSplitLayout.dragLine2(total: total, divider: divider, proposedLine2: line2, holdLine3: line2Hold3)
            applyPositions(sidebar: layout.sidebar, list: layout.list, animated: false)
            split.layoutSubtreeIfNeeded()
            if let issues = nonEmpty(layoutDesyncIssues()) {
                failures.append("line2 right \(line2) \(issues)")
                break
            }
            if layout.list + 0.5 < ReaderTheme.listMin {
                failures.append("line2 compressed list \(layout.list)")
                break
            }
            line2 += 8
        }

        applyPositions(sidebar: startSidebar, list: startList, animated: false)
        split.layoutSubtreeIfNeeded()
        if let issues = nonEmpty(layoutDesyncIssues()) {
            failures.append("restore \(issues)")
        }

        let settle = Self.settledSidebarWidth(current: 90)
        if abs(settle - ReaderTheme.sidebarMiniWidth) > 0.5 {
            failures.append("settle 90 -> \(settle)")
        }

        let line = failures.isEmpty
            ? "SplitDragExercise PASS cascade=true reverse=true layoutAligned=true minsHeld=true\n"
            : "SplitDragExercise FAIL \(failures.joined(separator: "; "))\n"
        FileHandle.standardError.write(Data(line.utf8))
        logLayoutIfNeeded()
    }

    static func exerciseSolver() -> [String] {
        var failures: [String] = []
        let divider: CGFloat = 1
        let total: CGFloat = 1200
        let hold2: CGFloat = 220
        let hold3: CGFloat = 220 + divider + 400

        let before = dragCheck(ReaderSplitLayout.dragLine3(total: total, divider: divider, proposedLine3: hold3 - 50, holdLine2: hold2), sidebar: 220, list: 350)
        failures.append(contentsOf: prefix("line3 before min", before))

        let atMin = ReaderSplitLayout.dragLine3(total: total, divider: divider, proposedLine3: hold2 + divider + ReaderTheme.listMin, holdLine2: hold2)
        failures.append(contentsOf: prefix("line3 at min", dragCheck(atMin, sidebar: 220, list: 280)))

        let cascaded = ReaderSplitLayout.dragLine3(total: total, divider: divider, proposedLine3: 120 + divider + ReaderTheme.listMin, holdLine2: hold2)
        failures.append(contentsOf: prefix("line3 cascade", dragCheck(cascaded, sidebar: 120, list: 280)))
        if abs(cascaded.line3(divider: divider) - (120 + divider + 280)) > 0.5 {
            failures.append("cascade line3 not moving with line2")
        }

        let stopped = ReaderSplitLayout.dragLine3(total: total, divider: divider, proposedLine3: 0, holdLine2: hold2)
        failures.append(contentsOf: prefix("line3 stop", dragCheck(stopped, sidebar: 76, list: 280)))

        let reversing = ReaderSplitLayout.dragLine3(total: total, divider: divider, proposedLine3: 150 + divider + ReaderTheme.listMin, holdLine2: hold2)
        failures.append(contentsOf: prefix("line3 reverse sidebar first", dragCheck(reversing, sidebar: 150, list: 280)))

        let restored = ReaderSplitLayout.dragLine3(total: total, divider: divider, proposedLine3: hold2 + divider + 360, holdLine2: hold2)
        failures.append(contentsOf: prefix("line3 after restore", dragCheck(restored, sidebar: 220, list: 360)))

        let line2Shrink = ReaderSplitLayout.dragLine2(total: total, divider: divider, proposedLine2: 260, holdLine3: hold3)
        failures.append(contentsOf: prefix("line2 shrink list", dragCheck(line2Shrink, sidebar: 260, list: 360)))

        let line2Cascade = ReaderSplitLayout.dragLine2(total: total, divider: divider, proposedLine2: 320, holdLine3: hold3)
        if line2Cascade.list + 0.5 < ReaderTheme.listMin {
            failures.append("line2 cascade list=\(line2Cascade.list)")
        }
        if abs(line2Cascade.list - ReaderTheme.listMin) > 0.5, line2Cascade.sidebar > 260 {
            // 320 sidebar with hold line3 621 => list = 621-320-1=300 still above 280
        }

        // 展开侧栏上限是 320，hold 列表 400 时扩到上限只会把列表收到 300，还到不了下限。
        // 用更接近下限的 hold，才能验证 2 号线右拖在列表触底后推动 3 号线。
        let tightHold3 = 200 + divider + 290
        let line2BeforeMin = ReaderSplitLayout.dragLine2(total: total, divider: divider, proposedLine2: 205, holdLine3: tightHold3)
        failures.append(contentsOf: prefix("line2 before min", dragCheck(line2BeforeMin, sidebar: 205, list: 285)))
        let line2AtListMin = ReaderSplitLayout.dragLine2(total: total, divider: divider, proposedLine2: 220, holdLine3: tightHold3)
        failures.append(contentsOf: prefix("line2 list min", dragCheck(line2AtListMin, sidebar: 220, list: 280)))

        let settleMini = settledSidebarWidth(current: 90)
        if abs(settleMini - ReaderTheme.sidebarMiniWidth) > 0.5 {
            failures.append("settle 90 -> \(settleMini)")
        }
        let settleMin = settledSidebarWidth(current: 141)
        if abs(settleMin - ReaderTheme.sidebarMin) > 0.5 {
            failures.append("settle 141 -> \(settleMin)")
        }
        return failures
    }

    private static func dragCheck(_ layout: ReaderSplitLayout, sidebar: CGFloat, list: CGFloat) -> [String] {
        var issues: [String] = []
        if abs(layout.sidebar - sidebar) > 0.5 {
            issues.append("sidebar=\(layout.sidebar) expected=\(sidebar)")
        }
        if abs(layout.list - list) > 0.5 {
            issues.append("list=\(layout.list) expected=\(list)")
        }
        return issues
    }

    private static func prefix(_ name: String, _ issues: [String]) -> [String] {
        issues.map { "\(name) \($0)" }
    }

    private func nonEmpty(_ issues: [String]) -> String? {
        issues.isEmpty ? nil : issues.joined(separator: ",")
    }
}

struct WindowTitleSync: NSViewRepresentable {
    var title: String
    var subtitle: String = ""
    var hidesSystemTitle: Bool = false

    func makeNSView(context: Context) -> WindowChromeView {
        WindowChromeView(frame: .zero)
    }

    func updateNSView(_ view: WindowChromeView, context: Context) {
        view.representedTitle = title
        view.representedSubtitle = subtitle
        view.hidesSystemTitle = hidesSystemTitle
        DispatchQueue.main.async {
            view.applyChrome()
        }
    }
}

/// 同步窗口标题，并把窗口限制在当前屏幕的 visibleFrame 内（不含菜单栏和程序坞）。
final class WindowChromeView: NSView {
    var representedTitle: String = ""
    var representedSubtitle: String = ""
    var hidesSystemTitle = false
    private var observers: [NSObjectProtocol] = []
    private weak var observedWindow: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyChrome()
        startObserving()
    }

    func applyChrome() {
        guard let window else { return }
        if !representedTitle.isEmpty, window.title != representedTitle {
            window.title = representedTitle
        }
        if window.subtitle != representedSubtitle {
            window.subtitle = representedSubtitle
        }
        let visibility: NSWindow.TitleVisibility = hidesSystemTitle ? .hidden : .visible
        if window.titleVisibility != visibility {
            window.titleVisibility = visibility
        }
        WindowPlacement.fit(window)
    }

    private func startObserving() {
        guard let window, observedWindow !== window else { return }
        stopObserving()
        observedWindow = window
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSApplication.didChangeScreenParametersNotification
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: name == NSApplication.didChangeScreenParametersNotification ? nil : window, queue: .main) { [weak self] _ in
                self?.applyChrome()
            }
        }
    }

    private func stopObserving() {
        let center = NotificationCenter.default
        observers.forEach { center.removeObserver($0) }
        observers.removeAll()
        observedWindow = nil
    }

    deinit {
        stopObserving()
    }
}

enum WindowPlacement {
    nonisolated(unsafe) private static var didLog = false

    /// 只用 AppKit 的 visibleFrame（左下原点）把窗口夹在菜单栏下方、程序坞内侧。
    static func fit(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var frame = window.frame
        let minSize = window.minSize
        frame.size.width = min(max(frame.width, min(minSize.width, visible.width)), visible.width)
        frame.size.height = min(max(frame.height, min(minSize.height, visible.height)), visible.height)
        frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.height)
        if !framesEqual(frame, window.frame) {
            window.setFrame(frame, display: true)
        }
        logIfNeeded(window: window, screen: screen, visible: visible, fitted: window.frame)
    }

    private static func logIfNeeded(window: NSWindow, screen: NSScreen, visible: NSRect, fitted: NSRect) {
        let payload: [String: Any] = [
            "screenFrame": NSStringFromRect(screen.frame),
            "visibleFrame": NSStringFromRect(visible),
            "windowFrame": NSStringFromRect(fitted),
            "gapAboveDock": fitted.minY - visible.minY,
            "gapBelowMenu": visible.maxY - fitted.maxY,
            "gapLeftOfVisible": fitted.minX - visible.minX,
            "fitsVisible": NSContainsRect(visible, fitted)
        ]
        UserDefaults.standard.set(payload, forKey: "lastWindowPlacement")
        guard !didLog else { return }
        didLog = true
        let line = [
            "WindowPlacement AppKit",
            "screen=\(NSStringFromRect(screen.frame))",
            "visible=\(NSStringFromRect(visible))",
            "window=\(NSStringFromRect(fitted))",
            "gapAboveDock=\(fitted.minY - visible.minY)",
            "gapBelowMenu=\(visible.maxY - fitted.maxY)",
            "fits=\(NSContainsRect(visible, fitted))"
        ].joined(separator: " ")
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    private static func framesEqual(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.origin.x - b.origin.x) < 0.5
            && abs(a.origin.y - b.origin.y) < 0.5
            && abs(a.width - b.width) < 0.5
            && abs(a.height - b.height) < 0.5
    }
}
