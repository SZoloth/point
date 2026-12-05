import Foundation

/// Renders annotations as text an agent can act on when pasted into a chat.
public enum Markdown {
    public enum Detail: String, CaseIterable, Sendable { case compact, standard, forensic }

    public static func render(_ annotations: [Annotation], detail: Detail = .standard) -> String {
        guard let first = annotations.first else { return "" }
        var out: [String] = []
        let where_ = first.native.map { n in [n.appName, n.windowTitle.map { "“\($0)”" }].compactMap { $0 }.joined(separator: " ") } ?? first.url ?? ""
        out.append("## UI feedback: \(where_)")
        if let url = first.url, first.native?.bundleId != nil, url.hasPrefix("http") { out.append("URL: \(url)") }
        out.append("")
        for (i, a) in annotations.enumerated() {
            out.append(contentsOf: block(a, number: i + 1, detail: detail))
            out.append("")
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    static func block(_ a: Annotation, number: Int, detail: Detail) -> [String] {
        let n = a.native
        let name = n?.label ?? n?.title ?? n?.identifier ?? a.nearbyText.map { String($0.prefix(40)) }
        var head = "### \(number). \(a.element)"
        if let name { head += " “\(name)”" }
        var tags: [String] = []
        if let s = a.severity { tags.append(s.rawValue) }
        if let i = a.intent { tags.append(i.rawValue) }
        if !tags.isEmpty { head += " [\(tags.joined(separator: ", "))]" }

        var lines = [head, "Feedback: \(a.comment)"]
        if let src = a.sourceFile { lines.append("Source: \(src)") }
        if detail == .compact { return lines }

        lines.append("Path: \(a.elementPath)")
        if let id = n?.identifier { lines.append("Identifier: \(id)") }
        if let css = a.cssClasses { lines.append("Classes: \(css)") }
        if let t = a.nearbyText, t != name { lines.append("Nearby text: \(t)") }
        if let sel = a.selectedText { lines.append("Selected text: \(sel)") }
        if let shot = n?.screenshot { lines.append("Screenshot: \(shot)") }
        if detail == .standard { return lines }

        if let b = a.boundingBox { lines.append("Box in window: x \(Int(b.x)), y \(Int(b.y)), \(Int(b.width))×\(Int(b.height)) pt") }
        if let acc = a.accessibility { lines.append("Accessibility: \(acc)") }
        if let v = n?.value { lines.append("Value: \(v)") }
        if let bid = n?.bundleId { lines.append("App: \(bid)\(n?.framework.map { " (\($0))" } ?? "")") }
        if let near = a.nearbyElements { lines.append("Nearby elements: \(near)") }
        if let attrs = a.attributes, !attrs.isEmpty {
            lines.append("Attributes: " + attrs.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
        }
        lines.append("Annotation id: \(a.id)")
        return lines
    }
}
