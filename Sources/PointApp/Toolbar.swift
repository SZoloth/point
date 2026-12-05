import AppKit
import SwiftUI

@MainActor @Observable
final class ToolbarModel {
    var count = 0
    /// Open notes where the agent asked something and is waiting for an answer.
    var waiting = 0
    var pinsHidden = false
    var copied = false
    var confirmingClear = false
    /// The notes "Clear N?" will dismiss, fixed when the confirm opens so a note that arrives meanwhile is kept.
    var clearing: [String] = []

    var onTogglePins: () -> Void = {}
    var onCopy: () -> Bool = { false }
    var openIDs: () -> [String] = { [] }
    var onClear: ([String]) -> Void = { _ in }
    var onClose: () -> Void = {}
}

/// The pill that stays on screen while you point: how many notes are open, and the actions that work on all of them.
struct Toolbar: View {
    @Bindable var model: ToolbarModel

    var body: some View {
        HStack(spacing: 2) {
            Text(summary)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(model.count)))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .padding(.trailing, 4)
            icon(model.pinsHidden ? "eye.slash" : "eye", help: model.pinsHidden ? "Show pins" : "Hide pins") {
                model.onTogglePins()
            }
            icon(model.copied ? "checkmark" : "doc.on.doc", help: "Copy notes as Markdown (⌥⇧C)") {
                guard model.onCopy() else { return }
                withAnimation(Theme.quick) { model.copied = true }
            }
            .disabled(model.count == 0)
            if model.confirmingClear {
                Button {
                    model.onClear(model.clearing)
                    withAnimation(Theme.quick) { model.confirmingClear = false }
                } label: {
                    Text("Clear \(model.clearing.count)?")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(.red, in: .capsule)
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            } else {
                icon("trash", help: "Clear all notes") {
                    model.clearing = model.openIDs()
                    guard !model.clearing.isEmpty else { return }
                    withAnimation(Theme.quick) { model.confirmingClear = true }
                }
                .disabled(model.count == 0)
            }
            Divider().frame(height: 16).padding(.horizontal, 4)
            icon("xmark", help: "Stop pointing (Esc)") { model.onClose() }
        }
        .padding(4)
        .background(.black.opacity(0.82), in: .capsule)
        .background(.ultraThinMaterial, in: .capsule)
        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .environment(\.colorScheme, .dark)
        .fixedSize()
        // Each reset is cancelled when its state changes again, so a stale timer can't close a fresh confirm.
        .task(id: model.copied) {
            guard model.copied, (try? await Task.sleep(for: .seconds(1.2))) != nil else { return }
            withAnimation(Theme.quick) { model.copied = false }
        }
        .task(id: model.confirmingClear) {
            guard model.confirmingClear, (try? await Task.sleep(for: .seconds(3))) != nil else { return }
            withAnimation(Theme.quick) { model.confirmingClear = false }
        }
    }

    private var summary: String {
        if model.count == 0 { return "Click anything to add a note" }
        let notes = model.count == 1 ? "1 note" : "\(model.count) notes"
        guard model.waiting > 0 else { return notes }
        return "\(notes) · \(model.waiting) waiting on you"
    }

    private func icon(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        ToolbarIcon(name: name, help: help, action: action)
    }
}

private struct ToolbarIcon: View {
    let name: String
    let help: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .background(.white.opacity(hovering ? 0.10 : 0), in: .circle)
                .contentShape(.circle)
                .opacity(isEnabled ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Floats the toolbar above the pointing overlay, bottom right of the screen you're working on.
@MainActor
final class ToolbarPanel {
    let model = ToolbarModel()
    private var panel: FloatingPanel?
    private var rightEdge: CGFloat = 0
    private var resizeObserver: NSObjectProtocol?

    func show() {
        if panel == nil {
            let p = FloatingPanel(content: Toolbar(model: model), size: CGSize(width: 400, height: 36))
            p.level = .popUpMenu
            p.isMovableByWindowBackground = false
            // When "Clear?" widens the pill, grow leftward so the close button stays put.
            resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: p, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel, abs(panel.frame.maxX - self.rightEdge) > 0.5 else { return }
                    panel.setFrameOrigin(NSPoint(x: self.rightEdge - panel.frame.width, y: panel.frame.minY))
                }
            }
            panel = p
        }
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let size = panel.fittingContentSize
        rightEdge = screen.maxX - 20
        panel.setFrame(CGRect(x: rightEdge - size.width, y: screen.minY + 20, width: size.width, height: size.height), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        model.confirmingClear = false
        panel?.orderOut(nil)
    }

    /// Takes the toolbar out of the way of a screenshot without leaving annotate mode.
    func conceal() { panel?.alphaValue = 0 }
    func reveal() { panel?.alphaValue = 1 }

    /// The toolbar's frame in AppKit coordinates, for placing messages above it.
    var frame: CGRect? { panel?.isVisible == true ? panel?.frame : nil }
}
