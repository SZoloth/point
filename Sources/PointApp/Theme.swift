import SwiftUI

/// Point's overlays share one look: a small dark surface over whatever app you are pointing at,
/// so they read the same on light and dark screens.
enum Theme {
    static let innerRadius: CGFloat = 8
    static let padding: CGFloat = 12
    /// Outer corners are the inner radius plus the padding, so nested corners stay concentric.
    static func radius(padding: CGFloat) -> CGFloat { innerRadius + padding }
    static let body = Font.system(size: 13)
    static let caption = Font.system(size: 11)
    static let mono = Font.system(size: 11, design: .monospaced)
    static let pinSize: CGFloat = 20
    static let spring = Animation.spring(duration: 0.28, bounce: 0.22)
    /// A strong ease-out: moves at once, then settles. Hover, focus and small state changes.
    static let quick = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.16)
    /// Panels arriving: the same curve, long enough to see where they came from.
    static let enter = Animation.timingCurve(0.23, 1, 0.32, 1, duration: enterDuration)
    static let enterDuration = 0.22
    /// Panels leaving get out of the way faster than they arrived.
    static let exit = Animation.timingCurve(0.4, 0, 1, 1, duration: 0.12)
    static let exitDuration = 0.12
    static let acknowledged = Color.orange
    /// Pins, the draft marker and the hover ring wear the colour picked during onboarding.
    @MainActor static var pin: Color { PinPalette.shared.color }

    /// Fades in while moving a few points; with Reduce Motion it only fades.
    static func rise(_ y: CGFloat, reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: y))
    }
}

/// "1 note", "3 notes": the count with the noun in agreement, using Foundation's grammar rules.
func noteCount(_ n: Int) -> String {
    String(AttributedString(localized: "^[\(n) note](inflect: true)").characters)
}

/// The dark panel every Point surface sits on.
struct Surface<Content: View>: View {
    var padding: CGFloat = Theme.padding
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radius(padding: padding), style: .continuous)
        content
            .padding(padding)
            .background(.black.opacity(0.78), in: shape)
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
            .environment(\.colorScheme, .dark)
    }
}

/// Every Point control answers the pointer: it brightens on hover and gives slightly when pressed.
struct PressableStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration, pressedScale: pressedScale)
    }

    private struct PressableBody: View {
        let configuration: ButtonStyleConfiguration
        let pressedScale: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .brightness(hovering && isEnabled && !configuration.isPressed ? 0.08 : 0)
                .scaleEffect(configuration.isPressed && isEnabled ? pressedScale : 1)
                .animation(Theme.quick, value: configuration.isPressed)
                .animation(Theme.quick, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// A small text button for Point's dark surfaces. `prominent` is the one primary action.
struct PillButton: View {
    let title: String
    var prominent = false
    /// Grey at rest, like any secondary action; red and filled only while it asks to be confirmed.
    var destructive = false
    var confirming = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .contentTransition(.opacity)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .fontWeight(destructive && confirming ? .semibold : .medium)
                .foregroundStyle(!isEnabled ? AnyShapeStyle(.tertiary) : prominent || (destructive && confirming) ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                // A disabled primary button goes grey rather than dim blue, so it can't read as ready.
                .background(destructive && confirming ? Color.red : prominent && isEnabled ? Color.accentColor : .white.opacity(isEnabled ? 0.08 : 0.05), in: .capsule)
                .animation(Theme.quick, value: confirming)
                .contentShape(.capsule)
                .animation(Theme.quick, value: isEnabled)
        }
        .buttonStyle(PressableStyle())
    }
}

/// A text field on a dark surface, with a focus ring that fades in rather than snapping on.
struct FieldBackground: ViewModifier {
    let focused: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous)
        content
            .padding(8)
            .background(.white.opacity(0.06), in: shape)
            .overlay(shape.strokeBorder(Color.accentColor.opacity(focused ? 1 : 0), lineWidth: 1))
            .animation(Theme.quick, value: focused)
    }
}

extension View {
    func fieldBackground(focused: Bool) -> some View { modifier(FieldBackground(focused: focused)) }
}

/// A toast's leading symbol, which bounces once as the toast arrives.
struct ToastSymbol: View {
    let name: String
    @State private var arrived = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 15))
            .foregroundStyle(.green)
            .symbolEffect(.bounce, value: arrived)
            .onAppear { if !reduceMotion { arrived = true } }
            .accessibilityHidden(true)
    }
}

/// A short message with an optional leading symbol, on the shared dark surface.
struct ToastView: View {
    let message: String
    var symbol: String?

    var body: some View {
        Surface(padding: 10) {
            HStack(spacing: 8) {
                if let symbol { ToastSymbol(name: symbol) }
                Text(message).font(Theme.body).frame(maxWidth: 300, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
