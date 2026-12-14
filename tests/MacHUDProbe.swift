import AppKit

/// Render only our own synthetic test panels. No microphone, AX or system clipboard.
@main @MainActor
struct MacHUDProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let sentence = "我们明天下午四点半见吧。"
        let board = NSPasteboard.withUniqueName()
        let hud = RecordingHUD(finish: {}, cancel: {}, reveal: {})
        Task { @MainActor in
            @MainActor func check(_ name: String) async {
                try? await Task.sleep(for: .milliseconds(300))
                guard let panel = app.windows.first(where: { $0 is NSPanel && $0.isVisible }),
                      let view = panel.contentView, !panel.isKeyWindow, !panel.canBecomeKey,
                      panel.frame.width >= 320, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                else { fatalError("HUD is missing, clipped, or takes the input focus") }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if CommandLine.arguments.contains("--snapshots") {
                    let url = URL(fileURLWithPath: ".build/hud-" + name + ".png")
                    try! bitmap.representation(using: .png, properties: [:])!.write(to: url)
                }
                print("Passed:", name, Int(panel.frame.width), Int(panel.frame.height))
            }
            hud.show(.init(mode: .recording, status: "已定位输入框 · 私有服务"))
            for peak: Int16 in [500, 1500, 8500, 4200, 2800, 12500, 7800, 2600, 1200] {
                hud.meter([peak].withUnsafeBytes { Data($0) })
            }
            await check("recording")
            hud.show(.init(mode: .recording, status: "剩余 30 秒 · 到时自动整理",
                           draft: "这个 project 明天下午三点，不对，是四点半，我们先在办公室见。"))
            precondition(!hud.content.hasResult && hud.content.hasDraft)
            await check("live")
            hud.show(.init(mode: .recording, status: "请点选输入框 · 本机处理"))
            precondition(!hud.content.hasDraft && hud.content.draft.isEmpty)
            await check("choose-input")
            hud.show(.init(mode: .processing, status: "本机处理 · 正在识别"))
            await check("processing")
            @MainActor func visible() -> Bool { app.windows.contains { $0 is NSPanel && $0.isVisible } }
            hud.complete(sentence, needsCopy: false)
            guard !visible() && !hud.content.hasResult else {
                print("Failed: an inserted sentence still displays a copy card")
                exit(1)
            }
            print("Passed: confirmed input hides the panel immediately")
            hud.complete(String(repeating: sentence, count: 12), needsCopy: true)
            let shown = ContinuousClock.now
            precondition(hud.content.hasResult && hud.content.mode == .result)
            await check("unconfirmed")
            while visible(), ContinuousClock.now - shown < .seconds(7) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            let elapsed = ContinuousClock.now - shown
            print("Copy card visible for", elapsed)
            precondition(elapsed >= .milliseconds(4750) && elapsed < .milliseconds(5500))
            precondition(!visible() && hud.content.hasResult)
            print("Passed: the copy card disappeared without a click and is still available from the menu")
            hud.complete(sentence, needsCopy: true, status: "未找到输入框")
            await check("no-field")
            try? await Task.sleep(for: .seconds(3))
            hud.show(.init(mode: .recording, status: "新听写"))
            try? await Task.sleep(for: .seconds(2))
            precondition(visible() && hud.content.mode == .recording && !hud.content.hasResult)
            print("Passed: previous timeout does not hide a new recording")
            hud.complete(sentence, needsCopy: true, status: "试音结果")
            await check("preview")
            precondition(CopyResultButton.write(hud.content.result, to: board, didCopy: { hud.hide() }))
            precondition(!visible() && !hud.content.hasResult)
            precondition(board.string(forType: .string) == sentence)
            precondition(board.data(forType: .init("org.nspasteboard.ConcealedType")) != nil)
            board.releaseGlobally()
            hud.hide()
            precondition(hud.content.result.isEmpty)
            print("Passed: isolated manual copy, memory-only recall and dismissal")
            app.terminate(nil)
        }
        app.run()
    }
}
