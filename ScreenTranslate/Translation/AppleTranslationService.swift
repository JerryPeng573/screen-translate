import Foundation
import Translation

/// Apple 原生 Translation 框架封装：
/// - iOS 18+ 前台交互模式通过 SwiftUI `.translationTask` 获取 `TranslationSession`
/// - iOS 26+ 支持在后台快捷指令中直接调用 `TranslationSession(installedSource:target:)`
struct AppleTranslationService {
    /// 使用 SwiftUI `.translationTask` 提供的 session 批量翻译所有段落（兼容 iOS 18+）
    static func translate(
        blocks: [TextParagraphBlock],
        targetLanguage: TranslationLanguage,
        using session: TranslationSession
    ) async throws -> [TextParagraphBlock] {
        guard !blocks.isEmpty else { return [] }

        // 跳过已经是目标语言的段落，避免同语种翻译报错
        var requests: [TranslationSession.Request] = []
        var skippedIndices = Set<Int>()

        for (index, block) in blocks.enumerated() {
            let blockLang = LanguageDetector.detectLanguage(for: block.originalText)
            if targetLanguage.matches(detectedCode: blockLang) {
                skippedIndices.insert(index)
                continue
            }
            requests.append(
                TranslationSession.Request(
                    sourceText: block.originalText,
                    clientIdentifier: String(index)
                )
            )
        }

        guard !requests.isEmpty else {
            return blocks.map { block in
                var copy = block
                copy.translatedText = block.originalText
                return copy
            }
        }

        let responses = try await session.translations(from: requests)
        var map: [String: String] = [:]
        for response in responses {
            if let key = response.clientIdentifier {
                map[key] = response.targetText
            }
        }

        return blocks.enumerated().map { idx, block in
            var updated = block
            if skippedIndices.contains(idx) {
                updated.translatedText = block.originalText
            } else {
                updated.translatedText = map[String(idx)] ?? block.originalText
            }
            return updated
        }
    }

    /// 无 UI 后台直调本地翻译（需 iOS 26+ 及已下载离线语言包）
    static func translateHeadless(
        blocks: [TextParagraphBlock],
        detectedSourceCode: String?,
        targetLanguage: TranslationLanguage
    ) async throws -> [TextParagraphBlock] {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let sourceCode = detectedSourceCode ?? "zh-Hans"
            if targetLanguage.matches(detectedCode: sourceCode) {
                return blocks.map { block in
                    var copy = block
                    copy.translatedText = block.originalText
                    return copy
                }
            }

            let sourceLang = Locale.Language(identifier: sourceCode)
            let targetLang = targetLanguage.localeLanguage
            let availability = LanguageAvailability()
            let status = await availability.status(from: sourceLang, to: targetLang)

            guard status == .installed else {
                throw TranslationServiceError.appleLanguagePackNotInstalled(
                    source: sourceCode,
                    target: targetLanguage.displayName
                )
            }

            let session = TranslationSession(installedSource: sourceLang, target: targetLang)
            return try await translate(
                blocks: blocks,
                targetLanguage: targetLanguage,
                using: session
            )
        }
        #endif

        throw TranslationServiceError.appleHeadlessRequiresiOS26
    }

    /// 构造 SwiftUI `.translationTask` 所需的配置对象
    static func makeConfiguration(
        detectedSourceCode: String?,
        targetLanguage: TranslationLanguage
    ) -> TranslationSession.Configuration {
        let target = targetLanguage.localeLanguage
        if let code = detectedSourceCode, !targetLanguage.matches(detectedCode: code) {
            return TranslationSession.Configuration(
                source: Locale.Language(identifier: code),
                target: target
            )
        }
        return TranslationSession.Configuration(source: nil, target: target)
    }
}
