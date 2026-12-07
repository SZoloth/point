import AppKit
import SwiftUI
import PointCore

/// The pin colour: one of the presets or a custom colour, saved, and always passed through
/// `HSB.readable()` so it holds up over light and dark apps.
@MainActor @Observable
final class PinPalette {
    static let shared = PinPalette()

    enum Choice: Equatable {
        case preset(PinPreset)
        case custom
    }

    var choice: Choice {
        didSet { save() }
    }
    var custom: HSB {
        didSet { save() }
    }
    /// Where the Tone slider is, kept apart from the colour so the slider never sticks.
    private(set) var tone: ToneScale

    private init() {
        let d = UserDefaults.standard
        let saved = d.string(forKey: "pinColor")
        let custom = d.string(forKey: "pinCustomColor").flatMap(HSB.init(hex:))?.readable() ?? PinPreset.blue.hsb
        self.custom = custom
        tone = ToneScale(nearest: custom)
        if saved == "custom" { choice = .custom } else { choice = .preset(saved.flatMap(PinPreset.init) ?? .blue) }
    }

    var hsb: HSB {
        switch choice {
        case .preset(let p): p.hsb
        case .custom: custom
        }
    }

    var color: Color { hsb.color }

    /// The last custom colour asked for had to change to stay readable.
    var adjusted = false

    /// Sets the custom colour, made readable, and selects it.
    func setCustom(_ c: HSB) {
        let safe = c.readable()
        adjusted = abs(safe.luminance - c.luminance) > 0.01
        custom = safe
        tone = ToneScale(nearest: safe)
        choice = .custom
    }

    /// Moves the Tone slider to `position` and takes the colour there.
    func setTone(_ position: Double) {
        tone.position = min(max(position, 0), 1)
        let raw = ToneScale.raw(tone.position, hue: tone.hue, gray: tone.gray)
        let safe = tone.color
        adjusted = abs(safe.luminance - raw.luminance) > 0.01
        custom = safe
        choice = .custom
    }

    private func save() {
        let d = UserDefaults.standard
        switch choice {
        case .preset(let p): d.set(p.rawValue, forKey: "pinColor")
        case .custom: d.set("custom", forKey: "pinColor")
        }
        d.set(custom.hex, forKey: "pinCustomColor")
    }
}

extension HSB {
    var color: Color {
        let (r, g, b) = rgb
        return Color(.sRGB, red: r, green: g, blue: b)
    }

    init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? color
        self.init(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent))
    }
}

/// Preset swatches plus a custom one. Picking custom opens hue and tone strips, a hex field and
/// an eyedropper, with the pin previewed over a light and a dark page.
struct PinColorPicker: View {
    var palette = PinPalette.shared
    var alignment: HorizontalAlignment = .center
    @Namespace private var ring

    var body: some View {
        VStack(alignment: alignment, spacing: 14) {
            HStack(spacing: 10) {
                ForEach(PinPreset.allCases, id: \.self) { p in
                    swatch(selected: palette.choice == .preset(p), label: p.rawValue.capitalized) {
                        Circle().fill(p.hsb.color)
                    } action: {
                        palette.choice = .preset(p)
                    }
                }
                swatch(selected: palette.choice == .custom, label: "Custom colour") {
                    ZStack {
                        Circle().fill(AngularGradient(colors: Self.rainbow, center: .center))
                        if palette.choice == .custom {
                            Circle().fill(palette.custom.color).padding(4)
                        }
                    }
                } action: {
                    palette.choice = .custom
                }
            }
            if palette.choice == .custom {
                CustomColorEditor(palette: palette)
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0.2), value: palette.choice)
    }

    static let rainbow: [Color] = stride(from: 0.0, through: 1.0, by: 1.0 / 12).map { Color(hue: $0, saturation: 0.8, brightness: 0.95) }

    private func swatch(selected: Bool, label: String, @ViewBuilder fill: () -> some View, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.spring(duration: 0.3, bounce: 0.25)) { action() }
        } label: {
            fill()
                .frame(width: 22, height: 22)
                .overlay {
                    if selected {
                        Circle().strokeBorder(.white, lineWidth: 2)
                            .padding(-4)
                            .matchedGeometryEffect(id: "ring", in: ring)
                    }
                }
                .frame(width: 30, height: 30)
                .contentShape(.circle)
        }
        .buttonStyle(PressableStyle(pressedScale: 0.9))
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct CustomColorEditor: View {
    @Bindable var palette: PinPalette
    @State private var hexText = ""
    @State private var hexInvalid = false
    @FocusState private var hexFocused: Bool
    @State private var sampler: NSColorSampler?
    /// The preset hue the hue strip last snapped to, so the trackpad ticks once per preset.
    @State private var snappedHue: Double?

    private static let width: CGFloat = 250
    private static let presetHues = PinPreset.allCases.map(\.hsb).filter { $0.s > 0 }.map(\.h)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ColorStrip(
                label: "Hue",
                gradient: PinColorPicker.rainbow,
                value: palette.custom.h,
                knob: palette.custom.color,
                width: Self.width,
                describe: { "\(Int(($0 * 360).rounded())) degrees" }
            ) { setHue(min($0, 0.999)) }
            ColorStrip(
                label: "Tone",
                gradient: stride(from: 0.0, through: 1.0, by: 0.25).map { palette.tone.color(at: $0).color },
                value: palette.tone.position,
                knob: palette.custom.color,
                width: Self.width,
                describe: { $0 < 0.34 ? "Light" : $0 < 0.67 ? "Medium" : "Deep" }
            ) { palette.setTone($0) }
            HStack(spacing: 8) {
                TextField("#RRGGBB", text: $hexText)
                    .textFieldStyle(.plain)
                    .font(Theme.mono)
                    .frame(width: 70)
                    .focused($hexFocused)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(.white.opacity(0.06), in: .rect(cornerRadius: Theme.innerRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous).strokeBorder(hexInvalid ? .red : hexFocused ? Color.accentColor : .clear, lineWidth: 1))
                    .onSubmit(applyHex)
                    .onChange(of: hexFocused) { if !hexFocused { applyHex() } }
                    .accessibilityLabel("Hex colour")
                Button {
                    let s = NSColorSampler()
                    sampler = s
                    s.show { picked in
                        if let picked { palette.setCustom(HSB(picked)) }
                        sampler = nil
                    }
                } label: {
                    Image(systemName: "eyedropper")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 28, height: 24)
                        .background(.white.opacity(0.08), in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(PressableStyle())
                .help("Pick a colour from your screen")
                .accessibilityLabel("Pick a colour from your screen")
                Spacer(minLength: 8)
                PinPreview(color: palette.custom.color, page: .white)
                PinPreview(color: palette.custom.color, page: Color(white: 0.11))
            }
            .frame(width: Self.width)
            // Room for a two-line note is always kept, so the strips never move under the pointer.
            Text(warning ?? " ")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
                .frame(width: Self.width, alignment: .leading)
                .contentTransition(.opacity)
        }
        .animation(Theme.quick, value: warning)
        .onAppear { hexText = palette.custom.hex }
        // The field only commits on Return or leaving it, so any change to the colour comes from elsewhere.
        .onChange(of: palette.custom) {
            hexText = palette.custom.hex
            hexInvalid = false
        }
    }

    /// Dragging past a preset's hue snaps to it, with a tick on the trackpad.
    private func setHue(_ h: Double) {
        var h = h
        if let near = Self.presetHues.first(where: { abs($0 - h) < 0.012 }) {
            h = near
            if snappedHue != near { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
            snappedHue = near
        } else {
            snappedHue = nil
        }
        let base = palette.custom.s < 0.15 ? ToneScale.raw(0.5, hue: h, gray: false) : HSB(h: h, s: palette.custom.s, b: palette.custom.b)
        palette.setCustom(base)
    }

    private func applyHex() {
        guard let c = HSB(hex: hexText) else {
            hexInvalid = !hexText.isEmpty
            return
        }
        hexInvalid = false
        palette.setCustom(c)
        hexText = palette.custom.hex
    }

    /// Point already uses red, orange and green to mean something on a pin; and a colour too light
    /// or too dark for every page gets moved, which would otherwise look like the picker ignoring you.
    private var warning: String? {
        if palette.adjusted { return "Adjusted so the pin stands out on light and dark pages." }
        let c = palette.custom
        guard c.s > 0.3 else { return nil }
        let d = c.h * 360
        if d < 12 || d > 340 { return "Close to the red dot that means the agent is waiting on you." }
        if (15...48).contains(d) { return "Close to the orange that means an agent is on it." }
        if (85...160).contains(d) { return "Close to the green that means a note is resolved." }
        return nil
    }
}

/// A pin as it will look over a light page or a dark one.
private struct PinPreview: View {
    let color: Color
    let page: Color

    var body: some View {
        PinFace(number: 1, color: color)
            .frame(width: 34, height: 26)
            .background(page, in: .rect(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

/// A gradient track with a draggable knob that grows while held. Arrow keys and VoiceOver adjust it too.
private struct ColorStrip: View {
    let label: String
    let gradient: [Color]
    let value: Double
    let knob: Color
    let width: CGFloat
    let describe: (Double) -> String
    let onChange: (Double) -> Void
    @State private var dragging = false
    @FocusState private var focused: Bool

    private let knobSize: CGFloat = 18

    var body: some View {
        let travel = width - knobSize
        ZStack(alignment: .leading) {
            Capsule()
                .fill(LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing))
                .frame(height: 10)
                // The keyboard focus ring, drawn around the track since the system one is off.
                .overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: 2).padding(-3).opacity(focused ? 1 : 0))
                .padding(.horizontal, knobSize / 2 - 2)
                .animation(Theme.quick, value: focused)
            Circle()
                .fill(knob)
                .frame(width: knobSize, height: knobSize)
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.35), radius: dragging ? 4 : 1.5, y: 1)
                .scaleEffect(dragging ? 1.3 : 1)
                .offset(x: travel * min(max(value, 0), 1))
                .animation(.spring(duration: 0.25, bounce: 0.3), value: dragging)
        }
        .frame(width: width, height: 24)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                dragging = true
                onChange(Double((g.location.x - knobSize / 2) / travel).clamped)
            }
            .onEnded { _ in dragging = false })
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { onChange((value - 0.02).clamped); return .handled }
        .onKeyPress(.rightArrow) { onChange((value + 0.02).clamped); return .handled }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(describe(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange((value + 0.05).clamped)
            case .decrement: onChange((value - 0.05).clamped)
            @unknown default: break
            }
        }
    }
}

private extension Double {
    var clamped: Double { Swift.min(Swift.max(self, 0), 1) }
}
