import Foundation
import CoreGraphics
import UIKit

/// 单行 OCR 识别结果（已转换到 UIKit 左上角原点像素坐标系）
struct OCRLine: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let rect: CGRect
    let confidence: Float
}

/// 采样得到的背景与文字配色信息
struct BlockColorStyle: Sendable {
    let backgroundRed: CGFloat
    let backgroundGreen: CGFloat
    let backgroundBlue: CGFloat
    let isComplexBackground: Bool
    let isDarkBackground: Bool

    var backgroundColor: UIColor {
        UIColor(
            red: backgroundRed,
            green: backgroundGreen,
            blue: backgroundBlue,
            alpha: isComplexBackground ? 0.86 : 0.98
        )
    }

    var foregroundColor: UIColor {
        if isDarkBackground {
            return UIColor(white: 0.96, alpha: 1.0)
        } else {
            return UIColor(white: 0.10, alpha: 1.0)
        }
    }

    static let defaultLight = BlockColorStyle(
        backgroundRed: 1,
        backgroundGreen: 1,
        backgroundBlue: 1,
        isComplexBackground: false,
        isDarkBackground: false
    )
}

/// 经空间聚合后的自然段落块，也是翻译与原位重绘的基本单位
struct TextParagraphBlock: Identifiable, Sendable {
    let id: UUID
    let originalText: String
    var translatedText: String?
    /// 像素坐标系下的段落包围盒
    let rect: CGRect
    /// 原始行的平均行高（用于估算原文字号）
    let averageLineHeight: CGFloat
    /// 原始行数
    let lineCount: Int
    /// 向下可用的最大扩展高度（避免译文变长时遮挡下一段）
    var maxExpandableHeight: CGFloat
    /// 采样得到的配色
    var colorStyle: BlockColorStyle

    init(
        id: UUID = UUID(),
        originalText: String,
        translatedText: String? = nil,
        rect: CGRect,
        averageLineHeight: CGFloat,
        lineCount: Int,
        maxExpandableHeight: CGFloat? = nil,
        colorStyle: BlockColorStyle = .defaultLight
    ) {
        self.id = id
        self.originalText = originalText
        self.translatedText = translatedText
        self.rect = rect
        self.averageLineHeight = averageLineHeight
        self.lineCount = lineCount
        self.maxExpandableHeight = maxExpandableHeight ?? rect.height
        self.colorStyle = colorStyle
    }
}

/// 一次完整原位翻译的结果快照
struct ScreenTranslationResult: Sendable {
    let originalImage: UIImage
    let renderedImage: UIImage
    let blocks: [TextParagraphBlock]
    let detectedSourceLanguage: String?
    let targetLanguage: TranslationLanguage
    let engineUsed: TranslationEngineType
    let durationSeconds: TimeInterval
}
