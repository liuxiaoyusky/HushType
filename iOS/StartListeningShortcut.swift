import AppIntents

struct OpenHushTypeIntent: AppIntent {
    static let title: LocalizedStringResource = "打开轻声听写"
    static let description = IntentDescription("打开轻声，接续刚刚在键盘发起的听写。")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct HushTypeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenHushTypeIntent(),
            phrases: ["打开\(.applicationName)听写", "用\(.applicationName)听写"],
            shortTitle: "打开轻声听写",
            systemImageName: "mic"
        )
    }
}
