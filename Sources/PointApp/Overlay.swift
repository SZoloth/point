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
    /// The element the ring outlines, and what a click saves. nil for a target Point draws itself.
    var element: AXUIElement?
    /// ↑ / ↓ would change what is outlined.
    var canStep = false
    /// ⌘ is held and picked something other than what hovering alone would.
    var pierced = false
    /// ⌘ is held, so Tab would be ⌘Tab: the chip leaves its tab key out.
    var commandHeld = false

    static func == (a: Target, b: Target) -> Bool {
        let sameElement = switch (a.element, b.element) {
        case (nil, nil): true
        case let (x?, y?): CFEqual(x, y)
        default: false
        }
        return a.frame == b.frame && a.name == b.name && a.choice == b.choice && a.flippable == b.flippable
            && a.canStep == b.canStep && a.pierced == b.pierced && a.commandHeld == b.commandHeld && sameElement
    }
}

/// A small keyboard key drawn in the chip: "tab", "↑↓", "⌘".
private final class KeyCap {
    let layer = CALayer()
    private let text = CATextLayer()
    let width: CGFloat

    init(_ label: String, font: NSFont, scale: CGFloat) {
        width = ceil(NSAttributedString(string: label, attributes: [.font: font]).size().width) + 10
        layer.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        layer.cornerRadius = 4
        layer.cornerCurve = .continuous
        text.string = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(0.8)])
        text.alignmentMode = .center
        text.contentsScale = scale
        text.frame = CGRect(x: 0, y: 2, width: width, height: 12)
        layer.addSublayer(text)
    }

    func place(at x: CGFloat) {
        layer.frame = CGRect(x: x, y: 2, width: width, height: 16)
    }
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
    /// ↑ (true) selects the parent of what is outlined, ↓ goes back toward the child.
    var onStep: ((Bool) -> Void)?
    /// A modifier key went down or up: ⌘ looks through wrappers.
    var onModifiers: (() -> Void)?
    /// Return: pick what is outlined, as a click on it would, so ↑ / ↓ and the pick all stay on the keyboard.
    var onPickOutlined: (() -> Void)?

    /// What a drag centred on this point (global top-left) would save.
    var bandChoice: ((CGPoint) -> SelectionChoice)?
    static let dragThreshold: CGFloat = 8

    private var dragStart: NSPoint?
    /// The band's rectangle in this view, and what it would save, while a drag is drawing it.
    private var bandRect: CGRect?
    /// A drag is drawing its band.
    var isDragging: Bool { bandRect != nil }
    private var bandSaves: SelectionChoice = .point
    private let band = CAShapeLayer()
    private let dash = CAShapeLayer()
    private let ring = CALayer()
    private let chip = CALayer()
    private let chipText = CATextLayer()
    private let tabCap: KeyCap
    private let stepCap: KeyCap
    private let commandCap: KeyCap

    /// What Pull draws in: a cool colour and dashes, so the two actions can't be mistaken at a glance.
    static let pullColor = NSColor(red: 0.35, green: 0.78, blue: 0.82, alpha: 1)

    private static let chipFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let verbFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let capFont = NSFont.systemFont(ofSize: 10, weight: .medium)
    /// The widest the verb and name may run; a longer name is shortened in the middle.
    private static let chipTextMax: CGFloat = 320
    /// The chip's black at 85% over a light page, for picking text colours that read on it.
    private static let chipLuminance = 0.02

    init(frame: NSRect, scale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2) {
        tabCap = KeyCap("tab", font: Self.capFont, scale: scale)
        stepCap = KeyCap("↑↓", font: Self.capFont, scale: scale)
        commandCap = KeyCap("⌘", font: Self.capFont, scale: scale)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.04).cgColor
        ring.cornerRadius = 4
        ring.cornerCurve = .continuous
        chip.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        // The same pill as a pin's hover label: 20 pt, an 85% black with a faint white edge.
        chip.cornerRadius = 10
        chip.cornerCurve = .continuous
        chip.borderWidth = 0.5
        chip.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        chipText.contentsScale = scale
        chip.addSublayer(chipText)
        [commandCap, tabCap, stepCap].forEach { chip.addSublayer($0.layer) }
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
        case 126: onStep?(true)
        case 125: onStep?(false)
        case 36, 76: onPickOutlined?()
        default: super.keyDown(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) { onCancel?() }

    override func flagsChanged(with event: NSEvent) {
        onModifiers?()
        super.flagsChanged(with: event)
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
        // The pin colour is kept dark for its white number, too dark to read as words on the chip: the verb takes a lighter
        // tint of the same hue.
        let verbColor = pull ? accent : NSColor(PinPalette.shared.hsb.legible(onLuminance: Self.chipLuminance).color)
        let verb = NSAttributedString(string: pull ? "Pull" : "Point", attributes: [.font: Self.verbFont, .foregroundColor: verbColor])
        let room = Self.chipTextMax - verb.size().width
        func tail(_ name: String) -> NSAttributedString {
            NSAttributedString(string: " · " + name, attributes: [.font: Self.chipFont, .foregroundColor: NSColor.white])
        }
        let text = NSMutableAttributedString(attributedString: verb)
        text.append(tail(ChipText.middleTruncated(target.name) { tail($0).size().width <= room }))
        let textWidth = ceil(text.size().width)
        // The verb and name always start at the same place; the keys follow: ⌘ when it picked this, then tab and ↑↓.
        let showCommand = target.pierced, showTab = target.flippable && !target.commandHeld, showStep = target.canStep
        let textX: CGFloat = 8
        var x = textX + textWidth
        var caps: [(KeyCap, CGFloat)] = []
        for (cap, shown) in [(commandCap, showCommand), (tabCap, showTab), (stepCap, showStep)] where shown {
            x += caps.isEmpty ? 6 : 4
            caps.append((cap, x))
            x += cap.width
        }
        let chipWidth = x + (caps.isEmpty ? 8 : 2)
        var c = CGRect(x: r.minX, y: r.maxY + 4, width: chipWidth, height: 20)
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
        chipText.frame = CGRect(x: textX, y: 3, width: textWidth, height: 14)
        chipText.string = text
        commandCap.layer.isHidden = !showCommand
        tabCap.layer.isHidden = !showTab
        stepCap.layer.isHidden = !showStep
        for (cap, at) in caps { cap.place(at: at) }
        ring.opacity = 1
        chip.opacity = 1
        CATransaction.commit()
    }
}

/// The elements under the pointer, outermost last.
private struct Chain {
    var elements: [AXUIElement]
    var nodes: [HitNode]

    init(_ found: (elements: [AXUIElement], nodes: [HitNode])) {
        elements = found.elements
        nodes = found.nodes
    }
}

/// What the pointer is over and which element of it is outlined. Hovering outlines the default pick of `raw`,
/// ↑ / ↓ move along it, and ⌘ swaps it for the chain of the smallest element under the pointer.
private struct Walk {
    /// The raw hit and its parents up to the window.
    var raw: Chain
    var rawIndex: Int
    /// The ⌘ pick and its parents, or nil when ⌘ found nothing. Only meaningful once `pierceAt` is set.
    var pierce: Chain?
    var pierceIndex = 0
    /// Where the ⌘ pick was looked up: it is reused until the pointer moves further than `pierceReuse` from there.
    var pierceAt: CGPoint?

    static let pierceReuse: CGFloat = 3
    /// How long ⌘ may look, on the main thread, before it keeps what it has.
    static let pierceBudget = 0.04

    init(hit: AXUIElement) {
        raw = Chain(Inspector.ancestry(of: hit))
        rawIndex = HitPath.defaultIndex(raw.nodes)
    }

    /// The chain ↑ / ↓ walk and the element in it that is outlined, with ⌘ held or not.
    func selection(command: Bool) -> (chain: Chain, index: Int, pierced: Bool) {
        if command, let pierce {
            return (pierce, min(pierceIndex, pierce.elements.count - 1), true)
        }
        return (raw, min(rawIndex, raw.elements.count - 1), false)
    }

    mutating func move(to index: Int, command: Bool) {
        if command, pierce != nil { pierceIndex = index } else { rawIndex = index }
    }

    /// Looks for the smallest element under `point`, unless the last look was close enough to reuse.
    mutating func lookThrough(at point: CGPoint) {
        if let at = pierceAt, hypot(at.x - point.x, at.y - point.y) <= Self.pierceReuse { return }
        pierceAt = point
        let window = Inspector.window(of: raw.elements[0])
        let found = window.map { Inspector.pierceCandidates(at: point, in: $0, deadline: Date().addingTimeInterval(Self.pierceBudget)) }
        guard let found, let i = HitPath.pierce(found.nodes) else {
            pierce = nil
            return
        }
        let picked = found.elements[i]
        // The same element as last time keeps the step you took from it.
        if !(pierce.map { CFEqual($0.elements[0], picked) } ?? false) { pierceIndex = 0 }
        pierce = Chain(Inspector.ancestry(of: picked))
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
    /// The click point, the choice, and the element that was outlined, which is what to save. nil when none was.
    var onPick: ((CGPoint, SelectionChoice, AXUIElement?) -> Void)?
    var onRegion: ((CGRect, SelectionChoice) -> Void)?
    /// Tab flips Point's guess before you click. Cleared when the mode starts and after each selection.
    var flip = false
    /// ⌥⇧P starts with Pull whatever Point would guess; ⌥⇧A and the menu leave it nil.
    var forced: SelectionChoice? { didSet { if forced != oldValue { applyHovered() } } }
    /// The apps you have pointed at before, read once when the mode starts.
    var pointedBundles: () -> Set<String> = { [] }
    private var pointed: Set<String> = []
    /// What the pointer is over, with Point's guess before Tab or ⌥⇧P changed it.
    private var hovered: (target: Target, guess: SelectionChoice, walk: Walk)?
    /// Whether ⌘ was down at the last modifier change, so a shift or option press doesn't look the pointer up again.
    private var commandHeld = false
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
    /// ⌘ pressed while another app has the keyboard, for the same reason as `escapeMonitor`.
    private var modifierMonitor: Any?
    /// Hidden for a capture or a card: the mode is on, but nothing is being hovered.
    private(set) var isSuspended = false
    /// A card is open for you to write in. Esc in another app then belongs to that app.
    var cardOpen: () -> Bool = { false }

    func enter() {
        guard !isActive else { return }
        flip = false
        isSuspended = false
        pointed = pointedBundles()
        for screen in NSScreen.screens {
            let view = OverlayView(frame: .zero, scale: screen.backingScaleFactor)
            view.onMove = { [weak self] p in self?.hover(p) }
            view.onClick = { [weak self] p in
                guard let self else { return }
                // A move still waiting out the throttle must not leave the click with an outline from before it.
                trailing = nil
                lastHit = Date()
                // A click inside the outline saves what is outlined, even if the hand drifted onto a smaller element
                // within it: hit-testing again there would undo the ↑ steps you took.
                if !(hovered.map { $0.target.frame.insetBy(dx: -2, dy: -2).contains(p) } ?? false) { evaluate(p) }
                onPick?(p, pickChoice(at: p), outlinedElement(at: p))
            }
            view.onPickOutlined = { [weak self] in
                guard let self, !exclusive, !isSuspended, let h = hovered else { return }
                let p = CGPoint(x: h.target.frame.midX, y: h.target.frame.midY)
                onPick?(p, h.target.choice, h.target.element)
            }
            view.onRegion = { [weak self] r, choice in self?.onRegion?(r, choice) }
            view.onCancel = { [weak self] in self?.exit() }
            view.onFlip = { [weak self] in self?.toggleFlip() }
            view.onStep = { [weak self] up in self?.step(up: up) }
            view.onModifiers = { [weak self] in self?.modifiersChanged() }
            view.bandChoice = { [weak self] center in self?.bandChoice(at: center) ?? .point }
            let panel = OverlayPanel(screen: screen, view: view)
            panel.orderFrontRegardless()
            panels.append(panel)
            views.append(view)
        }
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard e.keyCode == 53 else { return }
            MainActor.assumeIsolated {
                // With a card open, Esc in another app belongs to that app, not to the note you are writing.
                // During a capture it still stops selecting.
                guard let self, !self.cardOpen() else { return }
                self.exit()
            }
        }
        modifierMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] _ in
            MainActor.assumeIsolated { self?.modifiersChanged() }
        }
        commandHeld = NSEvent.modifierFlags.contains(.command)
        NSApp.activate()
        panels.first { $0.screen == NSScreen.main }?.makeKey()
        hover(Geometry.toTopLeft(NSEvent.mouseLocation))
    }

    func exit() {
        guard isActive else { return }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        if let modifierMonitor { NSEvent.removeMonitor(modifierMonitor) }
        modifierMonitor = nil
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
        // A note just saved in a new app makes it one you have pointed at, so the next guess there is Point.
        pointed = pointedBundles()
        panels.forEach { $0.orderFrontRegardless() }
        let mouse = NSEvent.mouseLocation
        (panels.first { $0.frame.contains(mouse) } ?? panels.first)?.makeKey()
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
        guard var h = hovered else { return }
        h.target.choice = resolve(h.guess)
        hovered = h
        views.forEach { $0.target = h.target }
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

    /// What a click at `p` saves: the element that is outlined, so the note matches the ring. nil when nothing is
    /// outlined there, and the capture hit-tests at the click as before.
    private func outlinedElement(at p: CGPoint) -> AXUIElement? {
        guard let h = hovered, h.target.frame.insetBy(dx: -2, dy: -2).contains(p) else { return nil }
        return h.target.element
    }

    /// ↑ selects the parent of the outlined element and ↓ goes back toward the child, skipping wrappers of the
    /// same size. Practice ignores both.
    func step(up: Bool) {
        guard isActive, !isSuspended, !exclusive, !views.contains(where: \.isDragging), var h = hovered else { return }
        let command = NSEvent.modifierFlags.contains(.command)
        let (chain, index, _) = h.walk.selection(command: command)
        var next = HitPath.step(chain.nodes, from: index, up: up)
        // An element that reports no frame can't be outlined, so the step goes on past it.
        while next != index, Inspector.frame(of: chain.elements[next]) == nil {
            let after = HitPath.step(chain.nodes, from: next, up: up)
            next = after == next ? index : after
        }
        guard next != index else { return }
        h.walk.move(to: next, command: command)
        show(h.walk, command: command)
    }

    /// ⌘ went down or up: look through wrappers, or go back to the normal pick, without waiting for the pointer to move.
    private func modifiersChanged() {
        let held = NSEvent.modifierFlags.contains(.command)
        guard held != commandHeld else { return }
        commandHeld = held
        guard isActive, !isSuspended, !exclusive, !views.contains(where: \.isDragging) else { return }
        trailing = nil
        lastHit = Date()
        evaluate(Geometry.toTopLeft(NSEvent.mouseLocation))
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
        evaluate(p)
    }

    /// Outlines whatever is under `p`: the practice button, nothing over Point's own windows, or an element of the
    /// app below, as far up or down as ⌘ and the steps taken so far say.
    private func evaluate(_ p: CGPoint) {
        if let t = override?(p) {
            hovered = nil
            views.forEach { $0.target = t }
            return
        }
        if exclusive { return clearTarget() }
        // The overlay is the key window, so it hears every move, including over Point's own pins and panels.
        // There, the pin or panel is what's being pointed at, not the element underneath.
        if coversOwnWindow(Geometry.toAppKit(CGRect(origin: p, size: .zero)).origin) { return clearTarget() }
        guard let hit = Inspector.rawHit(at: p) else { return clearTarget() }
        let command = NSEvent.modifierFlags.contains(.command)
        // Still over the same element: keep the steps you took from it.
        var walk = hovered?.walk
        if walk == nil || !CFEqual(walk!.raw.elements[0], hit) { walk = Walk(hit: hit) }
        if command { walk!.lookThrough(at: p) }
        show(walk!, command: command)
    }

    private func clearTarget() {
        hovered = nil
        views.forEach { $0.target = nil }
    }

    /// Outlines the element `walk` selects. Its name and guess are read again only when it is a different element.
    private func show(_ walk: Walk, command: Bool) {
        let (chain, index, pierced) = walk.selection(command: command)
        let element = chain.elements[index]
        guard let frame = Inspector.frame(of: element) else { return clearTarget() }
        let name: String, guess: SelectionChoice
        if let h = hovered, let shown = h.target.element, CFEqual(shown, element) {
            (name, guess) = (h.target.name, h.guess)
        } else {
            let tag = Inspector.sourceTag(near: element)
            name = Inspector.shortName(element) + (tag.map { " · " + URL(fileURLWithPath: $0).lastPathComponent } ?? "")
            guess = self.guess(for: element, hasSourceTag: tag != nil)
        }
        // ⌘ shows its key only when it found something other than hovering alone would.
        let normal = walk.raw.elements[min(HitPath.defaultIndex(walk.raw.nodes), walk.raw.elements.count - 1)]
        let target = Target(frame: frame, name: name, choice: resolve(guess), element: element,
                            canStep: HitPath.canStep(chain.nodes), pierced: pierced && !CFEqual(element, normal), commandHeld: command)
        hovered = (target, guess, walk)
        views.forEach { $0.target = target }
    }
}
