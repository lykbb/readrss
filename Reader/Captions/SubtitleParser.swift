import Foundation

/// SRT 与常用 WebVTT 解析。覆盖常规时间轴、多行文本、WEBVTT 头、NOTE/STYLE、cue 设置与简单标签。
/// 不引入第三方依赖；格式依据公开的 SRT / WebVTT 约定，而不是自造格式。
enum SubtitleParser {
    enum ParseError: Error, Equatable {
        case empty
        case unrecognized
        case noCues

        var userMessage: String {
            switch self {
            case .empty: "文件是空的。"
            case .unrecognized: "无法识别为 SRT、VTT 或带时间戳的字幕文本。"
            case .noCues: "没有解析到带时间戳的字幕条目。"
            }
        }
    }

    static func parse(data: Data, filenameHint: String = "") throws -> (cues: [CaptionCue], format: String) {
        var text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
        guard var text else { throw ParseError.empty }
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ParseError.empty }

        let hint = filenameHint.lowercased()
        let looksVTT = trimmed.hasPrefix("WEBVTT") || hint.hasSuffix(".vtt")
        let looksSRT = hint.hasSuffix(".srt") || trimmed.contains("-->") && trimmed.contains(",")

        if looksVTT {
            let cues = parseVTT(trimmed)
            if cues.isEmpty { throw ParseError.noCues }
            return (cues, "vtt")
        }
        if looksSRT || trimmed.contains("-->") {
            let cues = parseSRT(trimmed)
            if !cues.isEmpty { return (cues, "srt") }
            let vtt = parseVTT(trimmed)
            if !vtt.isEmpty { return (vtt, "vtt") }
            throw ParseError.noCues
        }
        let timed = parseTimestampedText(trimmed)
        if !timed.isEmpty { return (timed, "text") }
        throw ParseError.unrecognized
    }

    /// 每行以时间戳开头的纯文本，例如 `00:01 正文`、`[00:01:02] 正文`。
    static func parseTimestampedText(_ text: String) -> [CaptionCue] {
        let pattern = try! NSRegularExpression(
            pattern: #"^[\[\(]?(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?:[.,](\d{1,3}))?[\]\)]?(?:\s*-->\s*[\[\(]?(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?:[.,](\d{1,3}))?[\]\)]?)?\s+(.*)$"#
        )
        struct Row {
            var start: Int
            var end: Int?
            var text: String
        }
        var rows: [Row] = []
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = pattern.firstMatch(in: line, options: [], range: range) else {
                if !rows.isEmpty {
                    rows[rows.count - 1].text += "\n" + line
                }
                continue
            }
            func group(_ index: Int) -> String? {
                let ns = match.range(at: index)
                guard ns.location != NSNotFound, let r = Range(ns, in: line) else { return nil }
                let value = String(line[r])
                return value.isEmpty ? nil : value
            }
            func milliseconds(hour: String?, minute: String?, second: String?, fraction: String?) -> Int {
                let h = Int(hour ?? "0") ?? 0
                let m = Int(minute ?? "0") ?? 0
                let s = Int(second ?? "0") ?? 0
                var ms = ((h * 3600) + (m * 60) + s) * 1000
                if let fraction, !fraction.isEmpty {
                    let padded = (fraction + "000").prefix(3)
                    ms += Int(padded) ?? 0
                }
                return ms
            }
            let start = milliseconds(hour: group(1), minute: group(2), second: group(3), fraction: group(4))
            let end: Int? = group(7) == nil ? nil : milliseconds(hour: group(5), minute: group(6), second: group(7), fraction: group(8))
            let payload = group(9)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if payload.isEmpty && end == nil { continue }
            rows.append(Row(start: start, end: end, text: payload))
        }
        var cues: [CaptionCue] = []
        for (index, row) in rows.enumerated() {
            let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let end: Int
            if let explicit = row.end, explicit > row.start {
                end = explicit
            } else if index + 1 < rows.count, rows[index + 1].start > row.start {
                end = rows[index + 1].start
            } else {
                end = row.start + 3000
            }
            cues.append(
                CaptionCue(
                    id: UUID(),
                    index: cues.count,
                    startMilliseconds: row.start,
                    endMilliseconds: end,
                    text: text,
                    translation: nil
                )
            )
        }
        return cues
    }

    static func parseSRT(_ text: String) -> [CaptionCue] {
        parseBlocks(text, allowWebVTTHeader: false)
    }

    static func parseVTT(_ text: String) -> [CaptionCue] {
        var body = text
        if body.hasPrefix("WEBVTT") {
            if let range = body.range(of: "\n\n") {
                let header = String(body[..<range.lowerBound])
                // Skip header plus STYLE/NOTE regions that precede the first cue.
                body = String(body[range.upperBound...])
                _ = header
            } else {
                return []
            }
        }
        // Drop STYLE / NOTE / REGION blocks that are not cues.
        let chunks = body.components(separatedBy: "\n\n")
        var kept: [String] = []
        for chunk in chunks {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let first = trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
            if first.hasPrefix("NOTE") || first.hasPrefix("STYLE") || first.hasPrefix("REGION") || first.hasPrefix("WEBVTT") {
                continue
            }
            kept.append(trimmed)
        }
        return parseBlocks(kept.joined(separator: "\n\n"), allowWebVTTHeader: true)
    }

    private static func parseBlocks(_ text: String, allowWebVTTHeader: Bool) -> [CaptionCue] {
        let blocks = text.components(separatedBy: "\n\n")
        var cues: [CaptionCue] = []
        var index = 0
        for raw in blocks {
            let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            var timeLineIndex: Int?
            var timing: (Int, Int)?
            for (i, line) in lines.enumerated() {
                if let parsed = parseTimingLine(line) {
                    timeLineIndex = i
                    timing = parsed
                    break
                }
            }
            guard let timeIndex = timeLineIndex, let timing else { continue }
            let textLines = lines.suffix(from: timeIndex + 1)
            var payload = textLines.joined(separator: "\n")
            payload = stripWebVTTTags(payload)
            payload = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            if payload.isEmpty { continue }
            cues.append(
                CaptionCue(
                    id: UUID(),
                    index: index,
                    startMilliseconds: timing.0,
                    endMilliseconds: max(timing.1, timing.0),
                    text: payload,
                    translation: nil
                )
            )
            index += 1
        }
        return cues
    }

    private static func parseTimingLine(_ line: String) -> (Int, Int)? {
        guard let arrow = line.range(of: "-->") else { return nil }
        let left = String(line[..<arrow.lowerBound]).trimmingCharacters(in: .whitespaces)
        var right = String(line[arrow.upperBound...]).trimmingCharacters(in: .whitespaces)
        // VTT cue settings after the end timestamp.
        if let space = right.firstIndex(where: { $0 == " " || $0 == "\t" }) {
            right = String(right[..<space])
        }
        guard let start = parseTimestamp(left), let end = parseTimestamp(right) else { return nil }
        return (start, end)
    }

    /// Accepts `HH:MM:SS,mmm`, `MM:SS,mmm`, `HH:MM:SS.mmm`, `MM:SS.mmm`.
    static func parseTimestamp(_ raw: String) -> Int? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        let normalized = value.replacingOccurrences(of: ",", with: ".")
        let parts = normalized.split(separator: ":").map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let hours = parts.count == 3 ? Int(parts[0]) ?? -1 : 0
        let minutes = Int(parts[parts.count - 2]) ?? -1
        let secondParts = parts[parts.count - 1].split(separator: ".", maxSplits: 1).map(String.init)
        guard hours >= 0, minutes >= 0, minutes < 60, let seconds = Int(secondParts[0]), seconds >= 0, seconds < 60 else {
            return nil
        }
        var millis = 0
        if secondParts.count == 2 {
            var frac = secondParts[1]
            if frac.count > 3 { frac = String(frac.prefix(3)) }
            while frac.count < 3 { frac.append("0") }
            millis = Int(frac) ?? 0
        }
        return ((hours * 3600) + (minutes * 60) + seconds) * 1000 + millis
    }

    static func stripWebVTTTags(_ text: String) -> String {
        var result = text
        // Voice / class / timestamp tags: <c>, <v Name>, <00:00:01.000>
        while let start = result.firstIndex(of: "<"), let end = result[start...].firstIndex(of: ">") {
            result.removeSubrange(start...end)
        }
        // Unescape a few common entities that appear in YouTube / VTT files.
        let entities: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&nbsp;", " ")
        ]
        for (from, to) in entities {
            result = result.replacingOccurrences(of: from, with: to)
        }
        return result
    }

    /// 解析器自检。失败时返回错误说明。
    static func selfCheck() -> [String] {
        var failures: [String] = []
        let srt = """
        1
        00:00:01,000 --> 00:00:02,500
        Hello, world.

        2
        00:00:02,500 --> 00:00:04,000
        This is a second cue
        """
        do {
            let parsed = try parse(data: Data(srt.utf8), filenameHint: "sample.srt")
            if parsed.format != "srt" { failures.append("srt format \(parsed.format)") }
            if parsed.cues.count != 2 { failures.append("srt count \(parsed.cues.count)") }
            if parsed.cues[0].startMilliseconds != 1000 || parsed.cues[0].endMilliseconds != 2500 {
                failures.append("srt timing \(parsed.cues[0].startMilliseconds)")
            }
            if parsed.cues[0].text != "Hello, world." { failures.append("srt text \(parsed.cues[0].text)") }
        } catch {
            failures.append("srt throw \(error)")
        }

        let vtt = """
        WEBVTT

        STYLE
        ::cue { color: yellow }

        1
        00:00:01.000 --> 00:00:03.000 align:start
        <c>Hello</c> from VTT

        NOTE ignore this

        00:01:04.500 --> 00:01:06.000
        Second&nbsp;line
        """
        do {
            let parsed = try parse(data: Data(vtt.utf8), filenameHint: "sample.vtt")
            if parsed.format != "vtt" { failures.append("vtt format \(parsed.format)") }
            if parsed.cues.count != 2 { failures.append("vtt count \(parsed.cues.count)") }
            if parsed.cues[0].text != "Hello from VTT" { failures.append("vtt tags \(parsed.cues[0].text)") }
            if parsed.cues[1].startMilliseconds != 64500 { failures.append("vtt time \(parsed.cues[1].startMilliseconds)") }
            if parsed.cues[1].text != "Second line" { failures.append("vtt entity \(parsed.cues[1].text)") }
        } catch {
            failures.append("vtt throw \(error)")
        }

        let timed = """
        00:01 Hello there
        [00:01:04] Second line
        """
        do {
            let parsed = try parse(data: Data(timed.utf8), filenameHint: "notes.txt")
            if parsed.format != "text" { failures.append("text format \(parsed.format)") }
            if parsed.cues.count != 2 { failures.append("text count \(parsed.cues.count)") }
            if parsed.cues[0].startMilliseconds != 1000 { failures.append("text time \(parsed.cues[0].startMilliseconds)") }
            if parsed.cues[0].text != "Hello there" { failures.append("text body \(parsed.cues[0].text)") }
            if parsed.cues[1].startMilliseconds != 64000 { failures.append("text second \(parsed.cues[1].startMilliseconds)") }
        } catch {
            failures.append("text throw \(error)")
        }
        return failures
    }
}
