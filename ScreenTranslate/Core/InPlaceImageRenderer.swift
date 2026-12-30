import Foundation
import CoreGraphics
import UIKit

/// 原位翻译图片重绘引擎：
/// 1. 在原文位置以采样的背景色（或复杂图半透明胶囊）抹除原文
/// 2. 通过二分法寻找最合适字号，在允许的扩展高度内自动折行渲染译文
struct InPlaceImageRenderer {
    static func render(
        baseImage: UIImage,
        blocks: [TextParagraphBlock]
    ) -> UIImage {
        let size = baseImage.size
        guard size.width > 0, size.height > 0 else { return baseImage }

        let format = UIGraphicsImageRendererFormat()
        format.scale = baseImage.scale
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            // 1. 先绘制原始截图作为底层
            baseImage.draw(in: CGRect(origin: .zero, size: size))

            let cgContext = ctx.cgContext

            for block in blocks {
                guard let translated = block.translatedText,
                      !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                // 如果译文与原文完全相同，保留原图清晰渲染，避免无谓遮盖
                if translated == block.originalText {
                    continue
                }

                drawBlock(
                    block,
                    translatedText: translated,
                    canvasSize: size,
                    in: cgContext
                )
            }
        }
    }

    private static func drawBlock(
        _ block: TextParagraphBlock,
        translatedText: String,
        canvasSize: CGSize,
        in context: CGContext
    ) {
        let style = block.colorStyle
        let horizPad: CGFloat = max(4, block.averageLineHeight * 0.14)
        let vertPad: CGFloat = max(3, block.averageLineHeight * 0.10)

        // 给译文稍微宽一点的可用宽度（不超过画布左右边距），提升中译英排版舒适度
        let safeMinX = max(8, block.rect.minX - horizPad)
        let safeMaxX = min(canvasSize.width - 8, block.rect.maxX + horizPad * 2.2)
        let drawWidth = max(24, safeMaxX - safeMinX)

        // 二分法寻找最佳字号
        let layout = fitText(
            translatedText,
            width: drawWidth - horizPad * 1.2,
            maxHeight: max(block.rect.height, block.maxExpandableHeight),
            estimatedOriginalLineHeight: block.averageLineHeight,
            textColor: style.foregroundColor
        )

        // 覆盖底板至少盖住原始文字区域，并在译文更长时平滑向下延展
        let coverHeight = max(block.rect.height + vertPad * 2, layout.measuredHeight + vertPad * 2)
        let coverMinY = max(0, block.rect.minY - vertPad)
        let clampedCoverHeight = min(coverHeight, canvasSize.height - coverMinY)

        let coverRect = CGRect(
            x: safeMinX,
            y: coverMinY,
            width: drawWidth,
            height: clampedCoverHeight
        )

        // 1. 绘制原位擦除底板
        context.saveGState()
        let cornerRadius = min(10, max(4, block.averageLineHeight * 0.22))
        let pillPath = UIBezierPath(roundedRect: coverRect, cornerRadius: cornerRadius)

        if style.isComplexBackground {
            // 复杂照片背景上使用微透明底板 + 细微描边，保证可读性
            let plateColor = style.isDarkBackground
                ? UIColor(white: 0.08, alpha: 0.84)
                : UIColor(white: 0.98, alpha: 0.88)
            plateColor.setFill()
            pillPath.fill()

            let borderColor = style.isDarkBackground
                ? UIColor(white: 1.0, alpha: 0.14)
                : UIColor(white: 0.0, alpha: 0.08)
            borderColor.setStroke()
            pillPath.lineWidth = 1.0
            pillPath.stroke()
        } else {
            // 纯色/柔和渐变 UI 背景直接用采样中位数背景色无缝填平
            style.backgroundColor.setFill()
            pillPath.fill()
        }
        context.restoreGState()

        // 2. 在底板内垂直居中绘制译文
        let verticalOffset = max(0, (coverRect.height - layout.measuredHeight) * 0.5)
        let textRect = CGRect(
            x: coverRect.minX + horizPad * 0.6,
            y: coverRect.minY + verticalOffset,
            width: drawWidth - horizPad * 1.2,
            height: layout.measuredHeight + 4
        )

        layout.attributedString.draw(
            with: textRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
    }

    private struct FittedTextLayout {
        let attributedString: NSAttributedString
        let measuredHeight: CGFloat
    }

    private static func fitText(
        _ text: String,
        width: CGFloat,
        maxHeight: CGFloat,
        estimatedOriginalLineHeight: CGFloat,
        textColor: UIColor
    ) -> FittedTextLayout {
        let maxFontSize = max(13, min(72, estimatedOriginalLineHeight * 0.80))
        let minFontSize = max(11, min(maxFontSize, estimatedOriginalLineHeight * 0.44))

        func buildAttributed(fontSize: CGFloat) -> (NSAttributedString, CGFloat) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.lineSpacing = max(1.5, fontSize * 0.14)
            paragraph.alignment = .left

            let weight: UIFont.Weight = estimatedOriginalLineHeight >= 46 ? .semibold : .regular
            let font = UIFont.systemFont(ofSize: fontSize, weight: weight)

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let bounds = attrStr.boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            return (attrStr, ceil(bounds.height))
        }

        // 先尝试最大字号（原文字号），放得下就直接用，视觉最一致
        let (maxAttr, maxH) = buildAttributed(fontSize: maxFontSize)
        if maxH <= maxHeight {
            return FittedTextLayout(attributedString: maxAttr, measuredHeight: maxH)
        }

        // 二分查找最合适字号
        var low = minFontSize
        var high = maxFontSize
        var best = buildAttributed(fontSize: minFontSize)

        for _ in 0..<8 {
            let mid = (low + high) * 0.5
            let candidate = buildAttributed(fontSize: mid)
            if candidate.1 <= maxHeight {
                best = candidate
                low = mid
            } else {
                high = mid
            }
        }

        return FittedTextLayout(attributedString: best.0, measuredHeight: best.1)
    }
}
