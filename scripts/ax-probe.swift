import AppKit
import ApplicationServices

func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
    var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
}
func str(_ e: AXUIElement, _ a: String) -> String? {
    if let s = attr(e, a) as? String, !s.isEmpty { return s }; return nil
}
let interactive: Set<String> = ["AXButton","AXCheckBox","AXTextField","AXTextArea","AXLink","AXMenuButton","AXPopUpButton","AXRadioButton","AXSlider","AXCell","AXRow","AXStaticText","AXImage","AXTab","AXComboBox","AXSearchField","AXHeading"]
let names = CommandLine.arguments.dropFirst()
for name in names {
    guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else { print("\(name): not running"); continue }
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    Thread.sleep(forTimeInterval: 2.5)
    let wins = (attr(ax, "AXWindows") as? [AXUIElement]) ?? []
    print("  windows:", wins.count, wins.map { str($0, "AXTitle") ?? "-" }); guard let win = wins.max(by: { ((attr($0, "AXChildren") as? [AXUIElement])?.count ?? 0) < ((attr($1, "AXChildren") as? [AXUIElement])?.count ?? 0) }) else { print("\(name): no windows"); continue }
    var total = 0, inter = 0, labelled = 0, withId = 0, dom = 0, domClass = 0
    var samples: [String] = []
    var stack: [(AXUIElement, Int)] = [(win, 0)]
    let t0 = Date()
    while let (e, d) = stack.popLast(), total < 4000 {
        total += 1
        let role = str(e, "AXRole") ?? "?"
        let id = str(e, "AXIdentifier") ?? str(e, "AXDOMIdentifier")
        let label = str(e, "AXTitle") ?? str(e, "AXDescription") ?? (attr(e, "AXValue") as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(30)) }
        if str(e, "AXDOMIdentifier") != nil { dom += 1 }
        if let c = attr(e, "AXDOMClassList") as? [String], !c.isEmpty { domClass += 1 }
        if interactive.contains(role) {
            inter += 1
            if id != nil || label != nil { labelled += 1 }
            if id != nil { withId += 1 }
            if samples.count < 3 && (id != nil) { samples.append("\(role) id=\(id!) label=\(label ?? "-")") }
        }
        if d < 60, let kids = attr(e, "AXChildren") as? [AXUIElement] { for k in kids { stack.append((k, d+1)) } }
    }
    let ms = Int(Date().timeIntervalSince(t0)*1000)
    let pct = inter == 0 ? 0 : labelled*100/inter
    print(String(format: "%-10@ nodes=%4d interactive=%4d labelled=%3d%% withId=%4d domId=%4d domClass=%4d walk=%dms", name as NSString, total, inter, pct, withId, dom, domClass, ms))
    for s in samples { print("     ", s) }
}
