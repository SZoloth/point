import AppKit
import PointCapture
import PointCore

/// What annotate mode is pointing at.
struct Target: Equatable {
    var frame: CGRect   // top-left global coordinates
    var name: String
    /// What a click here would save: Point's guess, or the one Tab or ⌥⇧P chose.
    var choice: SelectionChoice = .point
    /// Tab flips the guess. The onboarding practice button stays Point, so it doesn't offer the key.
    var flippable = true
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

    /// Tab and Esc go to the overlay's view, which only hears them as first responder.
    override func becomeKey() {
        super.becomeKey()
        makeFirstResponder(contentView)
    }
}

final class OverlayView: NSView {
    var target: Target? { didSet { if target != oldValue { move() } } }
    var onMove: ((CGPoint) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    /// A drag of at least `dragThreshold` points picks the rectangle it drew: a region to pull, or several elements for one note.
    /// The choice is the one the band showed when you let go.
    var onRegion: ((CGRect, SelectionChoice) -> Void)?
    var onCancel: (() -> Void)?
    /// Tab: flip the guess before you click.
    var onFlip: (() -> Void)?
    /// What a drag centred on this point (global top-left) would save.
    var bandChoice: ((CGPoint) -> SelectionChoice)?
    static let dragThreshold: CGFloat = 8

    private var dragStart: NSPoint?
    /// The band's rectangle in this view, and what it would save, while a drag is drawing it.
    private var bandRect: CGRect?
    private var bandSaves: SelectionChoice = .point
    private let band = CAShapeLayer()
    private let dash = CAShapeLayer()
    private let ring = CALayer()
    private let chip = CALayer()
    private let chipText = CATextLayer()
    private let cap = CALayer()
    private let capText = CATextLayer()

    /// What Pull draws in: a cool colour and dashes, so the two actions can't be mistaken at a glance.
    static let pullColor = NSColor(red: 0.35, green: 0.78, blue: 0.82, alpha: 1)

    private static let chipFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let verbFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let capFont = NSFont.systemFont(ofSize: 10, weight: .medium)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.04).cgColor
        ring.cornerRadius = 4
        ring.cornerCurve = .continuous
        chip.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        chip.cornerRadius = 9
        chip.cornerCurve = .continuous
        chipText.truncationMode = .middle
        chipText.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        cap.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        cap.cornerRadius = 4
        cap.cornerCurve = .continuous
        capText.string = NSAttributedString(string: "tab", attributes: [.font: Self.capFont, .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
        capText.alignmentMode = .center
        capText.contentsScale = chipText.contentsScale
        cap.addSublayer(capText)
        chip.addSublayer(chipText)
        chip.addSublayer(cap)
        for shape in [dash, band] {
            shape.fillColor = nil
            shape.lineWidth = 1.5
        }
        style(.point)
        [ring, dash, band, chip].forEach { $0.opacity = 0; layer?.addSublayer($0) }
    }

    /// Point is a solid pin-coloured ring and band; Pull is a dashed cool outline and band.
    private func style(_ choice: SelectionChoice) {
        let pull = choice == .pull
        let accent = pull ? Self.pullColor : NSColor(Theme.pin)
        ring.borderColor = accent.cgColor
        ring.borderWidth = pull ? 0 : 2
        ring.backgroundColor = accent.withAlphaComponent(0.10).cgColor
        dash.strokeColor = accent.cgColor
        dash.lineDashPattern = [5, 3]
        band.strokeColor = accent.cgColor
        band.fillColor = accent.withAlphaComponent(0.12).cgColor
        band.lineDashPattern = pull ? [5, 3] : nil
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
        bandRect = r
        bandSaves = bandChoice?(globalCenter(of: r)) ?? .point
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        style(bandSaves)
        band.frame = r
        band.path = CGPath(roundedRect: CGRect(origin: .zero, size: r.size).insetBy(dx: 0.75, dy: 0.75), cornerWidth: 4, cornerHeight: 4, transform: nil)
        band.opacity = 1
        CATransaction.commit()
    }

    /// Tab during a drag: the band takes the flipped choice at once.
    func refreshBand() {
        guard let r = bandRect, band.opacity > 0 else { return }
        bandSaves = bandChoice?(globalCenter(of: r)) ?? bandSaves
        CATransaction.begin()
        CATransaction.setDisableActions(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        CATransaction.setAnimationDuration(0.12)
        style(bandSaves)
        CATransaction.commit()
    }

    private func globalCenter(of r: CGRect) -> CGPoint {
        let screen = window?.convertToScreen(convert(r, to: nil)) ?? r
        return Geometry.toTopLeft(NSPoint(x: screen.midX, y: screen.midY))
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return }
        dragStart = nil
        band.opacity = 0
        bandRect = nil
        let end = event.locationInWindow
        guard hypot(end.x - start.x, end.y - start.y) >= Self.dragThreshold else { onClick?(globalTopLeft(event)); return }
        // The same rectangle the band showed, in global top-left points.
        let r = selection(from: start, to: end)
        let screen = window?.convertToScreen(convert(r, to: nil)) ?? r
        onRegion?(Geometry.toAppKit(screen), bandChoice?(globalCenter(of: r)) ?? bandSaves)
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
        switch event.keyCode {
        case 53: onCancel?()
        case 48: onFlip?()
        default: super.keyDown(with: event)
        }
    }

    private func globalTopLeft(_ event: NSEvent) -> CGPoint {
        Geometry.toTopLeft(window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation)
    }

    /// Glides the ring and its name chip to the new target, so the eye can follow it through dense rows.
    /// A target that changes only its choice restyles inside the same transaction.
    private func move() {
        guard let window, let target else {
            ring.opacity = 0
            dash.opacity = 0
            chip.opacity = 0
            return
        }
        // While a drag draws its band, the band is the one thing on screen.
        guard bandRect == nil else { return }
        let pull = target.choice == .pull
        let accent = pull ? Self.pullColor : NSColor(Theme.pin)
        let r = window.convertFromScreen(Geometry.toAppKit(target.frame)).insetBy(dx: -2, dy: -2)
        let text = NSMutableAttributedString(string: pull ? "Pull" : "Point", attributes: [.font: Self.verbFont, .foregroundColor: accent])
        text.append(NSAttributedString(string: " · " + target.name, attributes: [.font: Self.chipFont, .foregroundColor: NSColor.white]))
        let textWidth = min(ceil(text.size().width), 320)
        let capWidth = ceil(NSAttributedString(string: "tab", attributes: [.font: Self.capFont]).size().width) + 8
        let chipWidth = 8 + textWidth + (target.flippable ? 6 + capWidth + 5 : 8)
        var c = CGRect(x: r.minX, y: r.maxY + 4, width: chipWidth, height: 18)
        if c.maxY > bounds.maxY { c.origin.y = r.minY - c.height - 4 }
        c.origin.x = min(max(c.minX, bounds.minX + 4), bounds.maxX - c.width - 4)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let firstShow = ring.opacity == 0
        CATransaction.begin()
        CATransaction.setDisableActions(reduceMotion || firstShow)
        CATransaction.setAnimationDuration(0.12)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1))
        style(target.choice)
        ring.frame = r
        dash.frame = r
        dash.path = CGPath(roundedRect: CGRect(origin: .zero, size: r.size).insetBy(dx: 0.75, dy: 0.75), cornerWidth: 4, cornerHeight: 4, transform: nil)
        dash.opacity = pull ? 1 : 0
        chip.frame = c
        chipText.frame = CGRect(x: 8, y: 2, width: textWidth, height: 14)
        chipText.string = text
        cap.isHidden = !target.flippable
        cap.frame = CGRect(x: 8 + textWidth + 6, y: 2, width: capWidth, height: 14)
        capText.frame = CGRect(x: 0, y: 1, width: capWidth, height: 12)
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
    var onPick: ((CGPoint, SelectionChoice) -> Void)?
    var onRegion: ((CGRect, SelectionChoice) -> Void)?
    /// Tab flips Point's guess before you click. Cleared when the mode starts and after each selection.
    var flip = false
    /// ⌥⇧P starts with Pull whatever Point would guess; ⌥⇧A and the menu leave it nil.
    var forced: SelectionChoice? { didSet { if forced != oldValue { applyHovered() } } }
    /// The apps you have pointed at before, read once when the mode starts.
    var pointedBundles: () -> Set<String> = { [] }
    private var pointed: Set<String> = []
    /// What the pointer is over, with Point's guess before Tab or ⌥⇧P changed it.
    private var hovered: (target: Target, guess: SelectionChoice)?
    private var bandHit = (at: Date.distantPast, guess: SelectionChoice.pull)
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
    /// Hidden for a capture or a card: the mode is on, but nothing is being hovered.
    private(set) var isSuspended = false

    func enter() {
        guard !isActive else { return }
        flip = false
        isSuspended = false
        pointed = pointedBundles()
        for screen in NSScreen.screens {
            let view = OverlayView(frame: .zero)
            view.onMove = { [weak self] p in self?.hover(p) }
            view.onClick = { [weak self] p in
                guard let self else { return }
                onPick?(p, pickChoice(at: p))
            }
            view.onRegion = { [weak self] r, choice in self?.onRegion?(r, choice) }
            view.onCancel = { [weak self] in self?.exit() }
            view.onFlip = { [weak self] in self?.toggleFlip() }
            view.bandChoice = { [weak self] center in self?.bandChoice(at: center) ?? .point }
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
        hovered = nil
        forced = nil
        isSuspended = false
        onExit?()
    }

    /// Drops the hover highlight, and any update still queued, until the pointer moves over an element again.
    func clearHover() {
        trailing = nil
        hovered = nil
        views.forEach { $0.target = nil }
    }

    /// Hides the overlay without leaving the mode, e.g. while a screenshot is taken.
    func suspend() {
        isSuspended = true
        panels.forEach { $0.orderOut(nil) }
    }

    func resume() {
        isSuspended = false
        flip = false
        hovered = nil
        panels.forEach { $0.orderFrontRegardless() }
        panels.first?.makeKey()
        views.forEach { $0.target = nil }
    }

    /// Tab: the other action for the same target, drawn at once.
    func toggleFlip() {
        guard isActive, !exclusive else { return }
        flip.toggle()
        applyHovered()
    }

    /// Redraws the target under the pointer, and a drag in progress, with the choice as it stands now.
    private func applyHovered() {
        views.forEach { $0.refreshBand() }
        guard var t = hovered?.target, let guess = hovered?.guess else { return }
        t.choice = resolve(guess)
        hovered = (t, guess)
        views.forEach { $0.target = t }
    }

    /// ⌥⇧P forces a choice; otherwise Point's guess stands. Tab then flips whichever it is.
    private func resolve(_ guess: SelectionChoice) -> SelectionChoice {
        let base = forced ?? guess
        return flip ? base.flipped() : base
    }

    /// Point for your own work, Pull for anything else. A source tag settles it without climbing to the page.
    private func guess(for e: AXUIElement, hasSourceTag: Bool) -> SelectionChoice {
        if hasSourceTag { return .point }
        let context = Inspector.hoverContext(of: e)
        return guess(pid: context.pid, pageURL: context.pageURL, hasSourceTag: false)
    }

    private func guess(pid: pid_t?, pageURL: String?, hasSourceTag: Bool) -> SelectionChoice {
        let app = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        // A browser you pointed at once says nothing about the next site, so history counts for native apps only.
        let before = pageURL == nil && (app?.bundleIdentifier.map(pointed.contains) ?? false)
        return SelectionGuess.choice(pageURL: pageURL, bundlePath: app?.bundleURL?.path, hasSourceTag: hasSourceTag, pointedAtBefore: before)
    }

    private func guess(at p: CGPoint) -> SelectionChoice {
        if let e = Inspector.element(at: p) { return guess(for: e, hasSourceTag: Inspector.sourceTag(near: e) != nil) }
        return guess(pid: Inspector.windowOwner(at: p), pageURL: nil, hasSourceTag: false)
    }

    /// What a click at `p` saves: the hovered target's choice, or a fresh guess if the pointer moved on.
    private func pickChoice(at p: CGPoint) -> SelectionChoice {
        if let h = hovered, h.target.frame.insetBy(dx: -2, dy: -2).contains(p) { return h.target.choice }
        return resolve(guess(at: p))
    }

    /// A drag takes the choice of the window under its centre, looked up at most as often as the hover is.
    private func bandChoice(at center: CGPoint) -> SelectionChoice {
        if Date().timeIntervalSince(bandHit.at) >= 0.03 { bandHit = (Date(), guess(at: center)) }
        return resolve(bandHit.guess)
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
            hovered = nil
            views.forEach { $0.target = t }
            return
        }
        if exclusive {
            hovered = nil
            views.forEach { $0.target = nil }
            return
        }
        // The overlay is the key window, so it hears every move, including over Point's own pins and panels.
        // There, the pin or panel is what's being pointed at, not the element underneath.
        if coversOwnWindow(Geometry.toAppKit(CGRect(origin: p, size: .zero)).origin) {
            hovered = nil
            views.forEach { $0.target = nil }
            return
        }
        var t: Target?
        if let e = Inspector.element(at: p), let f = Inspector.frame(of: e) {
            let tag = Inspector.sourceTag(near: e)
            let source = tag.map { " · " + URL(fileURLWithPath: $0).lastPathComponent }
            let guess = guess(for: e, hasSourceTag: tag != nil)
            let target = Target(frame: f, name: Inspector.shortName(e) + (source ?? ""), choice: resolve(guess))
            hovered = (target, guess)
            t = target
        } else {
            hovered = nil
        }
        views.forEach { $0.target = t }
    }
}
