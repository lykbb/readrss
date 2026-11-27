import Foundation

struct CaptionTranslationError: Error {
    var message: String
}

/// 用户自备的 OpenAI 兼容聊天接口。未配置时不发起请求。
enum CaptionTranslator {
    static func translate(cues: [CaptionCue], already: [UUID: String]) async throws -> [(cueID: UUID, sourceHash: String, text: String)] {
        let credentials = await MainActor.run { ModelCredentialStore.shared }
        guard let url = await MainActor.run(body: { credentials.normalizedEndpoint() }) else {
            throw CaptionTranslationError(message: "尚未配置模型接口地址。")
        }
        guard let key = await MainActor.run(body: { credentials.apiKey() }), !key.isEmpty else {
            throw CaptionTranslationError(message: "尚未配置模型密钥。原文和导入字幕仍可使用。")
        }
        let model = await MainActor.run { credentials.modelName.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !model.isEmpty else {
            throw CaptionTranslationError(message: "尚未填写模型名称。")
        }

        var pending: [CaptionCue] = []
        var results: [(cueID: UUID, sourceHash: String, text: String)] = []
        for cue in cues {
            let hash = CaptionStore.hash(of: cue.text)
            if let existing = already[cue.id], !existing.isEmpty {
                results.append((cue.id, hash, existing))
            } else {
                pending.append(cue)
            }
        }
        guard !pending.isEmpty else { return results }

        let batches = stride(from: 0, to: pending.count, by: 8).map { start in
            Array(pending[start..<min(start + 8, pending.count)])
        }
        for (batchIndex, batch) in batches.enumerated() {
            let contextStart = max(0, batchIndex * 8 - 2)
            let context = Array(pending[contextStart..<min(pending.count, contextStart + 2)])
            let translated = try await request(
                url: url,
                key: key,
                model: model,
                batch: batch,
                context: context.filter { cue in !batch.contains(where: { $0.id == cue.id }) }
            )
            results.append(contentsOf: translated)
        }
        return results
    }

    private static func request(
        url: URL,
        key: String,
        model: String,
        batch: [CaptionCue],
        context: [CaptionCue]
    ) async throws -> [(cueID: UUID, sourceHash: String, text: String)] {
        var lines: [String] = []
        if !context.isEmpty {
            lines.append("上下文（不要翻译这些编号，只作参考）：")
            for cue in context {
                lines.append("- \(cue.index): \(cue.text)")
            }
        }
        lines.append("请将下列字幕译为简体中文。保留原意，不要增删信息，不要合并或拆开编号。只返回 JSON 数组，每项为 {\"index\": 数字, \"text\": \"译文\"}。")
        for cue in batch {
            lines.append("\(cue.index). \(cue.text)")
        }
        let payload: [String: Any] = [
            "model": model,
            "temperature": 0.2,
            "messages": [
                ["role": "system", "content": "你是字幕翻译器。只根据给定编号翻译，不发明原文中没有的内容。"],
                ["role": "user", "content": lines.joined(separator: "\n")]
            ]
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw CaptionTranslationError(message: "模型接口返回 \(http.statusCode)。请检查地址、模型名和密钥。")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CaptionTranslationError(message: "模型返回无法解析。")
        }
        let content = extractContent(json)
        guard let content, let parsed = parseTranslations(content, batch: batch) else {
            throw CaptionTranslationError(message: "模型没有返回可用的译文 JSON。")
        }
        return parsed
    }

    private static func extractContent(_ json: [String: Any]) -> String? {
        if let choices = json["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content
        }
        if let output = json["output_text"] as? String { return output }
        return nil
    }

    private static func parseTranslations(_ raw: String, batch: [CaptionCue]) -> [(cueID: UUID, sourceHash: String, text: String)]? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]") else { return nil }
        let slice = String(text[start...end])
        guard let data = slice.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        var byIndex: [Int: String] = [:]
        for item in array {
            let index = item["index"] as? Int ?? (item["index"] as? NSNumber)?.intValue
            let value = item["text"] as? String
            if let index, let value {
                byIndex[index] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        var results: [(cueID: UUID, sourceHash: String, text: String)] = []
        for cue in batch {
            guard let value = byIndex[cue.index], !value.isEmpty else { continue }
            results.append((cue.id, CaptionStore.hash(of: cue.text), value))
        }
        return results.isEmpty ? nil : results
    }
}
