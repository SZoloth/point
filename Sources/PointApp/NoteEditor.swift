import AppKit
import SwiftUI
import PointCore

/// The note editor: what you clicked, one text field, and Add. The element's details are a click away.
struct NoteEditor: View {
    let title: String
    let source: String?
    let details: [String]
    /// The picture taken when you clicked, shown small so you can see what would be attached.
    var screenshot: String?
    var onSave: (String) -> Void
    var onCancel: () -> Void
    /// Called after the picture is deleted; the note is then saved without it.
    var onRemoveScreenshot: () -> Void = {}

    @State private var thumbnail: NSImage?
    @State private var text = ""
    @State private var showDetails = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(title: String, source: String?, details: [String], screenshot: String? = nil,
         onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void, onRemoveScreenshot: @escaping () -> Void = {}) {
        self.title = title
        self.source = source
        self.details = details
        self.screenshot = screenshot
        self.onSave = onSave
        self.onCancel = onCancel
        self.onRemoveScreenshot = onRemoveScreenshot
        _thumbnail = State(initialValue: screenshot.flatMap { NSImage(contentsOfFile: $0) })
    }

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
                if let thumbnail {
                    picture(thumbnail)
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
        .animation(Theme.quick, value: thumbnail != nil)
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

    /// The attached picture with a way to take it off, in case it caught something that isn't part of the note.
    private func picture(_ image: NSImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous)
        return Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(height: 44)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
            .overlay(alignment: .topTrailing) {
                Button {
                    thumbnail = nil
                    onRemoveScreenshot()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 14, height: 14)
                        .background(.black.opacity(0.65), in: .circle)
                        .padding(3)
                        .contentShape(.rect)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Remove picture")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        onSave(t)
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
    var multi = false
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PinFace(number: number.value, color: Theme.pin, multi: multi)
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
    /// A note on several elements (a drag) is a rounded square, so it reads as a group at a glance.
    var multi = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: multi ? 6 : Theme.pinSize / 2, style: .continuous)
        Text("\(number)")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .frame(width: Theme.pinSize, height: Theme.pinSize)
            .background(color, in: shape)
            .overlay(shape.strokeBorder(.white, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
    }
}
