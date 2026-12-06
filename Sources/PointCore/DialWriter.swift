import Foundation

/// One value changed with Dial, as the page reports it.
public struct DialChange: Codable, Sendable, Equatable {
    public struct Source: Codable, Sendable, Equatable {
        /// "file" for a linked stylesheet, "inline" for a `<style>` in the page's HTML.
        public var kind: String
        public var href: String
        /// For inline sources, the `<style>` element's text exactly as the browser loaded it. Point finds the block
        /// in the HTML file by this text and writes only when it occurs exactly once, so a copy in an attribute,
        /// a script or a template can never be mistaken for the live block.
        public var styleText: String?
        /// When the browser loaded the page, in milliseconds since 1970. An inline block is written only when the
        /// HTML file hasn't changed since, so the text Point searches for is the text actually in the file.
        public var loadedAt: Double?
        public init(kind: String, href: String, styleText: String? = nil, loadedAt: Double? = nil) {
            self.kind = kind
            self.href = href
            self.styleText = styleText
            self.loadedAt = loadedAt
        }
    }

    public var selector: String
    public var source: Source
    public var prop: String
    public var from: String
    public var to: String

    public init(selector: String, source: Source, prop: String, from: String, to: String) {
        self.selector = selector
        self.source = source
        self.prop = prop
        self.from = from
        self.to = to
    }
}

/// What the page reported for the picked element.
public struct DialPick: Decodable, Sendable {
    public struct Prop: Decodable, Hashable, Sendable {
        public var name: String
        public var value: String
        public var number: Double
        public var unit: String
    }
    public struct Rule: Decodable, Identifiable, Sendable {
        public var id: String
        public var selector: String
        public var source: DialChange.Source
        public var props: [Prop]
    }
    public var element: String?
    public var rules: [Rule]?
    public var error: String?
}

/// Writes Dial's changes back into the CSS or HTML file they came from. It edits only when it finds exactly
/// one rule with the selector and exactly one declaration of the property in it; otherwise it leaves the
/// file alone and says why, so a guess never lands in your source.
public enum DialWriter {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notALocalFile(String)
        case styleBlockNotFound
        case changedSincePageLoaded
        case styleBlockNotUnique(Int)
        case ruleNotFound(String)
        case ruleNotUnique(String, Int)
        case propertyNotFound(String, String)
        case propertyNotUnique(String, String)
        case notAllowed(String)
        case changedOnDisk(String, String, String)
        case outsideApprovedFolder(String)

        public var description: String {
            switch self {
            case .notALocalFile(let href): "\(href) isn't a file on this Mac."
            case .changedSincePageLoaded: "The HTML file changed after the page loaded. Reload the page in Chrome, then dial again."
            case .styleBlockNotFound: "The page's <style> block isn't in the file as the browser loaded it. It may have changed since."
            case .styleBlockNotUnique(let n): "The page's <style> block appears \(n) times in the file."
            case .ruleNotFound(let s): "No rule for \(s) in the file."
            case .ruleNotUnique(let s, let n): "\(n) rules for \(s) in the file."
            case .propertyNotFound(let s, let p): "\(s) doesn't set \(p) in the file."
            case .propertyNotUnique(let s, let p): "\(s) sets \(p) more than once."
            case .notAllowed(let what): "Dial doesn't write \(what)."
            case .changedOnDisk(let s, let p, let now): "\(s) \(p) is \(now) in the file now, not what Dial started from."
            case .outsideApprovedFolder(let path): "\(path) isn't in a folder you let Dial write to."

            }
        }
    }

    /// The file a change belongs in: the stylesheet itself, or the HTML page for an inline `<style>`.
    /// Only `.css`, `.html` and `.htm` files.
    public static func path(for source: DialChange.Source) -> String? {
        guard let url = URL(string: source.href), url.isFileURL else { return nil }
        let p = url.standardizedFileURL.path
        guard ["css", "html", "htm"].contains(URL(fileURLWithPath: p).pathExtension.lowercased()) else { return nil }
        return p
    }

    /// The properties Dial offers. The page reports what changed, but a page controls its own JavaScript,
    /// so Point accepts only these properties with a single number as the value.
    public static let properties: Set<String> = [
        "padding", "padding-top", "padding-right", "padding-bottom", "padding-left",
        "margin", "margin-top", "margin-right", "margin-bottom", "margin-left",
        "gap", "row-gap", "column-gap", "border-radius", "border-width",
        "font-size", "line-height", "letter-spacing", "font-weight",
        "width", "max-width", "min-width", "height", "max-height", "min-height",
        "opacity", "top", "right", "bottom", "left", "outline-offset",
    ]

    static let oneNumber = try! NSRegularExpression(pattern: "^(-?\\d*\\.?\\d+)(px|rem|em|%|vh|vw|ch|pt)?$")

    /// A value as number and unit, or nil if it isn't one number. `0` and `0px` are the same length.
    static func number(_ v: String) -> (Double, String)? {
        let t = v.trimmingCharacters(in: .whitespaces)
        let ns = t as NSString
        guard let m = oneNumber.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)),
              let n = Double(ns.substring(with: m.range(at: 1))) else { return nil }
        let unit = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
        return (n, n == 0 && unit == "px" ? "" : unit)
    }

    public static func same(_ a: String, _ b: String) -> Bool {
        guard let x = number(a), let y = number(b) else { return a.trimmingCharacters(in: .whitespaces) == b.trimmingCharacters(in: .whitespaces) }
        return abs(x.0 - y.0) < 0.0001 && x.1 == y.1
    }

    /// Text with every comment replaced by spaces of the same length, so positions still line up with the original.
    static func masked(_ text: String, open: String, close: String) -> String {
        var out = ""
        var cursor = text.startIndex
        while let o = text.range(of: open, range: cursor..<text.endIndex) {
            out += text[cursor..<o.lowerBound]
            let end = text.range(of: close, range: o.upperBound..<text.endIndex)?.upperBound ?? text.endIndex
            // Same UTF-16 length, so NSRange positions in the copy match the original.
            out += String(repeating: " ", count: text[o.lowerBound..<end].utf16.count)
            cursor = end
        }
        out += text[cursor...]
        return out
    }

    /// `text` with one change applied.
    public static func apply(_ c: DialChange, to text: String) throws -> String {
        var blocks: [String: String] = [:]
        return try apply(c, to: text, blocks: &blocks)
    }

    /// `text` with one change applied. `blocks` maps each inline block's text as the browser loaded it to its text
    /// after earlier changes in the same save, so several changes to one block find it again.
    static func apply(_ c: DialChange, to text: String, blocks: inout [String: String]) throws -> String {
        guard properties.contains(c.prop) else { throw Failure.notAllowed(c.prop) }
        guard number(c.to) != nil else { throw Failure.notAllowed("\(c.prop): \(c.to)") }
        guard c.source.kind == "inline" else { return try applyToCSS(c, text) }
        guard let loaded = c.source.styleText, !loaded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.styleBlockNotFound
        }
        let current = blocks[loaded] ?? loaded
        // Only real <style> elements, found the way the browser tokenizes HTML, whose whole text is the loaded text.
        let found = HTMLStyles.ranges(in: text).filter { text[$0] == current }
        guard let range = found.first else { throw Failure.styleBlockNotFound }
        guard found.count == 1 else { throw Failure.styleBlockNotUnique(found.count) }
        let edited = try applyToCSS(c, String(text[range]))
        blocks[loaded] = edited
        return text.replacingCharacters(in: range, with: edited)
    }

    /// Where Dial may write for a page: the approved project folder holding the page itself, as Chrome reports
    /// its address (the page can't change that). Nil for pages that aren't local HTML files in an approved folder,
    /// which Dial can still preview and copy but never writes for.
    public static func scope(document: String, approved: [String]) -> String? {
        guard let url = URL(string: document), url.isFileURL else { return nil }
        let p = url.standardizedFileURL.path
        guard ["html", "htm"].contains(URL(fileURLWithPath: p).pathExtension.lowercased()) else { return nil }
        return approved.first { p.hasPrefix($0 + "/") }
    }

    /// The nearest folder above `path` holding a `.git`, or the file's own folder.
    public static func projectFolder(of path: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String {
        var dir = URL(fileURLWithPath: path).deletingLastPathComponent()
        let own = dir.path
        while dir.path != "/" {
            if exists(dir.appendingPathComponent(".git").path) { return dir.path }
            dir.deleteLastPathComponent()
        }
        return own
    }

    /// `.card  >h2` and `.card > h2` are the same selector; the browser reports the second form.
    static func normalized(_ selector: String) -> String {
        var s = selector.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s*([>+~,])\\s*", with: "$1", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func applyToCSS(_ c: DialChange, _ css: String) throws -> String {
        let want = normalized(c.selector)
        // Each `selector { body }` whose body holds no nested block: plain rules, including ones inside @media.
        // Matching runs on a copy with comments blanked out, so a commented-out rule is never edited.
        let rule = try NSRegularExpression(pattern: "([^{}]+)\\{([^{}]*)\\}")
        let ns = css as NSString
        let plain = masked(css, open: "/*", close: "*/")
        let plainNS = plain as NSString
        let matches = rule.matches(in: plain, range: NSRange(location: 0, length: plainNS.length)).filter { m in
            normalized(plainNS.substring(with: m.range(at: 1))) == want
        }
        guard !matches.isEmpty else { throw Failure.ruleNotFound(c.selector) }
        guard matches.count == 1, let m = matches.first else { throw Failure.ruleNotUnique(c.selector, matches.count) }

        let bodyRange = m.range(at: 2)
        let body = plainNS.substring(with: bodyRange)
        let prop = NSRegularExpression.escapedPattern(for: c.prop)
        // Lookarounds, so the `;` between two declarations can count for both of them.
        let decl = try NSRegularExpression(pattern: "(?:^|(?<=[;\\s]))(\(prop)\\s*:\\s*)([^;!]*?)(\\s*(?:!important)?\\s*)(?=;|$)", options: [.caseInsensitive])
        let bodyNS = body as NSString
        let found = decl.matches(in: body, range: NSRange(location: 0, length: bodyNS.length))
        guard !found.isEmpty else { throw Failure.propertyNotFound(c.selector, c.prop) }
        guard found.count == 1, let d = found.first else { throw Failure.propertyNotUnique(c.selector, c.prop) }
        let current = bodyNS.substring(with: d.range(at: 2))
        // Someone (you, an agent) edited the file after Dial read the page: don't overwrite their value.
        guard same(current, c.from) else { throw Failure.changedOnDisk(c.selector, c.prop, current) }
        let valueRange = NSRange(location: bodyRange.location + d.range(at: 2).location, length: d.range(at: 2).length)
        return ns.replacingCharacters(in: valueRange, with: c.to)
    }

    /// Applies every change, file by file. Returns the files written and the changes it couldn't place.
    /// `allowed` says whether Dial may write to a path (the folders you approved); others are skipped.
    /// `modified` gives a file's last change, for checking inline blocks against when the page loaded.
    public static func write(_ changes: [DialChange], allowed: (String) -> Bool,
                             modified: (String) -> Date? = { (try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate]) as? Date },
                             read: (String) throws -> String = { try String(contentsOfFile: $0, encoding: .utf8) },
                             save: (String, String) throws -> Void = { try $1.write(toFile: $0, atomically: true, encoding: .utf8) })
    -> (written: [String], skipped: [(DialChange, String)]) {
        var skipped: [(DialChange, String)] = []
        var byFile: [String: [DialChange]] = [:]
        var order: [String] = []
        for c in changes {
            guard let p = path(for: c.source) else {
                skipped.append((c, Failure.notALocalFile(c.source.href).description))
                continue
            }
            guard allowed(p) else {
                skipped.append((c, Failure.outsideApprovedFolder(p).description))
                continue
            }
            if byFile[p] == nil { order.append(p) }
            byFile[p, default: []].append(c)
        }
        var written: [String] = []
        for p in order {
            guard var text = try? read(p) else {
                byFile[p]?.forEach { skipped.append(($0, "Couldn't read \(p).")) }
                continue
            }
            var changed = false
            var blocks: [String: String] = [:]
            for c in byFile[p] ?? [] {
                if c.source.kind == "inline" {
                    guard let loaded = c.source.loadedAt, let changedAt = modified(p),
                          changedAt.timeIntervalSince1970 * 1000 <= loaded else {
                        skipped.append((c, Failure.changedSincePageLoaded.description))
                        continue
                    }
                }
                do {
                    text = try apply(c, to: text, blocks: &blocks)
                    changed = true
                } catch {
                    skipped.append((c, "\(error)"))
                }
            }
            if changed {
                do {
                    try save(p, text)
                    written.append(p)
                } catch {
                    byFile[p]?.forEach { skipped.append(($0, "Couldn't save \(p): \(error.localizedDescription)")) }
                }
            }
        }
        return (written, skipped)
    }

    /// The changes as Markdown, for an agent or for the clipboard when Point couldn't write them.
    public static func markdown(_ changes: [DialChange]) -> String {
        var lines = ["## Dial changes", ""]
        for c in changes {
            let file = path(for: c.source).map { URL(fileURLWithPath: $0).lastPathComponent } ?? c.source.href
            lines.append("- `\(c.selector)` in \(file): `\(c.prop)` \(c.from) → \(c.to)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Finds `<style>` elements in HTML source the way a browser's tokenizer does, keeping source positions: comments,
/// doctypes and closing tags are skipped, attribute values are read with their quotes, and the contents of raw-text
/// elements (script, style, textarea and the like) run to their own closing tag, so a `<style>` written inside a
/// comment, an attribute or a script is never mistaken for a real one. A `<style>` inside a `<template>` is inert
/// until a script copies it out, so it is left out: Point never writes there.
enum HTMLStyles {
    static let rawText: Set<String> = ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript"]

    /// The text of each `<style>` element, in source order.
    static func ranges(in html: String) -> [Range<String.Index>] {
        let s = Array(html.unicodeScalars)
        var offsets: [String.Index] = []
        offsets.reserveCapacity(s.count + 1)
        var idx = html.unicodeScalars.startIndex
        for _ in s { offsets.append(idx); idx = html.unicodeScalars.index(after: idx) }
        offsets.append(html.unicodeScalars.endIndex)

        func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}" }
        func isLetter(_ c: Unicode.Scalar) -> Bool { (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") }
        func starts(_ p: String, at i: Int, caseless: Bool = false) -> Bool {
            let q = Array(p.unicodeScalars)
            guard i + q.count <= s.count else { return false }
            for k in 0..<q.count {
                let a = s[i + k], b = q[k]
                if caseless ? String(a).lowercased() != String(b).lowercased() : a != b { return false }
            }
            return true
        }
        func find(_ p: String, from i: Int) -> Int? {
            var j = i
            while j < s.count { if starts(p, at: j) { return j }; j += 1 }
            return nil
        }

        var out: [Range<String.Index>] = []
        var templates = 0
        var i = 0
        while i < s.count {
            guard s[i] == "<" else { i += 1; continue }
            if starts("<!--", at: i) {
                // A comment ends at the first "-->"; "<!-->" and "<!--->" end at once.
                if starts("<!-->", at: i) { i += 5; continue }
                if starts("<!--->", at: i) { i += 6; continue }
                i = (find("-->", from: i + 4).map { $0 + 3 }) ?? s.count
                continue
            }
            if starts("</", at: i), i + 2 < s.count, isLetter(s[i + 2]) {
                var j = i + 2
                var name = ""
                while j < s.count, !isSpace(s[j]), s[j] != "/", s[j] != ">" { name.append(Character(s[j])); j += 1 }
                if name.lowercased() == "template" { templates = max(0, templates - 1) }
                i = (find(">", from: j).map { $0 + 1 }) ?? s.count
                continue
            }
            if starts("<!", at: i) || starts("<?", at: i) {
                i = (find(">", from: i + 1).map { $0 + 1 }) ?? s.count
                continue
            }
            guard i + 1 < s.count, isLetter(s[i + 1]) else { i += 1; continue }
            // Tag name.
            var j = i + 1
            var name = ""
            while j < s.count, !isSpace(s[j]), s[j] != "/", s[j] != ">" { name.append(Character(s[j])); j += 1 }
            name = name.lowercased()
            // Attributes, honouring quotes, until the tag's ">".
            while j < s.count, s[j] != ">" {
                if isSpace(s[j]) || s[j] == "/" { j += 1; continue }
                // Attribute name: its first character may be "=".
                j += 1
                while j < s.count, !isSpace(s[j]), s[j] != "/", s[j] != ">", s[j] != "=" { j += 1 }
                while j < s.count, isSpace(s[j]) { j += 1 }
                guard j < s.count, s[j] == "=" else { continue }
                j += 1
                while j < s.count, isSpace(s[j]) { j += 1 }
                guard j < s.count else { break }
                if s[j] == "\"" || s[j] == "'" {
                    let quote = s[j]
                    j += 1
                    while j < s.count, s[j] != quote { j += 1 }
                    j += 1
                } else {
                    while j < s.count, !isSpace(s[j]), s[j] != ">" { j += 1 }
                }
            }
            guard j < s.count else { break }
            let contentStart = j + 1
            i = contentStart
            if name == "template" { templates += 1 }
            guard rawText.contains(name) else { continue }
            // Raw text runs to "</name" followed by a space, "/" or ">".
            var k = contentStart
            var close: Int?
            while let c = find("</", from: k) {
                let end = c + 2 + name.unicodeScalars.count
                if starts("</" + name, at: c, caseless: true), end >= s.count || isSpace(s[end]) || s[end] == "/" || s[end] == ">" { close = c; break }
                k = c + 2
            }
            let stop = close ?? s.count
            if name == "style", templates == 0 { out.append(offsets[contentStart]..<offsets[stop]) }
            i = close.map { (find(">", from: $0).map { $0 + 1 }) ?? s.count } ?? s.count
        }
        return out
    }
}
