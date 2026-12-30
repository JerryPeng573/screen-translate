import Foundation
import AppIntents
import UIKit

/// 模式 A：全屏交互原位翻译 Intent（打开全屏无边框原位视图）
struct TranslateScreenInteractiveIntent: AppIntent {
    static var title: LocalizedStringResource = "全屏原位翻译（交互模式）"
    static var description = IntentDescription(
        "接收当前屏幕截图，打开全屏原位翻译界面。支持 Apple 本地离线翻译与大模型精翻、长按对比原图及点击复制段落。"
    )
    static var openAppWhenRun: Bool = true

    @Parameter(
        title: "屏幕截图",
        description: "连接快捷指令上一步「截取屏幕」的输出；留空时自动读取剪贴板图片",
        supportedTypeIdentifiers: ["public.image"]
    )
    var screenshot: IntentFile?

    @Parameter(title: "目标语言", default: .followApp)
    var targetLanguage: TargetLanguageAppEnum

    static var parameterSummary: some ParameterSummary {
        Summary("全屏原位翻译 \(\.$screenshot) 为 \(\.$targetLanguage)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let image: UIImage?
        if let file = screenshot {
            image = UIImage(data: file.data)
        } else {
            image = UIPasteboard.general.image
        }

        guard let validImage = image else {
            throw VisionOCRError.invalidImage
        }

        let resolvedTarget = targetLanguage.resolve(fallback: AppSettings.shared.targetLanguage)
        TranslationCoordinator.shared.openInteractiveTranslation(
            image: validImage,
            targetLanguage: resolvedTarget
        )
        return .result()
    }
}
