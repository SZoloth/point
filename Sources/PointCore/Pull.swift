import Foundation

/// A piece of someone else's UI grabbed as inspiration for the agent. It is a reference, not feedback,
/// so it never becomes an `Annotation`: AFS has no kind for it, and an agent has nothing to resolve.
public struct Pull: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// Shown as "Pull 3". Assigned by the store, in order, and never reused.
    public var number: Int
    public var createdAt: String
    /// "<App> · <role>" (plus the element's own title when it is a control), or "<App> · region" for a dragged rectangle.
    public var label: String
    /// What the person likes about it, in their words.
    public var intent: String?
    public var appName: String
    public var bundleId: String?
    public var windowTitle: String?
    public var url: String?
    /// Global screen points, top-left origin.
    public var screenFrame: Rect
    public var screenshot: String?
    public var palette: [Swatch]
    public var role: String?
    public var elementLabel: String?
    /// Elements inside the pull, so an agent can work out spacing and alignment.
    public var children: [PullChild]?

    public init(label: String, appName: String, screenFrame: Rect) {
        self.id = Pull.newID()
        self.number = 0
        self.createdAt = ISO8601DateFormatter().string(from: Date())
        self.label = label
        self.appName = appName
        self.screenFrame = screenFrame
        self.palette = []
    }

    public static func newID() -> String {
        "pull_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    }

    /// Only ids Point makes are accepted from clients, so a screenshot's file name can't be steered.
    public static func isValidID(_ id: String) -> Bool {
        id.count == 17 && id.hasPrefix("pull_") && id.dropFirst(5).allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// A display name for an accessibility role, from a fixed list. Role descriptions are not used:
    /// a web page can set its own (`aria-roledescription`), so they can carry the page's words.
    public static func roleName(_ axRole: String?) -> String {
        guard let r = axRole else { return "Element" }
        return roleNames[r] ?? "Element"
    }

    /// An accessibility role code ("AXButton") as reported, or "AXUnknown" when it isn't shaped like one,
    /// so an app can't pass its own words through the role field either.
    public static func safeRole(_ axRole: String?) -> String {
        guard let r = axRole, r.hasPrefix("AX"), (3...40).contains(r.count),
              r.dropFirst(2).allSatisfy({ $0.isASCII && $0.isLetter }) else { return "AXUnknown" }
        return r
    }

    static let roleNames: [String: String] = [
        "AXButton": "Button", "AXCheckBox": "Checkbox", "AXRadioButton": "Radio button", "AXPopUpButton": "Pop-up button",
        "AXMenuButton": "Menu button", "AXLink": "Link", "AXStaticText": "Text", "AXTextField": "Text field",
        "AXTextArea": "Text area", "AXSearchField": "Search field", "AXImage": "Image", "AXGroup": "Group",
        "AXList": "List", "AXTable": "Table", "AXOutline": "Outline", "AXRow": "Row", "AXCell": "Cell",
        "AXColumn": "Column", "AXScrollArea": "Scroll area", "AXSplitGroup": "Split view", "AXSplitter": "Splitter",
        "AXToolbar": "Toolbar", "AXTabGroup": "Tab group", "AXWindow": "Window", "AXSheet": "Sheet",
        "AXSlider": "Slider", "AXProgressIndicator": "Progress bar", "AXComboBox": "Combo box", "AXMenu": "Menu",
        "AXMenuItem": "Menu item", "AXMenuBar": "Menu bar", "AXHeading": "Heading", "AXWebArea": "Web page",
        "AXDisclosureTriangle": "Disclosure triangle", "AXSegmentedControl": "Segmented control",
        "AXColorWell": "Color well", "AXLevelIndicator": "Level indicator", "AXBrowser": "Browser",
        "AXCollection": "Collection", "AXIncrementor": "Stepper", "AXLayoutArea": "Layout area",
    ]

    /// "3", "#3", "Pull 3" and "pull #3" all mean number 3. Anything else is not a number.
    public static func number(from reference: String) -> Int? {
        var s = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("pull ") { s = String(s.dropFirst(5)) }
        if s.hasPrefix("#") { s.removeFirst() }
        return Int(s.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
    }

    // A client posts a pull without the fields the server assigns.
    enum Keys: String, CodingKey {
        case id, number, createdAt, label, intent, appName, bundleId, windowTitle, url, screenFrame, screenshot, palette, role, elementLabel, children
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? Pull.newID()
        number = try c.decodeIfPresent(Int.self, forKey: .number) ?? 0
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ISO8601DateFormatter().string(from: Date())
        label = try c.decode(String.self, forKey: .label)
        intent = try c.decodeIfPresent(String.self, forKey: .intent)
        appName = try c.decode(String.self, forKey: .appName)
        bundleId = try c.decodeIfPresent(String.self, forKey: .bundleId)
        windowTitle = try c.decodeIfPresent(String.self, forKey: .windowTitle)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        screenFrame = try c.decode(Rect.self, forKey: .screenFrame)
        screenshot = try c.decodeIfPresent(String.self, forKey: .screenshot)
        palette = try c.decodeIfPresent([Swatch].self, forKey: .palette) ?? []
        role = try c.decodeIfPresent(String.self, forKey: .role)
        elementLabel = try c.decodeIfPresent(String.self, forKey: .elementLabel)
        children = try c.decodeIfPresent([PullChild].self, forKey: .children)
    }
}

public struct Swatch: Codable, Sendable, Equatable {
    /// "#RRGGBB"
    public var hex: String
    /// Fraction of the visible pixels, 0 to 1.
    public var share: Double
    public init(hex: String, share: Double) { self.hex = hex; self.share = share }
}

public struct PullChild: Codable, Sendable, Equatable {
    /// Role and geometry only: what an element says (its title, value) can be private, and the outline doesn't need it.
    public var role: String
    /// Relative to the pull's own frame.
    public var frame: Rect
    public init(role: String, frame: Rect) { self.role = role; self.frame = frame }
}
