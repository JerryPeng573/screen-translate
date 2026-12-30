import Foundation
import CoreGraphics
import UIKit

/// 对图片做一次 RGBA 像素采样，自动分析每个文字块周围的背景色、背景复杂度及高对比度文字色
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
            updated.colorStyle = sampleStyle(
                for: block.rect,
                buffer: pixelBuffer,
                width: width,
                height: height,
                bytesPerRow: bytesPerRow
            )
            return updated
        }
    }

    private static func sampleStyle(
        for rect: CGRect,
        buffer: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) -> BlockColorStyle {
        let pad: CGFloat = 3.0
        let minX = max(0, min(width - 1, Int(floor(rect.minX - pad))))
        let maxX = max(0, min(width - 1, Int(ceil(rect.maxX + pad))))
        let minY = max(0, min(height - 1, Int(floor(rect.minY - pad))))
        let maxY = max(0, min(height - 1, Int(ceil(rect.maxY + pad))))

        var reds: [UInt8] = []
        var greens: [UInt8] = []
        var blues: [UInt8] = []

        func appendPixel(x: Int, y: Int) {
            let offset = y * bytesPerRow + x * 4
            guard offset + 2 < buffer.count else { return }
            reds.append(buffer[offset])
            greens.append(buffer[offset + 1])
            blues.append(buffer[offset + 2])
        }

        // 沿段落框外围四条边均匀采样，避开框内文字墨迹
        let stepX = max(1, (maxX - minX) / 24)
        var x = minX
        while x <= maxX {
            appendPixel(x: x, y: minY)
            appendPixel(x: x, y: maxY)
            x += stepX
        }

        let stepY = max(1, (maxY - minY) / 14)
        var y = minY
        while y <= maxY {
            appendPixel(x: minX, y: y)
            appendPixel(x: maxX, y: y)
            y += stepY
        }

        guard !reds.isEmpty else { return .defaultLight }

        let medR = median(reds)
        let medG = median(greens)
        let medB = median(blues)

        // 计算边缘采样点的颜色离散度（平均绝对偏差），区分纯色卡片底 vs 复杂照片底
        var totalDeviation: Double = 0
        for i in 0..<reds.count {
            let dr = abs(Double(reds[i]) - Double(medR))
            let dg = abs(Double(greens[i]) - Double(medG))
            let db = abs(Double(blues[i]) - Double(medB))
            totalDeviation += (dr + dg + db) / 3.0
        }
        let meanDeviation = totalDeviation / Double(reds.count)
        let isComplex = meanDeviation > 24.0

        let r = CGFloat(medR) / 255.0
        let g = CGFloat(medG) / 255.0
        let b = CGFloat(medB) / 255.0

        // 感知亮度 (Rec. 601)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        let isDark = luminance < 0.52

        return BlockColorStyle(
            backgroundRed: r,
            backgroundGreen: g,
            backgroundBlue: b,
            isComplexBackground: isComplex,
            isDarkBackground: isDark
        )
    }

    private static func median(_ values: [UInt8]) -> UInt8 {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}
