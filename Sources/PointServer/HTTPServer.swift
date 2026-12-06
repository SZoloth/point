import Foundation
import Network
import PointCore

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]
    public var body: Data
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var body: Data
    public var contentType = "application/json"

    public static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, body: (try? JSON.encoder.encode(value)) ?? Data())
    }

    public static func error(_ status: Int, _ message: String) -> HTTPResponse {
        .json(["error": message], status: status)
    }
}

/// A small HTTP/1.1 server on the loopback interface. Agentation-compatible routes live in `Routes`.
public enum ServerError: Error { case startTimedOut }

public final class HTTPServer: @unchecked Sendable {
    static let maxHeaderBytes = 16 << 10
    static let maxBodyBytes = 8 << 20
    static let readTimeout: TimeInterval = 10

    public let store: Store
    public private(set) var port: UInt16
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "point.http")
    /// Called with the agent's name when an agent's MCP server starts and says hello. Set before `start()`.
    public var onAgent: (@Sendable (String) -> Void)?

    /// Every request except `GET /health` must send `Authorization: Bearer <token>`.
    /// The token lives beside the store, so clients on this Mac read it from there; `POINT_TOKEN` overrides it.
    public let token: String

    /// Throws `AccessToken.Failure` when the token file exists but can't be used, rather than serving with a token no client knows.
    public init(store: Store, port: UInt16 = 4848, token: String? = nil) throws {
        self.store = store
        self.port = port
        let fromEnvironment = ProcessInfo.processInfo.environment["POINT_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let explicit = token ?? fromEnvironment.flatMap({ $0.isEmpty ? nil : $0 }) {
            self.token = explicit
        } else if let file = store.tokenFile {
            self.token = try AccessToken.loadOrCreate(file: file)
        } else {
            self.token = AccessToken.generate()
        }
    }

    public func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: params)
        final class Startup: @unchecked Sendable {
            let lock = NSLock()
            var result: Result<Void, Error>?
            let done = DispatchSemaphore(value: 0)
            func finish(_ r: Result<Void, Error>) {
                lock.lock(); defer { lock.unlock() }
                guard result == nil else { return }
                result = r
                done.signal()
            }
        }
        let startup = Startup()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: startup.finish(.success(()))
            case .failed(let e): startup.finish(.failure(e))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        listener.start(queue: queue)
        if startup.done.wait(timeout: .now() + 5) == .timedOut {
            startup.finish(.failure(ServerError.startTimedOut))
        }
        startup.lock.lock()
        let result = startup.result!
        startup.lock.unlock()
        if case .failure(let e) = result {
            listener.cancel()
            throw e
        }
        if let actual = listener.port?.rawValue { port = actual }
        self.listener = listener
    }

    private var connections: [ObjectIdentifier: NWConnection] = [:]

    public func stop() {
        listener?.cancel()
        queue.sync { connections.values.forEach { $0.cancel() }; connections = [:] }
    }

    private func accept(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        connections[key] = conn
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed: self?.connections[key] = nil
            default: break
            }
        }
        conn.start(queue: queue)
        // A request must arrive whole within the deadline; event streams clear it once they start.
        queue.asyncAfter(deadline: .now() + Self.readTimeout) { [weak conn] in
            guard let conn, conn.state == .ready, !self.streaming.contains(ObjectIdentifier(conn)) else { return }
            conn.cancel()
        }
        read(conn, buffer: Data())
    }

    private var streaming: Set<ObjectIdentifier> = []

    private func read(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            switch Self.parse(buf) {
            case .complete(let req): self.handle(req, conn)
            case .invalid(let status, let message): self.reject(status, message, conn)
            case .incomplete:
                if done || error != nil { conn.cancel() } else { self.read(conn, buffer: buf) }
            }
        }
    }

    enum Parse {
        case complete(HTTPRequest)
        case incomplete
        case invalid(Int, String)
    }

    static func parse(_ buf: Data) -> Parse {
        guard let split = buf.range(of: Data("\r\n\r\n".utf8)) else {
            return buf.count > maxHeaderBytes ? .invalid(431, "headers too large") : .incomplete
        }
        guard split.lowerBound <= maxHeaderBytes else { return .invalid(431, "headers too large") }
        let head = String(decoding: buf[..<split.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3 else { return .invalid(400, "bad request line") }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid(400, "bad header") }
            let name = line[..<colon].lowercased()
            if headers[name] != nil, name == "content-length" || name == "host" { return .invalid(400, "duplicate \(name)") }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return .invalid(501, "transfer-encoding is not supported; send Content-Length") }
        let rawLength = headers["content-length"] ?? "0"
        guard rawLength.allSatisfy(\.isASCII), rawLength.allSatisfy(\.isNumber), let length = Int(rawLength) else {
            return .invalid(400, "bad content-length")
        }
        guard length <= maxBodyBytes else { return .invalid(413, "body too large") }
        let body = buf[split.upperBound...]
        guard body.count >= length else { return .incomplete }
        let target = String(first[1])
        let comps = URLComponents(string: target)
        var query: [String: String] = [:]
        comps?.queryItems?.forEach { query[$0.name] = $0.value ?? "" }
        return .complete(HTTPRequest(method: String(first[0]), path: comps?.path ?? target, query: query, headers: headers, body: Data(body.prefix(length))))
    }

    /// Blocks other websites from reaching the server through the browser: only origins listed in
    /// `POINT_CORS_ORIGINS`, only a loopback Host (against DNS rebinding), and JSON bodies only (no CORS-simple form posts).
    func admit(_ req: HTTPRequest) -> (Int, String)? {
        if let origin = req.headers["origin"], !Self.isAllowedOrigin(origin) { return (403, "origin not allowed") }
        let host = (req.headers["host"] ?? "").split(separator: ":").first.map(String.init) ?? ""
        guard ["127.0.0.1", "localhost"].contains(host) else { return (403, "host not allowed") }
        if ["POST", "PATCH", "PUT"].contains(req.method),
           !(req.headers["content-type"] ?? "").lowercased().hasPrefix("application/json") {
            return (415, "send Content-Type: application/json")
        }
        return nil
    }

    /// The bearer token check. `GET /health` is the one route open without it.
    func authenticate(_ req: HTTPRequest) -> (Int, String)? {
        if req.method == "GET", req.path.split(separator: "/").map(String.init) == ["health"] { return nil }
        let given = AccessToken.bearer(req.headers["authorization"])
        return AccessToken.matches(given, token) ? nil : (401, "unauthorized: send Authorization: Bearer <token>")
    }

    /// `POST /agents {"name": …}`: an agent connected. Point's own MCP server sends it on `initialize`,
    /// so the app can show that the connection works without anyone checking.
    func agentHello(_ req: HTTPRequest) -> HTTPResponse? {
        guard req.method == "POST", req.path == "/agents" else { return nil }
        struct Hello: Decodable { var name: String? }
        let name = (try? JSONDecoder().decode(Hello.self, from: req.body))?.name ?? ""
        onAgent?(name.isEmpty ? "an agent" : String(name.prefix(80)))
        return HTTPResponse(status: 204, body: Data())
    }

    private func reject(_ status: Int, _ message: String, _ conn: NWConnection) {
        let req = HTTPRequest(method: "GET", path: "/", query: [:], headers: [:], body: Data())
        send(.error(status, message), req, conn)
    }

    private func handle(_ req: HTTPRequest, _ conn: NWConnection) {
        if let (status, message) = admit(req) {
            send(.error(status, message), req, conn)
            return
        }
        if req.method == "OPTIONS" {
            send(HTTPResponse(status: 204, body: Data()), req, conn)
            return
        }
        if let (status, message) = authenticate(req) {
            send(.error(status, message), req, conn)
            return
        }
        if let response = agentHello(req) {
            send(response, req, conn)
            return
        }
        if req.method == "GET", let sessionId = Routes.eventStreamSession(req.path) {
            stream(req, sessionId: sessionId.isEmpty ? nil : sessionId, conn)
            return
        }
        send(Routes(store: store).handle(req), req, conn)
    }

    /// Every method a route answers to, so a browser's preflight allows each of them.
    static let allowedMethods = "GET, POST, PUT, PATCH, DELETE, OPTIONS"

    private func corsHeaders(_ req: HTTPRequest) -> String {
        let origin = req.headers["origin"] ?? ""
        guard !origin.isEmpty, Self.isAllowedOrigin(origin) else { return "" }
        return "Access-Control-Allow-Origin: \(origin)\r\nAccess-Control-Allow-Methods: \(Self.allowedMethods)\r\nAccess-Control-Allow-Headers: Content-Type, Authorization, Last-Event-ID\r\nVary: Origin\r\n"
    }

    /// Browsers may call the server only from origins listed exactly in `POINT_CORS_ORIGINS` (comma-separated).
    /// They still need the token.
    static func isAllowedOrigin(_ origin: String, allowed: String? = ProcessInfo.processInfo.environment["POINT_CORS_ORIGINS"]) -> Bool {
        (allowed ?? "").split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == origin }
    }

    private func send(_ res: HTTPResponse, _ req: HTTPRequest, _ conn: NWConnection) {
        let reason = [200: "OK", 201: "Created", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
                      409: "Conflict", 413: "Content Too Large", 415: "Unsupported Media Type", 431: "Request Header Fields Too Large",
                      500: "Internal Server Error", 501: "Not Implemented"][res.status] ?? "Error"
        var head = "HTTP/1.1 \(res.status) \(reason)\r\nContent-Type: \(res.contentType)\r\nContent-Length: \(res.body.count)\r\nConnection: close\r\n"
        head += corsHeaders(req) + "\r\n"
        conn.send(content: Data(head.utf8) + res.body, completion: .contentProcessed { _ in conn.cancel() })
    }

    /// Whether a stream filtered by session and by the page's `domain` (host or host:port) should carry `e`.
    /// A deleted note's payload is only its id, so its domain travels on the event.
    static func matches(_ e: Event, sessionId: String?, domain: String?) -> Bool {
        if let sessionId, e.sessionId != sessionId { return false }
        guard let domain else { return true }
        let page: (host: String, port: Int?)?
        switch e.payload {
        case .deleted: page = e.host.map { ($0, e.port) }
        case .annotation(let a): page = a.url.flatMap(URL.init(string:)).flatMap { u in u.host.map { ($0, u.port) } }
        case .session(let s): page = URL(string: s.url).flatMap { u in u.host.map { ($0, u.port) } }
        case .message: page = nil
        }
        guard let page else { return false }
        return domain == page.host || domain == "\(page.host):\(page.port.map(String.init) ?? "")"
    }

    /// Server-sent events. Replays from Last-Event-ID, then streams live events.
    private func stream(_ req: HTTPRequest, sessionId: String?, _ conn: NWConnection) {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n" + corsHeaders(req) + "\r\n"
        conn.send(content: Data(head.utf8), completion: .idempotent)
        streaming.insert(ObjectIdentifier(conn))
        let domain = req.query["domain"]
        let store = self.store
        let write: @Sendable (Event) -> Void = { e in
            guard Self.matches(e, sessionId: sessionId, domain: domain), let json = try? JSON.encoder.encode(e) else { return }
            let frame = "id: \(e.sequence)\nevent: \(e.type.rawValue)\ndata: \(String(decoding: json, as: UTF8.self))\n\n"
            conn.send(content: Data(frame.utf8), completion: .contentProcessed { error in
                if error != nil { conn.cancel() }
            })
        }
        let after = Int(req.headers["last-event-id"] ?? "") ?? Int.max
        guard let token = after == Int.max ? store.subscribe(write) : try? store.subscribe(after: after, sessionId: sessionId, write) else {
            conn.cancel()
            return
        }
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                store.unsubscribe(token)
                self?.streaming.remove(ObjectIdentifier(conn))
                self?.connections[ObjectIdentifier(conn)] = nil
            default: break
            }
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in conn.cancel() }
    }
}
