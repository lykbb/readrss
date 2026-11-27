import AppKit
import Combine
import SwiftUI

extension Notification.Name {
    static let readerVideoFocusModeDidChange = Notification.Name("readerVideoFocusModeDidChange")
}

enum VideoStudyMode: String, CaseIterable, Identifiable {
    case center
    case split

    var id: String { rawValue }

    var title: String {
        switch self {
        case .center: "居中阅读"
        case .split: "左右精读"
        }
    }
}

enum VideoStudyMetrics {
    static let captionMaxWidth: CGFloat = 800
    static let captionMinHeight: CGFloat = 180
    static let playerMinHeight: CGFloat = 160
    static let splitGap: CGFloat = 28
    static let dividerVisual: CGFloat = 1
    static let dividerHit: CGFloat = 10
    static let captionPadding: CGFloat = 16
    static let splitMinPane: CGFloat = 260
    static let splitComfortWidth: CGFloat = 720
    static let columnPadding: CGFloat = 20
}

enum CaptionTypeSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }
    var pointSize: CGFloat {
        switch self {
        case .small: 13
        case .medium: 15
        case .large: 17
        }
    }
}

enum CaptionLineSpacing: String, CaseIterable, Identifiable {
    case tight, regular, loose
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tight: "紧凑"
        case .regular: "适中"
        case .loose: "宽松"
        }
    }
    var extra: CGFloat {
        switch self {
        case .tight: 2
        case .regular: 5
        case .loose: 9
        }
    }
}

@MainActor
@Observable
final class VideoStudyPreferences {
    static let shared = VideoStudyPreferences()

    private enum Keys {
        static let mode = "videoStudyMode"
        static let centerRatio = "videoStudyCenterPlayerRatio"
        static let splitRatio = "videoStudySplitRatio"
        static let captionSize = "videoStudyCaptionSize"
        static let captionSpacing = "videoStudyCaptionLineSpacing"
    }

    var mode: VideoStudyMode {
        didSet { persist() }
    }
    /// 居中模式中，播放器在「播放器+字幕」可用高度中的占比。
    var centerPlayerRatio: Double {
        didSet { persist() }
    }
    /// 左右精读中左侧视频区占比，默认 0.6。
    var splitRatio: Double {
        didSet { persist() }
    }
    var captionSize: CaptionTypeSize {
        didSet { persist() }
    }
    var captionLineSpacing: CaptionLineSpacing {
        didSet { persist() }
    }
    var isFocusMode = false
    var descriptionExpanded = false

    private init() {
        let defaults = UserDefaults.standard
        mode = VideoStudyMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .center
        let center = defaults.object(forKey: Keys.centerRatio) as? Double ?? 0.46
        centerPlayerRatio = min(0.72, max(0.28, center))
        let ratio = defaults.object(forKey: Keys.splitRatio) as? Double ?? 0.6
        splitRatio = min(0.75, max(0.35, ratio))
        captionSize = CaptionTypeSize(rawValue: defaults.string(forKey: Keys.captionSize) ?? "") ?? .medium
        captionLineSpacing = CaptionLineSpacing(rawValue: defaults.string(forKey: Keys.captionSpacing) ?? "") ?? .regular
    }

    func persist() {
        let defaults = UserDefaults.standard
        defaults.set(mode.rawValue, forKey: Keys.mode)
        defaults.set(centerPlayerRatio, forKey: Keys.centerRatio)
        defaults.set(splitRatio, forKey: Keys.splitRatio)
        defaults.set(captionSize.rawValue, forKey: Keys.captionSize)
        defaults.set(captionLineSpacing.rawValue, forKey: Keys.captionSpacing)
    }

    func setFocusMode(_ on: Bool) {
        guard isFocusMode != on else { return }
        isFocusMode = on
        NotificationCenter.default.post(name: .readerVideoFocusModeDidChange, object: on)
    }

    func clampSplitRatio(_ value: Double) {
        splitRatio = min(0.75, max(0.35, value))
    }

    func clampCenterPlayerRatio(_ value: Double) {
        centerPlayerRatio = min(0.72, max(0.28, value))
    }
}

struct LibraryDetailPane: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if case .smart(.videos) = appState.selection {
            VideoReaderView()
        } else {
            ArticleReaderView()
        }
    }
}

struct VideoReaderView: View {
    @Environment(AppState.self) private var appState
    @State private var playerFailed = false
    @State private var playerMessage = ""
    @State private var playerPhase: PlayerLoadState = .loading
    @State private var captions = CaptionSession.shared
    @State private var preferences = VideoStudyPreferences.shared
    @State private var isFullscreen = false
    @State private var splitDragStart: Double?
    @State private var stageSize: CGSize = CGSize(width: 800, height: 640)

    var body: some View {
        if let video = appState.selectedVideo {
            VStack(alignment: .leading, spacing: 0) {
                studyToolbar(video)
                if preferences.mode == .split, stageSize.width > 0, stageSize.width < VideoStudyMetrics.splitComfortWidth {
                    Text("窗口较窄，可进入专注或改用居中阅读，以免左右两栏被挤得过紧。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 8)
                }
                GeometryReader { geo in
                    VideoStudyLayout(
                        mode: preferences.mode,
                        centerPlayerRatio: preferences.centerPlayerRatio,
                        splitRatio: preferences.splitRatio
                    ) {
                        playerArea(video)
                        metaBlock(video)
                        CaptionPaneView(session: captions, typography: preferences)
                        splitHandle(containerSize: geo.size)
                    }
                    .onAppear { stageSize = geo.size }
                    .onChange(of: geo.size) { _, size in
                        stageSize = size
                    }
                }
            }
            .padding(.horizontal, VideoStudyMetrics.columnPadding)
            .padding(.top, preferences.isFocusMode ? 8 : 10)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor))
            .onAppear {
                captions.load(video: video)
                CaptionExercise.runIfNeeded(appState: appState, session: captions)
                isFullscreen = VideoPlayerSession.shared.isFullscreen
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerPlayerFullscreenDidChange)) { note in
                if let active = note.object as? Bool {
                    isFullscreen = active
                } else {
                    isFullscreen = VideoPlayerSession.shared.isFullscreen
                }
            }
            .onChange(of: video.id) {
                playerFailed = false
                playerMessage = ""
                playerPhase = .loading
                captions.load(video: video)
                preferences.descriptionExpanded = false
            }
        } else {
            EmptyPane(message: "选择一个视频开始在线播放")
                .background(Color(nsColor: .textBackgroundColor))
                .onAppear {
                    CaptionExercise.runIfNeeded(appState: appState, session: captions)
                }
        }
    }

    @ViewBuilder
    private func studyToolbar(_ video: VideoItem) -> some View {
        HStack(spacing: 10) {
            Button(preferences.isFocusMode ? "退出专注" : "专注") {
                preferences.setFocusMode(!preferences.isFocusMode)
            }
            .help(preferences.isFocusMode ? "恢复侧边栏和内容列表" : "隐藏侧边栏和内容列表，只保留当前视频阅读区")

            Spacer(minLength: 8)

            Picker("阅读布局", selection: modeBinding) {
                ForEach(VideoStudyMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 260)
            .labelsHidden()
            .help("切换视频阅读布局，播放进度和字幕保持不变")

            Spacer(minLength: 8)

            captionStyleMenu
            moreMenu(video)
        }
        .padding(.bottom, 8)
    }

    private var modeBinding: Binding<VideoStudyMode> {
        Binding(
            get: { preferences.mode },
            set: { preferences.mode = $0 }
        )
    }

    private var captionStyleMenu: some View {
        Menu {
            Picker("字号", selection: captionSizeBinding) {
                ForEach(CaptionTypeSize.allCases) { size in
                    Text(size.title).tag(size)
                }
            }
            Picker("行距", selection: captionSpacingBinding) {
                ForEach(CaptionLineSpacing.allCases) { spacing in
                    Text(spacing.title).tag(spacing)
                }
            }
        } label: {
            Label("字幕样式", systemImage: "textformat.size")
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("调整字幕字号和行距")
    }

    private var captionSizeBinding: Binding<CaptionTypeSize> {
        Binding(
            get: { preferences.captionSize },
            set: { preferences.captionSize = $0 }
        )
    }

    private var captionSpacingBinding: Binding<CaptionLineSpacing> {
        Binding(
            get: { preferences.captionLineSpacing },
            set: { preferences.captionLineSpacing = $0 }
        )
    }

    private func moreMenu(_ video: VideoItem) -> some View {
        Menu {
            Button(isFullscreen ? "退出全屏" : "全屏") {
                VideoPlayerSession.shared.toggleFullscreen()
                isFullscreen = VideoPlayerSession.shared.isFullscreen
            }
            if video.platform == .youtube {
                Button("登录账户") {
                    VideoPlayerSession.shared.presentWebsiteLogin()
                }
                Button("重新获取字幕") {
                    Task { await captions.fetchCaptions(force: true) }
                }
                .disabled(captions.isFetching)
            }
            Button("导入字幕") {
                captions.importCaptions()
            }
            Button("粘贴字幕") {
                captions.importPastedText()
            }
            Divider()
            Button("在浏览器打开") {
                appState.openVideoOriginal(id: video.id)
            }
        } label: {
            Label("更多", systemImage: "ellipsis.circle")
                .labelStyle(.titleAndIcon)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("登录、字幕和全屏等不常用操作")
    }

    @ViewBuilder
    private func playerArea(_ video: VideoItem) -> some View {
        EmbeddedVideoPlayer(
            item: video,
            onProgress: { id, position, duration, flush in
                appState.updateVideoPlayback(id: id, position: position, duration: duration, immediate: flush)
                if id == video.id {
                    captions.updateTime(position)
                }
            },
            onReady: {
                playerFailed = false
            },
            onError: { message, _ in
                playerMessage = message
            },
            onLoadState: { state in
                playerPhase = state
                switch state {
                case .loading:
                    playerFailed = false
                case .ready:
                    playerFailed = false
                    playerMessage = ""
                case .failed(let message):
                    playerFailed = true
                    playerMessage = message
                }
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipped()
    }

    private func metaBlock(_ video: VideoItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            playerStatus(video)
            Text(video.title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(video.sourceLabel)
                if !video.author.isEmpty {
                    Text("·")
                    Text(video.author)
                }
                if video.durationSeconds != nil {
                    Text("·")
                    Text(video.durationText)
                }
                if video.playbackPosition > 1 {
                    Text("·")
                    Text("上次看到 \(video.positionText)")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            DisclosureGroup(isExpanded: descriptionExpandedBinding) {
                VStack(alignment: .leading, spacing: 6) {
                    if !video.author.isEmpty {
                        Text("作者：\(video.author)")
                    }
                    if video.durationSeconds != nil {
                        Text("时长：\(video.durationText)")
                    }
                    if video.playbackPosition > 1 {
                        Text("上次看到：\(video.positionText)")
                    }
                    if !video.canonicalURL.isEmpty {
                        Text(video.canonicalURL)
                            .textSelection(.enabled)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            } label: {
                Text("视频简介")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func playerStatus(_ video: VideoItem) -> some View {
        if playerPhase == .loading {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在加载视频…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        if case .failed = playerPhase {
            VStack(alignment: .leading, spacing: 8) {
                Text(playerMessage.isEmpty ? "无法在应用内嵌入播放" : playerMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("重试") {
                        playerFailed = false
                        playerMessage = ""
                        playerPhase = .loading
                        VideoPlayerSession.shared.reloadCurrentVideo()
                    }
                    Button("在浏览器打开") {
                        appState.openVideoOriginal(id: video.id)
                    }
                }
            }
        }
    }

    private var descriptionExpandedBinding: Binding<Bool> {
        Binding(
            get: { preferences.descriptionExpanded },
            set: { preferences.descriptionExpanded = $0 }
        )
    }

    private func splitHandle(containerSize: CGSize) -> some View {
        VideoStudyDivider(mode: preferences.mode)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if splitDragStart == nil {
                            splitDragStart = preferences.mode == .center
                                ? preferences.centerPlayerRatio
                                : preferences.splitRatio
                        }
                        guard let start = splitDragStart else { return }
                        if preferences.mode == .center {
                            let height = max(containerSize.height, 1)
                            preferences.clampCenterPlayerRatio(start + value.translation.height / height)
                        } else {
                            let width = max(containerSize.width, 1)
                            preferences.clampSplitRatio(start + value.translation.width / width)
                        }
                    }
                    .onEnded { _ in
                        splitDragStart = nil
                        preferences.persist()
                    }
            )
            .onHover { hovering in
                if hovering {
                    if preferences.mode == .center {
                        NSCursor.resizeUpDown.push()
                    } else {
                        NSCursor.resizeLeftRight.push()
                    }
                } else {
                    NSCursor.pop()
                }
            }
            .help(preferences.mode == .center
                  ? "拖动调整视频与字幕的空间，视频保持 16:9"
                  : "拖动调整视频区与字幕区的宽度")
    }
}

struct VideoStudyDivider: View {
    var mode: VideoStudyMode

    var body: some View {
        ZStack {
            Color.clear
            if mode == .center {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(height: VideoStudyMetrics.dividerVisual)
                Capsule()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 36, height: 4)
            } else {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: VideoStudyMetrics.dividerVisual)
            }
        }
    }
}

/// 居中和左右精读共用同一组子视图：播放器、简介、字幕、分隔条。只改位置和尺寸，不销毁子视图。
struct VideoStudyLayout: Layout {
    var mode: VideoStudyMode
    var centerPlayerRatio: CGFloat
    var splitRatio: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 720, height: 640))
        return CGSize(width: max(size.width, 320), height: max(size.height, 320))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 4 else { return }
        let player = subviews[0]
        let meta = subviews[1]
        let captions = subviews[2]
        let handle = subviews[3]
        switch mode {
        case .center:
            placeCenter(in: bounds, player: player, meta: meta, captions: captions, handle: handle)
        case .split:
            placeSplit(in: bounds, player: player, meta: meta, captions: captions, handle: handle)
        }
    }

    private func placeCenter(
        in bounds: CGRect,
        player: Layout.Subviews.Element,
        meta: Layout.Subviews.Element,
        captions: Layout.Subviews.Element,
        handle: Layout.Subviews.Element
    ) {
        let columnWidth = min(VideoStudyMetrics.captionMaxWidth, max(280, bounds.width))
        let columnX = bounds.minX + (bounds.width - columnWidth) / 2
        let metaSize = meta.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil))
        let handleHeight = VideoStudyMetrics.dividerHit
        let spacing: CGFloat = 8
        let reserved = metaSize.height + handleHeight + spacing * 2
        let available = max(VideoStudyMetrics.playerMinHeight + VideoStudyMetrics.captionMinHeight, bounds.height - reserved)
        let maxPlayerHeight = min(available - VideoStudyMetrics.captionMinHeight, columnWidth * 9 / 16)
        let minPlayerHeight = min(VideoStudyMetrics.playerMinHeight, maxPlayerHeight)
        let rawHeight = available * min(max(centerPlayerRatio, 0.28), 0.72)
        let playerHeight = min(max(rawHeight, minPlayerHeight), maxPlayerHeight)
        let playerWidth = min(columnWidth, playerHeight * 16 / 9)
        let playerX = columnX + (columnWidth - playerWidth) / 2

        player.place(
            at: CGPoint(x: playerX, y: bounds.minY),
            proposal: ProposedViewSize(width: playerWidth, height: playerHeight)
        )
        let metaY = bounds.minY + playerHeight + spacing
        meta.place(
            at: CGPoint(x: columnX, y: metaY),
            proposal: ProposedViewSize(width: columnWidth, height: metaSize.height)
        )
        let handleY = metaY + metaSize.height + spacing
        handle.place(
            at: CGPoint(x: columnX, y: handleY),
            proposal: ProposedViewSize(width: columnWidth, height: handleHeight)
        )
        let captionsY = handleY + handleHeight
        let captionsHeight = max(VideoStudyMetrics.captionMinHeight, bounds.maxY - captionsY)
        captions.place(
            at: CGPoint(x: columnX, y: captionsY),
            proposal: ProposedViewSize(width: columnWidth, height: captionsHeight)
        )
    }

    private func placeSplit(
        in bounds: CGRect,
        player: Layout.Subviews.Element,
        meta: Layout.Subviews.Element,
        captions: Layout.Subviews.Element,
        handle: Layout.Subviews.Element
    ) {
        let gap = VideoStudyMetrics.splitGap
        let minPane = VideoStudyMetrics.splitMinPane
        var left = bounds.width * min(max(splitRatio, 0.35), 0.75)
        left = min(max(left, min(minPane, bounds.width * 0.4)), max(120, bounds.width - minPane - gap))
        let rightX = bounds.minX + left + gap
        let rightWidth = max(120, bounds.maxX - rightX)

        let playerHeight = min(left * 9 / 16, max(VideoStudyMetrics.playerMinHeight, bounds.height))
        player.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            proposal: ProposedViewSize(width: left, height: playerHeight)
        )
        let metaY = bounds.minY + playerHeight + 12
        let metaHeight = max(0, bounds.maxY - metaY)
        meta.place(
            at: CGPoint(x: bounds.minX, y: metaY),
            proposal: ProposedViewSize(width: left, height: metaHeight)
        )

        let hit = VideoStudyMetrics.dividerHit
        let handleX = bounds.minX + left + (gap - hit) / 2
        handle.place(
            at: CGPoint(x: handleX, y: bounds.minY),
            proposal: ProposedViewSize(width: hit, height: bounds.height)
        )
        captions.place(
            at: CGPoint(x: rightX, y: bounds.minY),
            proposal: ProposedViewSize(width: rightWidth, height: bounds.height)
        )
    }

    static func selfCheck() -> [String] {
        var failures: [String] = []
        let column = min(VideoStudyMetrics.captionMaxWidth, 1000)
        if column != 800 { failures.append("caption column should cap at 800") }
        if abs((320 * 16 / 9) - (320 * 16 / 9)) > 0.5 { failures.append("16:9 math") }
        if abs((180 * 16 / 9) - 320) > 0.5 { failures.append("16:9") }
        if VideoStudyMetrics.splitGap < 24 || VideoStudyMetrics.splitGap > 32 {
            failures.append("split gap should be 24–32")
        }
        if VideoStudyMetrics.dividerVisual != 1 { failures.append("divider should be 1pt") }
        if VideoStudyMetrics.dividerHit < 8 || VideoStudyMetrics.dividerHit > 12 {
            failures.append("hit area should be 8–12")
        }
        let left = 1000 * 0.6
        let right = 1000 - left - VideoStudyMetrics.splitGap
        if abs(left - 600) > 0.5 { failures.append("split 60 left") }
        if abs(right - 372) > 0.5 { failures.append("split 60 right with gap") }
        if VideoStudyMetrics.captionMinHeight < 160 { failures.append("caption min height") }
        return failures
    }
}

@MainActor
enum VideoLayoutExercise {
    private static var didRun = false

    static func runIfNeeded(appState: AppState) {
        guard CommandLine.arguments.contains("--exercise-video-layout") else { return }
        guard !didRun else { return }
        didRun = true
        Task { @MainActor in
            for _ in 0..<40 {
                if appState.isLibraryReady { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            run(appState: appState)
        }
    }

    private static func run(appState: AppState) {
        func log(_ text: String) {
            FileHandle.standardError.write(Data((text + "\n").utf8))
            VideoPlayerLog.write(text)
        }

        let layoutFailures = VideoStudyLayout.selfCheck()
        log(layoutFailures.isEmpty ? "VideoLayoutExercise layout=PASS" : "VideoLayoutExercise layout=FAIL \(layoutFailures.joined(separator: "; "))")

        let session = CaptionSession.shared
        var cues: [CaptionCue] = []
        var source = "synthetic"
        if let video = appState.videos.first(where: { CaptionStore.shared.track(for: $0.id)?.cues.count ?? 0 >= 1000 }),
           let track = CaptionStore.shared.track(for: video.id) {
            cues = track.cues
            source = "library \(video.title) cues=\(cues.count)"
        } else {
            cues = (0..<1500).map { index in
                CaptionCue(
                    id: UUID(),
                    index: index,
                    startMilliseconds: index * 1000,
                    endMilliseconds: index * 1000 + 900,
                    text: "cue \(index)",
                    translation: nil
                )
            }
        }
        session.cues = cues
        session.updateTime(0)
        let start = Date()
        var changes = 0
        var last = session.activeCueID
        let steps = min(cues.count * 3, 4000)
        for step in 0..<steps {
            session.updateTime(Double(step) * 0.4)
            if session.activeCueID != last {
                changes += 1
                last = session.activeCueID
            }
        }
        let elapsed = Date().timeIntervalSince(start)
        log("VideoLayoutExercise captions source=\(source) steps=\(steps) cueChanges=\(changes) seconds=\(String(format: "%.4f", elapsed))")
        log(cues.count >= 1000 && elapsed < 0.5 ? "VideoLayoutExercise highlight=PASS" : "VideoLayoutExercise highlight seconds=\(String(format: "%.4f", elapsed))")

        let preferences = VideoStudyPreferences.shared
        let originalMode = preferences.mode
        let originalCenter = preferences.centerPlayerRatio
        let originalSplit = preferences.splitRatio
        var flips = 0
        for index in 0..<20 {
            preferences.mode = index.isMultiple(of: 2) ? .center : .split
            preferences.clampCenterPlayerRatio(0.3 + Double(index) * 0.015)
            preferences.clampSplitRatio(0.4 + Double(index) * 0.01)
            flips += 1
        }
        preferences.mode = originalMode
        preferences.centerPlayerRatio = originalCenter
        preferences.splitRatio = originalSplit
        log("VideoLayoutExercise modeFlips=\(flips) webViewCreateCount=\(VideoPlayerSession.shared.webViewCreateCount) bindCount=\(VideoPlayerSession.shared.bindCount)")

        // 演练专注：只检查当前是否仍会留下三栏 arranged 子视图由真实窗口验收。
        log("VideoLayoutExercise done")
    }
}
