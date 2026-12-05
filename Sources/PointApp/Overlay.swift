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
    var onCancel: (() -> Void)?

    private let ring = CALayer()
    private let chip = CALayer()
    private let chipText = CATextLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.04).cgColor
        let accent = NSColor(Theme.pin)
        ring.borderColor = accent.cgColor
        ring.borderWidth = 2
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
        [ring, chip].forEach { $0.opacity = 0; layer?.addSublayer($0) }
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
    override func mouseDown(with event: NSEvent) { onClick?(globalTopLeft(event)) }
    override func rightMouseDown(with event: NSEvent) { onCancel?() }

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
    /// A target Point draws itself, checked before anything else: the onboarding practice button.
    var override: ((CGPoint) -> Target?)?
    /// Only `override` targets count: nothing else highlights, and the app ignores other clicks.
    var exclusive = false
    var onExit: (() -> Void)?
    var isActive: Bool { !panels.isEmpty }

    func enter() {
        guard !isActive else { return }
        for screen in NSScreen.screens {
            let view = OverlayView(frame: .zero)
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
