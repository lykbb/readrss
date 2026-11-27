import Foundation

enum VideoPlatform: String, Sendable, Hashable, CaseIterable {
    case youtube
    case bilibili

    var title: String {
        switch self {
        case .youtube: "YouTube"
        case .bilibili: "哔哩哔哩"
        }
    }
}

struct VideoItem: Identifiable, Hashable, Sendable {
    var id: UUID
    var platform: VideoPlatform
    var videoID: String
    var canonicalURL: String
    var originalURL: String
    var title: String
    var author: String
    var durationSeconds: Double?
    var thumbnailURL: String
    var sourceLabel: String
    var playbackPosition: Double
    var lastPlayedAt: Date?
    var createdAt: Date
    var updatedAt: Date

    var remainingPosition: Double {
        max(0, playbackPosition)
    }

    var durationText: String {
        Self.formatDuration(durationSeconds)
    }

    var positionText: String {
        Self.formatDuration(playbackPosition)
    }

    static func formatDuration(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "--:--" }
        let total = Int(value.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

struct ParsedVideoLink: Equatable, Sendable {
    var platform: VideoPlatform
    var videoID: String
    var canonicalURL: URL
    var originalURL: URL
}

struct VideoMetadata: Sendable {
    var title: String
    var author: String
    var durationSeconds: Double?
    var thumbnailURL: String
}


struct VideoMetadataRepair: Sendable {
    let videoID: String
    let platform: String
    let title: String
    let previousDuration: Double?
    let sourceDuration: Double?
    let didUpdateDuration: Bool
    let didUpdateTitle: Bool
}
