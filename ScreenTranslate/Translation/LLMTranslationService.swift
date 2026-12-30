import Foundation

/// OpenAI Chat Completions 兼容接口翻译服务（支持 Gemini / OpenAI / DeepSeek / 自定义代理）
struct LLMTranslationService {
    private struct ChatCompletionRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }
        let model: String
        let temperature: Double
        let messages: [Message]
    }

    private struct ChatCompletionResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message
        }
        struct APIError: Decodable {
            let message: String?
        }
        let choices: [Choice]?
        let error: APIError?
    }

    /// 整屏段落一次性批量 JSON 翻译，兼顾上下文语义理解与低延迟
    static func translate(
        blocks: [TextParagraphBlock],
        targetLanguage: TranslationLanguage,
        settings: TranslationSettingsSnapshot
    ) async throws -> [TextParagraphBlock] {
        guard !blocks.isEmpty else { return [] }
        guard settings.hasValidLLMConfig else {
            throw TranslationServiceError.missingLLMConfiguration
        }

        guard let url = normalizedEndpointURL(from: settings.llmBaseURL) else {
            throw TranslationServiceError.invalidEndpointURL
        }

        // 构造 {"0": "原文1", "1": "原文2", ...}
        var payloadDict: [String: String] = [:]
        for (idx, block) in blocks.enumerated() {
            payloadDict[String(idx)] = block.originalText
        }

        let inputJSONData = try JSONSerialization.data(withJSONObject: payloadDict, options: [.sortedKeys])
        let inputJSONString = String(data: inputJSONData, encoding: .utf8) ?? "{}"

        let extraInstruction = settings.llmCustomPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let extraSection = extraInstruction.isEmpty ? "" : "\nAdditional user instruction: \(extraInstruction)"

        let systemPrompt = """
        You are an expert mobile UI and social-media in-place screen translator.
        Translate every value in the input JSON object into natural, idiomatic \(targetLanguage.promptName).
        Rules:
        1. Return ONLY a valid JSON object with the EXACT same string keys ("0", "1", ...). No markdown, no explanations.
        2. Keep translations concise enough to fit cleanly over the original UI layout.
        3. Preserve numbers, currencies, brand names, hashtags, and emojis naturally.
        4. If a value is already in \(targetLanguage.promptName) or is a username/code that should not be translated, keep it as-is.\(extraSection)
        """

        let body = ChatCompletionRequest(
            model: settings.llmModel.trimmingCharacters(in: .whitespacesAndNewlines),
            temperature: 0.2,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: inputJSONString)
            ]
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(
            "Bearer \(settings.llmAPIKey.trimmingCharacters(in: .whitespacesAndNewlines))",
            forHTTPHeaderField: "Authorization"
        )
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw TranslationServiceError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw TranslationServiceError.invalidResponse("无有效 HTTP 响应")
        }

        let decoded = try? JSONDecoder().decode(ChatCompletionResponse.self, from: data)

        guard (200...299).contains(http.statusCode) else {
            let serverMsg = decoded?.error?.message
                ?? String(data: data, encoding: .utf8)?.prefix(200).description
                ?? "HTTP \(http.statusCode)"
            throw TranslationServiceError.networkError("HTTP \(http.statusCode): \(serverMsg)")
        }

        guard let rawContent = decoded?.choices?.first?.message.content, !rawContent.isEmpty else {
            throw TranslationServiceError.invalidResponse("模型返回内容为空")
        }

        let translatedMap = try extractJSONDictionary(from: rawContent)

        return blocks.enumerated().map { idx, block in
            var updated = block
            if let translated = translatedMap[String(idx)],
               !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updated.translatedText = translated.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                updated.translatedText = block.originalText
            }
            return updated
        }
    }

    /// 设置页一键测试 API 连通性
    static func testConnection(settings: TranslationSettingsSnapshot) async throws -> String {
        let sample = TextParagraphBlock(
            originalText: "今天天气真好，适合出门喝杯咖啡。",
            rect: CGRect(x: 0, y: 0, width: 300, height: 40),
            averageLineHeight: 32,
            lineCount: 1
        )
        let result = try await translate(
            blocks: [sample],
            targetLanguage: .english,
            settings: settings
        )
        return result.first?.translatedText ?? "OK"
    }

    // MARK: - Helpers

    private static func normalizedEndpointURL(from raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // 若用户只填了 Base URL（例如 https://api.openai.com/v1），自动补全 /chat/completions
        if !trimmed.hasSuffix("/chat/completions") && !trimmed.contains("/chat/completions?") {
            if trimmed.hasSuffix("/") {
                trimmed += "chat/completions"
            } else if trimmed.hasSuffix("/v1") || trimmed.hasSuffix("/openai") {
                trimmed += "/chat/completions"
            }
        }
        return URL(string: trimmed)
    }

    private static func extractJSONDictionary(from raw: String) throws -> [String: String] {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // 剥离可能出现的 ```json ... ``` 代码块围栏
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if let lastFence = cleaned.range(of: "```", options: .backwards) {
                cleaned = String(cleaned[..<lastFence.lowerBound])
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 截取最外层 { ... }
        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }

        guard let data = cleaned.data(using: .utf8),
              let rawObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranslationServiceError.invalidResponse("返回结果不是合法 JSON")
        }

        var result: [String: String] = [:]
        for (k, v) in rawObj {
            if let str = v as? String {
                result[k] = str
            } else {
                result[k] = String(describing: v)
            }
        }
        return result
    }
}
