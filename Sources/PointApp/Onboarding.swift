import AppKit
import CoreGraphics
import SwiftUI
import PointCapture

/// First launch: grant permissions, point at a button and see what an agent would receive, connect an
/// agent, and get a card in a pin colour of your choosing. Progress is saved, because granting Screen Recording
/// makes macOS reopen the app halfway through.
@MainActor @Observable
final class OnboardingModel {
    enum Step: String, CaseIterable {
        case permissions, practice, connect, done
    }

    /// The practice run, in order: waiting for ⌥⇧A, pointing, writing the note, sent.
    enum Practice: Equatable {
        case idle, pointing, writing, sent
    }

    /// What the practice button is called in the editor and in the preview of the note.
    static let practiceTitle = "Button “Save”"
    static let practiceSource = "ProfileView.swift:14"

    var step: Step {
        didSet {
            UserDefaults.standard.set(step.rawValue, forKey: "onboardingStep")
            onStepChange(step)
        }
    }

    let permissions = PermissionState()

    var practice = Practice.idle
    var practiceNote = ""
    /// Keys held right now, so the keycaps press in as you press them.
    var held: Set<String> = []
    var hotkeyAvailable = true
    /// The practice Save button's frame in the onboarding window's content, top-left origin.
    var practiceButton: CGRect = .zero

    var mcpCommand = ""
    /// The second connect option: add Point, then start a Claude Code session that waits for notes.
    var watchToo = false
    var copied = false
    /// Set when an agent's MCP server says hello to Point.
    var agentName: String?
    /// The height the current step needs, which the window follows.
    var height: CGFloat = 0 {
        didSet { if height != oldValue { onHeight?(height) } }
    }
    @ObservationIgnored var onHeight: ((CGFloat) -> Void)?

    var onRelaunch: () -> Void = {}
    @ObservationIgnored var onStepChange: (Step) -> Void = { _ in }
    var onStartPointing: () -> Void = {}
    var onFinish: () -> Void = {}

    /// `step` names the step to open on; otherwise it resumes the saved one.
    init(step: Step? = nil) {
        // An older build saved "welcome", a step that no longer exists; that setup resumes at permissions.
        self.step = step ?? UserDefaults.standard.string(forKey: "onboardingStep").flatMap(Step.init) ?? .permissions
    }

    static var isComplete: Bool { UserDefaults.standard.bool(forKey: "onboarded") }

    /// When this person started using Point, for the card.
    static var since: Date {
        if let date = UserDefaults.standard.object(forKey: "pointingSince") as? Date { return date }
        let now = Date()
        UserDefaults.standard.set(now, forKey: "pointingSince")
        return now
    }

    var command: String {
        guard watchToo else { return mcpCommand }
        return mcpCommand + " && claude \"Watch Point for my notes. Fix each one, resolve it with a summary, and ask with point_reply when one is unclear.\""
    }

    func go(_ next: Step) {
        withAnimation(Theme.enter) { step = next }
    }

    /// The person saved their practice note. Point doesn't save it; the step shows what an agent would get.
    func practiceSent(_ text: String) {
        practiceNote = text
        withAnimation(Theme.enter) { practice = .sent }
    }

    func finish() {
        UserDefaults.standard.set(true, forKey: "onboarded")
        UserDefaults.standard.removeObject(forKey: "onboardingStep")
        onFinish()
    }
}

struct OnboardingView: View {
    @Bindable var model: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 440
    static let padding: CGFloat = 20

    var body: some View {
        Surface(padding: Self.padding) {
            VStack(alignment: .leading, spacing: 0) {
                if model.step != .done { progress.padding(.bottom, 20) }
                ZStack(alignment: .topLeading) {
                    content
                        .id(model.step)
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 24)),
                            removal: .opacity.combined(with: .offset(x: -24))))
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                footer.padding(.top, 28)
            }
            .frame(width: Self.width - Self.padding * 2)
            // The window fits each step, easing to the new height as the step changes.
            .reportsHeight(padding: Self.padding) { model.height = $0 }
        }
        .draggableWindow()
        .task(id: model.copied) {
            guard model.copied, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            withAnimation(Theme.quick) { model.copied = false }
        }
    }

    /// One dot per step before the card; the current one stretches into a bar.
    private var progress: some View {
        let steps = OnboardingModel.Step.allCases.filter { $0 != .done }
        let current = steps.firstIndex(of: model.step) ?? 0
        return HStack(spacing: 5) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, _ in
                Capsule()
                    .fill(i <= current ? PinPalette.shared.color : .white.opacity(0.15))
                    .frame(width: i == current ? 18 : 6, height: 6)
            }
        }
        .animation(Theme.enter, value: model.step)
        .accessibilityElement()
        .accessibilityLabel("Step \(current + 1) of \(steps.count)")
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .permissions: PermissionsStep(model: model)
        case .practice: PracticeStep(model: model)
        case .connect: ConnectStep(model: model)
        case .done: CardStep(model: model)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let back = previous {
                PillButton(title: "Back") { model.go(back) }
            }
            Spacer()
            switch model.step {
            case .permissions:
                PillButton(title: "Continue", prominent: true) { model.go(.practice) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.permissions.accessibility)
            case .practice:
                if model.practice != .sent {
                    PillButton(title: "Skip") { model.go(.connect) }
                }
                PillButton(title: "Continue", prominent: true) { model.go(.connect) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.practice != .sent)
            case .connect:
                PillButton(title: model.agentName == nil ? "Later" : "Continue", prominent: model.agentName != nil) { model.go(.done) }
                    .keyboardShortcut(.defaultAction)
            case .done:
                PillButton(title: "Close") { model.finish() }
                PillButton(title: "Start pointing", prominent: true) {
                    model.finish()
                    model.onStartPointing()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.top, 16)
    }

    private var previous: OnboardingModel.Step? {
        switch model.step {
        case .permissions, .done: nil
        case .practice: .permissions
        case .connect: .practice
        }
    }
}

// MARK: Steps

private struct StepTitle: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 20, weight: .semibold))
            if let detail {
                Text(detail).font(Theme.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// What Point may do, shared by setup and the window that opens when Point is reopened.
@MainActor @Observable
final class PermissionState {
    var accessibility = Inspector.isTrusted
    var screenRecording = CGPreflightScreenCaptureAccess()
    /// macOS only applies a Screen Recording grant after the app reopens, so once it's been asked
    /// for and still isn't on, the row offers to reopen Point.
    /// Point asked for Screen Recording in an earlier launch, so a grant made then should apply now.
    let screenRecordingAskedBefore = UserDefaults.standard.bool(forKey: "screenRecordingAsked")
    var screenRecordingAsked = UserDefaults.standard.bool(forKey: "screenRecordingAsked") {
        didSet { UserDefaults.standard.set(screenRecordingAsked, forKey: "screenRecordingAsked") }
    }

    func refresh() {
        accessibility = Inspector.isTrusted
        screenRecording = CGPreflightScreenCaptureAccess()
    }
}

/// The Accessibility and Screen Recording rows.
struct PermissionRows: View {
    let state: PermissionState
    let onRelaunch: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            PermissionRow(title: "Accessibility", detail: "To see which element you click", granted: state.accessibility,
                          action: PillButton(title: "Allow…") { Inspector.requestTrust() })
            Divider().opacity(0.5)
            PermissionRow(title: "Screen Recording",
                          // Once asked, the grant only applies after a reopen, and Settings stays a click away
                          // in case the request was dismissed.
                          detail: state.screenRecordingAsked && !state.screenRecording
                              ? "Allow Point in [System Settings](point-settings:), then reopen."
                              : "Optional. To attach a picture of it",
                          granted: state.screenRecording,
                          action: screenRecordingAction)
        }
        .background(.white.opacity(0.05), in: .rect(cornerRadius: Theme.innerRadius, style: .continuous))
        // The link only opens Settings. Clearing the entry from here could erase a grant made since this launch,
        // which a running Point can't see until it reopens.
        .environment(\.openURL, OpenURLAction { _ in
            if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(settings)
            }
            return .handled
        })
    }

    @ViewBuilder private var screenRecordingAction: some View {
        if state.screenRecordingAsked {
            PillButton(title: "Reopen Point", action: onRelaunch)
        } else {
            PillButton(title: "Allow…") {
                state.screenRecordingAsked = true
                Inspector.requestScreenRecording()
            }
        }
    }
}

private struct PermissionsStep: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StepTitle(title: "Point", detail: "Point at anything on your Mac, say what's wrong, and your coding agent gets the note.")
            PermissionRows(state: model.permissions, onRelaunch: model.onRelaunch)
            Text("Point sends nothing anywhere. An agent you connect may send notes and pictures to its model provider.")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Settings is another app, so check every second while this step is up.
        .task {
            while !Task.isCancelled {
                model.permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

struct PermissionRow<Action: View>: View {
    let title: String
    let detail: String
    let granted: Bool
    let action: Action
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 15))
                .foregroundStyle(granted ? .green : .secondary)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: granted && !reduceMotion)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.body).lineLimit(1)
                Text(.init(detail))
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .tint(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !granted { action.fixedSize() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .animation(Theme.quick, value: granted)
    }
}

private struct PracticeStep: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepTitle(title: "Try it")
            PracticeCard(model: model)
            instruction
                .frame(minHeight: 64, alignment: .topLeading)
        }
    }

    @ViewBuilder private var instruction: some View {
        switch model.practice {
        case .idle where model.hotkeyAvailable:
            HStack(spacing: 6) {
                Text("Press").foregroundStyle(.secondary)
                ForEach(["⌥", "⇧", "A"], id: \.self) { Keycap(key: $0, lit: model.held.contains($0)) }
                Text("then click Save.").foregroundStyle(.secondary)
            }
            .font(Theme.body)
        case .idle:
            HStack(spacing: 8) {
                PillButton(title: "Start pointing", prominent: true, action: model.onStartPointing)
                Text("then click Save.").font(Theme.body).foregroundStyle(.secondary)
            }
        case .pointing:
            Text("Now click Save.").font(Theme.body).foregroundStyle(.secondary)
        case .writing:
            Text("Say what you'd change, then press Return.").font(Theme.body).foregroundStyle(.secondary)
        case .sent:
            NotePreview(note: model.practiceNote, withPicture: model.permissions.screenRecording)
                .transition(.opacity.combined(with: .offset(y: 6)))
        }
    }
}

/// A small profile card to practise on.
private struct PracticeCard: View {
    @Bindable var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Profile").font(.system(size: 13, weight: .semibold))
            field("Name", "Ada Lovelace")
            field("Email", "ada@example.com")
            HStack {
                Spacer()
                Text("Save")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 24)
                    .background(.blue, in: .rect(cornerRadius: 6, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        if model.practice == .sent {
                            PinFace(number: 1, color: Theme.pin)
                                .offset(x: -10, y: -10)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.practiceButton = $0 }
            }
        }
        .padding(14)
        .background(.white.opacity(0.05), in: .rect(cornerRadius: Theme.innerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Practice card: a profile form with a Save button")
    }

    private func field(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .font(Theme.body)
    }
}

/// Exactly what an agent would get from the practice note: the element, its file, your words,
/// and a picture when Screen Recording is on.
private struct NotePreview: View {
    let note: String
    let withPicture: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Your agent gets").font(Theme.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text("“\(note)”")
                .font(Theme.body)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text("\(OnboardingModel.practiceTitle) · \(OnboardingModel.practiceSource)")
                    .font(Theme.mono)
                if withPicture {
                    Label("Picture", systemImage: "photo")
                        .font(Theme.caption)
                }
            }
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: .rect(cornerRadius: Theme.innerRadius, style: .continuous))
    }
}

private struct ConnectStep: View {
    @Bindable var model: OnboardingModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepTitle(title: "Connect Claude Code", detail: "Run this in your terminal.")
            VStack(spacing: 0) {
                option("Add Point", detail: "Claude can read your notes in any session", selected: !model.watchToo) { model.watchToo = false }
                Divider().opacity(0.5)
                option("Add Point and start watching", detail: "A new session waits for your notes and fixes each one", selected: model.watchToo) { model.watchToo = true }
            }
            .background(.white.opacity(0.05), in: .rect(cornerRadius: Theme.innerRadius, style: .continuous))
            HStack(alignment: .top, spacing: 8) {
                Text(model.command)
                    .font(Theme.mono)
                    .lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentTransition(.opacity)
                PillButton(title: model.copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.command, forType: .string)
                    withAnimation(Theme.quick) { model.copied = true }
                }
            }
            .padding(10)
            .background(.white.opacity(0.05), in: .rect(cornerRadius: Theme.innerRadius, style: .continuous))
            .animation(Theme.quick, value: model.watchToo)
            status
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            if let name = model.agentName {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .symbolEffect(.bounce, value: reduceMotion ? nil : name)
                Text("\(Self.displayName(name)) connected").lineLimit(1).truncationMode(.middle)
            } else {
                ProgressView().controlSize(.small)
                Text("Waiting for Claude Code. Start a new session to connect.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Theme.body)
        .animation(Theme.quick, value: model.agentName)
    }

    static func displayName(_ name: String) -> String {
        name == "claude-code" ? "Claude Code" : name
    }

    private func option(_ title: String, detail: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Theme.pin : .secondary)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.body)
                    Text(detail).font(Theme.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle(pressedScale: 0.99))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: The card

private struct CardStep: View {
    @Bindable var model: OnboardingModel
    @State private var burst = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                MembershipCard(color: PinPalette.shared.color)
                if burst { Confetti(colors: [PinPalette.shared.color, .white, PinPalette.shared.color.opacity(0.6), .yellow]) }
            }
            VStack(spacing: 10) {
                Text("Pick a pin colour").font(Theme.caption.weight(.medium)).foregroundStyle(.secondary)
                PinColorPicker()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 18)
        .onAppear { if !reduceMotion { burst = true } }
        // Take the confetti away once it has fallen, so its timeline stops drawing.
        .task {
            try? await Task.sleep(for: .seconds(2.1))
            burst = false
        }
    }
}

/// The finishing card: your name, the day you started pointing, in your pin colour.
/// It tilts toward the pointer, the way a card in your hand would.
private struct MembershipCard: View {
    let color: Color
    @State private var tilt: CGSize = .zero
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var name: String {
        let full = NSFullUserName()
        return full.isEmpty ? NSUserName() : full
    }

    private var since: String {
        OnboardingModel.since.formatted(.dateTime.month(.wide).year())
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading) {
            HStack {
                Text("POINT")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(2.5)
                Spacer()
                PinFace(number: 1, color: color)
            }
            Spacer()
            Text(name).font(.system(size: 20, weight: .semibold))
            HStack {
                Text("Pointing since \(since)").font(Theme.caption).opacity(0.75)
                Spacer()
                Text("⌥⇧A").font(.system(size: 12, weight: .semibold, design: .rounded)).opacity(0.75)
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(width: 330, height: 200)
        .background {
            shape.fill(LinearGradient(colors: [color, color.mix(with: .black, by: 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
            // A sheen that slides across as the card tilts.
            shape.fill(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.22), .white.opacity(0)],
                                      startPoint: UnitPoint(x: 0.2 - tilt.width / 30, y: 0),
                                      endPoint: UnitPoint(x: 0.8 - tilt.width / 30, y: 1)))
        }
        .overlay(shape.strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        .shadow(color: color.opacity(0.45), radius: 24, y: 12)
        .rotation3DEffect(.degrees(tilt.height), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
        .rotation3DEffect(.degrees(-tilt.width), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
        .scaleEffect(shown ? 1 : 0.9)
        .opacity(shown ? 1 : 0)
        .onContinuousHover { phase in
            guard !reduceMotion else { return }
            withAnimation(.spring(duration: 0.5, bounce: 0.2)) {
                if case .active(let p) = phase {
                    tilt = CGSize(width: (p.x / 330 - 0.5) * 14, height: (p.y / 200 - 0.5) * 14)
                } else {
                    tilt = .zero
                }
            }
        }
        .onAppear { withAnimation(reduceMotion ? nil : .spring(duration: 0.6, bounce: 0.3)) { shown = true } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Point card for \(name), pointing since \(since)")
    }
}

/// One burst of confetti from the middle, then nothing. Shown once, on the card.
private struct Confetti: View {
    let colors: [Color]
    @State private var start = Date()

    private struct Piece {
        let angle: Double, speed: Double, size: CGFloat, spin: Double, color: Int, wide: Bool
    }

    private let pieces: [Piece] = (0..<70).map { i in
        var g = SystemRandomNumberGenerator()
        return Piece(angle: .random(in: -Double.pi * 0.95 ... -Double.pi * 0.05, using: &g),
                     speed: .random(in: 220...520, using: &g),
                     size: .random(in: 4...8, using: &g),
                     spin: .random(in: -9...9, using: &g),
                     color: i,
                     wide: Bool.random(using: &g))
    }

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSince(start)
            Canvas { ctx, size in
                guard t < 2 else { return }
                let origin = CGPoint(x: size.width / 2, y: size.height / 2)
                for p in pieces {
                    let x = origin.x + cos(p.angle) * p.speed * t
                    let y = origin.y + sin(p.angle) * p.speed * t + 0.5 * 900 * t * t
                    var piece = ctx
                    piece.opacity = max(0, 1 - max(0, t - 1.1) / 0.9)
                    piece.translateBy(x: x, y: y)
                    piece.rotate(by: .radians(p.spin * t))
                    let rect = CGRect(x: -p.size / 2, y: -p.size / 4, width: p.wide ? p.size * 1.6 : p.size, height: p.size / 2)
                    piece.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(colors[p.color % colors.count]))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
