import CoreGraphics
import PointCore

/// The dominant colours of a picture, for telling an agent what a reference looks like.
public enum Palette {
    /// Colours closer than this (in 0–255 RGB) count as one.
    static let mergeDistance = 40.0

    public static func extract(from image: CGImage, max count: Int = 6) -> [Swatch] {
        guard count > 0, let pixels = sample(image) else { return [] }
        // 4 bits per channel: a bin keeps its pixels' exact sum, so its colour is their average.
        var bins: [Int: (n: Double, r: Double, g: Double, b: Double)] = [:]
        var opaque = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Int(pixels[i + 3])
            guard a > 0 else { continue }
            // The context holds premultiplied colour; undo it so a half-covered edge pixel keeps its hue.
            let r = min(Int(pixels[i]) * 255 / a, 255), g = min(Int(pixels[i + 1]) * 255 / a, 255), b = min(Int(pixels[i + 2]) * 255 / a, 255)
            let key = (r >> 4) << 8 | (g >> 4) << 4 | (b >> 4)
            let old = bins[key] ?? (0, 0, 0, 0)
            bins[key] = (old.n + 1, old.r + Double(r), old.g + Double(g), old.b + Double(b))
            opaque += 1
        }
        guard opaque > 0 else { return [] }
        // Biggest first, so a bin joins the larger colour it is nearly the same as.
        var merged: [(n: Double, r: Double, g: Double, b: Double)] = []
        for bin in bins.values.sorted(by: { $0.n > $1.n }) {
            let (r, g, b) = (bin.r / bin.n, bin.g / bin.n, bin.b / bin.n)
            if let j = merged.firstIndex(where: { m in
                let dr = m.r / m.n - r, dg = m.g / m.n - g, db = m.b / m.n - b
                return (dr * dr + dg * dg + db * db).squareRoot() < mergeDistance
            }) {
                merged[j] = (merged[j].n + bin.n, merged[j].r + bin.r, merged[j].g + bin.g, merged[j].b + bin.b)
            } else {
                merged.append(bin)
            }
        }
        return merged.sorted { $0.n > $1.n }.prefix(count).map { m in
            Swatch(hex: hex(m.r / m.n, m.g / m.n, m.b / m.n), share: m.n / opaque)
        }
    }

    static func hex(_ r: Double, _ g: Double, _ b: Double) -> String {
        func byte(_ v: Double) -> Int { Int(min(Swift.max(v.rounded(), 0), 255)) }
        let n = byte(r) << 16 | byte(g) << 8 | byte(b)
        let digits = String(n, radix: 16, uppercase: true)
        return "#" + String(repeating: "0", count: 6 - digits.count) + digits
    }

    /// The image redrawn at most 64 points on a side, as premultiplied RGBA bytes.
    static func sample(_ image: CGImage, side: Int = 64) -> [UInt8]? {
        guard image.width > 0, image.height > 0 else { return nil }
        let scale = Swift.min(1, Double(side) / Double(Swift.max(image.width, image.height)))
        let w = Swift.max(1, Int((Double(image.width) * scale).rounded())), h = Swift.max(1, Int((Double(image.height) * scale).rounded()))
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? data : nil
    }
}
