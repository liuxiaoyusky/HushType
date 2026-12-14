import AppKit
import AVFoundation
import SwiftUI

@main
struct HushTypeApp: App {
    @NSApplicationDelegateAdaptor(HushTypeDelegate.self) private var delegate

    var body: some Scene {
        Settings { SetupView(model: delegate.setup) }
    }
}

@MainActor
final class HushTypeDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private struct Utterance {
        let id: UUID
        let session: DictationSession
        let recorder: PCMRecorder
        let preview: Bool
        let target: InputTarget?
        let emptyWindow: AXUIElement?
    }

    let setup = SetupModel()
    private var utterance: Utterance?
    private var locatingInput: Task<Void, Never>?
    private var processing: Task<Void, Never>?
    private var recordingDeadline: Task<Void, Never>?
    private var feedbackDismissal: Task<Void, Never>?
    private var statusItem: NSStatusItem?
    private var setupWindow: NSWindow?
    private var resultWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var dictionaryWindow: NSWindow?
    private var currentArchive: HistoryArchive?
    private var history: HistoryArchive? {
        let scope = MemberAccount.current?.scope
        guard !MemberAccount.selected || scope != nil else { return nil }
        if currentArchive == nil { currentArchive = HistoryArchive(scope:scope) }
        return currentArchive
    }
    private var recentID: UUID?
    private var generation = UUID()
    private var reinserting: Task<Void, Never>?
    private lazy var shortcuts = GlobalShortcuts(
        toggle: { [weak self] in self?.toggle() },
        cancel: { [weak self] in self?.cancelRecording() },
        reinsert: { [weak self] in self?.reinsert() }
    )
    private lazy var hud = RecordingHUD(
        finish: { [weak self] in self?.finish() },
        cancel: { [weak self] in self?.dismiss() },
        reveal: { [weak self] in self?.showResult() }
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setup.shortcutAvailable = shortcuts.install()
        setup.reinsertAvailable = shortcuts.canReinsert
        setup.functionKeyAvailable = shortcuts.installFunctionKey()
        setup.showHistory = { [weak self] in self?.openHistory() }
        setup.showDictionary = { [weak self] in self?.openDictionary() }
        setup.tryVoice = { [weak self] in
            guard let self else { return }
            if self.utterance == nil { self.start(preview: true) }
            else if self.utterance?.preview == true { self.finish() }
        }

        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        self.statusItem = statusItem
        updateMenuIcon()

        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sleeping(_:)),
                                                         name: NSWorkspace.willSleepNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(audioChanged(_:)),
                                               name: .AVAudioEngineConfigurationChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(accountChanged(_:)),
                                               name: MemberAccount.changed, object: nil)

        if !UserDefaults.standard.bool(forKey: "hasOpenedHushTypeSetup") {
            DispatchQueue.main.async { [weak self] in self?.openSetup() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        dismiss()
        TemporaryPaste.current?.restore()
        shortcuts.uninstall()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        setup.functionKeyAvailable = shortcuts.installFunctionKey()
    }

    func menuWillOpen(_ menu: NSMenu) {
        setup.refresh()
        setup.functionKeyAvailable = shortcuts.installFunctionKey()
        let shortcut = setup.shortcutLabel.isEmpty ? "" : "   " + setup.shortcutLabel
        menu.removeAllItems()
        if utterance == nil {
            let title = "开始听写" + shortcut
            menu.addItem(menuItem(title, #selector(toggle)))
        } else if processing == nil {
            let title = "完成听写" + shortcut
            menu.addItem(menuItem(title, #selector(toggle)))
            menu.addItem(menuItem("取消听写", #selector(dismiss)))
        } else {
            menu.addItem(NSMenuItem(title: "正在整理…", action: nil, keyEquivalent: ""))
            menu.addItem(menuItem("取消听写", #selector(dismiss)))
        }
        if hud.content.hasResult || resultWindow != nil {
            menu.addItem(menuItem("查看听写结果", #selector(showResult)))
        }
        if recentID != nil && utterance == nil {
            let suffix = setup.reinsertAvailable ? "   ⌃⌥V" : ""
            menu.addItem(menuItem("补填上一句" + suffix, #selector(reinsert)))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem("听写历史…", #selector(openHistory)))
        menu.addItem(menuItem("个人词典…", #selector(openDictionary)))
        menu.addItem(menuItem("设置与使用说明…", #selector(openSetup), key: ","))
        menu.addItem(menuItem("账号与连接…", #selector(openPairing)))
        menu.addItem(.separator())
        menu.addItem(menuItem("退出轻声", #selector(quit), key: "q"))
    }

    private func menuItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func toggle() {
        if locatingInput != nil { dismiss(); return }
        if utterance == nil { start() }
        else if processing == nil { finish() }
    }

    private func start(preview: Bool = false) {
        guard locatingInput == nil, reinserting == nil, !setup.showingPairing else { return }
        guard !MemberAccount.selected || MemberAccount.current != nil else { openPairing(); return }
        generation = UUID()
        recentID = nil
        setup.refresh()
        guard setup.microphone == .authorized else {
            openSetup()
            return
        }

        locatingInput = Task { [weak self] in
            let capture = preview ? InputTarget.Capture.unavailable : await InputTarget.capture()
            guard !Task.isCancelled, let self else { return }
            self.locatingInput = nil
            self.beginRecording(capture, preview: preview)
        }
    }

    private func beginRecording(_ capture: InputTarget.Capture, preview: Bool) {
        let target: InputTarget?
        switch capture {
        case .available(let input): target = input
        case .unavailable: target = nil
        case .secure:
            showIssue("当前输入框受保护，未开始录音。")
            return
        }

        feedbackDismissal?.cancel()
        resultWindow?.close()
        let id = UUID()
        let recorder = PCMRecorder()
        let draft: (String) -> Void = { [weak self] text in
            guard let self, self.utterance?.id == id, self.processing == nil else { return }
            var content = self.hud.content
            content.draft = text
            self.hud.show(content)
        }
        let session = DictationSession(allowLocal: true, onPreview: setup.livePreview ? draft : nil) { [weak self] status in
            self?.showSessionStatus(status, id: id)
        }
        let emptyWindow = target == nil && !preview ? InputTarget.frontWindow() : nil
        utterance = Utterance(id: id, session: session, recorder: recorder, preview: preview,
                              target: target, emptyWindow: emptyWindow)
        hud.show(.init(mode: .recording, status: "正在开启麦克风…"))
        session.start()
        do {
            try recorder.start { [weak self] frame in
                guard let self, self.utterance?.id == id, self.processing == nil else { return }
                self.hud.meter(frame)
                self.utterance?.session.append(frame)
            }
        } catch {
            discardUtterance()
            showIssue("无法开启麦克风，请检查输入设备。")
            return
        }
        _ = shortcuts.captureEscape(true)
        if hud.content.status == "正在开启麦克风…" {
            hud.show(.init(mode: .recording, status: "麦克风已开启"))
        }
        updateMenuIcon()
        recordingDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(270))
            guard !Task.isCancelled, let self, self.utterance?.id == id else { return }
            var warning = self.hud.content
            warning.status = "剩余 30 秒 · 到时自动整理"
            self.hud.show(warning)
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, self.utterance?.id == id else { return }
            self.finish()
        }
    }

    private func showSessionStatus(_ status: String, id: UUID) {
        guard let recording = utterance, recording.id == id, !status.isEmpty else { return }
        var detail = status
        if processing == nil && !recording.preview {
            let route: String
            switch status {
            case "已连接私有服务": route = "私有服务"
            case "连接私有服务…": route = "连接中"
            default: route = status.hasPrefix("本机处理") ? "本机处理" : status
            }
            if !setup.accessibility { detail = "未授权辅助功能 · 仅预览" }
            else if recording.target != nil { detail = "已定位输入框 · " + route }
            else if recording.emptyWindow != nil { detail = "请点选输入框 · " + route }
            else { detail = "未找到输入框 · " + route }
        }
        hud.show(.init(mode: processing == nil ? .recording : .processing, status: detail))
    }

    private func finish() {
        guard let recording = utterance, processing == nil else { return }
        recordingDeadline?.cancel()
        recordingDeadline = nil
        recording.recorder.stop()
        _ = shortcuts.captureEscape(false)
        hud.show(.init(mode: .processing, status: "正在识别录音…"))
        processing = Task { [weak self] in
            do {
                // A temporary dialog must not destroy audio or redirect it to another field.
                // If we began without a cursor, allow one chosen in the same window by stop.
                var target = recording.target
                if let window = recording.emptyWindow, InputTarget.frontWindow() == window,
                   case .available(let current) = await InputTarget.capture(),
                   InputTarget.frontWindow() == window {
                    target = current
                }
                try Task.checkCancellation()
                if target?.canInsert() != true { target = nil }
                let result = try await recording.session.finish()
                await self?.complete(result, id: recording.id, target: target)
            } catch {
                self?.fail(error, id: recording.id)
            }
        }
        updateMenuIcon()
    }

    private func complete(_ raw: String, id: UUID, target: InputTarget?) async {
        guard let recording = utterance, recording.id == id else { return }
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            clearUtterance()
            showIssue("没有识别到文字。")
            return
        }
        guard let archive = history else { discardUtterance(); return }
        let result = await archive.applyingDictionary(to: raw)
        guard utterance?.id == id, !Task.isCancelled else { return }
        guard history === archive else { discardUtterance(); return }
        let destination = target?.canInsert() == true ? target : nil
        let inserted = await destination?.insert(result, allowTemporaryPaste:setup.allowTemporaryPaste) == true
        guard utterance?.id == id else { return }
        clearUtterance()
        var feedback = RecordingHUD.Content.completed(result, inserted: inserted, preview: recording.preview,
                                                      attempted: destination != nil)
        if !recording.preview && destination == nil {
            if !setup.accessibility { feedback.status = "未授权辅助功能，可点复制" }
            else if recording.target != nil || target != nil { feedback.status = "输入位置已变，未填入" }
            else { feedback.status = "未找到可用输入框，点复制即可使用" }
        }
        hud.show(feedback)
        if inserted { scheduleFeedbackDismissal() }
        guard !recording.preview, let history else { return }
        let current = generation
        do {
            let saved = try await history.add(result)
            guard generation == current else { return }
            recentID = saved.id
            setup.historyRevision += 1
        } catch {
            guard generation == current, utterance == nil, hud.content.hasResult, hud.content.result == result else { return }
            feedbackDismissal?.cancel()
            hud.show(.init(mode: .result, status: inserted ? "已填入 · 历史保存失败" : "历史保存失败，请复制本次结果",
                           result: result))
        }
    }

    @objc private func reinsert() {
        guard utterance == nil, locatingInput == nil, reinserting == nil, !setup.showingPairing,
              !MemberAccount.selected || MemberAccount.current != nil else { return }
        guard let id = recentID else { showIssue("本次没有可补填的听写。"); return }
        feedbackDismissal?.cancel()
        reinserting = Task { [weak self] in
            guard let self else { return }
            defer { self.reinserting = nil }
            let captured = await InputTarget.capture()
            guard !Task.isCancelled, self.recentID == id else { return }
            guard case .available(let target) = captured else {
                self.showIssue("请先点选可输入的普通文本框。")
                return
            }
            let entry = try? await self.history?.entry(id)
            guard !Task.isCancelled, self.recentID == id else { return }
            guard let entry else {
                self.recentID = nil
                self.showIssue("上一句已删除或无法读取。")
                return
            }
            let inserted = await target.insert(entry.text, allowTemporaryPaste:self.setup.allowTemporaryPaste)
            guard !Task.isCancelled, self.recentID == id else { return }
            self.hud.show(.completed(entry.text, inserted:inserted))
            if inserted { self.scheduleFeedbackDismissal() }
        }
    }

    @objc private func accountChanged(_ notification: Notification) {
        clearSensitiveState()
        currentArchive = nil
        setup.refresh()
    }

    private func fail(_ error: Error, id: UUID) {
        guard utterance?.id == id else { return }
        discardUtterance()
        if error is CancellationError { hud.hide() }
        else { showIssue(error.localizedDescription) }
    }

    private func cancelRecording() {
        guard utterance != nil, processing == nil else { return }
        dismiss()
    }

    @objc private func dismiss() {
        locatingInput?.cancel()
        locatingInput = nil
        feedbackDismissal?.cancel()
        discardUtterance()
        hud.hide()
    }

    private func discardUtterance() {
        let recording = utterance
        let task = processing
        clearUtterance()
        task?.cancel()
        if task == nil { recording?.recorder.stop() }
        recording?.session.cancel()
    }

    private func clearUtterance() {
        utterance = nil
        processing = nil
        recordingDeadline?.cancel()
        recordingDeadline = nil
        _ = shortcuts.captureEscape(false)
        updateMenuIcon()
    }

    private func showIssue(_ status: String) {
        hud.show(.init(mode: .issue, status: status))
        scheduleFeedbackDismissal()
    }

    private func scheduleFeedbackDismissal() {
        feedbackDismissal?.cancel()
        feedbackDismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            if self?.hud.content.hasResult == true {
                self?.hud.hide(keepResult: true)
                try? await Task.sleep(for: .seconds(52))
                guard !Task.isCancelled else { return }
            }
            self?.hud.hide()
        }
    }

    private func updateMenuIcon() {
        let recording = utterance != nil && processing == nil
        setup.previewing = recording && utterance?.preview == true
        setup.busy = utterance != nil && !setup.previewing
        let label = recording ? "轻声，正在听写" : (processing == nil ? "轻声" : "轻声，正在整理")
        let button = statusItem?.button
        button?.image = NSImage(systemSymbolName: recording ? "waveform.circle.fill" : "waveform",
                               accessibilityDescription: label)
        button?.toolTip = label
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if hud.content.hasResult || resultWindow != nil { showResult() }
        else { openSetup() }
        return true
    }

    @objc private func openSetup() {
        UserDefaults.standard.set(true, forKey: "hasOpenedHushTypeSetup")
        setup.refresh()
        if setupWindow == nil {
            let window = NSWindow(
                contentRect: .zero, styleMask: [.titled, .closable],
                backing: .buffered, defer: false
            )
            window.title = "轻声设置"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SetupView(model: setup))
            window.center()
            setupWindow = window
        }
        NSApp.activate()
        setupWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openPairing() {
        openSetup()
        setup.showingPairing = true
    }

    @objc private func openDictionary() {
        guard let history else { openPairing(); return }
        if dictionaryWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "轻声 · 个人词典"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.isRestorable = false
            window.sharingType = .none
            window.contentViewController = NSHostingController(rootView: PersonalDictionaryView(archive: history))
            window.setContentSize(NSSize(width: 580, height: 510))
            window.center()
            dictionaryWindow = window
        }
        NSApp.activate()
        dictionaryWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openHistory() {
        guard let history else { openPairing(); return }
        if historyWindow == nil {
            let window = NSWindow(contentRect: .zero,
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "轻声 · 听写历史"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.isRestorable = false
            window.sharingType = .none
            window.contentViewController = NSHostingController(rootView: HistoryView(archive: history, model: setup))
            window.setContentSize(NSSize(width: 590, height: 580))
            window.center()
            historyWindow = window
        }
        NSApp.activate()
        historyWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func showResult() {
        if resultWindow == nil {
            guard hud.content.hasResult else { return }
            feedbackDismissal?.cancel()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
            )
            window.title = "轻声 · 本次听写"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.isRestorable = false
            window.sharingType = .none
            window.contentViewController = NSHostingController(rootView: LocalResultView(result: hud.content.result))
            window.center()
            resultWindow = window
        }
        NSApp.activate()
        resultWindow?.makeKeyAndOrderFront(nil)
        hud.hide()
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, dictionaryWindow === window {
            dictionaryWindow = nil
        }
        if let window = notification.object as? NSWindow, historyWindow === window {
            historyWindow = nil
        }
        if let window = notification.object as? NSWindow, resultWindow === window {
            resultWindow = nil
        }
    }

    @objc private func sleeping(_ notification: Notification) {
        clearSensitiveState()
    }

    private func clearSensitiveState() {
        generation = UUID()
        recentID = nil
        reinserting?.cancel()
        dismiss()
        TemporaryPaste.current?.restore()
        resultWindow?.close()
        historyWindow?.close()
        dictionaryWindow?.close()
    }

    @objc nonisolated private func audioChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.utterance != nil, self.processing == nil else { return }
            self.discardUtterance()
            self.showIssue("麦克风连接中断，本次录音已丢弃。")
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
