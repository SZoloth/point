import AppKit
import SwiftUI
import PointCore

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
