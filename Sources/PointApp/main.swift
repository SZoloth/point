import AppKit
import Carbon.HIToolbox
import SwiftUI
import PointCapture
import PointCore
import PointServer

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var store: Store!
    private var server: HTTPServer?
    private var serverError: String?
    private let mode = AnnotateMode()
    private var board: PinBoard!
    private var editor: FloatingPanel?
    private var marker: NSPanel?
    private let markerNumber = MarkerNumber()
    /// The draft the open editor belongs to. Save and Cancel do nothing once it has moved on,
    /// so a key press reaching the editor while it fades out can't act twice.
    private var editorDraft: String?
    private var hotKeys: [HotKey] = []
    private var timer: Timer?
    private var toast: FloatingPanel?
    private let toolbar = ToolbarPanel()
    private let welcome = WelcomeModel()
    private var welcomePanel: FloatingPanel?

    func applicationDidFinishLaunching(_ note: Notification) {
        do {
            store = try Store()
        } catch {
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        try? store.prune()
        board = PinBoard(store: store)
        startServer()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "pin", accessibilityDescription: "Point")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        mode.onPick = { [weak self] p in self?.pick(at: p) }
        PinState.shared.onPinHover = { [weak self] in self?.mode.clearHover() }
        mode.onExit = { [weak self] in
            guard let self else { return }
            closeEditor()
            toolbar.hide()
            board.showAll = false
            board.refresh()
        }
        let tb = toolbar.model
        tb.onTogglePins = { [weak self] in
            guard let self else { return }
            board.hidden.toggle()
            tb.pinsHidden = board.hidden
            board.refresh()
        }
        tb.onCopy = { [weak self] in (self?.copyOpen() ?? 0) > 0 }
        tb.openIDs = { [weak self] in ((try? self?.store.open()) ?? []).map(\.id) }
        tb.onClear = { [weak self] ids in self?.dismiss(ids) }
        tb.onClose = { [weak self] in self?.mode.exit() }
        welcome.mcpCommand = mcpCommand
        welcome.onStart = { [weak self] in self?.hideWelcome(); self?.toggleAnnotate() }
        welcome.onClose = { [weak self] in self?.hideWelcome() }

        let optShift = optionKey | shiftKey
        hotKeys = [
            HotKey(keyCode: kVK_ANSI_A, modifiers: optShift) { [weak self] in self?.toggleAnnotate() },
            HotKey(keyCode: kVK_ANSI_C, modifiers: optShift) { [weak self] in
                guard let self else { return }
                showToast(copiedMessage(copyOpen()))
            },
        ]

        if !(hotKeys.first?.isRegistered ?? true) {
            welcome.warnings.append("Another app already uses ⌥⇧A, so the shortcut won't start Point. Start from this window or the menu bar icon.")
        }
        if let serverError {
            welcome.warnings.append("\(serverError), so agents can't reach Point. Quit whatever else is using it, then reopen Point.")
        }

        _ = store.subscribe { [weak self] _ in Task { @MainActor in self?.refresh() } }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()

        log("launched trusted=\(Inspector.isTrusted) port=\(server?.port ?? 0)")
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "welcomed") || !welcome.warnings.isEmpty {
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
        markerNumber.value = open.count + 1
        toolbar.model.waiting = open.filter(\.needsReply).count
        if welcomePanel?.isVisible == true { welcome.refresh() }
    }

    // MARK: Welcome

    @objc func showWelcome() {
        welcome.refresh()
        welcome.copied = false
        if welcomePanel == nil { welcomePanel = FloatingPanel(content: WelcomeView(model: welcome), size: CGSize(width: 400, height: 360)) }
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
        return "claude mcp add point \(env)-- \"\(path)\" mcp"
    }

    private func startServer() {
        let port = UInt16(ProcessInfo.processInfo.environment["POINT_PORT"] ?? "") ?? 4848
        let s = HTTPServer(store: store, port: port)
        do {
            try s.start()
            server = s
        } catch {
            serverError = "Port \(port) is already in use"
        }
    }

    // MARK: Annotate

    @objc func toggleAnnotate() {
        if mode.isActive { mode.exit(); return }
        guard Inspector.isTrusted else {
            showWelcome()
            return
        }
        hideWelcome()
        board.showAll = true
        mode.enter()
        toolbar.show()
    }

    private func pick(at point: CGPoint) {
        mode.suspend()
        board.hideAll()
        toolbar.conceal()
        board.concealThread()
        // Let the window server drop the overlay before the screenshot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
            // Pointing may have been stopped (Esc, the toolbar) while the overlay was down.
            guard mode.isActive else {
                board.revealThread()
                return
            }
            let draft: Annotation
            do {
                draft = try Pinner.annotation(at: point, comment: "")
            } catch {
                log("pick failed: \(error)")
                showToast("\(error)")
                toolbar.reveal()
                board.revealThread()
                mode.resume()
                return
            }
            let n = draft.native
            let name = n?.label ?? n?.title ?? n?.identifier
            let role = n?.role.replacingOccurrences(of: "AX", with: "") ?? draft.element
            let title = name.map { "\(role) “\($0)”" } ?? role
            let details = [
                [n?.appName, n?.windowTitle].compactMap { $0 }.joined(separator: " · "),
                draft.sourceFile,
                draft.elementPath,
                draft.native?.screenshot == nil ? "No screenshot: Screen Recording is off for Point" : nil,
            ].compactMap { $0 }.filter { !$0.isEmpty }
            let view = NoteEditor(
                title: title,
                source: draft.sourceFile.map { URL(fileURLWithPath: $0).lastPathComponent },
                details: details,
                onSave: { [weak self] text, intent, severity in
                    guard let self, editorDraft == draft.id else { return }
                    var a = draft
                    a.comment = text
                    a.intent = intent
                    a.severity = severity
                    save(a)
                },
                onCancel: { [weak self] in
                    guard let self, editorDraft == draft.id else { return }
                    if let shot = draft.native?.screenshot { try? FileManager.default.removeItem(atPath: shot) }
                    closeEditor()
                    mode.resume()
                    board.refresh()
                })
            toolbar.reveal()
            board.revealThread()
            closeEditor()
            markerNumber.value = ((try? store.open().count) ?? 0) + 1
            showMarker(at: point)
            let panel = FloatingPanel(content: view, size: CGSize(width: 300, height: 160))
            panel.show(at: point)
            editor = panel
            editorDraft = draft.id
        }
    }

    /// Marks the spot you clicked while you write, so you can see which element the note is for.
    /// It shows the number the note will get, so the pin that replaces it reads as the same object.
    private func showMarker(at point: CGPoint) {
        let side = Theme.pinSize + PinPanel.margin * 2
        let p = NSPanel(contentRect: CGRect(x: point.x - side / 2, y: Geometry.primaryHeight - point.y - side / 2, width: side, height: side),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .popUpMenu
        p.backgroundColor = .clear
        p.isOpaque = false
        p.ignoresMouseEvents = true
        p.contentView = NSHostingView(rootView: PendingMarker(number: markerNumber).frame(width: side, height: side))
        p.orderFrontRegardless()
        marker = p
    }

    private func closeEditor() {
        editor?.dismiss()
        editor = nil
        editorDraft = nil
        marker?.close()
        marker = nil
    }

    private func save(_ a: Annotation) {
        do {
            let session = try store.session(forURL: a.url ?? "app://unknown")
            try store.add(a, to: session.id)
        } catch {
            showToast("Couldn't save the note: \(error). Your text is still here.")
            return
        }
        closeEditor()
        mode.resume()
        refresh()
    }

    // MARK: Clipboard

    @objc func copyOpenNotes() {
        showToast(copiedMessage(copyOpen()))
    }

    /// Copies every open note as Markdown and returns how many it copied.
    private func copyOpen() -> Int {
        let open = (try? store.open()) ?? []
        guard !open.isEmpty else { return 0 }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Markdown.render(open), forType: .string)
        return open.count
    }

    private func copiedMessage(_ count: Int) -> String {
        switch count {
        case 0: "No open notes to copy."
        case 1: "Copied 1 note as Markdown."
        default: "Copied \(count) notes as Markdown."
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let open = (try? store.open()) ?? []
        menu.addItem(item(mode.isActive ? "Stop annotating" : "Annotate", #selector(toggleAnnotate), key: "a"))
        menu.addItem(item("Copy notes as Markdown (\(open.count))", #selector(copyOpenNotes), key: "c"))
        menu.addItem(item(board.hidden ? "Show pins" : "Hide pins", #selector(togglePins)))
        menu.addItem(.separator())
        if !open.isEmpty {
            for (i, a) in open.prefix(12).enumerated() {
                let label = "\(i + 1). \(a.native?.appName ?? "") · \(a.comment.prefix(48))"
                let mi = NSMenuItem(title: label, action: #selector(revealNote(_:)), keyEquivalent: "")
                mi.representedObject = a.id
                mi.target = self
                if a.status == .acknowledged { mi.image = NSImage(systemSymbolName: "hammer", accessibilityDescription: "In progress") }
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
        if key == "a" || key == "c" { mi.keyEquivalentModifierMask = [.option, .shift] }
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

    @objc private func togglePins() { toolbar.model.onTogglePins() }

    private func dismiss(_ ids: [String]) {
        for id in ids { _ = try? store.setStatus(id, .dismissed, by: "human", note: "Cleared by the person", onlyIfOpen: true) }
        refresh()
    }

    /// A short message above the toolbar's spot, bottom right, away from the content you're pointing at.
    private func showToast(_ message: String) {
        toast?.dismiss()
        let view = Surface(padding: 10) {
            Text(message).font(Theme.body).frame(maxWidth: 300, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        let panel = FloatingPanel(content: view, size: CGSize(width: 320, height: 60))
        panel.clickThrough = true
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let size = panel.fittingContentSize
        let bottom = (toolbar.frame?.maxY ?? screen.minY + 12) + 8
        panel.place(CGRect(x: screen.maxX - size.width - 20, y: bottom, width: size.width, height: size.height), keepingBottomRight: true)
        // It rises out of the toolbar it sits on.
        panel.present(from: .bottom)
        toast = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak panel] in panel?.dismiss() }
    }
}

func log(_ s: String) { FileHandle.standardError.write(Data("[point] \(s)\n".utf8)) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
