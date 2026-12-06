import AppKit
import ImageIO
import PointCore

public enum Puller {
    /// Captures the element under `point` as a reference. Does not store it. Slow parts give up at `deadline` and leave what they have.
    public static func element(at point: CGPoint, intent: String? = nil, screenshot: Bool = true, excluding pid: pid_t = getpid(), deadline: Date = .distantFuture) throws -> Pull {
        guard Inspector.isTrusted else { throw Pinner.Failure.notTrusted }
        guard let e = Inspector.element(at: point, excluding: pid) else { throw Pinner.Failure.nothingThere(point) }
        return try element(e, at: point, intent: intent, screenshot: screenshot, deadline: deadline)
    }

    /// Captures `element`, which the caller already chose, as a reference. `point` stands in for a frame the element lacks.
    /// Throws `nothingThere` when the app has dropped the element since it was chosen. Does not store it.
    public static func element(_ element: AXUIElement, at point: CGPoint = .zero, intent: String? = nil, screenshot: Bool = true, deadline: Date = .distantFuture) throws -> Pull {
        guard Inspector.isTrusted else { throw Pinner.Failure.notTrusted }
        guard Inspector.isValid(element) else { throw Pinner.Failure.nothingThere(point) }
        let c = Inspector.describe(element)
        let n = c.native
        let frame = n.screenFrame?.cg ?? CGRect(origin: point, size: .zero)
        var p = Pull(label: "\(n.appName) · \(Inspector.pullName(element))", appName: n.appName, screenFrame: Rect(frame))
        fill(&p, from: c, intent: intent)
        p.role = Pull.safeRole(n.role)
        p.children = Inspector.children(of: element, within: frame, deadline: deadline)
        if screenshot, frame.width > 0, frame.height > 0 { attach(to: &p, frame: frame, margin: 24, deadline: deadline) }
        return p
    }

    /// Captures a dragged rectangle (global points, top-left origin) as a reference.
    public static func region(_ rect: CGRect, intent: String? = nil, screenshot: Bool = true, excluding pid: pid_t = getpid(), deadline: Date = .distantFuture) -> Pull {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let element = Inspector.isTrusted ? Inspector.element(at: center, excluding: pid) : nil
        let c = element.map(Inspector.describe)
        let owner = Inspector.windowOwner(at: center, excluding: pid).flatMap { NSRunningApplication(processIdentifier: $0) }
        let app = c?.native.appName ?? owner?.localizedName ?? "Screen"
        var p = Pull(label: "\(app) · region", appName: app, screenFrame: Rect(rect))
        if let c { fill(&p, from: c, intent: intent) } else { p.intent = intent; p.bundleId = owner?.bundleIdentifier }
        if screenshot, rect.width > 0, rect.height > 0 { attach(to: &p, frame: rect, margin: 0, deadline: deadline) }
        return p
    }

    private static func fill(_ p: inout Pull, from c: CapturedElement, intent: String?) {
        p.intent = intent
        p.bundleId = c.native.bundleId
        p.windowTitle = c.native.windowTitle
        // A web page's address, without its query. An app window's made-up app:// address says nothing.
        p.url = c.url.hasPrefix("app://") ? nil : Inspector.sanitizedURL(c.url)
    }

    /// Takes the picture and reads the palette from the same pixels, minus the margin, so the surroundings don't count.
    private static func attach(to p: inout Pull, frame: CGRect, margin: CGFloat, deadline: Date) {
        // A capture that overruns the deadline is dropped: the pull saves without a picture.
        guard let path = Screenshot.capture(frame, margin: margin, name: p.id, timeout: max(0.2, deadline.timeIntervalSinceNow)) else { return }
        p.screenshot = path
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        let outer = Screenshot.outerRect(frame, margin: margin)
        let scale = Double(image.width) / Double(outer.width)
        let inner = CGRect(x: margin * scale, y: margin * scale, width: frame.width * scale, height: frame.height * scale)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        p.palette = Palette.extract(from: inner.isEmpty ? image : (image.cropping(to: inner) ?? image))
    }
}
