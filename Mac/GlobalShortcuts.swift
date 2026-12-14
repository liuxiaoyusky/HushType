import Carbon
import ApplicationServices

// Only a complete, unmodified Fn press counts. We never inspect the characters
// or key codes of ordinary typing, just whether a different key was pressed.
enum FunctionKeyPress {
    case idle, pressed, chord

    mutating func handle(_ type: CGEventType, event: CGEvent) -> Bool {
        guard type == .flagsChanged,
              event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Function) else {
            if self == .pressed { self = .chord }
            return false
        }
        let otherKeys: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
        let alone = event.flags.intersection(otherKeys).isEmpty
        if event.flags.contains(.maskSecondaryFn) {
            if self == .idle { self = alone ? .pressed : .chord }
            return false
        }
        defer { self = .idle }
        return self == .pressed && alone
    }
}

@MainActor
final class GlobalShortcuts {
    private static let signature: OSType = 0x48555348
    private var handler: EventHandlerRef?
    private var toggleKey: EventHotKeyRef?
    private var reinsertKey: EventHotKeyRef?
    var canReinsert: Bool { reinsertKey != nil }
    private var escapeKey: EventHotKeyRef?
    private var functionTap: CFMachPort?
    private var functionSource: CFRunLoopSource?
    private var functionPress = FunctionKeyPress.idle
    private let toggle: () -> Void
    private let cancel: () -> Void
    private let reinsert: () -> Void

    init(toggle: @escaping () -> Void, cancel: @escaping () -> Void, reinsert: @escaping () -> Void) {
        self.toggle = toggle
        self.cancel = cancel
        self.reinsert = reinsert
    }

    func install() -> Bool {
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &key
            )
            guard status == noErr, key.signature == 0x48555348 else { return OSStatus(eventNotHandledErr) }
            let shortcuts = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
            let id = key.id
            let released = GetEventKind(event) == kEventHotKeyReleased
            Task { @MainActor in
                if id == 1 && !released { shortcuts.toggle() }
                if id == 2 && !released { shortcuts.cancel() }
                if id == 3 && released { shortcuts.reinsert() }
            }
            return noErr
        }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }
        _ = register(UInt32(kVK_ANSI_V), modifiers: UInt32(controlKey | optionKey), id: 3, key: &reinsertKey)
        return register(UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), id: 1, key: &toggleKey)
    }

    func installFunctionKey() -> Bool {
        if let functionTap { return CGEvent.tapIsEnabled(tap: functionTap) }
        guard AXIsProcessTrusted() else { return false }
        // Media keys can arrive as NX_SYSDEFINED instead of keyDown.
        let mask = (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
            | (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << 14)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: { _, type, event, context in
                if let context {
                    let shortcuts = Unmanaged<GlobalShortcuts>.fromOpaque(context).takeUnretainedValue()
                    MainActor.assumeIsolated { shortcuts.handleFunctionKey(type, event: event) }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        functionTap = tap
        functionSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return CGEvent.tapIsEnabled(tap: tap)
    }

    private func handleFunctionKey(_ type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            functionPress = .idle
            if let functionTap { CGEvent.tapEnable(tap: functionTap, enable: true) }
            return
        }
        guard functionPress.handle(type, event: event) else { return }
        Task { @MainActor [weak self] in self?.toggle() }
    }

    func captureEscape(_ enabled: Bool) -> Bool {
        if enabled, handler != nil {
            if escapeKey != nil { return true }
            return register(UInt32(kVK_Escape), modifiers: 0, id: 2, key: &escapeKey)
        }
        if let escapeKey { UnregisterEventHotKey(escapeKey) }
        escapeKey = nil
        return !enabled
    }

    func uninstall() {
        _ = captureEscape(false)
        if let functionSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), functionSource, .commonModes) }
        if let functionTap { CFMachPortInvalidate(functionTap) }
        functionSource = nil
        functionTap = nil
        functionPress = .idle
        if let toggleKey { UnregisterEventHotKey(toggleKey) }
        if let reinsertKey { UnregisterEventHotKey(reinsertKey) }
        reinsertKey = nil
        if let handler { RemoveEventHandler(handler) }
        toggleKey = nil
        handler = nil
    }

    private func register(_ code: UInt32, modifiers: UInt32, id: UInt32, key: inout EventHotKeyRef?) -> Bool {
        RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: Self.signature, id: id),
                            GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &key) == noErr
    }
}
