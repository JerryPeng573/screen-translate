import SwiftUI
import Translation

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings

    @State private var isTestingAPI = false
    @State private var apiTestResult: String?
    @State private var apiTestSucceeded = false

    @State private var languagePackStatusText: String = "点击下方按钮检查或预下载"
    @State private var preDownloadConfig: TranslationSession.Configuration?

    var body: some View {
        Form {
            Section {
                Picker("翻译引擎", selection: $settings.engineType) {
                    ForEach(TranslationEngineType.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }
                .pickerStyle(.inline)

                Picker("默认目标语言", selection: $settings.targetLanguage) {
                    ForEach(TranslationLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
            } header: {
                Text("核心引擎")
            } footer: {
                Text("Apple 本地翻译完全免费且离线可用；大模型 API 擅长理解小红书/社交平台口语、网络热词，并可在 iOS 18 上实现「不跳 App 极速弹窗预览」。")
            }

            Section {
                HStack(spacing: 8) {
                    ForEach([LLMProviderPreset.gemini, .openAI, .deepSeek]) { preset in
                        Button(preset.rawValue.components(separatedBy: " ").first ?? preset.rawValue) {
                            settings.applyPreset(preset)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("API 地址 (OpenAI Chat Completions 兼容)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("https://.../v1/chat/completions", text: $settings.llmBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.footnote)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("API Key")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    SecureField("填入你的 API Key", text: $settings.llmAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("模型名称 (Model)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("gemini-2.5-flash / gpt-4o-mini", text: $settings.llmModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("自定义翻译提示词（可选）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("例如：保持地道美式口语，保留价格单位", text: $settings.llmCustomPrompt)
                        .font(.footnote)
                }

                Button {
                    runAPITest()
                } label: {
                    HStack {
                        if isTestingAPI {
                            ProgressView()
                                .padding(.trailing, 4)
                        }
                        Text(isTestingAPI ? "正在测试连接..." : "测试 API 连通性")
                    }
                }
                .disabled(isTestingAPI)

                if let result = apiTestResult {
                    Text(result)
                        .font(.caption)
                        .foregroundStyle(apiTestSucceeded ? .green : .red)
                }
            } header: {
                Text("大模型 API 配置")
            }

            Section {
                HStack {
                    Text("中 → \(settings.targetLanguage.displayName) 语言包")
                    Spacer()
                    Text(languagePackStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button("检查并下载 Apple 离线语言包") {
                    triggerLanguagePackDownload()
                }
            } header: {
                Text("Apple 本地离线语言包")
            } footer: {
                Text("首次使用 Apple 离线翻译或 iOS 26 后台极速模式前，请确保对应语言包已下载到本地。")
            }

            Section {
                Toggle("自动忽略顶部状态栏（时间/电量）", isOn: $settings.filterStatusBar)
                Toggle("后台极速模式自动回退大模型", isOn: $settings.autoFallbackToLLMInBackground)
            } header: {
                Text("识别与排版")
            } footer: {
                Text("开启回退后：在 iOS 18–25 使用「不跳 App 极速预览」快捷指令时，即便默认选了 Apple 离线，也会自动改用已配置的大模型 API 完成后台出图。")
            }
        }
        .navigationTitle("翻译设置")
        .task(id: settings.targetLanguage) {
            await refreshLanguagePackStatus()
        }
        .translationTask(preDownloadConfig) { session in
            do {
                try await session.prepareTranslation()
                await refreshLanguagePackStatus()
            } catch {
                await MainActor.run {
                    languagePackStatusText = "下载未完成"
                }
            }
        }
    }

    private func runAPITest() {
        isTestingAPI = true
        apiTestResult = nil
        let snapshot = settings.snapshot()

        Task {
            let start = Date()
            do {
                let sample = try await LLMTranslationService.testConnection(settings: snapshot)
                let elapsed = String(format: "%.2fs", Date().timeIntervalSince(start))
                await MainActor.run {
                    isTestingAPI = false
                    apiTestSucceeded = true
                    apiTestResult = "连接成功 (\(elapsed))：\(sample)"
                }
            } catch {
                await MainActor.run {
                    isTestingAPI = false
                    apiTestSucceeded = false
                    apiTestResult = error.localizedDescription
                }
            }
        }
    }

    private func refreshLanguagePackStatus() async {
        let availability = LanguageAvailability()
        let source = settings.targetLanguage == .chineseSimplified
            ? Locale.Language(identifier: "en")
            : Locale.Language(identifier: "zh-Hans")
        let status = await availability.status(from: source, to: settings.targetLanguage.localeLanguage)
        await MainActor.run {
            switch status {
            case .installed:
                languagePackStatusText = "已安装（可离线使用）"
            case .supported:
                languagePackStatusText = "未下载"
            case .unsupported:
                languagePackStatusText = "暂不支持此语对"
            @unknown default:
                languagePackStatusText = "未知状态"
            }
        }
    }

    private func triggerLanguagePackDownload() {
        let source = settings.targetLanguage == .chineseSimplified
            ? Locale.Language(identifier: "en")
            : Locale.Language(identifier: "zh-Hans")
        let config = TranslationSession.Configuration(
            source: source,
            target: settings.targetLanguage.localeLanguage
        )
        if preDownloadConfig == nil {
            preDownloadConfig = config
        } else {
            preDownloadConfig = nil
            DispatchQueue.main.async {
                preDownloadConfig = config
            }
        }
    }
}
