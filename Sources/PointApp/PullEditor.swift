import AppKit
import PointCore
import SwiftUI

/// Sizes shared by the card, the dock and the flights between them, so a flight lands exactly on the picture it becomes.
enum PullLayout {
    static let cardWidth: CGFloat = 300
    static let cardPadding: CGFloat = Theme.padding
    static let cardImageMax = CGSize(width: cardWidth - cardPadding * 2, height: 180)
    static let dockPadding: CGFloat = 8
    static let dockImageMax = CGSize(width: 72, height: 54)

    /// The largest size with the pull's shape that fits in `box`.
    static func fit(_ shape: CGSize, in box: CGSize) -> CGSize {
        guard shape.width > 0, shape.height > 0 else { return CGSize(width: box.width, height: box.height * 0.6) }
        let s = min(box.width / shape.width, box.height / shape.height, 1_000)
        return CGSize(width: (shape.width * s).rounded(), height: (shape.height * s).rounded())
    }
}

/// The picture a pull carries, with the hairline every Point image wears.
struct PullPicture: View {
    let image: NSImage?
    let size: CGSize
    var radius: CGFloat = Theme.innerRadius

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                shape.fill(.white.opacity(0.06))
                    .overlay(Image(systemName: "photo").foregroundStyle(.tertiary))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

/// What you just grabbed, lifted off the screen, with one optional line about what you like in it.
/// Return saves, with or without the line; Esc throws the pull away.
struct PullEditor: View {
    let image: NSImage?
    let imageSize: CGSize
    /// Sets that already exist, offered under the field so the same name is reused rather than misspelled.
    var sets: [String] = []
    /// Gets the raw line, "@name" words included; the app splits it into the intent and the sets.
    var onSave: (String?) -> Void
    var onDiscard: () -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        Surface(padding: PullLayout.cardPadding) {
            VStack(alignment: .leading, spacing: 10) {
                PullPicture(image: image, size: imageSize)
                TextField("What do you like? @name files it in a set", text: $text)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .focused($focused)
                    .fieldBackground(focused: focused)
                    .onSubmit { save() }
                    .onKeyPress(.escape, phases: .down) { _ in
                        onDiscard()
                        return .handled
                    }
                if !sets.isEmpty {
                    SetChips(sets: sets, typed: Set(PullSet.mentions(in: text))) { name in toggle(name) }
                }
                HStack(spacing: 12) {
                    KeyHint(key: "return", label: "Save")
                    KeyHint(key: "esc", label: "Discard")
                }
            }
        }
        .frame(width: PullLayout.cardWidth)
        .onAppear { focused = true }
    }

    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        onSave(t.isEmpty ? nil : t)
    }

    /// A chip adds "@name" to the line, or takes it out if it is already there.
    private func toggle(_ name: String) {
        if PullSet.mentions(in: text).contains(name) {
            text = PullSet.removing(name, from: text)
        } else {
            text = (text.trimmingCharacters(in: .whitespaces) + " @" + name).trimmingCharacters(in: .whitespaces)
        }
        focused = true
    }
}

/// The sets that exist, as small buttons. A set named in the line shows as chosen.
private struct SetChips: View {
    let sets: [String]
    let typed: Set<String>
    var onToggle: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(sets.prefix(12), id: \.self) { name in
                    let on = typed.contains(name)
                    Button { onToggle(name) } label: {
                        Text("@" + name)
                            .font(Theme.caption.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.white.opacity(on ? 0.22 : 0.08), in: Capsule())
                            .foregroundStyle(on ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Set \(name)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .animation(Theme.quick, value: typed)
    }
}

private struct KeyHint: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label).font(Theme.caption)
        }
        .foregroundStyle(.secondary)
    }
}

/// The saved pull, docked in the corner like a fresh screenshot. It's already on the clipboard;
/// drag it into an agent, or click to copy it again. It leaves on its own unless the pointer is on it.
struct PullDock: View {
    let number: Int
    var sets: [String] = []
    let image: NSImage?
    let imageSize: CGSize
    let markdown: String
    var onCopy: () -> Void
    var onHover: (Bool) -> Void

    @State private var hovering = false
    @State private var copies = 0

    var body: some View {
        Surface(padding: PullLayout.dockPadding) {
            HStack(spacing: 10) {
                PullPicture(image: image, size: imageSize, radius: 6)
                    .frame(width: PullLayout.dockImageMax.width, height: PullLayout.dockImageMax.height)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pull \(number)" + sets.map { " · @" + $0 }.joined()).font(Theme.body.weight(.semibold)).lineLimit(1)
                    Text(hovering ? "Drag into your agent" : "Copied")
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                        .id(copies)
                }
                .padding(.trailing, 6)
            }
        }
        .fixedSize()
        .contentShape(Rectangle())
        .scaleEffect(hovering ? 1.02 : 1)
        .animation(Theme.quick, value: hovering)
        .onHover { h in
            hovering = h
            onHover(h)
        }
        .onTapGesture {
            onCopy()
            copies += 1
        }
        .onDrag {
            NSItemProvider(object: markdown as NSString)
        } preview: {
            PullPicture(image: image, size: imageSize, radius: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pull \(number)" + (sets.isEmpty ? "" : ", in " + sets.joined(separator: ", ")) + ", copied")
        .accessibilityHint("Drag into your agent, or press to copy again")
        .accessibilityAddTraits(.isButton)
    }
}

/// A picture that travels between two places on screen, so a pull visibly goes from what you
/// grabbed into the card, and from the card into the corner. With Reduce Motion it doesn't fly.
@MainActor
enum PullFlight {
    /// `from` and `to` are AppKit screen frames. Calls `landed` when the picture arrives, and keeps the
    /// picture on top for `linger` more seconds while whatever replaces it fades in underneath.
    static func fly(_ image: NSImage?, from: CGRect, to: CGRect, radius: (from: CGFloat, to: CGFloat), duration: Double = 0.34, linger: Double = Theme.enterDuration, landed: @escaping @MainActor () -> Void) {
        guard let image, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, from.width > 1, to.width > 1 else {
            landed()
            return
        }
        let window = NSWindow(contentRect: from, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .popUpMenu
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSImageView(image: image)
        view.imageScaling = .scaleAxesIndependently
        view.wantsLayer = true
        view.layer?.cornerRadius = radius.from
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        window.contentView = view
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            // Leaves at once and settles gently, like the panels.
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
            context.allowsImplicitAnimation = true
            window.animator().setFrame(to, display: true)
            view.layer?.cornerRadius = radius.to
        } completionHandler: {
            MainActor.assumeIsolated {
                landed()
                DispatchQueue.main.asyncAfter(deadline: .now() + linger) { window.orderOut(nil) }
            }
        }
    }
}
