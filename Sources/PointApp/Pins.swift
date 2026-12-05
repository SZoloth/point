import AppKit
import SwiftUI
import PointCapture
import PointCore

/// Which note's thread is open, so its pin can hide the hover label the thread already shows.
@MainActor @Observable
final class PinState {
    static let shared = PinState()
    var openThread: String?
}

extension Annotation {
    /// The agent wrote last on a note that's still open: it's waiting for the person, not working.
    var needsReply: Bool {
        status?.isClosed != true && thread?.last?.role == .agent
    }
}

/// A numbered marker at the spot you clicked. Hover shows the note; click opens its thread.
/// The panel is wider and taller than the dot so the hover label fits above it, clear of the
/// controls beside the pin; its transparent part lets clicks through.
final class PinPanel: NSPanel {
    static let width: CGFloat = 300
    static let height: CGFloat = Theme.pinSize * 2 + 6
    var onClick: (() -> Void)?

    init(number: Int, annotation: Annotation) {
        super.init(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: Self.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = NSHostingView(rootView: PinDot(number: number, annotation: annotation, onClick: { [weak self] in self?.onClick?() }))
        host.frame = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        contentView = host
    }

    /// Centres the dot, which sits at the panel's bottom-left, on `point` (top-left global coordinates).
    func place(at point: CGPoint) {
        let origin = NSPoint(x: point.x - Theme.pinSize / 2, y: Geometry.primaryHeight - point.y - Theme.pinSize / 2)
        if frame.origin != origin { setFrameOrigin(origin) }
    }
}

struct PinDot: View {
    let number: Int
    let annotation: Annotation
    let onClick: () -> Void
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var acknowledged: Bool { annotation.status == .acknowledged }
    private var showLabel: Bool { hovering && PinState.shared.openThread != annotation.id }

    private var label: String {
        if annotation.needsReply, let question = annotation.thread?.last?.content { return "Agent asks: \(question)" }
        return acknowledged ? "Agent is on it · \(annotation.comment)" : annotation.comment
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showLabel {
                Text(label)
                    .font(Theme.caption)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: Theme.pinSize)
                    .background(.black.opacity(0.85), in: .capsule)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            Button(action: onClick) {
                Text("\(number)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                    .foregroundStyle(.white)
                    .frame(width: Theme.pinSize, height: Theme.pinSize)
                    .background(acknowledged && !annotation.needsReply ? Theme.acknowledged : Color.accentColor, in: .circle)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                    .overlay(alignment: .topTrailing) {
                        if annotation.needsReply {
                            Circle().fill(.red).frame(width: 8, height: 8)
                                .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                                .offset(x: 3, y: -3)
                        }
                    }
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .scaleEffect(shown ? (hovering ? 1.12 : 1) : 0.4)
                    .opacity(shown ? 1 : 0)
            }
            .buttonStyle(.plain)
            .onHover { h in withAnimation(Theme.quick) { hovering = h } }
        }
        .frame(width: PinPanel.width, height: PinPanel.height, alignment: .bottomLeading)
        .animation(Theme.quick, value: showLabel)
        .onAppear { withAnimation(reduceMotion ? nil : Theme.spring) { shown = true } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Note \(number): \(label)")
        .accessibilityAddTraits(.isButton)
    }
}

/// The note shown in an open thread panel. The pin board updates it when the agent replies or resolves.
@MainActor @Observable
final class ThreadModel {
    var annotation: Annotation
    init(_ a: Annotation) { annotation = a }
}

struct ThreadView: View {
    var model: ThreadModel
    let number: Int
    private var annotation: Annotation { model.annotation }
    /// Returns false when the reply could not be saved, so the text stays in the field.
    var onReply: (String) -> Bool
    var onResolve: () -> Void
    var onReopen: () -> Void
    var onDelete: () -> Void
    var onClose: () -> Void

    @State private var reply = ""
    @State private var confirmDelete = false
    @FocusState private var focused: Bool

    var body: some View {
        Surface {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Group {
                        if isClosed {
                            Image(systemName: annotation.status == .resolved ? "checkmark" : "minus").font(.system(size: 8, weight: .heavy))
                        } else {
                            Text("\(number)").font(.system(size: 10, weight: .bold, design: .rounded))
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(badgeColor, in: .circle)
                    .contentTransition(.symbolEffect(.replace))
                    Text(statusText).font(Theme.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                            .frame(width: 18, height: 18).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close")
                }
                Text(annotation.comment).font(Theme.body).textSelection(.enabled)
                if let thread = annotation.thread, !thread.isEmpty {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(thread) { m in
                                let mine = m.role == .human
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(mine ? "You" : "Agent").font(Theme.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    Text(m.content).font(Theme.body).textSelection(.enabled)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(mine ? Color.accentColor.opacity(0.18) : .white.opacity(0.06), in: .rect(cornerRadius: Theme.innerRadius))
                                .padding(.leading, mine ? 24 : 0)
                                .padding(.trailing, mine ? 0 : 24)
                                .id(m.id)
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 260)
                    .fixedSize(horizontal: false, vertical: true)
                    .defaultScrollAnchor(.bottom)
                }
                TextField("Reply", text: $reply, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .lineLimit(1...4)
                    .focused($focused)
                    .padding(8)
                    .background(.white.opacity(0.06), in: .rect(cornerRadius: Theme.innerRadius))
                    .overlay(RoundedRectangle(cornerRadius: Theme.innerRadius).strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 1))
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        send()
                        return .handled
                    }
                HStack(spacing: 6) {
                    PillButton(title: confirmDelete ? "Delete note?" : "Delete", destructive: true) {
                        if confirmDelete { onDelete() } else { withAnimation(Theme.quick) { confirmDelete = true } }
                    }
                    Spacer()
                    if isClosed {
                        PillButton(title: "Reopen", action: onReopen)
                    } else {
                        PillButton(title: "Resolve", prominent: true, action: onResolve)
                    }
                }
            }
        }
        .frame(width: 300)
    }

    private var isClosed: Bool { annotation.status?.isClosed == true }

    private var badgeColor: Color {
        if annotation.needsReply { return .accentColor }
        return switch annotation.status ?? .pending {
        case .pending: .accentColor
        case .acknowledged: Theme.acknowledged
        case .resolved: .green
        case .dismissed: .gray
        }
    }

    private var statusText: String {
        if annotation.needsReply { return "The agent is waiting for your reply" }
        return switch annotation.status ?? .pending {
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
    private var thread: ThreadModel?
    let store: Store
    var showAll = false
    /// The toolbar's eye button hides every pin until it's pressed again.
    var hidden = false
    private var lastOtherApp: pid_t?

    init(store: Store) { self.store = store }

    func refresh() {
        if let thread, let latest = try? store.annotation(thread.annotation.id), latest != thread.annotation {
            thread.annotation = latest
        }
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
            guard let n = a.native else { continue }
            let app = n.bundleId.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
                ?? n.pid.flatMap { NSRunningApplication(processIdentifier: $0) }
            let visible = !hidden && app != nil && (showAll || app?.processIdentifier == frontmost || app?.processIdentifier == getpid())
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
            // AFS stores the click as x = % of the window's width at capture and y = points from its top.
            let clicked = CGPoint(x: win.minX + a.x / 100 * (n.windowFrame?.width ?? win.width), y: win.minY + a.y)
            guard win.contains(clicked) else {
                pins[a.id]?.orderOut(nil)
                continue
            }
            let style = "\(i + 1)-\((a.status ?? .pending).rawValue)-\(a.thread?.count ?? 0)"
            if pinStyle[a.id] != style, let stale = pins[a.id] {
                stale.orderOut(nil)
                pins[a.id] = nil
            }
            pinStyle[a.id] = style
            let pin = pins[a.id] ?? makePin(a, number: i + 1)
            pin.place(at: clicked)
            if !pin.isVisible { pin.orderFrontRegardless() }
        }
    }

    func hideAll() { pins.values.forEach { $0.orderOut(nil) } }

    private func makePin(_ a: Annotation, number: Int) -> PinPanel {
        let pin = PinPanel(number: number, annotation: a)
        pin.onClick = { [weak self, weak pin] in
            guard let pin else { return }
            self?.openThread(a.id, number: number, at: CGPoint(x: pin.frame.minX + Theme.pinSize / 2, y: Geometry.primaryHeight - pin.frame.minY - Theme.pinSize / 2))
        }
        pins[a.id] = pin
        return pin
    }

    /// `point` is the pin's centre in top-left global coordinates.
    func openThread(_ id: String, number: Int, at point: CGPoint) {
        guard let a = try? store.annotation(id) else { return }
        threadPanel?.close()
        let model = ThreadModel(a)
        thread = model
        PinState.shared.openThread = id
        let view = ThreadView(
            model: model, number: number,
            onReply: { [weak self] text in
                guard let updated = try? self?.store.reply(id, role: .human, content: text) else { return false }
                model.annotation = updated
                return true
            },
            onResolve: { [weak self] in
                guard let self, let updated = try? store.setStatus(id, .resolved, by: "human") else { return }
                model.annotation = updated
                refresh()
            },
            onReopen: { [weak self] in
                // The note gives a reason, which also wakes an agent waiting in point_watch_annotations.
                guard let self, let updated = try? store.setStatus(id, .pending, by: "human", note: "Reopened: this isn't fixed yet") else { return }
                model.annotation = updated
                refresh()
            },
            onDelete: { [weak self] in
                try? self?.store.delete(id)
                self?.closeThread()
            },
            onClose: { [weak self] in self?.closeThread() })
        let panel = FloatingPanel(content: view, size: CGSize(width: 300, height: 200))
        NSApp.activate()
        panel.show(at: point)
        threadPanel = panel
    }

    func closeThread() {
        threadPanel?.close()
        threadPanel = nil
        thread = nil
        PinState.shared.openThread = nil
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
