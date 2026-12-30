import Foundation
import CoreGraphics

/// 将 Vision 识别出的零散文本行聚合成自然段落，同时过滤状态栏与纯数字计数等噪声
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

        // 4. 组装段落块
        var blocks: [TextParagraphBlock] = groups.compactMap { group in
            guard !group.isEmpty else { return nil }
            let ordered = group.sorted { $0.rect.minY < $1.rect.minY }
            let unionRect = ordered.dropFirst().reduce(ordered[0].rect) { $0.union($1.rect) }
            let avgHeight = ordered.map(\.rect.height).reduce(0, +) / CGFloat(ordered.count)
            let mergedText = joinLinesIntelligently(ordered.map(\.text))

            guard shouldTranslate(text: mergedText) else { return nil }

            return TextParagraphBlock(
                originalText: mergedText,
                rect: unionRect,
                averageLineHeight: avgHeight,
                lineCount: ordered.count
            )
        }

        // 5. 按从上到下排序并计算每个段落向下可安全扩展的高度（防止中译英变长后遮挡下一段）
        blocks.sort { $0.rect.minY < $1.rect.minY }

        for i in blocks.indices {
            let current = blocks[i]
            var nearestNextMinY = imageSize.height - 16.0

            for j in (i + 1)..<blocks.count {
                let candidate = blocks[j]
                // 仅考虑水平方向有投影重叠的下方段落
                let horizOverlap = min(current.rect.maxX, candidate.rect.maxX) - max(current.rect.minX, candidate.rect.minX)
                if horizOverlap > -current.averageLineHeight * 0.5 && candidate.rect.minY > current.rect.maxY - 4 {
                    nearestNextMinY = min(nearestNextMinY, candidate.rect.minY - 6.0)
                    break
                }
            }

            let safeMaxHeight = max(current.rect.height, nearestNextMinY - current.rect.minY)
            let idealAllowance = current.rect.height * 1.35 + current.averageLineHeight * 0.6
            blocks[i].maxExpandableHeight = min(safeMaxHeight, idealAllowance)
        }

        return blocks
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
        // 如果该行明显是新列表项（如 "1.", "2.", "•", "📌"），单独成段保持版式清晰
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
        // 字号差异较大（如标题与正文）不合并
        guard minH / maxH >= 0.72 else { return false }

        // 行距检查
        let verticalGap = next.rect.minY - prev.rect.maxY
        guard verticalGap >= -minH * 0.35 && verticalGap <= maxH * 1.25 else { return false }

        // 水平对齐 / 投影重叠检查（避免将左右两栏卡片错误合并）
        let leftDiff = abs(next.rect.minX - prev.rect.minX)
        let horizOverlap = min(prev.rect.maxX, next.rect.maxX) - max(prev.rect.minX, next.rect.minX)
        let minW = min(prev.rect.width, next.rect.width)

        let leftAligned = leftDiff <= maxH * 2.4 && horizOverlap > 0
        let strongOverlap = minW > 0 && (horizOverlap / minW) >= 0.45 && leftDiff <= maxH * 5.0

        return leftAligned || strongOverlap
    }

    private static func startsNewListItem(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return false }

        // 匹配 "1. ", "2、", "3)", "(1)", "•", "·", "-", "①" 等列表开头
        let pattern = #"^(\d{1,2}[\.\、\)\:]|\(\d{1,2}\)|[•·▪▫▸►\-—]|[①-⑩])\s*"#
        if trimmed.range(of: pattern, options: .regularExpression) != nil {
            return true
        }
        return false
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
        // 如果拼接处都是 CJK 汉字/假名，则无需插入空格；拉丁字母/数字之间插空格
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

        // 过滤纯数字、时间、点赞数、纯符号（例如 "18:04", "35", "1.2w", "$50" 等独立小徽标）
        let letters = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        if letters.isEmpty {
            return false
        }
        // 单个拉丁字母噪声（如被误识的图标 "X"、"O"）忽略；单个汉字（如"赞"、"评"）保留仅当有意义
        if trimmed.count == 1, let scalar = trimmed.unicodeScalars.first, scalar.isASCII {
            return false
        }
        return true
    }
}
