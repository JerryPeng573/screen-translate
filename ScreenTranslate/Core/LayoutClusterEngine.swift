import Foundation
import CoreGraphics

/// 将 Vision 识别出的零散文本行聚合成自然段落，同时检测对齐方式、过滤噪声并计算四向安全边界
struct LayoutClusterEngine {
    static func buildParagraphs(
        from rawLines: [OCRLine],
        imageSize: CGSize,
        filterStatusBar: Bool
    ) -> [TextParagraphBlock] {
        // 1. 过滤系统状态栏、底部手势条及无需翻译的纯符号/纯数字
        let filtered = rawLines.filter { line in
            if filterStatusBar && line.rect.maxY < imageSize.height * 0.052 {
                return false
            }
            if line.rect.minY > imageSize.height * 0.975 {
                return false
            }
            return shouldTranslate(text: line.text)
        }

        guard !filtered.isEmpty else { return [] }

        // 2. 合并同一视觉行上的碎片（例如被 emoji 或空格拆开的左右半行）
        let horizontalLines = mergeSameVisualLines(filtered)

        // 3. 将垂直相邻且排版一致的行聚合成自然段
        let sorted = horizontalLines.sorted { lhs, rhs in
            if abs(lhs.rect.minY - rhs.rect.minY) > min(lhs.rect.height, rhs.rect.height) * 0.45 {
                return lhs.rect.minY < rhs.rect.minY
            }
            return lhs.rect.minX < rhs.rect.minX
        }

        var groups: [[OCRLine]] = []
        for line in sorted {
            if let matchIndex = findMatchingParagraphIndex(for: line, in: groups) {
                groups[matchIndex].append(line)
            } else {
                groups.append([line])
            }
        }

        // 4. 组装段落块并推断水平对齐方式
        var blocks: [TextParagraphBlock] = groups.compactMap { group in
            guard !group.isEmpty else { return nil }
            let ordered = group.sorted { $0.rect.minY < $1.rect.minY }
            let unionRect = ordered.dropFirst().reduce(ordered[0].rect) { $0.union($1.rect) }
            let avgHeight = ordered.map(\.rect.height).reduce(0, +) / CGFloat(ordered.count)
            let mergedText = joinLinesIntelligently(ordered.map(\.text))

            guard shouldTranslate(text: mergedText) else { return nil }

            let alignment = inferAlignment(
                lines: ordered,
                unionRect: unionRect,
                averageHeight: avgHeight,
                canvasWidth: imageSize.width
            )

            return TextParagraphBlock(
                originalText: mergedText,
                rect: unionRect,
                averageLineHeight: avgHeight,
                lineCount: ordered.count,
                alignment: alignment
            )
        }

        // 5. 按从上到下排序，计算纵向安全扩展高度 & 左右防碰撞安全边界
        blocks.sort { $0.rect.minY < $1.rect.minY }

        for i in blocks.indices {
            let current = blocks[i]
            var nearestNextMinY = imageSize.height - 16.0
            var leftLimit: CGFloat = 10.0
            var rightLimit: CGFloat = imageSize.width - 10.0

            for j in blocks.indices where j != i {
                let other = blocks[j]

                // 纵向防遮挡：下方且水平投影重叠的最近块
                if j > i {
                    let horizOverlap = min(current.rect.maxX, other.rect.maxX) - max(current.rect.minX, other.rect.minX)
                    if horizOverlap > -current.averageLineHeight * 0.5 && other.rect.minY > current.rect.maxY - 4 {
                        nearestNextMinY = min(nearestNextMinY, other.rect.minY - 6.0)
                    }
                }

                // 横向防碰撞：同一水平带上的左右邻居块（如导航栏按钮、两栏卡片）
                let vertOverlap = min(current.rect.maxY, other.rect.maxY) - max(current.rect.minY, other.rect.minY)
                if vertOverlap > min(current.rect.height, other.rect.height) * 0.25 {
                    if other.rect.maxX <= current.rect.minX + 4 {
                        leftLimit = max(leftLimit, other.rect.maxX + 6.0)
                    } else if other.rect.minX >= current.rect.maxX - 4 {
                        rightLimit = min(rightLimit, other.rect.minX - 6.0)
                    }
                }
            }

            let safeMaxHeight = max(current.rect.height, nearestNextMinY - current.rect.minY)
            let idealAllowance = current.rect.height * 1.38 + current.averageLineHeight * 0.65
            blocks[i].maxExpandableHeight = min(safeMaxHeight, idealAllowance)
            blocks[i].leftSafeBound = min(current.rect.minX, leftLimit)
            blocks[i].rightSafeBound = max(current.rect.maxX, rightLimit)
        }

        return blocks
    }

    // MARK: - 对齐方式识别

    private static func inferAlignment(
        lines: [OCRLine],
        unionRect: CGRect,
        averageHeight: CGFloat,
        canvasWidth: CGFloat
    ) -> TextBlockAlignment {
        // 多行段落：比较各行左边界、中心线、右边界的离散度
        if lines.count >= 2 {
            let minXs = lines.map(\.rect.minX)
            let midXs = lines.map(\.rect.midX)
            let maxXs = lines.map(\.rect.maxX)

            let leftSpread = (minXs.max() ?? 0) - (minXs.min() ?? 0)
            let centerSpread = (midXs.max() ?? 0) - (midXs.min() ?? 0)
            let rightSpread = (maxXs.max() ?? 0) - (maxXs.min() ?? 0)

            if centerSpread <= averageHeight * 0.65 && leftSpread > averageHeight * 0.85 {
                return .center
            }
            if rightSpread <= averageHeight * 0.55 && leftSpread > averageHeight * 1.2 {
                return .right
            }
            return .left
        }

        // 单行块（居中标题、顶部栏标题、独立按钮标签）
        let distToCenter = abs(unionRect.midX - canvasWidth * 0.5)
        let isNarrowEnough = unionRect.width < canvasWidth * 0.72
        let hasSymmetricMargins = abs(unionRect.minX - (canvasWidth - unionRect.maxX)) < canvasWidth * 0.08
        if isNarrowEnough && (distToCenter < canvasWidth * 0.05 || hasSymmetricMargins) {
            return .center
        }

        return .left
    }

    // MARK: - 内部聚类辅助

    private static func mergeSameVisualLines(_ lines: [OCRLine]) -> [OCRLine] {
        let sorted = lines.sorted { lhs, rhs in
            if abs(lhs.rect.midY - rhs.rect.midY) > min(lhs.rect.height, rhs.rect.height) * 0.5 {
                return lhs.rect.midY < rhs.rect.midY
            }
            return lhs.rect.minX < rhs.rect.minX
        }

        var merged: [OCRLine] = []
        for line in sorted {
            if let last = merged.last, canMergeHorizontally(last, line) {
                let union = last.rect.union(line.rect)
                let separator = needsSpaceBetween(last.text, line.text) ? " " : ""
                let combined = OCRLine(
                    text: last.text + separator + line.text,
                    rect: union,
                    confidence: min(last.confidence, line.confidence)
                )
                merged[merged.count - 1] = combined
            } else {
                merged.append(line)
            }
        }
        return merged
    }

    private static func canMergeHorizontally(_ left: OCRLine, _ right: OCRLine) -> Bool {
        let minH = min(left.rect.height, right.rect.height)
        let maxH = max(left.rect.height, right.rect.height)
        guard minH / maxH >= 0.62 else { return false }

        let verticalOverlap = min(left.rect.maxY, right.rect.maxY) - max(left.rect.minY, right.rect.minY)
        guard verticalOverlap >= minH * 0.50 else { return false }

        let horizontalGap = right.rect.minX - left.rect.maxX
        return horizontalGap >= -minH * 0.5 && horizontalGap <= maxH * 1.9
    }

    private static func findMatchingParagraphIndex(for line: OCRLine, in groups: [[OCRLine]]) -> Int? {
        if startsNewListItem(line.text) {
            return nil
        }

        var bestIndex: Int?
        var smallestGap = CGFloat.greatestFiniteMagnitude

        for (idx, group) in groups.enumerated() {
            guard let prev = group.last else { continue }
            guard canMergeVertically(prev: prev, next: line) else { continue }

            let gap = abs(line.rect.minY - prev.rect.maxY)
            if gap < smallestGap {
                smallestGap = gap
                bestIndex = idx
            }
        }

        return bestIndex
    }

    private static func canMergeVertically(prev: OCRLine, next: OCRLine) -> Bool {
        let minH = min(prev.rect.height, next.rect.height)
        let maxH = max(prev.rect.height, next.rect.height)
        guard minH / maxH >= 0.72 else { return false }

        let verticalGap = next.rect.minY - prev.rect.maxY
        guard verticalGap >= -minH * 0.35 && verticalGap <= maxH * 1.25 else { return false }

        let leftDiff = abs(next.rect.minX - prev.rect.minX)
        let centerDiff = abs(next.rect.midX - prev.rect.midX)
        let horizOverlap = min(prev.rect.maxX, next.rect.maxX) - max(prev.rect.minX, next.rect.minX)
        let minW = min(prev.rect.width, next.rect.width)

        let leftAligned = leftDiff <= maxH * 2.4 && horizOverlap > 0
        let centerAligned = centerDiff <= maxH * 1.5 && horizOverlap > 0
        let strongOverlap = minW > 0 && (horizOverlap / minW) >= 0.45 && leftDiff <= maxH * 5.0

        return leftAligned || centerAligned || strongOverlap
    }

    private static func startsNewListItem(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return false }

        let pattern = #"^(\d{1,2}[\.\、\)\:]|\(\d{1,2}\)|[•·▪▫▸►\-—]|[①-⑩])\s*"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    private static func joinLinesIntelligently(_ lines: [String]) -> String {
        guard var result = lines.first else { return "" }
        for line in lines.dropFirst() {
            if needsSpaceBetween(result, line) {
                result += " " + line
            } else {
                result += line
            }
        }
        return result
    }

    private static func needsSpaceBetween(_ first: String, _ second: String) -> Bool {
        guard let lastScalar = first.unicodeScalars.last,
              let firstScalar = second.unicodeScalars.first else {
            return false
        }
        if isCJK(lastScalar) && isCJK(firstScalar) {
            return false
        }
        if lastScalar == "-" {
            return false
        }
        return true
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF:
            return true
        default:
            return false
        }
    }

    private static func shouldTranslate(text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let letters = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        if letters.isEmpty {
            return false
        }
        if trimmed.count == 1, let scalar = trimmed.unicodeScalars.first, scalar.isASCII {
            return false
        }
        return true
    }
}
