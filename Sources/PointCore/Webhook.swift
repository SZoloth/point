import Foundation

/// Agentation-compatible webhooks: the same event names and JSON body, so a receiver written for
/// Agentation works with Point. `annotation.add`, `.update` and `.delete` follow the store's events;
/// `annotations.clear` and `submit` come from the person clearing or sending notes.
public enum Webhook {
    public enum Name: String, Sendable {
        case add = "annotation.add"
        case update = "annotation.update"
        case delete = "annotation.delete"
        case clear = "annotations.clear"
        case submit
    }

    /// An http or https address with a host; anything else isn't a webhook.
    public static func url(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = u.host, !host.isEmpty else { return nil }
        return u
    }

    /// The webhook event a store event becomes, or nil for events webhooks don't carry (sessions, replies).
    public static func name(for e: Event) -> Name? {
        switch e.type {
        case .annotationCreated: .add
        case .annotationUpdated: .update
        case .annotationDeleted: .delete
        default: nil
        }
    }

    /// The body for a store event, or nil when webhooks don't carry it.
    public static func body(for e: Event, now: Date = Date()) -> Data? {
        switch e.clear {
        case .last(let cleared): return body(.clear, url: nil, annotations: cleared, now: now)
        case .member: return nil
        case nil: break
        }
        guard let name = name(for: e) else { return nil }
        switch e.payload {
        case .annotation(let a): return body(name, url: a.url, annotation: a, now: now)
        // The store hands this process the whole deleted note, so the delete carries it like add and update do.
        case .deleted(let d):
            if let gone = e.removed { return body(name, url: gone.url, annotation: gone, now: now) }
            return body(name, url: nil, deletedID: d.id, now: now)
        default: return nil
        }
    }

    /// `{"event", "timestamp" (ms), "url", "annotation" | "annotations", "output"}`, as Agentation sends it.
    public static func body(_ name: Name, url: String?, annotation: Annotation? = nil, deletedID: String? = nil,
                            annotations: [Annotation]? = nil, output: String? = nil, now: Date = Date()) -> Data {
        var o: [String: Any] = ["event": name.rawValue, "timestamp": Int((now.timeIntervalSince1970 * 1000).rounded())]
        o["url"] = url ?? annotations?.lazy.compactMap(\.url).first ?? NSNull()
        if let annotation { o["annotation"] = object(annotation) }
        if let deletedID { o["annotation"] = ["id": deletedID] }
        if let annotations { o["annotations"] = annotations.map(object) }
        if let output { o["output"] = output }
        return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// A note as webhooks carry it: everything but its thread. Replies stay on the Mac.
    private static func object(_ a: Annotation) -> Any {
        var a = a
        a.thread = nil
        return (try? JSONSerialization.jsonObject(with: JSON.encoder.encode(a))) ?? [String: Any]()
    }
}

/// Delivers webhook bodies one at a time, in the order they were given, so an add can never arrive after
/// its delete. Network errors, timeouts, 429 and 5xx are retried with jittered exponential backoff
/// (honouring `Retry-After`) before the next body goes. Every attempt of one delivery carries the same
/// delivery id. Changing the URL drops whatever is still waiting. The queue lives in memory.
public final class WebhookSender: @unchecked Sendable {
    public struct Policy: Sendable {
        public var maxRetries = 3
        public var baseDelay: TimeInterval = 1
        public var maxDelay: TimeInterval = 30
        public var timeout: TimeInterval = 10
        public init() {}
    }

    public enum Outcome: Sendable, Equatable {
        case delivered(status: Int)
        case rejected(status: Int)
        case failed(String)

        public var succeeded: Bool { if case .delivered = self { true } else { false } }
    }

    /// Sends one request and reports its status code and `Retry-After` header, or an error.
    public typealias Transport = @Sendable (URLRequest, @escaping @Sendable (Int?, String?, Error?) -> Void) -> Void
    /// Runs a closure after a delay.
    public typealias Scheduler = @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void

    private struct Job {
        let body: Data
        let url: URL
        let delivery: String
        let generation: Int
        let done: (@Sendable (Outcome) -> Void)?
    }

    private let lock = NSLock()
    private var _url: URL?
    private var _autoSend = false
    /// Bumped when the URL changes; a job from an older generation is dropped instead of sent.
    private var generation = 0
    private var queue: [Job] = []
    private var busy = false
    private var subscription: UUID?
    private let policy: Policy
    private let transport: Transport
    private let schedule: Scheduler
    private let log: @Sendable (String) -> Void

    public init(policy: Policy = Policy(), transport: Transport? = nil, schedule: Scheduler? = nil,
                log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.policy = policy
        self.transport = transport ?? Self.urlSession
        self.schedule = schedule ?? { delay, work in
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: work)
        }
        self.log = log
    }

    /// Where bodies go; nil turns webhooks off. Changing it drops deliveries still waiting or retrying.
    public var url: URL? {
        get { lock.lock(); defer { lock.unlock() }; return _url }
        set {
            lock.lock()
            if newValue != _url {
                _url = newValue
                generation += 1
            }
            lock.unlock()
        }
    }

    /// Whether every note change is sent as it happens. When off, only explicit sends go out.
    public var autoSend: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _autoSend }
        set { lock.lock(); _autoSend = newValue; lock.unlock() }
    }

    /// Sends the store's note events while auto-send is on.
    public func attach(to store: Store) {
        subscription = store.subscribe { [weak self] e in
            guard let self, autoSend, url != nil, let body = Webhook.body(for: e) else { return }
            send(body)
        }
    }

    /// Queues `body` for the current URL. `done` runs once, with the final outcome, on a background queue.
    public func send(_ body: Data, done: (@Sendable (Outcome) -> Void)? = nil) {
        lock.lock()
        guard let url = _url else {
            lock.unlock()
            done?(.failed("No webhook URL is set."))
            return
        }
        queue.append(Job(body: body, url: url, delivery: UUID().uuidString.lowercased(), generation: generation, done: done))
        let start = !busy
        busy = true
        lock.unlock()
        if start { next() }
    }

    /// Starts the oldest job still meant for the current URL, or goes idle.
    private func next() {
        lock.lock()
        while let job = queue.first, job.generation != generation {
            queue.removeFirst()
            lock.unlock()
            job.done?(.failed("The webhook URL changed before this was sent."))
            lock.lock()
        }
        guard let job = queue.first else {
            busy = false
            lock.unlock()
            return
        }
        lock.unlock()
        attempt(0, job)
    }

    private func finish(_ job: Job, _ outcome: Outcome) {
        lock.lock()
        if !queue.isEmpty { queue.removeFirst() }
        lock.unlock()
        job.done?(outcome)
        next()
    }

    private func current(_ job: Job) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return job.generation == generation
    }

    private func attempt(_ n: Int, _ job: Job) {
        guard current(job) else { return finish(job, .failed("The webhook URL changed before this was sent.")) }
        var request = URLRequest(url: job.url, timeoutInterval: policy.timeout)
        request.httpMethod = "POST"
        request.httpBody = job.body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Point", forHTTPHeaderField: "User-Agent")
        request.setValue(job.delivery, forHTTPHeaderField: "X-Point-Delivery-Id")
        // Receivers written for Agentation deduplicate on its header name.
        request.setValue(job.delivery, forHTTPHeaderField: "X-Agentation-Delivery-Id")
        transport(request) { [self] status, retryAfter, error in
            let outcome: Outcome = if let status { (200..<300).contains(status) ? .delivered(status: status) : .rejected(status: status) }
                                   else { .failed(error?.localizedDescription ?? "No response") }
            guard Self.shouldRetry(outcome), n < policy.maxRetries, current(job) else {
                if !outcome.succeeded { log("webhook \(job.delivery) gave up: \(outcome)") }
                return finish(job, outcome)
            }
            let wait = Self.delay(attempt: n, retryAfter: retryAfter, policy: policy, jitter: Double.random(in: 0.5...1))
            schedule(wait) { [self] in attempt(n + 1, job) }
        }
    }

    /// Network errors, timeouts, 429 and 5xx are worth another try; any other answer is final.
    static func shouldRetry(_ o: Outcome) -> Bool {
        switch o {
        case .delivered: false
        case .rejected(let status): status == 429 || (500..<600).contains(status)
        case .failed: true
        }
    }

    /// Exponential backoff with jitter, or the receiver's `Retry-After` (seconds or an HTTP date), never above the maximum.
    static func delay(attempt n: Int, retryAfter: String?, policy: Policy, jitter: Double, now: Date = Date()) -> TimeInterval {
        if let r = retryAfter?.trimmingCharacters(in: .whitespaces) {
            if let seconds = TimeInterval(r), seconds >= 0 { return min(seconds, policy.maxDelay) }
            if let date = httpDate.date(from: r) { return min(max(date.timeIntervalSince(now), 0), policy.maxDelay) }
        }
        return min(policy.baseDelay * pow(2, Double(n)), policy.maxDelay) * jitter
    }

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    /// The real transport. It refuses redirects: a sign-in page answering a redirected POST with 200
    /// must not count as delivery, so a 3xx is reported as it is.
    private static let urlSession: Transport = { request, done in
        session.dataTask(with: request) { _, response, error in
            let http = response as? HTTPURLResponse
            done(http?.statusCode, http?.value(forHTTPHeaderField: "Retry-After"), error)
        }.resume()
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
