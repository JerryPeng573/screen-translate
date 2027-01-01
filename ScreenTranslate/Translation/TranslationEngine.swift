import Foundation
import NaturalLanguage
import UIKit

enum TranslationServiceError: LocalizedError {
    case emptyText
    case missingLLMConfiguration
    case invalidEndpointURL
    case networkError(String)
    case invalidResponse(String)
    case appleLanguagePackNotInstalled(source: String, target: String)
    case appleHeadlessRequiresiOS26

    var errorDescription: String? {
        switch self {
        case .emptyText:
            return "未检测到需要翻译的文本"
        case .missingLLMConfiguration:
            return "尚未配置大模型 API（请打开「原位译」App → 设置，填入 API Key）"
        case .invalidEndpointURL:
            return "API 地址格式无效，请检查设置中的 Base URL"
        case .networkError(let detail):
            return "网络请求失败：\(detail)"
        case .invalidResponse(let detail):
            return "翻译结果解析失败：\(detail)"
        case .appleLanguagePackNotInstalled(let source, let target):
            return "尚未下载离线语言包（\(source) → \(target)）。请先在 App 内使用「全屏交互模式」触发一次系统下载，或在设置中切换为大模型 API。"
        case .appleHeadlessRequiresiOS26:
            return "当前 iOS 系统限制 Apple 本地翻译必须在 App 前台执行。请在设置中配置大模型 API（即可实现不跳 App 极速预览），或改用「全屏原位翻译（交互模式）」快捷指令。"
        }
    }
}

/// 基于 NaturalLanguage 的本地离线语种检测
struct LanguageDetector {
    /// 检测整屏主要源语言代码（如 "zh-Hans", "en", "ja"）
    static func detectDominantLanguage(for blocks: [TextParagraphBlock]) -> String? {
        let combined = blocks.map(\.originalText).joined(separator: "\n")
        return detectLanguage(for: combined)
    }

    static func detectLanguage(for text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let dominant = recognizer.dominantLanguage, dominant != .undetermined else {
            return nil
        }
        return normalizeCode(dominant.rawValue)
    }

    private static func normalizeCode(_ raw: String) -> String {
        switch raw {
        case "zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es":
            return raw
        default:
            if raw.hasPrefix("zh-Hans") { return "zh-Hans" }
            if raw.hasPrefix("zh-Hant") { return "zh-Hant" }
            return raw
        }
    }
}

/// 无头/后台全流程翻译管线（供快捷指令「极速预览」及 LLM 交互模式复用）
struct HeadlessTranslationPipeline {
    static func run(
        on image: UIImage,
        targetLanguage: TranslationLanguage,
        settings: TranslationSettingsSnapshot
    ) async throws -> ScreenTranslationResult {
        let start = Date()
        let normalized = VisionOCRService.normalizeImage(image, maxDimension: 2400)
        let rawLines = try await VisionOCRService.recognizeLines(in: normalized)

        var blocks = LayoutClusterEngine.buildParagraphs(
            from: rawLines,
            imageSize: normalized.size,
            filterStatusBar: settings.filterStatusBar
        )

        guard !blocks.isEmpty else {
            throw VisionOCRError.noTextFound
        }

        blocks = BackgroundColorSampler.enrichColorStyles(blocks: blocks, in: normalized)
        let detectedLang = LanguageDetector.detectDominantLanguage(for: blocks)

        let translatedBlocks: [TextParagraphBlock]
        let actualEngine: TranslationEngineType

        switch settings.engineType {
        case .llmAPI:
            translatedBlocks = try await LLMTranslationService.translate(
                blocks: blocks,
                targetLanguage: targetLanguage,
                settings: settings
            )
            actualEngine = .llmAPI

        case .appleLocal:
            do {
                translatedBlocks = try await AppleTranslationService.translateHeadless(
                    blocks: blocks,
                    detectedSourceCode: detectedLang,
                    targetLanguage: targetLanguage
                )
                actualEngine = .appleLocal
            } catch let error as TranslationServiceError {
                switch error {
                case .appleHeadlessRequiresiOS26, .appleLanguagePackNotInstalled:
                    if settings.autoFallbackToLLMInBackground && settings.hasValidLLMConfig {
                        translatedBlocks = try await LLMTranslationService.translate(
                            blocks: blocks,
                            targetLanguage: targetLanguage,
                            settings: settings
                        )
                        actualEngine = .llmAPI
                    } else {
                        throw error
                    }
                default:
                    throw error
                }
            }
        }

        let rendered = InPlaceImageRenderer.render(
            baseImage: normalized,
            blocks: translatedBlocks
        )

        return ScreenTranslationResult(
            originalImage: normalized,
            renderedImage: rendered,
            blocks: translatedBlocks,
            detectedSourceLanguage: detectedLang,
            targetLanguage: targetLanguage,
            engineUsed: actualEngine,
            durationSeconds: Date().timeIntervalSince(start)
        )
    }
}
