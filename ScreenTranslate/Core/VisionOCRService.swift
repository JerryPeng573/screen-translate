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

/// 基于 Apple Vision 的本地离线 OCR 识别服务
struct VisionOCRService {
    /// 将任意方向的 UIImage 归一化为 `.up` 方向且 scale = 1.0 的像素图，并限制最大边长以控制后台内存占用
    static func normalizeImage(_ image: UIImage, maxDimension: CGFloat = 2048) -> UIImage {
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

    /// 识别归一化图片中的所有文本行及其像素级边界框
    static func recognizeLines(in normalizedImage: UIImage) async throws -> [OCRLine] {
        guard let cgImage = normalizedImage.cgImage else {
            throw VisionOCRError.invalidImage
        }

        let imageSize = CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))

        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            request.recognitionLanguages = [
                "zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR", "fr-FR", "de-DE", "es-ES"
            ]
            request.minimumTextHeight = 0.008

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            try handler.perform([request])

            let observations = request.results ?? []
            var lines: [OCRLine] = []
            lines.reserveCapacity(observations.count)

            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }

                let box = obs.boundingBox
                // Vision 坐标原点在左下角，转换到 UIKit 左上角像素坐标系
                let pixelRect = CGRect(
                    x: box.origin.x * imageSize.width,
                    y: (1.0 - box.origin.y - box.height) * imageSize.height,
                    width: box.width * imageSize.width,
                    height: box.height * imageSize.height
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
