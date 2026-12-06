import ApplicationServices
import Foundation
import Testing
@testable import PointCapture

/// The parts of hit-chain capture that need no other app: decoding the position and size an element reports.
@Suite struct HitChainTests {
    private func axValue(_ point: CGPoint) -> AnyObject {
        var p = point
        return AXValueCreate(.cgPoint, &p)!
    }

    private func axValue(_ size: CGSize) -> AnyObject {
        var s = size
        return AXValueCreate(.cgSize, &s)!
    }

    @Test func aFrameIsDecodedFromPositionAndSize() {
        let r = Inspector.rect(position: axValue(CGPoint(x: 12, y: 30)), size: axValue(CGSize(width: 80, height: 24)))
        #expect(r == CGRect(x: 12, y: 30, width: 80, height: 24))
    }

    @Test func aMissingOrWrongAttributeGivesNoFrame() {
        #expect(Inspector.rect(position: nil, size: axValue(CGSize(width: 1, height: 1))) == nil)
        #expect(Inspector.rect(position: axValue(CGPoint(x: 1, y: 1)), size: nil) == nil)
        #expect(Inspector.rect(position: "12" as NSString, size: axValue(CGSize(width: 1, height: 1))) == nil)
    }

    @Test func aFrameWithANonFiniteNumberIsDropped() {
        let r = Inspector.rect(position: axValue(CGPoint(x: CGFloat.infinity, y: 0)), size: axValue(CGSize(width: 10, height: 10)))
        #expect(r == nil)
    }
}
