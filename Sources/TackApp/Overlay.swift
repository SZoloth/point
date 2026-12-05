import AppKit
import TackCapture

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
    var target: Target? { didSet { if target != oldValue { needsDisplay = true } } }
    var onMove: ((CGPoint) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { onMove?(globalTopLeft(event)) }
    override func mouseDown(with event: NSEvent) { onClick?(globalTopLeft(event)) }
    override func rightMouseDown(with event: NSEvent) { onCancel?() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }

    private func globalTopLeft(_ event: NSEvent) -> CGPoint {
        Geometry.toTopLeft(window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.04).setFill()
        bounds.fill()
        guard let target, let window else { return }
        let r = window.convertFromScreen(Geometry.toAppKit(target.frame)).insetBy(dx: -2, dy: -2)
        let accent = NSColor.controlAccentColor
        accent.withAlphaComponent(0.10).setFill()
        let box = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
        box.fill()
        accent.setStroke()
        box.lineWidth = 2
        box.stroke()

        let label = NSAttributedString(string: target.name, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ])
        let size = label.size()
        var chip = CGRect(x: r.minX, y: r.maxY + 4, width: min(size.width + 12, 360), height: size.height + 6)
        if chip.maxY > bounds.maxY { chip.origin.y = r.minY - chip.height - 4 }
        accent.setFill()
        NSBezierPath(roundedRect: chip, xRadius: 4, yRadius: 4).fill()
        label.draw(with: chip.insetBy(dx: 6, dy: 3), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
    }
}

/// Owns one overlay panel per screen and turns pointer moves into hover targets.
@MainActor
final class AnnotateMode {
    private var panels: [OverlayPanel] = []
    private var views: [OverlayView] = []
    private var lastHit = Date.distantPast
    var onPick: ((CGPoint) -> Void)?
    var onExit: (() -> Void)?
    var isActive: Bool { !panels.isEmpty }

    func enter() {
        guard !isActive else { return }
        for screen in NSScreen.screens {
            let view = OverlayView()
            view.onMove = { [weak self] p in self?.hover(p) }
            view.onClick = { [weak self] p in self?.onPick?(p) }
            view.onCancel = { [weak self] in self?.exit() }
            let panel = OverlayPanel(screen: screen, view: view)
            panel.orderFrontRegardless()
            panels.append(panel)
            views.append(view)
        }
        NSApp.activate()
        panels.first { $0.screen == NSScreen.main }?.makeKey()
        hover(Geometry.toTopLeft(NSEvent.mouseLocation))
    }

    func exit() {
        guard isActive else { return }
        panels.forEach { $0.orderOut(nil) }
        panels = []
        views = []
        onExit?()
    }

    /// Hides the overlay without leaving the mode, e.g. while a screenshot is taken.
    func suspend() { panels.forEach { $0.orderOut(nil) } }

    func resume() {
        panels.forEach { $0.orderFrontRegardless() }
        panels.first?.makeKey()
        views.forEach { $0.target = nil }
    }

    private func hover(_ p: CGPoint) {
        guard Date().timeIntervalSince(lastHit) > 0.03 else { return }
        lastHit = Date()
        var t: Target?
        if let e = Inspector.element(at: p), let f = Inspector.frame(of: e) {
            t = Target(frame: f, name: Inspector.shortName(e))
        }
        views.forEach { $0.target = t }
    }
}
