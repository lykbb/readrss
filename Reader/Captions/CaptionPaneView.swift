import SwiftUI

struct CaptionPaneView: View {
    @Bindable var session: CaptionSession
    var typography: VideoStudyPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let notice = session.compactNotice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            CaptionCueListView(session: session, typography: typography)
        }
        .padding(VideoStudyMetrics.captionPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("字幕精读")
                    .font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 8)
                if session.isFetching || session.isTranslating {
                    ProgressView()
                        .controlSize(.small)
                }
                Picker("显示", selection: modeBinding) {
                    ForEach(CaptionDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                .labelsHidden()
                .help("在原文、译文和双语之间切换")
            }

            HStack(spacing: 8) {
                TextField("搜索字幕", text: $session.searchText)
                    .textFieldStyle(.roundedBorder)
                Toggle("跟随播放", isOn: $session.followPlayback)
                    .toggleStyle(.checkbox)
                    .help("高亮当前句并自动滚动。关闭后仍可点击时间戳跳转。")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var modeBinding: Binding<CaptionDisplayMode> {
        Binding(
            get: { session.mode },
            set: { session.prepareMode($0) }
        )
    }
}

private struct CaptionCueListView: View {
    @Bindable var session: CaptionSession
    var typography: VideoStudyPreferences

    var body: some View {
        if session.cues.isEmpty && !session.isFetching {
            Text(session.video?.platform == .youtube
                 ? "还没有字幕。可在「更多」里重新获取，或导入 SRT、VTT 或带时间戳的字幕文本。"
                 : "这一阶段不自动获取该平台字幕。请在「更多」里导入 SRT、VTT 或带时间戳的字幕文本。")
                .font(.system(size: typography.captionSize.pointSize))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(session.visibleCues) { cue in
                            CaptionCueRow(
                                cue: cue,
                                showOriginal: session.showsOriginal,
                                showTranslation: session.showsTranslation && cue.translation?.isEmpty == false,
                                isBilingual: session.mode == .bilingual,
                                isActive: cue.id == session.activeCueID,
                                pointSize: typography.captionSize.pointSize,
                                lineSpacing: typography.captionLineSpacing.extra
                            ) {
                                session.followPlayback = true
                                session.seek(to: cue)
                            }
                            .id(cue.id)
                        }
                    }
                    .padding(.bottom, 24)
                }
                .onChange(of: session.activeCueID) { _, newValue in
                    guard session.followPlayback, session.searchText.isEmpty, let newValue else { return }
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct CaptionCueRow: View {
    var cue: CaptionCue
    var showOriginal: Bool
    var showTranslation: Bool
    var isBilingual: Bool
    var isActive: Bool
    var pointSize: CGFloat
    var lineSpacing: CGFloat
    var onSeek: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Button(action: onSeek) {
                Text(cue.timestampText)
                    .font(.system(size: max(11, pointSize - 2), design: .monospaced))
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                    .frame(width: 52, alignment: .leading)
                    .padding(.top, 2)
            }
            .buttonStyle(.plain)
            .help("跳转到 \(cue.timestampText)")

            VStack(alignment: .leading, spacing: 4) {
                if showOriginal {
                    Text(cue.text)
                        .font(.system(size: pointSize))
                        .lineSpacing(lineSpacing)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if showTranslation, let translation = cue.translation, !translation.isEmpty {
                    Text(translation)
                        .font(.system(size: pointSize))
                        .lineSpacing(lineSpacing)
                        .foregroundStyle(isBilingual ? Color.secondary : Color.primary)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSeek()
        }
    }
}
