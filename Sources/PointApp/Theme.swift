import SwiftUI

/// Point's overlays share one look: a small dark surface over whatever app you are pointing at,
/// so they read the same on light and dark screens.
enum Theme {
    static let radius: CGFloat = 12
    static let innerRadius: CGFloat = 8
    static let padding: CGFloat = 12
    static let body = Font.system(size: 13)
    static let caption = Font.system(size: 11)
    static let mono = Font.system(size: 11, design: .monospaced)
    static let pinSize: CGFloat = 20
    static let spring = Animation.spring(duration: 0.28, bounce: 0.22)
    static let quick = Animation.easeOut(duration: 0.12)
    static let acknowledged = Color.orange
}

/// The dark panel every Point surface sits on.
struct Surface<Content: View>: View {
    var padding: CGFloat = Theme.padding
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .background(.black.opacity(0.78), in: .rect(cornerRadius: Theme.radius))
            .background(.ultraThinMaterial, in: .rect(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
            .environment(\.colorScheme, .dark)
    }
}

/// A small text button for Point's dark surfaces. `prominent` is the one primary action.
struct PillButton: View {
    let title: String
    var prominent = false
    var destructive = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .foregroundStyle(prominent ? .white : destructive ? .red : .secondary)
                .background(prominent ? Color.accentColor : .white.opacity(0.08), in: .capsule)
                .contentShape(.capsule)
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
    }
}
