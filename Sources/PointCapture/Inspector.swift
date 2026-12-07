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

    /// The processes already asked to build their web accessibility tree.
    /// Captures hit-test off the main thread too, hence the lock.
    nonisolated(unsafe) private static var webEnabled = Set<pid_t>()
    private static let webEnabledLock = NSLock()

    /// Every accessibility call without its own limit gives up after this long, so an app that has stopped answering
    /// costs the hover a moment instead of the system's six seconds per call. Calls that set their own limit keep it.
    public static func limitWaits(to seconds: Float = 0.5) {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), seconds)
    }

    /// Most elements a hit chain holds, from the hit outward.
    public static let chainLimit = 24

    /// The raw accessibility hit under `point`, inside the app that owns the window there, so Point's own overlay
    /// is never the answer. Nothing climbs or filters it.
    public static func rawHit(at point: CGPoint, excluding pid: pid_t = getpid()) -> AXUIElement? {
        guard let owner = windowOwner(at: point, excluding: pid) else { return nil }
        let app = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(app, 0.25)
        // Once per process is enough; the hover runs this every 30 ms.
        if !webEnabledLock.withLock({ webEnabled.contains(owner) }) {
            // Only an app that said yes is skipped from then on; anything else is asked again next time, as before.
            if enableWebAccessibility(app) == .success { webEnabledLock.withLock { _ = webEnabled.insert(owner) } }
        }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        return hit
    }

    /// The raw hit under `point` and its parents up to, not including, the window: `elements[0]` is the hit.
    /// `nodes` describe the same elements for `HitPath`. Empty when nothing is there.
    public static func hitChain(at point: CGPoint, excluding pid: pid_t = getpid(), limit: Int = chainLimit) -> (elements: [AXUIElement], nodes: [HitNode]) {
        guard let hit = rawHit(at: point, excluding: pid) else { return ([], []) }
        return ancestry(of: hit, limit: limit)
    }

    /// `e` and its parents up to, not including, the window (or the app), at most `limit` of them.
    /// When `e` is itself the window, the chain is just `e`. `ownText: false` skips the value reads that
    /// `HitNode.hasOwnText` needs, for a caller that never looks at it. `stopAt` ends the climb at the first node it accepts.
    public static func ancestry(of e: AXUIElement, limit: Int = chainLimit, ownText: Bool = true, stopAt: ((HitNode) -> Bool)? = nil) -> (elements: [AXUIElement], nodes: [HitNode]) {
        var elements: [AXUIElement] = []
        var reads: [NodeRead] = []
        var current = e
        var read = readNode(e)
        while true {
            elements.append(current)
            reads.append(read)
            if let stopAt, stopAt(hitNode(read, of: current, readText: false)) { break }
            guard elements.count < limit, let parent = read.parent else { break }
            let parentRead = readNode(parent)
            if parentRead.role == "AXWindow" || parentRead.role == "AXApplication" { break }
            current = parent
            read = parentRead
        }
        // Nothing inside a secure element is asked for its value, so read from the outside in.
        var nodes: [HitNode] = []
        var insideSecure = false
        for i in elements.indices.reversed() {
            nodes.append(hitNode(reads[i], of: elements[i], readText: ownText && !insideSecure))
            insideSecure = insideSecure || reads[i].isSecure
        }
        return (elements, nodes.reversed())
    }

    /// The element a person would call "the element" under `point`: the default pick of its hit chain.
    /// The climb stops at the first node the pick accepts, and no values are read.
    public static func element(at point: CGPoint, excluding pid: pid_t = getpid()) -> AXUIElement? {
        guard let hit = rawHit(at: point, excluding: pid) else { return nil }
        let chain = ancestry(of: hit, limit: HitPath.defaultReach, ownText: false, stopAt: HitPath.isDefaultPick)
        return chain.elements[HitPath.defaultIndex(chain.nodes)]
    }

    /// Every element in `window` whose frame holds `point`, deepest first and, among elements at one depth,
    /// the later sibling (the one drawn on top) first. It descends only into children that hold the point,
    /// looks at no more than `limit` elements and stops at `deadline`, keeping what it found.
    public static func pierceCandidates(at point: CGPoint, in window: AXUIElement, deadline: Date, limit: Int = 300) -> (elements: [AXUIElement], nodes: [HitNode]) {
        struct Found { var element: AXUIElement; var node: HitNode; var depth: Int; var order: Int }
        var found: [Found] = []
        var looked = 0
        func walk(_ parent: AXUIElement, depth: Int) {
            guard looked < limit, Date() < deadline else { return }
            AXUIElementSetMessagingTimeout(parent, Float(min(0.1, max(0.01, deadline.timeIntervalSinceNow))))
            for child in (value(parent, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                guard looked < limit, Date() < deadline else { return }
                looked += 1
                AXUIElementSetMessagingTimeout(child, Float(min(0.1, max(0.01, deadline.timeIntervalSinceNow))))
                let read = readNode(child)
                guard read.frame.contains(point) else { continue }
                found.append(Found(element: child, node: hitNode(read, of: child, readText: true), depth: depth, order: found.count))
                // What a secure element holds is none of Point's business, so it is a leaf.
                if !read.isSecure { walk(child, depth: depth + 1) }
            }
        }
        walk(window, depth: 0)
        found.sort { ($0.depth, $0.order) > ($1.depth, $1.order) }
        return (found.map(\.element), found.map(\.node))
    }

    /// The window `e` is in, or `e` itself when it is one.
    public static func window(of e: AXUIElement) -> AXUIElement? {
        if string(e, kAXRoleAttribute) == "AXWindow" { return e }
        if let w = element(e, kAXWindowAttribute) { return w }
        var cursor = e
        for _ in 0..<64 {
            guard let parent = element(cursor, kAXParentAttribute) else { return nil }
            if string(parent, kAXRoleAttribute) == "AXWindow" { return parent }
            cursor = parent
        }
        return nil
    }

    /// False once the element's app has dropped it (a closed window, a view that went away). An app that is
    /// merely slow to answer does not make its element invalid.
    public static func isValid(_ e: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(e, 0.25)
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &v) != .invalidUIElement
    }

    /// Chromium and Electron build their accessibility tree only when asked.
    @discardableResult
    public static func enableWebAccessibility(_ app: AXUIElement) -> AXError {
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// A short human name for the hover chip: "Button “Save”".
    public static func shortName(_ e: AXUIElement) -> String {
        let role = (string(e, kAXRoleDescriptionAttribute) ?? string(e, kAXRoleAttribute) ?? "element").capitalized
        let name = string(e, kAXTitleAttribute) ?? string(e, kAXDescriptionAttribute) ?? stringValue(e)
            ?? string(e, kAXIdentifierAttribute).map { SourceTag.id($0) ?? SourceTag.parse($0).map { URL(fileURLWithPath: $0).lastPathComponent } ?? $0 }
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

    /// Everything a pull keeps about an element, and nothing more: no titles, values or text, which `describe` reads
    /// for notes. The window title and the page address (without its query) are the stated exceptions.
    public struct PullContext {
        public var appName: String
        public var bundleId: String?
        public var role: String
        public var windowTitle: String?
        public var url: String?
        public var frame: CGRect?
    }

    public static func pullContext(of e: AXUIElement) -> PullContext {
        var pid: pid_t = 0
        AXUIElementGetPid(e, &pid)
        let app = NSRunningApplication(processIdentifier: pid)
        let window = element(e, kAXWindowAttribute) ?? window(of: e)
        return PullContext(appName: app?.localizedName ?? "Unknown", bundleId: app?.bundleIdentifier,
                           role: string(e, kAXRoleAttribute) ?? "AXUnknown",
                           windowTitle: window.flatMap { string($0, kAXTitleAttribute) },
                           url: hoverContext(of: e).pageURL.map(sanitizedURL), frame: frame(of: e))
    }

    public static func frame(of e: AXUIElement) -> CGRect? {
        rect(position: value(e, kAXPositionAttribute), size: value(e, kAXSizeAttribute))
    }

    /// A frame from the raw position and size attribute values.
    static func rect(position posV: AnyObject?, size sizeV: AnyObject?) -> CGRect? {
        guard let posV, let sizeV, CFGetTypeID(posV) == AXValueGetTypeID(), CFGetTypeID(sizeV) == AXValueGetTypeID() else { return nil }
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

        let source = chain.reversed().lazy.compactMap { string($0, kAXIdentifierAttribute).flatMap(SourceTag.parse) }.first
        let webArea = chain.last { string($0, kAXRoleAttribute) == "AXWebArea" }
        let rawURL = webArea.flatMap { (value($0, kAXURLAttribute) as? URL)?.absoluteString }
            ?? chain.first.flatMap { (value($0, kAXDocumentAttribute) as? String) }
        let pageURL = rawURL.map(sanitizedURL)
        n.pageKey = rawURL.flatMap(pageKey)
        let url = pageURL ?? "app://\(n.bundleId ?? n.appName)/\((n.windowTitle ?? "window").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "window")"
        if let shown = n.identifier, SourceTag.parse(shown) != nil { n.identifier = SourceTag.id(shown) }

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
        if let id = string(e, kAXIdentifierAttribute).flatMap(SourceTag.id) { return "\(role)#\(id)" }
        let classes = ((value(e, "AXDOMClassList") as? [String]) ?? []).prefix(3).map { "." + $0 }.joined()
        if let id = string(e, "AXDOMIdentifier") { return "\(role)#\(id)\(classes)" }
        if !classes.isEmpty { return role + classes }
        if let name = string(e, kAXTitleAttribute) ?? string(e, kAXDescriptionAttribute) {
            return "\(role)[\"\(name.prefix(40))\"]"
        }
        return role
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

    /// What one batched attribute read says about an element.
    struct NodeRead {
        var role: String?
        var parent: AXUIElement?
        var frame: CGRect
        var isContainer: Bool
        var hasName: Bool
        var isSecure: Bool
    }

    private static let nodeAttributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXRoleDescriptionAttribute, kAXParentAttribute,
                                         kAXPositionAttribute, kAXSizeAttribute, kAXIdentifierAttribute, kAXTitleAttribute,
                                         kAXDescriptionAttribute, "AXDOMIdentifier"]

    /// Role, parent, frame and name flags in one call into the app, instead of one per attribute.
    /// The value is not part of it: a secure field's is never read.
    static func readNode(_ e: AXUIElement) -> NodeRead {
        AXUIElementSetMessagingTimeout(e, 0.1)
        let v = values(e, nodeAttributes)
        func text(_ i: Int) -> String? {
            guard let s = v[i] as? String else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        let role = text(0)
        let parent = v[3].flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        return NodeRead(
            role: role,
            parent: parent,
            frame: rect(position: v[4], size: v[5]) ?? .zero,
            isContainer: role.map(containerRoles.contains) ?? false,
            hasName: (6...9).contains { text($0) != nil },
            isSecure: isSecure(role: role, subrole: text(1), roleDescription: text(2)))
    }

    /// The `HitNode` for an element already read. Own text is asked for only where it can change a pick:
    /// a container, or static text. Any other role is not a bare container, so ⌘ takes it whatever it says.
    static func hitNode(_ read: NodeRead, of e: AXUIElement, readText: Bool) -> HitNode {
        var ownText = false
        if readText, !read.isSecure, read.isContainer || read.role == "AXStaticText" {
            ownText = plainValue(e) != nil || (read.role == "AXStaticText" && read.hasName)
        }
        return HitNode(frame: read.frame, isContainer: read.isContainer, hasName: read.hasName, hasOwnText: ownText)
    }

    /// Several attributes in one call. An attribute the element lacks, or one that failed, comes back nil.
    /// When the batch itself is refused (some apps do), each attribute is asked for on its own.
    private static func values(_ e: AXUIElement, _ attributes: [String]) -> [AnyObject?] {
        var out: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(e, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
        guard error == .success, let list = out as? [AnyObject], list.count == attributes.count else {
            // An app that timed out or dropped the element would only time out again, ten times over.
            if [.cannotComplete, .invalidUIElement, .apiDisabled].contains(error) { return Array(repeating: nil, count: attributes.count) }
            return attributes.map { value(e, $0) }
        }
        return list.map { v in
            if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError { return nil }
            return v is NSNull ? nil : v
        }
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
        return plainValue(e)
    }

    /// The element's value as text, without the secure check: the caller has made it.
    static func plainValue(_ e: AXUIElement) -> String? {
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

    /// The identifier a person gave, without Point's location: "save" for "save@/a/B.swift:3", the identifier itself
    /// when it is not a tag, and nil for a tag with no id of its own (its location is already the note's Source line).
    public static func id(_ identifier: String) -> String? {
        guard parse(identifier) != nil, let at = identifier.lastIndex(of: "@") else { return identifier }
        let base = String(identifier[..<at])
        return base.isEmpty ? nil : base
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
