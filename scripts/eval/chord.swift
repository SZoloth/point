import AppKit
// chord <keycode>: presses ⌥⇧+key with real modifier key events, as a person would
let src = CGEventSource(stateID: .hidSystemState)
let k = CGKeyCode(CommandLine.arguments[1])!
let opt: CGKeyCode = 58, shift: CGKeyCode = 56
func post(_ key: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
    let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)!
    e.flags = flags
    e.post(tap: .cghidEventTap)
    usleep(20000)
}
post(opt, true, .maskAlternate); post(shift, true, [.maskAlternate, .maskShift])
post(k, true, [.maskAlternate, .maskShift]); post(k, false, [.maskAlternate, .maskShift])
post(shift, false, .maskAlternate); post(opt, false, [])
