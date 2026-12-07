import AppKit
import SwiftUI
import PointCore

/// The line above an editor: what you selected, and where its source is. Click to show the element's details.
struct ElementHeader: View {
    let title: String
    let source: String?
    @Binding var showDetails: Bool

    var body: some View {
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
}

/// The one card for a selection: what you grabbed, whether to point at it, pull it or both, and a field for each.
/// Return saves, Shift-Return starts a new line in the note, Esc throws the selection away.
struct SelectionCard: View {
    let title: String
    let source: String?
    let details: [String]
    let image: NSImage?
    let imageSize: CGSize
    /// Sets that already exist, offered under the reference field so the same name is reused rather than misspelled.
    var sets: [String] = []
    /// A capture can fail while the other works; its segment is then off and the card saves only what worked.
    var canPoint = true
    var canPull = true
    /// Called when the segment changes, so the marker can follow.
    var onChoice: (SelectionChoice) -> Void = { _ in }
    /// The choice, the note text, and the raw reference line ("@name" words included) or nil if it is empty.
    var onSave: (SelectionChoice, String, String?) -> Void
    var onDiscard: () -> Void

    @State private var choice: SelectionChoice
    @State private var note = ""
    @State private var reference = ""
    @State private var showDetails = false
    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Field { case note, reference }

    init(title: String, source: String?, details: [String], image: NSImage?, imageSize: CGSize, sets: [String] = [],
         canPoint: Bool = true, canPull: Bool = true, initial: SelectionChoice,
         onChoice: @escaping (SelectionChoice) -> Void = { _ in },
         onSave: @escaping (SelectionChoice, String, String?) -> Void, onDiscard: @escaping () -> Void) {
        self.title = title
        self.source = source
        self.details = details
        self.image = image
        self.imageSize = imageSize
        self.sets = sets
        self.canPoint = canPoint
        self.canPull = canPull
        self.onChoice = onChoice
        self.onSave = onSave
        self.onDiscard = onDiscard
        _choice = State(initialValue: initial)
    }

    private var noteIsEmpty: Bool { note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var canSave: Bool { !(choice.savesNote && noteIsEmpty) }

    var body: some View {
        Surface(padding: PullLayout.cardPadding) {
            VStack(alignment: .leading, spacing: 10) {
                if image != nil {
                    PullPicture(image: image, size: imageSize)
                }
                ElementHeader(title: title, source: source, showDetails: $showDetails)
                if showDetails {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(details, id: \.self) { Text($0).lineLimit(2).truncationMode(.middle) }
                    }
                    .font(Theme.caption)
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                    .transition(Theme.rise(-4, reduceMotion: reduceMotion))
                }
                ChoiceControl(choice: $choice, canPoint: canPoint, canPull: canPull)
                fields
                footer
            }
        }
        .frame(width: PullLayout.cardWidth)
        .animation(Theme.quick, value: showDetails)
        .onAppear { focus = choice.savesNote ? .note : .reference }
        .onChange(of: choice) { _, new in
            onChoice(new)
            // Keep typing where you were if that field is still there, otherwise start at the first one.
            if (focus == .note && !new.savesNote) || (focus == .reference && !new.savesPull) || focus == nil {
                focus = new.savesNote ? .note : .reference
            }
        }
    }

    private var fields: some View {
        // In Both, the two groups sit further apart than a label from its own field.
        VStack(alignment: .leading, spacing: choice == .both ? 16 : 10) {
            if choice.savesNote {
                VStack(alignment: .leading, spacing: 6) {
                    if choice == .both { fieldLabel(.point) }
                    TextField("What should change?", text: $note, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(Theme.body)
                        .lineLimit(2...8)
                        .focused($focus, equals: .note)
                        .fieldBackground(focused: focus == .note)
                        .onKeyPress(.return, phases: .down) { press in
                            if press.modifiers.contains(.shift) { return .ignored }
                            save()
                            return .handled
                        }
                        .onKeyPress(.tab, phases: .down) { _ in moveFocus(to: .reference) }
                        .onKeyPress(.escape, phases: .down) { _ in discard() }
                }
                .transition(Theme.rise(-4, reduceMotion: reduceMotion))
            }
            if choice.savesPull {
                VStack(alignment: .leading, spacing: 6) {
                    if choice == .both { fieldLabel(.pull) }
                    // Once sets exist their chips show the @name syntax, so the hint only teaches it before then.
                    TextField(sets.isEmpty ? "What do you like? @name files it in a set" : "What do you like?", text: $reference)
                        .textFieldStyle(.plain)
                        .font(Theme.body)
                        .focused($focus, equals: .reference)
                        .fieldBackground(focused: focus == .reference)
                        .onSubmit { save() }
                        .onKeyPress(.tab, phases: .down) { _ in moveFocus(to: .note) }
                        .onKeyPress(.escape, phases: .down) { _ in discard() }
                    if !sets.isEmpty {
                        SetChips(sets: sets, typed: Set(PullSet.mentions(in: reference))) { toggle($0) }
                    }
                }
                .transition(Theme.rise(-4, reduceMotion: reduceMotion))
            }
        }
        .animation(Theme.quick, value: choice)
    }

    /// In Both, each field is named with the same mark and word as its segment.
    private func fieldLabel(_ kind: SelectionChoice) -> some View {
        HStack(spacing: 6) {
            ChoiceMark(choice: kind)
            Text(kind == .point ? "Point" : "Pull")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button(action: onDiscard) { KeyHint(key: "esc", label: "Discard") }
                .buttonStyle(PressableStyle(pressedScale: 0.98))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Discard")
            Spacer(minLength: 8)
            PillButton(title: saveTitle, prominent: true, action: save)
                .disabled(!canSave)
        }
    }

    private var saveTitle: String {
        switch choice {
        case .point: "Add note"
        case .pull: "Save pull"
        case .both: "Save both"
        }
    }

    /// Tab moves between the two fields when both are showing; otherwise it does nothing here.
    private func moveFocus(to field: Field) -> KeyPress.Result {
        guard choice == .both else { return .ignored }
        focus = field
        return .handled
    }

    private func discard() -> KeyPress.Result {
        onDiscard()
        return .handled
    }

    private func save() {
        guard canSave else { return }
        let line = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        onSave(choice, note.trimmingCharacters(in: .whitespacesAndNewlines), choice.savesPull && !line.isEmpty ? line : nil)
    }

    /// A chip adds "@name" to the line, or takes it out if it is already there.
    private func toggle(_ name: String) {
        if PullSet.mentions(in: reference).contains(name) {
            reference = PullSet.removing(name, from: reference)
        } else {
            reference = (reference.trimmingCharacters(in: .whitespaces) + " @" + name).trimmingCharacters(in: .whitespaces)
        }
        focus = .reference
    }
}

/// Point, Pull or Both: three equal segments on a track, with a thumb that slides to the one you pick.
/// ⌘1, ⌘2 and ⌘3 pick them. A segment is off when its capture failed.
private struct ChoiceControl: View {
    @Binding var choice: SelectionChoice
    let canPoint: Bool
    let canPull: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var segments: [(choice: SelectionChoice, title: String, enabled: Bool, key: KeyEquivalent)] {
        [(.point, "Point", canPoint, "1"), (.pull, "Pull", canPull, "2"), (.both, "Both", canPoint && canPull, "3")]
    }

    var body: some View {
        let index = CGFloat(segments.firstIndex { $0.choice == choice } ?? 0)
        GeometryReader { geo in
            let width = (geo.size.width - 4) / 3
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.white.opacity(0.16))
                    .frame(width: width, height: 22)
                    .offset(x: 2 + width * index, y: 2)
                    .animation(reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.2), value: choice)
                HStack(spacing: 0) {
                    ForEach(segments, id: \.title) { segment in
                        let selected = choice == segment.choice
                        Button { choice = segment.choice } label: {
                            HStack(spacing: 5) {
                                ChoiceMark(choice: segment.choice).opacity(segment.enabled ? 1 : 0.4)
                                Text(segment.title)
                            }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(!segment.enabled ? AnyShapeStyle(.tertiary) : selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(!segment.enabled)
                        .keyboardShortcut(segment.key, modifiers: .command)
                        .accessibilityLabel(segment.title)
                        .help("\(segment.title)  ⌘\(segment.key.character)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(2)
                .animation(Theme.quick, value: choice)
            }
        }
        .frame(height: 26)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Save as")
    }
}

/// The ring's language in small: a solid pin-coloured dot is Point, a dashed teal ring is Pull, Both shows the two.
/// Every mark sits in the same 8 pt box, so the words after them line up.
struct ChoiceMark: View {
    let choice: SelectionChoice

    var body: some View {
        HStack(spacing: 3) {
            if choice.savesNote { Circle().fill(Theme.pin).frame(width: 7, height: 7).frame(width: 8, height: 8) }
            if choice.savesPull {
                Circle()
                    .strokeBorder(Color(nsColor: OverlayView.pullColor), style: StrokeStyle(lineWidth: 1.25, dash: [2, 1.5]))
                    .frame(width: 8, height: 8)
            }
        }
        .accessibilityHidden(true)
    }
}
