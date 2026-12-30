import Foundation
import AppIntents
import UIKit
import UniformTypeIdentifiers

/// 模式 B：不跳 App 后台原位渲染 Intent，输出译图供快捷指令「快速查看」直接在当前 App 上方弹窗预览
struct TranslateScreenQuickLookIntent: AppIntent {
    static var title: LocalizedStringResource = "极速原位翻译（返回译图）"
    static var description = IntentDescription(
        "在后台对截图进行原位翻译重绘并直接返回图片。配合快捷指令的「快速查看」动作，无需离开当前 App 即可弹出全屏译图预览。"
    )
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "屏幕截图",
        description: "连接快捷指令上一步「截取屏幕」的输出；留空时自动读取剪贴板图片",
        supportedTypeIdentifiers: ["public.image"]
    )
    var screenshot: IntentFile?

    @Parameter(title: "目标语言", default: .followApp)
    var targetLanguage: TargetLanguageAppEnum

    static var parameterSummary: some ParameterSummary {
        Summary("后台原位翻译 \(\.$screenshot) 为 \(\.$targetLanguage) 并输出译图")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let image: UIImage?
        if let file = screenshot {
            image = UIImage(data: file.data)
        } else {
            image = await MainActor.run { UIPasteboard.general.image }
        }

        guard let validImage = image else {
            throw VisionOCRError.invalidImage
        }

        let settings = await MainActor.run { AppSettings.shared.snapshot() }
        let resolvedTarget = targetLanguage.resolve(fallback: settings.targetLanguage)

        let result = try await HeadlessTranslationPipeline.run(
            on: validImage,
            targetLanguage: resolvedTarget,
            settings: settings
        )

        // 使用高质量 JPEG/PNG 写入临时文件，返回给快捷指令「快速查看」
        guard let pngData = result.renderedImage.pngData() else {
            throw VisionOCRError.invalidImage
        }

        let filename = "ScreenTranslate_\(Int(Date().timeIntervalSince1970)).png"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try pngData.write(to: tempURL, options: .atomic)

        let outputFile = IntentFile(
            fileURL: tempURL,
            filename: filename,
            type: .png
        )
        return .result(value: outputFile)
    }
}
