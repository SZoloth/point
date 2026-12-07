import AppKit
import PointCore
import SwiftUI

/// `Point --render-states <folder>` draws the selection card and the hover chip in each of their states to PNGs at 2x,
/// then quits. It touches no store, permission or screen, so a review can look at every state without driving the app.
@MainActor
enum StateRender {
    static func runIfAsked() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--render-states"), i + 1 < args.count else { return }
        let folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            fail("can't make \(folder.path): \(error.localizedDescription)")
        }
        let picture = sample()
        let size = PullLayout.fit(CGSize(width: 220, height: 64), in: PullLayout.cardImageMax)
        let title = "Button “Add to cart”"
        let cards: [(String, SelectionChoice, Bool, Bool, [String])] = [
            ("card-point", .point, true, true, []),
            ("card-pull", .pull, true, true, ["buttons", "checkout"]),
            ("card-both", .both, true, true, ["buttons", "checkout"]),
            ("card-pull-only", .pull, false, true, []),
        ]
        for (name, choice, canPoint, canPull, sets) in cards {
            let card = SelectionCard(title: title, source: canPoint ? "CartButton.swift" : nil, details: [], image: picture, imageSize: size,
                                     sets: sets, canPoint: canPoint, canPull: canPull, initial: choice, onSave: { _, _, _ in }, onDiscard: {})
            write(card, to: folder.appendingPathComponent(name + ".png"))
        }
        let chips: [(String, Target)] = [
            ("chip-point", Target(frame: CGRect(x: 40, y: 40, width: 160, height: 32), name: "Add to cart", choice: .point)),
            ("chip-pull-step", Target(frame: CGRect(x: 40, y: 40, width: 160, height: 32), name: "Add to cart", choice: .pull, canStep: true)),
            ("chip-pierced", Target(frame: CGRect(x: 40, y: 40, width: 24, height: 24), name: "cart.badge.plus", choice: .point, canStep: true, pierced: true, commandHeld: true)),
            ("chip-long", Target(frame: CGRect(x: 40, y: 40, width: 300, height: 32), name: "A very long accessibility label that someone wrote as a full sentence for a toolbar button", choice: .point, canStep: true)),
        ]
        for (name, target) in chips { writeChip(target, to: folder.appendingPathComponent(name + ".png")) }
        exit(0)
    }

    /// A stand-in for a captured element: a filled button on a light page.
    private static func sample() -> NSImage? {
        let view = ZStack {
            Color(white: 0.97)
            Text("Add to cart").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 22).padding(.vertical, 10)
                .background(Color(red: 0.13, green: 0.4, blue: 0.95), in: .capsule)
        }
        .frame(width: 220, height: 64)
        let r = ImageRenderer(content: view)
        r.scale = 2
        return r.nsImage
    }

    /// The card over a light app window, the common case. A hosting view in an off-screen window draws text fields and
    /// scroll views, which ImageRenderer leaves out.
    private static func write<V: View>(_ view: V, to url: URL) {
        let host = NSHostingView(rootView: view.padding(24).background(Color(white: 0.92)))
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fail("couldn't draw \(url.path)") }
        host.cacheDisplay(in: host.bounds, to: rep)
        save(rep.cgImage, to: url)
    }

    private static func writeChip(_ target: Target, to url: URL) {
        let frame = CGRect(x: 0, y: 0, width: 560, height: 120)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let view = OverlayView(frame: frame)
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: 0, y: Geometry.primaryHeight - frame.height))
        view.layer?.backgroundColor = NSColor(white: 0.92, alpha: 1).cgColor
        view.target = target
        guard let layer = view.layer, let ctx = CGContext(data: nil, width: Int(frame.width * 2), height: Int(frame.height * 2), bitsPerComponent: 8,
                                                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fail("couldn't draw \(url.path)") }
        ctx.scaleBy(x: 2, y: 2)
        layer.render(in: ctx)
        save(ctx.makeImage(), to: url)
    }

    private static func save(_ image: CGImage?, to url: URL) {
        guard let image, let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            fail("couldn't draw \(url.path)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        if !CGImageDestinationFinalize(dest) { fail("couldn't write \(url.path)") }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("[point] render-states: \(message)\n".utf8))
        exit(1)
    }
}
