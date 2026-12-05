import AppKit
import SwiftUI
import TackCore

/// A floating panel that can take keyboard focus without a title bar.
final class FloatingPanel: NSPanel {
    private var measure: () -> CGSize = { .zero }

    init<V: View>(content: V, size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingController(rootView: content)
        host.sizingOptions = [.preferredContentSize]
        contentViewController = host
        measure = { [weak host] in host?.sizeThatFits(in: CGSize(width: size.width, height: 2000)) ?? size }
    }

    var fittingContentSize: CGSize {
        let s = measure()
        return s.width > 0 && s.height > 0 ? s : frame.size
    }

    override var canBecomeKey: Bool { true }

    /// Places the panel beside `anchor` (top-left global coordinates), kept on screen.
    func show(near anchor: CGRect) {
        let size = fittingContentSize
        let a = Geometry.toAppKit(anchor)
        let screen = NSScreen.screens.first { $0.frame.intersects(a) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var origin = CGPoint(x: a.minX, y: a.minY - size.height - 10)
        if origin.y < screen.minY { origin.y = a.maxY + 10 }
        if origin.y + size.height > screen.maxY { origin.y = screen.maxY - size.height - 8 }
        origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
        setFrame(CGRect(origin: origin, size: size), display: true)
        orderFrontRegardless()
        makeKey()
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(14)
            .background(.regularMaterial, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator, lineWidth: 0.5))
    }
}

struct NoteEditor: View {
    let title: String
    let subtitle: String
    var onSave: (String, Annotation.Intent?, Annotation.Severity?) -> Void
    var onCancel: () -> Void

    @State private var text = ""
    @State private var intent: Annotation.Intent? = .fix
    @State private var severity: Annotation.Severity? = nil
    @FocusState private var focused: Bool

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(1)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                TextField("What should change?", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(3...8)
                    .focused($focused)
                    .padding(8)
                    .background(.background.opacity(0.6), in: .rect(cornerRadius: 6))
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        save()
                        return .handled
                    }
                HStack(spacing: 8) {
                    Picker("Intent", selection: $intent) {
                        ForEach(Annotation.Intent.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Picker("Severity", selection: $severity) {
                        Text("No priority").tag(Annotation.Severity?.none)
                        ForEach(Annotation.Severity.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                HStack {
                    Text("Return to pin · Shift-Return for a new line").font(.caption).foregroundStyle(.tertiary)
                    Spacer()
                    Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                    Button("Pin", action: save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .frame(width: 420)
        .onAppear { focused = true }
    }

    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        onSave(t, intent, severity)
    }
}
