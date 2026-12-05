import Foundation
import CoreGraphics
import PointCore

public enum Screenshot {
    public static var directory: URL { Store.screenshotDirectory }

    /// What `capture` photographs for `rect` and `margin`.
    public static func outerRect(_ rect: CGRect, margin: CGFloat) -> CGRect { rect.insetBy(dx: -margin, dy: -margin).integral }

    /// Captures `rect` (global points, top-left origin) plus a margin to a PNG and returns its path.
    /// Uses the system `screencapture` tool so it runs under the calling app's Screen Recording permission.
    public static func capture(_ rect: CGRect, margin: CGFloat = 24, name: String, timeout: TimeInterval = 5) -> String? {
        let r = outerRect(rect, margin: margin)
        guard r.width > 0, r.height > 0 else { return nil }
        let out = directory.appendingPathComponent("\(name).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-R\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))", out.path]
        do { try p.run() } catch { return nil }
        let end = Date().addingTimeInterval(timeout)
        while p.isRunning {
            if Date() > end { p.terminate(); return nil }
            Thread.sleep(forTimeInterval: 0.01)
        }
        Private.restrictFile(out.path)
        guard p.terminationStatus == 0, let size = (try? FileManager.default.attributesOfItem(atPath: out.path))?[.size] as? Int, size > 0 else { return nil }
        return out.path
    }
}
