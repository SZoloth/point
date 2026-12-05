import AppKit
import PointCore

public enum Pinner {
    public enum Failure: Error, CustomStringConvertible {
        case notTrusted
        case nothingThere(CGPoint)

        public var description: String {
            switch self {
            case .notTrusted: "Point needs Accessibility access to see what you clicked. Turn it on in System Settings › Privacy & Security › Accessibility."
            case .nothingThere: "Nothing to point at there. Click a button, field, label or other element."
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
        let captured = Inspector.describe(e)
        var a = Inspector.annotation(for: captured, comment: comment, at: point)
        a.intent = intent
        a.severity = severity
        if screenshot, let f = captured.native.screenFrame {
            a.native?.screenshot = Screenshot.capture(CGRect(x: f.x, y: f.y, width: f.width, height: f.height), name: a.id)
        }
        return a
    }
}
