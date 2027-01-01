import Foundation
import CoreGraphics
import UIKit

/// 对图片做一次 RGBA 像素采样，自动分析每个文字块的：
/// 1. 顶部与底部中位数背景色（支持垂直渐变无痕擦除）
/// 2. 复杂照片背景 vs 平滑纯色/渐变 UI 背景
/// 3. 原始文字墨迹配色（满足 WCAG 对比度时保留蓝字/红字/灰字等原色）
/// 4. 左侧是否紧贴图标/Emoji/头像（用于渲染时避让）
struct BackgroundColorSampler {
    static func enrichColorStyles(
        blocks: [TextParagraphBlock],
        in normalizedImage: UIImage
    ) -> [TextParagraphBlock] {
        guard let cgImage = normalizedImage.cgImage else { return blocks }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return blocks }

        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixelBuffer = [UInt8](repeating: 0, count: height * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let context = CGContext(
            data: &pixelBuffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return blocks
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        return blocks.map { block in
            var updated = block
            let sampled = sampleStyle(
                for: block.rect,
                averageLineHeight: block.averageLineHeight,
                buffer: pixelBuffer,
                width: width,
                height: height,
                bytesPerRow: bytesPerRow
            )
            updated.colorStyle = sampled.style
            updated.hasLeadingGraphic = sampled.hasLeadingGraphic
            return updated
        }
    }

    private struct SampleResult {
        let style: BlockColorStyle
        let hasLeadingGraphic: Bool
    }

    private static func sampleStyle(
        for rect: CGRect,
        averageLineHeight: CGFloat,
        buffer: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> SampleResult {
        let pad: CGFloat = max(3.0, min(6.0, averageLineHeight * 0.10))
        let minX = clamp(Int(floor(rect.minX - pad)), 0, width - 1)
        let maxX = clamp(Int(ceil(rect.maxX + pad)), 0, width - 1)
        let minY = clamp(Int(floor(rect.minY - pad)), 0, height - 1)
        let maxY = clamp(Int(ceil(rect.maxY + pad)), 0, height - 1)

        func readRGB(x: Int, y: Int) -> RGBColor {
            let offset = y * bytesPerRow + x * 4
            guard offset + 2 < buffer.count else { return .white }
            return RGBColor(
                r: CGFloat(buffer[offset]) / 255.0,
                g: CGFloat(buffer[offset + 1]) / 255.0,
                b: CGFloat(buffer[offset + 2]) / 255.0
            )
        }

        // 1. 分别采样顶边与底边像素（识别平滑垂直渐变，同时避免被渐变误判为复杂照片）
        var topSamples: [RGBColor] = []
        var bottomSamples: [RGBColor] = []
        let stepX = max(1, (maxX - minX) / 28)
        var x = minX
        while x <= maxX {
            topSamples.append(readRGB(x: x, y: minY))
            bottomSamples.append(readRGB(x: x, y: maxY))
            x += stepX
        }

        guard !topSamples.isEmpty, !bottomSamples.isEmpty else {
            return SampleResult(style: .defaultLight, hasLeadingGraphic: false)
        }

        let topMed = medianColor(topSamples)
        let bottomMed = medianColor(bottomSamples)

        // 分别衡量顶边与底边自身的平滑度，区分「平滑渐变背景」vs「杂乱照片背景」
        let topMAD = meanAbsoluteDeviation(topSamples, from: topMed)
        let bottomMAD = meanAbsoluteDeviation(bottomSamples, from: bottomMed)
        let edgeRoughness = (topMAD + bottomMAD) * 0.5
        let isComplex = edgeRoughness > 0.088

        let topBottomDiff = topMed.distance(to: bottomMed)
        let hasVerticalGradient = !isComplex && topBottomDiff > 0.022 && rect.height >= 24

        let avgBg = RGBColor(
            r: (topMed.r + bottomMed.r) * 0.5,
            g: (topMed.g + bottomMed.g) * 0.5,
            b: (topMed.b + bottomMed.b) * 0.5
        )
        let isDark = avgBg.perceivedLuminance < 0.52

        // 2. 采样段落框内与背景色差最远的墨迹像素，尽可能还原原始文字配色（如蓝链接/红价签/灰副标题）
        let sampledForeground = sampleInkColor(
            in: rect,
            topBg: topMed,
            bottomBg: bottomMed,
            isDark: isDark,
            isComplex: isComplex,
            readRGB: readRGB,
            width: width,
            height: height
        )

        // 3. 检测左侧紧邻处是否有独立图标 / Emoji / 头像（例如小红书行首 📌 或头像）
        let hasLeadingGraphic = detectLeadingGraphic(
            leftOf: rect,
            averageLineHeight: averageLineHeight,
            background: avgBg,
            isComplex: isComplex,
            readRGB: readRGB,
            width: width,
            height: height
        )

        let style = BlockColorStyle(
            topBackground: topMed,
            bottomBackground: hasVerticalGradient ? bottomMed : topMed,
            hasVerticalGradient: hasVerticalGradient,
            foreground: sampledForeground,
            isComplexBackground: isComplex,
            isDarkBackground: isDark
        )
        return SampleResult(style: style, hasLeadingGraphic: hasLeadingGraphic)
    }

    private static func sampleInkColor(
        in rect: CGRect,
        topBg: RGBColor,
        bottomBg: RGBColor,
        isDark: Bool,
        isComplex: Bool,
        readRGB: (Int, Int) -> RGBColor,
        width: Int,
        height: Int
    ) -> RGBColor {
        let fallbackInk: RGBColor = isDark ? .nearWhite : .nearBlack
        if isComplex {
            return fallbackInk
        }

        let startX = clamp(Int(rect.minX + 2), 0, width - 1)
        let endX = clamp(Int(rect.maxX - 2), 0, width - 1)
        let startY = clamp(Int(rect.minY + 2), 0, height - 1)
        let endY = clamp(Int(rect.maxY - 2), 0, height - 1)
        guard endX > startX, endY > startY else { return fallbackInk }

        let stepX = max(1, (endX - startX) / 22)
        let stepY = max(1, (endY - startY) / 14)

        var candidates: [(color: RGBColor, dist: CGFloat)] = []
        let spanY = max(1.0, CGFloat(endY - startY))

        var y = startY
        while y <= endY {
            let t = CGFloat(y - startY) / spanY
            let localBg = RGBColor(
                r: topBg.r + (bottomBg.r - topBg.r) * t,
                g: topBg.g + (bottomBg.g - topBg.g) * t,
                b: topBg.b + (bottomBg.b - topBg.b) * t
            )
            var x = startX
            while x <= endX {
                let px = readRGB(x, y)
                let dist = px.distance(to: localBg)
                if dist > 0.16 {
                    candidates.append((px, dist))
                }
                x += stepX
            }
            y += stepY
        }

        guard candidates.count >= 4 else { return fallbackInk }

        // 取色差最远的 30% 核心墨迹像素（排除抗锯齿边缘半透明像素）
        candidates.sort { $0.dist > $1.dist }
        let topCount = max(3, Int(Double(candidates.count) * 0.30))
        let coreInkPixels = candidates.prefix(topCount).map(\.color)
        let inkMed = medianColor(coreInkPixels)

        // 校验 WCAG 对比度，确保译文绝不会发虚或难辨认
        let contrastTop = inkMed.contrastRatio(against: topBg)
        let contrastBottom = inkMed.contrastRatio(against: bottomBg)
        if min(contrastTop, contrastBottom) >= 4.2 {
            return inkMed
        }
        return fallbackInk
    }

    private static func detectLeadingGraphic(
        leftOf rect: CGRect,
        averageLineHeight: CGFloat,
        background: RGBColor,
        isComplex: Bool,
        readRGB: (Int, Int) -> RGBColor,
        width: Int,
        height: Int
    ) -> Bool {
        guard !isComplex else { return false }

        let probeWidth = max(10.0, averageLineHeight * 0.95)
        let probeMaxX = clamp(Int(floor(rect.minX - 3)), 0, width - 1)
        let probeMinX = clamp(Int(floor(rect.minX - probeWidth)), 0, width - 1)
        guard probeMaxX - probeMinX >= 4 else { return false }

        let probeMinY = clamp(Int(floor(rect.minY)), 0, height - 1)
        let probeMaxY = clamp(Int(ceil(min(rect.maxY, rect.minY + averageLineHeight * 1.2))), 0, height - 1)
        guard probeMaxY > probeMinY else { return false }

        let stepX = max(1, (probeMaxX - probeMinX) / 8)
        let stepY = max(1, (probeMaxY - probeMinY) / 8)

        var total = 0
        var nonBackground = 0
        var y = probeMinY
        while y <= probeMaxY {
            var x = probeMinX
            while x <= probeMaxX {
                total += 1
                if readRGB(x, y).distance(to: background) > 0.14 {
                    nonBackground += 1
                }
                x += stepX
            }
            y += stepY
        }

        guard total > 0 else { return false }
        return Double(nonBackground) / Double(total) >= 0.12
    }

    private static func medianColor(_ samples: [RGBColor]) -> RGBColor {
        let rs = samples.map(\.r).sorted()
        let gs = samples.map(\.g).sorted()
        let bs = samples.map(\.b).sorted()
        let mid = samples.count / 2
        return RGBColor(r: rs[mid], g: gs[mid], b: bs[mid])
    }

    private static func meanAbsoluteDeviation(_ samples: [RGBColor], from center: RGBColor) -> CGFloat {
        guard !samples.isEmpty else { return 0 }
        var sum: CGFloat = 0
        for s in samples {
            sum += (abs(s.r - center.r) + abs(s.g - center.g) + abs(s.b - center.b)) / 3.0
        }
        return sum / CGFloat(samples.count)
    }

    private static func clamp(_ value: Int, _ minVal: Int, _ maxVal: Int) -> Int {
        max(minVal, min(maxVal, value))
    }
}
