import Foundation

/// A colour as hue, saturation and brightness (0...1 each, sRGB), with the checks that keep a
/// pin readable wherever it lands: over light apps and dark ones, with a white number on top.
public struct HSB: Equatable, Codable, Sendable {
    public var h: Double
    public var s: Double
    public var b: Double

    public init(h: Double, s: Double, b: Double) {
        self.h = h - h.rounded(.down)
        self.s = min(max(s, 0), 1)
        self.b = min(max(b, 0), 1)
    }

    public init(r: Double, g: Double, b blue: Double) {
        let maxC = max(r, g, blue), minC = min(r, g, blue), d = maxC - minC
        var h = 0.0
        if d > 0 {
            switch maxC {
            case r: h = ((g - blue) / d).truncatingRemainder(dividingBy: 6)
            case g: h = (blue - r) / d + 2
            default: h = (r - g) / d + 4
            }
            h /= 6
            if h < 0 { h += 1 }
        }
        self.init(h: h, s: maxC == 0 ? 0 : d / maxC, b: maxC)
    }

    public var rgb: (r: Double, g: Double, b: Double) {
        let i = Int(h * 6) % 6, f = h * 6 - Double(Int(h * 6))
        let p = b * (1 - s), q = b * (1 - f * s), t = b * (1 - (1 - f) * s)
        switch i {
        case 0: return (b, t, p)
        case 1: return (q, b, p)
        case 2: return (p, b, t)
        case 3: return (p, q, b)
        case 4: return (t, p, b)
        default: return (b, p, q)
        }
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let (r, g, b) = rgb
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    public var contrastWithWhite: Double { 1.05 / (luminance + 0.05) }
    public var contrastWithBlack: Double { (luminance + 0.05) / 0.05 }

    /// The band a pin's colour must sit in. At most 0.183 keeps the white 11-point number at 4.5:1
    /// or better, which also keeps the pin distinct on white pages; at least 0.06 keeps it from
    /// sinking into dark ones.
    public static let pinLuminance = 0.06...0.183

    /// The nearest colour inside `pinLuminance`, keeping the hue: too light gets deeper, too dark gets brighter.
    public func readable() -> HSB {
        let band = Self.pinLuminance
        if luminance > band.upperBound {
            return search(lo: 0, hi: b) { HSB(h: h, s: s, b: $0) } accept: { $0.luminance <= band.upperBound }
        }
        if luminance < band.lowerBound {
            let brighter = search(lo: b, hi: 1, lowest: true) { HSB(h: h, s: s, b: $0) } accept: { $0.luminance >= band.lowerBound }
            if brighter.luminance >= band.lowerBound { return brighter }
            // Fully bright and still too dark (deep blue): soften the saturation instead.
            return search(lo: 0, hi: s) { HSB(h: h, s: $0, b: 1) } accept: { $0.luminance >= band.lowerBound }
        }
        return self
    }

    /// The same hue made light enough to read as text on a dark surface of luminance `background`: brighter first,
    /// then less saturated. The pin itself stays darker so its white number reads; this is for words drawn in its colour.
    public func legible(onLuminance background: Double, ratio: Double = 4.5) -> HSB {
        let need = ratio * (background + 0.05) - 0.05
        if luminance >= need { return self }
        let brighter = search(lo: b, hi: 1, lowest: true) { HSB(h: h, s: s, b: $0) } accept: { $0.luminance >= need }
        if brighter.luminance >= need { return brighter }
        return search(lo: 0, hi: s) { HSB(h: h, s: $0, b: 1) } accept: { $0.luminance >= need }
    }

    /// Binary search over one channel for the value closest to the original end that `accept` allows.
    private func search(lo: Double, hi: Double, lowest: Bool = false, make: (Double) -> HSB, accept: (HSB) -> Bool) -> HSB {
        var lo = lo, hi = hi
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            // Accepted values pull the search toward `lowest`'s end; rejected ones push it away.
            if accept(make(mid)) != lowest { lo = mid } else { hi = mid }
        }
        return make(lowest ? hi : lo)
    }

    public var hex: String {
        let (r, g, b) = rgb
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    /// Accepts `#RRGGBB`, `RRGGBB` or `#RGB`.
    public init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(r: Double(v >> 16 & 0xFF) / 255, g: Double(v >> 8 & 0xFF) / 255, b: Double(v & 0xFF) / 255)
    }
}

/// One hue's light-to-deep scale, as the Tone slider walks it. The slider keeps the position it was
/// asked for, because `readable()` can map several positions to one colour, and reading the position
/// back from the colour would leave the slider stuck there.
public struct ToneScale: Equatable, Sendable {
    public var hue: Double
    /// Greys have no hue to scale, so their tone runs light grey to dark grey.
    public var gray: Bool
    public var position: Double

    public init(hue: Double, gray: Bool, position: Double) {
        self.hue = hue
        self.gray = gray
        self.position = min(max(position, 0), 1)
    }

    /// The scale and position closest to an existing colour.
    public init(nearest c: HSB) {
        let gray = c.s < 0.05
        let samples = stride(from: 0.0, through: 1.0, by: 0.02)
        let best = samples.min { a, b in
            let x = Self.raw(a, hue: c.h, gray: gray), y = Self.raw(b, hue: c.h, gray: gray)
            return abs(x.s - c.s) + abs(x.b - c.b) < abs(y.s - c.s) + abs(y.b - c.b)
        } ?? 0.5
        self.init(hue: c.h, gray: gray, position: best)
    }

    /// 0 is the lightest, 1 the deepest, before the readability check.
    public static func raw(_ t: Double, hue: Double, gray: Bool) -> HSB {
        let t = min(max(t, 0), 1)
        if gray { return HSB(h: hue, s: 0, b: 0.8 - 0.5 * t) }
        return t < 0.5
            ? HSB(h: hue, s: 0.35 + 0.5 * (t / 0.5), b: 1 - 0.08 * (t / 0.5))
            : HSB(h: hue, s: 0.85 + 0.1 * ((t - 0.5) / 0.5), b: 0.92 - 0.47 * ((t - 0.5) / 0.5))
    }

    public func color(at t: Double) -> HSB { Self.raw(t, hue: hue, gray: gray).readable() }
    public var color: HSB { color(at: position) }

    public mutating func step(by delta: Double) {
        position = min(max(position + delta, 0), 1)
    }
}

/// The pin colours on offer before anyone goes custom. Orange, green and red are left out:
/// they mean "agent is on it", "resolved" and "waiting on you". Each is a fixed colour, not a
/// system one that shifts with the appearance, so a pin looks the same over light and dark apps.
public enum PinPreset: String, CaseIterable, Sendable {
    case blue, indigo, purple, teal, graphite

    public var hsb: HSB {
        switch self {
        case .blue: HSB(h: 0.585, s: 0.85, b: 0.82)
        case .indigo: HSB(h: 0.675, s: 0.62, b: 0.9)
        case .purple: HSB(h: 0.78, s: 0.6, b: 0.79)
        case .teal: HSB(h: 0.5, s: 0.9, b: 0.51)
        case .graphite: HSB(h: 0, s: 0, b: 0.45)
        }
    }
}
