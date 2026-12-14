import AppKit
import ApplicationServices
import Carbon

@MainActor
struct InputTarget {
    enum Capture {
        case available(InputTarget)
        case unavailable
        case secure
    }

    enum Insertion {
        case confirmed, sent, notInserted

        // Some chat editors accept Paste but expose no caret. Don't offer
        // a second copy immediately after dispatching a write to that editor.
        var needsCopy: Bool { self == .notInserted }
    }

    private let pid: pid_t
    private let application: AXUIElement
    private let window: AXUIElement?
    private let element: AXUIElement
    private enum Route { case direct, keyboard, paste }
    private let selection: CFRange?
    private let route: Route
    private let requiresPasteMenu: Bool

    private static let chatApps = ["com.tencent.xinWeChat", "com.electron.lark", "com.larksuite.lark"]

    static func frontWindow() -> AXUIElement? {
        guard AXIsProcessTrusted(), let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        return focusedWindow(in: application)
    }

    private static func focusedWindow(in app: AXUIElement) -> AXUIElement? {
        guard let value = attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func capture() async -> Capture {
        guard !IsSecureEventInputEnabled() else { return .secure }
        guard AXIsProcessTrusted(),
              let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return .unavailable }

        let pid = front.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.15)
        // Chromium may not publish the focused editor until the first AX request.
        // Retain the same application and window across the brief warm-up.
        let chatApp = chatApps.contains(front.bundleIdentifier ?? "")
        var focus = focusedElement(in: application)
        let pageOnly = focus.map { attribute($0, kAXRoleAttribute) as? String == "AXWebArea" } ?? false
        if focus == nil || (pageOnly && chatApp) {
            _ = attribute(application, kAXRoleAttribute)
            if let url = front.bundleURL?.appendingPathComponent("Contents/Frameworks/Electron Framework.framework"),
               FileManager.default.fileExists(atPath: url.path) {
                AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            } else if chatApp, attribute(application, "AXEnhancedUserInterface") as? Bool == false {
                AXUIElementSetAttributeValue(application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
            guard let window = attribute(application, kAXFocusedWindowAttribute) else { return .unavailable }
            for _ in 0..<6 {
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return .unavailable }
                guard !IsSecureEventInputEnabled() else { return .secure }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let current = attribute(application, kAXFocusedWindowAttribute),
                      CFEqual(current, window) else { return .unavailable }
                focus = focusedElement(in: application)
                if let focus, attribute(focus, kAXRoleAttribute) as? String != "AXWebArea" { break }
            }
        }
        guard let element = focus else { return .unavailable }
        AXUIElementSetMessagingTimeout(element, 0.15)
        guard !isSecure(element) else { return .secure }

        let role = attribute(element, kAXRoleAttribute) as? String
        let textRole = role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole
        let editable = attribute(element, "AXEditable") as? Bool
        guard attribute(element, kAXEnabledAttribute) as? Bool != false, editable != false else { return .unavailable }
        func writable(_ attribute: String) -> Bool {
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success
                && settable.boolValue
        }
        let direct = writable(kAXSelectedTextAttribute)
        let selection = selectedRange(in: element)
        let window = focusedWindow(in: application)
        let writableEditor = editable == true || (textRole && (direct || writable(kAXValueAttribute)))
        // Some chat hosts only expose a group or page, even when the editor has
        // focus. Require the app's enabled Paste command as a second signal.
        if !writableEditor {
            guard chatApp, window != nil, textRole || role == kAXGroupRole || role == "AXWebArea",
                  pasteEnabled(in: application) else { return .unavailable }
        }
        let route: Route
        if chatApp || selection == nil || !direct {
            guard window != nil else { return .unavailable }
            route = .paste
        } else {
            route = isWebField(element) ? .keyboard : .direct
        }
        return .available(InputTarget(pid: pid, application: application, window: window, element: element,
                                      selection: selection, route: route, requiresPasteMenu: !writableEditor))
    }

    private static func pasteEnabled(in app: AXUIElement) -> Bool {
        guard let bar = attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return false }
        func children(_ element: AXUIElement) -> [AXUIElement] {
            attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        for item in children(bar as! AXUIElement) {
            guard let name = attribute(item, kAXTitleAttribute) as? String,
                  ["Edit", "编辑", "編輯"].contains(name), let menu = children(item).first else { continue }
            return children(menu).contains {
                (attribute($0, kAXMenuItemCmdCharAttribute) as? String)?.lowercased() == "v"
                    && attribute($0, kAXMenuItemCmdModifiersAttribute) as? Int == 0
                    && attribute($0, kAXEnabledAttribute) as? Bool == true
            }
        }
        return false
    }

    private static func isWebField(_ element: AXUIElement) -> Bool {
        // Chromium can expose a perfectly writable AXTextArea dozens of groups
        // below AXWebArea. Inspect attribute names only, never their DOM values.
        var names: CFArray?
        if AXUIElementCopyAttributeNames(element, &names) == .success,
           let attributes = names as? [String],
           attributes.contains("AXDOMIdentifier") || attributes.contains("AXDOMClassList") {
            return true
        }

        // Some web views only advertise their role on an ancestor. Bound the
        // search by elapsed time so a slow target cannot delay the microphone.
        var current = element
        let deadline = ContinuousClock.now + .milliseconds(65)
        while ContinuousClock.now < deadline {
            guard let parent = attribute(current, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID(),
                  !CFEqual(current, parent) else { return false }
            current = parent as! AXUIElement
            let role = attribute(current, kAXRoleAttribute) as? String
            if role == "AXWebArea" { return true }
            if role == kAXWindowRole || role == kAXApplicationRole { break }
        }
        return false
    }

    func stillFocused() -> Bool {
        guard AXIsProcessTrusted(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let focused = Self.focusedElement(in: application)
        else { return false }
        if let window, Self.focusedWindow(in: application) != window { return false }
        return CFEqual(focused, element)
    }

    func canInsert() -> Bool {
        guard !IsSecureEventInputEnabled(), stillFocused(), !Self.isSecure(element),
              Self.attribute(element, kAXEnabledAttribute) as? Bool != false,
              Self.attribute(element, "AXEditable") as? Bool != false,
              !requiresPasteMenu || Self.pasteEnabled(in: application) else { return false }
        let range = Self.selectedRange(in: element)
        guard let selection else { return range == nil && window != nil }
        guard let current = range else { return false }
        return current.location == selection.location && current.length == selection.length
    }

    func insert(_ text: String, pasteboard: NSPasteboard? = nil, allowTemporaryPaste: Bool = true) async -> Insertion {
        guard !text.isEmpty, !Task.isCancelled, canInsert() else { return .notInserted }

        if route == .direct {
            let result = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
            if result == .success { return await confirmInsertion(length: text.utf16.count) }
            // Only an explicit refusal is safe to retry. A timeout may have committed the text.
            guard result == .attributeUnsupported || result == .notImplemented else { return .notInserted }
        }
        // Send a multiline edit as one paste. Never translate a line break into Return.
        let multiline = text.contains("\n")
        if route == .keyboard && multiline {
            let otherControls = CharacterSet.controlCharacters.union(.newlines).subtracting(CharacterSet(charactersIn: "\n"))
            guard !text.hasPrefix("\n"), !text.hasSuffix("\n"),
                  text.rangeOfCharacter(from: otherControls) == nil else { return .notInserted }
        }
        if route != .keyboard || multiline {
            guard allowTemporaryPaste else { return .notInserted }
            return await paste(text, board: pasteboard ?? .general)
        }

        // WebKit can acknowledge AXSelectedText without updating the DOM. Post
        // one Unicode edit only to the original process and never synthesize Return.
        guard text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              CGPreflightPostEventAccess(), let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
        else { return .notInserted }
        let units = Array(text.utf16)
        for event in [down, up] {
            event.flags = []
            units.withUnsafeBufferPointer {
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress)
            }
        }
        guard !Task.isCancelled, canInsert() else { return .notInserted }
        down.postToPid(pid)
        up.postToPid(pid)
        return await confirmInsertion(length: units.count)
    }

    private func paste(_ text: String, board: NSPasteboard) async -> Insertion {
        guard CGPreflightPostEventAccess(), let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false),
              let lease = TemporaryPaste(text, board: board) else { return .notInserted }
        defer { lease.restore() }
        down.flags = .maskCommand
        up.flags = .maskCommand
        guard !Task.isCancelled, canInsert(), lease.ownsClipboard else { return .notInserted }
        down.postToPid(pid)
        up.postToPid(pid)
        return await confirmInsertion(length: text.utf16.count, paste: lease)
    }

    private func confirmInsertion(length: Int, paste: TemporaryPaste? = nil) async -> Insertion {
        // Check only the caret offset. Never read the surrounding draft or
        // retry an ambiguous write, which could insert the same text twice.
        var unchanged = false
        // Some hosts fetch Paste asynchronously. Keep the temporary item for
        // up to ~770 ms, returning early on confirmation or a newer copy.
        let checks = paste == nil ? 10 : 22
        for _ in 0..<checks {
            do { try await Task.sleep(for: .milliseconds(35)) } catch { return .sent }
            guard !IsSecureEventInputEnabled(), stillFocused() else { return .sent }
            if let paste, !paste.ownsClipboard { return .sent }
            guard let selection, let range = Self.selectedRange(in: element) else {
                unchanged = false
                continue
            }
            if range.length == 0, range.location == selection.location + length { return .confirmed }
            unchanged = range.location == selection.location && range.length == selection.length
        }
        return unchanged ? .notInserted : .sent
    }

    private static func focusedElement(in application: AXUIElement) -> AXUIElement? {
        guard let value = attribute(application, kAXFocusedUIElementAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    private static func isSecure(_ element: AXUIElement) -> Bool {
        let role = attribute(element, kAXRoleAttribute) as? String
        let subrole = attribute(element, kAXSubroleAttribute) as? String
        return role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole
    }

    private static func selectedRange(in element: AXUIElement) -> CFRange? {
        guard let value = attribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue((value as! AXValue), .cfRange, &range),
              range.location >= 0, range.location != NSNotFound,
              range.length >= 0
        else { return nil }
        return range
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
