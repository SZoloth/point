import CoreGraphics

/// What the overlay needs to know about one element under the pointer, without any accessibility types.
public struct HitNode: Equatable, Sendable {
    public var frame: CGRect        // top-left global points
    public var isContainer: Bool    // role in Inspector.containerRoles
    public var hasName: Bool        // title, description or value present
    public var hasOwnText: Bool     // static text / value of its own (not a descendant's)

    public init(frame: CGRect, isContainer: Bool, hasName: Bool, hasOwnText: Bool) {
        self.frame = frame
        self.isContainer = isContainer
        self.hasName = hasName
        self.hasOwnText = hasOwnText
    }
}

/// Which element of a hit chain gets outlined: the default pick, the ⌘ pick, and the ↑ / ↓ steps.
public enum HitPath {
    /// How many of the deepest nodes the default pick looks at.
    public static let defaultReach = 5

    /// `chain` runs from the deepest hit (index 0) outward to just below the window.
    /// The default pick is the first of the first 5 nodes that is not a container or has a name;
    /// failing that, index min(4, last). An empty chain gives 0.
    public static func defaultIndex(_ chain: [HitNode]) -> Int {
        guard !chain.isEmpty else { return 0 }
        let reach = min(defaultReach, chain.count)
        return chain.prefix(reach).firstIndex(where: isDefaultPick) ?? reach - 1
    }

    /// What ends the default pick's climb: not a container, or one with a name.
    public static func isDefaultPick(_ node: HitNode) -> Bool {
        !node.isContainer || node.hasName
    }

    /// ⌘: `candidates` are every node under the pointer, deepest first. The first with own text, or that is not a
    /// container; failing that, the one with the smallest positive area. Nodes with no area are never picked.
    /// nil when nothing has any area.
    public static func pierce(_ candidates: [HitNode]) -> Int? {
        let visible = candidates.indices.filter { area(candidates[$0].frame) > 0 }
        if let first = visible.first(where: { candidates[$0].hasOwnText || !candidates[$0].isContainer }) { return first }
        return visible.min { area(candidates[$0].frame) < area(candidates[$1].frame) }
    }

    /// ↑ (`up`) moves outward, ↓ inward, past neighbours whose frame equals the current one within 1 pt: a wrapper
    /// of the same size adds a step that changes nothing on screen. Stays put at either end.
    public static func step(_ chain: [HitNode], from index: Int, up: Bool) -> Int {
        guard !chain.isEmpty else { return index }
        let here = min(max(index, 0), chain.count - 1)
        let direction = up ? 1 : -1
        var next = here + direction
        while chain.indices.contains(next) {
            if !sameFrame(chain[next].frame, chain[here].frame) { return next }
            next += direction
        }
        return here
    }

    /// True when ↑ / ↓ would ever change what is outlined: `step` moves from some node, because a node outward
    /// of it differs by more than 1 pt. Frames drifting by under 1 pt per node still add up, so compare every pair.
    public static func canStep(_ chain: [HitNode]) -> Bool {
        chain.indices.contains { i in chain[(i + 1)...].contains { !sameFrame($0.frame, chain[i].frame) } }
    }

    private static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    private static func area(_ r: CGRect) -> CGFloat {
        r.width > 0 && r.height > 0 ? r.width * r.height : 0
    }
}
