import Foundation
import SwiftUI

/// 翻译引擎类型
enum TranslationEngineType: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleLocal = "apple_local"
    case llmAPI = "llm_api"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleLocal: return "Apple 本地离线翻译"
        case .llmAPI: return "大模型 API 精翻"
        }
    }

    var shortName: String {
        switch self {
        case .appleLocal: return "Apple 离线"
        case .llmAPI: return "AI 精翻"
        }
    }
}

/// 大模型服务商快捷预设
enum LLMProviderPreset: String, CaseIterable, Identifiable {
    case gemini = "Gemini (Google)"
    case openAI = "OpenAI"
    case deepSeek = "DeepSeek"
    case custom = "自定义 OpenAI 兼容"

    var id: String { rawValue }

    var defaultBaseURL: String {
        switch self {
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        case .openAI: return "https://api.openai.com/v1/chat/completions"
        case .deepSeek: return "https://api.deepseek.com/v1/chat/completions"
        case .custom: return ""
        }
    }

    var defaultModel: String {
        switch self {
        case .gemini: return "gemini-2.5-flash"
        case .openAI: return "gpt-4o-mini"
        case .deepSeek: return "deepseek-chat"
        case .custom: return ""
        }
    }
}

/// 不可变配置快照，便于在后台线程和 AppIntent 中安全读取
struct TranslationSettingsSnapshot: Sendable {
    let engineType: TranslationEngineType
    let targetLanguage: TranslationLanguage
    let llmBaseURL: String
    let llmAPIKey: String
    let llmModel: String
    let llmCustomPrompt: String
    let filterStatusBar: Bool
    let autoFallbackToLLMInBackground: Bool

    var hasValidLLMConfig: Bool {
        !llmBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !llmAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !llmModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 全局应用设置（持久化至 UserDefaults）
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let engineType = "st_engine_type"
        static let targetLanguage = "st_target_language"
        static let llmBaseURL = "st_llm_base_url"
        static let llmAPIKey = "st_llm_api_key"
        static let llmModel = "st_llm_model"
        static let llmCustomPrompt = "st_llm_custom_prompt"
        static let filterStatusBar = "st_filter_status_bar"
        static let autoFallbackToLLMInBackground = "st_auto_fallback_llm_bg"
    }

    @Published var engineType: TranslationEngineType {
        didSet { defaults.set(engineType.rawValue, forKey: Keys.engineType) }
    }

    @Published var targetLanguage: TranslationLanguage {
        didSet { defaults.set(targetLanguage.rawValue, forKey: Keys.targetLanguage) }
    }

    @Published var llmBaseURL: String {
        didSet { defaults.set(llmBaseURL, forKey: Keys.llmBaseURL) }
    }

    @Published var llmAPIKey: String {
        didSet { defaults.set(llmAPIKey, forKey: Keys.llmAPIKey) }
    }

    @Published var llmModel: String {
        didSet { defaults.set(llmModel, forKey: Keys.llmModel) }
    }

    @Published var llmCustomPrompt: String {
        didSet { defaults.set(llmCustomPrompt, forKey: Keys.llmCustomPrompt) }
    }

    @Published var filterStatusBar: Bool {
        didSet { defaults.set(filterStatusBar, forKey: Keys.filterStatusBar) }
    }

    @Published var autoFallbackToLLMInBackground: Bool {
        didSet { defaults.set(autoFallbackToLLMInBackground, forKey: Keys.autoFallbackToLLMInBackground) }
    }

    private init() {
        let savedEngine = defaults.string(forKey: Keys.engineType)
            .flatMap(TranslationEngineType.init(rawValue:)) ?? .appleLocal
        let savedLang = defaults.string(forKey: Keys.targetLanguage)
            .flatMap(TranslationLanguage.init(rawValue:)) ?? .english

        self.engineType = savedEngine
        self.targetLanguage = savedLang
        self.llmBaseURL = defaults.string(forKey: Keys.llmBaseURL)
            ?? LLMProviderPreset.gemini.defaultBaseURL
        self.llmAPIKey = defaults.string(forKey: Keys.llmAPIKey) ?? ""
        self.llmModel = defaults.string(forKey: Keys.llmModel)
            ?? LLMProviderPreset.gemini.defaultModel
        self.llmCustomPrompt = defaults.string(forKey: Keys.llmCustomPrompt) ?? ""
        self.filterStatusBar = defaults.object(forKey: Keys.filterStatusBar) as? Bool ?? true
        self.autoFallbackToLLMInBackground = defaults.object(forKey: Keys.autoFallbackToLLMInBackground) as? Bool ?? true
    }

    func applyPreset(_ preset: LLMProviderPreset) {
        if !preset.defaultBaseURL.isEmpty {
            llmBaseURL = preset.defaultBaseURL
        }
        if !preset.defaultModel.isEmpty {
            llmModel = preset.defaultModel
        }
    }

    func snapshot() -> TranslationSettingsSnapshot {
        TranslationSettingsSnapshot(
            engineType: engineType,
            targetLanguage: targetLanguage,
            llmBaseURL: llmBaseURL,
            llmAPIKey: llmAPIKey,
            llmModel: llmModel,
            llmCustomPrompt: llmCustomPrompt,
            filterStatusBar: filterStatusBar,
            autoFallbackToLLMInBackground: autoFallbackToLLMInBackground
        )
    }
}
