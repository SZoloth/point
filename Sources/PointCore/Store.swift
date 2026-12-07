import Foundation
import SQLite3

public enum StoreError: Error, CustomStringConvertible {
    case sqlite(String)
    case notFound(String)
    case conflict(String)
    case invalidTransition(from: String, to: String)
    case invalid(String)

    public var description: String {
        switch self {
        case .sqlite(let m): "sqlite: \(m)"
        case .notFound(let id): "not found: \(id)"
        case .conflict(let id): "already exists: \(id)"
        case .invalidTransition(let from, let to): "a \(from) note can't become \(to)"
        case .invalid(let m): m
        }
    }
}

/// Sessions, annotations and an append-only event log in one SQLite file.
/// Rows hold JSON, so the schema never has to track AFS field changes.
public final class Store: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()
    private var listeners: [UUID: @Sendable (Event) -> Void] = [:]
    private var unpublished: [Event] = []
    /// Listeners hear events one at a time, in sequence order.
    private let delivery = DispatchQueue(label: "point.store.events")

    public static var defaultPath: String {
        if let p = ProcessInfo.processInfo.environment["POINT_STORE"] { return p }
        let dir = directory()
        Private.restrictDirectory(dir)
        return dir.appendingPathComponent("store.db").path
    }

    /// The folder holding the store and its token: `~/.point`, or the folder of `POINT_STORE`.
    public static func directory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let p = environment["POINT_STORE"] { return URL(fileURLWithPath: p).deletingLastPathComponent() }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".point")
    }

    /// Where the token for the store at `storePath` lives: `~/.point/token` for the default store, and
    /// `<store file>.token` for any other, so an unrelated file named `token` beside a custom store is never touched.
    public static func tokenFile(storePath: String) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".point")
        let isDefault = URL(fileURLWithPath: storePath).standardizedFileURL.path == home.appendingPathComponent("store.db").path
        return isDefault ? home.appendingPathComponent(AccessToken.fileName) : URL(fileURLWithPath: storePath + ".token")
    }

    /// The token file a client on this Mac should read (follows `POINT_STORE`). Touches nothing on disk.
    public static func tokenFile(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".point/store.db").path
        return tokenFile(storePath: environment["POINT_STORE"] ?? home)
    }

    public let path: String
    /// Where this store's token lives, or nil for an in-memory store.
    public var tokenFile: URL? { path == ":memory:" ? nil : Self.tokenFile(storePath: path) }
    /// The folder the database lives in, or nil for an in-memory store.
    public var directory: URL? { path == ":memory:" ? nil : URL(fileURLWithPath: path).deletingLastPathComponent() }

    /// Pass ":memory:" for tests.
    public init(path: String = Store.defaultPath) throws {
        self.path = path
        if path != ":memory:" {
            // Create the file owner-only before SQLite does, so the WAL and shared-memory files it makes inherit that.
            Darwin.close(Darwin.open(path, O_WRONLY | O_CREAT, 0o600))
            Private.restrictFile(path)
        }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw StoreError.sqlite("cannot open \(path)")
        }
        // The app and `point serve` can share one store: a writer waits its turn instead of failing at once.
        sqlite3_busy_timeout(db, 2000)
        try exec("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS sessions (id TEXT PRIMARY KEY, url TEXT NOT NULL, json TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS annotations (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, status TEXT NOT NULL, created REAL NOT NULL, json TEXT NOT NULL);
            CREATE INDEX IF NOT EXISTS annotations_session ON annotations(session_id, status);
            CREATE TABLE IF NOT EXISTS events (seq INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL, created REAL NOT NULL DEFAULT (unixepoch()), json TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS pulls (id TEXT PRIMARY KEY, number INTEGER UNIQUE NOT NULL, json TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS pull_numbers (number INTEGER PRIMARY KEY AUTOINCREMENT);
            """)
        // Stores made before events had a timestamp.
        try? exec("ALTER TABLE events ADD COLUMN created REAL NOT NULL DEFAULT 0")
        // Events written before timestamps were recorded count as new, so the first prune keeps them.
        try exec("UPDATE events SET created = unixepoch() WHERE created = 0")
        if path != ":memory:" { for suffix in ["", "-wal", "-shm"] { Private.restrictFile(path + suffix) } }
    }

    deinit { sqlite3_close(db) }

    // MARK: Sessions

    public func createSession(url: String, projectId: String? = nil, pageKey: String? = nil) throws -> Session {
        let s = Session(url: url, projectId: projectId, pageKey: pageKey)
        try transaction {
            try run("INSERT INTO sessions (id, url, json) VALUES (?, ?, ?)", s.id, s.url, encode(s))
            try appendEvent(.sessionCreated, sessionId: s.id, payload: .session(s))
        }
        return s
    }

    /// The active session for a URL, created on first use. The native app keys sessions by app and window.
    public func session(forURL url: String, pageKey: String? = nil) throws -> Session {
        try transaction {
            let existing = try query("SELECT json FROM sessions WHERE url = ? ORDER BY rowid DESC", url).map { try decode(Session.self, $0) }
            if let active = existing.first(where: { $0.status == .active && $0.pageKey == pageKey }) { return active }
            let s = Session(url: url, pageKey: pageKey)
            try run("INSERT INTO sessions (id, url, json) VALUES (?, ?, ?)", s.id, s.url, encode(s))
            try appendEvent(.sessionCreated, sessionId: s.id, payload: .session(s))
            return s
        }
    }

    public func listSessions() throws -> [Session] {
        try locked { try query("SELECT json FROM sessions ORDER BY rowid DESC").map { try decode(Session.self, $0) } }
    }

    public func session(_ id: String) throws -> SessionWithAnnotations {
        try locked {
            guard let row = try query("SELECT json FROM sessions WHERE id = ?", id).first else { throw StoreError.notFound(id) }
            let s = try decode(Session.self, row)
            let anns = try query("SELECT json FROM annotations WHERE session_id = ? ORDER BY created", id).map { try decode(Annotation.self, $0) }
            return SessionWithAnnotations(session: s, annotations: anns)
        }
    }

    // MARK: Annotations

    @discardableResult
    public func add(_ annotation: Annotation, to sessionId: String) throws -> Annotation {
        var a = annotation
        let now = ISO8601DateFormatter().string(from: Date())
        a.sessionId = sessionId
        a.status = a.status ?? .pending
        a.createdAt = a.createdAt ?? now
        a.updatedAt = now
        try transaction {
            guard try !query("SELECT id FROM sessions WHERE id = ?", sessionId).isEmpty else { throw StoreError.notFound(sessionId) }
            guard try query("SELECT id FROM annotations WHERE id = ?", a.id).isEmpty else { throw StoreError.conflict(a.id) }
            try run("INSERT INTO annotations (id, session_id, status, created, json) VALUES (?, ?, ?, ?, ?)",
                    a.id, sessionId, a.status!.rawValue, a.timestamp, encode(a))
            try appendEvent(.annotationCreated, sessionId: sessionId, payload: .annotation(a))
        }
        return a
    }

    public func annotation(_ id: String) throws -> Annotation {
        try locked {
            guard let row = try query("SELECT json FROM annotations WHERE id = ?", id).first else { throw StoreError.notFound(id) }
            return try decode(Annotation.self, row)
        }
    }

    /// Applies `change` and records one event. `change` runs under the store lock: it must not call back into the store.
    @discardableResult
    public func update(_ id: String, event: Event.Kind = .annotationUpdated, _ change: (inout Annotation) throws -> Void) throws -> Annotation {
        try transaction { try updateUnlocked(id, event: event, change) }
    }

    /// Dismisses each note that is still open (and, if `unchanged` holds a version of it, still exactly that version)
    /// in one transaction, and returns them as they were before. With `announce`, the batch's events are marked so a
    /// webhook sends one `annotations.clear` in their place, in order with every other event.
    @discardableResult
    public func dismiss(_ ids: [String], by: String = "human", note: String? = nil, unchanged: [String: Annotation] = [:], announce: Bool = false) throws -> [Annotation] {
        try transaction {
            var done: [Annotation] = []
            let first = unpublished.count
            for id in ids {
                guard let row = try query("SELECT json FROM annotations WHERE id = ?", id).first else { continue }
                let before = try decode(Annotation.self, row)
                if before.status?.isClosed == true { continue }
                if let version = unchanged[id], version != before { continue }
                _ = try updateUnlocked(id, event: .annotationUpdated) { a in
                    a.status = .dismissed
                    a.resolvedBy = by
                    if let note, !note.isEmpty {
                        a.thread = (a.thread ?? []) + [ThreadMessage(role: by == "human" ? .human : .agent, content: note)]
                    }
                }
                done.append(before)
            }
            if announce, !done.isEmpty {
                for i in first..<unpublished.count { unpublished[i].clear = .member }
                unpublished[unpublished.count - 1].clear = .last(done)
            }
            return done
        }
    }

    private func updateUnlocked(_ id: String, event: Event.Kind, _ change: (inout Annotation) throws -> Void) throws -> Annotation {
        do {
            guard let row = try query("SELECT json FROM annotations WHERE id = ?", id).first else { throw StoreError.notFound(id) }
            var a = try decode(Annotation.self, row)
            let before = a.status ?? .pending
            try change(&a)
            let after = a.status ?? .pending
            guard before == after || before.canMove(to: after) else {
                throw StoreError.invalidTransition(from: before.rawValue, to: after.rawValue)
            }
            a.updatedAt = ISO8601DateFormatter().string(from: Date())
            try run("UPDATE annotations SET status = ?, json = ? WHERE id = ?", (a.status ?? .pending).rawValue, encode(a), id)
            let payload: Event.Payload = if event == .threadMessage, let m = a.thread?.last { .message(m) } else { .annotation(a) }
            try appendEvent(event, sessionId: a.sessionId ?? "", payload: payload)
            return a
        }
    }

    /// `onlyIfOpen` checks the note is still open inside the same transaction, so a bulk clear
    /// can't overwrite an agent's resolution that landed after the list was read.
    public func setStatus(_ id: String, _ status: Annotation.Status, by: String? = nil, note: String? = nil, onlyIfOpen: Bool = false) throws -> Annotation {
        try update(id) { a in
            if onlyIfOpen, let current = a.status, current.isClosed {
                throw StoreError.invalidTransition(from: current.rawValue, to: status.rawValue)
            }
            a.status = status
            if status.isClosed { a.resolvedBy = by ?? "agent" }
            if let note, !note.isEmpty {
                a.thread = (a.thread ?? []) + [ThreadMessage(role: by == "human" ? .human : .agent, content: note)]
            }
        }
    }

    public func reply(_ id: String, role: MessageRole, content: String) throws -> Annotation {
        try update(id, event: .threadMessage) { a in
            a.thread = (a.thread ?? []) + [ThreadMessage(role: role, content: content)]
        }
    }

    public func delete(_ id: String) throws {
        let a: Annotation = try transaction {
            guard let row = try query("SELECT json FROM annotations WHERE id = ?", id).first else { throw StoreError.notFound(id) }
            let a = try decode(Annotation.self, row)
            try run("DELETE FROM annotations WHERE id = ?", id)
            try appendEvent(.annotationDeleted, sessionId: a.sessionId ?? "", payload: .deleted(DeletedNote(id: a.id)), page: a.url.flatMap(URL.init(string:)), removed: a)
            return a
        }
        Self.removeScreenshot(of: a)
    }

    /// Where Point keeps element screenshots, each named `<annotation id>.png`. Notes arrive over HTTP,
    /// so a note's screenshot path is untrusted: Point deletes only the note's own file in this folder.
    public static var screenshotDirectory: URL {
        screenshotDirectory(override: ProcessInfo.processInfo.environment["POINT_SHOTS"])
    }

    /// ~/.point/shots, unless POINT_SHOTS names another folder (test runs, so they stay out of the real one).
    /// Every process that touches screenshots (app, MCP, CLI) reads the same variable.
    static func screenshotDirectory(override: String?, create: Bool = true) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".point")
        let dir = override.map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("shots")
        if create {
            if override == nil { Private.restrictDirectory(home) }
            Private.restrictDirectory(dir)
        }
        return dir.resolvingSymlinksInPath()
    }

    public static func removeScreenshot(of a: Annotation) {
        removeScreenshot(atPath: a.native?.screenshot, owner: a.id)
    }

    static let maxPullScreenshotBytes = 10 << 20

    /// The resolved path of a pull's screenshot if it is Point's own `<pull id>.png` in the screenshot folder,
    /// a real PNG file of at most 10 MB. Nil otherwise.
    public static func validPullScreenshot(_ path: String, id: String) -> String? {
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard file.lastPathComponent == "\(id).png", file.deletingLastPathComponent().path == screenshotDirectory.path,
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maxPullScreenshotBytes,
              let handle = try? FileHandle(forReadingFrom: file), let head = try? handle.read(upToCount: 8),
              head == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { return nil }
        return file.path
    }

    public static func removeScreenshot(atPath path: String?, owner id: String) {
        guard let path else { return }
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard file.lastPathComponent == "\(id).png", file.deletingLastPathComponent().path == screenshotDirectory.path,
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// Drops events older than `days` and the screenshots of notes closed that long ago.
    /// Closed notes themselves stay, so their history remains readable.
    public func prune(days: Double = 7) throws {
        let cutoff = Date().addingTimeInterval(-days * 86_400)
        let closed: [Annotation] = try locked {
            try exec("DELETE FROM events WHERE created < \(cutoff.timeIntervalSince1970)")
            return try query("SELECT json FROM annotations WHERE status IN ('resolved', 'dismissed')").map { try decode(Annotation.self, $0) }
        }
        let iso = ISO8601DateFormatter()
        for a in closed {
            guard let when = a.updatedAt.flatMap(iso.date(from:)), when < cutoff else { continue }
            Self.removeScreenshot(of: a)
        }
    }

    public func pending(sessionId: String? = nil) throws -> [Annotation] {
        try locked {
            let rows = if let sessionId {
                try query("SELECT json FROM annotations WHERE session_id = ? AND status = 'pending' ORDER BY created", sessionId)
            } else {
                try query("SELECT json FROM annotations WHERE status = 'pending' ORDER BY created")
            }
            return try rows.map { try decode(Annotation.self, $0) }
        }
    }

    /// Annotations not yet resolved or dismissed: what the overlay should still draw.
    public func open() throws -> [Annotation] {
        try locked {
            try query("SELECT json FROM annotations WHERE status IN ('pending', 'acknowledged') ORDER BY created")
                .map { try decode(Annotation.self, $0) }
        }
    }

    /// The apps you have pointed at before, by bundle id. Read-only: Point guesses "your own work" from it.
    public func pointedBundleIds() throws -> Set<String> {
        try locked {
            Set(try query("SELECT DISTINCT json_extract(json, '$.native.bundleId') FROM annotations WHERE json_extract(json, '$.native.bundleId') IS NOT NULL"))
        }
    }

    // MARK: Pulls

    /// Stores a pull under the next number. Numbers come from an AUTOINCREMENT counter, so a deleted pull's number is never handed out again.
    @discardableResult
    public func addPull(_ pull: Pull) throws -> Pull {
        var p = pull
        p.createdAt = ISO8601DateFormatter().string(from: Date())
        p.sets = PullSet.names(p.sets ?? [])
        try transaction {
            guard try query("SELECT id FROM pulls WHERE id = ?", p.id).isEmpty else { throw StoreError.conflict(p.id) }
            try run("INSERT INTO pull_numbers DEFAULT VALUES")
            p.number = Int(sqlite3_last_insert_rowid(db))
            try run("INSERT INTO pulls (id, number, json) VALUES (?, ?, ?)", p.id, p.number, encode(p))
        }
        return p
    }

    /// Newest first. Pulls are references the person chose to keep, so `prune` leaves them alone.
    public func pulls() throws -> [Pull] {
        try locked { try query("SELECT json FROM pulls ORDER BY number DESC").map { try decode(Pull.self, $0) } }
    }

    /// Takes "pull_…", "3", "#3" or "Pull 3".
    public func pull(idOrNumber ref: String) throws -> Pull {
        try locked { try pullUnlocked(ref) }
    }

    private func pullUnlocked(_ ref: String) throws -> Pull {
        let row = if let n = Pull.number(from: ref) {
            try query("SELECT json FROM pulls WHERE number = ?", n).first
        } else {
            try query("SELECT json FROM pulls WHERE id = ?", ref.trimmingCharacters(in: .whitespaces)).first
        }
        guard let row else { throw StoreError.notFound(ref) }
        return try decode(Pull.self, row)
    }

    public func deletePull(_ ref: String) throws {
        let p = try pull(idOrNumber: ref)
        try transaction { try run("DELETE FROM pulls WHERE id = ?", p.id) }
        Self.removeScreenshot(atPath: p.screenshot, owner: p.id)
    }

    // MARK: Pull sets

    /// Every set, by name, each with its pulls newest first.
    public func pullSets() throws -> [PullSet] { PullSet.group(try pulls()) }

    /// Takes "brutal" or "@brutal". A set with no pulls doesn't exist.
    public func pullSet(_ name: String) throws -> PullSet {
        guard let n = PullSet.name(from: name) else { throw StoreError.invalid("a set name starts with a letter and has only letters, digits and hyphens, at most 32") }
        guard let set = try pullSets().first(where: { $0.name == n }) else { throw StoreError.notFound("@" + n) }
        return set
    }

    /// Puts a pull in a set, making the set if it is new. Adding it twice changes nothing.
    @discardableResult
    public func addPull(_ ref: String, toSet name: String) throws -> Pull {
        guard let n = PullSet.name(from: name) else { throw StoreError.invalid("a set name starts with a letter and has only letters, digits and hyphens, at most 32") }
        return try updatePull(ref) { p in
            var sets = p.sets ?? []
            guard !sets.contains(n) else { return }
            guard sets.count < PullSet.maxSetsPerPull else { throw StoreError.invalid("a pull can be in at most \(PullSet.maxSetsPerPull) sets") }
            sets.append(n)
            p.sets = sets
        }
    }

    @discardableResult
    public func removePull(_ ref: String, fromSet name: String) throws -> Pull {
        let n = PullSet.name(from: name)
        return try updatePull(ref) { p in p.sets = PullSet.names((p.sets ?? []).filter { $0 != n }) }
    }

    /// Takes every pull out of the set. The pulls themselves stay. Returns how many pulls it held.
    @discardableResult
    public func deletePullSet(_ name: String) throws -> Int {
        guard let n = PullSet.name(from: name) else { throw StoreError.invalid("a set name starts with a letter and has only letters, digits and hyphens, at most 32") }
        // One transaction, so another client deleting a member mid-way can't leave the set half removed.
        return try transaction {
            var members = 0
            for row in try query("SELECT json FROM pulls") {
                var p = try decode(Pull.self, row)
                guard (p.sets ?? []).contains(n) else { continue }
                p.sets = PullSet.names((p.sets ?? []).filter { $0 != n })
                try run("UPDATE pulls SET json = ? WHERE id = ?", encode(p), p.id)
                members += 1
            }
            guard members > 0 else { throw StoreError.notFound("@" + n) }
            return members
        }
    }

    private func updatePull(_ ref: String, _ change: (inout Pull) throws -> Void) throws -> Pull {
        try transaction {
            var p = try pullUnlocked(ref)
            try change(&p)
            try run("UPDATE pulls SET json = ? WHERE id = ?", encode(p), p.id)
            return p
        }
    }

    // MARK: Events

    public func events(after sequence: Int, sessionId: String? = nil) throws -> [Event] {
        try locked { try events(unlockedAfter: sequence, sessionId: sessionId) }
    }

    private func events(unlockedAfter sequence: Int, sessionId: String?) throws -> [Event] {
        do {
            let rows = if let sessionId {
                try query("SELECT json FROM events WHERE seq > ? AND session_id = ? ORDER BY seq", sequence, sessionId)
            } else {
                try query("SELECT json FROM events WHERE seq > ? ORDER BY seq", sequence)
            }
            return try rows.map { try decode(Event.self, $0) }
        }
    }

    public func subscribe(_ listener: @escaping @Sendable (Event) -> Void) -> UUID {
        let id = UUID()
        lock.lock(); listeners[id] = listener; lock.unlock()
        return id
    }

    /// Replays events after `sequence`, then streams new ones, with no gap or reordering between the two:
    /// registration and the replay read happen under the same lock, and both go out on the delivery queue.
    public func subscribe(after sequence: Int, sessionId: String? = nil, _ listener: @escaping @Sendable (Event) -> Void) throws -> UUID {
        let id = UUID()
        try locked {
            let missed = try events(unlockedAfter: sequence, sessionId: sessionId)
            listeners[id] = listener
            delivery.async { missed.forEach(listener) }
        }
        return id
    }

    public func unsubscribe(_ id: UUID) {
        lock.lock(); listeners[id] = nil; lock.unlock()
    }

    // MARK: SQLite plumbing (callers hold the lock)

    /// `page` is only used to route a deletion to streams filtered by domain; just its host and port are kept.
    private func appendEvent(_ type: Event.Kind, sessionId: String, payload: Event.Payload, page: URL? = nil, removed: Annotation? = nil) throws {
        try run("INSERT INTO events (session_id, created, json) VALUES (?, ?, '')", sessionId, Date().timeIntervalSince1970)
        let seq = Int(sqlite3_last_insert_rowid(db))
        var event = Event(type: type, timestamp: ISO8601DateFormatter().string(from: Date()), sessionId: sessionId, sequence: seq, payload: payload, host: page?.host, port: page?.port)
        event.removed = removed
        try run("UPDATE events SET json = ? WHERE seq = ?", encode(event), seq)
        unpublished.append(event)
    }

    /// Runs `body` in one SQLite transaction and tells listeners about its events only after it commits.
    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try locked {
            try exec("BEGIN IMMEDIATE")
            unpublished = []
            do {
                let result = try body()
                try exec("COMMIT")
                let events = unpublished, current = Array(listeners.values)
                unpublished = []
                delivery.async { for e in events { current.forEach { $0(e) } } }
                return result
            } catch {
                try? exec("ROLLBACK")
                unpublished = []
                throw error
            }
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    private func encode<T: Encodable>(_ v: T) throws -> String {
        String(decoding: try JSON.encoder.encode(v), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ t: T.Type, _ s: String) throws -> T {
        try JSON.decoder.decode(t, from: Data(s.utf8))
    }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            defer { sqlite3_free(err) }
            throw StoreError.sqlite(err.map { String(cString: $0) } ?? "exec failed")
        }
    }

    private func prepare(_ sql: String, _ args: [Any]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            switch arg {
            case let s as String: sqlite3_bind_text(stmt, idx, s, -1, transient)
            case let d as Double: sqlite3_bind_double(stmt, idx, d)
            case let n as Int: sqlite3_bind_int64(stmt, idx, Int64(n))
            default: sqlite3_bind_null(stmt, idx)
            }
        }
        return stmt
    }

    private func run(_ sql: String, _ args: Any...) throws {
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    private func query(_ sql: String, _ args: Any...) throws -> [String] {
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        var rows: [String] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            rows.append(sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "")
            rc = sqlite3_step(stmt)
        }
        guard rc == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
        return rows
    }
}
