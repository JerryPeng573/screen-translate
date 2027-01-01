import SwiftUI
import Translation
import UIKit

/// 仿 Circle to Search 的全屏无边框原位翻译交互界面（升级版）：
/// - 单手友好：未缩放时下滑关闭 + 底部胶囊大拇指区直达关闭键
/// - 长按画布任意处看原图，松手弹回译文（带轻触觉反馈）
/// - 双指缩放（1x–4x）+ 放大后单指自由拖动（边界吸附）+ 缩放态依然支持点选段落复制
/// - 内存结果缓存：切换 Apple 离线 / AI 精翻或目标语言零延迟秒切
/// - AI 精翻支持 SSE 流式分段上屏
struct InPlaceOverlayView: View {
    let sourceImage: UIImage
    let initialTargetLanguage: TranslationLanguage
    let onDismiss: () -> Void

    @EnvironmentObject private var settings: AppSettings

    private struct CacheKey: Hashable {
        let engine: TranslationEngineType
        let language: TranslationLanguage
    }

    private struct CachedTranslation {
        let blocks: [TextParagraphBlock]
        let renderedImage: UIImage
    }

    @State private var normalizedImage: UIImage?
    @State private var renderedImage: UIImage?
    @State private var ocrBlocks: [TextParagraphBlock] = []
    @State private var translatedBlocks: [TextParagraphBlock] = []
    @State private var detectedLanguageCode: String?
    @State private var resultCache: [CacheKey: CachedTranslation] = [:]

    @State private var selectedTargetLanguage: TranslationLanguage
    @State private var activeEngine: TranslationEngineType = .appleLocal
    @State private var isProcessing = true
    @State private var statusMessage = "正在识别屏幕文字..."
    @State private var errorMessage: String?

    // 原图对比状态：支持长按临时查看 + 眼睛按钮锁定查看
    @State private var isHoldingOriginal = false
    @State private var isLockedOriginal = false
    @State private var selectedBlock: TextParagraphBlock?
    @State private var copiedToastText: String?

    // 缩放、拖动与下拉关闭手势状态
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var dismissDragY: CGFloat = 0

    // 并发任务句柄与 Apple Translation 配置
    @State private var activeTranslationTask: Task<Void, Never>?
    @State private var appleTranslationConfig: TranslationSession.Configuration?
    @State private var appleTranslationRunID = UUID()

    // 弹窗
    @State private var isShowingShareSheet = false
    @State private var isShowingSettings = false

    init(
        sourceImage: UIImage,
        initialTargetLanguage: TranslationLanguage,
        onDismiss: @escaping () -> Void
    ) {
        self.sourceImage = sourceImage
        self.initialTargetLanguage = initialTargetLanguage
        self.onDismiss = onDismiss
        _selectedTargetLanguage = State(initialValue: initialTargetLanguage)
    }

    private var isShowingOriginal: Bool {
        isHoldingOriginal || isLockedOriginal
    }

    private var displayedImage: UIImage {
        if isShowingOriginal {
            return normalizedImage ?? sourceImage
        }
        return renderedImage ?? normalizedImage ?? sourceImage
    }

    private var dismissProgress: CGFloat {
        min(1.0, max(0.0, dismissDragY / 220.0))
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(1.0 - dismissProgress * 0.55)
                .ignoresSafeArea()

            // 主画布：支持缩放、单指平移、下拉关闭、长按对比原图、点击段落复制
            GeometryReader { geo in
                let img = displayedImage
                let fittedFrame = aspectFitFrame(imageSize: img.size, containerSize: geo.size)

                ZStack {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(zoomScale)
                        .offset(panOffset)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                .scaleEffect(1.0 - dismissProgress * 0.12)
                .offset(y: dismissDragY)
                .gesture(
                    SpatialTapGesture(count: 2)
                        .exclusively(before: SpatialTapGesture(count: 1))
                        .onEnded { value in
                            switch value {
                            case .first(let doubleTap):
                                handleDoubleTap(at: doubleTap.location, containerSize: geo.size, fittedFrame: fittedFrame)
                            case .second(let singleTap):
                                handleSingleTap(
                                    at: singleTap.location,
                                    containerSize: geo.size,
                                    fittedFrame: fittedFrame,
                                    imageSize: img.size
                                )
                            }
                        }
                )
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.22)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .onChanged { value in
                            switch value {
                            case .second(true, _):
                                if !isHoldingOriginal && dismissDragY == 0 {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.easeInOut(duration: 0.12)) {
                                        isHoldingOriginal = true
                                    }
                                }
                            default:
                                break
                            }
                        }
                        .onEnded { _ in
                            if isHoldingOriginal {
                                withAnimation(.easeInOut(duration: 0.12)) {
                                    isHoldingOriginal = false
                                }
                            }
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            guard !isHoldingOriginal else { return }
                            let nextScale = min(max(1.0, lastZoomScale * value), 4.0)
                            zoomScale = nextScale
                            panOffset = clampedPanOffset(panOffset, scale: nextScale, fittedFrame: fittedFrame, containerSize: geo.size)
                        }
                        .onEnded { _ in
                            lastZoomScale = zoomScale
                            if zoomScale <= 1.02 {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    zoomScale = 1.0
                                    lastZoomScale = 1.0
                                    panOffset = .zero
                                    lastPanOffset = .zero
                                }
                            } else {
                                lastPanOffset = panOffset
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            guard !isHoldingOriginal else { return }
                            if zoomScale > 1.02 {
                                let proposed = CGSize(
                                    width: lastPanOffset.width + value.translation.width,
                                    height: lastPanOffset.height + value.translation.height
                                )
                                panOffset = clampedPanOffset(proposed, scale: zoomScale, fittedFrame: fittedFrame, containerSize: geo.size)
                            } else {
                                // 未缩放状态：明显向下拖拽时触发单手下拉关闭
                                let dy = value.translation.height
                                let dx = abs(value.translation.width)
                                if dy > 0 && (dismissDragY > 0 || dy > dx * 1.15) {
                                    dismissDragY = dy
                                }
                            }
                        }
                        .onEnded { value in
                            if zoomScale > 1.02 {
                                lastPanOffset = panOffset
                            } else if dismissDragY > 0 {
                                let shouldDismiss = dismissDragY > 105 || value.predictedEndTranslation.height > 180
                                if shouldDismiss {
                                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                                    cleanupAndDismiss()
                                } else {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                        dismissDragY = 0
                                    }
                                }
                            }
                        }
                )
            }
            .ignoresSafeArea()

            // 边缘流光动画（识别与翻译期间点亮）
            GlowBorderView(isActive: isProcessing)
                .opacity(1.0 - dismissProgress)

            // 顶部轻量状态栏（进度/原图提示 + 设置入口）
            VStack {
                topBar
                Spacer()
            }
            .opacity(1.0 - dismissProgress)

            // 中央错误提示卡片
            if let errorMessage {
                errorOverlayCard(errorMessage)
            }

            // 段落详情 / 复制浮层
            if let block = selectedBlock {
                VStack {
                    Spacer()
                    paragraphInspectorCard(block)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 96)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            // 轻提示气泡
            if let toast = copiedToastText {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.78), in: Capsule())
                        .padding(.bottom, 100)
                        .transition(.opacity)
                }
            }

            // 底部仿 Circle to Search 悬浮控制胶囊（所有常用操作集中在大拇指热区）
            VStack {
                Spacer()
                bottomControlBar
                    .padding(.horizontal, 12)
                    .padding(.bottom, 16)
            }
            .opacity(1.0 - dismissProgress)
        }
        .statusBarHidden(true)
        .onAppear {
            activeEngine = settings.engineType
            startInitialPipeline()
        }
        .onDisappear {
            activeTranslationTask?.cancel()
        }
        .translationTask(appleTranslationConfig) { session in
            await runAppleTranslation(using: session)
        }
        .sheet(isPresented: $isShowingShareSheet) {
            if let img = renderedImage {
                ActivityShareSheet(items: [img])
            }
        }
        .sheet(isPresented: $isShowingSettings, onDismiss: {
            // 用户可能修改了模型/提示词，清除 AI 缓存确保下次切换生效
            resultCache = resultCache.filter { $0.key.engine != .llmAPI }
        }) {
            NavigationStack {
                SettingsView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") {
                                isShowingSettings = false
                            }
                        }
                    }
            }
            .environmentObject(settings)
        }
    }

    // MARK: - Subviews

    private var topBar: some View {
        HStack {
            // 顶部左侧仅在放大态显示「1x 还原」快捷胶囊
            if zoomScale > 1.05 {
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        zoomScale = 1.0
                        lastZoomScale = 1.0
                        panOffset = .zero
                        lastPanOffset = .zero
                    }
                } label: {
                    Text(String(format: "%.1fx 还原", zoomScale))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.black.opacity(0.56), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
                }
            } else {
                Color.clear.frame(width: 38, height: 38)
            }

            Spacer()

            if isProcessing {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.8)
                    Text(statusMessage)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.64), in: Capsule())
            } else if isShowingOriginal {
                Text(isHoldingOriginal ? "松手返回译文" : "原图对比中")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.blue.opacity(0.86), in: Capsule())
            }

            Spacer()

            Button {
                isShowingSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.52), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 1))
            }
            .accessibilityLabel("打开设置")
        }
        .padding(.horizontal, 16)
        .padding(.top, 54)
    }

    private var bottomControlBar: some View {
        HStack(spacing: 7) {
            // 语言指示与切换胶囊
            Menu {
                ForEach(TranslationLanguage.allCases) { lang in
                    Button {
                        if selectedTargetLanguage != lang {
                            selectedTargetLanguage = lang
                            triggerTranslationOnly()
                        }
                    } label: {
                        if lang == selectedTargetLanguage {
                            Label(lang.displayName, systemImage: "checkmark")
                        } else {
                            Text(lang.displayName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                    Text(detectedLanguageDisplayName)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "arrow.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    Text(selectedTargetLanguage.shortLabel)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground), in: Capsule())
            }

            // 切换引擎（离线 / AI 精翻），命中缓存可零延迟秒切
            Button {
                let next: TranslationEngineType = (activeEngine == .appleLocal) ? .llmAPI : .appleLocal
                activeEngine = next
                triggerTranslationOnly()
            } label: {
                VStack(spacing: 1) {
                    Image(systemName: activeEngine == .llmAPI ? "brain" : "cpu")
                        .font(.system(size: 13, weight: .semibold))
                    Text(activeEngine == .llmAPI ? "AI" : "离线")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(activeEngine == .llmAPI ? .purple : .primary)
                .frame(width: 42, height: 40)
                .background(Color(.secondarySystemBackground), in: Circle())
            }
            .accessibilityLabel("切换翻译引擎")

            // 原图 / 译文切换（轻点锁定，长按画面任意处也可即时看原图）
            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isLockedOriginal.toggle()
                }
            } label: {
                Image(systemName: isShowingOriginal ? "eye.slash.fill" : "eye.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isShowingOriginal ? .white : .primary)
                    .frame(width: 40, height: 40)
                    .background(
                        isShowingOriginal ? Color.blue : Color(.secondarySystemBackground),
                        in: Circle()
                    )
            }
            .accessibilityLabel("切换原图与译文")

            // 分享 / 保存译图
            Button {
                isShowingShareSheet = true
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .background(Color(.secondarySystemBackground), in: Circle())
            }
            .disabled(renderedImage == nil)
            .opacity(renderedImage == nil ? 0.45 : 1.0)
            .accessibilityLabel("保存或分享译图")

            // 大拇指热区关闭键（告别伸手够左上角）
            Button(action: cleanupAndDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.blue, in: Circle())
            }
            .accessibilityLabel("关闭原位翻译")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.30), radius: 14, y: 6)
    }

    private func errorOverlayCard(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)

            HStack(spacing: 10) {
                Button("重试") {
                    triggerTranslationOnly(ignoreCache: true)
                }
                .buttonStyle(.borderedProminent)

                if activeEngine == .llmAPI {
                    Button("改用 Apple 离线") {
                        activeEngine = .appleLocal
                        triggerTranslationOnly()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("配置大模型 API") {
                        isShowingSettings = true
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 28)
    }

    private func paragraphInspectorCard(_ block: TextParagraphBlock) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("段落对照")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    withAnimation { selectedBlock = nil }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }

            if let translated = block.translatedText {
                Text(translated)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }

            Text(block.originalText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = block.translatedText ?? block.originalText
                    showToast("已复制译文")
                } label: {
                    Label("复制译文", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    UIPasteboard.general.string = "\(block.translatedText ?? "")\n\(block.originalText)"
                    showToast("已复制双语")
                } label: {
                    Label("复制双语", systemImage: "doc.on.doc.fill")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
    }

    private var detectedLanguageDisplayName: String {
        guard let code = detectedLanguageCode else { return "自动" }
        if code.hasPrefix("zh-Hans") || code == "zh" { return "中文" }
        if code.hasPrefix("zh-Hant") { return "繁中" }
        if code.hasPrefix("en") { return "EN" }
        if code.hasPrefix("ja") { return "日文" }
        if code.hasPrefix("ko") { return "韩文" }
        return code.uppercased()
    }

    // MARK: - Pipeline

    private func cleanupAndDismiss() {
        activeTranslationTask?.cancel()
        onDismiss()
    }

    @MainActor
    private func startInitialPipeline() {
        activeTranslationTask?.cancel()
        isProcessing = true
        errorMessage = nil
        statusMessage = "正在识别屏幕文字..."
        let rawImage = sourceImage
        let shouldFilterStatusBar = settings.filterStatusBar

        activeTranslationTask = Task {
            // 1. 后台保留 Retina 全分辨率底图用于最终锐利渲染
            let fullRes = await Task.detached(priority: .userInitiated) {
                VisionOCRService.normalizeImage(rawImage)
            }.value
            if Task.isCancelled { return }
            self.normalizedImage = fullRes

            do {
                // 2. 用轻量化缩略图快速执行 OCR，坐标映射回全分辨率像素空间
                let rawLines = try await VisionOCRService.recognizeLines(in: fullRes)
                try Task.checkCancellation()

                let blocks = LayoutClusterEngine.buildParagraphs(
                    from: rawLines,
                    imageSize: fullRes.size,
                    filterStatusBar: shouldFilterStatusBar
                )
                guard !blocks.isEmpty else {
                    self.isProcessing = false
                    self.errorMessage = VisionOCRError.noTextFound.localizedDescription
                    return
                }

                // 3. 后台线程采样渐变背景色、原文字配色及行首图标位置
                let sampledBlocks = await Task.detached(priority: .userInitiated) {
                    BackgroundColorSampler.enrichColorStyles(blocks: blocks, in: fullRes)
                }.value
                try Task.checkCancellation()

                let detected = LanguageDetector.detectDominantLanguage(for: sampledBlocks)

                self.ocrBlocks = sampledBlocks
                self.detectedLanguageCode = detected
                self.triggerTranslationOnly()
            } catch is CancellationError {
                return
            } catch {
                self.isProcessing = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func triggerTranslationOnly(ignoreCache: Bool = false) {
        guard !ocrBlocks.isEmpty else {
            startInitialPipeline()
            return
        }

        activeTranslationTask?.cancel()
        errorMessage = nil
        selectedBlock = nil

        let cacheKey = CacheKey(engine: activeEngine, language: selectedTargetLanguage)
        if !ignoreCache, let cached = resultCache[cacheKey] {
            translatedBlocks = cached.blocks
            renderedImage = cached.renderedImage
            isLockedOriginal = false
            isProcessing = false
            showToast("已切换至\(activeEngine.shortName)缓存")
            return
        }

        isProcessing = true

        switch activeEngine {
        case .llmAPI:
            let totalCount = ocrBlocks.count
            statusMessage = "AI 精翻中 0/\(totalCount)..."
            let snapshot = settings.snapshot()
            let blocks = ocrBlocks
            let target = selectedTargetLanguage
            let baseImage = normalizedImage ?? sourceImage

            activeTranslationTask = Task {
                var lastRenderTime = Date.distantPast

                do {
                    var finalBlocks = blocks
                    let stream = LLMTranslationService.translateStream(
                        blocks: blocks,
                        targetLanguage: target,
                        settings: snapshot
                    )

                    for try await update in stream {
                        try Task.checkCancellation()
                        finalBlocks = update.blocks

                        if update.isFinal {
                            let finalRendered = await Task.detached(priority: .userInitiated) {
                                InPlaceImageRenderer.render(baseImage: baseImage, blocks: update.blocks)
                            }.value
                            try Task.checkCancellation()

                            self.translatedBlocks = update.blocks
                            self.renderedImage = finalRendered
                            self.resultCache[cacheKey] = CachedTranslation(blocks: update.blocks, renderedImage: finalRendered)
                            self.isLockedOriginal = false
                            self.isProcessing = false
                        } else {
                            self.statusMessage = "AI 精翻中 \(update.completedCount)/\(totalCount)..."
                            let now = Date()
                            // 首段立刻上屏保证响应感，后续流式预览按 0.28s 节流显著降低瞬时 CPU/内存峰值
                            if update.completedCount == 1 || now.timeIntervalSince(lastRenderTime) >= 0.28 {
                                lastRenderTime = now
                                let snapshotBlocks = update.blocks
                                let partialImage = await Task.detached(priority: .userInitiated) {
                                    InPlaceImageRenderer.render(baseImage: baseImage, blocks: snapshotBlocks)
                                }.value
                                try Task.checkCancellation()

                                self.translatedBlocks = snapshotBlocks
                                self.renderedImage = partialImage
                                self.isLockedOriginal = false
                            }
                        }
                    }

                    if self.isProcessing {
                        let fallbackRendered = await Task.detached(priority: .userInitiated) {
                            InPlaceImageRenderer.render(baseImage: baseImage, blocks: finalBlocks)
                        }.value
                        self.translatedBlocks = finalBlocks
                        self.renderedImage = fallbackRendered
                        self.resultCache[cacheKey] = CachedTranslation(blocks: finalBlocks, renderedImage: fallbackRendered)
                        self.isLockedOriginal = false
                        self.isProcessing = false
                    }
                } catch is CancellationError {
                    return
                } catch {
                    self.isProcessing = false
                    self.errorMessage = error.localizedDescription
                }
            }

        case .appleLocal:
            statusMessage = "Apple 本地翻译中..."
            appleTranslationRunID = UUID()
            let nextConfig = AppleTranslationService.makeConfiguration(
                detectedSourceCode: detectedLanguageCode,
                targetLanguage: selectedTargetLanguage
            )

            if appleTranslationConfig == nil {
                appleTranslationConfig = nextConfig
            } else if appleTranslationConfig?.source == nextConfig.source &&
                      appleTranslationConfig?.target == nextConfig.target {
                appleTranslationConfig?.invalidate()
            } else {
                appleTranslationConfig = nextConfig
            }
        }
    }

    private func runAppleTranslation(using session: TranslationSession) async {
        guard activeEngine == .appleLocal, !ocrBlocks.isEmpty else { return }
        let currentRunID = appleTranslationRunID
        let blocks = ocrBlocks
        let target = selectedTargetLanguage
        let baseImage = normalizedImage ?? sourceImage
        let cacheKey = CacheKey(engine: .appleLocal, language: target)

        do {
            let translated = try await AppleTranslationService.translate(
                blocks: blocks,
                targetLanguage: target,
                using: session
            )
            let rendered = await Task.detached(priority: .userInitiated) {
                InPlaceImageRenderer.render(baseImage: baseImage, blocks: translated)
            }.value
            await MainActor.run {
                guard self.appleTranslationRunID == currentRunID else { return }
                self.translatedBlocks = translated
                self.renderedImage = rendered
                self.resultCache[cacheKey] = CachedTranslation(blocks: translated, renderedImage: rendered)
                self.isLockedOriginal = false
                self.isProcessing = false
                self.errorMessage = nil
            }
        } catch {
            await MainActor.run {
                guard self.appleTranslationRunID == currentRunID else { return }
                self.isProcessing = false
                self.errorMessage = "Apple 本地翻译失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Zoom / Pan / Hit-Testing Helpers

    private func aspectFitFrame(imageSize: CGSize, containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        let x = (containerSize.width - width) * 0.5
        let y = (containerSize.height - height) * 0.5
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func clampedPanOffset(
        _ proposed: CGSize,
        scale: CGFloat,
        fittedFrame: CGRect,
        containerSize: CGSize
    ) -> CGSize {
        let maxX = max(0, (fittedFrame.width * scale - containerSize.width) * 0.5)
        let maxY = max(0, (fittedFrame.height * scale - containerSize.height) * 0.5)
        return CGSize(
            width: min(maxX, max(-maxX, proposed.width)),
            height: min(maxY, max(-maxY, proposed.height))
        )
    }

    private func handleDoubleTap(at location: CGPoint, containerSize: CGSize, fittedFrame: CGRect) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            if zoomScale > 1.05 {
                zoomScale = 1.0
                lastZoomScale = 1.0
                panOffset = .zero
                lastPanOffset = .zero
            } else {
                let targetScale: CGFloat = 2.2
                // 以双击点为中心平滑放大
                let center = CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.5)
                let desiredOffset = CGSize(
                    width: (center.x - location.x) * (targetScale - 1.0),
                    height: (center.y - location.y) * (targetScale - 1.0)
                )
                zoomScale = targetScale
                lastZoomScale = targetScale
                panOffset = clampedPanOffset(desiredOffset, scale: targetScale, fittedFrame: fittedFrame, containerSize: containerSize)
                lastPanOffset = panOffset
            }
        }
    }

    private func handleSingleTap(
        at location: CGPoint,
        containerSize: CGSize,
        fittedFrame: CGRect,
        imageSize: CGSize
    ) {
        guard fittedFrame.width > 0, fittedFrame.height > 0 else { return }

        // 逆变换缩放与平移，确保放大后依然能精准点击任意段落复制
        let center = CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.5)
        let unpanned = CGPoint(x: location.x - panOffset.width, y: location.y - panOffset.height)
        let unzoomed = CGPoint(
            x: center.x + (unpanned.x - center.x) / max(0.1, zoomScale),
            y: center.y + (unpanned.y - center.y) / max(0.1, zoomScale)
        )

        guard fittedFrame.contains(unzoomed) else {
            withAnimation { selectedBlock = nil }
            return
        }

        let pixelX = (unzoomed.x - fittedFrame.minX) / fittedFrame.width * imageSize.width
        let pixelY = (unzoomed.y - fittedFrame.minY) / fittedFrame.height * imageSize.height
        let pixelPoint = CGPoint(x: pixelX, y: pixelY)

        if let hit = translatedBlocks.first(where: { $0.rect.insetBy(dx: -16, dy: -12).contains(pixelPoint) }) {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                selectedBlock = hit
            }
        } else {
            withAnimation { selectedBlock = nil }
        }
    }

    private func showToast(_ text: String) {
        withAnimation { copiedToastText = text }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            await MainActor.run {
                if self.copiedToastText == text {
                    withAnimation { self.copiedToastText = nil }
                }
            }
        }
    }
}

/// 系统原生分享/保存 Sheet 包装
private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
