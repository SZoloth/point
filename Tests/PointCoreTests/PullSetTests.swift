import Foundation
import Testing
@testable import PointCore
@testable import PointMCP
@testable import PointServer

@Suite struct PullSetNameTests {
    @Test func namesAreLowercaseWordsThatStartWithALetter() {
        #expect(PullSet.name(from: "@Brutal") == "brutal")
        #expect(PullSet.name(from: " dark-mode2 ") == "dark-mode2")
        #expect(PullSet.name(from: "3d") == nil)
        #expect(PullSet.name(from: "@") == nil)
        #expect(PullSet.name(from: "a b") == nil)
        #expect(PullSet.name(from: "../etc") == nil)
        #expect(PullSet.name(from: "café") == nil)
        #expect(PullSet.name(from: String(repeating: "a", count: 33)) == nil)
        #expect(PullSet.names(["@A", "a", "bad name", "b"]) == ["a", "b"])
        #expect(PullSet.names(["!!"]) == nil)
    }

    @Test func mentionsSkipEmailAddresses() {
        #expect(PullSet.mentions(in: "make it like @brutal and @Dark, not @brutal") == ["brutal", "dark"])
        #expect(PullSet.mentions(in: "mail me@site.com or @3d").isEmpty)
        #expect(PullSet.mentions(in: "(@quiet)") == ["quiet"])
        #expect(PullSet.mentions(in: "ask josé@example.com").isEmpty)
        #expect(PullSet.mentions(in: "see https://example.com/@designer").isEmpty)
    }

    @Test func removingAMentionTakesOutExactlyThatSet() {
        #expect(PullSet.removing("dark", from: "like @dark, especially the contrast") == "like , especially the contrast")
        #expect(PullSet.mentions(in: PullSet.removing("dark", from: "@dark @Dark @darker")) == ["darker"])
        #expect(PullSet.removing("dark", from: "mail me@dark.com") == "mail me@dark.com")
    }

    @Test func theCardLineSplitsIntoIntentAndSets() {
        let t = PullSet.splitIntent("@brutal the  heavy type @dark")
        #expect(t.intent == "the heavy type" && t.sets == ["brutal", "dark"])
        #expect(PullSet.splitIntent("@brutal").intent == nil)
        #expect(PullSet.splitIntent("  just nice  ").intent == "just nice")
        #expect(PullSet.splitIntent("ask me@site.com").intent == "ask me@site.com")
        #expect(PullSet.splitIntent("").intent == nil)
        let many = PullSet.splitIntent((1...17).map { "@s\($0)" }.joined(separator: " "))
        #expect(many.sets.count == 16 && many.intent == "@s17")
        let url = PullSet.splitIntent("the grid on https://example.com/@designer @brutal")
        #expect(url.intent == "the grid on https://example.com/@designer" && url.sets == ["brutal"])
        let paren = PullSet.splitIntent("see https://example.com/search?q=(@designer) @brutal")
        #expect(paren.intent == "see https://example.com/search?q=(@designer)" && paren.sets == ["brutal"])
        #expect(PullSet.mentions(in: "write to (@mail) not mailto:me@x.com") == ["mail"])
        let encoded = "https://example.com/search?q=(@designer%29&sort=recent"
        let e = PullSet.splitIntent("\(encoded) @brutal")
        #expect(e.intent == encoded && e.sets == ["brutal"])
        #expect(PullSet.mentions(in: "x@y @a@b @ok. “@quoted”") == ["ok", "quoted"])
    }

    @Test func aClientCannotSendBadSetNames() throws {
        let body = #"{"label":"x","appName":"x","screenFrame":{"x":0,"y":0,"width":1,"height":1},"sets":["@Ok","../no","ok","x y"]}"#
        let p = try JSON.decoder.decode(Pull.self, from: Data(body.utf8))
        #expect(p.sets == ["ok"])
    }
}

@Suite struct PullSetStoreTests {
    let store = try! Store(path: ":memory:")

    func add(_ label: String, sets: [String]? = nil, palette: [Swatch] = []) throws -> Pull {
        var p = samplePull(label)
        p.sets = sets
        p.palette = palette
        return try store.addPull(p)
    }

    @Test func setsComeFromThePullsInThem() throws {
        let a = try add("A", sets: ["@Brutal"])
        let b = try add("B")
        #expect(a.sets == ["brutal"])
        try store.addPull("\(b.number)", toSet: "brutal")
        try store.addPull("Pull \(b.number)", toSet: "brutal")
        let set = try store.pullSet("@brutal")
        #expect(set.pulls.map(\.id) == [b.id, a.id])
        #expect(try store.pullSets().map(\.name) == ["brutal"])

        try store.removePull(a.id, fromSet: "brutal")
        #expect(try store.pullSet("brutal").pulls.map(\.id) == [b.id])
        try store.deletePull(b.id)
        #expect(throws: StoreError.self) { try store.pullSet("brutal") }
    }

    @Test func deletingASetKeepsItsPulls() throws {
        let a = try add("A", sets: ["one", "two"])
        #expect(try store.deletePullSet("one") == 1)
        #expect(throws: StoreError.self) { try store.deletePullSet("one") }
        #expect(try store.pull(idOrNumber: a.id).sets == ["two"])
        #expect(try store.pulls().count == 1)
    }

    @Test func badNamesAndTooManySetsAreRefused() throws {
        let a = try add("A", sets: (1...16).map { "s\($0)" })
        #expect(throws: StoreError.self) { try store.addPull(a.id, toSet: "s17") }
        #expect(throws: StoreError.self) { try store.addPull(a.id, toSet: "no way") }
        #expect(throws: StoreError.self) { try store.addPull("Pull 99", toSet: "fine") }
    }

    @Test func theSharedPaletteRanksColoursInMorePullsFirst() throws {
        _ = try add("A", sets: ["s"], palette: [Swatch(hex: "#101010", share: 0.2), Swatch(hex: "#FF0000", share: 0.8)])
        _ = try add("B", sets: ["s"], palette: [Swatch(hex: "#111111", share: 0.4), Swatch(hex: "#0000FF", share: 0.6)])
        let shared = try store.pullSet("s").sharedPalette
        #expect(shared.first?.pulls == 2)
        #expect(abs((shared.first?.share ?? 0) - 0.3) < 0.001)
        #expect(shared.count == 3)
    }

    @Test func coloursOnEitherSideOfARoundingLineStillMerge() throws {
        _ = try add("A", sets: ["t"], palette: [Swatch(hex: "#171717", share: 0.9)])
        _ = try add("B", sets: ["t"], palette: [Swatch(hex: "#181818", share: 0.9)])
        let shared = try store.pullSet("t").sharedPalette
        #expect(shared.count == 1 && shared.first?.pulls == 2)
    }
}

@Suite struct PullSetMarkdownTests {
    @Test func aSetRendersAsOneLook() {
        var a = samplePull("Safari · Card"); a.number = 3; a.sets = ["brutal"]; a.intent = "the thick border"
        var b = samplePull("Figma · region"); b.number = 5; b.sets = ["brutal"]; b.intent = nil
        let md = Markdown.renderSet(PullSet(name: "brutal", pulls: [b, a]))
        #expect(md.hasPrefix("# Reference set, not a bug: @brutal · 2 pulls"))
        #expect(md.contains("Shared palette: #FFFFFF 50% (in 2 of 2), #112233 42% (in 2 of 2)"))
        #expect(md.contains("What the person likes: Pull 3: the thick border"))
        #expect(md.contains("## Reference, not a bug: Pull 5"))
        #expect(md.contains("Sets: @brutal"))
        #expect(md.components(separatedBy: "don't copy").count == 2)
    }

    @Test func aNoteThatSaysAtNameCitesTheSet() {
        var a = samplePull(); a.number = 3; a.sets = ["brutal"]
        var b = samplePull(); b.number = 4
        let md = Markdown.render([sample("make this card feel like @brutal, email me@x.com")], pulls: [a, b])
        #expect(md.contains("References: Set @brutal, one look across Pull 3 (point_get_pull_set)"))
        #expect(!Markdown.render([sample("like @nothing")], pulls: [a]).contains("References:"))
        let both = Markdown.render([sample("pull 4 but @brutal")], pulls: [a, b])
        #expect(both.contains("References: Pull 4 (Safari · Button “Sign up”); Set @brutal"))
    }
}

@Suite struct PullSetRoutesTests {
    let routes = Routes(store: try! Store(path: ":memory:"))

    func call(_ method: String, _ path: String, _ body: Encodable? = nil) -> HTTPResponse {
        let data = body.map { try! JSON.encoder.encode($0) } ?? Data()
        return routes.handle(HTTPRequest(method: method, path: path, query: [:], headers: [:], body: data))
    }

    @Test func setsRoundTripOverHTTP() throws {
        var p = samplePull(); p.sets = ["@Dark"]
        let saved = try JSON.decoder.decode(Pull.self, from: call("POST", "/pulls", p).body)
        #expect(saved.sets == ["dark"])
        #expect(call("PUT", "/pull-sets/brutal/pulls/1").status == 200)
        #expect(try JSON.decoder.decode([PullSet].self, from: call("GET", "/pull-sets").body).map(\.name) == ["brutal", "dark"])
        #expect(try JSON.decoder.decode(PullSet.self, from: call("GET", "/pull-sets/brutal").body).pulls.map(\.id) == [saved.id])
        #expect(call("PUT", "/pull-sets/no%20way/pulls/1").status == 400)
        #expect(call("PUT", "/pull-sets/fine/pulls/9").status == 404)
        #expect(call("DELETE", "/pull-sets/brutal/pulls/1").status == 200)
        #expect(call("GET", "/pull-sets/brutal").status == 404)
        #expect(call("DELETE", "/pull-sets/dark").status == 200)
        #expect(call("GET", "/pulls/1").status == 200)
    }

    @Test func browsersMayUseTheMembershipRoute() {
        #expect(HTTPServer.allowedMethods.contains("PUT"))
    }

    @Test func theMCPServerListsTheSetTools() {
        let names = MCPServer.tools.compactMap { $0["name"] as? String }
        #expect(names.contains("point_get_pull_sets") && names.contains("point_get_pull_set"))
    }
}

@Suite struct SetCommandTests {
    @Test func aWellFormedCommandParses() throws {
        let c = try SetCommand.parse(["@Dark", "--add", "3", "--add", "Pull 5", "--remove", "pull_0123456789ab", "--json"])
        #expect(c == SetCommand(name: "dark", adds: ["3", "Pull 5"], removes: ["pull_0123456789ab"], delete: false, json: true))
        #expect(try SetCommand.parse(["dark", "--delete"]).delete)
    }

    @Test func anythingMalformedIsRefusedBeforeARequest() {
        for bad in [["dark", "--remove", "--delete"], ["dark", "--remvoe", "3", "--delete"], ["dark", "stray", "--delete"],
                    ["dark", "--add", "3", "--delete"], ["dark", "--add"], ["no way"], []] {
            #expect(throws: StoreError.self, "\(bad)") { try SetCommand.parse(bad) }
        }
    }
}
