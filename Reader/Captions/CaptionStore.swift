import CryptoKit
import Foundation
import SQLite3

final class CaptionStore: Sendable {
    static let shared = CaptionStore()
    private let database = Database.shared

    private init() {}

    func track(for videoID: UUID) -> CaptionTrack? {
        try? database.read { db in
            let sql = """
            SELECT id, video_id, platform, platform_video_id, source, language, kind, label, text_hash, created_at, updated_at
            FROM caption_tracks
            WHERE video_id=?
            ORDER BY updated_at DESC
            LIMIT 1
            """
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, videoID.uuidString)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return try loadTrack(db: db, statement: statement)
        }
    }

    func save(track: CaptionTrack) throws {
        try database.write { db in
            let now = Date().timeIntervalSince1970
            let deleteTracks = try SQL.prepare(db, "DELETE FROM caption_translations WHERE track_id IN (SELECT id FROM caption_tracks WHERE video_id=?)")
            defer { sqlite3_finalize(deleteTracks) }
            SQL.bind(deleteTracks, 1, track.videoID.uuidString)
            sqlite3_step(deleteTracks)

            let deleteCues = try SQL.prepare(db, "DELETE FROM caption_cues WHERE track_id IN (SELECT id FROM caption_tracks WHERE video_id=?)")
            defer { sqlite3_finalize(deleteCues) }
            SQL.bind(deleteCues, 1, track.videoID.uuidString)
            sqlite3_step(deleteCues)

            let deleteOld = try SQL.prepare(db, "DELETE FROM caption_tracks WHERE video_id=?")
            defer { sqlite3_finalize(deleteOld) }
            SQL.bind(deleteOld, 1, track.videoID.uuidString)
            sqlite3_step(deleteOld)

            let insert = try SQL.prepare(
                db,
                """
                INSERT INTO caption_tracks(id, video_id, platform, platform_video_id, source, language, kind, label, text_hash, created_at, updated_at)
                VALUES(?,?,?,?,?,?,?,?,?,?,?)
                """
            )
            defer { sqlite3_finalize(insert) }
            SQL.bind(insert, 1, track.id.uuidString)
            SQL.bind(insert, 2, track.videoID.uuidString)
            SQL.bind(insert, 3, track.platform.rawValue)
            SQL.bind(insert, 4, track.platformVideoID)
            SQL.bind(insert, 5, track.source.rawValue)
            SQL.bind(insert, 6, track.language)
            SQL.bind(insert, 7, track.kind.rawValue)
            SQL.bind(insert, 8, track.label)
            SQL.bind(insert, 9, track.textHash)
            SQL.bind(insert, 10, track.createdAt.timeIntervalSince1970)
            SQL.bind(insert, 11, now)
            sqlite3_step(insert)

            for cue in track.cues {
                let cueSQL = try SQL.prepare(
                    db,
                    """
                    INSERT INTO caption_cues(id, track_id, cue_index, start_ms, end_ms, text)
                    VALUES(?,?,?,?,?,?)
                    """
                )
                defer { sqlite3_finalize(cueSQL) }
                SQL.bind(cueSQL, 1, cue.id.uuidString)
                SQL.bind(cueSQL, 2, track.id.uuidString)
                SQL.bind(cueSQL, 3, cue.index)
                SQL.bind(cueSQL, 4, cue.startMilliseconds)
                SQL.bind(cueSQL, 5, cue.endMilliseconds)
                SQL.bind(cueSQL, 6, cue.text)
                sqlite3_step(cueSQL)
            }
        }
    }

    func translations(for trackID: UUID, model: String) -> [UUID: String] {
        (try? database.read { db -> [UUID: String] in
            let sql = "SELECT cue_id, translated_text, source_hash FROM caption_translations WHERE track_id=? AND model=?"
            let statement = try SQL.prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            SQL.bind(statement, 1, trackID.uuidString)
            SQL.bind(statement, 2, model)
            var map: [UUID: String] = [:]
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let cueID = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)),
                      let text = SQL.string(statement, 1) else { continue }
                map[cueID] = text
            }
            return map
        }) ?? [:]
    }

    func saveTranslations(_ items: [(cueID: UUID, sourceHash: String, text: String)], trackID: UUID, model: String) throws {
        try database.write { db in
            let now = Date().timeIntervalSince1970
            for item in items {
                let sql = try SQL.prepare(
                    db,
                    """
                    INSERT INTO caption_translations(id, track_id, cue_id, model, source_hash, translated_text, created_at)
                    VALUES(?,?,?,?,?,?,?)
                    ON CONFLICT(cue_id, model, source_hash) DO UPDATE SET translated_text=excluded.translated_text
                    """
                )
                defer { sqlite3_finalize(sql) }
                SQL.bind(sql, 1, UUID().uuidString)
                SQL.bind(sql, 2, trackID.uuidString)
                SQL.bind(sql, 3, item.cueID.uuidString)
                SQL.bind(sql, 4, model)
                SQL.bind(sql, 5, item.sourceHash)
                SQL.bind(sql, 6, item.text)
                SQL.bind(sql, 7, now)
                sqlite3_step(sql)
            }
        }
    }

    static func hash(of text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func loadTrack(db: OpaquePointer, statement: OpaquePointer) throws -> CaptionTrack? {
        guard let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)),
              let videoID = SQL.string(statement, 1).flatMap(UUID.init(uuidString:)),
              let platformRaw = SQL.string(statement, 2),
              let platform = VideoPlatform(rawValue: platformRaw),
              let platformVideoID = SQL.string(statement, 3),
              let sourceRaw = SQL.string(statement, 4),
              let source = CaptionSource(rawValue: sourceRaw) else { return nil }
        let language = SQL.string(statement, 5) ?? "en"
        let kind = CaptionKind(rawValue: SQL.string(statement, 6) ?? "") ?? .unknown
        let label = SQL.string(statement, 7) ?? ""
        let hash = SQL.string(statement, 8) ?? ""
        let created = Date(timeIntervalSince1970: SQL.double(statement, 9) ?? 0)
        let updated = Date(timeIntervalSince1970: SQL.double(statement, 10) ?? 0)
        let cues = try loadCues(db: db, trackID: id)
        return CaptionTrack(
            id: id,
            videoID: videoID,
            platform: platform,
            platformVideoID: platformVideoID,
            source: source,
            language: language,
            kind: kind,
            label: label,
            textHash: hash,
            cues: cues,
            createdAt: created,
            updatedAt: updated
        )
    }

    private func loadCues(db: OpaquePointer, trackID: UUID) throws -> [CaptionCue] {
        let sql = """
        SELECT id, cue_index, start_ms, end_ms, text
        FROM caption_cues
        WHERE track_id=?
        ORDER BY cue_index ASC
        """
        let statement = try SQL.prepare(db, sql)
        defer { sqlite3_finalize(statement) }
        SQL.bind(statement, 1, trackID.uuidString)
        var cues: [CaptionCue] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = SQL.string(statement, 0).flatMap(UUID.init(uuidString:)) else { continue }
            cues.append(
                CaptionCue(
                    id: id,
                    index: SQL.int(statement, 1),
                    startMilliseconds: SQL.int(statement, 2),
                    endMilliseconds: SQL.int(statement, 3),
                    text: SQL.string(statement, 4) ?? "",
                    translation: nil
                )
            )
        }
        return cues
    }
}
