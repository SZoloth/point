@preconcurrency import ApplicationServices
import AppKit
import Network
import Carbon.HIToolbox
import SwiftUI
import PointCapture
import PointCore
import PointServer

/// What one selection captured, before you choose what to save. A capture that failed is nil, and its choice is off.
struct SelectionDraft {
    var note: Annotation?
    var pull: Pull?
    /// Where the card opens, and where the marker goes.
    var anchor: CGPoint
    var markerPoint: CGPoint
    var image: NSImage?
    var imageSize: CGSize = .zero

    var id: String { note?.id ?? pull?.id ?? "selection" }
}

/// The two captures of one selection, filled in as each finishes on its own thread.
@MainActor
final class SelectionCapture {
    var note: Result<Annotation, Error>?
    var pull: Result<Pull, Error>?
    /// Set once the card opened, or the capture was given up on, so a late result is thrown away.
    var done = false
    var isComplete: Bool { note != nil && pull != nil }

    /// Deletes the pictures of whatever came back, for a capture nobody is waiting for.
    func discard() {
        if case .success(let a)? = note { Store.removeScreenshot(of: a) }
        if case .success(let p)? = pull { Store.removeScreenshot(atPath: p.screenshot, owner: p.id) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var store: Store!
    private var server: HTTPServer?
    private var serverError: String?
    private var serverAdvice = "Quit whatever else is using it, then reopen Point."
    private let mode = AnnotateMode()
    private var pullDock: FloatingPanel?
    private var dialModel: DialModel?
    private var dialPanel: FloatingPanel?
    /// Bumped by each ⌥⇧D, so an answer from an earlier start is dropped.
    private var dialGeneration = 0
    private var dockGeneration = 0
    /// Bumped by each pick and whenever selecting stops, so a result from an older capture is dropped.
    private var captureGeneration = 0
    private static let captureBudget: TimeInterval = 1.5
    /// The picture's trip into the card: short, because it happens on every selection, all day.
    private static let cardFlight: TimeInterval = 0.24
    private var board: PinBoard!
    private var editor: FloatingPanel?
    private var marker: NSPanel?
    private let markerNumber = MarkerNumber()
    /// The draft the open editor belongs to. Save and Cancel do nothing once it has moved on,
    /// so a key press reaching the editor while it fades out can't act twice.
    private var editorDraft: String?
    /// What the open card was made from. Save and Discard clear it, so Return, Esc and leaving the mode can't act twice.
    /// Whatever is not saved loses its picture.
    private var draft: SelectionDraft?
    private var hotKeys: [HotKey] = []
    private var timer: Timer?
    private var toast: FloatingPanel?
    private let toolbar = ToolbarPanel()
    private let welcome = WelcomeModel()
    private var welcomePanel: FloatingPanel?
    private let onboarding = OnboardingModel()
    private var onboardingPanel: FloatingPanel?
    private var keyMonitors: [Any] = []
    /// Open notes at the last refresh, to notice the first one an agent resolves.
    private var lastOpen: Set<String> = []
    private let webhook = WebhookSender(log: { log($0) })

    func applicationDidFinishLaunching(_ note: Notification) {
        Inspector.limitWaits()
        do {
            store = try Store()
        } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        tidy()
        // A menu bar app runs for weeks: tidy once a day, not only at launch.
        Timer.scheduledTimer(withTimeInterval: 86_400, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tidy() } }
        webhook.url = Prefs.webhookURL
        webhook.autoSend = Prefs.webhookAutoSend
        webhook.attach(to: store)
        board = PinBoard(store: store)
        startServer()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "pin", accessibilityDescription: "Point")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        mode.onPick = { [weak self] p, choice, element in self?.pick(at: p, choice: choice, element: element) }
        mode.onRegion = { [weak self] r, choice in self?.pick(at: CGPoint(x: r.minX, y: r.minY), region: r, choice: choice) }
        mode.override = { [weak self] p in
            guard let rect = self?.practiceRect(), rect.insetBy(dx: -3, dy: -3).contains(p) else { return nil }
            return Target(frame: rect, name: "\(OnboardingModel.practiceTitle) · \(OnboardingModel.practiceSource)", flippable: false)
        }
        mode.pointedBundles = { [weak self] in (try? self?.store.pointedBundleIds()) ?? [] }
        mode.cardOpen = { [weak self] in self?.editorDraft != nil }
        PinState.shared.onPinHover = { [weak self] in self?.mode.clearHover() }
        mode.onExit = { [weak self] in
            guard let self else { return }
            // A capture still running belongs to nobody now.
            captureGeneration += 1
            // Leaving with a card still open throws the selection away, as Esc does.
            discardDraft()
            closeEditor()
            board.revealThread()
            toolbar.hide()
            board.showAll = false
            board.refresh()
            mode.exclusive = false
            if [.pointing, .writing].contains(onboarding.practice) { onboarding.practice = .idle }
        }
        let tb = toolbar.model
        tb.onTogglePins = { [weak self] in
            guard let self else { return }
            board.hidden.toggle()
            tb.pinsHidden = board.hidden
            board.refresh()
        }
        tb.onCopy = { [weak self] in
            guard let self else { return false }
            let copied = copyOpen()
            if copied == nil { showToast(copiedMessage(nil)) }
            return (copied ?? 0) > 0
        }
        tb.openIDs = { [weak self] in ((try? self?.store.open()) ?? []).map(\.id) }
        tb.onClear = { [weak self] ids in self?.clear(ids) }
        tb.onSend = { [weak self] in self?.sendOpenNotes() }
        tb.onClose = { [weak self] in self?.mode.exit() }
        welcome.mcpCommand = mcpCommand
        welcome.onStart = { [weak self] in self?.hideWelcome(); self?.toggleAnnotate() }
        welcome.onClose = { [weak self] in self?.hideWelcome() }

        let optShift = optionKey | shiftKey
        hotKeys = [
            HotKey(keyCode: kVK_ANSI_A, modifiers: optShift) { [weak self] in
                self?.pressKeycap("A")
                self?.toggleAnnotate()
            },
            HotKey(keyCode: kVK_ANSI_P, modifiers: optShift) { [weak self] in
                self?.togglePull()
            },
            HotKey(keyCode: kVK_ANSI_D, modifiers: optShift) { [weak self] in
                self?.startDial()
            },
            HotKey(keyCode: kVK_ANSI_C, modifiers: optShift) { [weak self] in
                guard let self else { return }
                showToast(copiedMessage(copyOpen()))
            },
        ]

        if !(hotKeys.first?.isRegistered ?? true) {
            welcome.warnings.append("Another app already uses ⌥⇧A, so the shortcut won't start Point. Start from this window or the menu bar icon.")
        }
        if let serverError {
            welcome.warnings.append("\(serverError), so agents can't reach Point. \(serverAdvice)")
        }

        _ = store.subscribe { [weak self] _ in Task { @MainActor in self?.refresh() } }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()

        log("launched trusted=\(Inspector.isTrusted) port=\(server?.port ?? 0)")
        let defaults = UserDefaults.standard
        if !OnboardingModel.isComplete {
            defaults.set(true, forKey: "welcomed")
            showOnboarding()
        } else if !defaults.bool(forKey: "welcomed") || !welcome.warnings.isEmpty {
            defaults.set(true, forKey: "welcomed")
            showWelcome()
        } else {
            // A full menu bar or the notch can hide the icon; then the welcome window is the way in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, statusItem.button?.window?.occlusionState.contains(.visible) != true else { return }
                showWelcome()
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--annotate") { toggleAnnotate() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWelcome()
        return false
    }

    private func refresh() {
        board.refresh()
        let open = (try? store.open()) ?? []
        toolbar.model.count = open.count
        // The draft's number follows the open notes, in case the agent closes one while you type.
        if editorDraft != Self.practiceDraft { markerNumber.value = open.count + 1 }
        celebrateFirstFix(open: Set(open.map(\.id)))
        toolbar.model.waiting = open.filter(\.needsReply).count
        toolbar.model.canSend = webhook.url != nil && !webhook.autoSend
        if welcomePanel?.isVisible == true { welcome.refresh() }
    }

    // MARK: Onboarding

    private static let practiceDraft = "practice"

    private func showOnboarding() {
        let model = onboarding
        model.mcpCommand = mcpCommand
        model.hotkeyAvailable = hotKeys.first?.isRegistered ?? false
        model.onRelaunch = { [weak self] in self?.relaunch() }
        // Leaving the practice step (Back, Skip, Continue) also stops its pointing.
        model.onStepChange = { [weak self] step in
            guard let self, step != .practice, mode.exclusive else { return }
            mode.exit()
        }
        model.onStartPointing = { [weak self] in
            guard let self, !mode.isActive else { return }
            toggleAnnotate()
        }
        model.onFinish = { [weak self] in
            guard let self else { return }
            onboardingPanel?.dismiss()
            keyMonitors.forEach(NSEvent.removeMonitor)
            keyMonitors = []
        }
        if onboardingPanel == nil {
            onboardingPanel = FloatingPanel(content: OnboardingView(model: model), size: CGSize(width: OnboardingView.width, height: 420))
            onboardingPanel?.behaveLikeWindow()
            onboardingPanel?.followReportedHeight()
            model.onHeight = { [weak self] in self?.onboardingPanel?.setContentHeight($0) }
        }
        guard let panel = onboardingPanel else { return }
        // Already up, perhaps behind System Settings or dragged aside: bring it forward where it is.
        if panel.isVisible, panel.presence.shown {
            NSApp.activate()
            panel.orderFrontRegardless()
            panel.makeKey()
            return
        }
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let size = CGSize(width: OnboardingView.width, height: model.height > 0 ? model.height : 420)
        panel.place(CGRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - screen.height * 0.14, width: size.width, height: size.height))
        NSApp.activate()
        panel.present(from: .center)
        panel.makeKey()
        watchModifierKeys()
    }

    /// Presses the ⌥ and ⇧ keycaps in the practice step as you hold them.
    private func watchModifierKeys() {
        guard keyMonitors.isEmpty else { return }
        let update: (NSEvent) -> Void = { [weak self] e in
            guard let self else { return }
            var held = onboarding.held.intersection(["A"])
            if e.modifierFlags.contains(.option) { held.insert("⌥") }
            if e.modifierFlags.contains(.shift) { held.insert("⇧") }
            onboarding.held = held
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { e in MainActor.assumeIsolated { update(e) } }) {
            keyMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { e in
            MainActor.assumeIsolated { update(e) }
            return e
        }) {
            keyMonitors.append(local)
        }
    }

    /// The shortcut's A never reaches a key monitor (the hot key takes it), so it's pressed in here.
    private func pressKeycap(_ key: String) {
        guard onboardingPanel?.isVisible == true else { return }
        onboarding.held.insert(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.onboarding.held.remove(key) }
    }

    /// The practice Save button in global top-left coordinates, while the practice step is on screen.
    private func practiceRect() -> CGRect? {
        guard onboarding.step == .practice, onboarding.practice != .sent, let panel = onboardingPanel, panel.isVisible else { return nil }
        let r = onboarding.practiceButton
        guard r.width > 0 else { return nil }
        return CGRect(x: panel.frame.minX + r.minX, y: Geometry.primaryHeight - panel.frame.maxY + r.minY, width: r.width, height: r.height)
    }

    /// Clicking the practice button opens the real editor, but Point does not save the note:
    /// the onboarding window shows what an agent would have received.
    private func practicePick(at point: CGPoint) {
        mode.suspend()
        onboarding.practice = .writing
        // The same card a real click opens, with Point the only choice: practice saves nothing.
        let view = SelectionCard(
            title: OnboardingModel.practiceTitle,
            source: OnboardingModel.practiceSource,
            details: ["Practice: Point doesn't save or send this note"],
            image: nil,
            imageSize: .zero,
            canPull: false,
            initial: .point,
            onSave: { [weak self] _, text, _ in
                guard let self, editorDraft == Self.practiceDraft else { return }
                closeEditor()
                mode.exit()
                onboarding.practiceSent(text)
            },
            onDiscard: { [weak self] in
                guard let self, editorDraft == Self.practiceDraft else { return }
                closeEditor()
                onboarding.practice = .pointing
                mode.resume()
            })
        closeEditor()
        markerNumber.value = 1
        showMarker(at: point)
        let panel = FloatingPanel(content: view, size: CGSize(width: PullLayout.cardWidth, height: 200))
        panel.show(at: point)
        editor = panel
        editorDraft = Self.practiceDraft
    }

    /// Old events and the screenshots of notes closed a week ago.
    private func tidy() {
        try? store.prune()
    }

    /// macOS applies a Screen Recording grant only to a fresh launch. Onboarding resumes where it was.
    private func relaunch() {
        let bundle = Bundle.main.bundleURL
        let target = bundle.pathExtension == "app" ? bundle.path : (ProcessInfo.processInfo.arguments.first ?? "")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", bundle.pathExtension == "app" ? "sleep 1; open \"$0\"" : "sleep 1; \"$0\" >/dev/null 2>&1 &", target]
        try? task.run()
        NSApp.terminate(nil)
    }

    /// The first note an agent resolves gets a moment of its own, once.
    private func celebrateFirstFix(open: Set<String>) {
        defer { lastOpen = open }
        let key = "celebratedFirstFix"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        for id in lastOpen.subtracting(open) {
            guard let a = try? store.annotation(id), a.status == .resolved, a.resolvedBy != "human" else { continue }
            UserDefaults.standard.set(true, forKey: key)
            showToast("Your agent fixed its first note.", symbol: "checkmark.circle.fill")
            return
        }
    }

    // MARK: Welcome

    @objc func showWelcome() {
        // Until onboarding is finished, reopening Point (Spotlight, the Dock, the menu) goes back to it.
        guard OnboardingModel.isComplete else { return showOnboarding() }
        welcome.refresh()
        welcome.copied = false
        if welcomePanel == nil {
            welcomePanel = FloatingPanel(content: WelcomeView(model: welcome), size: CGSize(width: 400, height: 360))
            welcomePanel?.behaveLikeWindow()
        }
        guard let panel = welcomePanel else { return }
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let size = panel.fittingContentSize
        panel.place(CGRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - screen.height * 0.18, width: size.width, height: size.height))
        NSApp.activate()
        // A centred window grows from its centre; one already on screen just comes forward,
        // unless it's still fading out from a moment ago.
        if !panel.isVisible || !panel.presence.shown { panel.present(from: .center) } else { panel.orderFrontRegardless() }
        panel.makeKey()
    }

    private func hideWelcome() { welcomePanel?.dismiss() }

    private var mcpCommand: String {
        let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/point").path
        let path = FileManager.default.isExecutableFile(atPath: cli) ? cli : "point"
        let port = server?.port ?? 4848
        let env = port == 4848 ? "" : "-e POINT_URL=http://127.0.0.1:\(port) "
        // User scope, so every Claude Code session can reach Point, not just the project it was added from.
        return "claude mcp add --scope user point \(env)-- \(Shell.quote(path)) mcp"
    }

    private func startServer() {
        let port = UInt16(ProcessInfo.processInfo.environment["POINT_PORT"] ?? "") ?? 4848
        do {
            let s = try HTTPServer(store: store, port: port)
            s.onAgent = { [weak self] name in
                Task { @MainActor in self?.onboarding.agentName = name }
            }
            try s.start()
            server = s
        } catch let failure as AccessToken.Failure {
            serverError = "Point's token file \(failure.summary)"
            serverAdvice = "\(failure.advice) Then reopen Point."
            log("server not started: \(failure)")
        } catch NWError.posix(.EADDRINUSE) {
            serverError = "Port \(port) is already in use"
        } catch {
            serverError = "Agents can't connect: \(error.localizedDescription)"
            log("server not started: \(error)")
        }
    }

    // MARK: Annotate

    @objc func toggleAnnotate() { toggleSelecting(forced: nil) }

    /// ⌥⇧A guesses Point or Pull for what you hover. ⌥⇧P is the same selection that starts with Pull.
    /// Pressed while selecting, each key either stops or, if the other one started it, switches over.
    private func toggleSelecting(forced: SelectionChoice?) {
        if mode.isActive {
            // A card is open: the key brings it back rather than throwing away what you are writing in it.
            if mode.isSuspended, !mode.exclusive, let editor, editorDraft != nil {
                NSApp.activate()
                editor.makeKey()
                return
            }
            if mode.exclusive || mode.forced == forced {
                mode.exit()
                return
            }
            // The other key: switch in place, or from a capture or card in progress, drop it and start over.
            guard mode.isSuspended else {
                mode.forced = forced
                return
            }
            mode.exit()
        }
        guard Inspector.isTrusted else {
            showWelcome()
            return
        }
        hideWelcome()
        board.showAll = true
        mode.forced = forced
        mode.enter()
        toolbar.show()
        // During the practice step the onboarding window becomes just another window to point at.
        // Only the practice button can be picked, so a missed click can't capture a real note.
        if onboarding.step == .practice, onboarding.practice != .sent, onboardingPanel?.isVisible == true {
            mode.exclusive = true
            if onboarding.practice == .idle { onboarding.practice = .pointing }
        }
    }

    // MARK: Dial

    /// Sliders for the CSS numbers behind the web element under the pointer, in the front Chrome tab.
    @objc func startDial() {
        let point = Geometry.toTopLeft(NSEvent.mouseLocation)
        guard let front = NSWorkspace.shared.frontmostApplication, let bid = front.bundleIdentifier,
              ChromeBridge.browsers.contains(bid) else {
            return showToast("Dial works on web pages you're building, in Chrome. Point at an element there and press ⌥⇧D.")
        }
        guard let url = Bundle.main.url(forResource: "dial", withExtension: "js"), let script = try? String(contentsOf: url, encoding: .utf8) else {
            return showToast("Point's Dial script is missing from the app.")
        }
        closeDial(restore: true)
        dialGeneration += 1
        let generation = dialGeneration
        ChromeBridge.start(bundleID: bid, appName: front.localizedName ?? "Chrome") { [weak self] started in
            guard let self, generation == dialGeneration else { return }
            let bridge: ChromeBridge
            switch started {
            case .failure(let error): return showToast("\(error)")
            case .success(let b): bridge = b
            }
            bridge.run("(\(script))(\(ChromeBridge.literal(bridge.token)))") { [weak self] result in
                guard let self, generation == dialGeneration else { return }
                if case .failure(let error) = result { return showToast("\(error)") }
                bridge.call("pickAtScreen", [String(Double(point.x)), String(Double(point.y))]) { [weak self] result in
                    guard let self, generation == dialGeneration else { return }
                    showDial(result, bridge: bridge, at: point)
                }
            }
        }
    }

    private func decodePick(_ result: Result<String, ChromeBridge.Failure>) -> DialPick? {
        switch result {
        case .failure(let error):
            showToast("\(error)")
            return nil
        case .success(let json):
            if ChromeBridge.isGone(json) { closeDial(restore: false); showToast("The page reloaded, so Dial closed."); return nil }
            guard let p = try? JSONDecoder().decode(DialPick.self, from: Data(json.utf8)) else { showToast("The page didn't answer Dial."); return nil }
            if let error = p.error { showToast(error); return nil }
            return p
        }
    }

    private func showDial(_ result: Result<String, ChromeBridge.Failure>, bridge: ChromeBridge, at point: CGPoint) {
        guard let pick = decodePick(result) else { return }
        let model = DialModel()
        model.bridge = bridge
        model.load(pick)
        model.onParent = { [weak self, weak model] in
            bridge.call("pickParent") { [weak self, weak model] result in
                guard let self, let model, self.dialModel === model, let p = self.decodePick(result) else { return }
                model.load(p)
            }
        }
        model.onSave = { [weak self, weak model] in
            guard let self, let model, dialModel === model else { return }
            model.drain { [weak self, weak model] ok in
                guard let self, let model, dialModel === model else { return }
                guard ok else {
                    model.saving = false
                    return showToast("The page didn't take the last change, so Dial didn't save. Move the slider again or press Esc.")
                }
                saveDial(model)
            }
        }
        model.onClose = { [weak self] in self?.closeDial(restore: true) }
        model.onGone = { [weak self, weak model] in
            guard let self, let model, dialModel === model else { return }
            closeDial(restore: false)
            showToast("The page reloaded, so Dial closed.")
        }
        dialModel = model
        let panel = FloatingPanel(content: DialPanel(model: model), size: CGSize(width: 320, height: 240))
        panel.show(at: point)
        dialPanel = panel
    }

    /// Writes every change to the file it came from. Point writes only for a page that is a local HTML file in a
    /// project folder you approved, only to files in that folder, and only the edits it recorded from its own
    /// sliders. Anything else goes to the clipboard as Markdown for your agent.
    private func saveDial(_ model: DialModel) {
        guard dialModel === model, let bridge = model.bridge else { return }
        let changes = Array(model.edits.values)
        guard !changes.isEmpty else { return closeDial(restore: false) }
        bridge.address { [weak self] result in
            guard let self, dialModel === model else { return }
            guard case .success(let address) = result else {
                model.saving = false
                return showToast("Couldn't reach Dial's tab in Chrome.")
            }
            let scope = DialWriter.scope(document: address, approved: approveDialFolder(for: address))
            let (written, skipped) = scope.map { folder in
                DialWriter.write(changes, allowed: { $0.hasPrefix(folder + "/") })
            } ?? ([], changes.map { ($0, "This page isn't a local file in a folder you let Dial write to.") })
            bridge.call("forget") { _ in }
            closeDial(restore: false)
            let files = Set(written.map { URL(fileURLWithPath: $0).lastPathComponent }).sorted().joined(separator: ", ")
            let saved = changes.count - skipped.count
            if skipped.isEmpty {
                showToast("Saved \(saved == 1 ? "1 change" : "\(saved) changes") to \(files).", symbol: "checkmark.circle.fill")
            } else {
                copyToPasteboard(DialWriter.markdown(skipped.map(\.0)))
                let reason = skipped.first?.1 ?? ""
                let unsaved = skipped.count == 1 ? "1 change wasn't saved" : "\(skipped.count) changes weren't saved"
                showToast((written.isEmpty ? "" : "Saved to \(files). ") + "\(unsaved) (\(reason.trimmingCharacters(in: CharacterSet(charactersIn: ".")))). It's on your clipboard.", seconds: 6)
            }
        }
    }

    /// The approved folders, after asking once whether Dial may write to the project holding this page. Asks only
    /// for local HTML pages; the answer is the page's git repository, or its folder.
    private func approveDialFolder(for address: String) -> [String] {
        let approved = Prefs.dialFolders
        guard let url = URL(string: address), url.isFileURL, ["html", "htm"].contains(url.pathExtension.lowercased()),
              DialWriter.scope(document: address, approved: approved) == nil else { return approved }
        let folder = DialWriter.projectFolder(of: url.standardizedFileURL.path)
        let alert = NSAlert()
        alert.messageText = "Let Dial write to files in \((folder as NSString).abbreviatingWithTildeInPath)?"
        alert.informativeText = "When you press Save on a page from this folder, Dial changes the CSS numbers you dragged in its .css and .html files. It asks again for any other folder."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return approved }
        Prefs.dialFolders = approved + [folder]
        return Prefs.dialFolders
    }

    /// Closes the sliders. With `restore`, the page goes back to how it was before dialing; if Point can't reach
    /// the page to do that, it says so, so a preview is never left behind silently.
    private func closeDial(restore: Bool) {
        if restore, let bridge = dialModel?.bridge, dialModel?.edited ?? 0 > 0 {
            bridge.call("reset") { [weak self] result in
                if case .success(let json) = result, json.contains("\"ok\":true") || ChromeBridge.isGone(json) { return }
                self?.showToast("Couldn't put the page back. Reload it to drop Dial's changes.", seconds: 5)
            }
        }
        dialPanel?.dismiss()
        dialPanel = nil
        dialModel = nil
    }

    // MARK: Pull

    @objc func togglePull() { toggleSelecting(forced: .pull) }

    private func cardImageRect(in frame: CGRect, size: CGSize) -> CGRect {
        CGRect(x: frame.minX + PullLayout.cardPadding, y: frame.maxY - PullLayout.cardPadding - size.height, width: size.width, height: size.height)
    }

    /// The saved pull waits in the bottom-right corner, where a fresh screenshot would, until it times out.
    private func dockPull(_ pull: Pull, image: NSImage?, markdown: String, from: CGRect) {
        toast?.dismiss()
        pullDock?.dismiss()
        let shape = CGSize(width: pull.screenFrame.width, height: pull.screenFrame.height)
        let size = PullLayout.fit(shape, in: PullLayout.dockImageMax)
        let view = PullDock(number: pull.number, sets: pull.sets ?? [], image: image, imageSize: size, markdown: markdown,
                            onCopy: { [weak self] in self?.copyToPasteboard(markdown) },
                            onHover: { [weak self] inside in self?.scheduleDockExit(after: inside ? nil : 2.5) })
        let panel = FloatingPanel(content: view, size: CGSize(width: 240, height: 80))
        pullDock = panel
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let fit = panel.fittingContentSize
        let bottom = (toolbar.frame?.maxY ?? screen.minY + 12) + 8
        let frame = CGRect(x: screen.maxX - fit.width - 20, y: bottom, width: fit.width, height: fit.height)
        let box = PullLayout.dockImageMax
        let to = CGRect(x: frame.minX + PullLayout.dockPadding + (box.width - size.width) / 2,
                        y: frame.minY + (frame.height - size.height) / 2, width: size.width, height: size.height)
        PullFlight.fly(image, from: from, to: to, radius: (Theme.innerRadius, 6)) { [weak self, weak panel] in
            guard let self, let panel, pullDock === panel else { return }
            panel.place(frame, keepingBottomRight: true)
            panel.present(from: .leading)
            scheduleDockExit(after: 5)
        }
    }

    /// Takes the docked pull away after `seconds`, or keeps it while the pointer is on it (`nil`).
    private func scheduleDockExit(after seconds: Double?) {
        dockGeneration += 1
        guard let seconds else { return }
        let current = dockGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, dockGeneration == current else { return }
            pullDock?.dismiss()
            pullDock = nil
        }
    }

    /// Captures what was clicked, or with `region` everything a drag selected, both as a note and as a pull,
    /// then opens the card with the choice Point guessed. The accessibility walk and the screenshots run off the
    /// main thread and give up after `captureBudget`, keeping what they have; a result that arrives after Esc or a
    /// mode switch is discarded.
    private func pick(at point: CGPoint, region: CGRect? = nil, choice: SelectionChoice, element: AXUIElement? = nil) {
        if let rect = practiceRect(), rect.insetBy(dx: -3, dy: -3).contains(point) {
            practicePick(at: point)
            return
        }
        // A miss during practice stops pointing instead of capturing, so Back and Skip work on the next click.
        if mode.exclusive {
            mode.exit()
            return
        }
        mode.suspend()
        board.hideAll()
        toolbar.conceal()
        board.concealThread()
        // A capture still running, or a card still open, belongs to nobody now.
        captureGeneration += 1
        let generation = captureGeneration
        // Let the window server drop the overlay before the screenshot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
            // Selecting may have been stopped (Esc, the toolbar) while the overlay was down.
            guard mode.isActive, generation == captureGeneration else { return }
            let budget = Date().addingTimeInterval(Self.captureBudget)
            let capture = SelectionCapture()
            // One answer for both captures: an element its app has dropped since the click makes both hit-test instead.
            let chosen = element.flatMap { Inspector.isValid($0) ? $0 : nil }
            let settle: @MainActor (Bool) -> Void = { [self] timedOut in
                finishCapture(capture, generation: generation, at: point, region: region, choice: choice, timedOut: timedOut)
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try region.map { try Pinner.annotation(in: $0, comment: "", deadline: budget) } ?? Self.pin(of: chosen, at: point) }
                Task { @MainActor in
                    guard !capture.done else {
                        if case .success(let late) = result { Store.removeScreenshot(of: late) }
                        return
                    }
                    capture.note = result
                    settle(false)
                }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try region.map { Puller.region($0, deadline: budget) } ?? Self.pull(of: chosen, at: point, deadline: budget) }
                Task { @MainActor in
                    guard !capture.done else {
                        if case .success(let late) = result { Store.removeScreenshot(atPath: late.screenshot, owner: late.id) }
                        return
                    }
                    capture.pull = result
                    settle(false)
                }
            }
            // Each walk checks its own deadline; this only fires if a call into a hung app never returns.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.captureBudget + 1) {
                settle(true)
            }
        }
    }

    /// The note for the element that was outlined, or for whatever is under `point` when none was.
    private nonisolated static func pin(of element: AXUIElement?, at point: CGPoint) throws -> Annotation {
        if let element { return try Pinner.annotation(of: element, at: point, comment: "") }
        return try Pinner.annotation(at: point, comment: "")
    }

    /// The reference for the element that was outlined, or for whatever is under `point` when none was.
    private nonisolated static func pull(of element: AXUIElement?, at point: CGPoint, deadline: Date) throws -> Pull {
        if let element { return try Puller.element(element, at: point, deadline: deadline) }
        return try Puller.element(at: point, deadline: deadline)
    }

    /// Opens the card once both captures are in, or once the timeout fires with whatever came back.
    private func finishCapture(_ capture: SelectionCapture, generation: Int, at point: CGPoint, region: CGRect?, choice: SelectionChoice, timedOut: Bool) {
        guard !capture.done, capture.isComplete || timedOut else { return }
        capture.done = true
        guard generation == captureGeneration, mode.isActive else {
            capture.discard()
            return
        }
        let timeout = NSError(domain: "Point", code: 1, userInfo: [NSLocalizedDescriptionKey: "That app took too long to answer."])
        let noteResult = capture.note ?? .failure(timeout)
        let pullResult = capture.pull ?? .failure(timeout)
        let note = try? noteResult.get()
        let pull = try? pullResult.get()
        guard note != nil || pull != nil else {
            // Both failed: the note's error says what to do (grant access, point at something else).
            let error: Error = if case .failure(let e) = noteResult { e } else { timeout }
            log("pick failed: \(error)")
            showToast("\(error)")
            toolbar.reveal()
            board.revealThread()
            board.refresh()
            mode.resume()
            return
        }
        // A choice whose capture failed falls back to the one that worked.
        let opening: SelectionChoice = note == nil ? .pull : pull == nil ? .point : choice
        showSelectionCard(SelectionDraft(note: note, pull: pull, anchor: region.map { CGPoint(x: $0.maxX, y: $0.maxY) } ?? point,
                                         markerPoint: region == nil ? point : note.flatMap(Self.pinPoint(of:)) ?? point), opening: opening)
    }

    /// Where a note's pin sits on screen: AFS keeps x as % of the window's width and y as points from its top.
    private static func pinPoint(of a: Annotation) -> CGPoint? {
        guard let win = a.native?.windowFrame else { return nil }
        return CGPoint(x: win.x + a.x / 100 * win.width, y: win.y + a.y)
    }

    private func showSelectionCard(_ selection: SelectionDraft, opening: SelectionChoice) {
        var d = selection
        let note = d.note
        let n = note?.native
        let title: String
        var details: [String]
        if let note {
            let name = n?.label ?? n?.title ?? n?.identifier
            let role = n?.role.replacingOccurrences(of: "AX", with: "") ?? note.element
            title = note.isMultiSelect == true ? "\(note.element) in \(name.map { "\(role) “\($0)”" } ?? role)" : name.map { "\(role) “\($0)”" } ?? role
            details = [
                [n?.appName, n?.windowTitle].compactMap { $0 }.joined(separator: " · "),
                note.sourceFile,
                note.elementPath,
            ].compactMap { $0 }.filter { !$0.isEmpty }
        } else {
            title = d.pull?.label ?? "Selection"
            details = [[d.pull?.appName, d.pull?.windowTitle].compactMap { $0 }.joined(separator: " · ")].filter { !$0.isEmpty }
        }
        let shot = d.pull?.screenshot ?? n?.screenshot
        if shot == nil { details.append("No screenshot: Screen Recording is off for Point") }
        let image = shot.flatMap(NSImage.init(contentsOfFile:))
        let frame = (d.pull?.screenFrame ?? n?.screenFrame).map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
            ?? CGRect(origin: d.anchor, size: .zero)
        d.image = image
        d.imageSize = PullLayout.fit(frame.size, in: PullLayout.cardImageMax)
        let id = d.id
        let view = SelectionCard(
            title: title,
            source: note?.sourceFile.map { URL(fileURLWithPath: $0).lastPathComponent },
            details: details,
            image: image,
            imageSize: d.imageSize,
            sets: ((try? store.pullSets()) ?? []).map(\.name),
            canPoint: d.note != nil,
            canPull: d.pull != nil,
            initial: opening,
            onChoice: { [weak self] choice in self?.choiceChanged(id, to: choice) },
            onSave: { [weak self] choice, text, line in self?.saveSelection(id, choice: choice, note: text, line: line) },
            onDiscard: { [weak self] in self?.discardSelection(id) })
        toolbar.reveal()
        board.revealThread()
        board.refresh()
        discardDraft()
        closeEditor()
        draft = d
        markerNumber.value = ((try? store.open().count) ?? 0) + 1
        if opening.savesNote { showMarker(at: d.markerPoint, multi: note?.isMultiSelect == true) }
        let panel = FloatingPanel(content: view, size: CGSize(width: PullLayout.cardWidth, height: 320))
        editor = panel
        editorDraft = id
        let cardFrame = panel.frame(at: d.anchor)
        // What you selected lifts off the screen and lands in the card. Without a picture, the card grows from where you clicked.
        let anchor: UnitPoint = image == nil ? FloatingPanel.anchor(of: NSPoint(x: d.anchor.x, y: Geometry.primaryHeight - d.anchor.y), in: cardFrame) : .topLeading
        // The card takes your typing at once, still unseen, so the first letters typed during the flight aren't lost.
        panel.place(cardFrame)
        panel.presence.shown = false
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        panel.makeKey()
        PullFlight.fly(image, from: Geometry.toAppKit(frame), to: cardImageRect(in: cardFrame, size: d.imageSize), radius: (0, Theme.innerRadius),
                       duration: Self.cardFlight) { [weak self, weak panel] in
            guard let self, let panel, editor === panel else { return }
            panel.present(from: anchor)
        }
    }

    /// The marker follows the segment: it is there while the choice saves a note.
    private func choiceChanged(_ id: String, to choice: SelectionChoice) {
        guard let d = draft, d.id == id else { return }
        if choice.savesNote {
            if marker == nil { showMarker(at: d.markerPoint, multi: d.note?.isMultiSelect == true) }
        } else {
            hideMarker()
        }
    }

    /// Marks the spot you clicked while you write, so you can see which element the note is for.
    /// It shows the number the note will get, so the pin that replaces it reads as the same object.
    private func showMarker(at point: CGPoint, multi: Bool = false) {
        marker?.close()
        let side = Theme.pinSize + PinPanel.margin * 2
        let p = NSPanel(contentRect: CGRect(x: point.x - side / 2, y: Geometry.primaryHeight - point.y - side / 2, width: side, height: side),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu
        p.backgroundColor = .clear
        p.isOpaque = false
        p.ignoresMouseEvents = true
        p.contentView = NSHostingView(rootView: PendingMarker(number: markerNumber, multi: multi).frame(width: side, height: side))
        p.orderFrontRegardless()
        marker = p
    }

    /// Takes the marker away when you switch to Pull, with a quick fade unless Reduce Motion is on.
    private func hideMarker() {
        guard let gone = marker else { return }
        marker = nil
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            gone.close()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Theme.exitDuration
            gone.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { gone.close() }
        }
    }

    /// Removes the pictures of whatever the open card was made from and forgets it. Used when the selection is
    /// discarded or abandoned (selecting stops); a save clears `draft` first, so what it kept keeps its picture.
    private func discardDraft() {
        guard let d = draft else { return }
        draft = nil
        if let note = d.note { Store.removeScreenshot(of: note) }
        if let pull = d.pull { Store.removeScreenshot(atPath: pull.screenshot, owner: pull.id) }
    }

    private func closeEditor() {
        editor?.dismiss()
        editor = nil
        editorDraft = nil
        marker?.close()
        marker = nil
    }

    private func discardSelection(_ id: String) {
        guard editorDraft == id, draft?.id == id else { return }
        discardDraft()
        closeEditor()
        mode.resume()
        board.refresh()
    }

    /// Saves what the choice says: the note through the store, the pull through the store and onto the clipboard.
    /// Whatever isn't saved loses its picture. The pull's picture then flies from the card into the corner.
    private func saveSelection(_ id: String, choice: SelectionChoice, note text: String, line: String?) {
        guard editorDraft == id, let d = draft, d.id == id, let card = editor else { return }
        var failure: String?
        var noteSaved = false
        if choice.savesNote, var a = d.note {
            a.comment = text
            do {
                let session = try store.session(forURL: a.url ?? "app://unknown", pageKey: a.native?.pageKey)
                try store.add(a, to: session.id)
                noteSaved = true
            } catch {
                // Nothing is saved yet: the card stays open so the text isn't lost.
                return showToast("Couldn't save the note: \(error)")
            }
        }
        var savedPull: Pull?
        if choice.savesPull, var p = d.pull {
            let typed = PullSet.splitIntent(line ?? "")
            p.intent = typed.intent
            p.sets = PullSet.names(typed.sets)
            do { savedPull = try store.addPull(p) } catch { failure = "Couldn't save the pull: \(error)" }
        }
        draft = nil
        if !noteSaved, let a = d.note { Store.removeScreenshot(of: a) }
        if savedPull == nil, let p = d.pull { Store.removeScreenshot(atPath: p.screenshot, owner: p.id) }
        let from = cardImageRect(in: card.frame, size: d.imageSize)
        closeEditor()
        mode.resume()
        refresh()
        if let failure { showToast(noteSaved ? "Saved the note. \(failure)" : failure) }
        guard let saved = savedPull else { return }
        let markdown = Markdown.renderPulls([saved])
        copyToPasteboard(markdown)
        dockPull(saved, image: d.image, markdown: markdown, from: from)
    }

    // MARK: Clipboard

    @objc func copyOpenNotes() {
        showToast(copiedMessage(copyOpen()))
    }

    /// Copies every open note as Markdown and returns how many it copied, or nil if the clipboard refused it.
    private func copyOpen() -> Int? {
        let open = (try? store.open()) ?? []
        guard !open.isEmpty else { return 0 }
        let text = Markdown.render(open, detail: copyDetail, pulls: (try? store.pulls()) ?? [])
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text, forType: .string) else { return nil }
        if Prefs.clearAfterSending { dismiss(open.map(\.id), unchanged: open) }
        return open.count
    }

    // MARK: Webhook

    /// The toolbar's Clear: dismisses the notes and, with auto-send on, tells the webhook which ones went.
    private func clear(_ ids: [String]) {
        dismiss(ids, announce: webhook.autoSend)
    }

    /// Sends every open note as one `submit`, with the same Markdown Copy would give.
    @objc private func sendOpenNotes() {
        let open = (try? store.open()) ?? []
        guard !open.isEmpty else { return showToast("No open notes to send.") }
        let output = Markdown.render(open, detail: copyDetail, pulls: (try? store.pulls()) ?? [])
        let ids = open.map(\.id)
        showToast("Sending \(noteCount(open.count))…")
        webhook.send(Webhook.body(.submit, url: nil, annotations: open, output: output)) { [weak self] outcome in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch outcome {
                case .delivered:
                    if Prefs.clearAfterSending { dismiss(ids, unchanged: open) }
                    showToast("Sent \(noteCount(ids.count)).", symbol: "checkmark.circle.fill")
                case .rejected(let status):
                    showToast("The webhook refused the notes (HTTP \(status)).")
                case .failed(let reason):
                    showToast("Couldn't reach the webhook: \(reason)")
                }
            }
        }
    }

    @objc private func setWebhookURL() {
        let alert = NSAlert()
        alert.messageText = "Webhook URL"
        alert.informativeText = "Point posts notes here as JSON, in the same format Agentation uses. Leave it empty to turn webhooks off."
        let field = NSTextField(string: webhook.url?.absoluteString ?? "")
        field.placeholderString = "https://example.com/hooks/point"
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            webhook.url = nil
            Prefs.webhookURL = nil
            refresh()
            return showToast("Webhooks are off.")
        }
        guard let url = Webhook.url(text) else { return showToast("That isn't an http or https address.") }
        webhook.url = url
        Prefs.webhookURL = url
        refresh()
        showToast(webhook.autoSend ? "Point sends every note change to \(url.host ?? "it")." : "Saved. Send notes from the menu or the toolbar.")
    }

    @objc private func toggleWebhookAutoSend() {
        webhook.autoSend.toggle()
        Prefs.webhookAutoSend = webhook.autoSend
        refresh()
    }

    @objc private func toggleClearAfterSending() {
        Prefs.clearAfterSending.toggle()
    }

    private func webhookMenu(open: Int) -> NSMenuItem {
        let parent = NSMenuItem(title: "Webhook", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if let url = webhook.url {
            let to = NSMenuItem(title: "Sends to \(url.host ?? url.absoluteString)", action: nil, keyEquivalent: "")
            to.isEnabled = false
            sub.addItem(to)
        }
        sub.addItem(item(webhook.url == nil ? "Set URL…" : "Change URL…", #selector(setWebhookURL)))
        let auto = item("Send every change automatically", #selector(toggleWebhookAutoSend))
        auto.state = webhook.autoSend ? .on : .off
        if webhook.url == nil { auto.action = nil }
        sub.addItem(auto)
        let send = item("Send open notes now (\(open))", #selector(sendOpenNotes))
        if webhook.url == nil || open == 0 { send.action = nil }
        sub.addItem(send)
        parent.submenu = sub
        return parent
    }

    /// How much the Copy action includes. Agents reading over MCP get every field whatever this says.
    private var copyDetail: Markdown.Detail {
        get { UserDefaults.standard.string(forKey: "copyDetail").flatMap(Markdown.Detail.init) ?? .standard }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "copyDetail") }
    }

    @objc private func setCopyDetail(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let d = Markdown.Detail(rawValue: raw) else { return }
        copyDetail = d
    }

    private func copyDetailMenu() -> NSMenuItem {
        let parent = NSMenuItem(title: "Copy detail", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let names: [Markdown.Detail: String] = [.compact: "Compact: note, selected text and source line", .standard: "Standard: adds path and screenshot", .forensic: "Forensic: every field"]
        for d in Markdown.Detail.allCases {
            let mi = NSMenuItem(title: names[d] ?? d.rawValue, action: #selector(setCopyDetail(_:)), keyEquivalent: "")
            mi.representedObject = d.rawValue
            mi.target = self
            mi.state = d == copyDetail ? .on : .off
            sub.addItem(mi)
        }
        sub.addItem(.separator())
        let clear = item("Clear notes after copying or sending", #selector(toggleClearAfterSending))
        clear.state = Prefs.clearAfterSending ? .on : .off
        sub.addItem(clear)
        parent.submenu = sub
        return parent
    }

    private func copiedMessage(_ count: Int?) -> String {
        guard let count else { return "Couldn't copy: the clipboard refused the notes." }
        return count == 0 ? "No open notes to copy." : "Copied \(noteCount(count))."
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let open = (try? store.open()) ?? []
        menu.addItem(item(mode.isActive && mode.forced != .pull ? "Stop pointing" : "Start pointing", #selector(toggleAnnotate), key: "a"))
        menu.addItem(item(mode.isActive && mode.forced == .pull ? "Stop pulling" : "Start pulling", #selector(togglePull), key: "p"))
        menu.addItem(item("Dial the web element under the pointer", #selector(startDial), key: "d"))
        menu.addItem(item("Copy notes as Markdown (\(open.count))", #selector(copyOpenNotes), key: "c"))
        menu.addItem(copyDetailMenu())
        menu.addItem(webhookMenu(open: open.count))
        menu.addItem(item(board.hidden ? "Show pins" : "Hide pins", #selector(togglePins)))
        menu.addItem(pullsMenu())
        menu.addItem(.separator())
        if !open.isEmpty {
            for (i, a) in open.prefix(12).enumerated() {
                let label = "\(i + 1). \(a.native?.appName ?? "") · \(a.comment.prefix(48))"
                let mi = NSMenuItem(title: label, action: #selector(revealNote(_:)), keyEquivalent: "")
                mi.representedObject = a.id
                mi.target = self
                if a.status == .acknowledged { mi.image = NSImage(systemSymbolName: "hammer", accessibilityDescription: "Agent is on it") }
                menu.addItem(mi)
            }
            menu.addItem(.separator())
        }
        let status = NSMenuItem(title: serverError ?? "Agents connect at http://127.0.0.1:\(server?.port ?? 4848)", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(item("Setup and permissions…", #selector(showWelcome)))
        menu.addItem(.separator())
        menu.addItem(item("Quit Point", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
    }

    private func item(_ title: String, _ action: Selector, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if key == "a" || key == "c" || key == "p" || key == "d" { mi.keyEquivalentModifierMask = [.option, .shift] }
        mi.target = target ?? self
        return mi
    }

    @objc private func revealNote(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let a = try? store.annotation(id) else { return }
        if let bid = a.native?.bundleId { NSRunningApplication.runningApplications(withBundleIdentifier: bid).first?.activate() }
        let open = (try? store.open()) ?? []
        let number = (open.firstIndex { $0.id == id } ?? 0) + 1
        let f = a.native?.screenFrame
        board.openThread(id, number: number, at: CGPoint(x: f?.x ?? 200, y: f?.y ?? 200))
    }

    private func pullsMenu() -> NSMenuItem {
        let pulls = (try? store.pulls()) ?? []
        let sets = PullSet.group(pulls)
        let parent = NSMenuItem(title: "Pulls (\(pulls.count))", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if pulls.isEmpty {
            let none = NSMenuItem(title: "None yet: press ⌥⇧A and click something outside your own app", action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        } else {
            sub.addItem(item("Copy all pulls", #selector(copyAllPulls)))
            sub.addItem(.separator())
            for s in sets {
                let mi = NSMenuItem(title: "@\(s.name) · \(s.pulls.count == 1 ? "1 pull" : "\(s.pulls.count) pulls")", action: nil, keyEquivalent: "")
                let actions = NSMenu()
                for (title, action) in [("Copy as Markdown", #selector(copyPullSet(_:))), ("Delete set", #selector(deletePullSet(_:)))] {
                    let a = NSMenuItem(title: title, action: action, keyEquivalent: "")
                    a.representedObject = s.name
                    a.target = self
                    actions.addItem(a)
                }
                mi.submenu = actions
                sub.addItem(mi)
            }
            if !sets.isEmpty { sub.addItem(.separator()) }
            for p in pulls.prefix(12) {
                let mi = NSMenuItem(title: "Pull \(p.number) · \(p.label)".prefix(80).description, action: nil, keyEquivalent: "")
                let actions = NSMenu()
                for (title, action) in [("Copy as Markdown", #selector(copyPull(_:))), ("Delete", #selector(deletePull(_:)))] {
                    let a = NSMenuItem(title: title, action: action, keyEquivalent: "")
                    a.representedObject = p.id
                    a.target = self
                    actions.addItem(a)
                }
                if !sets.isEmpty {
                    actions.addItem(.separator())
                    for s in sets {
                        let t = NSMenuItem(title: "@" + s.name, action: #selector(togglePullInSet(_:)), keyEquivalent: "")
                        t.representedObject = [p.id, s.name]
                        t.target = self
                        t.state = (p.sets ?? []).contains(s.name) ? .on : .off
                        actions.addItem(t)
                    }
                }
                mi.submenu = actions
                sub.addItem(mi)
            }
        }
        parent.submenu = sub
        return parent
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func copyAllPulls() {
        let pulls = (try? store.pulls()) ?? []
        guard !pulls.isEmpty else { return showToast("No pulls to copy.") }
        copyToPasteboard(Markdown.renderPulls(pulls))
        showToast("Copied \(pulls.count == 1 ? "1 pull" : "\(pulls.count) pulls").")
    }

    @objc private func copyPull(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let p = try? store.pull(idOrNumber: id) else { return }
        copyToPasteboard(Markdown.renderPulls([p]))
        showToast("Copied Pull \(p.number).")
    }

    @objc private func deletePull(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let p = try? store.pull(idOrNumber: id) else { return }
        try? store.deletePull(id)
        showToast("Deleted Pull \(p.number).")
    }

    @objc private func copyPullSet(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let set = try? store.pullSet(name) else { return }
        copyToPasteboard(Markdown.renderSet(set))
        showToast("Copied @\(set.name).")
    }

    /// Deleting a set keeps its pulls: only the grouping goes.
    @objc private func deletePullSet(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        do {
            try store.deletePullSet(name)
            showToast("Deleted @\(name). Its pulls are still saved.")
        } catch { showToast("Couldn't delete @\(name): \(error)") }
    }

    @objc private func togglePullInSet(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        do {
            let p = sender.state == .on ? try store.removePull(pair[0], fromSet: pair[1]) : try store.addPull(pair[0], toSet: pair[1])
            let inSet = (p.sets ?? []).contains(pair[1])
            showToast(inSet ? "Added Pull \(p.number) to @\(pair[1])." : "Took Pull \(p.number) out of @\(pair[1]).")
        } catch { showToast("Couldn't change @\(pair[1]): \(error)") }
    }

    @objc private func togglePins() { toolbar.model.onTogglePins() }

    /// Dismisses the notes that are still open and returns them as they were. With `unchanged`, a note is
    /// dismissed only if it is still exactly the version given, so one edited since it was sent stays open.
    /// `announce`: tell the webhook, as one `annotations.clear` in order with the other note events.
    @discardableResult
    private func dismiss(_ ids: [String], unchanged: [Annotation] = [], announce: Bool = false) -> [Annotation] {
        let versions = Dictionary(unchanged.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let done = (try? store.dismiss(ids, note: "Cleared by the person", unchanged: versions, announce: announce)) ?? []
        refresh()
        return done
    }

    /// A short message above the toolbar's spot, bottom right, away from the content you're pointing at.
    private func showToast(_ message: String, symbol: String? = nil, seconds: Double = 2.5) {
        toast?.dismiss()
        let panel = FloatingPanel(content: ToastView(message: message, symbol: symbol), size: CGSize(width: 320, height: 60))
        panel.clickThrough = true
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let size = panel.fittingContentSize
        let bottom = (toolbar.frame?.maxY ?? screen.minY + 12) + 8
        panel.place(CGRect(x: screen.maxX - size.width - 20, y: bottom, width: size.width, height: size.height), keepingBottomRight: true)
        // It rises out of the toolbar it sits on.
        panel.present(from: .bottom)
        toast = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak panel] in panel?.dismiss() }
    }
}

/// Preferences kept between launches.
@MainActor enum Prefs {
    static var webhookURL: URL? {
        get { UserDefaults.standard.string(forKey: "webhookURL").flatMap(Webhook.url) }
        set { UserDefaults.standard.set(newValue?.absoluteString, forKey: "webhookURL") }
    }
    static var webhookAutoSend: Bool {
        get { UserDefaults.standard.bool(forKey: "webhookAutoSend") }
        set { UserDefaults.standard.set(newValue, forKey: "webhookAutoSend") }
    }
    /// Project folders Dial may write to, approved one at a time on first Save.
    static var dialFolders: [String] {
        get { UserDefaults.standard.stringArray(forKey: "dialFolders") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "dialFolders") }
    }
    /// Agentation's "clear on copy/send": notes you hand off leave the screen.
    static var clearAfterSending: Bool {
        get { UserDefaults.standard.bool(forKey: "clearAfterSending") }
        set { UserDefaults.standard.set(newValue, forKey: "clearAfterSending") }
    }
}

func log(_ s: String) { FileHandle.standardError.write(Data("[point] \(s)\n".utf8)) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated { StateRender.runIfAsked() }
let delegate = AppDelegate()
app.delegate = delegate
app.run()
