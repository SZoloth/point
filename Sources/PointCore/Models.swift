import Foundation

/// One piece of feedback pinned to a UI element.
/// Field names follow the Annotation Format Schema v1.1 (https://agentation.com/schema/annotation.v1.1.json)
/// so any AFS consumer can read it. Fields under "native" are Point additions.
public struct Annotation: Codable, Sendable, Equatable, Identifiable {
    // AFS required
    public var id: String
    public var comment: String
    public var elementPath: String
    public var timestamp: Double
    public var x: Double
    public var y: Double
    public var element: String

    // AFS recommended and optional
    public var url: String?
    public var boundingBox: Rect?
    public var cssClasses: String?
    public var sourceFile: String?
    public var attributes: [String: String]?
    public var accessibility: String?
    public var nearbyText: String?
    public var selectedText: String?
    public var fullPath: String?
    public var nearbyElements: String?
    public var isMultiSelect: Bool?
    public var intent: Intent?
    public var severity: Severity?
    public var kind: Kind?
    public var placement: Placement?
    public var rearrange: Rearrange?

    // Server lifecycle (added on sync, as AFS allows)
    public var sessionId: String?
    public var status: Status?
    public var createdAt: String?
    public var updatedAt: String?
    public var resolvedBy: String?
    public var thread: [ThreadMessage]?

    // Point additions
    public var native: NativeContext?

    public init(
        id: String = Annotation.newID(),
        comment: String,
        elementPath: String,
        timestamp: Double = Date().timeIntervalSince1970 * 1000,
        x: Double,
        y: Double,
        element: String
    ) {
        self.id = id
        self.comment = comment
        self.elementPath = elementPath
        self.timestamp = timestamp
        self.x = x
        self.y = y
        self.element = element
    }

    public static func newID() -> String {
        "ann_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    }

    public enum Intent: String, Codable, Sendable, CaseIterable { case fix, change, question, approve }
    public enum Severity: String, Codable, Sendable, CaseIterable { case blocking, important, suggestion }
    public enum Kind: String, Codable, Sendable { case feedback, placement, rearrange }
    public enum Status: String, Codable, Sendable {
        case pending, acknowledged, resolved, dismissed

        public var isClosed: Bool { self == .resolved || self == .dismissed }

        /// A closed note can be reopened as pending, but a late acknowledgment can't revive it.
        public func canMove(to next: Status) -> Bool {
            !(isClosed && next == .acknowledged)
        }
    }

    public struct Placement: Codable, Sendable, Equatable {
        public var componentType: String
        public var width: Double
        public var height: Double
        public var scrollY: Double
        public var text: String?
    }

    public struct Rearrange: Codable, Sendable, Equatable {
        public var selector: String
        public var label: String
        public var tagName: String
        public var originalRect: Rect
        public var currentRect: Rect
    }
}

public struct Rect: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

/// What a native Mac element offers beyond the AFS core: the app, the window,
/// and every locator Point can use to find the element again.
public struct NativeContext: Codable, Sendable, Equatable {
    public var appName: String
    public var bundleId: String?
    public var pid: Int32?
    public var windowTitle: String?
    /// Element frame in global screen points, top-left origin.
    public var screenFrame: Rect?
    /// Window frame in global screen points, top-left origin.
    public var windowFrame: Rect?
    public var role: String
    public var subrole: String?
    public var identifier: String?
    public var title: String?
    public var label: String?
    public var value: String?
    /// Sibling index path from the window down, e.g. [0, 2, 1].
    /// No longer recorded (nothing read it, and it cost a child-list read per ancestor); kept so older notes decode.
    public var indexPath: [Int]?
    /// PNG of the element with some margin, when screen capture is allowed.
    public var screenshot: String?
    public var framework: String?
    /// SHA-256 of the page's full address when Point stripped something from it, so notes on pages that
    /// differ only by query stay in separate sessions. Only the hash is kept, never the query.
    public var pageKey: String?

    public init(appName: String, role: String) {
        self.appName = appName
        self.role = role
    }
}

public enum MessageRole: String, Codable, Sendable { case human, agent }

public struct ThreadMessage: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var role: MessageRole
    public var content: String
    public var timestamp: Double

    public init(role: MessageRole, content: String) {
        self.id = "msg_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        self.role = role
        self.content = content
        self.timestamp = Date().timeIntervalSince1970 * 1000
    }
}

public struct Session: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var url: String
    public var status: Status
    public var createdAt: String
    public var updatedAt: String?
    public var projectId: String?
    /// Separates sessions whose stored addresses are equal because a query was stripped. See `NativeContext.pageKey`.
    public var pageKey: String?

    public enum Status: String, Codable, Sendable { case active, approved, closed }

    public init(url: String, projectId: String? = nil, pageKey: String? = nil) {
        self.pageKey = pageKey
        self.id = "ses_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        self.url = url
        self.status = .active
        self.createdAt = ISO8601DateFormatter().string(from: Date())
        self.projectId = projectId
    }
}

public struct SessionWithAnnotations: Codable, Sendable {
    public var session: Session
    public var annotations: [Annotation]

    public init(session: Session, annotations: [Annotation]) {
        self.session = session
        self.annotations = annotations
    }

    public func encode(to encoder: Encoder) throws {
        try session.encode(to: encoder)
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(annotations, forKey: .annotations)
    }

    public init(from decoder: Decoder) throws {
        session = try Session(from: decoder)
        annotations = try decoder.container(keyedBy: Keys.self).decode([Annotation].self, forKey: .annotations)
    }

    enum Keys: String, CodingKey { case annotations }
}

public struct DeletedNote: Codable, Sendable, Equatable {
    public var id: String
    public init(id: String) { self.id = id }
}

public struct Event: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case annotationCreated = "annotation.created"
        case annotationUpdated = "annotation.updated"
        case annotationDeleted = "annotation.deleted"
        case sessionCreated = "session.created"
        case sessionUpdated = "session.updated"
        case sessionClosed = "session.closed"
        case threadMessage = "thread.message"
    }

    public var type: Kind
    public var timestamp: String
    public var sessionId: String
    public var sequence: Int
    public var payload: Payload
    /// Where a deleted note's page was, so streams filtered by domain still carry the deletion.
    public var host: String?
    public var port: Int?
    /// A deleted note as it was, for listeners in this process only (webhooks). It is never stored or streamed,
    /// so the event log and server-sent events keep holding only the id.
    public var removed: Annotation? = nil
    /// Set on the events of a bulk clear, in this process only: webhooks send one `annotations.clear`
    /// at the last of them instead of an update for each.
    public var clear: Clear? = nil

    public enum Clear: Sendable {
        case member
        case last([Annotation])
    }

    enum CodingKeys: String, CodingKey { case type, timestamp, sessionId, sequence, payload, host, port }

    public enum Payload: Codable, Sendable {
        case annotation(Annotation)
        case session(Session)
        case message(ThreadMessage)
        /// A deleted note: its id only, so the deletion event itself holds none of the note's text.
        case deleted(DeletedNote)

        public func encode(to encoder: Encoder) throws {
            switch self {
            case .annotation(let a): try a.encode(to: encoder)
            case .session(let s): try s.encode(to: encoder)
            case .message(let m): try m.encode(to: encoder)
            case .deleted(let d): try d.encode(to: encoder)
            }
        }

        public init(from decoder: Decoder) throws {
            if let a = try? Annotation(from: decoder) { self = .annotation(a); return }
            if let m = try? ThreadMessage(from: decoder) { self = .message(m); return }
            if let s = try? Session(from: decoder) { self = .session(s); return }
            self = .deleted(try DeletedNote(from: decoder))
        }
    }
}

public enum JSON {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    public static let pretty: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return e
    }()
    public static let decoder = JSONDecoder()
}

/// One element a drag selected, as a note lists it.
public struct Selection: Sendable, Equatable {
    public var name: String
    public var path: String
    public var source: String?
    public init(name: String, path: String, source: String? = nil) {
        self.name = name
        self.path = path
        self.source = source
    }
}

extension Annotation {
    /// Paths that share a beginning, written once: `window > group > {button#save, button#cancel}`.
    static func sharedPath(_ paths: [String]) -> String {
        let split = paths.map { $0.components(separatedBy: " > ") }
        guard split.count > 1, var common = split.first else { return paths.joined(separator: ", ") }
        for p in split.dropFirst() {
            var n = 0
            while n < min(common.count, p.count), common[n] == p[n] { n += 1 }
            common = Array(common.prefix(n))
        }
        // Keep at least one segment of each path after the shared part.
        while !common.isEmpty, split.contains(where: { $0.count <= common.count }) { common.removeLast() }
        guard !common.isEmpty else { return paths.joined(separator: ", ") }
        let rests = split.map { $0.dropFirst(common.count).joined(separator: " > ") }
        return common.joined(separator: " > ") + " > {" + rests.joined(separator: ", ") + "}"
    }

    /// This note (built for the selection's container) turned into a drag-selection note: AFS `isMultiSelect`,
    /// `element` saying how many, every element's path, their names in `nearbyElements`, the region as the box,
    /// and the source lines they share. With nothing named inside, the container itself is the selection.
    /// `complete` false means capture stopped early (too many elements, or out of time): the count says "N+".
    /// The container's own text (its selection, value and nearby text) is dropped: it can come from anywhere
    /// in the window, not just the rectangle.
    public func selecting(_ picked: [Selection], region: Rect, complete: Bool = true) -> Annotation {
        var a = self
        a.isMultiSelect = true
        a.selectedText = nil
        a.nearbyText = nil
        a.native?.value = nil
        a.nearbyElements = nil
        a.native?.screenFrame = region
        if let win = native?.windowFrame {
            a.boundingBox = Rect(x: region.x - win.x, y: region.y - win.y, width: region.width, height: region.height)
        }
        guard !picked.isEmpty else {
            // Nothing listed because capture stopped early: say so rather than pass the area off as the selection.
            if !complete {
                a.element = "Elements Point couldn't list"
                a.nearbyElements = "Point ran out of time before listing them"
            }
            return a
        }
        a.element = complete ? (picked.count == 1 ? "1 element" : "\(picked.count) elements") : "\(picked.count)+ elements"
        a.elementPath = Self.sharedPath(picked.map(\.path))
        a.nearbyElements = picked.map(\.name).joined(separator: "; ") + (complete ? "" : "; and more Point didn't list")
        var sources: [String] = []
        for s in picked.compactMap(\.source) where !sources.contains(s) { sources.append(s) }
        a.sourceFile = sources.isEmpty ? sourceFile : sources.joined(separator: ", ")
        return a
    }
}
