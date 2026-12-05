import AppKit
import SwiftUI
import TackCapture
import TackCore

/// A numbered marker that sits on an annotated element. Click it to see the thread.
final class PinPanel: NSPanel {
    static let size: CGFloat = 22
    var onClick: (() -> Void)?

    init(number: Int, status: Annotation.Status) {
        super.init(contentRect: CGRect(x: 0, y: 0, width: Self.size, height: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = NSHostingView(rootView: PinDot(number: number, acknowledged: status == .acknowledged))
        host.frame = CGRect(x: 0, y: 0, width: Self.size, height: Self.size)
        contentView = host
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
}

struct PinDot: View {
    let number: Int
    let acknowledged: Bool

    var body: some View {
        Text("\(number)")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: PinPanel.size, height: PinPanel.size)
            .background(acknowledged ? Color.orange : Color.accentColor, in: .circle)
            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
            .accessibilityLabel(acknowledged ? "Note \(number), agent is working on it" : "Note \(number)")
    }
}

struct ThreadView: View {
    let annotation: Annotation
    let number: Int
    /// Returns false when the reply could not be saved, so the text stays in the field.
    var onReply: (String) -> Bool
    var onResolve: () -> Void
    var onDelete: () -> Void
    var onClose: () -> Void

    @State private var reply = ""

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Note \(number)").font(.headline)
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(action: onClose) { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Close")
                }
                Text(annotation.comment).textSelection(.enabled)
                if let thread = annotation.thread, !thread.isEmpty {
                    Divider()
                    ForEach(thread) { m in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.role == .agent ? "Agent" : "You").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(m.content).textSelection(.enabled)
                        }
                    }
                }
                TextField("Reply", text: $reply, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .onSubmit(send)
                HStack {
                    Button("Delete", role: .destructive, action: onDelete)
                    Spacer()
                    Button("Mark resolved", action: onResolve)
                }
            }
        }
        .frame(width: 340)
    }

    private var statusText: String {
        switch annotation.status ?? .pending {
        case .pending: "Waiting for an agent"
        case .acknowledged: "Agent is on it"
        case .resolved: "Resolved"
        case .dismissed: "Dismissed"
        }
    }

    private func send() {
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if onReply(t) { reply = "" }
    }
}

/// Keeps one pin per open annotation over its element, following the element's window as it moves.
@MainActor
final class PinBoard {
    private var pins: [String: PinPanel] = [:]
    private var pinStyle: [String: String] = [:]
    private var threadPanel: FloatingPanel?
    let store: Store
    var showAll = false
    private var lastOtherApp: pid_t?

    init(store: Store) { self.store = store }

    func refresh() {
        let open = (try? store.open()) ?? []
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != getpid() { lastOtherApp = front }
        let frontmost = lastOtherApp
        let ids = Set(open.map(\.id))
        for (id, pin) in pins where !ids.contains(id) {
            pin.orderOut(nil)
            pins[id] = nil
            pinStyle[id] = nil
        }
        var windowCache: [String: [(String?, CGRect)]] = [:]
        for (i, a) in open.enumerated() {
            guard let n = a.native, let box = a.boundingBox else { continue }
            let app = n.bundleId.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
                ?? n.pid.flatMap { NSRunningApplication(processIdentifier: $0) }
            let visible = app != nil && (showAll || app?.processIdentifier == frontmost || app?.processIdentifier == getpid())
            guard visible else {
                pins[a.id]?.orderOut(nil)
                continue
            }
            let key = n.bundleId ?? "\(n.pid ?? 0)"
            let windows = windowCache[key] ?? Self.windows(of: app)
            windowCache[key] = windows
            guard let win = windows.first(where: { $0.0 == n.windowTitle })?.1 ?? (windows.count == 1 ? windows[0].1 : nil) else {
                pins[a.id]?.orderOut(nil)
                continue
            }
            let elementTopRight = CGPoint(x: win.minX + box.x + box.width, y: win.minY + box.y)
            guard win.insetBy(dx: -PinPanel.size, dy: -PinPanel.size).contains(elementTopRight) else {
                pins[a.id]?.orderOut(nil)
                continue
            }
            let r = Geometry.toAppKit(CGRect(x: elementTopRight.x - PinPanel.size / 2, y: elementTopRight.y - PinPanel.size / 2, width: PinPanel.size, height: PinPanel.size))
            let style = "\(i + 1)-\((a.status ?? .pending).rawValue)"
            if pinStyle[a.id] != style, let stale = pins[a.id] {
                stale.orderOut(nil)
                pins[a.id] = nil
            }
            pinStyle[a.id] = style
            let pin = pins[a.id] ?? makePin(a, number: i + 1)
            if pin.frame.origin != r.origin { pin.setFrameOrigin(r.origin) }
            if !pin.isVisible { pin.orderFrontRegardless() }
        }
    }

    func hideAll() { pins.values.forEach { $0.orderOut(nil) } }

    private func makePin(_ a: Annotation, number: Int) -> PinPanel {
        let pin = PinPanel(number: number, status: a.status ?? .pending)
        pin.onClick = { [weak self, weak pin] in
            guard let pin else { return }
            self?.openThread(a.id, number: number, near: pin.frame)
        }
        pins[a.id] = pin
        return pin
    }

    func openThread(_ id: String, number: Int, near frame: CGRect) {
        guard let a = try? store.annotation(id) else { return }
        threadPanel?.close()
        let view = ThreadView(
            annotation: a, number: number,
            onReply: { [weak self] text in
                guard (try? self?.store.reply(id, role: .human, content: text)) != nil else { return false }
                self?.openThread(id, number: number, near: frame)
                return true
            },
            onResolve: { [weak self] in
                _ = try? self?.store.setStatus(id, .resolved, by: "human")
                self?.closeThread()
            },
            onDelete: { [weak self] in
                try? self?.store.delete(id)
                self?.closeThread()
            },
            onClose: { [weak self] in self?.closeThread() })
        let panel = FloatingPanel(content: view, size: CGSize(width: 340, height: 200))
        NSApp.activate()
        let topLeftAnchor = CGRect(x: frame.minX, y: Geometry.primaryHeight - frame.maxY, width: frame.width, height: frame.height)
        panel.show(near: topLeftAnchor)
        threadPanel = panel
    }

    func closeThread() {
        threadPanel?.close()
        threadPanel = nil
        refresh()
    }

    static func windows(of app: NSRunningApplication?) -> [(String?, CGRect)] {
        guard let app else { return [] }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.2)
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &v) == .success, let wins = v as? [AXUIElement] else { return [] }
        return wins.compactMap { w in
            var t: AnyObject?
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            return Inspector.frame(of: w).map { ((t as? String), $0) }
        }
    }
}
