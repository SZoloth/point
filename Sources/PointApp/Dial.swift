import AppKit
import PointCore
import SwiftUI

/// Runs Point's Dial script in one Chrome tab through Apple Events. The browser must allow it
/// (View › Developer › Allow JavaScript from Apple Events). A bridge is bound to the window and tab that were
/// in front when Dial started, so switching tabs never sends a change or a reset to another page, and to a
/// random token naming the script in that page, so the page can't hand Point a lookalike of its own.
final class ChromeBridge: @unchecked Sendable {
    static let browsers = ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.google.chrome.for.testing"]

    enum Failure: Error, CustomStringConvertible {
        case scriptsOff(String)
        case failed(String)

        var description: String {
            switch self {
            case .scriptsOff(let app): "Turn on View › Developer › Allow JavaScript from Apple Events in \(app), then try again."
            case .failed(let m): m
            }
        }
    }

    let bundleID: String
    let appName: String
    /// Chrome reports tab ids as text, and compares them as text.
    let tab: String
    let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let queue = DispatchQueue(label: "point.dial.chrome")

    private init(bundleID: String, appName: String, tab: String) {
        self.bundleID = bundleID
        self.appName = appName
        self.tab = tab
    }

    /// Binds to the front window's active tab.
    static func start(bundleID: String, appName: String, done: @escaping @MainActor (Result<ChromeBridge, Failure>) -> Void) {
        let source = "tell application id \"\(bundleID)\" to return (id of active tab of front window) as text"
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = execute(source, app: appName).flatMap { text -> Result<ChromeBridge, Failure> in
                let id = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, id.allSatisfy(\.isNumber) else { return .failure(.failed("Chrome has no window open.")) }
                return .success(ChromeBridge(bundleID: bundleID, appName: appName, tab: id))
            }
            Task { @MainActor in done(outcome) }
        }
    }

    /// AppleScript that finds the bound tab in whichever window holds it now (tabs can be dragged between windows)
    /// and does `action` to it, called `t`.
    private func onTab(_ action: String) -> String {
        """
        tell application id "\(bundleID)"
          repeat with w in windows
            if (id of tabs of w) contains "\(tab)" then
              set t to tab id "\(tab)" of w
              return \(action)
            end if
          end repeat
          error "Dial's tab is closed."
        end tell
        """
    }

    /// Runs `js` (an expression whose value is a string) in the bound tab and calls back on the main thread.
    func run(_ js: String, done: @escaping @MainActor (Result<String, Failure>) -> Void) {
        let source = onTab("execute t javascript \"\(Self.escaped(js))\"")
        let app = appName
        queue.async {
            let outcome = Self.execute(source, app: app)
            Task { @MainActor in done(outcome) }
        }
    }

    /// The tab's address as Chrome reports it, which the page itself can't fake.
    func address(done: @escaping @MainActor (Result<String, Failure>) -> Void) {
        let source = onTab("URL of t")
        let app = appName
        queue.async {
            let outcome = Self.execute(source, app: app)
            Task { @MainActor in done(outcome) }
        }
    }

    /// Calls `method` on this session's Dial object with JSON-literal arguments; the result is JSON. If the page
    /// navigated or reloaded, the object is gone and the result is `{"gone":true}`.
    func call(_ method: String, _ args: [String] = [], done: @escaping @MainActor (Result<String, Failure>) -> Void) {
        let name = Self.literal("__pointDial_" + token)
        run("(() => { const d = window[\(name)]; if (!d) return JSON.stringify({gone: true}); return JSON.stringify(d.\(method)(\(args.joined(separator: ", ")))); })()", done: done)
    }

    private static func execute(_ source: String, app: String) -> Result<String, Failure> {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        guard let error else { return .success(result?.stringValue ?? "") }
        let message = error[NSAppleScript.errorMessage] as? String ?? "\(error)"
        return .failure(message.localizedCaseInsensitiveContains("javascript") && message.localizedCaseInsensitiveContains("apple events")
                        ? .scriptsOff(app) : .failed(message))
    }

    /// A Swift string as an AppleScript string literal's contents.
    static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// A value as a JavaScript literal.
    static func literal(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    static func isGone(_ json: String) -> Bool { json.contains("\"gone\":true") }
}

/// The sliders' state. Values go to the page as they change: the newest value for each property waits while
/// one call is in flight, so a fast drag never queues up stale steps.
@MainActor @Observable
final class DialModel {
    var element = ""
    var rules: [DialPick.Rule] = []
    var values: [String: Double] = [:]
    var edited = 0
    /// Set while saving: the sliders stop, so the file gets exactly what the page shows.
    var saving = false

    @ObservationIgnored var bridge: ChromeBridge?
    @ObservationIgnored var onParent: () -> Void = {}
    @ObservationIgnored var onSave: () -> Void = {}
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onGone: () -> Void = {}
    @ObservationIgnored private var drained: ((Bool) -> Void)?
    /// What you changed, recorded here from the sliders, so Save never takes the list of edits from the page.
    @ObservationIgnored private(set) var edits: [String: DialChange] = [:]
    /// Properties whose newest value the page hasn't confirmed.
    @ObservationIgnored private var unconfirmed: Set<String> = []
    @ObservationIgnored private var pending: [String: (rule: String, prop: String, value: String)] = [:]
    @ObservationIgnored private var inFlight = false

    static func key(_ rule: String, _ prop: String) -> String { "\(rule)|\(prop)" }

    func load(_ pick: DialPick) {
        element = pick.element ?? ""
        rules = pick.rules ?? []
        values = [:]
        for r in rules { for p in r.props { values[Self.key(r.id, p.name)] = p.number } }
    }

    func value(_ rule: DialPick.Rule, _ prop: DialPick.Prop) -> Double { values[Self.key(rule.id, prop.name)] ?? prop.number }

    func set(_ rule: DialPick.Rule, _ prop: DialPick.Prop, _ v: Double) {
        guard !saving else { return }
        let rounded = (v / Self.step(prop)).rounded() * Self.step(prop)
        let k = Self.key(rule.id, prop.name)
        guard values[k] != rounded else { return }
        values[k] = rounded
        edited += 1
        let text = Self.format(rounded, unit: prop.unit)
        let from = edits[k]?.from ?? prop.value
        edits[k] = DialWriter.same(text, from) ? nil : DialChange(selector: rule.selector, source: rule.source, prop: prop.name, from: from, to: text)
        pending[k] = (rule.id, prop.name, text)
        unconfirmed.insert(k)
        flush()
    }

    private func flush() {
        guard !inFlight, let bridge else { return }
        guard let next = pending.first else {
            // Nothing left to send: whoever waits for the page to catch up goes now, told whether it all landed.
            let then = drained
            drained = nil
            then?(unconfirmed.isEmpty)
            return
        }
        pending[next.key] = nil
        inFlight = true
        let c = next.value
        bridge.call("set", [ChromeBridge.literal(c.rule), ChromeBridge.literal(c.prop), ChromeBridge.literal(c.value)]) { [weak self] result in
            guard let self else { return }
            inFlight = false
            switch result {
            case .success(let json) where ChromeBridge.isGone(json):
                return onGone()
            case .success(let json) where json.contains("\"ok\":true"):
                // Confirmed, unless a newer value for the same property is already waiting.
                if pending[next.key] == nil { unconfirmed.remove(next.key) }
                flush()
            default:
                // Keep the value to resend with the next move; a save waiting on it stops here.
                if pending[next.key] == nil { pending[next.key] = c }
                if let then = drained {
                    drained = nil
                    then(false)
                }
            }
        }
    }

    /// Stops the sliders and runs `then` once every value has reached the page; `false` if one didn't.
    func drain(then: @escaping (Bool) -> Void) {
        saving = true
        drained = then
        flush()
    }

    /// What a drag can reach: from 0 to a few times the current value, with room for small values to grow.
    static func range(_ p: DialPick.Prop) -> ClosedRange<Double> {
        switch (p.name, p.unit) {
        case ("opacity", "%"): return 0...100
        case ("opacity", _): return 0...1
        case ("font-weight", _): return 100...900
        case ("line-height", ""): return 0.8...3
        case (_, "%"): return 0...max(100, p.number * 2)
        case (_, "rem"), (_, "em"): return min(0, p.number)...max(4, p.number * 3)
        default: return min(0, p.number)...max(64, (p.number * 3).rounded())
        }
    }

    static func step(_ p: DialPick.Prop) -> Double {
        switch (p.name, p.unit) {
        case ("opacity", "%"): 1
        case ("opacity", _): 0.01
        case ("font-weight", _): 100
        case ("line-height", ""), (_, "rem"), (_, "em"): 0.05
        default: 1
        }
    }

    static func format(_ v: Double, unit: String) -> String {
        let n = v.rounded() == v ? String(Int(v)) : String(format: "%.2f", v).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
        return n + unit
    }
}

/// Sliders for the numbers in the CSS rules behind what you pointed at. Changes show in the page as you drag;
/// Save writes them to your files, Esc puts the page back.
struct DialPanel: View {
    @Bindable var model: DialModel

    var body: some View {
        Surface {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(model.element).font(Theme.mono).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button { model.onParent() } label: {
                        Label("Parent", systemImage: "arrow.up.left").font(Theme.caption)
                    }
                    .buttonStyle(PressableStyle())
                    .help("Dial the element around this one")
                }
                if model.rules.isEmpty {
                    Text("No CSS rule here sets a number Dial can change.")
                        .font(Theme.body).foregroundStyle(.secondary)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(model.rules) { rule in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(rule.selector).font(Theme.mono).lineLimit(1)
                                    // The file a rule lives in, when it is one; a rule from elsewhere just has no name here.
                                    if let file = DialWriter.path(for: rule.source).map({ URL(fileURLWithPath: $0).lastPathComponent }) {
                                        Text(file).font(Theme.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                ForEach(rule.props, id: \.self) { prop in
                                    DialRow(model: model, rule: rule, prop: prop)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    KeyHint(key: "esc", label: "Revert")
                    Spacer()
                    PillButton(title: model.saving ? "Saving…" : "Save", prominent: true) { model.onSave() }
                        .disabled(model.edited == 0 || model.saving)
                        .keyboardShortcut(.return, modifiers: [])
                }
            }
        }
        .frame(width: PullLayout.cardWidth)
        .onExitCommand { model.onClose() }
    }
}

private struct DialRow: View {
    let model: DialModel
    let rule: DialPick.Rule
    let prop: DialPick.Prop

    var body: some View {
        let v = model.value(rule, prop)
        HStack(spacing: 8) {
            Text(prop.name).font(Theme.caption).foregroundStyle(.secondary).frame(width: 92, alignment: .leading)
            Slider(value: Binding(get: { v }, set: { model.set(rule, prop, $0) }), in: DialModel.range(prop))
                .controlSize(.small)
                .disabled(model.saving)
            Text(DialModel.format(v, unit: prop.unit))
                .font(Theme.mono).monospacedDigit()
                // Bright once it differs from where it started, compared as formatted so rounding ("0.875rem" shown
                // as "0.88rem") doesn't count as a change.
                .foregroundStyle(DialModel.format(v, unit: prop.unit) == DialModel.format(prop.number, unit: prop.unit) ? .secondary : .primary)
                .frame(width: 58, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(prop.name)
    }
}
