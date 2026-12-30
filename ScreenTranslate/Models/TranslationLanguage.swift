import Foundation
import AppIntents

/// 支持的目标翻译语言
enum TranslationLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case english = "en"
    case chineseSimplified = "zh-Hans"
    case chineseTraditional = "zh-Hant"
    case japanese = "ja"
    case korean = "ko"
    case french = "fr"
    case german = "de"
    case spanish = "es"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "English"
        case .chineseSimplified: return "简体中文"
        case .chineseTraditional: return "繁體中文"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .spanish: return "Español"
        }
    }

    var shortLabel: String {
        switch self {
        case .english: return "EN"
        case .chineseSimplified: return "简中"
        case .chineseTraditional: return "繁中"
        case .japanese: return "日文"
        case .korean: return "韩文"
        case .french: return "法文"
        case .german: return "德文"
        case .spanish: return "西文"
        }
    }

    var promptName: String {
        switch self {
        case .english: return "English"
        case .chineseSimplified: return "Simplified Chinese (简体中文)"
        case .chineseTraditional: return "Traditional Chinese (繁體中文)"
        case .japanese: return "Japanese"
        case .korean: return "Korean"
        case .french: return "French"
        case .german: return "German"
        case .spanish: return "Spanish"
        }
    }

    var localeLanguage: Locale.Language {
        Locale.Language(identifier: rawValue)
    }

    /// 判断检测到的语言代码是否已经和目标语言相同
    func matches(detectedCode: String?) -> Bool {
        guard let code = detectedCode?.lowercased() else { return false }
        switch self {
        case .chineseSimplified:
            return code == "zh-hans" || code == "zh-cn" || code == "zh"
        case .chineseTraditional:
            return code == "zh-hant" || code == "zh-tw" || code == "zh-hk"
        default:
            return code.hasPrefix(rawValue.lowercased())
        }
    }
}

/// 暴露给 iOS 快捷指令参数的语言枚举
enum TargetLanguageAppEnum: String, AppEnum {
    case followApp = "follow_app"
    case english = "en"
    case chineseSimplified = "zh-Hans"
    case chineseTraditional = "zh-Hant"
    case japanese = "ja"
    case korean = "ko"
    case french = "fr"
    case german = "de"
    case spanish = "es"

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "目标语言"

    static var caseDisplayRepresentations: [TargetLanguageAppEnum: DisplayRepresentation] = [
        .followApp: "跟随 App 设置",
        .english: "English",
        .chineseSimplified: "简体中文",
        .chineseTraditional: "繁體中文",
        .japanese: "日本語",
        .korean: "한국어",
        .french: "Français",
        .german: "Deutsch",
        .spanish: "Español"
    ]

    func resolve(fallback: TranslationLanguage) -> TranslationLanguage {
        if self == .followApp {
            return fallback
        }
        return TranslationLanguage(rawValue: rawValue) ?? fallback
    }
}
