import CoreGraphics
import Testing
@testable import PointCore

@Suite struct HitPathTests {
    private func node(_ w: CGFloat, _ h: CGFloat, x: CGFloat = 0, container: Bool = false, named: Bool = false, text: Bool = false) -> HitNode {
        HitNode(frame: CGRect(x: x, y: 0, width: w, height: h), isContainer: container, hasName: named, hasOwnText: text)
    }

    // MARK: defaultIndex

    @Test func defaultPickStopsAtTheFirstNamedContainer() {
        let chain = [node(10, 10, container: true), node(20, 20, container: true), node(30, 30, container: true, named: true), node(40, 40, container: true)]
        #expect(HitPath.defaultIndex(chain) == 2)
    }

    @Test func defaultPickTakesTheDeepestHitWhenItIsNotAContainer() {
        let chain = [node(10, 10), node(20, 20, container: true, named: true)]
        #expect(HitPath.defaultIndex(chain) == 0)
    }

    @Test func defaultPickOfNamedElementsIsTheDeepest() {
        let chain = [node(10, 10, container: true, named: true), node(20, 20, container: true, named: true)]
        #expect(HitPath.defaultIndex(chain) == 0)
    }

    @Test func defaultPickOfBareContainersStopsAtIndexFour() {
        let chain = (1...8).map { node(CGFloat($0) * 10, 10, container: true) }
        #expect(HitPath.defaultIndex(chain) == 4)
    }

    @Test func defaultPickOfAShortBareChainIsItsLastNode() {
        let chain = [node(10, 10, container: true), node(20, 20, container: true), node(30, 30, container: true)]
        #expect(HitPath.defaultIndex(chain) == 2)
    }

    @Test func defaultPickDoesNotLookPastTheFifthNode() {
        var chain = (1...6).map { node(CGFloat($0) * 10, 10, container: true) }
        chain.append(node(70, 10))
        #expect(HitPath.defaultIndex(chain) == 4)
    }

    @Test func defaultPickOfNothingIsZero() {
        #expect(HitPath.defaultIndex([]) == 0)
    }

    // MARK: pierce

    @Test func pierceTakesTheFirstNodeWithOwnTextEvenIfItIsAContainer() {
        let candidates = [node(5, 5, container: true), node(40, 10, container: true, text: true), node(100, 100)]
        #expect(HitPath.pierce(candidates) == 1)
    }

    @Test func pierceSkipsBareContainersForTheFirstNonContainer() {
        let candidates = [node(5, 5, container: true), node(8, 8, container: true), node(60, 20), node(100, 100)]
        #expect(HitPath.pierce(candidates) == 2)
    }

    @Test func pierceFallsBackToTheSmallestAreaAmongContainers() {
        let candidates = [node(100, 100, container: true), node(30, 10, container: true), node(50, 50, container: true)]
        #expect(HitPath.pierce(candidates) == 1)
    }

    @Test func pierceIgnoresNodesWithNoArea() {
        let candidates = [node(0, 40), node(40, 0, text: true), node(0, 0, container: true), node(30, 30, container: true)]
        #expect(HitPath.pierce(candidates) == 3)
    }

    @Test func pierceOfNothingOrOnlyEmptyFramesIsNil() {
        #expect(HitPath.pierce([]) == nil)
        #expect(HitPath.pierce([node(0, 0), node(0, 10, container: true)]) == nil)
    }

    // MARK: step

    @Test func stepsOutwardPastWrappersTheSameSize() {
        let chain = [node(10, 10), node(10, 10, container: true), node(10.5, 10, container: true), node(40, 40, container: true)]
        #expect(HitPath.step(chain, from: 0, up: true) == 3)
    }

    @Test func stepsInwardPastWrappersTheSameSize() {
        let chain = [node(10, 10), node(10, 10, container: true), node(40, 40, container: true), node(40, 40, container: true), node(90, 90, container: true)]
        // From the outer 40 pt wrapper, down skips the other 40 pt wrapper and lands on the 10 pt wrapper.
        #expect(HitPath.step(chain, from: 3, up: false) == 1)
    }

    @Test func aFrameMoreThanOnePointAwayCountsAsDifferent() {
        let chain = [node(10, 10), node(12, 10, container: true)]
        #expect(HitPath.step(chain, from: 0, up: true) == 1)
        let nudged = [node(10, 10), node(10, 10, x: 0.9, container: true)]
        #expect(HitPath.step(nudged, from: 0, up: true) == 0)
        let moved = [node(10, 10), node(10, 10, x: 3, container: true)]
        #expect(HitPath.step(moved, from: 0, up: true) == 1)
    }

    @Test func stepStaysPutAtEitherEnd() {
        let chain = [node(10, 10), node(20, 20), node(30, 30)]
        #expect(HitPath.step(chain, from: 2, up: true) == 2)
        #expect(HitPath.step(chain, from: 0, up: false) == 0)
    }

    @Test func stepStaysPutWhenEverythingOutwardIsTheSameSize() {
        let chain = [node(10, 10), node(10, 10, container: true), node(10, 10, container: true)]
        #expect(HitPath.step(chain, from: 0, up: true) == 0)
    }

    @Test func stepClampsAnOutOfRangeIndex() {
        let chain = [node(10, 10), node(20, 20)]
        #expect(HitPath.step(chain, from: 9, up: false) == 0)
        #expect(HitPath.step([], from: 3, up: true) == 3)
    }

    @Test func aChainOfOneFrameCannotStep() {
        #expect(!HitPath.canStep([node(10, 10), node(10, 10, container: true)]))
        #expect(!HitPath.canStep([]))
        #expect(HitPath.canStep([node(10, 10), node(11, 10), node(30, 30)]))
        // Each frame is within 1 pt of the first, yet the last two are 1.5 pt apart, so a step from the middle moves.
        let drift = [node(10, 10, x: 1), node(10, 10, x: 0.25), node(10, 10, x: 1.75)]
        #expect(HitPath.canStep(drift))
        #expect(HitPath.step(drift, from: 1, up: true) == 2)
        // Each frame is within 1 pt of the one before, but the last is 1.5 pt from the first, and step moves 0 -> 2.
        let creep = [node(10, 10), node(10, 10, x: 0.75, container: true), node(10, 10, x: 1.5, container: true)]
        #expect(HitPath.canStep(creep))
        #expect(HitPath.step(creep, from: 0, up: true) == 2)
    }
}
