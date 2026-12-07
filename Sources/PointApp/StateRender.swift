import AppKit
import PointCore
import SwiftUI

/// `Point --render-states <folder>` draws every user-facing surface (selection card, hover chip, pins, thread, toolbar,
/// dock, toasts, note editor, onboarding, welcome, Dial, colour picker) in its main states to PNGs at 2x, then quits. It touches no store, permission or screen, so a review can look at every state without driving the app.
@MainActor
enum StateRender {
    /// Settings the drawn views write as a side effect.
    private static let touchedKeys = ["onboardingStep", "screenRecordingAsked", "pointingSince", "onboarded"]

    static func runIfAsked() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--render-states"), i + 1 < args.count else { return }
        let folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        // Some views save what they show (onboarding's step and permission prompts, the card's start date). Put every
        // one of those settings back as it was, so drawing them leaves this Mac's Point unchanged.
        let defaults = UserDefaults.standard
        let kept = Self.touchedKeys.map { ($0, defaults.object(forKey: $0)) }
        atexit_b {
            for (key, value) in kept { if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) } }
            defaults.synchronize()
        }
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
        for (name, view) in surfaces(picture: picture, size: size) { write(view, to: folder.appendingPathComponent(name + ".png"), settle: 0.7) }
        exit(0)
    }

    // MARK: Sample data

    private static func note(_ comment: String = "Padding is too tight here", status: Annotation.Status? = nil, multi: Bool = false,
                             thread: [ThreadMessage] = []) -> Annotation {
        var a = Annotation(comment: comment, elementPath: "Window > Button “Save”", x: 40, y: 120, element: "Button “Save”")
        a.sourceFile = "ProfileView.swift:42"
        a.status = status
        a.isMultiSelect = multi ? true : nil
        a.thread = thread.isEmpty ? nil : thread
        return a
    }

    private static func toolbar(count: Int, waiting: Int = 0, hidden: Bool = false, canSend: Bool = false, confirming: Bool = false) -> ToolbarModel {
        let m = ToolbarModel()
        m.count = count
        m.waiting = waiting
        m.pinsHidden = hidden
        m.canSend = canSend
        if confirming {
            m.clearing = (0..<count).map { "n\($0)" }
            m.confirmingClear = true
        }
        return m
    }

    private static func dial(edited: Bool, saving: Bool = false, empty: Bool = false) -> DialModel {
        let json = """
        {"element":"button.save-btn","rules":[
          {"id":"r1","selector":".save-btn","source":{"kind":"file","href":"http://localhost:3000/styles/profile.css"},
           "props":[{"name":"padding-top","value":"8px","number":8,"unit":"px"},{"name":"border-radius","value":"6px","number":6,"unit":"px"},
                    {"name":"opacity","value":"1","number":1,"unit":""},{"name":"font-size","value":"0.875rem","number":0.875,"unit":"rem"}]},
          {"id":"r2","selector":".btn","source":{"kind":"file","href":"http://localhost:3000/styles/base.css"},
           "props":[{"name":"gap","value":"12px","number":12,"unit":"px"}]}]}
        """
        let model = DialModel()
        let text = empty ? "{\"element\":\"div.card\",\"rules\":[]}" : json
        guard let pick = try? JSONDecoder().decode(DialPick.self, from: Data(text.utf8)) else { fail("bad Dial sample") }
        model.load(pick)
        if edited, let rule = model.rules.first, rule.props.count > 1 {
            model.set(rule, rule.props[0], 20)
            model.set(rule, rule.props[1], 14)
        }
        model.saving = saving
        return model
    }

    private static func welcome(granted: Bool, warnings: [String] = []) -> WelcomeModel {
        let m = WelcomeModel()
        m.accessibility = granted
        m.screenRecording = granted
        m.warnings = warnings
        m.mcpCommand = "claude mcp add --transport http point http://127.0.0.1:4848/mcp"
        return m
    }

    private static func onboarding(_ step: OnboardingModel.Step, configure: (OnboardingModel) -> Void = { _ in }) -> OnboardingView {
        let m = OnboardingModel(step: step)
        m.mcpCommand = "claude mcp add --transport http point http://127.0.0.1:4848/mcp"
        configure(m)
        return OnboardingView(model: m)
    }

    /// The menu bar menu is built item by item in `AppDelegate.menuNeedsUpdate`, which needs the running app, so this is a
    /// plain list of its items with the same titles, not the menu itself.
    private static var menuList: some View {
        let rows: [(String, String)] = [
            ("Start pointing", "⌥⇧A"), ("Start pulling", "⌥⇧P"), ("Dial the web element under the pointer", "⌥⇧D"),
            ("Copy notes as Markdown (3)", "⌥⇧C"), ("Copy detail ›", ""), ("Webhook ›", ""), ("Hide pins", ""), ("Pulls (2) ›", ""), ("-", ""),
            ("Padding is too tight here", ""), ("Agents connect at http://127.0.0.1:4848", ""), ("Setup and permissions…", ""), ("-", ""), ("Quit Point", "⌘Q"),
        ]
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                if row.0 == "-" { Divider().padding(.vertical, 4) } else {
                    HStack { Text(row.0); Spacer(minLength: 24); Text(row.1).foregroundStyle(.gray) }
                        .font(.system(size: 13)).foregroundStyle(.black).padding(.horizontal, 12).padding(.vertical, 3)
                }
            }
        }
        .padding(.vertical, 6).frame(width: 340)
        .background(Color(white: 1), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
    }

    private static func surfaces(picture: NSImage?, size: CGSize) -> [(String, AnyView)] {
        let chat = [ThreadMessage(role: .agent, content: "Should the padding match the Cancel button, or the 16pt grid?"),
                    ThreadMessage(role: .human, content: "The 16pt grid, please.")]
        let waiting = [ThreadMessage(role: .agent, content: "Should the padding match the Cancel button, or the 16pt grid?")]
        func thread(_ a: Annotation, number: Int = 1) -> AnyView {
            AnyView(ThreadView(model: ThreadModel(a), number: number, onReply: { _ in true }, onResolve: {}, onReopen: {}, onDelete: {}, onClose: {}))
        }
        func pin(_ a: Annotation, number: Int = 1, hovering: Bool = false) -> AnyView {
            AnyView(PinDot(number: number, annotation: a, hovering: hovering, onClick: {}))
        }
        func toolbarView(_ m: ToolbarModel) -> AnyView { AnyView(Toolbar(model: m)) }
        func dock(_ sets: [String]) -> AnyView {
            AnyView(PullDock(number: 3, sets: sets, image: picture, imageSize: PullLayout.fit(size, in: PullLayout.dockImageMax),
                             markdown: "", onCopy: {}, onHover: { _ in }))
        }
        func practiceCard() -> AnyView {
            AnyView(SelectionCard(title: "Button “Save”", source: "ProfileView.swift:42", details: [], image: nil, imageSize: .zero,
                                  canPull: false, initial: .point, onSave: { _, _, _ in }, onDiscard: {}))
        }
        return [
            ("pin-rest", pin(note())),
            ("pin-hovered", pin(note(), hovering: true)),
            ("pin-acknowledged", pin(note(status: .acknowledged))),
            ("pin-acknowledged-hovered", pin(note(status: .acknowledged), hovering: true)),
            ("pin-needs-reply", pin(note(thread: waiting), hovering: true)),
            ("pin-multi", pin(note(multi: true), number: 2)),
            ("pin-multi-hovered", pin(note(multi: true), number: 2, hovering: true)),
            ("pin-resolved-face", AnyView(PinFace(number: 1, color: .green))),
            ("thread-note", thread(note())),
            ("thread-with-reply", thread(note(thread: chat))),
            ("thread-agent-waiting", thread(note(thread: waiting))),
            ("thread-acknowledged", thread(note(status: .acknowledged))),
            ("thread-resolved", thread(note(status: .resolved, thread: chat))),
            ("toolbar-0-notes", toolbarView(toolbar(count: 0))),
            ("toolbar-3-notes", toolbarView(toolbar(count: 3, canSend: true))),
            ("toolbar-3-waiting", toolbarView(toolbar(count: 3, waiting: 1))),
            ("toolbar-pins-hidden", toolbarView(toolbar(count: 3, hidden: true))),
            ("toolbar-confirm-clear", toolbarView(toolbar(count: 3, confirming: true))),
            ("dock-no-sets", dock([])),
            ("dock-with-sets", dock(["buttons", "checkout"])),
            ("toast-message", AnyView(ToastView(message: "Copied 3 notes.").fixedSize())),
            ("toast-success", AnyView(ToastView(message: "Your agent fixed its first note.", symbol: "checkmark.circle.fill").fixedSize())),
            ("toast-long", AnyView(ToastView(message: "Saved to profile.css. Copied 1 change Point couldn't write: the rule appears twice in base.css.", symbol: nil).fixedSize())),
            ("card-practice", practiceCard()),
            ("pending-marker", AnyView(PendingMarker(number: MarkerNumber()))),
            ("onboarding-1-welcome", AnyView(onboarding(.welcome))),
            ("onboarding-2-permissions", AnyView(onboarding(.permissions))),
            ("onboarding-2-permissions-asked", AnyView(onboarding(.permissions) { $0.screenRecordingAsked = false })),
            ("onboarding-3-practice-idle", AnyView(onboarding(.practice))),
            ("onboarding-3-practice-writing", AnyView(onboarding(.practice) { $0.practice = .writing })),
            ("onboarding-3-practice-sent", AnyView(onboarding(.practice) { $0.practice = .sent; $0.practiceNote = "Padding is too tight here"; $0.screenRecording = true })),
            ("onboarding-4-connect", AnyView(onboarding(.connect))),
            ("onboarding-4-connect-connected", AnyView(onboarding(.connect) { $0.agentName = "claude-code"; $0.watchToo = true })),
            ("onboarding-5-card", AnyView(onboarding(.done))),
            ("welcome-permissions-needed", AnyView(WelcomeView(model: welcome(granted: false)))),
            ("welcome-granted", AnyView(WelcomeView(model: welcome(granted: true, warnings: ["Point's server couldn't start on port 4848."])))),
            ("dial-sliders", AnyView(DialPanel(model: dial(edited: false)))),
            ("dial-edited", AnyView(DialPanel(model: dial(edited: true)))),
            ("dial-saving", AnyView(DialPanel(model: dial(edited: true, saving: true)))),
            ("dial-no-rules", AnyView(DialPanel(model: dial(edited: false, empty: true)))),
            ("pin-color-picker", AnyView(Surface { PinColorPicker() })),
            ("menu-bar-items", AnyView(menuList)),
        ]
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
    private static func write<V: View>(_ view: V, to url: URL, settle: Double = 0.3) {
        let host = NSHostingView(rootView: view.padding(24).background(Color(white: 0.92)))
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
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
