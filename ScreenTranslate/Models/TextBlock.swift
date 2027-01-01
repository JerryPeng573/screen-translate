import Foundation
import CoreGraphics
import UIKit

/// 轻量 RGB 值类型，便于并发安全传递与渐变计算
struct RGBColor: Sendable, Equatable {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat

    var uiColor: UIColor {
        UIColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    func uiColor(alpha: CGFloat) -> UIColor {
        UIColor(red: r, green: g, blue: b, alpha: alpha)
    }

    /// Rec. 601 感知亮度
    var perceivedLuminance: CGFloat {
        0.299 * r + 0.587 * g + 0.114 * b
    }

    /// WCAG 2.1 相对亮度（用于校验文字与背景对比度）
    var relativeLuminance: CGFloat {
        func linearize(_ c: CGFloat) -> CGFloat {
            c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    func contrastRatio(against other: RGBColor) -> CGFloat {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    func distance(to other: RGBColor) -> CGFloat {
        let dr = r - other.r
        let dg = g - other.g
        let db = b - other.b
        return sqrt(dr * dr + dg * dg + db * db)
    }

    static let white = RGBColor(r: 1, g: 1, b: 1)
    static let nearBlack = RGBColor(r: 0.09, g: 0.09, b: 0.10)
    static let nearWhite = RGBColor(r: 0.96, g: 0.96, b: 0.97)
}

/// 段落水平对齐方式
enum TextBlockAlignment: Sendable, Equatable {
    case left
    case center
    case right

    var nsTextAlignment: NSTextAlignment {
        switch self {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }
}

/// 单行 OCR 识别结果（已转换到 UIKit 左上角原点全分辨率像素坐标系）
struct OCRLine: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let rect: CGRect
    let confidence: Float
}

/// 采样得到的背景（支持垂直渐变）与原文字配色信息
struct BlockColorStyle: Sendable {
    let topBackground: RGBColor
    let bottomBackground: RGBColor
    let hasVerticalGradient: Bool
    let foreground: RGBColor
    let isComplexBackground: Bool
    let isDarkBackground: Bool

    var averageBackground: RGBColor {
        RGBColor(
            r: (topBackground.r + bottomBackground.r) * 0.5,
            g: (topBackground.g + bottomBackground.g) * 0.5,
            b: (topBackground.b + bottomBackground.b) * 0.5
        )
    }

    var backgroundColor: UIColor {
        averageBackground.uiColor(alpha: isComplexBackground ? 0.86 : 0.99)
    }

    var foregroundColor: UIColor {
        foreground.uiColor
    }

    static let defaultLight = BlockColorStyle(
        topBackground: .white,
        bottomBackground: .white,
        hasVerticalGradient: false,
        foreground: .nearBlack,
        isComplexBackground: false,
        isDarkBackground: false
    )
}

/// 经空间聚合后的自然段落块，也是翻译与原位重绘的基本单位
struct TextParagraphBlock: Identifiable, Sendable {
    let id: UUID
    let originalText: String
    var translatedText: String?
    /// 全分辨率像素坐标系下的段落包围盒
    let rect: CGRect
    /// 原始行的平均行高（用于估算原文字号）
    let averageLineHeight: CGFloat
    /// 原始行数
    let lineCount: Int
    /// 水平对齐方式（自动识别居中标题/按钮）
    var alignment: TextBlockAlignment
    /// 向下可用的最大扩展高度（避免译文变长时遮挡下一段）
    var maxExpandableHeight: CGFloat
    /// 左侧安全边界（避免覆盖左侧相邻文本或图标）
    var leftSafeBound: CGFloat
    /// 右侧安全边界（避免覆盖右侧相邻按钮/文字）
    var rightSafeBound: CGFloat
    /// 左侧紧贴处是否存在图标/Emoji/头像（存在时收窄左扩边距）
    var hasLeadingGraphic: Bool
    /// 采样得到的背景与文字配色
    var colorStyle: BlockColorStyle

    init(
        id: UUID = UUID(),
        originalText: String,
        translatedText: String? = nil,
        rect: CGRect,
        averageLineHeight: CGFloat,
        lineCount: Int,
        alignment: TextBlockAlignment = .left,
        maxExpandableHeight: CGFloat? = nil,
        leftSafeBound: CGFloat? = nil,
        rightSafeBound: CGFloat? = nil,
        hasLeadingGraphic: Bool = false,
        colorStyle: BlockColorStyle = .defaultLight
    ) {
        self.id = id
        self.originalText = originalText
        self.translatedText = translatedText
        self.rect = rect
        self.averageLineHeight = averageLineHeight
        self.lineCount = lineCount
        self.alignment = alignment
        self.maxExpandableHeight = maxExpandableHeight ?? rect.height
        self.leftSafeBound = leftSafeBound ?? max(8, rect.minX - 6)
        self.rightSafeBound = rightSafeBound ?? (rect.maxX + 12)
        self.hasLeadingGraphic = hasLeadingGraphic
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
