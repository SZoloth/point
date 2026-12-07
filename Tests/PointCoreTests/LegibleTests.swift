import Testing
@testable import PointCore

@Suite struct LegibleTests {
    /// The hover chip: black at 85% over a light page.
    let chip = 0.02

    private func contrast(_ c: HSB, _ bg: Double) -> Double { (c.luminance + 0.05) / (bg + 0.05) }

    @Test func everyPresetReadsOnTheChip() {
        for p in PinPreset.allCases {
            let c = p.hsb.legible(onLuminance: chip)
            #expect(contrast(c, chip) >= 4.5, "\(p) gives \(contrast(c, chip))")
        }
    }

    @Test func theHueIsKept() {
        let pin = HSB(hex: "#9B5FA8")!.readable()
        let c = pin.legible(onLuminance: chip)
        #expect(abs(c.h - pin.h) < 0.001)
    }

    @Test func aColourThatAlreadyReadsIsLeftAlone() {
        let light = HSB(h: 0.5, s: 0.3, b: 1)
        #expect(light.legible(onLuminance: chip) == light)
    }

    @Test func aDeepBlueStillGetsThere() {
        let c = HSB(h: 0.66, s: 1, b: 0.6).legible(onLuminance: chip)
        #expect(contrast(c, chip) >= 4.5)
    }
}
