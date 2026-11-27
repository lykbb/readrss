import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
@Observable
final class CaptionSession {
    static let shared = CaptionSession()

    var video: VideoItem?
    var track: CaptionTrack?
    var cues: [CaptionCue] = []
    var mode: CaptionDisplayMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "videoStudyCaptionMode") }
    }
    var searchText = ""
    var followPlayback: Bool {
        didSet { UserDefaults.standard.set(followPlayback, forKey: "videoStudyFollowPlayback") }
    }
    private var playbackTime: Double = 0
    var isFetching = false
    var isTranslating = false
    var statusMessage: String?
    var warningMessage: String?
    private(set) var activeCueID: UUID?

    init() {
        let defaults = UserDefaults.standard
        mode = CaptionDisplayMode(rawValue: defaults.string(forKey: "videoStudyCaptionMode") ?? "") ?? .original
        if defaults.object(forKey: "videoStudyFollowPlayback") == nil {
            followPlayback = true
        } else {
            followPlayback = defaults.bool(forKey: "videoStudyFollowPlayback")
        }
    }

    var hasAnyTranslation: Bool {
        cues.contains { $0.translation?.isEmpty == false }
    }

    var showsOriginal: Bool {
        mode != .translated || !hasAnyTranslation
    }

    var showsTranslation: Bool {
        mode != .original && hasAnyTranslation
    }

    /// 合并警告、翻译状态与获取说明，只保留一条简短提示。
    var compactNotice: String? {
        if isTranslating {
            return "正在翻译…"
        }
        if isFetching {
            return "正在获取字幕…"
        }
        if let warning = warningMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !warning.isEmpty {
            return warning
        }
        if mode != .original, !hasAnyTranslation {
            return canTranslate ? "尚未完成翻译，先显示原文。" : "未配置翻译模型，先显示原文。"
        }
        return nil
    }

    var visibleCues: [CaptionCue] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return cues }
        return cues.filter { cue in
            cue.text.localizedCaseInsensitiveContains(query)
                || (cue.translation ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    var canTranslate: Bool {
        ModelCredentialStore.shared.isConfigured
    }

    func load(video: VideoItem) {
        guard self.video?.id != video.id else { return }
        self.video = video
        searchText = ""
        playbackTime = video.playbackPosition
        refreshActiveCue()
        statusMessage = nil
        warningMessage = nil
        isFetching = false
        isTranslating = false
        if let stored = CaptionStore.shared.track(for: video.id) {
            apply(track: stored)
            statusMessage = stored.source == .imported ? "已使用本地导入的字幕。" : "已使用本地保存的字幕。"
        } else {
            track = nil
            cues = []
            if video.platform == .youtube {
                Task { await fetchCaptions(force: false) }
            } else {
                warningMessage = CaptionFetchFailure.unsupportedPlatform.userMessage
            }
        }
    }

    func updateTime(_ seconds: Double) {
        playbackTime = max(0, seconds)
        refreshActiveCue()
    }

    private func refreshActiveCue() {
        let newID: UUID?
        if cues.isEmpty {
            newID = nil
        } else if let current = cues.first(where: { $0.contains(time: playbackTime) }) {
            newID = current.id
        } else if let previous = cues.last(where: { $0.startSeconds <= playbackTime }) {
            newID = previous.id
        } else {
            newID = cues.first?.id
        }
        if activeCueID != newID {
            activeCueID = newID
        }
    }

    /// 播放器拦截到字幕正文时写入精读区。不覆盖用户已导入的字幕。
    func ingestPlayerCaptions(videoID: String, cues: [CaptionCue], sourceURL: String) {
        guard let video, video.videoID == videoID else { return }
        if track?.source == .imported { return }
        let normalized = CaptionTextNormalizer.normalize(cues: cues)
        guard !normalized.isEmpty else { return }
        let hash = CaptionStore.hash(of: normalized.map(\.text).joined(separator: "\n"))
        if track?.textHash == hash { return }
        let saved = CaptionTrack(
            id: UUID(),
            videoID: video.id,
            platform: video.platform,
            platformVideoID: video.videoID,
            source: .fetched,
            language: "en",
            kind: .unknown,
            label: "播放器字幕",
            textHash: hash,
            cues: normalized,
            createdAt: Date(),
            updatedAt: Date()
        )
        do {
            try CaptionStore.shared.save(track: saved)
            apply(track: saved)
            warningMessage = nil
            statusMessage = "已从播放器获取 \(normalized.count) 条字幕，并保存在本地。"
            CaptionFetchLog.write("ingested player captions video=\(videoID) cues=\(normalized.count)")
        } catch {
            CaptionFetchLog.write("ingest save failed video=\(videoID) error=\(error.localizedDescription)")
        }
    }

    func seek(to cue: CaptionCue) {
        playbackTime = cue.startSeconds
        refreshActiveCue()
        VideoPlayerSession.shared.seek(to: cue.startSeconds)
    }

    func fetchCaptions(force: Bool) async {
        guard let video else { return }
        if video.platform != .youtube {
            warningMessage = CaptionFetchFailure.unsupportedPlatform.userMessage
            return
        }
        if isFetching { return }
        if !force, track != nil { return }
        let targetID = video.id
        isFetching = true
        statusMessage = "正在检测并获取字幕…"
        warningMessage = nil
        do {
            let result = try await YouTubeCaptionFetcher.fetchEnglishCues(videoID: video.videoID)
            let normalized = CaptionTextNormalizer.normalize(cues: result.cues)
            guard !normalized.isEmpty else { throw CaptionFetchFailure.emptyResult }
            let hash = CaptionStore.hash(of: normalized.map(\.text).joined(separator: "\n"))
            let saved = CaptionTrack(
                id: UUID(),
                videoID: video.id,
                platform: video.platform,
                platformVideoID: video.videoID,
                source: .fetched,
                language: result.info.languageCode,
                kind: result.info.kind == "asr" ? .asr : .manual,
                label: result.info.name.isEmpty ? "YouTube 英文字幕" : result.info.name,
                textHash: hash,
                cues: normalized,
                createdAt: Date(),
                updatedAt: Date()
            )
            if track?.textHash != hash || self.video?.id != targetID {
                try CaptionStore.shared.save(track: saved)
            }
            guard self.video?.id == targetID else { return }
            if track?.textHash != hash {
                apply(track: saved)
            }
            let kindText = saved.kind == .asr ? "自动生成" : "已发布"
            statusMessage = "已获取 \(normalized.count) 条英文字幕（\(kindText)，已整理断句并保存在本地）。"
        } catch let failure as CaptionFetchFailure {
            guard self.video?.id == targetID else { return }
            warningMessage = failure.userMessage
            statusMessage = nil
        } catch {
            guard self.video?.id == targetID else { return }
            warningMessage = CaptionFetchFailure.network(error.localizedDescription).userMessage
            statusMessage = nil
        }
        if self.video?.id == targetID {
            isFetching = false
        }
    }

    func importCaptions() {
        guard let video else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "导入字幕"
        panel.message = "选择 SRT、VTT 或带时间戳的字幕文本。时间戳会保留，不会下载视频。"
        panel.allowedContentTypes = [
            UTType(filenameExtension: "srt") ?? .plainText,
            UTType(filenameExtension: "vtt") ?? .plainText,
            .plainText,
            .utf8PlainText
        ]
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.importFile(url, for: video)
        }
    }

    func importPastedText() {
        guard let video else { return }
        CaptionPastePanel.present { [weak self] text in
            self?.importText(text, for: video, label: "粘贴的字幕")
        }
    }

    func importFile(_ url: URL, for video: VideoItem) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try Data(contentsOf: url)
            try importParsed(data: data, filenameHint: url.lastPathComponent, label: url.lastPathComponent, for: video)
        } catch let error as SubtitleParser.ParseError {
            warningMessage = error.userMessage
        } catch {
            warningMessage = "无法读取字幕文件：\(error.localizedDescription)"
        }
    }

    func importText(_ text: String, for video: VideoItem, label: String) {
        do {
            try importParsed(data: Data(text.utf8), filenameHint: "paste.txt", label: label, for: video)
        } catch let error as SubtitleParser.ParseError {
            warningMessage = error.userMessage
        } catch {
            warningMessage = "无法导入字幕文本：\(error.localizedDescription)"
        }
    }

    private func importParsed(data: Data, filenameHint: String, label: String, for video: VideoItem) throws {
        let parsed = try SubtitleParser.parse(data: data, filenameHint: filenameHint)
        let normalized = CaptionTextNormalizer.normalize(cues: parsed.cues)
        guard !normalized.isEmpty else { throw SubtitleParser.ParseError.noCues }
        let hash = CaptionStore.hash(of: normalized.map(\.text).joined(separator: "\n"))
        let saved = CaptionTrack(
            id: UUID(),
            videoID: video.id,
            platform: video.platform,
            platformVideoID: video.videoID,
            source: .imported,
            language: "und",
            kind: .imported,
            label: label,
            textHash: hash,
            cues: normalized,
            createdAt: Date(),
            updatedAt: Date()
        )
        try CaptionStore.shared.save(track: saved)
        apply(track: saved)
        warningMessage = nil
        statusMessage = "已导入 \(normalized.count) 条字幕（\(parsed.format.uppercased())），时间戳已保留。"
    }

    func translateIfNeeded() async {
        guard let track else {
            warningMessage = "还没有字幕可翻译。请先获取或导入。"
            return
        }
        if !canTranslate {
            warningMessage = "尚未配置模型接口和密钥。请在设置 › 模型中填写 OpenAI 兼容地址、模型名，并把密钥写入钥匙串。原文和导入仍可使用。"
            return
        }
        if isTranslating { return }
        let targetID = video?.id
        let trackID = track.id
        isTranslating = true
        statusMessage = "正在翻译字幕…"
        warningMessage = nil
        do {
            let model = ModelCredentialStore.shared.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            let existing = CaptionStore.shared.translations(for: track.id, model: model)
            let results = try await CaptionTranslator.translate(cues: cues, already: existing)
            try CaptionStore.shared.saveTranslations(results, trackID: track.id, model: model)
            guard self.video?.id == targetID, self.track?.id == trackID else { return }
            var merged: [UUID: String] = existing
            for item in results {
                merged[item.cueID] = item.text
            }
            cues = cues.map { cue in
                var copy = cue
                copy.translation = merged[cue.id]
                return copy
            }
            let missing = cues.filter { $0.translation == nil || $0.translation?.isEmpty == true }.count
            if missing > 0 {
                statusMessage = "已翻译 \(cues.count - missing) 条，还有 \(missing) 条没有返回译文。"
            } else {
                statusMessage = "译文已保存到本地，不会重复翻译相同原文。"
            }
        } catch let error as CaptionTranslationError {
            guard self.video?.id == targetID else { return }
            warningMessage = error.message
            statusMessage = nil
        } catch {
            guard self.video?.id == targetID else { return }
            warningMessage = "翻译失败：\(error.localizedDescription)"
            statusMessage = nil
        }
        if self.video?.id == targetID {
            isTranslating = false
        }
    }

    func prepareMode(_ mode: CaptionDisplayMode) {
        self.mode = mode
        if mode != .original {
            Task { await translateIfNeeded() }
        }
    }

    private func apply(track: CaptionTrack) {
        self.track = track
        var cues = track.cues
        if let model = optionalModelName() {
            let translations = CaptionStore.shared.translations(for: track.id, model: model)
            cues = cues.map { cue in
                var copy = cue
                copy.translation = translations[cue.id]
                return copy
            }
        }
        self.cues = cues
        refreshActiveCue()
    }

    private func optionalModelName() -> String? {
        let name = ModelCredentialStore.shared.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}


@MainActor
enum CaptionExercise {
    private static var didRun = false

    @MainActor
    static func runIfNeeded(appState: AppState, session: CaptionSession) {
        guard CommandLine.arguments.contains("--exercise-captions") else { return }
        guard !didRun else { return }
        didRun = true
        Task { @MainActor in
            for _ in 0..<40 {
                if appState.isLibraryReady { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            appState.select(.smart(.videos))
            await run(appState: appState, session: session)
        }
    }

    @MainActor
    private static func run(appState: AppState, session: CaptionSession) async {
        var lines: [String] = []
        func log(_ text: String) {
            lines.append(text)
            FileHandle.standardError.write(Data((text + "\n").utf8))
        }

        let parserFailures = SubtitleParser.selfCheck()
        if parserFailures.isEmpty {
            log("CaptionExercise parser=PASS")
        } else {
            log("CaptionExercise parser=FAIL \(parserFailures.joined(separator: "; "))")
        }
        let json3 = """
        {"events":[{"tStartMs":1000,"dDurationMs":1500,"segs":[{"utf8":"Hello "},{"utf8":"world"}]}]}
        """
        let json3Cues = YouTubeCaptionFetcher.parseCaptionBody(json3)
        if json3Cues.count == 1, json3Cues[0].text.contains("Hello"), json3Cues[0].startMilliseconds == 1000 {
            log("CaptionExercise json3=PASS")
        } else {
            log("CaptionExercise json3=FAIL count=\(json3Cues.count)")
        }

        // Known public videos: library "Me at the zoo"; Steve Jobs Stanford; a bogus id for the empty path.
        let samples: [(String, String)] = [
            ("jNQXAC9IVRw", "Me at the zoo"),
            ("UF8uR6Z6KLc", "Steve Jobs Stanford 2005"),
            ("xxxxxxxxxxx", "nonexistent id")
        ]
        for (videoID, title) in samples {
            do {
                let listing = try await YouTubeCaptionFetcher.listTracks(videoID: videoID)
                let english = listing.tracks.filter { $0.languageCode.lowercased().hasPrefix("en") }
                log("CaptionExercise list \(videoID) (\(title)) tracks=\(listing.tracks.count) english=\(english.count) botWall=\(listing.botWall) transcriptPanel=\(listing.hasTranscriptButton)")
                for track in english.prefix(3) {
                    log("CaptionExercise track \(videoID) lang=\(track.languageCode) kind=\(track.kind.isEmpty ? "manual" : track.kind) name=\(track.name)")
                }
                if english.isEmpty == false {
                    do {
                        let fetched = try await YouTubeCaptionFetcher.fetchEnglishCues(videoID: videoID)
                        log("CaptionExercise fetch \(videoID) SUCCESS cues=\(fetched.cues.count) lang=\(fetched.info.languageCode) kind=\(fetched.info.kind.isEmpty ? "manual" : fetched.info.kind)")
                        if let first = fetched.cues.first {
                            log("CaptionExercise fetch \(videoID) first=\(first.startMilliseconds)ms \(first.text.prefix(80))")
                        }
                    } catch let failure as CaptionFetchFailure {
                        log("CaptionExercise fetch \(videoID) FAIL \(failure)")
                    } catch {
                        log("CaptionExercise fetch \(videoID) FAIL \(error.localizedDescription)")
                    }
                }
            } catch {
                log("CaptionExercise list \(videoID) FAIL \(error.localizedDescription)")
            }
        }

        let srt = """
        1
        00:00:01,000 --> 00:00:03,200
        Hello from the zoo.

        2
        00:00:03,200 --> 00:00:06,000
        This fixture checks import, timestamps and seek.
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reader-caption-exercise.srt")
        try? Data(srt.utf8).write(to: url)
        if let video = appState.videos.first(where: { $0.platform == .youtube && $0.videoID == "jNQXAC9IVRw" }) ?? appState.videos.first {
            appState.selectedVideoID = video.id
            session.load(video: video)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            session.importFile(url, for: video)
            let starts = session.cues.map(\.startMilliseconds)
            let texts = session.cues.map(\.text)
            let importOK = starts.contains(1000) && texts.contains(where: { $0.contains("Hello from the zoo") })
            log("CaptionExercise import=\(importOK ? "PASS" : "FAIL") cues=\(session.cues.count) starts=\(starts) video=\(video.platform.rawValue) \(video.videoID) status=\(session.statusMessage ?? "")")
            if let first = session.cues.first {
                session.seek(to: first)
                log("CaptionExercise seek requested t=\(first.startSeconds) platform=\(video.platform.rawValue)")
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        } else {
            log("CaptionExercise import SKIP no library video")
        }

        let keyConfigured = ModelCredentialStore.shared.isConfigured
        session.prepareMode(.translated)
        try? await Task.sleep(nanoseconds: 800_000_000)
        log("CaptionExercise translateConfigured=\(keyConfigured) warning=\(session.warningMessage ?? session.statusMessage ?? "")")

        let failed = lines.contains(where: { $0.contains("parser=FAIL") || $0.contains("import=FAIL") })
        log(failed ? "CaptionExercise FAIL" : "CaptionExercise PASS parser_and_import_ok=true fetch_results_logged=true")
    }
}

@MainActor
enum CaptionPastePanel {
    static func present(onImport: @escaping (String) -> Void) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "粘贴带时间戳的字幕"
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 420, height: 280)

        let root = NSView(frame: panel.contentView!.bounds)
        root.autoresizingMask = [.width, .height]

        let hint = NSTextField(wrappingLabelWithString: "支持 SRT、VTT，或每行以时间戳开头的文本，例如 00:01 或 [00:01:02]。")
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let textView = NSTextView()
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 6, height: 8)
        if let container = textView.textContainer {
            container.widthTracksTextView = true
            container.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        }
        scroll.documentView = textView

        let cancel = NSButton(title: "取消", target: nil, action: nil)
        cancel.bezelStyle = .rounded
        cancel.translatesAutoresizingMaskIntoConstraints = false
        let confirm = NSButton(title: "导入", target: nil, action: nil)
        confirm.bezelStyle = .rounded
        confirm.translatesAutoresizingMaskIntoConstraints = false
        confirm.keyEquivalent = "\r"

        root.addSubview(hint)
        root.addSubview(scroll)
        root.addSubview(cancel)
        root.addSubview(confirm)
        NSLayoutConstraint.activate([
            hint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            hint.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            hint.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 8),
            cancel.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            cancel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            confirm.centerYAnchor.constraint(equalTo: cancel.centerYAnchor),
            confirm.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            cancel.trailingAnchor.constraint(equalTo: confirm.leadingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: cancel.topAnchor, constant: -12)
        ])
        panel.contentView = root

        let handler = CaptionPasteHandler(panel: panel, textView: textView, onImport: onImport)
        CaptionPasteHandler.retain(handler)
        cancel.target = handler
        cancel.action = #selector(CaptionPasteHandler.cancel)
        confirm.target = handler
        confirm.action = #selector(CaptionPasteHandler.confirm)
        if let parent = NSApp.keyWindow ?? NSApp.mainWindow {
            let parentFrame = parent.frame
            var frame = panel.frame
            frame.origin.x = parentFrame.midX - frame.width / 2
            frame.origin.y = parentFrame.midY - frame.height / 2
            panel.setFrame(frame, display: false)
        } else {
            panel.center()
        }
        panel.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class CaptionPasteHandler: NSObject {
    private static var active: CaptionPasteHandler?

    let panel: NSPanel
    let textView: NSTextView
    let onImport: (String) -> Void

    init(panel: NSPanel, textView: NSTextView, onImport: @escaping (String) -> Void) {
        self.panel = panel
        self.textView = textView
        self.onImport = onImport
    }

    static func retain(_ handler: CaptionPasteHandler) {
        active = handler
    }

    @objc func cancel() {
        panel.orderOut(nil)
        Self.active = nil
    }

    @objc func confirm() {
        let text = textView.string
        panel.orderOut(nil)
        Self.active = nil
        onImport(text)
    }
}
