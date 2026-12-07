import Foundation

/// What a selection saves.
public enum SelectionChoice: String, CaseIterable, Sendable {
    case point, pull, both

    /// Saves a note for your agent.
    public var savesNote: Bool { self != .pull }
    /// Saves a reference.
    public var savesPull: Bool { self != .point }

    /// Tab before the click: point <-> pull. Both stays both.
    public func flipped() -> SelectionChoice {
        switch self {
        case .point: .pull
        case .pull: .point
        case .both: .both
        }
    }
}

/// Point's guess for what you are hovering. Your own work gets Point; anything else gets Pull.
public enum SelectionGuess {
    private static let localHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "0.0.0.0"]
    private static let localSuffixes = [".localhost", ".test"]

    /// http(s) pages on localhost, 127.0.0.1, [::1], 0.0.0.0, *.localhost or *.test, and file:// pages. Anything else is not local.
    public static func isLocalDevURL(_ url: String?) -> Bool {
        guard let url, let parsed = URL(string: url) else { return false }
        let scheme = parsed.scheme?.lowercased()
        if scheme == "file" { return true }
        // Point gives a native app's window an app:// address; its bundle id must not read as a website.
        guard scheme == "http" || scheme == "https", var host = parsed.host?.lowercased() else { return false }
        if host.hasSuffix(".") { host.removeLast() }
        return localHosts.contains(host) || localSuffixes.contains { host.hasSuffix($0) }
    }

    /// Where builds land: Xcode (its own DerivedData, or any -derivedDataPath), SwiftPM, Rust and Tauri, and Electron
    /// run from a project.
    static let localBuildMarks = ["/DerivedData/", "/.build/", "/Build/Products/", "/target/debug/", "/target/release/",
                                  "/node_modules/electron/dist/"]

    /// An app run from a local build: its bundle sits in one of the folders above.
    public static func isLocalBuild(bundlePath: String?) -> Bool {
        guard let bundlePath else { return false }
        return localBuildMarks.contains { bundlePath.contains($0) }
    }

    /// Point if any signal says it is your own work, otherwise Pull. Never Both.
    public static func choice(pageURL: String?, bundlePath: String?, hasSourceTag: Bool, pointedAtBefore: Bool) -> SelectionChoice {
        hasSourceTag || pointedAtBefore || isLocalDevURL(pageURL) || isLocalBuild(bundlePath: bundlePath) ? .point : .pull
    }
}
