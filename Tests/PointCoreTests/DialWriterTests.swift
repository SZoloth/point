import Foundation
import Testing
@testable import PointCore

/// `inline` is the `<style>` block's text as the browser loaded it; nil for a stylesheet file.
private func change(_ selector: String, _ prop: String, _ from: String, _ to: String, inline: String? = nil) -> DialChange {
    DialChange(selector: selector, source: .init(kind: inline == nil ? "file" : "inline", href: "file:///site/a.css", styleText: inline,
                                                 loadedAt: inline == nil ? nil : 2_000_000_000_000),
               prop: prop, from: from, to: to)
}

@Suite struct DialWriterTests {
    let css = """
    /* cards */
    .card { padding: 12px; border-radius: 8px; padding-top: 4px; }
    .card  >h2 {
      font-size: 20px !important;
      margin: 0;
    }
    @media (max-width: 600px) { .hero { gap: 10px; } }
    """

    @Test func changesOneValueAndNothingElse() throws {
        let out = try DialWriter.apply(change(".card", "padding", "12px", "16px"), to: css)
        #expect(out.contains(".card { padding: 16px; border-radius: 8px; padding-top: 4px; }"))
        #expect(out.replacingOccurrences(of: "padding: 16px", with: "padding: 12px") == css)
    }

    @Test func matchesTheBrowsersSelectorSpellingAndKeepsImportant() throws {
        let out = try DialWriter.apply(change(".card > h2", "font-size", "20px", "24px"), to: css)
        #expect(out.contains("font-size: 24px !important;"))
    }

    @Test func findsRulesInsideMediaQueries() throws {
        let out = try DialWriter.apply(change(".hero", "gap", "10px", "14px"), to: css)
        #expect(out.contains("{ .hero { gap: 14px; } }"))
    }

    @Test func refusesToGuess() {
        #expect(throws: DialWriter.Failure.ruleNotFound(".missing")) { try DialWriter.apply(change(".missing", "gap", "1px", "2px"), to: css) }
        #expect(throws: DialWriter.Failure.ruleNotUnique(".a", 2)) { try DialWriter.apply(change(".a", "gap", "1px", "2px"), to: ".a{gap:1px}.a{gap:3px}") }
        #expect(throws: DialWriter.Failure.propertyNotFound(".card", "gap")) { try DialWriter.apply(change(".card", "gap", "1px", "2px"), to: css) }
        #expect(throws: DialWriter.Failure.propertyNotUnique(".a", "gap")) { try DialWriter.apply(change(".a", "gap", "1px", "2px"), to: ".a{gap:1px;gap:2px}") }
    }

    @Test func editsTheRightInlineStyleBlock() throws {
        let html = "<style>.a{gap:1px}</style><p>.a{gap:1px}</p><STYLE media=x>.a{gap:5px}</STYLE>"
        let out = try DialWriter.apply(change(".a", "gap", "5px", "9px", inline: ".a{gap:5px}"), to: html)
        #expect(out == "<style>.a{gap:1px}</style><p>.a{gap:1px}</p><STYLE media=x>.a{gap:9px}</STYLE>")
    }

    @Test func writesFilesAndReportsWhatItCouldntPlace() {
        var files = ["/site/a.css": ".card{padding:12px}"]
        let remote = DialChange(selector: ".x", source: .init(kind: "file", href: "https://example.com/a.css"), prop: "gap", from: "1px", to: "2px")
        let result = DialWriter.write([change(".card", "padding", "12px", "20px"), change(".nope", "gap", "1px", "2px"), remote],
                                      allowed: { $0.hasPrefix("/site/") }, read: { files[$0] ?? "" }, save: { files[$0] = $1 })
        #expect(result.written == ["/site/a.css"])
        #expect(files["/site/a.css"] == ".card{padding:20px}")
        #expect(result.skipped.count == 2)
    }

    @Test func neverOverwritesAValueChangedSinceDialRead() {
        #expect(throws: DialWriter.Failure.changedOnDisk(".card", "padding", "24px")) {
            try DialWriter.apply(change(".card", "padding", "12px", "16px"), to: ".card { padding: 24px; }")
        }
        // 0 and 0px are the same starting value.
        #expect((try? DialWriter.apply(change(".a", "margin", "0px", "4px"), to: ".a{margin:0}")) == ".a{margin:4px}")
    }

    @Test func skipsCommentedOutRulesAndStyleBlocks() throws {
        let css = "/* .card { padding: 12px; } */\n.card { padding: 12px; }"
        #expect(try DialWriter.apply(change(".card", "padding", "12px", "16px"), to: css) == "/* .card { padding: 12px; } */\n.card { padding: 16px; }")
    }

    @Test func writesOnlyAllowedPropertiesValuesAndFiles() {
        #expect(throws: DialWriter.Failure.notAllowed("color")) { try DialWriter.apply(change(".card", "color", "red", "blue"), to: css) }
        #expect(throws: DialWriter.Failure.notAllowed("padding: 1px; color: red")) {
            try DialWriter.apply(change(".card", "padding", "12px", "1px; color: red"), to: css)
        }
        #expect(DialWriter.path(for: .init(kind: "file", href: "file:///Users/me/.zshrc")) == nil)
        var saved = false
        let r = DialWriter.write([change(".card", "padding", "12px", "16px")], allowed: { _ in false }, read: { _ in css }, save: { _, _ in saved = true })
        #expect(!saved && r.skipped.count == 1)
    }

    @Test func editsOnlyTheLiveBlockWhenCopiesSitInCommentsScriptsOrAttributes() throws {
        let live = "<style>.a{gap:1px}</style>"
        for copy in ["<!-- <style>.a{gap:1px}</style> -->",
                     "<script>const s = '<style>.a{gap:1px}</style>';</script>",
                     "<script-example code=\"<style>.a{gap:1px}</style>\"></script-example><script>x</script>"] {
            let out = try DialWriter.apply(change(".a", "gap", "1px", "2px", inline: ".a{gap:1px}"), to: copy + live)
            #expect(out == copy + "<style>.a{gap:2px}</style>")
        }
    }

    @Test func neverWritesIntoATemplate() {
        // A script copied the template's CSS into a live stylesheet; the template holds the only matching text.
        var files = ["/site/a.css": "<template><style>.a{gap:1px}</style></template><style>.b{gap:9px}</style>"]
        let original = files["/site/a.css"]
        let r = DialWriter.write([change(".a", "gap", "1px", "2px", inline: ".a{gap:1px}")], allowed: { _ in true },
                                 modified: { _ in Date(timeIntervalSince1970: 1_000_000_000) }, read: { files[$0] ?? "" }, save: { files[$0] = $1 })
        #expect(r.written.isEmpty && r.skipped.count == 1)
        #expect(files["/site/a.css"] == original)
    }

    @Test func refusesWhenTwoStyleElementsHoldTheSameText() {
        let html = "<style>.a{gap:1px}</style><div></div><style>.a{gap:1px}</style>"
        #expect(throws: DialWriter.Failure.styleBlockNotUnique(2)) {
            try DialWriter.apply(change(".a", "gap", "1px", "2px", inline: ".a{gap:1px}"), to: html)
        }
    }

    @Test func refusesWhenTheBlockChangedSinceTheBrowserLoadedIt() {
        #expect(throws: DialWriter.Failure.styleBlockNotFound) {
            try DialWriter.apply(change(".a", "gap", "1px", "2px", inline: ".a{gap:1px}"), to: "<style>.a{gap:1px; }</style>")
        }
        #expect(throws: DialWriter.Failure.styleBlockNotFound) {
            try DialWriter.apply(change(".a", "gap", "1px", "2px", inline: ""), to: "<style></style>")
        }
    }

    @Test func writesOnlyTextThatSitsInsideStyleTags() throws {
        // The live block changed on disk; the old CSS survives only in a paragraph and an attribute.
        let html = "<p>.a{gap:1px}</p><x-y code=\".a{gap:1px}\"></x-y><style>.a{gap:3px}</style>"
        #expect(throws: DialWriter.Failure.styleBlockNotFound) {
            try DialWriter.apply(change(".a", "gap", "1px", "2px", inline: ".a{gap:1px}"), to: html)
        }
        #expect(try DialWriter.apply(change(".a", "gap", "1px", "2px", inline: ".a{gap:1px}"), to: "<STYLE media=\"x\">.a{gap:1px}</STYLE >")
                == "<STYLE media=\"x\">.a{gap:2px}</STYLE >")
    }

    @Test func neverEditsAStaleCopyInAComment() {
        // The live rule changed on disk; the old block survives only inside a comment.
        let html = "<!-- <style>.a{gap:1px}</style> --><style>.a{gap:3px}</style>"
        #expect(throws: DialWriter.Failure.styleBlockNotFound) {
            try DialWriter.apply(change(".a", "gap", "1px", "2px", inline: ".a{gap:1px}"), to: html)
        }
    }

    @Test func findsStyleElementsLikeABrowser() {
        func styles(_ html: String) -> [String] { HTMLStyles.ranges(in: html).map { String(html[$0]) } }
        #expect(styles("<STYLE media='a>b'>x</STYLE >") == ["x"])
        #expect(styles("<!-- <style>no</style> --><style>yes</style>") == ["yes"])
        #expect(styles("<!--><style>yes</style>") == ["yes"])
        #expect(styles("<p title=\"<style>no</style>\"></p>") == [])
        #expect(styles("<script>'<style>no</style>'</script><style>yes</style>") == ["yes"])
        #expect(styles("<script-example code=\"<style>no</style>\"></script-example><script>x</script>") == [])
        #expect(styles("<textarea><style>no</style></textarea>") == [])
        #expect(styles("<style>a</styles>b</style>") == ["a</styles>b"])
        #expect(styles("<template><style>t</style></template><style>live</style>") == ["live"])
        #expect(styles("<template><template></template><style>t</style></TEMPLATE ><style>live</style>") == ["live"])
        #expect(styles("<style>é{}</style>") == ["é{}"])
    }

    @Test func refusesInlineWritesWhenTheFileChangedAfterThePageLoaded() {
        var files = ["/site/a.css": "<style>.a{gap:1px}</style>"]
        let c = change(".a", "gap", "1px", "2px", inline: ".a{gap:1px}") // loaded at 2_000_000_000_000 ms
        let later = DialWriter.write([c], allowed: { _ in true }, modified: { _ in Date(timeIntervalSince1970: 2_000_000_005) },
                                     read: { files[$0] ?? "" }, save: { files[$0] = $1 })
        #expect(later.written.isEmpty && later.skipped.first?.1 == DialWriter.Failure.changedSincePageLoaded.description)
        let earlier = DialWriter.write([c], allowed: { _ in true }, modified: { _ in Date(timeIntervalSince1970: 1_999_999_999) },
                                       read: { files[$0] ?? "" }, save: { files[$0] = $1 })
        #expect(earlier.skipped.isEmpty && files["/site/a.css"] == "<style>.a{gap:2px}</style>")
    }

    @Test func savesSeveralChangesToOneBlock() {
        var files = ["/site/a.css": "<style>.a{gap:1px;padding:4px}</style>"]
        let block = ".a{gap:1px;padding:4px}"
        let r = DialWriter.write([change(".a", "gap", "1px", "2px", inline: block), change(".a", "padding", "4px", "8px", inline: block)],
                                 allowed: { _ in true }, modified: { _ in Date(timeIntervalSince1970: 1_000_000_000) }, read: { files[$0] ?? "" }, save: { files[$0] = $1 })
        #expect(r.skipped.isEmpty)
        #expect(files["/site/a.css"] == "<style>.a{gap:2px;padding:8px}</style>")
    }

    @Test func writesOnlyForLocalPagesInAnApprovedProject() {
        let approved = ["/Users/me/site"]
        #expect(DialWriter.scope(document: "file:///Users/me/site/work/index.html", approved: approved) == "/Users/me/site")
        #expect(DialWriter.scope(document: "file:///Users/me/other/index.html", approved: approved) == nil)
        #expect(DialWriter.scope(document: "https://evil.example/index.html", approved: approved) == nil)
        #expect(DialWriter.scope(document: "file:///Users/me/site/../.ssh/x.html", approved: approved) == nil)
        #expect(DialWriter.scope(document: "file:///Users/me/sitesteal/index.html", approved: approved) == nil)
    }

    @Test func projectIsTheGitRepositoryAboveThePage() {
        #expect(DialWriter.projectFolder(of: "/Users/me/site/work/index.html", exists: { $0 == "/Users/me/site/.git" }) == "/Users/me/site")
        #expect(DialWriter.projectFolder(of: "/Users/me/loose/index.html", exists: { _ in false }) == "/Users/me/loose")
    }

    @Test func describesChangesForAnAgent() {
        #expect(DialWriter.markdown([change(".card", "padding", "12px", "16px")]).contains("- `.card` in a.css: `padding` 12px → 16px"))
    }
}

@Suite struct DialRoundTripTests {
    // Captured from dial.js in Chrome for Testing: picked the card's heading, stepped out to the card,
    // dragged .card padding to 20px and the heading's font-size to 28px.
    let captured = #"{"pick": {"element": "div#c", "box": {"x": 40, "y": 40, "width": 1200, "height": 74}, "rules": [{"id": "0.1", "selector": ".card", "source": {"kind": "inline", "href": "file:///site/index.html", "styleText": "\nbody { font-family: -apple-system; margin: 40px; }\n.card { padding: 12px; border-radius: 8px; background: #eef; gap: 10px; display: flex; }\n.card h2 { font-size: 20px; margin: 0; }\n", "loadedAt": 1796531269444.5}, "props": [{"name": "padding", "value": "12px", "number": 12, "unit": "px"}, {"name": "gap", "value": "10px", "number": 10, "unit": "px"}, {"name": "border-radius", "value": "8px", "number": 8, "unit": "px"}]}]}, "changes": [{"ruleId": "0.1", "selector": ".card", "source": {"kind": "inline", "href": "file:///site/index.html", "styleText": "\nbody { font-family: -apple-system; margin: 40px; }\n.card { padding: 12px; border-radius: 8px; background: #eef; gap: 10px; display: flex; }\n.card h2 { font-size: 20px; margin: 0; }\n", "loadedAt": 1796531269444.5}, "prop": "padding", "from": "12px", "to": "20px"}, {"ruleId": "0.2", "selector": ".card h2", "source": {"kind": "inline", "href": "file:///site/index.html", "styleText": "\nbody { font-family: -apple-system; margin: 40px; }\n.card { padding: 12px; border-radius: 8px; background: #eef; gap: 10px; display: flex; }\n.card h2 { font-size: 20px; margin: 0; }\n", "loadedAt": 1796531269444.5}, "prop": "font-size", "from": "20px", "to": "28px"}]}"#
    let page = #"""
<!doctype html><html><head><style>
body { font-family: -apple-system; margin: 40px; }
.card { padding: 12px; border-radius: 8px; background: #eef; gap: 10px; display: flex; }
.card h2 { font-size: 20px; margin: 0; }
</style></head><body><div class="card" id="c"><h2>Hello</h2><p>World</p></div></body></html>
"""#

    @Test func whatThePageSendsWritesIntoThePage() throws {
        struct Capture: Decodable { var pick: DialPick; var changes: [DialChange] }
        let c = try JSONDecoder().decode(Capture.self, from: Data(captured.utf8))
        #expect(c.pick.element == "div#c")
        #expect(c.pick.rules?.first?.props.map(\.name) == ["padding", "gap", "border-radius"])
        var files = ["/site/index.html": page]
        let result = DialWriter.write(c.changes, allowed: { _ in true }, modified: { _ in Date(timeIntervalSince1970: 1_000_000_000) }, read: { files[$0] ?? "" }, save: { files[$0] = $1 })
        #expect(result.skipped.isEmpty)
        let out = try #require(files["/site/index.html"])
        #expect(out.contains(".card { padding: 20px; border-radius: 8px;"))
        #expect(out.contains(".card h2 { font-size: 28px; margin: 0; }"))
        #expect(out.replacingOccurrences(of: "padding: 20px", with: "padding: 12px").replacingOccurrences(of: "font-size: 28px", with: "font-size: 20px") == page)
    }
}
