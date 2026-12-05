import AppKit
import Carbon.HIToolbox
import SwiftUI
import TackCapture
import TackCore
import TackServer

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var store: Store!
    private var server: HTTPServer?
    private var serverError: String?
    private let mode = AnnotateMode()
    private var board: PinBoard!
    private var editor: FloatingPanel?
    private var hotKeys: [HotKey] = []
    private var timer: Timer?
    private var toast: FloatingPanel?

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
        statusItem.button?.image = NSImage(systemSymbolName: "pin", accessibilityDescription: "Tack")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        mode.onPick = { [weak self] p in self?.pick(at: p) }
        mode.onExit = { [weak self] in self?.editor?.close(); self?.board.showAll = false; self?.board.refresh() }

        let optShift = optionKey | shiftKey
        hotKeys = [
            HotKey(keyCode: kVK_ANSI_A, modifiers: optShift) { [weak self] in self?.toggleAnnotate() },
            HotKey(keyCode: kVK_ANSI_C, modifiers: optShift) { [weak self] in self?.copyOpen(quiet: false) },
        ]

        _ = store.subscribe { [weak self] _ in Task { @MainActor in self?.board.refresh() } }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.board.refresh() }
        }

        log("launched trusted=\(Inspector.isTrusted) port=\(server?.port ?? 0)")
        if !Inspector.isTrusted { Inspector.requestTrust() }
        if ProcessInfo.processInfo.arguments.contains("--annotate") { toggleAnnotate() }
    }

    private func startServer() {
        let port = UInt16(ProcessInfo.processInfo.environment["TACK_PORT"] ?? "") ?? 4848
        let s = HTTPServer(store: store, port: port)
        do {
            try s.start()
            server = s
        } catch {
            serverError = "Port \(port) is in use"
        }
    }

    // MARK: Annotate

    @objc func toggleAnnotate() {
        if mode.isActive { mode.exit(); return }
        guard Inspector.isTrusted else {
            Inspector.requestTrust()
            showToast("Tack needs Accessibility access to see elements. Turn it on in System Settings, then try again.")
            return
        }
        board.showAll = true
        mode.enter()
    }

    private func pick(at point: CGPoint) {
        mode.suspend()
        board.hideAll()
        // Let the window server drop the overlay before the screenshot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
            let draft: Annotation
            do {
                draft = try Pinner.annotation(at: point, comment: "")
            } catch {
                log("pick failed: \(error)")
                showToast("\(error)")
                mode.resume()
                return
            }
            let n = draft.native
            let title = n?.label ?? n?.title ?? n?.identifier ?? n?.role ?? draft.element
            let subtitle = [n?.appName, n?.windowTitle, draft.sourceFile.map { URL(fileURLWithPath: $0).lastPathComponent }].compactMap { $0 }.joined(separator: " · ")
            let view = NoteEditor(title: title, subtitle: subtitle, onSave: { [weak self] text, intent, severity in
                var a = draft
                a.comment = text
                a.intent = intent
                a.severity = severity
                self?.save(a)
            }, onCancel: { [weak self] in
                if let shot = draft.native?.screenshot { try? FileManager.default.removeItem(atPath: shot) }
                self?.editor?.close()
                self?.mode.resume()
                self?.board.refresh()
            })
            editor?.close()
            let panel = FloatingPanel(content: view, size: CGSize(width: 420, height: 180))
            let anchor = n?.screenFrame.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) } ?? CGRect(origin: point, size: .zero)
            panel.show(near: anchor)
            editor = panel
        }
    }

    private func save(_ a: Annotation) {
        do {
            let session = try store.session(forURL: a.url ?? "app://unknown")
            try store.add(a, to: session.id)
            copyOpen(quiet: true)
            showToast("Pinned. Open notes copied to the clipboard.")
        } catch {
            showToast("Could not save the note: \(error). Your text is still in the editor.")
            return
        }
        editor?.close()
        mode.resume()
        board.refresh()
    }

    // MARK: Clipboard

    @objc func copyOpenNotes() { copyOpen(quiet: false) }

    private func copyOpen(quiet: Bool) {
        let open = (try? store.open()) ?? []
        guard !open.isEmpty else {
            if !quiet { showToast("No open notes.") }
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Markdown.render(open), forType: .string)
        if !quiet { showToast("Copied \(open.count) note\(open.count == 1 ? "" : "s").") }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let open = (try? store.open()) ?? []
        menu.addItem(item(mode.isActive ? "Stop annotating" : "Annotate", #selector(toggleAnnotate), key: "a"))
        menu.addItem(item("Copy open notes (\(open.count))", #selector(copyOpenNotes), key: "c"))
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
            menu.addItem(item("Clear resolved and open notes…", #selector(clearAll)))
            menu.addItem(.separator())
        }
        let status = NSMenuItem(title: serverError ?? "Agents connect at http://127.0.0.1:\(server?.port ?? 4848)", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(item("Copy MCP setup command", #selector(copyMCPCommand)))
        if !Inspector.isTrusted { menu.addItem(item("Grant Accessibility access…", #selector(grant))) }
        menu.addItem(.separator())
        menu.addItem(item("Quit Tack", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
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
        board.openThread(id, number: number, near: Geometry.toAppKit(CGRect(x: f?.x ?? 200, y: f?.y ?? 200, width: f?.width ?? 1, height: f?.height ?? 1)))
    }

    @objc private func clearAll() {
        let alert = NSAlert()
        alert.messageText = "Clear all open notes?"
        alert.informativeText = "Each one is marked dismissed. Agents will no longer see them."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for a in (try? store.open()) ?? [] { _ = try? store.setStatus(a.id, .dismissed, by: "human", note: "Cleared by the person") }
        board.refresh()
    }

    @objc private func copyMCPCommand() {
        let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/tack").path
        let path = FileManager.default.isExecutableFile(atPath: cli) ? cli : "tack"
        NSPasteboard.general.clearContents()
        let url = "http://127.0.0.1:\(server?.port ?? 4848)"
        NSPasteboard.general.setString("claude mcp add tack -e TACK_URL=\(url) -- \"\(path)\" mcp", forType: .string)
        showToast("Copied. Paste it in a terminal to connect Claude Code.")
    }

    @objc private func grant() { Inspector.requestTrust() }

    private func showToast(_ message: String) {
        toast?.close()
        let view = Card { Text(message).frame(maxWidth: 320, alignment: .leading) }
        let panel = FloatingPanel(content: view, size: CGSize(width: 340, height: 60))
        panel.ignoresMouseEvents = true
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let size = panel.fittingContentSize
        panel.setFrame(CGRect(x: screen.maxX - size.width - 16, y: screen.maxY - size.height - 12, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        toast = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak panel] in panel?.close() }
    }
}

func log(_ s: String) { FileHandle.standardError.write(Data("[tack] \(s)\n".utf8)) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
