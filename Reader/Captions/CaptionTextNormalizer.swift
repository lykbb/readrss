import Foundation

/// 在不改写用词的前提下，整理断句、标点和段落。只合并或调整空白，不发明句子。
enum CaptionTextNormalizer {
    static func normalize(cues: [CaptionCue]) -> [CaptionCue] {
        let cleaned = cues.map { cue -> CaptionCue in
            var copy = cue
            copy.text = tidyWhitespace(cue.text)
            return copy
        }.filter { !$0.text.isEmpty }
        return mergeSentences(cleaned)
    }

    static func tidyWhitespace(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n").map { line -> String in
            var result = line
            while result.contains("  ") {
                result = result.replacingOccurrences(of: "  ", with: " ")
            }
            return result.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        var joined = lines.joined(separator: " ")
        // 英文标点前的多余空格，以及标点后补一个空格（不改词）。
        let compactBefore = [" ,", " .", " !", " ?", " ;", " :"]
        for token in compactBefore {
            joined = joined.replacingOccurrences(of: token, with: String(token.last!))
        }
        var output = ""
        let punctuation = CharacterSet(charactersIn: ",.;:!?")
        let chars = Array(joined)
        for (i, ch) in chars.enumerated() {
            output.append(ch)
            if String(ch).rangeOfCharacter(from: punctuation) != nil {
                let next = i + 1 < chars.count ? chars[i + 1] : nil
                if let next, next != " ", next != "\n", next != "”", next != "\"" {
                    // 不要把 1.5 或 U.S. 中间拆出空格：若前后都是数字/短字母缩写则跳过。
                    let prevIsDigit = i > 0 && chars[i - 1].isNumber
                    let nextIsDigit = next.isNumber
                    let prevIsUpper = i > 0 && chars[i - 1].isUppercase
                    let nextIsUpper = next.isUppercase
                    if ch == "." && ((prevIsDigit && nextIsDigit) || (prevIsUpper && nextIsUpper)) {
                        continue
                    }
                    output.append(" ")
                }
            }
        }
        while output.contains("  ") {
            output = output.replacingOccurrences(of: "  ", with: " ")
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func mergeSentences(_ cues: [CaptionCue]) -> [CaptionCue] {
        guard !cues.isEmpty else { return [] }
        var merged: [CaptionCue] = []
        var bucket: [CaptionCue] = []

        func flush() {
            guard !bucket.isEmpty else { return }
            let text = bucket.map(\.text).joined(separator: " ")
            let start = bucket.first!.startMilliseconds
            let end = bucket.last!.endMilliseconds
            merged.append(
                CaptionCue(
                    id: bucket.first!.id,
                    index: merged.count,
                    startMilliseconds: start,
                    endMilliseconds: max(end, start),
                    text: tidyWhitespace(text),
                    translation: nil
                )
            )
            bucket.removeAll()
        }

        for cue in cues {
            if bucket.isEmpty {
                bucket.append(cue)
            } else {
                let gap = cue.startMilliseconds - bucket.last!.endMilliseconds
                let duration = cue.endMilliseconds - bucket.first!.startMilliseconds
                if gap > 1600 || duration > 9000 {
                    flush()
                    bucket.append(cue)
                } else {
                    bucket.append(cue)
                }
            }
            if let last = bucket.last, endsSentence(last.text) {
                flush()
            }
        }
        flush()
        return merged
    }

    static func endsSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return false }
        return ".?!。？！…".contains(last)
    }
}
