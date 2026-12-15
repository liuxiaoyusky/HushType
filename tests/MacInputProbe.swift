import AppKit
import WebKit
import ApplicationServices

// Model a host that acknowledges an accessibility write but leaves the draft untouched.
private final class SilentTextView: NSTextView {
    override func setAccessibilitySelectedText(_ selectedText: String?) {}
}

// A chat editor can accept keystrokes without exposing a direct AX text setter.
private final class TypingTextView: NSTextView {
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
    static let sample = String(repeating: "明天下午四点半。聽日唔好改，keep it private.👋🏽", count: 32)

    static let feedback = sample + "\n\n第一次使用时安装工具。以后自动检查，确认后再更新。"

    static func main() async {
        if CommandLine.arguments.contains("--field") {
            showField()
            return
        }
        guard AXIsProcessTrusted() else { print("Needs an already trusted test host"); exit(2) }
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
            guard await first.insert(feedback, pasteboard: board, allowTemporaryPaste:false) else { throw Failure.write }
            try await step(1)
            print("Passed: inserted a multi-paragraph draft into the selected range in a native text view")
            let stale = try await capture()
            try await step(2)
            guard await !stale.insert("wrong", pasteboard: board) else { throw Failure.unexpectedWrite }
            try await step(3)
            print("Passed: a changed cursor prevents insertion")
            let left = try await capture()
            try await step(4)
            guard await !left.insert("wrong", pasteboard: board) else { throw Failure.unexpectedWrite }
            try await step(5)
            print("Passed: switching fields prevents insertion")
            let second = try await capture()
            guard await second.insert(sample, pasteboard: board) else { throw Failure.write }
            try await step(6)
            print("Passed: inserted in an empty native text field")
            try await step(7)
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == id else { throw Failure.focus }
            guard case .secure = await InputTarget.capture() else { throw Failure.secure }
            print("Passed: refused a secure field")
            try await step(8)
            try await Task.sleep(for: .milliseconds(400))
            let web = try await capture()
            guard await !web.insert("test\n", pasteboard: board) else { throw Failure.unexpectedWrite }
            guard await web.insert(sample, pasteboard: board, allowTemporaryPaste:false) else { throw Failure.write }
            try await step(9)
            print("Passed: inserted once in a deeply nested WebKit contenteditable field")
            try await step(10)
            let silent = try await capture()
            guard await !silent.insert(sample, pasteboard: board) else { throw Failure.falseSuccess }
            try await step(11)
            print("Passed: an ignored accessibility write does not report success")
            try await step(12)
            let custom = try await capture()
            let revision = board.changeCount
            guard await !custom.insert("disabled", pasteboard: board, allowTemporaryPaste:false),
                  board.changeCount == revision else { throw Failure.unexpectedWrite }
            print("Passed: disabling temporary paste leaves the clipboard untouched")
            let cancelled = Task { @MainActor in await custom.insert("cancelled", pasteboard: board) }
            cancelled.cancel()
            guard await !cancelled.value, board.changeCount == revision else { throw Failure.unexpectedWrite }
            guard await custom.insert("先确认，再发。", pasteboard: board),
                  board.string(forType: .string) == "prior" else { throw Failure.write }
            try await step(13)
            print("Passed: custom editor received one paste and the original clipboard was restored")
            try commands.fileHandleForWriting.close()
            child.waitUntilExit()
        } catch {
            if child.isRunning { child.terminate() }
            print("Input probe stopped:", error)
            exit(1)
        }
    }

    enum Failure: Error { case field, focus, unavailable, write, unexpectedWrite, secure, falseSuccess }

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
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 9, event.modifierFlags.contains(.command) else { return event }
            pasteCount += 1
            if window.firstResponder === custom, let value = board.string(forType: .string) {
                custom.insertText(value, replacementRange: custom.selectedRange())
            }
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        window.contentView?.addSubview(area)
        window.contentView?.addSubview(field)
        window.contentView?.addSubview(password)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 16, y: 178, width: 398, height: 62), configuration: config)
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
                case 1, 3: reply(area.string == "A" + feedback + "B")
                case 2: area.setSelectedRange(NSRange(location: 0, length: 0)); reply(true)
                case 4: reply(window.makeFirstResponder(field))
                case 5: reply(area.string == "A" + feedback + "B" && field.stringValue.isEmpty)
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
                case 13: reply(pasteCount == 1 && custom.string == "先确认，再发。")
                default: reply(false)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 14) { app.terminate(nil) }
        app.run()
    }
}
