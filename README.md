# 原位译 (ScreenTranslate for iOS)

在 iPhone 上基于 **快捷指令 + 硬件一键触发 + Vision OCR + 原位重绘** 实现接近 Android Circle to Search 的全屏原位翻译体验。

- **零相册污染**：截图直接经快捷指令在内存中传入，不往相册写入垃圾图片。
- **Retina 无损画质 + 极速 OCR**：OCR 在轻量分辨率上加速执行，坐标无损映射回原始全分辨率截图重绘。
- **视觉无痕原位重绘**：支持垂直渐变背景无缝擦除、WCAG 对比度校验的原文字配色保留、居中/右对齐识别与行首图标/Emoji 自动避让。
- **双引擎 + 流式上屏 + 内存缓存**：
  - **Apple 本地离线翻译**（iOS 18+ 原生 `Translation` 框架，免费、离线、隐私）
  - **大模型 API 流式精翻**（兼容 Google Gemini / OpenAI / DeepSeek 及任意 OpenAI Chat Completions 接口，SSE 流式分段上屏，首段延迟 < 0.5 秒）
  - 同一截图在 `Apple 离线 ↔ AI 精翻` 或不同目标语言间切换自动命中缓存秒切。
- **单手友好交互（双模式触发）**：
  - **模式 A（全屏交互模式）**：仿 Circle to Search 流光边框 + 底部大拇指热区控制胶囊（含关闭键）；支持**长按画布任意处看原图（松手回译文）**、**未缩放时下拉关闭**、**双指缩放（1x–4x）+ 单指自由平移**、**缩放态依然支持点击段落复制双语**。
  - **模式 B（不跳 App 极速弹窗）**：后台渲染原位译图并交给系统「快速查看 (Quick Look)」直接盖在当前 App 上方显示，下拉关闭即刻继续滑动原 App。
- **零第三方依赖**：100% 纯苹果原生框架，Windows 用户推送至 GitHub 即可由 GitHub Actions 自动产出 `.ipa`。

---

## 一、如何编译并安装到 iPhone

### 方式 1：Windows 下通过 GitHub Actions 自动出包（无需 Mac）

1. 将本目录（`screen-translate`）推送到你自己的 GitHub 仓库（公开或私有均可）。
2. 打开仓库的 **Actions** 页面，等待 `Build Unsigned iOS IPA` 工作流跑完（约 2~3 分钟）。
3. 在运行结果底部下载 Artifact：`ScreenTranslate-unsigned-ipa`，解压得到 `ScreenTranslate-unsigned.ipa`。
4. 使用任意常见自签工具安装到 iPhone：
   - **SideStore** / **AltStore** / **Sideloadly**（Windows 直接连数据线签名安装）
   - 若有个人证书或企业签，也可直接用 **Feather / 爱思助手** 重签安装。

### 方式 2：Mac + Xcode 本地编译

```bash
brew install xcodegen
xcodegen generate
open ScreenTranslate.xcodeproj
```

在 Xcode 中选择 `ScreenTranslate` Target → `Signing & Capabilities` → 选择你的 Apple ID Team，插上 iPhone 点击 `Run` 即可安装。

---

## 二、30 秒配置「一键全屏原位翻译」快捷指令

安装完 App 后，**先打开一次「原位译」App**（让系统注册 App Intents，并可在右上角齿轮配置目标语言 / API Key 或预下载 Apple 离线语言包）。

### 推荐配置 1：模式 A —— 全屏交互模式（支持 Apple 离线 + AI 精翻）

1. 打开 iPhone 系统自带的 **「快捷指令 (Shortcuts)」** App → 点击右上角 `+`。
2. 添加动作 1：搜索并选择 **「截取屏幕」**（Take Screenshot）。
3. 添加动作 2：搜索 **「原位译」** → 选择 **「全屏原位翻译（交互模式）」**。
   - 点击「屏幕截图」槽位，确保它连接到上一步的 **「屏幕快照」**。
4. 给快捷指令命名为 `原位翻译`。

### 推荐配置 2：模式 B —— 不跳 App 极速弹窗（最接近安卓原位体验）

> 说明：iOS 18–25 系统限制 Apple 本地翻译必须在 App 前台执行，因此模式 B 在 iOS 18–25 上需配置大模型 API（如 Gemini 2.5 Flash）；升级到 iOS 26+ 且已下载离线语言包后，模式 B 同样支持 Apple 本地离线直翻。

1. 新建快捷指令 → 添加动作 1：**「截取屏幕」**。
2. 添加动作 2：搜索 **「原位译」** → 选择 **「极速原位翻译（返回译图）」**（连接「屏幕快照」）。
3. 添加动作 3：搜索并添加系统动作 **「快速查看」**（Quick Look），输入自动连接上一步返回的译图。
4. 命名为 `极速原位译`。

### 绑定到物理按键 / 敲击背面（盲操核心）

- **iPhone 15 Pro / 16 / 17 系列（最爽）**：
  `系统设置` → `操作按钮` → 滑动到 `快捷指令` → 选择 `原位翻译` 或 `极速原位译`。
  以后刷小红书/X/Reddit 时，长按机身侧边操作按钮即可原地出译文！
- **所有 iPhone 机型**：
  `系统设置` → `辅助功能` → `触控` → `轻点背面` → `轻点两下`（或三下）→ 选择上述快捷指令。
  （也可绑定到 **辅助触控 / 小白点** 的单点或长按动作。）

---

## 三、目录结构

```text
screen-translate/
├── project.yml                                 # XcodeGen 工程配置 (iOS 18.0+)
├── .github/workflows/build-ipa.yml             # GitHub Actions 自动构建未签名 IPA
└── ScreenTranslate/
    ├── App/
    │   ├── ScreenTranslateApp.swift            # App 入口与全屏翻译调度器
    │   └── AppSettings.swift                   # 引擎、语言、API 配置持久化
    ├── Models/
    │   ├── TextBlock.swift                     # OCR 行、聚合段落、配色模型
    │   └── TranslationLanguage.swift           # 语言定义与快捷指令参数枚举
    ├── Core/
    │   ├── VisionOCRService.swift              # Apple Vision 本地高精度 OCR
    │   ├── LayoutClusterEngine.swift           # 行合并与自然段聚类 + 防遮挡高度计算
    │   ├── BackgroundColorSampler.swift        # 边缘像素中位数采样 + 复杂度/明暗判断
    │   └── InPlaceImageRenderer.swift          # 原位擦除 + 二分法动态字号重绘
    ├── Translation/
    │   ├── TranslationEngine.swift             # 语种检测 + 后台全流程翻译管线
    │   ├── AppleTranslationService.swift       # iOS 18+ .translationTask & iOS 26+ 无头直调
    │   └── LLMTranslationService.swift         # OpenAI / Gemini / DeepSeek 批量 JSON 翻译
    ├── Intents/
    │   ├── TranslateScreenInteractiveIntent.swift  # 模式 A 快捷指令动作
    │   ├── TranslateScreenQuickLookIntent.swift    # 模式 B 快捷指令动作
    │   └── AppShortcutsProvider.swift              # 快捷指令库注册
    └── Views/
        ├── ContentView.swift                   # 首页（相册/剪贴板测试 + 配置指南）
        ├── InPlaceOverlayView.swift            # 仿 Circle to Search 全屏原位交互视图
        ├── SettingsView.swift                  # 引擎切换、API 测试、语言包下载
        └── Components/GlowBorderView.swift     # 全屏流光边框动画
```
