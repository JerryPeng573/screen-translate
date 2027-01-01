import Foundation
import CoreGraphics
import UIKit

/// 原位翻译图片重绘引擎（第二梯队增强版）：
/// 1. 纯色/渐变背景自动无缝擦除（支持垂直 CGGradient 过渡），复杂照片背景采用柔和半透明胶囊
/// 2. 尊重原图对齐方式（左/中/右）与左右相邻块防碰撞，且自动避让行首图标/Emoji/头像
/// 3. 保留满足 WCAG 对比度的原始文字颜色，二分法动态适配字号并自动折行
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
            // 1. 以全分辨率原图作为底层
            baseImage.draw(in: CGRect(origin: .zero, size: size))

            let cgContext = ctx.cgContext

            for block in blocks {
                guard let translated = block.translatedText,
                      !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                // 译文与原文一致时保留原图锐利渲染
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

        // 按对齐方式与左侧图标避让策略计算水平覆盖区域，绝不覆盖相邻按钮/图标/头像
        let minAllowedX = max(8, block.leftSafeBound)
        let maxAllowedX = min(canvasSize.width - 8, block.rightSafeBound)

        let safeMinX: CGFloat
        let safeMaxX: CGFloat

        switch block.alignment {
        case .center:
            let symExpand = horizPad * 2.0
            let leftSpace = max(0, block.rect.minX - minAllowedX)
            let rightSpace = max(0, maxAllowedX - block.rect.maxX)
            let actualExpand = min(symExpand, min(leftSpace, rightSpace))
            safeMinX = block.rect.minX - actualExpand
            safeMaxX = block.rect.maxX + actualExpand

        case .right:
            safeMinX = max(minAllowedX, block.rect.minX - horizPad * 2.2)
            safeMaxX = min(maxAllowedX, block.rect.maxX + horizPad)

        case .left:
            // 左侧检测到 Emoji/图标/头像时收窄左扩边距，防止盖住 📌 或用户头像
            let leftPad = block.hasLeadingGraphic ? min(2.0, horizPad * 0.35) : horizPad
            safeMinX = max(minAllowedX, block.rect.minX - leftPad)
            safeMaxX = min(maxAllowedX, block.rect.maxX + horizPad * 2.2)
        }

        let drawWidth = max(24, safeMaxX - safeMinX)
        let innerHorizontalInset = block.hasLeadingGraphic ? max(2, horizPad * 0.35) : (horizPad * 0.6)
        let textDrawWidth = max(18, drawWidth - innerHorizontalInset * 2.0)

        // 二分法寻找最佳字号
        let layout = fitText(
            translatedText,
            width: textDrawWidth,
            maxHeight: max(block.rect.height, block.maxExpandableHeight),
            estimatedOriginalLineHeight: block.averageLineHeight,
            textColor: style.foregroundColor,
            alignment: block.alignment
        )

        // 覆盖底板至少盖住原始文字区域，译文更长时平滑向下延展
        let coverHeight = max(block.rect.height + vertPad * 2, layout.measuredHeight + vertPad * 2)
        let coverMinY = max(0, block.rect.minY - vertPad)
        let clampedCoverHeight = min(coverHeight, canvasSize.height - coverMinY)

        let coverRect = CGRect(
            x: safeMinX,
            y: coverMinY,
            width: drawWidth,
            height: clampedCoverHeight
        )

        // 1. 绘制原位擦除底板（复杂照片 -> 半透明胶囊；平滑渐变 -> CGGradient 线性渐变；纯色 -> 中位数填平）
        context.saveGState()
        let cornerRadius = min(10, max(4, block.averageLineHeight * 0.22))
        let pillPath = UIBezierPath(roundedRect: coverRect, cornerRadius: cornerRadius)

        if style.isComplexBackground {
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
        } else if style.hasVerticalGradient {
            pillPath.addClip()
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let colors = [
                style.topBackground.uiColor.cgColor,
                style.bottomBackground.uiColor.cgColor
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
                context.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: coverRect.midX, y: coverRect.minY),
                    end: CGPoint(x: coverRect.midX, y: coverRect.maxY),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            } else {
                style.backgroundColor.setFill()
                pillPath.fill()
            }
        } else {
            style.backgroundColor.setFill()
            pillPath.fill()
        }
        context.restoreGState()

        // 2. 在底板内垂直居中绘制译文
        let verticalOffset = max(0, (coverRect.height - layout.measuredHeight) * 0.5)
        let textRect = CGRect(
            x: coverRect.minX + innerHorizontalInset,
            y: coverRect.minY + verticalOffset,
            width: textDrawWidth,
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
        textColor: UIColor,
        alignment: TextBlockAlignment
    ) -> FittedTextLayout {
        let maxFontSize = max(13, min(78, estimatedOriginalLineHeight * 0.80))
        let minFontSize = max(11, min(maxFontSize, estimatedOriginalLineHeight * 0.44))

        func buildAttributed(fontSize: CGFloat) -> (NSAttributedString, CGFloat) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.lineSpacing = max(1.5, fontSize * 0.14)
            paragraph.alignment = alignment.nsTextAlignment

            let weight: UIFont.Weight = estimatedOriginalLineHeight >= 52 ? .semibold : .regular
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

        let (maxAttr, maxH) = buildAttributed(fontSize: maxFontSize)
        if maxH <= maxHeight {
            return FittedTextLayout(attributedString: maxAttr, measuredHeight: maxH)
        }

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
