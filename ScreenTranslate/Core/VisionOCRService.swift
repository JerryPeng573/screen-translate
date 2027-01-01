import Foundation
import UIKit
import Vision

enum VisionOCRError: LocalizedError {
    case invalidImage
    case noTextFound

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取截图数据"
        case .noTextFound:
            return "未在截图中识别到可翻译的文字"
        }
    }
}

/// 基于 Apple Vision 的本地离线 OCR 识别服务：
/// - 保留原生 Retina 分辨率用于最终渲染
/// - OCR 阶段使用轻量化缩略图提速，坐标无损映射回全分辨率像素空间
struct VisionOCRService {
    /// 将任意方向的 UIImage 归一化为 `.up` 方向且 scale = 1.0 的像素图
    /// 默认保留完整 iPhone Retina 截图分辨率（上限 3200px）
    static func normalizeImage(_ image: UIImage, maxDimension: CGFloat = 3200) -> UIImage {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longestSide = max(pixelWidth, pixelHeight)

        let scaleFactor = longestSide > maxDimension ? (maxDimension / longestSide) : 1.0
        let targetSize = CGSize(
            width: max(1, (pixelWidth * scaleFactor).rounded()),
            height: max(1, (pixelHeight * scaleFactor).rounded())
        )

        if image.imageOrientation == .up,
           image.scale == 1.0,
           scaleFactor == 1.0,
           image.cgImage != nil {
            return image
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    /// 用轻量化分辨率执行 Vision OCR（提速约 30%），再将识别框坐标精确映射回全分辨率原图尺寸
    static func recognizeLines(
        in fullResImage: UIImage,
        ocrMaxDimension: CGFloat = 1600
    ) async throws -> [OCRLine] {
        guard let fullCGImage = fullResImage.cgImage else {
            throw VisionOCRError.invalidImage
        }

        let fullSize = CGSize(width: CGFloat(fullCGImage.width), height: CGFloat(fullCGImage.height))
        let ocrImage = normalizeImage(fullResImage, maxDimension: ocrMaxDimension)
        guard let ocrCGImage = ocrImage.cgImage else {
            throw VisionOCRError.invalidImage
        }

        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            request.recognitionLanguages = [
                "zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR", "fr-FR", "de-DE", "es-ES"
            ]
            request.minimumTextHeight = 0.008

            let handler = VNImageRequestHandler(cgImage: ocrCGImage, orientation: .up, options: [:])
            try handler.perform([request])

            let observations = request.results ?? []
            var lines: [OCRLine] = []
            lines.reserveCapacity(observations.count)

            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }

                let box = obs.boundingBox
                // Vision 归一化坐标直接映射回全分辨率原图（UIKit 左上角原点）
                let pixelRect = CGRect(
                    x: box.origin.x * fullSize.width,
                    y: (1.0 - box.origin.y - box.height) * fullSize.height,
                    width: box.width * fullSize.width,
                    height: box.height * fullSize.height
                ).integral

                guard pixelRect.width >= 6, pixelRect.height >= 8 else { continue }

                lines.append(OCRLine(
                    text: trimmed,
                    rect: pixelRect,
                    confidence: candidate.confidence
                ))
            }

            return lines
        }.value
    }
}
