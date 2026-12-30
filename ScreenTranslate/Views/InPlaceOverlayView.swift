import SwiftUI
import Translation
import UIKit

/// 仿 Circle to Search 的全屏无边框原位翻译交互界面
struct InPlaceOverlayView: View {
    let sourceImage: UIImage
    let initialTargetLanguage: TranslationLanguage
    let onDismiss: () -> Void

    @EnvironmentObject private var settings: AppSettings

    @State private var normalizedImage: UIImage?
    @State private var renderedImage: UIImage?
    @State private var ocrBlocks: [TextParagraphBlock] = []
    @State private var translatedBlocks: [TextParagraphBlock] = []
    @State private var detectedLanguageCode: String?

    @State private var selectedTargetLanguage: TranslationLanguage
    @State private var activeEngine: TranslationEngineType = .appleLocal
    @State private var isProcessing = true
    @State private var statusMessage = "正在识别屏幕文字..."
    @State private var errorMessage: String?

    @State private var isShowingOriginal = false
    @State private var selectedBlock: TextParagraphBlock?
    @State private var copiedToastText: String?

    // 缩放手势状态
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0

    // Apple Translation .translationTask 配置（iOS 18+ 原生支持）
    @State private var appleTranslationConfig: TranslationSession.Configuration?
    @State private var appleTranslationRunID = UUID()

    // 分享弹窗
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

    private var displayedImage: UIImage {
        if isShowingOriginal {
            return normalizedImage ?? sourceImage
        }
        return renderedImage ?? normalizedImage ?? sourceImage
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // 主图片画布（支持缩放、点选段落复制、长按看原图）
            GeometryReader { geo in
                let img = displayedImage
                let fittedFrame = aspectFitFrame(imageSize: img.size, containerSize: geo.size)

                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(zoomScale)
                    .contentShape(Rectangle())
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                zoomScale = min(max(1.0, lastZoomScale * value), 3.5)
                            }
                            .onEnded { _ in
                                lastZoomScale = zoomScale
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            if zoomScale > 1.05 {
                                zoomScale = 1.0
                                lastZoomScale = 1.0
                            } else {
                                zoomScale = 2.0
                                lastZoomScale = 2.0
                            }
                        }
                    }
                    .onTapGesture(count: 1) { location in
                        handleTap(at: location, fittedFrame: fittedFrame, imageSize: img.size)
                    }
            }
            .ignoresSafeArea()

            // 边缘流光动画（识别与翻译期间点亮）
            GlowBorderView(isActive: isProcessing)

            // 顶部轻量控制栏（关闭 + 状态提示）
            VStack {
                topBar
                Spacer()
            }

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

            // 复制成功轻提示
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

            // 底部仿 Circle to Search 悬浮控制胶囊
            VStack {
                Spacer()
                bottomControlBar
                    .padding(.horizontal, 14)
                    .padding(.bottom, 16)
            }
        }
        .statusBarHidden(true)
        .onAppear {
            activeEngine = settings.engineType
            startInitialPipeline()
        }
        .translationTask(appleTranslationConfig) { session in
            await runAppleTranslation(using: session)
        }
        .sheet(isPresented: $isShowingShareSheet) {
            if let img = renderedImage {
                ActivityShareSheet(items: [img])
            }
        }
        .sheet(isPresented: $isShowingSettings) {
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
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.52), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 1))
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
                .background(.black.opacity(0.62), in: Capsule())
            } else if isShowingOriginal {
                Text("原图对比中")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.blue.opacity(0.85), in: Capsule())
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
        }
        .padding(.horizontal, 16)
        .padding(.top, 54)
    }

    private var bottomControlBar: some View {
        HStack(spacing: 8) {
            // 语言指示与切换胶囊（仿 Circle to Search 底部 "Detected -> English"）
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
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                    Text(detectedLanguageDisplayName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "arrow.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    Text(selectedTargetLanguage.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground), in: Capsule())
            }

            // 切换引擎（离线 / AI 精翻）
            Button {
                let next: TranslationEngineType = (activeEngine == .appleLocal) ? .llmAPI : .appleLocal
                activeEngine = next
                triggerTranslationOnly()
            } label: {
                VStack(spacing: 1) {
                    Image(systemName: activeEngine == .llmAPI ? "brain" : "cpu")
                        .font(.system(size: 14, weight: .semibold))
                    Text(activeEngine == .llmAPI ? "AI" : "离线")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(activeEngine == .llmAPI ? .purple : .primary)
                .frame(width: 44, height: 42)
                .background(Color(.secondarySystemBackground), in: Circle())
            }
            .accessibilityLabel("切换翻译引擎")

            // 原图 / 译文切换
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isShowingOriginal.toggle()
                }
            } label: {
                Image(systemName: isShowingOriginal ? "eye.slash.fill" : "eye.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isShowingOriginal ? .white : .primary)
                    .frame(width: 42, height: 42)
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
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(Color.blue, in: Circle())
            }
            .disabled(renderedImage == nil)
            .opacity(renderedImage == nil ? 0.45 : 1.0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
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
                    triggerTranslationOnly()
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
                    showCopiedToast("已复制译文")
                } label: {
                    Label("复制译文", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    UIPasteboard.general.string = "\(block.translatedText ?? "")\n\(block.originalText)"
                    showCopiedToast("已复制双语")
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

    private func startInitialPipeline() {
        isProcessing = true
        errorMessage = nil
        statusMessage = "正在识别屏幕文字..."

        Task {
            let normalized = VisionOCRService.normalizeImage(sourceImage)
            await MainActor.run {
                self.normalizedImage = normalized
            }

            do {
                let rawLines = try await VisionOCRService.recognizeLines(in: normalized)
                var blocks = LayoutClusterEngine.buildParagraphs(
                    from: rawLines,
                    imageSize: normalized.size,
                    filterStatusBar: settings.filterStatusBar
                )
                guard !blocks.isEmpty else {
                    await MainActor.run {
                        self.isProcessing = false
                        self.errorMessage = VisionOCRError.noTextFound.localizedDescription
                    }
                    return
                }

                blocks = BackgroundColorSampler.enrichColorStyles(blocks: blocks, in: normalized)
                let detected = LanguageDetector.detectDominantLanguage(for: blocks)

                await MainActor.run {
                    self.ocrBlocks = blocks
                    self.detectedLanguageCode = detected
                    self.triggerTranslationOnly()
                }
            } catch {
                await MainActor.run {
                    self.isProcessing = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func triggerTranslationOnly() {
        guard !ocrBlocks.isEmpty else {
            startInitialPipeline()
            return
        }

        errorMessage = nil
        isProcessing = true
        selectedBlock = nil

        switch activeEngine {
        case .llmAPI:
            statusMessage = "AI 精翻中..."
            let snapshot = settings.snapshot()
            let blocks = ocrBlocks
            let target = selectedTargetLanguage
            let baseImage = normalizedImage ?? sourceImage

            Task {
                do {
                    let translated = try await LLMTranslationService.translate(
                        blocks: blocks,
                        targetLanguage: target,
                        settings: snapshot
                    )
                    let rendered = InPlaceImageRenderer.render(baseImage: baseImage, blocks: translated)
                    await MainActor.run {
                        self.translatedBlocks = translated
                        self.renderedImage = rendered
                        self.isShowingOriginal = false
                        self.isProcessing = false
                    }
                } catch {
                    await MainActor.run {
                        self.isProcessing = false
                        self.errorMessage = error.localizedDescription
                    }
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

        do {
            let translated = try await AppleTranslationService.translate(
                blocks: blocks,
                targetLanguage: target,
                using: session
            )
            let rendered = InPlaceImageRenderer.render(baseImage: baseImage, blocks: translated)
            await MainActor.run {
                guard self.appleTranslationRunID == currentRunID else { return }
                self.translatedBlocks = translated
                self.renderedImage = rendered
                self.isShowingOriginal = false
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

    // MARK: - Coordinate Hit Testing

    private func aspectFitFrame(imageSize: CGSize, containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        let x = (containerSize.width - width) * 0.5
        let y = (containerSize.height - height) * 0.5
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func handleTap(at point: CGPoint, fittedFrame: CGRect, imageSize: CGSize) {
        guard zoomScale <= 1.05, fittedFrame.width > 0, fittedFrame.height > 0 else { return }
        guard fittedFrame.contains(point) else {
            withAnimation { selectedBlock = nil }
            return
        }

        let pixelX = (point.x - fittedFrame.minX) / fittedFrame.width * imageSize.width
        let pixelY = (point.y - fittedFrame.minY) / fittedFrame.height * imageSize.height
        let pixelPoint = CGPoint(x: pixelX, y: pixelY)

        if let hit = translatedBlocks.first(where: { $0.rect.insetBy(dx: -12, dy: -10).contains(pixelPoint) }) {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                selectedBlock = hit
            }
        } else {
            withAnimation { selectedBlock = nil }
        }
    }

    private func showCopiedToast(_ text: String) {
        withAnimation { copiedToastText = text }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            await MainActor.run {
                withAnimation { copiedToastText = nil }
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
