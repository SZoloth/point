import Foundation
import Testing
@testable import PointCore

/// A transport that answers from a script and records every request.
private final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(Int?, String?)]
    private var _requests: [URLRequest] = []
    init(_ answers: [(Int?, String?)]) { self.answers = answers }

    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return _requests }

    /// Waits until `count` requests have arrived, up to a second.
    func wait(for count: Int) {
        for _ in 0..<200 where requests.count < count { Thread.sleep(forTimeInterval: 0.005) }
    }

    func events() throws -> [String?] {
        try requests.map { try json(#require($0.httpBody))["event"] as? String }
    }

    var transport: WebhookSender.Transport {
        { [self] request, done in
            lock.lock()
            _requests.append(request)
            let (status, retryAfter) = answers.isEmpty ? (200, nil) : answers.removeFirst()
            lock.unlock()
            done(status, retryAfter, status == nil ? URLError(.timedOut) : nil)
        }
    }
}

private func note(_ comment: String = "Button is cut off") -> Annotation {
    var a = Annotation(comment: comment, elementPath: "window > button", x: 1, y: 2, element: "Save")
    a.url = "https://example.com/page"
    return a
}

private func json(_ d: Data) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: d) as? [String: Any])
}

private func sender(_ script: Script, delays: Delays? = nil) -> WebhookSender {
    let s = WebhookSender(transport: script.transport, schedule: { delay, work in delays?.add(delay); work() })
    s.url = URL(string: "https://hooks.example.com/point")
    return s
}

private final class Delays: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var values: [TimeInterval] = []
    func add(_ v: TimeInterval) { lock.lock(); values.append(v); lock.unlock() }
}

@Suite struct WebhookBodyTests {
    @Test func addMatchesAgentationsShape() throws {
        let now = Date(timeIntervalSince1970: 1_706_234_567.89)
        let o = try json(Webhook.body(.add, url: "https://example.com/page", annotation: note(), now: now))
        #expect(o["event"] as? String == "annotation.add")
        #expect(o["timestamp"] as? Int == 1_706_234_567_890)
        #expect(o["url"] as? String == "https://example.com/page")
        let a = try #require(o["annotation"] as? [String: Any])
        #expect(a["comment"] as? String == "Button is cut off")
        #expect(a["elementPath"] as? String == "window > button")
    }

    @Test func storeEventsMapToWebhookNames() throws {
        let store = try Store(path: ":memory:")
        let script = Script([])
        let s = sender(script)
        s.autoSend = true
        s.attach(to: store)
        let session = try store.createSession(url: "https://example.com/page")
        let a = try store.add(note(), to: session.id)
        _ = try store.update(a.id) { $0.comment = "Edited" }
        try store.delete(a.id)
        script.wait(for: 3)
        #expect(try script.events() == ["annotation.add", "annotation.update", "annotation.delete"])
        // The delete carries the note as it was, like add and update.
        let deleted = try json(#require(script.requests.last?.httpBody))
        let gone = try #require(deleted["annotation"] as? [String: Any])
        #expect(gone["comment"] as? String == "Edited")
        #expect(deleted["url"] as? String == "https://example.com/page")
    }

    @Test func repliesNeverLeaveTheMac() throws {
        let store = try Store(path: ":memory:")
        let script = Script([])
        let s = sender(script)
        s.autoSend = true
        s.attach(to: store)
        let session = try store.createSession(url: "https://example.com/page")
        let a = try store.add(note(), to: session.id)
        _ = try store.reply(a.id, role: .agent, content: "Private reply about payroll")
        _ = try store.setStatus(a.id, .resolved)
        script.wait(for: 2)
        #expect(try script.events() == ["annotation.add", "annotation.update"])
        for r in script.requests {
            #expect(!String(decoding: r.httpBody ?? Data(), as: UTF8.self).contains("payroll"))
        }
        let submit = String(decoding: Webhook.body(.submit, url: nil, annotations: [try store.annotation(a.id)]), as: UTF8.self)
        #expect(!submit.contains("payroll"))
    }

    @Test func nothingIsSentWithAutoSendOff() throws {
        let store = try Store(path: ":memory:")
        let script = Script([])
        let s = sender(script)
        s.attach(to: store)
        let session = try store.createSession(url: "https://example.com/page")
        _ = try store.add(note(), to: session.id)
        Thread.sleep(forTimeInterval: 0.1)
        #expect(script.requests.isEmpty)
    }

    @Test func submitCarriesTheMarkdownAndEveryNote() throws {
        let o = try json(Webhook.body(.submit, url: nil, annotations: [note(), note("Second")], output: "# Notes"))
        #expect(o["event"] as? String == "submit")
        #expect(o["output"] as? String == "# Notes")
        #expect((o["annotations"] as? [Any])?.count == 2)
        #expect(o["url"] as? String == "https://example.com/page")
    }

    @Test func onlyWebAddressesAreAccepted() {
        #expect(Webhook.url(" https://hooks.slack.com/x ") != nil)
        #expect(Webhook.url("http://localhost:3000/hook") != nil)
        #expect(Webhook.url("file:///etc/passwd") == nil)
        #expect(Webhook.url("hooks.slack.com/x") == nil)
        #expect(Webhook.url("") == nil)
    }
}

@Suite struct WebhookDeliveryTests {
    @Test func aRetriedEventStillArrivesBeforeTheNextOne() throws {
        // The add fails once; the delete queued behind it must wait for the retry.
        let script = Script([(503, nil), (200, nil), (200, nil)])
        let s = sender(script)
        s.send(Webhook.body(.add, url: nil, annotation: note()))
        s.send(Webhook.body(.delete, url: nil, deletedID: "n1"))
        script.wait(for: 3)
        #expect(try script.events() == ["annotation.add", "annotation.add", "annotation.delete"])
    }

    @Test func changingTheURLDropsWhatIsStillQueued() {
        let script = Script([(503, nil)])
        let held = Held()
        let s = WebhookSender(transport: script.transport, schedule: { _, work in held.keep(work) })
        s.url = URL(string: "https://old.example.com/hook")
        let outcome = OutcomeBox()
        s.send(Data("{}".utf8)) { outcome.set($0) }
        s.url = URL(string: "https://new.example.com/hook")
        held.run()
        #expect(script.requests.count == 1)
        #expect(outcome.value == .failed("The webhook URL changed before this was sent."))
    }

    @Test func serverErrorsAreRetriedWithTheSameDeliveryID() throws {
        let script = Script([(503, nil), (nil, nil), (200, nil)])
        let result = Delays()
        let outcome = OutcomeBox()
        sender(script, delays: result).send(Data("{}".utf8)) { outcome.set($0) }
        #expect(outcome.value == .delivered(status: 200))
        #expect(script.requests.count == 3)
        let ids = Set(script.requests.map { $0.value(forHTTPHeaderField: "X-Agentation-Delivery-Id") })
        #expect(ids.count == 1)
        #expect(script.requests.first?.value(forHTTPHeaderField: "X-Point-Delivery-Id") == ids.first!)
        #expect(result.values.count == 2)
    }

    @Test func aClientErrorIsNotRetried() {
        let script = Script([(400, nil)])
        let outcome = OutcomeBox()
        sender(script).send(Data("{}".utf8)) { outcome.set($0) }
        #expect(outcome.value == .rejected(status: 400))
        #expect(script.requests.count == 1)
    }

    @Test func retriesStopAtTheLimit() {
        let script = Script([(500, nil), (500, nil), (500, nil), (500, nil), (500, nil)])
        let outcome = OutcomeBox()
        sender(script).send(Data("{}".utf8)) { outcome.set($0) }
        #expect(outcome.value == .rejected(status: 500))
        #expect(script.requests.count == 4)
    }

    @Test func backoffDoublesAndHonoursRetryAfterUpToTheCap() {
        let p = WebhookSender.Policy()
        #expect(WebhookSender.delay(attempt: 0, retryAfter: nil, policy: p, jitter: 1) == 1)
        #expect(WebhookSender.delay(attempt: 2, retryAfter: nil, policy: p, jitter: 1) == 4)
        #expect(WebhookSender.delay(attempt: 9, retryAfter: nil, policy: p, jitter: 1) == 30)
        #expect(WebhookSender.delay(attempt: 0, retryAfter: "7", policy: p, jitter: 0.5) == 7)
        #expect(WebhookSender.delay(attempt: 0, retryAfter: "600", policy: p, jitter: 1) == 30)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(WebhookSender.delay(attempt: 0, retryAfter: "Tue, 14 Nov 2023 22:13:32 GMT", policy: p, jitter: 1, now: now) == 12)
    }

    @Test func withoutAURLNothingIsSent() {
        let script = Script([])
        let s = WebhookSender(transport: script.transport)
        let outcome = OutcomeBox()
        s.send(Data("{}".utf8)) { outcome.set($0) }
        #expect(script.requests.isEmpty)
        #expect(outcome.value == .failed("No webhook URL is set."))
    }
}

private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: WebhookSender.Outcome?
    func set(_ v: WebhookSender.Outcome) { lock.lock(); _value = v; lock.unlock() }
    var value: WebhookSender.Outcome? { lock.lock(); defer { lock.unlock() }; return _value }
}

private final class Held: @unchecked Sendable {
    private let lock = NSLock()
    private var work: [@Sendable () -> Void] = []
    func keep(_ w: @escaping @Sendable () -> Void) { lock.lock(); work.append(w); lock.unlock() }
    func run() { lock.lock(); let w = work; work = []; lock.unlock(); w.forEach { $0() } }
}

@Suite struct DismissIfUnchangedTests {
    @Test func aNoteEditedAfterSendingStaysOpen() throws {
        let store = try Store(path: ":memory:")
        let session = try store.createSession(url: "https://example.com/page")
        let sent = try store.add(note(), to: session.id)
        _ = try store.update(sent.id) { $0.comment = "Edited while sending" }
        #expect(try store.dismiss([sent.id], unchanged: [sent.id: sent]).isEmpty)
        #expect(try store.annotation(sent.id).status?.isClosed == false)
        let current = try store.annotation(sent.id)
        #expect(try store.dismiss([sent.id], unchanged: [sent.id: current]).count == 1)
        #expect(try store.annotation(sent.id).status == .dismissed)
    }
}

@Suite struct WebhookClearTests {
    @Test func clearIsOneEventInOrderWithTheRest() throws {
        let store = try Store(path: ":memory:")
        let script = Script([])
        let s = sender(script)
        s.autoSend = true
        s.attach(to: store)
        let session = try store.createSession(url: "https://example.com/page")
        let a = try store.add(note(), to: session.id)
        let b = try store.add(note("Second"), to: session.id)
        _ = try store.setStatus(b.id, .resolved)
        let cleared = try store.dismiss([a.id, b.id], announce: true)
        // The resolved note isn't cleared; an agent reopening the cleared one afterwards arrives last.
        _ = try store.setStatus(a.id, .pending)
        script.wait(for: 5)
        #expect(cleared.map(\.id) == [a.id])
        #expect(try script.events() == ["annotation.add", "annotation.add", "annotation.update", "annotations.clear", "annotation.update"])
        let clear = try json(#require(script.requests[3].httpBody))
        #expect((clear["annotations"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == [a.id])
    }

    @Test func aClearThatIsNotAnnouncedSendsUpdates() throws {
        let store = try Store(path: ":memory:")
        let script = Script([])
        let s = sender(script)
        s.autoSend = true
        s.attach(to: store)
        let session = try store.createSession(url: "https://example.com/page")
        let a = try store.add(note(), to: session.id)
        try store.dismiss([a.id])
        script.wait(for: 2)
        #expect(try script.events() == ["annotation.add", "annotation.update"])
    }
}
