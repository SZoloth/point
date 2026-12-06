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
  point pin --rect X,Y,W,H --comment TEXT  One note on every element inside a rectangle
           [--intent fix|change|question|approve] [--severity blocking|important|suggestion] [--no-screenshot]
  point pull --at X,Y [--intent TEXT] [--no-screenshot]
                                     Save the element at a screen point as a reference (a Pull)
  point pulls [--json]               List saved pulls as Markdown
  point sets [--json]                List the named sets of pulls (@name)
  point set NAME [--add PULL]... [--remove PULL]... [--delete] [--json]
                                     Show a set as Markdown, change what's in it, or delete it
                                     (pulls stay). --intent "@name …" on pull files it too.
  point pending [--json] [--detail compact|standard|forensic]
  point render [--detail …]          Render annotation JSON from stdin as Markdown
  point resolve ID [--summary TEXT]
  point dismiss ID --reason TEXT

Environment: POINT_URL (default http://127.0.0.1:4848), POINT_PORT (serve), POINT_STORE, POINT_TOKEN, POINT_CORS_ORIGINS

Every request except /health needs the token in ~/.point/token (<store file>.token when POINT_STORE is set); clients here read it themselves.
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
    let parts = at.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == 2, let x = parts[0], let y = parts[1], x.isFinite, y.isFinite else { fail("--at expects X,Y in screen points, e.g. --at 640,320") }
    return CGPoint(x: x, y: y)
}

/// The app's capture errors speak to someone clicking; from a terminal they name the process and the coordinates.
func cliMessage(_ failure: Pinner.Failure) -> String {
    switch failure {
    case .notTrusted:
        "The app running `point` needs Accessibility access to read elements. Turn it on in System Settings › Privacy & Security › Accessibility."
    case .nothingThere(let p):
        "No element at \(Double(p.x).formatted(.number.grouping(.never))), \(Double(p.y).formatted(.number.grouping(.never)))."
    case .selectionTooSlow:
        "The app didn't list the elements in that rectangle in time. Try a smaller --rect."
    }
}

func printJSON<T: Encodable>(_ v: T) {
    print(String(decoding: (try? JSON.pretty.encode(v)) ?? Data(), as: UTF8.self))
}

let client = PointClient()

func sessionId(forURL url: String, pageKey: String?) throws -> String {
    let sessions = try client.get("sessions", as: [Session].self)
    if let s = sessions.first(where: { $0.url == url && $0.status == .active && $0.pageKey == pageKey }) { return s.id }
    var body = ["url": url]
    if let pageKey { body["pageKey"] = pageKey }
    return try JSON.decoder.decode(Session.self, from: client.request("POST", "sessions", body: body)).id
}

do {
    switch args.first {
    case "serve":
        let port = UInt16(option("--port") ?? ProcessInfo.processInfo.environment["POINT_PORT"] ?? "") ?? 4848
        let store = try Store()
        try? store.prune()
        let server = try HTTPServer(store: store, port: port)
        // Every note change goes to POINT_WEBHOOK_URL, as Point.app does with auto-send on.
        let webhook = WebhookSender(log: { FileHandle.standardError.write(Data("\($0)\n".utf8)) })
        if let raw = ProcessInfo.processInfo.environment["POINT_WEBHOOK_URL"] {
            guard let url = Webhook.url(raw) else { fail("POINT_WEBHOOK_URL must be an http or https address") }
            webhook.url = url
            webhook.autoSend = true
            webhook.attach(to: store)
        }
        try server.start()
        FileHandle.standardError.write(Data("point server on http://127.0.0.1:\(server.port), token in \(Store.tokenFile().path)\n".utf8))
        dispatchMain()
    case "mcp":
        MCPServer(client: client).run()
    case "inspect":
        guard Inspector.isTrusted else { fail(cliMessage(.notTrusted)) }
        let p = point()
        guard let e = Inspector.element(at: p) else { fail(cliMessage(.nothingThere(p))) }
        printJSON(Inspector.annotation(for: Inspector.describe(e), comment: "", at: p))
    case "pin":
        guard let comment = option("--comment") else { fail("--comment is required") }
        var a: Annotation
        if let r = option("--rect") {
            let v = r.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard v.count == 4, let x = v[0], let y = v[1], let w = v[2], let h = v[3], [x, y, w, h].allSatisfy(\.isFinite), w > 0, h > 0
            else { fail("--rect expects X,Y,W,H in screen points, e.g. --rect 100,200,400,120") }
            a = try Pinner.annotation(in: CGRect(x: x, y: y, width: w, height: h), comment: comment, screenshot: !flag("--no-screenshot"))
            a.intent = option("--intent").flatMap(Annotation.Intent.init)
            a.severity = option("--severity").flatMap(Annotation.Severity.init)
        } else {
            a = try Pinner.annotation(
                at: point(), comment: comment,
                intent: option("--intent").flatMap(Annotation.Intent.init),
                severity: option("--severity").flatMap(Annotation.Severity.init),
                screenshot: !flag("--no-screenshot"))
        }
        let sid = try sessionId(forURL: a.url ?? "app://unknown", pageKey: a.native?.pageKey)
        let saved = try JSON.decoder.decode(Annotation.self, from: client.request("POST", "sessions/\(sid)/annotations", body: a))
        if flag("--json") { printJSON(saved) } else { print(Markdown.render([saved])) }
    case "pending":
        struct Pending: Decodable { let annotations: [Annotation] }
        let anns = try client.get("pending", as: Pending.self).annotations
        if flag("--json") { printJSON(anns) }
        else if anns.isEmpty { print("No pending notes.") }
        else { print(Markdown.render(anns, detail: option("--detail").flatMap(Markdown.Detail.init) ?? .standard, pulls: (try? client.get("pulls", as: [Pull].self)) ?? [])) }
    case "pull":
        var draft = try Puller.element(at: point(), intent: nil, screenshot: !flag("--no-screenshot"))
        let typed = PullSet.splitIntent(option("--intent") ?? "")
        draft.intent = typed.intent
        draft.sets = PullSet.names(typed.sets)
        let saved = try JSON.decoder.decode(Pull.self, from: client.request("POST", "pulls", body: draft))
        if flag("--json") { printJSON(saved) } else { print(Markdown.renderPulls([saved]), terminator: "") }
    case "pulls":
        let pulls = try client.get("pulls", as: [Pull].self)
        if flag("--json") { printJSON(pulls) }
        else if pulls.isEmpty { print("No pulls.") }
        else { print(Markdown.renderPulls(pulls), terminator: "") }
    case "sets":
        let sets = try client.get("pull-sets", as: [PullSet].self)
        if flag("--json") { printJSON(sets) }
        else if sets.isEmpty { print("No sets. Type @name on a pull's card, or: point set NAME --add PULL") }
        else { print(Markdown.renderSetList(sets), terminator: "") }
    case "set":
        let cmd: SetCommand
        do { cmd = try SetCommand.parse(Array(args.dropFirst())) } catch { fail("\(error)") }
        let name = cmd.name
        if cmd.delete {
            do { _ = try client.request("DELETE", "pull-sets/\(name)") }
            catch let e as PointClient.HTTPError where e.status == 404 { fail("No set @\(name).") }
            print("Deleted @\(name). Its pulls are still saved.")
            break
        }
        let key = { (ref: String) in Pull.number(from: ref).map(String.init) ?? ref }
        for ref in cmd.adds + cmd.removes {
            do { _ = try client.request("GET", "pulls/\(key(ref))") }
            catch let e as PointClient.HTTPError where e.status == 404 { fail("No pull \(ref). Nothing was changed.") }
        }
        for ref in cmd.adds {
            // The server wants a JSON body on every PUT; this one carries nothing.
            _ = try client.request("PUT", "pull-sets/\(name)/pulls/\(key(ref))", body: [String: String]())
        }
        for ref in cmd.removes {
            _ = try client.request("DELETE", "pull-sets/\(name)/pulls/\(key(ref))")
        }
        let changed = !cmd.adds.isEmpty || !cmd.removes.isEmpty
        let set: PullSet
        do { set = try client.get("pull-sets/\(name)", as: PullSet.self) }
        catch let e as PointClient.HTTPError where e.status == 404 {
            print(changed ? "@\(name) is empty now, so it no longer exists." : "No set @\(name).")
            break
        }
        if cmd.json { printJSON(set) } else { print(Markdown.renderSet(set), terminator: "") }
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
} catch let failure as Pinner.Failure {
    fail(cliMessage(failure))
} catch let failure as AccessToken.Failure {
    fail("point: \(failure)")
} catch {
    fail("\(error)")
}
