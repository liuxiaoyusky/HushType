import AppKit
import WebKit
import ApplicationServices

// Model a host that acknowledges an accessibility write but leaves the draft untouched.
private final class SilentTextView: NSTextView {
    override func setAccessibilitySelectedText(_ selectedText: String?) {}
}

// A chat editor can accept keystrokes without exposing a direct AX text setter.
private final class TypingTextView: NSTextView {
    var hidesCaret = false

    override func accessibilitySelectedTextRange() -> NSRange {
        hidesCaret ? NSRange(location: NSNotFound, length: 0) : super.accessibilitySelectedTextRange()
    }

    override func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        attribute == .value || attribute == .selectedTextRange
    }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(setAccessibilitySelectedText(_:)) { return false }
        return super.isAccessibilitySelectorAllowed(selector)
    }
}

/// Dedicated in-memory text fields in a child app. The test never reads another
/// app's text or asks macOS for permission. Paste uses an isolated named board.
@main @MainActor
struct MacInputProbe {
    static let list = "1. 明天整理合同。\n2. Check the budget.\n3. 聽日覆阿明。"
    static let sample = String(repeating: "明天下午四点半。聽日唔好改，keep it private.👋🏽", count: 32)

    static func main() async {
        if CommandLine.arguments.contains("--field") {
            showField()
            return
        }
        guard AXIsProcessTrusted() else { print("Needs an already trusted test host"); exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let hud = RecordingHUD(finish: {}, cancel: {}, reveal: {})
        @MainActor func checkPanel(_ outcome: InputTarget.Insertion, expected: InputTarget.Insertion) throws {
            guard outcome == expected else { throw Failure.write }
            hud.show(.init(mode: .processing, status: "本机测试"))
            hud.complete(sample, needsCopy: outcome.needsCopy)
            let visible = app.windows.contains { $0 is NSPanel && $0.isVisible }
            guard visible == (expected == .notInserted) else { throw Failure.panel }
            hud.hide()
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        precondition(board.setString("prior", forType: .string))
        let child = Process(), commands = Pipe(), events = Pipe()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--field", board.name.rawValue]
        child.standardInput = commands
        child.standardOutput = events
        do {
            try child.run()
            defer { try? commands.fileHandleForWriting.close() }
            let id = child.processIdentifier
            func step(_ op: UInt8) async throws {
                if op != 0 { try commands.fileHandleForWriting.write(contentsOf: Data([op])) }
                guard let answer = try events.fileHandleForReading.read(upToCount: 1), answer == Data([1]) else {
                    print("Failed at field operation", op); throw Failure.field
                }
                try await Task.sleep(for: .milliseconds(op == 0 || op == 7 ? 450 : 120))
            }
            func capture() async throws -> InputTarget {
                guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == id else {
                    throw Failure.focus
                }
                guard case .available(let target) = await InputTarget.capture() else { throw Failure.unavailable }
                guard target.canInsert() else { throw Failure.focus }
                return target
            }
            try await step(0)
            let first = try await capture()
            try checkPanel(await first.insert(sample, pasteboard: board, allowTemporaryPaste:false), expected: .confirmed)
            try await step(1)
            print("Passed: inserted into the selected range in a native text view")
            try await step(16)
            let multi = try await capture()
            try checkPanel(await multi.insert(list, pasteboard: board, allowTemporaryPaste:false), expected: .confirmed)
            try await step(17)
            print("Passed: multiline native edit preserved all lines and surrounding text")
            let stale = try await capture()
            try await step(2)
            try checkPanel(await stale.insert("wrong", pasteboard: board), expected: .notInserted)
            try await step(3)
            print("Passed: a changed cursor prevents insertion")
            let left = try await capture()
            try await step(4)
            guard await left.insert("wrong", pasteboard: board) == .notInserted else { throw Failure.unexpectedWrite }
            try await step(5)
            print("Passed: switching fields prevents insertion")
            let second = try await capture()
            try checkPanel(await second.insert(sample, pasteboard: board), expected: .confirmed)
            try await step(6)
            print("Passed: inserted in an empty native text field")
            try await step(7)
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == id else { throw Failure.focus }
            guard case .secure = await InputTarget.capture() else { throw Failure.secure }
            print("Passed: refused a secure field")
            try await step(8)
            try await Task.sleep(for: .milliseconds(400))
            let web = try await capture()
            guard await web.insert("test\n", pasteboard: board) == .notInserted else { throw Failure.unexpectedWrite }
            try checkPanel(await web.insert(sample, pasteboard: board, allowTemporaryPaste:false), expected: .confirmed)
            try await step(9)
            print("Passed: inserted once in a deeply nested WebKit contenteditable field")
            let webList = try await capture()
            let before = board.changeCount
            guard await webList.insert(list, pasteboard: board, allowTemporaryPaste:false) == .notInserted,
                  await webList.insert("bad\n\u{1b}action", pasteboard: board) == .notInserted,
                  board.changeCount == before else { throw Failure.unexpectedWrite }
            // The host intercepts Paste and reads the named board, not the system clipboard.
            let delivered = await webList.insert(list, pasteboard: board)
            guard delivered != .notInserted, board.string(forType:.string) == "prior" else {throw Failure.write}
            try await step(18)
            print("Passed: one multiline web paste, restored board, no Return")
            try await step(10)
            let silent = try await capture()
            try checkPanel(await silent.insert(sample, pasteboard: board), expected: .notInserted)
            try await step(11)
            print("Passed: an ignored accessibility write does not report success")
            try await step(12)
            let custom = try await capture()
            let revision = board.changeCount
            guard await custom.insert("disabled", pasteboard: board, allowTemporaryPaste:false) == .notInserted,
                  board.changeCount == revision else { throw Failure.unexpectedWrite }
            print("Passed: disabling temporary paste leaves the clipboard untouched")
            let cancelled = Task { @MainActor in await custom.insert("cancelled", pasteboard: board) }
            cancelled.cancel()
            guard await cancelled.value == .notInserted, board.changeCount == revision else { throw Failure.unexpectedWrite }
            try checkPanel(await custom.insert(list, pasteboard: board), expected: .confirmed)
            guard board.string(forType: .string) == "prior" else { throw Failure.write }
            try await step(13)
            print("Passed: custom editor received one paste and the original clipboard was restored")
            try await step(14)
            let opaque = try await capture()
            try checkPanel(await opaque.insert("测试。", pasteboard: board), expected: .sent)
            guard board.string(forType: .string) == "prior" else { throw Failure.write }
            // The host deliberately fetches the pasteboard after the old 350 ms timeout.
            try await Task.sleep(for: .milliseconds(280))
            try await step(15)
            print("Passed: delayed paste without a caret inserted once, restored the board and showed no copy card")
            try commands.fileHandleForWriting.close()
            child.waitUntilExit()
        } catch {
            if child.isRunning { child.terminate() }
            print("Input probe stopped:", error)
            exit(1)
        }
    }

    enum Failure: Error { case field, focus, unavailable, write, unexpectedWrite, secure, panel }

    static func showField() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 250),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "轻声 · 本地回填测试"
        window.isRestorable = false
        window.sharingType = .none
        let area = NSTextView(frame: NSRect(x: 16, y: 94, width: 398, height: 66))
        area.isRichText = false
        area.string = "AxxB"
        let field = NSTextField(frame: NSRect(x: 16, y: 54, width: 398, height: 26))
        let password = NSSecureTextField(frame: NSRect(x: 16, y: 14, width: 398, height: 26))
        let silent = SilentTextView(frame: area.frame)
        let custom = TypingTextView(frame: area.frame)
        let board = NSPasteboard(name: .init(CommandLine.arguments[2]))
        var pasteCount = 0
        var returnCount = 0
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 16, y: 178, width: 398, height: 62), configuration: config)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 36 || event.keyCode == 76 { returnCount += 1; return nil }
            guard event.keyCode == 9, event.modifierFlags.contains(.command) else { return event }
            pasteCount += 1
            if window.firstResponder === custom && custom.hidesCaret {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.52) {
                    if let value = board.string(forType: .string) {
                        custom.insertText(value, replacementRange: custom.selectedRange())
                    }
                }
            } else if window.firstResponder === custom, let value = board.string(forType: .string) {
                custom.insertText(value, replacementRange: custom.selectedRange())
            } else if let value = board.string(forType: .string) {
                web.callAsyncJavaScript("document.execCommand('insertText', false, value)",
                                        arguments: ["value":value], in: nil, in: .page, completionHandler: nil)
            }
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        window.contentView?.addSubview(area)
        window.contentView?.addSubview(field)
        window.contentView?.addSubview(password)
        window.contentView?.addSubview(web)
        // Paseo's composer has dozens of AXGroup parents before AXWebArea.
        let groups = String(repeating: "<div role='group'>", count: 64)
        let editor = "<div id='input' contenteditable='true' role='textbox' style='width:96%;height:44px;border:1px solid gray'></div>"
        web.loadHTMLString(groups + editor + String(repeating: "</div>", count: 64), baseURL: nil)
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(area)
        area.setSelectedRange(NSRange(location: 1, length: 2))
        app.activate(ignoringOtherApps: true)
        func reply(_ ok: Bool) { FileHandle.standardOutput.write(Data([ok ? 1 : 0])) }
        DispatchQueue.main.async { reply(true) }
        FileHandle.standardInput.readabilityHandler = { handle in
            let data = handle.availableData
            DispatchQueue.main.async {
                guard let op = data.first else { app.terminate(nil); return }
                switch op {
                case 1, 3: reply(area.string == "A" + sample + "B")
                case 2: area.setSelectedRange(NSRange(location: 0, length: 0)); reply(true)
                case 4: reply(window.makeFirstResponder(field))
                case 5: reply(area.string == "A" + sample + "B" && field.stringValue.isEmpty)
                case 6: reply(field.stringValue == sample || field.currentEditor()?.string == sample)
                case 7: reply(window.makeFirstResponder(password))
                case 8:
                    window.makeFirstResponder(web)
                    web.evaluateJavaScript("document.getElementById('input').focus()") { _, error in reply(error == nil) }
                case 9:
                    web.evaluateJavaScript("document.activeElement.id + ':' + document.getElementById('input').textContent") { result, _ in
                        reply(result as? String == "input:" + sample)
                    }
                case 10:
                    window.contentView?.addSubview(silent)
                    reply(window.makeFirstResponder(silent))
                case 11: reply(silent.string.isEmpty)
                case 12:
                    window.contentView?.addSubview(custom)
                    reply(window.makeFirstResponder(custom))
                case 13: reply(pasteCount == 2 && custom.string == list && returnCount == 0)
                case 14: custom.hidesCaret = true; reply(true)
                case 15:
                    if custom.string == list+"prior" {
                        FileHandle.standardError.write(Data("Delayed editor received previous clipboard\n".utf8))
                    }
                    reply(pasteCount == 3 && custom.string == list+"测试。" && returnCount == 0)
                case 16:
                    area.setSelectedRange(NSRange(location: 1, length: sample.utf16.count))
                    reply(true)
                case 17:
                    let ok = area.string == "A"+list+"B" && pasteCount == 0 && returnCount == 0
                    area.string = "A"+sample+"B"
                    area.setSelectedRange(NSRange(location: sample.utf16.count+1, length: 0))
                    reply(ok)
                case 18:
                    web.evaluateJavaScript("document.getElementById('input').innerText") { result,_ in
                        reply(result as? String == sample+list && pasteCount == 1 && returnCount == 0)
                    }
                default: reply(false)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 14) { app.terminate(nil) }
        app.run()
    }
}
