import AppKit
import SwiftUI
import PointCore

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

    /// Places the panel's top-left corner just below and right of `point` (top-left global coordinates),
    /// flipping to stay on the point's screen.
    func show(at point: CGPoint, offset: CGFloat = 14) {
        let size = fittingContentSize
        let p = NSPoint(x: point.x, y: Geometry.primaryHeight - point.y)
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var origin = CGPoint(x: p.x + offset, y: p.y - offset - size.height)
        if origin.x + size.width > screen.maxX - 8 { origin.x = p.x - offset - size.width }
        if origin.y < screen.minY + 8 { origin.y = p.y + offset }
        origin.x = min(max(origin.x, screen.minX + 8), screen.maxX - size.width - 8)
        origin.y = min(max(origin.y, screen.minY + 8), screen.maxY - size.height - 8)
        setFrame(CGRect(origin: origin, size: size), display: true)
        orderFrontRegardless()
        makeKey()
    }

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

/// The note editor: what you clicked, one text field, and Add. Intent, priority and the element's
/// details are a click away rather than always on screen.
struct NoteEditor: View {
    let title: String
    let source: String?
    let details: [String]
    var onSave: (String, Annotation.Intent, Annotation.Severity?) -> Void
    var onCancel: () -> Void

    @State private var text = ""
    @State private var intent: Annotation.Intent = .fix
    @State private var severity: Annotation.Severity? = nil
    @State private var showDetails = false
    @FocusState private var focused: Bool

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        Surface {
            VStack(alignment: .leading, spacing: 8) {
                header
                if showDetails {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(details, id: \.self) { Text($0).lineLimit(2).truncationMode(.middle) }
                    }
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                TextField("What should change?", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .lineLimit(2...8)
                    .focused($focused)
                    .padding(8)
                    .background(.white.opacity(0.06), in: .rect(cornerRadius: Theme.innerRadius))
                    .overlay(RoundedRectangle(cornerRadius: Theme.innerRadius).strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 1))
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        save()
                        return .handled
                    }
                HStack(spacing: 6) {
                    intentMenu
                    severityMenu
                    Spacer(minLength: 8)
                    PillButton(title: "Cancel", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                    PillButton(title: "Add", prominent: true, action: save)
                        .disabled(isEmpty)
                }
            }
        }
        .frame(width: 300)
        .animation(Theme.quick, value: showDetails)
        .onAppear { focused = true }
    }

    private var header: some View {
        Button { showDetails.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(showDetails ? 90 : 0))
                Text(title).lineLimit(1)
                Spacer(minLength: 6)
                if let source {
                    Text(source).font(Theme.mono).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head).layoutPriority(1)
                }
            }
            .font(Theme.caption)
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(showDetails ? "Hide element details" : "Show element details")
    }

    private var intentMenu: some View {
        Menu {
            Picker("Intent", selection: $intent) {
                ForEach(Annotation.Intent.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 3) {
                Text(intent.rawValue.capitalized)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(.white.opacity(0.08), in: .capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("What kind of note this is")
    }

    private var severityMenu: some View {
        Menu {
            Picker("Priority", selection: $severity) {
                Text("No priority").tag(Annotation.Severity?.none)
                ForEach(Annotation.Severity.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: severity == nil ? "flag" : "flag.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(severityColor)
                .frame(width: 28, height: 24)
                .background(.white.opacity(0.08), in: .capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(severity.map { "Priority: \($0.rawValue)" } ?? "Set a priority")
        .accessibilityLabel(severity.map { "Priority \($0.rawValue)" } ?? "No priority")
    }

    private var severityColor: Color {
        switch severity {
        case .blocking: .red
        case .important: .orange
        case .suggestion: .blue
        case nil: .secondary
        }
    }

    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        onSave(t, intent, severity)
    }
}

/// The marker drawn where you clicked while the note is being written.
struct PendingMarker: View {
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "plus")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: Theme.pinSize, height: Theme.pinSize)
            .background(Color.accentColor, in: .circle)
            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
            .scaleEffect(shown ? 1 : 0.4)
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(reduceMotion ? nil : Theme.spring) { shown = true } }
            .accessibilityHidden(true)
    }
}
