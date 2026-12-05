import AppKit
let a = CommandLine.arguments
// The session source: keycode-only presses (Return, Esc, Delete) posted from the HID source were not delivered in testing.
let src = CGEventSource(stateID: .combinedSessionState)
func pt() -> CGPoint { CGPoint(x: Double(a[2])!, y: Double(a[3])!) }
switch a[1] {
case "move": CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: pt(), mouseButton: .left)?.post(tap: .cghidEventTap)
case "click":
  CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: pt(), mouseButton: .left)?.post(tap: .cghidEventTap); usleep(150000)
  CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt(), mouseButton: .left)?.post(tap: .cghidEventTap); usleep(60000)
  CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: pt(), mouseButton: .left)?.post(tap: .cghidEventTap)
case "type":
  for ch in a[2].utf16 { let d = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true)!; var c = ch; d.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c); d.post(tap: .cghidEventTap)
    let u = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)!; u.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c); u.post(tap: .cghidEventTap); usleep(15000) }
case "key": // keycode [flags]
  let k = CGKeyCode(a[2])!; let f = a.count > 3 ? CGEventFlags(rawValue: UInt64(a[3])!) : []
  let d = CGEvent(keyboardEventSource: src, virtualKey: k, keyDown: true)!; d.flags = f; d.post(tap: .cgSessionEventTap); usleep(40000)
  let u = CGEvent(keyboardEventSource: src, virtualKey: k, keyDown: false)!; u.flags = f; u.post(tap: .cgSessionEventTap)
default: break
}
