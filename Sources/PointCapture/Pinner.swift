import AppKit
import PointCore

public enum Pinner {
    public enum Failure: Error, CustomStringConvertible {
        case notTrusted
        case nothingThere(CGPoint)
        /// A drag whose elements couldn't be read in time: saving it would pass the area off as the whole selection.
        case selectionTooSlow

        public var description: String {
            switch self {
            case .notTrusted: "Point needs Accessibility access to see what you clicked. Turn it on in System Settings › Privacy & Security › Accessibility."
            case .nothingThere: "Nothing to point at there."
            case .selectionTooSlow: "That app took too long to list what's in the rectangle. Try a smaller one."
            }
        }
    }

    /// Captures the element under `point` and builds its annotation. Does not store it.
    public static func annotation(
        at point: CGPoint,
        comment: String,
        intent: Annotation.Intent? = nil,
        severity: Annotation.Severity? = nil,
        screenshot: Bool = true,
        excluding pid: pid_t = getpid()
    ) throws -> Annotation {
        guard Inspector.isTrusted else { throw Failure.notTrusted }
        guard let e = Inspector.element(at: point, excluding: pid) else { throw Failure.nothingThere(point) }
        return try annotation(of: e, at: point, comment: comment, intent: intent, severity: severity, screenshot: screenshot)
    }

    /// Captures `element`, which the caller already chose, and builds its annotation. `point` is where the pin sits.
    /// Throws `nothingThere` when the app has dropped the element since it was chosen. Does not store it.
    public static func annotation(
        of element: AXUIElement,
        at point: CGPoint,
        comment: String,
        intent: Annotation.Intent? = nil,
        severity: Annotation.Severity? = nil,
        screenshot: Bool = true
    ) throws -> Annotation {
        guard Inspector.isTrusted else { throw Failure.notTrusted }
        guard Inspector.isValid(element) else { throw Failure.nothingThere(point) }
        let captured = Inspector.describe(element)
        var a = Inspector.annotation(for: captured, comment: comment, at: point)
        a.intent = intent
        a.severity = severity
        if screenshot, let f = captured.native.screenFrame {
            a.native?.screenshot = Screenshot.capture(CGRect(x: f.x, y: f.y, width: f.width, height: f.height), name: a.id)
        }
        return a
    }

    /// One note on everything a drag selected: the elements inside `region` (top-left global points),
    /// described as their smallest common container, with each element's name and path listed.
    public static func annotation(
        in region: CGRect,
        comment: String,
        screenshot: Bool = true,
        excluding pid: pid_t = getpid(),
        deadline: Date = Date().addingTimeInterval(1.5)
    ) throws -> Annotation {
        guard Inspector.isTrusted else { throw Failure.notTrusted }
        guard let container = Inspector.container(of: region, excluding: pid) else { throw Failure.nothingThere(CGPoint(x: region.midX, y: region.midY)) }
        let (members, walked) = Inspector.members(of: container, in: region, deadline: deadline)
        var picked: [Selection] = []
        for m in members where Date() < deadline {
            picked.append(Selection(name: Inspector.shortName(m), path: Inspector.path(of: m), source: Inspector.sourceTag(near: m)))
        }
        let complete = walked && picked.count == members.count
        if picked.isEmpty, !complete { throw Failure.selectionTooSlow }
        let described = Inspector.describe(container)
        // The pin goes at the selection's top-left corner inside the window it was found in,
        // so a drag that started outside the window still gets a pin the board can show.
        let window = described.native.windowFrame?.cg ?? region
        let inside = region.intersection(window)
        let anchor = inside.isNull ? CGPoint(x: region.midX, y: region.midY) : CGPoint(x: inside.minX, y: inside.minY)
        let base = Inspector.annotation(for: described, comment: comment, at: anchor)
        var a = base.selecting(picked, region: Rect(region), complete: complete)
        if screenshot {
            a.native?.screenshot = Screenshot.capture(region, name: a.id)
        }
        return a
    }
}
