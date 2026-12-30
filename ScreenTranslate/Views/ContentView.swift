import SwiftUI
import PhotosUI
import UIKit

struct ContentView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var coordinator: TranslationCoordinator

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var alertMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    statusHeroCard
                    quickTestSection
                    shortcutSetupGuideCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("原位译")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape.fill")
                    }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        await MainActor.run {
                            coordinator.openInteractiveTranslation(
                                image: image,
                                targetLanguage: settings.targetLanguage
                            )
                        }
                    }
                    await MainActor.run {
                        selectedPhotoItem = nil
                    }
                }
            }
            .alert("提示", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    // MARK: - Sections

    private var statusHeroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("iPhone 全屏原位翻译", systemImage: "text.viewfinder")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text(settings.engineType.shortName)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.22), in: Capsule())
                    .foregroundStyle(.white)
            }

            Text("配合 iPhone 操作按钮或轻点背面，一键截取当前屏幕并原位替换译文，不向相册写入垃圾截图。")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.9))

            HStack(spacing: 10) {
                Menu {
                    ForEach(TranslationLanguage.allCases) { lang in
                        Button(lang.displayName) {
                            settings.targetLanguage = lang
                        }
                    }
                } label: {
                    Label("目标：\(settings.targetLanguage.displayName)", systemImage: "globe")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.white, in: Capsule())
                        .foregroundStyle(.blue)
                }

                NavigationLink {
                    SettingsView()
                } label: {
                    Label("配置引擎", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.white.opacity(0.2), in: Capsule())
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.16, green: 0.45, blue: 0.96),
                    Color(red: 0.42, green: 0.28, blue: 0.92)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    private var quickTestSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("立即体验效果")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            HStack(spacing: 12) {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.title2)
                            .foregroundStyle(.blue)
                        Text("从相册选截图")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                Button {
                    if let img = UIPasteboard.general.image {
                        coordinator.openInteractiveTranslation(
                            image: img,
                            targetLanguage: settings.targetLanguage
                        )
                    } else {
                        alertMessage = "剪贴板中没有图片。请先拷贝一张截图，或点击左侧从相册选择。"
                    }
                } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.title2)
                            .foregroundStyle(.purple)
                        Text("翻译剪贴板图片")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
    }

    private var shortcutSetupGuideCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("快捷指令一键触发配置（30秒完成）")
                .font(.headline)

            modeGuideBox(
                badge: "模式 A · 全屏交互（推荐 Apple 离线 / AI 通用）",
                badgeColor: .blue,
                steps: [
                    "打开系统「快捷指令」App → 右上角「+」新建",
                    "添加动作 1：搜索并添加「截取屏幕」",
                    "添加动作 2：搜索「原位译」→ 选择「全屏原位翻译（交互模式）」，截图参数选择上一步的「屏幕快照」",
                    "在系统「设置 → 操作按钮」或「辅助功能 → 触控 → 轻点背面」中绑定该快捷指令"
                ]
            )

            modeGuideBox(
                badge: "模式 B · 不跳 App 极速弹窗（最接近安卓原位感）",
                badgeColor: .purple,
                steps: [
                    "新建快捷指令 → 添加动作 1：「截取屏幕」",
                    "添加动作 2：选择「原位译 → 极速原位翻译（返回译图）」",
                    "添加动作 3：搜索并添加系统动作「快速查看」（输入自动连接上一步译图）",
                    "在小红书等 App 内触发后，译图直接弹出在当前界面上方，下拉关闭即刻继续滑动！（iOS 18–25 需在设置中配置大模型 API；iOS 26+ 同样支持 Apple 本地离线）"
                ]
            )
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func modeGuideBox(badge: String, badgeColor: Color, steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(badge)
                .font(.caption.weight(.bold))
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(badgeColor.opacity(0.12), in: Capsule())

            ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(idx + 1).")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, alignment: .leading)
                    Text(step)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
