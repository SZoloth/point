import Testing
@testable import PointCore

@Suite struct ChipTextTests {
    /// A width rule that counts characters, so the cases read plainly.
    private func fits(_ limit: Int) -> (String) -> Bool { { $0.count <= limit } }

    @Test func aNameThatFitsIsLeftAlone() {
        #expect(ChipText.middleTruncated("Add to cart", fits: fits(20)) == "Add to cart")
    }

    @Test func aLongNameKeepsBothEndsAroundAnEllipsis() {
        let out = ChipText.middleTruncated("A very long accessibility label for a toolbar button", fits: fits(21))
        #expect(out.count <= 21)
        #expect(out.hasPrefix("A very lon"))
        #expect(out.hasSuffix("button") || out.hasSuffix("utton"))
        #expect(out.contains("…"))
    }

    @Test func theResultIsTheLongestThatFits() {
        let out = ChipText.middleTruncated(String(repeating: "x", count: 100), fits: fits(30))
        #expect(out.count == 30)
    }

    @Test func nothingFitsGivesTheEllipsisAlone() {
        #expect(ChipText.middleTruncated("Add to cart", fits: fits(0)) == "…")
    }
}
