import Foundation
import TackCore

/// Talks to a running Tack server over its HTTP API.
public struct TackClient: Sendable {
    public var baseURL: URL

    public init(baseURL: URL = TackClient.defaultURL) { self.baseURL = baseURL }

    public static var defaultURL: URL {
        URL(string: ProcessInfo.processInfo.environment["TACK_URL"] ?? "http://127.0.0.1:4848")!
    }

    public struct HTTPError: Error, CustomStringConvertible {
        public let status: Int
        public let body: String
        public var description: String { "HTTP \(status): \(body)" }
    }

    public func request(_ method: String, _ path: String, body: Encodable? = nil, timeout: TimeInterval = 10) throws -> Data {
        var req = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        req.httpMethod = method
        if let body {
            req.httpBody = try JSON.encoder.encode(body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        final class Box: @unchecked Sendable { var data: Data?; var status = 0; var error: Error? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, resp, err in
            box.data = data; box.error = err
            box.status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            done.signal()
        }.resume()
        done.wait()
        if let e = box.error { throw e }
        let data = box.data ?? Data()
        guard (200..<300).contains(box.status) else { throw HTTPError(status: box.status, body: String(decoding: data, as: UTF8.self)) }
        return data
    }

    public func get<T: Decodable>(_ path: String, as: T.Type) throws -> T {
        try JSON.decoder.decode(T.self, from: request("GET", path))
    }
}

/// A Model Context Protocol server on stdin/stdout (newline-delimited JSON-RPC 2.0).
public final class MCPServer: @unchecked Sendable {
    static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    let client: TackClient
    let output: @Sendable (String) -> Void
    private let lock = NSLock()
    /// Notes already returned by tack_watch_annotations, so a note pinned between two watch calls is still returned.
    private var delivered: Set<String>?

    public init(client: TackClient = TackClient(), output: @escaping @Sendable (String) -> Void = { print($0); fflush(stdout) }) {
        self.client = client
        self.output = output
    }

    /// Reads requests on this thread and answers each on a worker, so a long watch never blocks a ping.
    public func run() {
        let writer = NSLock()
        let group = DispatchGroup()
        while let line = readLine(strippingNewline: true) {
            DispatchQueue.global().async(group: group) { [self] in
                guard let reply = handle(line: line) else { return }
                writer.lock(); output(reply); writer.unlock()
            }
        }
        group.wait()
    }

    /// Returns the JSON-RPC response for one message, or nil for notifications.
    public func handle(line: String) -> String? {
        guard let msg = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]])
        }
        guard msg["jsonrpc"] as? String == "2.0", let method = msg["method"] as? String else {
            return encode(["jsonrpc": "2.0", "id": Self.validID(msg["id"]) ?? NSNull(), "error": ["code": -32600, "message": "invalid request"]])
        }
        guard let rawID = msg["id"] else { return nil }
        guard let id = Self.validID(rawID) else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "id must be a string or number"]])
        }
        let params = msg["params"] as? [String: Any] ?? [:]
        let result: Any
        switch method {
        case "initialize":
            result = [
                "protocolVersion": (params["protocolVersion"] as? String).flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0],
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "tack", "version": "0.1.0"],
                "instructions": "Tack holds UI feedback a person pinned to elements in Mac apps and web pages. List pending notes, fix the code each one points at, then resolve it with a summary. Ask with tack_reply when a note is unclear. Each note's sourceFile, when present, is the exact file:line of the view.",
            ]
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": Self.tools]
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            guard Self.tools.contains(where: { $0["name"] as? String == name }) else {
                return encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "unknown tool: \(name)"]])
            }
            do {
                result = ["content": [["type": "text", "text": try call(name, args)]]]
            } catch {
                result = ["content": [["type": "text", "text": "Error: \(error)"]], "isError": true]
            }
        default:
            return encode(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "method not found: \(method)"]])
        }
        return encode(["jsonrpc": "2.0", "id": id, "result": result])
    }

    func call(_ name: String, _ args: [String: Any]) throws -> String {
        func arg(_ k: String) throws -> String {
            guard let v = args[k] as? String, !v.isEmpty else { throw ToolError("missing argument: \(k)") }
            return v
        }
        switch name {
        case "tack_list_sessions":
            return text(try client.request("GET", "sessions"))
        case "tack_get_session":
            return text(try client.request("GET", "sessions/\(try arg("sessionId"))"))
        case "tack_get_pending":
            return text(try client.request("GET", "sessions/\(try arg("sessionId"))/pending"))
        case "tack_get_all_pending":
            return text(try client.request("GET", "pending"))
        case "tack_acknowledge":
            return text(try client.request("PATCH", "annotations/\(try arg("annotationId"))", body: ["status": "acknowledged"]))
        case "tack_resolve":
            var body = ["status": "resolved", "resolvedBy": "agent"]
            if let s = args["summary"] as? String { body["summary"] = s }
            return text(try client.request("PATCH", "annotations/\(try arg("annotationId"))", body: body))
        case "tack_dismiss":
            return text(try client.request("PATCH", "annotations/\(try arg("annotationId"))", body: ["status": "dismissed", "resolvedBy": "agent", "reason": try arg("reason")]))
        case "tack_reply":
            return text(try client.request("POST", "annotations/\(try arg("annotationId"))/thread", body: ["role": "agent", "content": try arg("message")]))
        case "tack_watch_annotations":
            return try watch(sessionId: args["sessionId"] as? String,
                             batchWindow: min(max(number(args["batchWindowSeconds"]) ?? 10, 0), 60),
                             timeout: min(max(number(args["timeoutSeconds"]) ?? 120, 1), 300))
        default:
            throw ToolError("unknown tool: \(name)")
        }
    }

    /// Blocks until a pending annotation appears that wasn't pending when the call began, then waits
    /// `batchWindow` seconds to collect more.
    func watch(sessionId: String?, batchWindow: Double, timeout: Double) throws -> String {
        struct Pending: Codable { let count: Int; let annotations: [Annotation] }
        let path = sessionId.map { "sessions/\($0)/pending" } ?? "pending"
        lock.lock()
        if delivered == nil {
            // The first watch waits for notes made after it starts; get_all_pending covers the backlog.
            lock.unlock()
            let backlog = Set(try client.get("pending", as: Pending.self).annotations.map(\.id))
            lock.lock()
            delivered = delivered ?? backlog
        }
        let seen = delivered ?? []
        lock.unlock()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let fresh = try client.get(path, as: Pending.self).annotations.filter { !seen.contains($0.id) }
            if !fresh.isEmpty {
                Thread.sleep(forTimeInterval: batchWindow)
                let batch = try client.get(path, as: Pending.self).annotations.filter { !seen.contains($0.id) }
                lock.lock(); delivered?.formUnion(batch.map(\.id)); lock.unlock()
                return String(decoding: try JSON.pretty.encode(Pending(count: batch.count, annotations: batch)), as: UTF8.self)
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return #"{"count":0,"annotations":[],"timedOut":true}"#
    }

    static func validID(_ v: Any?) -> Any? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n }
        return nil
    }

    private func number(_ v: Any?) -> Double? {
        (v as? Double) ?? (v as? Int).map(Double.init) ?? (v as? String).flatMap(Double.init)
    }

    private func text(_ data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            return String(decoding: pretty, as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func encode(_ obj: [String: Any]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
    }

    struct ToolError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    nonisolated(unsafe) static let tools: [[String: Any]] = {
        func tool(_ name: String, _ desc: String, _ props: [String: [String: Any]] = [:], required: [String] = []) -> [String: Any] {
            ["name": name, "description": desc, "inputSchema": ["type": "object", "properties": props, "required": required]]
        }
        let session = ["type": "string", "description": "Session id (ses_…)"]
        let annotation = ["type": "string", "description": "Annotation id (ann_…)"]
        return [
            tool("tack_list_sessions", "List annotation sessions. A session is one app window or one web page."),
            tool("tack_get_session", "Get a session with all its annotations.", ["sessionId": session], required: ["sessionId"]),
            tool("tack_get_pending", "Get pending annotations for one session.", ["sessionId": session], required: ["sessionId"]),
            tool("tack_get_all_pending", "Get pending annotations across every session. Start here."),
            tool("tack_acknowledge", "Mark an annotation as seen, so the person knows you are on it.", ["annotationId": annotation], required: ["annotationId"]),
            tool("tack_resolve", "Mark an annotation resolved after you have fixed and checked it. Its pin disappears from the person's screen.",
                 ["annotationId": annotation, "summary": ["type": "string", "description": "What you changed"]], required: ["annotationId"]),
            tool("tack_dismiss", "Decline an annotation, with the reason.",
                 ["annotationId": annotation, "reason": ["type": "string"]], required: ["annotationId", "reason"]),
            tool("tack_reply", "Add a message to an annotation's thread, for example to ask a question.",
                 ["annotationId": annotation, "message": ["type": "string"]], required: ["annotationId", "message"]),
            tool("tack_watch_annotations", "Wait until new annotations arrive, then return them as a batch. Call in a loop for hands-free work.",
                 ["sessionId": session,
                  "batchWindowSeconds": ["type": "number", "description": "Seconds to keep collecting after the first new note (default 10, max 60)"],
                  "timeoutSeconds": ["type": "number", "description": "Seconds to wait before giving up (default 120, max 300)"]]),
        ]
    }()
}
