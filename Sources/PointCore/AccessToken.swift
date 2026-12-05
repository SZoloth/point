import Foundation
import Security

/// The credential every local HTTP request except `/health` must carry: `Authorization: Bearer <token>`.
/// The server keeps one random token per store, in a file only its owner can read, and every Point
/// client on this Mac (the MCP server, the CLI) reads the same file.
public enum AccessToken {
    public static let fileName = "token"

    /// The token file can't be used. The description says which file and what to do about it.
    public struct Failure: Error, CustomStringConvertible {
        public let file: String
        public let reason: String
        public var summary: String { "\(file) \(reason)" }
        public var advice: String { "Delete it, or set POINT_TOKEN to use your own token." }
        public var description: String { "\(summary). \(advice)" }
    }

    /// 32 random bytes as 64 hex characters.
    public static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            // Only fails if the system has no randomness; never fall back to a guessable token.
            fatalError("no secure random bytes available")
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func isWellFormed(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// Returns the token stored in `directory`, creating it (mode 0600) on first use.
    /// Two processes starting together agree on one token: the file appears whole, or not at all.
    public static func loadOrCreate(in directory: URL) throws -> String {
        try loadOrCreate(file: directory.appendingPathComponent(fileName))
    }

    public static func loadOrCreate(file: URL) throws -> String {
        if let existing = read(file) {
            Private.restrictFile(file.path)
            return existing
        }
        let token = generate()
        let temp = URL(fileURLWithPath: file.path + ".\(getpid()).tmp")
        defer { unlink(temp.path) }
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { throw Failure(file: file.path, reason: "can't be created") }
        let written = Array(token.utf8).withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == token.utf8.count else { throw Failure(file: file.path, reason: "can't be written") }
        if link(temp.path, file.path) == 0 { return token }
        // Someone else created it first; use theirs. Never overwrite a file that isn't a Point token.
        if let existing = read(file) { return existing }
        throw Failure(file: file.path, reason: "exists but isn't a Point token")
    }

    static func read(_ file: URL) -> String? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return isWellFormed(t) ? t : nil
    }

    /// The token a client on this Mac should send: `POINT_TOKEN` if set, otherwise the token file
    /// beside the store (`POINT_STORE` moves both). Read on every call, so a client started before the app still works.
    public static func forClient(environment: [String: String] = ProcessInfo.processInfo.environment, includingFile: Bool = true) -> String? {
        if let t = environment["POINT_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        guard includingFile else { return nil }
        return (try? String(contentsOf: Store.tokenFile(environment: environment), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Compares without stopping at the first difference, so response time doesn't reveal how much of a guess was right.
    public static func matches(_ given: String?, _ expected: String) -> Bool {
        let a = Array((given ?? "").utf8), b = Array(expected.utf8)
        var diff = UInt8(truncatingIfNeeded: a.count ^ b.count)
        for i in 0..<max(a.count, b.count) {
            diff |= (i < a.count ? a[i] : 0) ^ (i < b.count ? b[i] : 0)
        }
        return diff == 0 && !b.isEmpty
    }

    /// The token in an `Authorization: Bearer <token>` header value.
    public static func bearer(_ header: String?) -> String? {
        guard let header else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        return parts[1].trimmingCharacters(in: .whitespaces)
    }
}

/// Owner-only permissions for everything Point writes: the folder, the database, the token, screenshots.
public enum Private {
    public static func restrictFile(_ path: String) {
        chmod(path, 0o600)
    }

    /// Creates `url` if missing and sets it to 0700, so a store from an earlier version is tightened too.
    public static func restrictDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(url.path, 0o700)
    }
}

/// Quotes a string as one literal shell argument: single quotes, with embedded ones written as '\''.
public enum Shell {
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
