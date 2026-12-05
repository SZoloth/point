import AppKit
import SwiftUI
import PointCore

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    .transition(Theme.rise(-4, reduceMotion: reduceMotion))
                }
                TextField("What should change?", text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .lineLimit(2...8)
                    .focused($focused)
                    .fieldBackground(focused: focused)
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
                    PillButton(title: "Add note", prominent: true, action: save)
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
        .buttonStyle(PressableStyle(pressedScale: 0.98))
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
        .buttonStyle(PressableStyle())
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
        .buttonStyle(PressableStyle())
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

/// The marker drawn where you clicked while the note is being written. It carries the number the
/// note will get and the pin's look, so when you save, the pin seems to stay rather than replace it.
@MainActor @Observable
final class MarkerNumber {
    var value = 1
}

struct PendingMarker: View {
    let number: MarkerNumber
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PinFace(number: number.value, color: .accentColor)
            .opacity(0.9)
            .scaleEffect(shown ? 1 : 0.6)
            .opacity(shown ? 1 : 0)
            .onAppear { withAnimation(reduceMotion ? nil : Theme.spring) { shown = true } }
            .accessibilityHidden(true)
    }
}

/// The numbered dot shared by a pin and the marker that comes before it.
struct PinFace: View {
    let number: Int
    let color: Color

    var body: some View {
        Text("\(number)")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .frame(width: Theme.pinSize, height: Theme.pinSize)
            .background(color, in: .circle)
            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
    }
}
