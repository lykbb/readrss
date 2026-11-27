import Foundation
import SQLite3

final class VideoStore: Sendable {
    static let shared = VideoStore()
    private let database = Database.shared

    func loadAll() -> [VideoItem] {
        (try? database.read { db in
            let sql = """
            SELECT id, platform, video_id, canonical_url, original_url, title, author, duration_seconds,
                   thumbnail_url, source_label, playback_position, last_played_at, created_at, updated_at
            FROM videos
            ORDER BY created_at DESC
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            var rows: [VideoItem] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)),
                      let platformRaw = SQL.string(statement, 1),
                      let platform = VideoPlatform(rawValue: platformRaw),
                      let videoID = SQL.string(statement, 2),
                      let canonical = SQL.string(statement, 3),
                      let title = SQL.string(statement, 5) else { continue }
                rows.append(
                    VideoItem(
                        id: id,
                        platform: platform,
                        videoID: videoID,
                        canonicalURL: canonical,
                        originalURL: SQL.string(statement, 4) ?? canonical,
                        title: title,
                        author: SQL.string(statement, 6) ?? "",
                        durationSeconds: SQL.double(statement, 7),
                        thumbnailURL: SQL.string(statement, 8) ?? "",
                        sourceLabel: SQL.string(statement, 9) ?? platform.title,
                        playbackPosition: SQL.double(statement, 10) ?? 0,
                        lastPlayedAt: SQL.double(statement, 11).map { Date(timeIntervalSince1970: $0) },
                        createdAt: SQL.double(statement, 12).map { Date(timeIntervalSince1970: $0) } ?? Date(),
                        updatedAt: SQL.double(statement, 13).map { Date(timeIntervalSince1970: $0) } ?? Date()
                    )
                )
            }
            return rows
        }) ?? []
    }

    func existing(platform: VideoPlatform, videoID: String, canonicalURL: String) -> VideoItem? {
        loadAll().first {
            ($0.platform == platform && $0.videoID == videoID) || $0.canonicalURL == canonicalURL
        }
    }

    func upsert(link: ParsedVideoLink, metadata: VideoMetadata) throws -> (item: VideoItem, isNew: Bool) {
        if let existing = existing(platform: link.platform, videoID: link.videoID, canonicalURL: link.canonicalURL.absoluteString) {
            let updated = VideoItem(
                id: existing.id,
                platform: existing.platform,
                videoID: existing.videoID,
                canonicalURL: existing.canonicalURL,
                originalURL: existing.originalURL,
                title: metadata.title.isEmpty ? existing.title : metadata.title,
                author: metadata.author.isEmpty ? existing.author : metadata.author,
                durationSeconds: metadata.durationSeconds ?? existing.durationSeconds,
                thumbnailURL: metadata.thumbnailURL.isEmpty ? existing.thumbnailURL : metadata.thumbnailURL,
                sourceLabel: existing.sourceLabel,
                playbackPosition: existing.playbackPosition,
                lastPlayedAt: existing.lastPlayedAt,
                createdAt: existing.createdAt,
                updatedAt: Date()
            )
            try updateMetadata(updated)
            return (updated, false)
        }
        let now = Date()
        let item = VideoItem(
            id: StableID.uuid("video", link.platform.rawValue, link.videoID),
            platform: link.platform,
            videoID: link.videoID,
            canonicalURL: link.canonicalURL.absoluteString,
            originalURL: link.originalURL.absoluteString,
            title: metadata.title,
            author: metadata.author,
            durationSeconds: metadata.durationSeconds,
            thumbnailURL: metadata.thumbnailURL,
            sourceLabel: link.platform.title,
            playbackPosition: 0,
            lastPlayedAt: nil,
            createdAt: now,
            updatedAt: now
        )
        try insert(item)
        return (item, true)
    }

    func updatePlayback(id: UUID, position: Double, duration: Double?) {
        try? database.write { db in
            let now = Date().timeIntervalSince1970
            let sql = """
            UPDATE videos
            SET playback_position=?, duration_seconds=COALESCE(?, duration_seconds), last_played_at=?, updated_at=?
            WHERE id=?
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, max(0, position))
            SQL.bind(statement, 2, duration)
            SQL.bind(statement, 3, now)
            SQL.bind(statement, 4, now)
            SQL.bind(statement, 5, id.uuidString)
            sqlite3_step(statement)
        }
    }

    private func insert(_ item: VideoItem) throws {
        try database.write { db in
            let sql = """
            INSERT INTO videos(
                id, platform, video_id, canonical_url, original_url, title, author, duration_seconds,
                thumbnail_url, source_label, playback_position, last_played_at, created_at, updated_at
            )
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            bindItem(statement, item)
            if sqlite3_step(statement) != SQLITE_DONE {
                throw FeedError.parse("无法保存视频")
            }
        }
    }

    func replaceMetadata(_ item: VideoItem) throws {
        try updateMetadata(item)
    }

    private func updateMetadata(_ item: VideoItem) throws {
        try database.write { db in
            let sql = """
            UPDATE videos
            SET title=?, author=?, duration_seconds=?, thumbnail_url=?, source_label=?, updated_at=?
            WHERE id=?
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, item.title)
            SQL.bind(statement, 2, item.author)
            SQL.bind(statement, 3, item.durationSeconds)
            SQL.bind(statement, 4, item.thumbnailURL)
            SQL.bind(statement, 5, item.sourceLabel)
            SQL.bind(statement, 6, item.updatedAt.timeIntervalSince1970)
            SQL.bind(statement, 7, item.id.uuidString)
            sqlite3_step(statement)
        }
    }

    private func bindItem(_ statement: OpaquePointer, _ item: VideoItem) {
        SQL.bind(statement, 1, item.id.uuidString)
        SQL.bind(statement, 2, item.platform.rawValue)
        SQL.bind(statement, 3, item.videoID)
        SQL.bind(statement, 4, item.canonicalURL)
        SQL.bind(statement, 5, item.originalURL)
        SQL.bind(statement, 6, item.title)
        SQL.bind(statement, 7, item.author)
        SQL.bind(statement, 8, item.durationSeconds)
        SQL.bind(statement, 9, item.thumbnailURL)
        SQL.bind(statement, 10, item.sourceLabel)
        SQL.bind(statement, 11, item.playbackPosition)
        SQL.bind(statement, 12, item.lastPlayedAt?.timeIntervalSince1970)
        SQL.bind(statement, 13, item.createdAt.timeIntervalSince1970)
        SQL.bind(statement, 14, item.updatedAt.timeIntervalSince1970)
    }
}
