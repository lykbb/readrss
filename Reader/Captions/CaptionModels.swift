import Foundation

/// 字幕显示模式。界面文案为中文；双语内容本身可以中英并存。
enum CaptionDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case original
    case translated
    case bilingual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "原文"
        case .translated: "译文"
        case .bilingual: "双语"
        }
    }
}

enum CaptionSource: String, Sendable {
    case fetched
    case imported
}

enum CaptionKind: String, Sendable {
    case manual
    case asr
    case imported
    case unknown
}

struct CaptionCue: Identifiable, Hashable, Sendable {
    var id: UUID
    var index: Int
    var startMilliseconds: Int
    var endMilliseconds: Int
    var text: String
    var translation: String?

    var startSeconds: Double { Double(startMilliseconds) / 1000 }
    var endSeconds: Double { Double(endMilliseconds) / 1000 }

    var timestampText: String {
        VideoItem.formatDuration(startSeconds)
    }

    func contains(time seconds: Double) -> Bool {
        let ms = Int((seconds * 1000).rounded())
        if ms < startMilliseconds { return false }
        if endMilliseconds > startMilliseconds {
            return ms < endMilliseconds
        }
        return ms == startMilliseconds
    }
}

struct CaptionTrack: Identifiable, Hashable, Sendable {
    var id: UUID
    var videoID: UUID
    var platform: VideoPlatform
    var platformVideoID: String
    var source: CaptionSource
    var language: String
    var kind: CaptionKind
    var label: String
    var textHash: String
    var cues: [CaptionCue]
    var createdAt: Date
    var updatedAt: Date
}

enum CaptionFetchFailure: Error, Equatable {
    case unsupportedPlatform
    case noTracks
    case downloadBlocked(trackCount: Int, language: String, kind: String)
    case botOrSignInWall
    case emptyResult
    case network(String)
    case timeout
    case cancelled

    var userMessage: String {
        switch self {
        case .unsupportedPlatform:
            return "这一阶段只自动获取 YouTube 英文字幕。其他平台请导入 SRT、VTT 或带时间戳的字幕文本。"
        case .noTracks:
            return "没有检测到可访问的字幕轨道。不是每支视频都有字幕。你仍可以导入 SRT、VTT 或带时间戳的字幕文本。"
        case .downloadBlocked(let count, let language, let kind):
            let kindText = kind == "asr" ? "自动生成" : (kind.isEmpty ? "已发布" : kind)
            return "已检测到 \(count) 条字幕轨道（优先：\(language)，\(kindText)），但没能取到字幕正文。播放器里能显示字幕，并不等于可以把正文单独取出来：YouTube 对独立请求会返回空内容，需要拦截播放器自己的字幕请求。请先播放视频并打开字幕后再点「获取字幕」，或导入 SRT、VTT 或带时间戳的字幕文本。登录 Google 账户并不能保证拿到任意视频的字幕正文。"
        case .botOrSignInWall:
            return "独立请求遇到 YouTube 的访问限制，没有在页面里列出字幕轨道。播放器里若已能显示字幕，请打开字幕后再点「获取字幕」，由播放器自己的请求提供正文。登录 Google 账户并不能保证拿到字幕正文。你也可以导入 SRT、VTT 或带时间戳的字幕文本。"
        case .emptyResult:
            return "未能读取到字幕内容。你可以导入 SRT、VTT 或带时间戳的字幕文本。"
        case .network(let message):
            return "获取字幕时网络出错：\(message)"
        case .timeout:
            return "获取字幕超时。请稍后重试，或导入 SRT、VTT 或带时间戳的字幕文本。"
        case .cancelled:
            return "已取消获取。"
        }
    }
}

/// 为后续字幕划线预留，本轮不实现。
protocol CaptionHighlighting: AnyObject {}

/// 为后续字幕笔记预留，本轮不实现。
protocol CaptionNoteTaking: AnyObject {}

/// 为后续基于字幕的 AI 问答预留，本轮不实现。
protocol CaptionQuestionAnswering: AnyObject {}
