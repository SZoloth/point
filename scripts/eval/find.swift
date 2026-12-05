import AppKit
// find <App> <identifier-prefix> -> prints center x y
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
let app = NSWorkspace.shared.runningApplications.first { $0.localizedName == CommandLine.arguments[1] }!
let ax = AXUIElementCreateApplication(app.processIdentifier)
func walk(_ e: AXUIElement) -> AXUIElement? {
  if let id = attr(e, "AXIdentifier") as? String, id.hasPrefix(CommandLine.arguments[2] + "@") { return e }
  for k in (attr(e,"AXChildren") as? [AXUIElement]) ?? [] { if let f = walk(k) { return f } }; return nil }
for w in (attr(ax,"AXWindows") as? [AXUIElement]) ?? [] { if let e = walk(w) {
  var p = CGPoint.zero, s = CGSize.zero; AXValueGetValue(attr(e,"AXPosition") as! AXValue, .cgPoint, &p); AXValueGetValue(attr(e,"AXSize") as! AXValue, .cgSize, &s)
  print(Int(p.x + s.width/2), Int(p.y + s.height/2)); exit(0) } }
exit(1)
