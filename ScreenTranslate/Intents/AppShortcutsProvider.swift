import AppIntents

/// 将快捷动作注册到系统快捷指令库
struct ScreenTranslateShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TranslateScreenInteractiveIntent(),
            phrases: [
                "用\(.applicationName)全屏翻译屏幕",
                "使用\(.applicationName)原位翻译"
            ],
            shortTitle: "全屏原位翻译",
            systemImageName: "text.viewfinder"
        )
        AppShortcut(
            intent: TranslateScreenQuickLookIntent(),
            phrases: [
                "用\(.applicationName)极速翻译截图"
            ],
            shortTitle: "极速返回译图",
            systemImageName: "bolt.fill"
        )
    }
}
