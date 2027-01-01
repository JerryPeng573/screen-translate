import Foundation

/// OpenAI Chat Completions 兼容接口翻译服务（支持 Gemini / OpenAI / DeepSeek / 自定义代理）
/// - 交互模式：支持 SSE 流式分段返回（NDJSON），每译完一段立即上屏，首段延迟 < 0.5s
/// - 后台模式：单次批量 JSON 翻译，兼顾上下文语义与稳定性
struct LLMTranslationService {
    private struct ChatCompletionRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }
        let model: String
        let temperature: Double
        let stream: Bool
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

    private struct StreamChunkResponse: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
            }
            let delta: Delta?
            let message: Delta?
        }
        let choices: [Choice]?
    }

    /// 整屏段落一次性批量 JSON 翻译（后台 Quick Look 模式及 API 测试使用）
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

        let request = try buildRequest(
            url: url,
            apiKey: settings.llmAPIKey,
            model: settings.llmModel,
            systemPrompt: systemPrompt,
            userContent: inputJSONString,
            stream: false
        )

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
        return applyTranslationMap(translatedMap, to: blocks)
    }

    struct StreamUpdate: Sendable {
        let blocks: [TextParagraphBlock]
        let completedCount: Int
        let isFinal: Bool
    }

    /// 以 AsyncThrowingStream 方式流式分段返回译文（Swift 6 并发安全，自动联动 Task 取消）
    static func translateStream(
        blocks: [TextParagraphBlock],
        targetLanguage: TranslationLanguage,
        settings: TranslationSettingsSnapshot
    ) -> AsyncThrowingStream<StreamUpdate, Error> {
        AsyncThrowingStream { continuation in
            let worker = Task {
                do {
                    let finalBlocks = try await translateStreaming(
                        blocks: blocks,
                        targetLanguage: targetLanguage,
                        settings: settings
                    ) { partialBlocks, completed in
                        continuation.yield(
                            StreamUpdate(blocks: partialBlocks, completedCount: completed, isFinal: false)
                        )
                    }
                    continuation.yield(
                        StreamUpdate(blocks: finalBlocks, completedCount: finalBlocks.count, isFinal: true)
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                worker.cancel()
            }
        }
    }

    /// SSE 流式分段原位翻译（NDJSON 协议：每收到一行 {"i": idx, "t": "..."} 立即回调刷新画面）
    /// 自动兼容不支持 SSE 或返回整块 JSON 的代理端点
    private static func translateStreaming(
        blocks: [TextParagraphBlock],
        targetLanguage: TranslationLanguage,
        settings: TranslationSettingsSnapshot,
        onPartialUpdate: @Sendable ([TextParagraphBlock], Int) async -> Void
    ) async throws -> [TextParagraphBlock] {
        guard !blocks.isEmpty else { return [] }
        guard settings.hasValidLLMConfig else {
            throw TranslationServiceError.missingLLMConfiguration
        }
        guard let url = normalizedEndpointURL(from: settings.llmBaseURL) else {
            throw TranslationServiceError.invalidEndpointURL
        }

        let inputLines = blocks.enumerated().compactMap { idx, block -> String? in
            let obj: [String: Any] = ["i": idx, "t": block.originalText]
            guard let data = try? JSONSerialization.data(withJSONObject: obj),
                  let str = String(data: data, encoding: .utf8) else {
                return nil
            }
            return str
        }.joined(separator: "\n")

        let extraInstruction = settings.llmCustomPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let extraSection = extraInstruction.isEmpty ? "" : "\nAdditional user instruction: \(extraInstruction)"

        let systemPrompt = """
        You are an expert mobile UI and social-media in-place screen translator.
        The user provides NDJSON lines (one JSON object per line: {"i": index, "t": "source text"}).
        Translate each line's "t" value into natural, idiomatic \(targetLanguage.promptName).
        Rules:
        1. Output strictly NDJSON: ONE valid compact JSON object per line in order: {"i":0,"t":"..."}
        2. Output NO markdown fences, NO surrounding array brackets, NO commentary.
        3. Keep translations concise enough to fit cleanly over the original mobile UI layout.
        4. Preserve numbers, currencies, brand names, hashtags, and emojis naturally.
        5. If a text is already in \(targetLanguage.promptName) or is a username/code, keep it as-is.\(extraSection)
        """

        let request = try buildRequest(
            url: url,
            apiKey: settings.llmAPIKey,
            model: settings.llmModel,
            systemPrompt: systemPrompt,
            userContent: inputLines,
            stream: true
        )

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request)
        } catch {
            throw TranslationServiceError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw TranslationServiceError.invalidResponse("无有效 HTTP 响应")
        }

        guard (200...299).contains(http.statusCode) else {
            var errBytes = Data()
            for try await b in bytes {
                errBytes.append(b)
                if errBytes.count >= 4096 { break }
            }
            let decodedErr = try? JSONDecoder().decode(ChatCompletionResponse.self, from: errBytes)
            let serverMsg = decodedErr?.error?.message
                ?? String(data: errBytes, encoding: .utf8)?.prefix(200).description
                ?? "HTTP \(http.statusCode)"
            throw TranslationServiceError.networkError("HTTP \(http.statusCode): \(serverMsg)")
        }

        var workingBlocks = blocks
        var completedIndices = Set<Int>()
        var lineBuffer = ""
        var fullModelOutput = ""
        var rawNonSSELines: [String] = []
        var sawSSEEvent = false
        let decoder = JSONDecoder()

        func tryConsumeLine(_ rawLine: String) -> Bool {
            guard let (idx, text) = parseNDJSONItem(from: rawLine),
                  idx >= 0, idx < workingBlocks.count else {
                return false
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            workingBlocks[idx].translatedText = trimmed.isEmpty ? workingBlocks[idx].originalText : trimmed
            completedIndices.insert(idx)
            return true
        }

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()

            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if trimmed.hasPrefix("data:") {
                sawSSEEvent = true
                let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }

                guard let chunkData = payload.data(using: .utf8),
                      let chunk = try? decoder.decode(StreamChunkResponse.self, from: chunkData),
                      let delta = chunk.choices?.first?.delta?.content ?? chunk.choices?.first?.message?.content,
                      !delta.isEmpty else {
                    continue
                }

                fullModelOutput += delta
                lineBuffer += delta

                var newlyUpdated = false
                while let newlineRange = lineBuffer.range(of: "\n") {
                    let completeLine = String(lineBuffer[..<newlineRange.lowerBound])
                    lineBuffer.removeSubrange(..<newlineRange.upperBound)
                    if tryConsumeLine(completeLine) {
                        newlyUpdated = true
                    }
                }

                if newlyUpdated {
                    await onPartialUpdate(workingBlocks, completedIndices.count)
                }
            } else if !sawSSEEvent {
                rawNonSSELines.append(rawLine)
            }
        }

        // 处理流末尾没有换行符的最后一行
        if !lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if tryConsumeLine(lineBuffer) {
                await onPartialUpdate(workingBlocks, completedIndices.count)
            }
        }

        // 兼容兜底 1：某些代理忽略 stream:true 直接返回非 SSE 的完整 ChatCompletion JSON
        if !sawSSEEvent && !rawNonSSELines.isEmpty {
            let joined = rawNonSSELines.joined(separator: "\n")
            if let data = joined.data(using: .utf8),
               let decoded = try? decoder.decode(ChatCompletionResponse.self, from: data),
               let content = decoded.choices?.first?.message.content {
                fullModelOutput = content
            }
        }

        // 兼容兜底 2：若模型输出的是单块 JSON（而非逐行 NDJSON），统一解析补齐
        if completedIndices.count < blocks.count && !fullModelOutput.isEmpty {
            for line in fullModelOutput.components(separatedBy: .newlines) {
                _ = tryConsumeLine(line)
            }
            if completedIndices.isEmpty,
               let fallbackMap = try? extractJSONDictionary(from: fullModelOutput) {
                workingBlocks = applyTranslationMap(fallbackMap, to: blocks)
                completedIndices = Set(blocks.indices)
            }
        }

        guard !completedIndices.isEmpty else {
            throw TranslationServiceError.invalidResponse("流式返回未能解析出有效译文")
        }

        for idx in workingBlocks.indices where workingBlocks[idx].translatedText == nil {
            workingBlocks[idx].translatedText = workingBlocks[idx].originalText
        }

        return workingBlocks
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

    private static func buildRequest(
        url: URL,
        apiKey: String,
        model: String,
        systemPrompt: String,
        userContent: String,
        stream: Bool
    ) throws -> URLRequest {
        let body = ChatCompletionRequest(
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            temperature: 0.2,
            stream: stream,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: userContent)
            ]
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if stream {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }
        request.setValue(
            "Bearer \(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))",
            forHTTPHeaderField: "Authorization"
        )
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private static func parseNDJSONItem(from rawLine: String) -> (Int, String)? {
        var cleaned = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned.hasPrefix("```") { return nil }
        if cleaned.hasSuffix(",") {
            cleaned.removeLast()
        }

        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}") else {
            return nil
        }

        let jsonSlice = String(cleaned[start...end])
        guard let data = jsonSlice.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        // 标准格式：{"i": 0, "t": "translated"}
        if let text = obj["t"] as? String {
            if let index = obj["i"] as? Int {
                return (index, text)
            }
            if let indexStr = obj["i"] as? String, let index = Int(indexStr) {
                return (index, text)
            }
        }

        // 兼容格式：{"0": "translated"}
        if obj.count == 1, let (k, v) = obj.first, let index = Int(k), let text = v as? String {
            return (index, text)
        }

        return nil
    }

    private static func applyTranslationMap(
        _ map: [String: String],
        to blocks: [TextParagraphBlock]
    ) -> [TextParagraphBlock] {
        blocks.enumerated().map { idx, block in
            var updated = block
            if let translated = map[String(idx)],
               !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updated.translatedText = translated.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                updated.translatedText = block.originalText
            }
            return updated
        }
    }

    private static func normalizedEndpointURL(from raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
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

        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if let lastFence = cleaned.range(of: "```", options: .backwards) {
                cleaned = String(cleaned[..<lastFence.lowerBound])
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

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
