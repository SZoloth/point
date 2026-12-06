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
    /// The named sets this pull belongs to ("brutal" for @brutal). Always valid names: see `PullSet.name(from:)`.
    public var sets: [String]?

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
        case id, number, createdAt, label, intent, appName, bundleId, windowTitle, url, screenFrame, screenshot, palette, role, elementLabel, children, sets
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
        sets = PullSet.names(try c.decodeIfPresent([String].self, forKey: .sets) ?? [])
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

/// A named group of pulls, cited as "@name", that an agent reads as one look. Membership lives on each
/// pull (`Pull.sets`), so deleting a pull takes it out of its sets and an empty set simply stops existing.
public struct PullSet: Codable, Sendable, Equatable {
    public var name: String
    /// Newest first.
    public var pulls: [Pull]
    public init(name: String, pulls: [Pull]) { self.name = name; self.pulls = pulls }

    public static let maxSetsPerPull = 16

    /// "@Brutal", "brutal" and " brutal " all mean "brutal". A name starts with a letter and holds only
    /// letters, digits and hyphens, at most 32, so it reads the same in a note, a URL and a menu.
    public static func name(from raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("@") { s.removeFirst() }
        guard (1...32).contains(s.count), let first = s.first, first.isASCII, first.isLetter,
              s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return s
    }

    /// Valid names only, deduplicated in order, at most `maxSetsPerPull`; nil when none are left.
    public static func names(_ raw: [String]) -> [String]? {
        var out: [String] = []
        for r in raw { if let n = name(from: r), !out.contains(n) { out.append(n) } }
        return out.isEmpty ? nil : Array(out.prefix(maxSetsPerPull))
    }

    /// A mention is a whole word: "@name", wrapped at most in brackets, quotes or trailing punctuation
    /// ("(@quiet)", "@dark,"). Anything else that holds an "@", such as an email address or a URL, is one
    /// word of its own and is never a mention, so saving can't cut into it.
    static let mentionPattern = #"(?<!\S)[(\[{"“'‘]*(@([A-Za-z][A-Za-z0-9-]{0,31}))[)\]}"”'’.,;:!?]*(?!\S)"#

    /// Each mention's "@name" range and its name.
    static func mentionMatches(in text: String) -> [(range: NSRange, name: String)] {
        guard let re = try? NSRegularExpression(pattern: mentionPattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            name(from: ns.substring(with: m.range(at: 2))).map { (m.range(at: 1), $0) }
        }
    }

    /// The "@name" mentions in a piece of text, lowercased, deduplicated, in order.
    public static func mentions(in text: String) -> [String] {
        var out: [String] = []
        for m in mentionMatches(in: text) where !out.contains(m.name) { out.append(m.name) }
        return out
    }

    /// The text with every mention of `name` taken out and the spaces tidied: "like @dark, bold" is "like , bold".
    public static func removing(_ name: String, from text: String) -> String {
        guard let n = PullSet.name(from: name) else { return text }
        var out = text as NSString
        for m in mentionMatches(in: text).reversed() where m.name == n { out = out.replacingCharacters(in: m.range, with: "") as NSString }
        return (out as String).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Splits what someone typed on a pull's card into its intent and the sets it names:
    /// "@brutal @dark the heavy type" is the intent "the heavy type" in sets brutal and dark.
    /// Past `maxSetsPerPull`, mentions stay in the intent as typed, so nothing typed is lost.
    public static func splitIntent(_ text: String) -> (intent: String?, sets: [String]) {
        let sets = Array(mentions(in: text).prefix(maxSetsPerPull))
        var rest = text
        for n in sets { rest = removing(n, from: rest) }
        let t = rest.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return (t.isEmpty ? nil : t, sets)
    }

    /// Every set the pulls belong to, by name, each with its pulls in the order given.
    public static func group(_ pulls: [Pull]) -> [PullSet] {
        var order: [String] = []
        var members: [String: [Pull]] = [:]
        for p in pulls { for n in p.sets ?? [] {
            if members[n] == nil { order.append(n) }
            members[n, default: []].append(p)
        } }
        return order.sorted().map { PullSet(name: $0, pulls: members[$0] ?? []) }
    }

    /// The colours the set shares: colours within 16 per channel of a group's first colour join that group,
    /// and each group's weight is its average share across every pull in the set, so a colour in all of
    /// them outranks one that fills a single pull.
    public var sharedPalette: [(hex: String, share: Double, pulls: Int)] {
        struct Group { var rgb: (Int, Int, Int); var hex: String; var weight: Double; var pulls: Set<String> }
        var groups: [Group] = []
        for p in pulls { for s in p.palette {
            guard let c = PullSet.rgb(s.hex), s.share.isFinite else { continue }
            let share = min(max(s.share, 0), 1)
            if let i = groups.firstIndex(where: { max(abs($0.rgb.0 - c.0), abs($0.rgb.1 - c.1), abs($0.rgb.2 - c.2)) <= 16 }) {
                groups[i].weight += share
                groups[i].pulls.insert(p.id)
            } else {
                groups.append(Group(rgb: c, hex: s.hex.uppercased(), weight: share, pulls: [p.id]))
            }
        } }
        let n = Double(max(pulls.count, 1))
        return groups.map { (hex: $0.hex, share: $0.weight / n, pulls: $0.pulls.count) }
            .sorted { ($0.pulls, $0.share, $0.hex) > ($1.pulls, $1.share, $1.hex) }
            .prefix(8).map { $0 }
    }

    static func rgb(_ hex: String) -> (Int, Int, Int)? {
        guard hex.count == 7, hex.hasPrefix("#"), hex.dropFirst().allSatisfy(\.isHexDigit), let v = Int(hex.dropFirst(), radix: 16) else { return nil }
        return (v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF)
    }
}

/// `point set NAME …`, parsed in full before anything is sent, so a typo changes nothing.
public struct SetCommand: Equatable, Sendable {
    public var name: String
    public var adds: [String] = []
    public var removes: [String] = []
    public var delete = false
    public var json = false

    /// `args` starts after "set". Throws a message for the person on anything it doesn't recognise.
    public static func parse(_ args: [String]) throws -> SetCommand {
        guard let first = args.first, let name = PullSet.name(from: first) else {
            throw StoreError.invalid("point set NAME: a name starts with a letter and has only letters, digits and hyphens, at most 32")
        }
        var c = SetCommand(name: name)
        var i = 1
        while i < args.count {
            let a = args[i]
            switch a {
            case "--add", "--remove":
                guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { throw StoreError.invalid("\(a) needs a pull after it, such as \(a) 3") }
                if a == "--add" { c.adds.append(args[i + 1]) } else { c.removes.append(args[i + 1]) }
                i += 2
            case "--delete": c.delete = true; i += 1
            case "--json": c.json = true; i += 1
            default: throw StoreError.invalid("point set: unknown argument \(a). Use --add PULL, --remove PULL, --delete or --json")
            }
        }
        if c.delete, !(c.adds.isEmpty && c.removes.isEmpty) { throw StoreError.invalid("--delete can't be combined with --add or --remove") }
        return c
    }
}
