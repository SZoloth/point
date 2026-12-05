import AppKit
import SwiftUI

/// Whether a panel's content is on screen, and the point it grows from and shrinks back to.
@MainActor @Observable
final class Presence {
    var shown = true
    /// In the content's own coordinates: (0, 0) is its top-left corner.
    var anchor: UnitPoint = .center
}

/// Scales a panel's content from where it came from, so a thread grows out of its pin and the
/// editor out of the spot you clicked. With Reduce Motion it only fades.
private struct Presented<Content: View>: View {
    let presence: Presence
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .scaleEffect(presence.shown || reduceMotion ? 1 : 0.96, anchor: presence.anchor)
            .opacity(presence.shown ? 1 : 0)
    }
}

/// A floating panel that can take keyboard focus without a title bar.
final class FloatingPanel: NSPanel {
    let presence = Presence()
    private var measure: () -> CGSize = { .zero }
    private var setSizing: (NSHostingSizingOptions) -> Void = { _ in }
    /// Bumped by every present and dismiss, so a late timer from an earlier one does nothing.
    private var generation = 0
    /// The edges that stay put when the content changes size. By default the top-left: details opening
    /// or a reply arriving grows the panel down from the spot it came from, not up and away from it.
    /// Panels in the bottom-right corner keep that corner instead.
    private var kept: (x: CGFloat, y: CGFloat, right: Bool, bottom: Bool)?
    /// A panel that only shows something (a toast) lets clicks through to what's under it.
    var clickThrough = false { didSet { ignoresMouseEvents = clickThrough } }

    init<V: View>(content: V, size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingController(rootView: Presented(presence: presence, content: content))
        host.sizingOptions = [.preferredContentSize]
        contentViewController = host
        setSizing = { [weak host] in host?.sizingOptions = $0 }
        measure = { [weak host] in host?.sizeThatFits(in: CGSize(width: size.width, height: 2000)) ?? size }
        // Selector observers are dropped automatically when the panel is freed.
        NotificationCenter.default.addObserver(self, selector: #selector(keepEdges), name: NSWindow.didResizeNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(rememberEdges), name: NSWindow.didMoveNotification, object: self)
    }

    /// Sets the panel's frame and chooses the corner that stays put from now on.
    func place(_ frame: CGRect, keepingBottomRight: Bool = false) {
        kept = nil
        setFrame(frame, display: true)
        kept = (keepingBottomRight ? frame.maxX : frame.minX, keepingBottomRight ? frame.minY : frame.maxY, keepingBottomRight, keepingBottomRight)
    }

    @objc private func keepEdges() {
        guard let k = kept else { return }
        var origin = CGPoint(x: k.right ? k.x - frame.width : k.x, y: k.bottom ? k.y : k.y - frame.height)
        if let visible = screen?.visibleFrame { origin.y = max(origin.y, visible.minY + 8) }
        if abs(origin.x - frame.minX) > 0.5 || abs(origin.y - frame.minY) > 0.5 { setFrameOrigin(origin) }
    }

    @objc private func rememberEdges() {
        guard let k = kept else { return }
        kept = (k.right ? frame.maxX : frame.minX, k.bottom ? frame.minY : frame.maxY, k.right, k.bottom)
    }

    /// For content that reports its own height (`reportsHeight`): the window stops following the
    /// content's size on its own and eases to each new height instead, keeping its top edge.
    func followReportedHeight() {
        setSizing([])
    }

    func setContentHeight(_ height: CGFloat) {
        // Never taller than the screen it's on.
        let height = min(height.rounded(), (screen?.visibleFrame.height ?? .greatestFiniteMagnitude) - 16)
        guard abs(height - frame.height) > 0.5 else { return }
        var target = frame
        target.origin.y = frame.maxY - height
        target.size.height = height
        if let visible = screen?.visibleFrame { target.origin.y = max(target.origin.y, visible.minY + 8) }
        // Before it's on screen, or with Reduce Motion, just take the size.
        guard isVisible, presence.shown, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            setFrame(target, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            context.allowsImplicitAnimation = true
            animator().setFrame(target, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.invalidateShadow() }
        }
    }

    var fittingContentSize: CGSize {
        let s = measure()
        return s.width > 0 && s.height > 0 ? s : frame.size
    }

    override var canBecomeKey: Bool { true }

    /// For the setup and onboarding windows: an ordinary window level, so the permission prompts
    /// and System Settings they open come up in front, and the pointing overlay covers them.
    func behaveLikeWindow() {
        level = .normal
        hidesOnDeactivate = false
    }

    /// Orders the panel in and grows its content from `anchor`.
    func present(from anchor: UnitPoint) {
        generation += 1
        let current = generation
        presence.anchor = anchor
        presence.shown = false
        ignoresMouseEvents = clickThrough
        // Draw the hidden state once, so the first frame on screen is the start of the animation.
        contentView?.layoutSubtreeIfNeeded()
        orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == current else { return }
            withAnimation(Theme.enter) { presence.shown = true }
        }
        // The window shadow is drawn from the content, so redraw it once the content has settled.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.invalidateShadow() }
    }

    /// Shrinks the content back toward its anchor, then takes the panel off screen.
    func dismiss() {
        guard isVisible else { return }
        generation += 1
        let current = generation
        // A panel on its way out takes no more clicks or typing.
        ignoresMouseEvents = true
        makeFirstResponder(nil)
        withAnimation(Theme.exit) { presence.shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + Theme.exitDuration) { [weak self] in
            guard let self, generation == current else { return }
            orderOut(nil)
        }
    }

    /// Places the panel's top-left corner just below and right of `point` (top-left global coordinates),
    /// flipping to stay on the point's screen, and grows it from that point.
    func show(at point: CGPoint, offset: CGFloat = 14) {
        let frame = frame(at: point, offset: offset)
        place(frame)
        present(from: Self.anchor(of: NSPoint(x: point.x, y: Geometry.primaryHeight - point.y), in: frame))
        makeKey()
    }

    /// Where `show(at:)` would put the panel, in AppKit coordinates.
    func frame(at point: CGPoint, offset: CGFloat = 14) -> CGRect {
        let size = fittingContentSize
        let p = NSPoint(x: point.x, y: Geometry.primaryHeight - point.y)
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var origin = CGPoint(x: p.x + offset, y: p.y - offset - size.height)
        if origin.x + size.width > screen.maxX - 8 { origin.x = p.x - offset - size.width }
        if origin.y < screen.minY + 8 { origin.y = p.y + offset }
        origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
        origin.y = min(max(origin.y, screen.minY + 8), screen.maxY - size.height - 8)
        return CGRect(origin: origin, size: size)
    }

    /// Where an AppKit point falls in a frame, as a unit point from the frame's top-left, clamped to its edges.
    static func anchor(of p: CGPoint, in frame: CGRect) -> UnitPoint {
        func unit(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }
        return UnitPoint(x: unit((p.x - frame.minX) / frame.width), y: unit((frame.maxY - p.y) / frame.height))
    }
}

extension View {
    /// Drags the window from any spot that isn't a control. Panels hosting SwiftUI don't move by their
    /// background on their own, because the hosting view claims every mouse-down.
    func draggableWindow() -> some View {
        gesture(WindowDragGesture()).allowsWindowActivationEvents(true)
    }
}

extension View {
    /// Fills the window's height and reports the height the content wants, for `FloatingPanel.setContentHeight`.
    func reportsHeight(padding: CGFloat, _ report: @escaping (CGFloat) -> Void) -> some View {
        fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { report($0 + padding * 2) }
            .frame(maxHeight: .infinity, alignment: .top)
    }
}
