import Carbon
import CoreGraphics

@main
struct MacShortcutProbe {
    static func main() {
        var press = FunctionKeyPress.idle
        let fn = CGEventFlags.maskSecondaryFn
        func event(_ type: CGEventType, _ code: Int, _ flags: CGEventFlags) -> Bool {
            let input = CGEvent(source: nil)!
            input.type = type
            input.flags = flags
            input.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
            return press.handle(type, event: input)
        }
        func flags(_ code: Int, _ modifiers: CGEventFlags) -> Bool {
            event(.flagsChanged, code, modifiers)
        }

        precondition(!flags(kVK_Function, []))
        for _ in 0..<2 {
            precondition(!flags(kVK_Function, fn))
            precondition(!flags(kVK_Function, fn))
            precondition(flags(kVK_Function, []))
            precondition(!flags(kVK_Function, []))
        }
        print("Passed: one action per complete Fn tap")
        for key in [kVK_Space, kVK_LeftArrow, kVK_ForwardDelete, kVK_F1, kVK_F12, kVK_ANSI_E] {
            precondition(!flags(kVK_Function, fn))
            precondition(!event(.keyDown, key, fn))
            precondition(!flags(kVK_Function, []))
        }
        precondition(!flags(kVK_Function, fn))
        precondition(!event(CGEventType(rawValue: 14)!, 0, fn))
        precondition(!flags(kVK_Function, []))
        precondition(!event(.keyDown, kVK_UpArrow, fn))
        precondition(!flags(kVK_Function, []))
        print("Passed: Fn chords, media keys and unpaired releases ignored")
        for mod in [CGEventFlags.maskShift, .maskControl, .maskCommand, .maskAlternate] {
            precondition(!flags(kVK_Function, fn.union(mod)))
            precondition(!flags(kVK_Function, mod))
            precondition(!flags(kVK_Function, fn))
            precondition(!flags(kVK_Shift, fn.union(mod)))
            precondition(!flags(kVK_Shift, fn))
            precondition(!flags(kVK_Function, fn))
            precondition(!flags(kVK_Function, []))
        }
        precondition(!flags(kVK_Function, [fn, .maskAlphaShift]))
        precondition(flags(kVK_Function, .maskAlphaShift))
        print("Passed: either modifier order ignored and Caps Lock allowed")
    }
}
