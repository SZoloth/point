import AppKit
import ApplicationServices
import CryptoKit
import PointCore

/// Everything Point learns about one on-screen element from the accessibility API.
public struct CapturedElement: Sendable {
    public var native: NativeContext
    public var path: String
    public var url: String
    public var domClasses: [String]
    public var domId: String?
    public var nearbyText: String?
    public var nearbyElements: String?
    public var sourceFile: String?
    public var selectedText: String?
}

public enum Inspector {
    /// Roles that are layout, not content. Hits on these climb to a labelled ancestor.
    static let containerRoles: Set<String> = ["AXGroup", "AXUnknown", "AXLayoutArea", "AXSplitGroup", "AXScrollArea", "AXLayoutItem"]

    public static var isTrusted: Bool { AXIsProcessTrusted() }

    public static func requestTrust() {
        if !isTrusted { clearStaleGrant("Accessibility") }
        let key = "AXTrustedCheckOptionPrompt"
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// A Screen Recording grant only applies after Point reopens, so `clearingStale` is only safe when
    /// Point has reopened since it last asked: by then a working grant would already show.
    public static func requestScreenRecording(clearingStale: Bool = false) {
        if clearingStale, !CGPreflightScreenCaptureAccess() { clearStaleGrant("ScreenCapture") }
        _ = CGRequestScreenCaptureAccess()
    }

    /// Removes this app's entry for a privacy service before asking again. An entry left by an
    /// earlier build with a different signature shows as allowed in System Settings but doesn't
    /// apply to this build, and while it exists macOS won't ask again.
    public static func clearStaleGrant(_ service: String) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", service, id]
        reset.standardOutput = FileHandle.nullDevice
        reset.standardError = FileHandle.nullDevice
        try? reset.run()
        reset.waitUntilExit()
    }

    /// The topmost window under a screen point (top-left origin), skipping windows owned by `excluding`.
    public static func windowOwner(at point: CGPoint, excluding pid: pid_t = getpid()) -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            guard let owner = w[kCGWindowOwnerPID as String] as? pid_t, owner != pid,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if r.contains(point) { return owner }
        }
        return nil
    }

    /// Hit-tests inside the app that owns the window under `point`, so Point's own overlay is never the answer.
    public static func element(at point: CGPoint, excluding pid: pid_t = getpid()) -> AXUIElement? {
        guard let owner = windowOwner(at: point, excluding: pid) else { return nil }
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.25)
        enableWebAccessibility(app)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, let hit else { return nil }
        return meaningful(hit)
    }

    /// Chromium and Electron build their accessibility tree only when asked.
    public static func enableWebAccessibility(_ app: AXUIElement) {
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// Climbs from a bare layout container to the nearest ancestor a person would call "the element".
    static func meaningful(_ e: AXUIElement) -> AXUIElement {
        var current = e
        for _ in 0..<4 {
            let role = string(current, kAXRoleAttribute) ?? ""
            if !containerRoles.contains(role) || hasName(current) { return current }
            guard let parent = element(current, kAXParentAttribute), string(parent, kAXRoleAttribute) != "AXWindow" else { return current }
            current = parent
        }
        return current
    }

    /// A short human name for the hover chip: "Button “Save”".
    public static func shortName(_ e: AXUIElement) -> String {
        let role = (string(e, kAXRoleDescriptionAttribute) ?? string(e, kAXRoleAttribute) ?? "element").capitalized
        let name = string(e, kAXTitleAttribute) ?? string(e, kAXDescriptionAttribute) ?? stringValue(e)
            ?? string(e, kAXIdentifierAttribute).map(SourceTag.stripped)
        guard let name else { return role }
        return "\(role) “\(name.prefix(48))”"
    }

    /// The PointSource location of `e` or its nearest tagged ancestor, without describing the whole element.
    public static func sourceTag(near e: AXUIElement) -> String? {
        var current: AXUIElement? = e
        for _ in 0..<6 {
            guard let c = current else { return nil }
            if let tag = string(c, kAXIdentifierAttribute).flatMap(SourceTag.parse) { return tag }
            current = element(c, kAXParentAttribute)
        }
        return nil
    }

    /// What the hover guess needs about the element under the pointer: the address of the web page it sits in,
    /// and its app's process. It climbs only until it meets a web area, so a native app costs a few attribute reads.
    /// The address is not sanitized: it is read for one decision and never stored or sent.
    public static func hoverContext(of e: AXUIElement) -> (pageURL: String?, pid: pid_t?) {
        var pid: pid_t = 0
        AXUIElementGetPid(e, &pid)
        var cursor = e
        for _ in 0..<64 {
            let role = string(cursor, kAXRoleAttribute)
            if role == "AXWebArea" {
                return ((value(cursor, kAXURLAttribute) as? URL)?.absoluteString, pid > 0 ? pid : nil)
            }
            // A page sits inside its window, so there is nothing to find above one.
            if role == "AXWindow" { break }
            guard let parent = element(cursor, kAXParentAttribute) else { break }
            cursor = parent
        }
        return (nil, pid > 0 ? pid : nil)
    }

    public static func frame(of e: AXUIElement) -> CGRect? {
        guard let posV = value(e, kAXPositionAttribute), let sizeV = value(e, kAXSizeAttribute),
              CFGetTypeID(posV) == AXValueGetTypeID(), CFGetTypeID(sizeV) == AXValueGetTypeID() else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(posV as! AXValue, .cgPoint, &pos), AXValueGetValue(sizeV as! AXValue, .cgSize, &size) else { return nil }
        let r = CGRect(origin: pos, size: size)
        guard [r.minX, r.minY, r.width, r.height].allSatisfy(\.isFinite) else { return nil }
        return r
    }

    public static func describe(_ e: AXUIElement) -> CapturedElement {
        var pid: pid_t = 0
        AXUIElementGetPid(e, &pid)
        let app = NSRunningApplication(processIdentifier: pid)
        let role = string(e, kAXRoleAttribute) ?? "AXUnknown"
        var n = NativeContext(appName: app?.localizedName ?? "Unknown", role: role)
        n.bundleId = app?.bundleIdentifier
        n.pid = pid
        n.subrole = string(e, kAXSubroleAttribute)
        n.identifier = string(e, kAXIdentifierAttribute)
        n.title = string(e, kAXTitleAttribute)
        n.label = string(e, kAXDescriptionAttribute) ?? n.title ?? titleFromUIElement(e)
        n.value = stringValue(e).map { String($0.prefix(200)) }
        n.screenFrame = frame(of: e).map(Rect.init)
        n.framework = app.map(framework)

        var chain: [AXUIElement] = [e]
        var cursor = e
        while let parent = element(cursor, kAXParentAttribute), chain.count < 64 {
            chain.append(parent)
            if string(parent, kAXRoleAttribute) == "AXApplication" { break }
            cursor = parent
        }
        chain.reverse()
        if let window = chain.first(where: { string($0, kAXRoleAttribute) == "AXWindow" }) {
            n.windowTitle = string(window, kAXTitleAttribute)
            n.windowFrame = frame(of: window).map(Rect.init)
        }
        n.indexPath = indexPath(chain)

        let source = chain.reversed().lazy.compactMap { string($0, kAXIdentifierAttribute).flatMap(SourceTag.parse) }.first
        let webArea = chain.last { string($0, kAXRoleAttribute) == "AXWebArea" }
        let rawURL = webArea.flatMap { (value($0, kAXURLAttribute) as? URL)?.absoluteString }
            ?? chain.first.flatMap { (value($0, kAXDocumentAttribute) as? String) }
        let pageURL = rawURL.map(sanitizedURL)
        n.pageKey = rawURL.flatMap(pageKey)
        let url = pageURL ?? "app://\(n.bundleId ?? n.appName)/\((n.windowTitle ?? "window").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "window")"
        if let shown = n.identifier, SourceTag.parse(shown) != nil { n.identifier = SourceTag.stripped(shown) }

        return CapturedElement(
            native: n,
            path: chain.dropFirst().map(segment).joined(separator: " > "),
            url: url,
            domClasses: (value(e, "AXDOMClassList") as? [String]) ?? [],
            domId: string(e, "AXDOMIdentifier"),
            nearbyText: nearbyText(e),
            nearbyElements: siblings(e),
            sourceFile: source,
            selectedText: selectedText(for: e, chain: chain, pid: pid)
        )
    }

    /// Builds an AFS annotation for a captured element.
    public static func annotation(for c: CapturedElement, comment: String, at point: CGPoint) -> Annotation {
        let n = c.native
        let win = n.windowFrame?.cg ?? .zero
        var a = Annotation(
            comment: comment,
            elementPath: c.path,
            x: win.width > 0 ? ((point.x - win.minX) / win.width * 100).rounded(toPlaces: 2) : 0,
            y: (point.y - win.minY).rounded(toPlaces: 1),
            element: c.domId != nil || !c.domClasses.isEmpty ? (n.subrole ?? n.role) : n.role
        )
        a.url = c.url
        if let f = n.screenFrame?.cg {
            a.boundingBox = Rect(x: f.minX - win.minX, y: f.minY - win.minY, width: f.width, height: f.height)
        }
        a.cssClasses = c.domClasses.isEmpty ? nil : c.domClasses.joined(separator: " ")
        a.sourceFile = c.sourceFile
        a.accessibility = ["role=\(n.role)", n.subrole.map { "subrole=\($0)" }, n.label.map { "label=\($0)" }, n.identifier.map { "identifier=\($0)" }]
            .compactMap { $0 }.joined(separator: ", ")
        a.nearbyText = c.nearbyText
        a.selectedText = c.selectedText
        a.nearbyElements = c.nearbyElements
        a.fullPath = c.path
        var attrs: [String: String] = [:]
        if let id = n.identifier { attrs["accessibilityIdentifier"] = id }
        if let id = c.domId { attrs["id"] = id }
        a.attributes = attrs.isEmpty ? nil : attrs
        a.kind = .feedback
        a.native = n
        return a
    }

    /// The element path alone, as `describe` would give it, without reading anything else.
    public static func path(of e: AXUIElement) -> String {
        var chain: [AXUIElement] = [e]
        var cursor = e
        while let parent = element(cursor, kAXParentAttribute), chain.count < 64 {
            chain.append(parent)
            if string(parent, kAXRoleAttribute) == "AXApplication" { break }
            cursor = parent
        }
        return chain.reversed().dropFirst().map(segment).joined(separator: " > ")
    }

    /// The smallest element that holds all of `region` (top-left global points): where a drag selection lives.
    public static func container(of region: CGRect, excluding pid: pid_t = getpid()) -> AXUIElement? {
        guard var e = element(at: CGPoint(x: region.midX, y: region.midY), excluding: pid) else { return nil }
        for _ in 0..<32 {
            if let f = frame(of: e), f.insetBy(dx: -1, dy: -1).contains(region) { return e }
            guard let parent = element(e, kAXParentAttribute), string(parent, kAXRoleAttribute) != "AXApplication" else { return e }
            e = parent
        }
        return e
    }

    /// The elements a drag over `region` selects: breadth first under `container`, every element whose frame lies
    /// inside the region and that a person would name (not a bare layout group), without descending into the ones
    /// taken. At most `limit`, stopping at `deadline`. `complete` is false when it stopped before looking everywhere.
    public static func members(of container: AXUIElement, in region: CGRect, limit: Int = 20, deadline: Date = .distantFuture) -> (elements: [AXUIElement], complete: Bool) {
        var found: [AXUIElement] = []
        AXUIElementSetMessagingTimeout(container, 0.1)
        var queue = (value(container, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        var visited = 0
        let slack = region.insetBy(dx: -2, dy: -2)
        while !queue.isEmpty, found.count < limit, visited < 600, Date() < deadline {
            let c = queue.removeFirst()
            visited += 1
            AXUIElementSetMessagingTimeout(c, 0.1)
            guard let f = frame(of: c), f.width > 0, f.height > 0, f.intersects(region) else { continue }
            let role = string(c, kAXRoleAttribute) ?? ""
            let kids = (value(c, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            let named = !containerRoles.contains(role) || hasName(c)
            if slack.contains(f), named || kids.isEmpty {
                found.append(c)
            } else {
                queue.append(contentsOf: kids)
            }
        }
        return (found, queue.isEmpty)
    }

    /// Up to `limit` elements inside `e`, breadth first, as role and frame relative to `e`'s own: what an agent needs to
    /// work out spacing. Names and values are never read, so private text can't leave with a pull. Stops at `deadline`.
    public static func children(of e: AXUIElement, within bounds: CGRect, limit: Int = 40, deadline: Date = .distantFuture) -> [PullChild] {
        var found: [PullChild] = []
        AXUIElementSetMessagingTimeout(e, 0.1)
        var queue = (value(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        var visited = 0
        while !queue.isEmpty, found.count < limit, visited < 400, Date() < deadline {
            let c = queue.removeFirst()
            visited += 1
            AXUIElementSetMessagingTimeout(c, 0.1)
            if isSecure(c) { continue }
            let grandchildren = (value(c, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            if grandchildren.count + queue.count < 400 { queue.append(contentsOf: grandchildren) }
            guard let f = frame(of: c), f.width > 0, f.height > 0, f.intersects(bounds) else { continue }
            found.append(PullChild(
                role: Pull.safeRole(string(c, kAXRoleAttribute)),
                frame: Rect(x: f.minX - bounds.minX, y: f.minY - bounds.minY, width: f.width, height: f.height)))
        }
        return found
    }

    /// "Button", "Link", "Group": the element's kind and nothing it says. Even a short title can be private
    /// (a link's title in a mail app is a subject line), so a pull's label never carries one; the intent says what it is.
    public static func pullName(_ e: AXUIElement) -> String {
        Pull.roleName(string(e, kAXRoleAttribute))
    }

    // MARK: Helpers

    /// Text the person had selected in the element they clicked or in a focused field inside it.
    /// A focused ancestor (a whole web page, say) counts only when its selection is text the clicked element shows,
    /// so a note never quotes a selection from somewhere else. Secure fields are never read.
    static func selectedText(for e: AXUIElement, chain: [AXUIElement], pid: pid_t) -> String? {
        // Optional context: every object asked here gets a short timeout, so a stalled app can't hold up the note editor.
        for x in chain { AXUIElementSetMessagingTimeout(x, 0.1) }
        AXUIElementSetMessagingTimeout(e, 0.1)
        if chain.contains(where: isSecure) { return nil }
        if let own = selection(of: e) { return own }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let focused = element(app, kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(focused, 0.1)
        guard !isSecure(focused) else { return nil }
        if chain.contains(where: { CFEqual($0, focused) }) {
            // Compare before cutting, so a long selection still matches the text it came from.
            guard let raw = string(focused, kAXSelectedTextAttribute) else { return nil }
            let shown = [stringValue(e), string(e, kAXTitleAttribute), string(e, kAXDescriptionAttribute)].compactMap { $0 }
            return shown.contains { $0.contains(raw) } ? cleanSelection(raw) : nil
        }
        var up = element(focused, kAXParentAttribute)
        for _ in 0..<16 {
            guard let u = up else { return nil }
            AXUIElementSetMessagingTimeout(u, 0.1)
            if CFEqual(u, e) { return selection(of: focused) }
            if isSecure(u) { return nil }
            up = element(u, kAXParentAttribute)
        }
        return nil
    }

    static func selection(of e: AXUIElement) -> String? {
        string(e, kAXSelectedTextAttribute).flatMap(cleanSelection)
    }

    static func cleanSelection(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return t.count > 500 ? String(t.prefix(500)) + "…" : t
    }

    static func segment(_ e: AXUIElement) -> String {
        let role = string(e, kAXRoleAttribute) ?? "?"
        if let id = string(e, kAXIdentifierAttribute) { return "\(role)#\(SourceTag.stripped(id))" }
        let classes = ((value(e, "AXDOMClassList") as? [String]) ?? []).prefix(3).map { "." + $0 }.joined()
        if let id = string(e, "AXDOMIdentifier") { return "\(role)#\(id)\(classes)" }
        if !classes.isEmpty { return role + classes }
        if let name = string(e, kAXTitleAttribute) ?? string(e, kAXDescriptionAttribute) {
            return "\(role)[\"\(name.prefix(40))\"]"
        }
        return role
    }

    static func indexPath(_ chain: [AXUIElement]) -> [Int] {
        var path: [Int] = []
        for (parent, child) in zip(chain, chain.dropFirst()) {
            let kids = (value(parent, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            path.append(kids.firstIndex { CFEqual($0, child) } ?? -1)
        }
        return path
    }

    static func nearbyText(_ e: AXUIElement) -> String? {
        var texts: [String] = []
        func collect(_ x: AXUIElement, depth: Int) {
            guard depth < 4, texts.count < 8, !isSecure(x) else { return }
            if let s = stringValue(x) ?? string(x, kAXTitleAttribute) ?? string(x, kAXDescriptionAttribute) {
                let t = String(s.prefix(80))
                if !texts.contains(where: { $0.hasPrefix(t) || t.hasPrefix($0) }) { texts.append(t) }
            }
            for k in (value(x, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { collect(k, depth: depth + 1) }
        }
        collect(e, depth: 0)
        if texts.isEmpty, let parent = element(e, kAXParentAttribute) { collect(parent, depth: 1) }
        return texts.isEmpty ? nil : texts.joined(separator: " · ")
    }

    static func siblings(_ e: AXUIElement) -> String? {
        guard let parent = element(e, kAXParentAttribute),
              let kids = value(parent, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        let names = kids.filter { !CFEqual($0, e) }.prefix(6).map(segment)
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    static func hasName(_ e: AXUIElement) -> Bool {
        string(e, kAXIdentifierAttribute) != nil || string(e, kAXTitleAttribute) != nil
            || string(e, kAXDescriptionAttribute) != nil || string(e, "AXDOMIdentifier") != nil
    }

    static func titleFromUIElement(_ e: AXUIElement) -> String? {
        element(e, kAXTitleUIElementAttribute).flatMap(stringValue)
    }

    static func framework(_ app: NSRunningApplication) -> String {
        guard let url = app.bundleURL else { return "unknown" }
        let fw = url.appendingPathComponent("Contents/Frameworks")
        let items = (try? FileManager.default.contentsOfDirectory(atPath: fw.path)) ?? []
        if items.contains("Electron Framework.framework") { return "Electron" }
        if items.contains(where: { $0.hasPrefix("Chromium") || $0.contains("Chrome Framework") }) { return "Chromium" }
        return "AppKit/SwiftUI"
    }

    static func value(_ e: AXUIElement, _ attr: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success ? v : nil
    }

    static func string(_ e: AXUIElement, _ attr: String) -> String? {
        guard let s = value(e, attr) as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// A password box, or anything the app calls secure. Its value is never read, and neither is anything nested in it.
    public static func isSecure(role: String?, subrole: String?, roleDescription: String?) -> Bool {
        [role, subrole, roleDescription].contains { $0?.lowercased().contains("secure") == true }
    }

    static func isSecure(_ e: AXUIElement) -> Bool {
        isSecure(role: string(e, kAXRoleAttribute), subrole: string(e, kAXSubroleAttribute), roleDescription: string(e, kAXRoleDescriptionAttribute))
    }

    /// A web address without what can carry a secret: the query, any user:password, and the fragment,
    /// except a route fragment like `#/billing` (minus its own query), so pages of a hash-routed site stay apart.
    /// Pages that differ only by query keep separate sessions through `pageKey`.
    public static func sanitizedURL(_ raw: String) -> String {
        guard var parts = URLComponents(string: raw), let scheme = parts.scheme, scheme != "app" else { return raw }
        let fragment = parts.fragment
        parts.query = nil
        parts.fragment = nil
        if let fragment, fragment.hasPrefix("/") || fragment.hasPrefix("!/") {
            parts.fragment = String(fragment.prefix { $0 != "?" })
        }
        parts.user = nil
        parts.password = nil
        return parts.string ?? raw
    }

    /// SHA-256 (hex) of the full address, only when `sanitizedURL` removed something from it.
    /// It keeps pages that differ only by query in separate sessions without storing the query.
    public static func pageKey(_ raw: String) -> String? {
        guard sanitizedURL(raw) != raw else { return nil }
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func stringValue(_ e: AXUIElement) -> String? {
        guard !isSecure(e) else { return nil }
        if let s = string(e, kAXValueAttribute) { return s }
        if let a = value(e, kAXValueAttribute) as? NSAttributedString, !a.string.isEmpty { return a.string }
        return nil
    }

    static func element(_ e: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let v = value(e, attr), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
}

/// The identifier convention PointSource writes: "<your id>@<absolute path>:<line>".
public enum SourceTag {
    public static func make(id: String?, file: String, line: Int) -> String {
        "\(id ?? "")@\(file):\(line)"
    }

    public static func parse(_ identifier: String) -> String? {
        guard let at = identifier.lastIndex(of: "@") else { return nil }
        let loc = identifier[identifier.index(after: at)...]
        guard let colon = loc.lastIndex(of: ":"), loc[..<colon].hasSuffix(".swift"), Int(loc[loc.index(after: colon)...]) != nil else { return nil }
        return String(loc)
    }

    public static func stripped(_ identifier: String) -> String {
        guard parse(identifier) != nil, let at = identifier.lastIndex(of: "@") else { return identifier }
        let base = String(identifier[..<at])
        return base.isEmpty ? identifier : base
    }
}

extension Rect {
    init(_ r: CGRect) { self.init(x: r.minX, y: r.minY, width: r.width, height: r.height) }
    var cg: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

extension Double {
    func rounded(toPlaces p: Int) -> Double {
        let m = pow(10, Double(p))
        return (self * m).rounded() / m
    }
}
