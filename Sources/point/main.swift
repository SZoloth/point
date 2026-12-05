import AppKit
import PointCapture
import PointCore
import PointMCP
import PointServer

let usage = """
point: pin feedback to any element on your Mac and hand it to a coding agent.

  point serve [--port 4848]          Run the annotation server (Point.app runs one too)
  point mcp                          Run the MCP server on stdio (for Claude Code, Codex, …)
  point inspect --at X,Y             Print what Point sees at a screen point
  point pin --at X,Y --comment TEXT  Pin a note to the element at a screen point
           [--intent fix|change|question|approve] [--severity blocking|important|suggestion] [--no-screenshot]
  point pending [--json] [--detail compact|standard|forensic]
  point render [--detail …]          Render annotation JSON from stdin as Markdown
  point resolve ID [--summary TEXT]
  point dismiss ID --reason TEXT

Environment: POINT_URL (default http://127.0.0.1:4848), POINT_PORT (serve), POINT_STORE
"""

let args = Array(CommandLine.arguments.dropFirst())

@MainActor func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

@MainActor func flag(_ name: String) -> Bool { args.contains(name) }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

@MainActor func point() -> CGPoint {
    guard let at = option("--at") else { fail("--at X,Y is required") }
    let parts = at.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == 2 else { fail("--at expects X,Y in screen points, e.g. --at 640,320") }
    return CGPoint(x: parts[0], y: parts[1])
}

func printJSON<T: Encodable>(_ v: T) {
    print(String(decoding: (try? JSON.pretty.encode(v)) ?? Data(), as: UTF8.self))
}

let client = PointClient()

func sessionId(forURL url: String) throws -> String {
    let sessions = try client.get("sessions", as: [Session].self)
    if let s = sessions.first(where: { $0.url == url && $0.status == .active }) { return s.id }
    return try JSON.decoder.decode(Session.self, from: client.request("POST", "sessions", body: ["url": url])).id
}

do {
    switch args.first {
    case "serve":
        let port = UInt16(option("--port") ?? ProcessInfo.processInfo.environment["POINT_PORT"] ?? "") ?? 4848
        let store = try Store()
        try? store.prune()
        let server = HTTPServer(store: store, port: port)
        try server.start()
        FileHandle.standardError.write(Data("point server on http://127.0.0.1:\(server.port)\n".utf8))
        dispatchMain()
    case "mcp":
        MCPServer(client: client).run()
    case "inspect":
        guard Inspector.isTrusted else { fail(Pinner.Failure.notTrusted.description) }
        let p = point()
        guard let e = Inspector.element(at: p) else { fail(Pinner.Failure.nothingThere(p).description) }
        printJSON(Inspector.annotation(for: Inspector.describe(e), comment: "", at: p))
    case "pin":
        guard let comment = option("--comment") else { fail("--comment is required") }
        let a = try Pinner.annotation(
            at: point(), comment: comment,
            intent: option("--intent").flatMap(Annotation.Intent.init),
            severity: option("--severity").flatMap(Annotation.Severity.init),
            screenshot: !flag("--no-screenshot"))
        let sid = try sessionId(forURL: a.url ?? "app://unknown")
        let saved = try JSON.decoder.decode(Annotation.self, from: client.request("POST", "sessions/\(sid)/annotations", body: a))
        if flag("--json") { printJSON(saved) } else { print(Markdown.render([saved])) }
    case "pending":
        struct Pending: Decodable { let annotations: [Annotation] }
        let anns = try client.get("pending", as: Pending.self).annotations
        if flag("--json") { printJSON(anns) }
        else if anns.isEmpty { print("No pending notes.") }
        else { print(Markdown.render(anns, detail: option("--detail").flatMap(Markdown.Detail.init) ?? .standard)) }
    case "render":
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let anns = try (try? JSON.decoder.decode([Annotation].self, from: data)) ?? [JSON.decoder.decode(Annotation.self, from: data)]
        print(Markdown.render(anns, detail: option("--detail").flatMap(Markdown.Detail.init) ?? .standard), terminator: "")
    case "resolve", "dismiss":
        guard args.count > 1 else { fail(usage) }
        let resolving = args[0] == "resolve"
        var body = ["status": resolving ? "resolved" : "dismissed", "resolvedBy": "agent"]
        if let s = option(resolving ? "--summary" : "--reason") { body[resolving ? "summary" : "reason"] = s }
        else if !resolving { fail("--reason is required") }
        _ = try client.request("PATCH", "annotations/\(args[1])", body: body)
        print("\(resolving ? "Resolved" : "Dismissed") \(args[1])")
    default:
        print(usage)
    }
} catch {
    fail("\(error)")
}
