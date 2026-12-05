import AppKit
import PointCapture

/// What annotate mode is pointing at.
struct Target: Equatable {
    var frame: CGRect   // top-left global coordinates
    var name: String
}

/// A transparent full-screen panel that catches the pointer in annotate mode and draws the hover highlight.
final class OverlayPanel: NSPanel {
    init(screen: NSScreen, view: OverlayView) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = view
        view.frame = CGRect(origin: .zero, size: screen.frame.size)
    }

    override var canBecomeKey: Bool { true }
}

final class OverlayView: NSView {
    var target: Target? { didSet { if target != oldValue { move() } } }
    var onMove: ((CGPoint) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    /// A drag of at least `dragThreshold` points picks the rectangle it drew: a region to pull, or several elements for one note.
    var onRegion: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    static let dragThreshold: CGFloat = 8

    /// Pull mode: a dashed cool-coloured outline instead of the solid pin-coloured ring, so the two modes can't be mistaken.
    let pulling: Bool
    private var dragStart: NSPoint?
    private let band = CAShapeLayer()
    private let dash = CAShapeLayer()
    private let ring = CALayer()
    private let chip = CALayer()
    private let chipText = CATextLayer()

    static let pullColor = NSColor(red: 0.35, green: 0.78, blue: 0.82, alpha: 1)

    init(frame: NSRect, pulling: Bool = false) {
        self.pulling = pulling
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.04).cgColor
        let accent = pulling ? Self.pullColor : NSColor(Theme.pin)
        ring.borderColor = accent.cgColor
        ring.borderWidth = pulling ? 0 : 2
        ring.cornerRadius = 4
        ring.backgroundColor = accent.withAlphaComponent(0.10).cgColor
        chip.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        chip.cornerRadius = 9
        chip.cornerCurve = .continuous
        ring.cornerCurve = .continuous
        chipText.fontSize = 11
        chipText.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        chipText.foregroundColor = NSColor.white.cgColor
        chipText.truncationMode = .middle
        chipText.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        chip.addSublayer(chipText)
        for shape in [dash, band] {
            shape.strokeColor = accent.cgColor
            shape.fillColor = nil
            shape.lineWidth = 1.5
            shape.lineDashPattern = [5, 3]
        }
        // Pointing draws a solid band, the pin's colour, so a drag reads as "these elements", not a pull.
        if !pulling { band.lineDashPattern = nil }
        band.fillColor = accent.withAlphaComponent(0.12).cgColor
        [ring, dash, band, chip].forEach { $0.opacity = 0; layer?.addSublayer($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { onMove?(globalTopLeft(event)) }
    override func mouseDown(with event: NSEvent) {
        dragStart = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        guard hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= Self.dragThreshold || band.opacity > 0 else { return }
        let r = selection(from: start, to: event.locationInWindow)
        // A region replaces the hover outline until you let go.
        target = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        band.frame = r
        band.path = CGPath(roundedRect: CGRect(origin: .zero, size: r.size).insetBy(dx: 0.75, dy: 0.75), cornerWidth: 4, cornerHeight: 4, transform: nil)
        band.opacity = 1
        CATransaction.commit()
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return }
        dragStart = nil
        band.opacity = 0
        let end = event.locationInWindow
        guard hypot(end.x - start.x, end.y - start.y) >= Self.dragThreshold else { onClick?(globalTopLeft(event)); return }
        // The same rectangle the band showed, in global top-left points.
        let r = selection(from: start, to: end)
        let screen = window?.convertToScreen(convert(r, to: nil)) ?? r
        onRegion?(Geometry.toAppKit(screen))
    }

    /// The one rectangle for a drag, used for both the band and the capture: clipped to this display, at least a
    /// drag-threshold on each side, and moved back inside the display if that growth pushed it out.
    func selection(from a: NSPoint, to b: NSPoint) -> CGRect {
        let p = convert(a, from: nil), q = convert(b, from: nil)
        var r = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y)).intersection(bounds)
        if r.isNull { r = CGRect(origin: CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY)), size: .zero) }
        r.size = CGSize(width: max(r.width, Self.dragThreshold), height: max(r.height, Self.dragThreshold))
        r.origin.x = max(bounds.minX, min(r.minX, bounds.maxX - r.width))
        r.origin.y = max(bounds.minY, min(r.minY, bounds.maxY - r.height))
        return r
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }

    private func globalTopLeft(_ event: NSEvent) -> CGPoint {
        Geometry.toTopLeft(window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation)
    }

    /// Glides the ring and its name chip to the new target, so the eye can follow it through dense rows.
    private func move() {
        guard let window, let target else {
            ring.opacity = 0
            dash.opacity = 0
            chip.opacity = 0
            return
        }
        let r = window.convertFromScreen(Geometry.toAppKit(target.frame)).insetBy(dx: -2, dy: -2)
        let text = NSAttributedString(string: target.name, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)])
        let textWidth = min(ceil(text.size().width), 320)
        var c = CGRect(x: r.minX, y: r.maxY + 4, width: textWidth + 16, height: 18)
        if c.maxY > bounds.maxY { c.origin.y = r.minY - c.height - 4 }
        c.origin.x = min(max(c.minX, bounds.minX + 4), bounds.maxX - c.width - 4)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let firstShow = ring.opacity == 0
        CATransaction.begin()
        CATransaction.setDisableActions(reduceMotion || firstShow)
        CATransaction.setAnimationDuration(0.12)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1))
        ring.frame = r
        if pulling {
            dash.frame = r
            dash.path = CGPath(roundedRect: CGRect(origin: .zero, size: r.size).insetBy(dx: 0.75, dy: 0.75), cornerWidth: 4, cornerHeight: 4, transform: nil)
            dash.opacity = 1
        }
        chip.frame = c
        chipText.frame = CGRect(x: 8, y: 2, width: textWidth, height: 14)
        chipText.string = target.name
        ring.opacity = 1
        chip.opacity = 1
        CATransaction.commit()
    }
}

/// Owns one overlay panel per screen and turns pointer moves into hover targets.
@MainActor
final class AnnotateMode {
    private var panels: [OverlayPanel] = []
    private var views: [OverlayView] = []
    private var lastHit = Date.distantPast
    /// The latest move that arrived inside the throttle window, run when the window ends,
    /// so the highlight always reflects where the pointer stopped.
    private var trailing: CGPoint?
    var onPick: ((CGPoint) -> Void)?
    var onRegion: ((CGRect) -> Void)?
    /// Pull mode shares everything else with pointing: the same hover, the same overlay.
    let pulling: Bool
    /// A target Point draws itself, checked before anything else: the onboarding practice button.
    var override: ((CGPoint) -> Target?)?
    /// Only `override` targets count: nothing else highlights, and the app ignores other clicks.
    var exclusive = false
    var onExit: (() -> Void)?
    var isActive: Bool { !panels.isEmpty }
    /// Esc pressed while another app has the keyboard. macOS can leave that app in front after `activate()`,
    /// and then the overlay never sees the key. A global monitor only hears keys bound for other apps,
    /// so Esc in Point's own editor still belongs to the editor.
    private var escapeMonitor: Any?

    init(pulling: Bool = false) { self.pulling = pulling }

    func enter() {
        guard !isActive else { return }
        for screen in NSScreen.screens {
            let view = OverlayView(frame: .zero, pulling: pulling)
            view.onMove = { [weak self] p in self?.hover(p) }
            view.onClick = { [weak self] p in self?.onPick?(p) }
            view.onRegion = { [weak self] r in self?.onRegion?(r) }
            view.onCancel = { [weak self] in self?.exit() }
            let panel = OverlayPanel(screen: screen, view: view)
            panel.orderFrontRegardless()
            panels.append(panel)
            views.append(view)
        }
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard e.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.exit() }
        }
        NSApp.activate()
        panels.first { $0.screen == NSScreen.main }?.makeKey()
        hover(Geometry.toTopLeft(NSEvent.mouseLocation))
    }

    func exit() {
        guard isActive else { return }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        panels.forEach { $0.orderOut(nil) }
        panels = []
        views = []
        onExit?()
    }

    /// Drops the hover highlight, and any update still queued, until the pointer moves over an element again.
    func clearHover() {
        trailing = nil
        views.forEach { $0.target = nil }
    }

    /// Hides the overlay without leaving the mode, e.g. while a screenshot is taken.
    func suspend() { panels.forEach { $0.orderOut(nil) } }

    func resume() {
        panels.forEach { $0.orderFrontRegardless() }
        panels.first?.makeKey()
        views.forEach { $0.target = nil }
    }

    private func coversOwnWindow(_ p: NSPoint) -> Bool {
        let number = NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0)
        guard let window = NSApp.windows.first(where: { $0.windowNumber == number }) else { return false }
        if window is OverlayPanel { return false }
        // A pin's panel is mostly transparent room for its label; only the dot covers anything.
        if window is PinPanel {
            let dot = CGRect(x: window.frame.minX + PinPanel.margin, y: window.frame.minY + PinPanel.margin, width: Theme.pinSize, height: Theme.pinSize)
            return dot.insetBy(dx: -2, dy: -2).contains(p)
        }
        return true
    }

    private func hover(_ p: CGPoint) {
        let wait = 0.03 - Date().timeIntervalSince(lastHit)
        guard wait <= 0 else {
            if trailing == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self, let p = trailing, isActive else { return }
                    trailing = nil
                    hover(p)
                }
            }
            trailing = p
            return
        }
        trailing = nil
        lastHit = Date()
        if let t = override?(p) {
            views.forEach { $0.target = t }
            return
        }
        if exclusive {
            views.forEach { $0.target = nil }
            return
        }
        // The overlay is the key window, so it hears every move, including over Point's own pins and panels.
        // There, the pin or panel is what's being pointed at, not the element underneath.
        if coversOwnWindow(Geometry.toAppKit(CGRect(origin: p, size: .zero)).origin) {
            views.forEach { $0.target = nil }
            return
        }
        var t: Target?
        if let e = Inspector.element(at: p), let f = Inspector.frame(of: e) {
            let source = Inspector.sourceTag(near: e).map { " · " + URL(fileURLWithPath: $0).lastPathComponent }
            t = Target(frame: f, name: Inspector.shortName(e) + (source ?? ""))
        }
        views.forEach { $0.target = t }
    }
}
