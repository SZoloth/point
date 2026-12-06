import Foundation
import PointCore

/// The HTTP API. Paths and shapes match Agentation's documented server API, so tools built for it work here.
public struct Routes {
    let store: Store

    public init(store: Store) { self.store = store }

    struct Pending: Encodable { let count: Int; let annotations: [Annotation] }
    struct NewSession: Decodable { let url: String; let projectId: String?; let pageKey: String? }
    struct Patch: Decodable {
        let comment: String?
        let status: Annotation.Status?
        let intent: Annotation.Intent?
        let severity: Annotation.Severity?
        let resolvedBy: String?
        let summary: String?
        let reason: String?
    }
    struct NewMessage: Decodable { let role: MessageRole?; let content: String }

    /// Session id for an event-stream path: "" for the global stream, nil if the path isn't one.
    static func eventStreamSession(_ path: String) -> String? {
        let p = path.split(separator: "/").map(String.init)
        if p == ["events"] { return "" }
        if p.count == 3, p[0] == "sessions", p[2] == "events" { return p[1] }
        return nil
    }

    public func handle(_ req: HTTPRequest) -> HTTPResponse {
        let p = req.path.split(separator: "/").map(String.init)
        do {
            switch (req.method, p.count, p.first) {
            case ("GET", 1, "health"):
                return .json(["status": "ok"])
            case ("GET", 1, "status"):
                return .json(["status": "ok", "server": "point", "sessions": "\(try store.listSessions().count)", "pending": "\(try store.pending().count)"])
            case ("GET", 1, "sessions"):
                return .json(try store.listSessions())
            case ("POST", 1, "sessions"):
                let body = try JSON.decoder.decode(NewSession.self, from: req.body)
                return .json(try store.createSession(url: body.url, projectId: body.projectId, pageKey: body.pageKey), status: 201)
            case ("GET", 2, "sessions"):
                return .json(try store.session(p[1]))
            case ("GET", 3, "sessions") where p[2] == "pending":
                let anns = try store.pending(sessionId: p[1])
                return .json(Pending(count: anns.count, annotations: anns))
            case ("POST", 3, "sessions") where p[2] == "annotations":
                let a = try JSON.decoder.decode(Annotation.self, from: req.body)
                return .json(try store.add(a, to: p[1]), status: 201)
            case ("GET", 1, "pending"):
                let anns = try store.pending()
                return .json(Pending(count: anns.count, annotations: anns))
            case ("GET", 1, "open"):
                return .json(try store.open())
            case ("GET", 2, "annotations"):
                return .json(try store.annotation(p[1]))
            case ("PATCH", 2, "annotations"):
                let patch = try JSON.decoder.decode(Patch.self, from: req.body)
                return .json(try apply(patch, to: p[1]))
            case ("DELETE", 2, "annotations"):
                try store.delete(p[1])
                return .json(["deleted": p[1]])
            case ("POST", 3, "annotations") where p[2] == "thread":
                let m = try JSON.decoder.decode(NewMessage.self, from: req.body)
                return .json(try store.reply(p[1], role: m.role ?? .agent, content: m.content), status: 201)
            case ("GET", 1, "pulls"):
                return .json(try store.pulls())
            case ("POST", 1, "pulls"):
                var pull = try JSON.decoder.decode(Pull.self, from: req.body)
                // The client may name the pull, because its screenshot file carries the id; a name Point wouldn't make is replaced.
                if !Pull.isValidID(pull.id) { pull.id = Pull.newID() }
                // Point owns screenshot paths: only its own, existing PNG for this pull is kept.
                if let shot = pull.screenshot {
                    guard let ok = Store.validPullScreenshot(shot, id: pull.id) else {
                        return .error(400, "screenshot must be \(pull.id).png, a PNG of at most 10 MB, in Point's screenshot folder")
                    }
                    pull.screenshot = ok
                }
                return .json(try store.addPull(pull), status: 201)
            case ("GET", 2, "pulls"):
                return .json(try store.pull(idOrNumber: p[1]))
            case ("DELETE", 2, "pulls"):
                let pull = try store.pull(idOrNumber: p[1])
                try store.deletePull(pull.id)
                return .json(["deleted": pull.id])
            case ("GET", 1, "pull-sets"):
                return .json(try store.pullSets())
            case ("GET", 2, "pull-sets"):
                return .json(try store.pullSet(p[1]))
            case ("DELETE", 2, "pull-sets"):
                let set = try store.pullSet(p[1])
                try store.deletePullSet(set.name)
                return .json(["deleted": "@" + set.name])
            case ("PUT", 4, "pull-sets") where p[2] == "pulls":
                return .json(try store.addPull(p[3], toSet: p[1]))
            case ("DELETE", 4, "pull-sets") where p[2] == "pulls":
                return .json(try store.removePull(p[3], fromSet: p[1]))
            default:
                return .error(404, "no route for \(req.method) \(req.path)")
            }
        } catch let e as StoreError {
            if case .notFound = e { return .error(404, e.description) }
            if case .conflict = e { return .error(409, e.description) }
            if case .invalidTransition = e { return .error(409, e.description) }
            if case .invalid = e { return .error(400, e.description) }
            return .error(500, e.description)
        } catch let e as DecodingError {
            return .error(400, "invalid body: \(e)")
        } catch {
            return .error(500, "\(error)")
        }
    }

    private func apply(_ patch: Patch, to id: String) throws -> Annotation {
        try store.update(id) { a in
            if let c = patch.comment { a.comment = c }
            if let i = patch.intent { a.intent = i }
            if let s = patch.severity { a.severity = s }
            if let status = patch.status {
                a.status = status
                if status.isClosed { a.resolvedBy = patch.resolvedBy ?? "agent" }
            }
            if let note = patch.summary ?? patch.reason, !note.isEmpty {
                let role: MessageRole = patch.resolvedBy == "human" ? .human : .agent
                a.thread = (a.thread ?? []) + [ThreadMessage(role: role, content: note)]
            }
        }
    }
}
