import SwiftUI

public extension View {
    /// Tags this view with the file and line that created it, so a note pinned to it with Point
    /// carries the exact source location. Only active in debug builds; release builds keep `id` alone.
    ///
    ///     Button("Save") { save() }
    ///         .point()
    ///     Text(title)
    ///         .point("title")
    func point(_ id: String? = nil, file: String = #filePath, line: Int = #line) -> some View {
        #if DEBUG
        accessibilityIdentifier("\(id ?? "")@\(file):\(line)")
        #else
        modifier(OptionalIdentifier(id: id))
        #endif
    }
}

struct OptionalIdentifier: ViewModifier {
    let id: String?

    func body(content: Content) -> some View {
        if let id { content.accessibilityIdentifier(id) } else { content }
    }
}
