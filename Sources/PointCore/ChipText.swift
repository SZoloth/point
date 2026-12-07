/// The hover chip shortens a long name itself: Core Animation's own truncation draws nothing once the text overflows.
public enum ChipText {
    /// The longest "start…end" form of `name` that `fits` accepts, keeping a little more of the start, where names
    /// usually say what the thing is. `name` itself when it fits; "…" when nothing else does.
    public static func middleTruncated(_ name: String, fits: (String) -> Bool) -> String {
        if fits(name) { return name }
        let chars = Array(name)
        func cut(_ keep: Int) -> String {
            let head = (keep + 1) / 2, tail = keep - head
            return String(chars.prefix(head)) + "…" + String(chars.suffix(tail))
        }
        var lo = 0, hi = chars.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if fits(cut(mid)) { lo = mid } else { hi = mid - 1 }
        }
        return lo == 0 ? "…" : cut(lo)
    }
}
