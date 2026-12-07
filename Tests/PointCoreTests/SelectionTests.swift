import Foundation
import Testing
@testable import PointCore

@Suite struct SelectionGuessTests {
    @Test(arguments: [
        "http://localhost:3000/",
        "https://localhost/app?x=1",
        "http://127.0.0.1:8080/index.html",
        "http://[::1]:5173/",
        "http://0.0.0.0:4000",
        "http://app.localhost:3000/",
        "https://shop.test/cart",
        "file:///Users/me/site/index.html",
        "HTTP://LOCALHOST:3000/",
    ])
    func localDevURLs(_ url: String) {
        #expect(SelectionGuess.isLocalDevURL(url))
    }

    @Test(arguments: [
        "https://localhost.evil.com/",
        "https://mytest.com/",
        "https://example.test.com/",
        "http://notlocalhost/",
        "https://example.com/localhost",
        "https://evil.com/?next=http://localhost",
        "http://127.0.0.1.evil.com/",
        "https://apple.com",
        "not a url",
        "",
        "localhost:3000",
        "app://com.example.test/Window",
        "ftp://localhost/",
    ])
    func remoteOrUnparseableURLsAreNotLocal(_ url: String) {
        #expect(!SelectionGuess.isLocalDevURL(url))
    }

    @Test func noURLIsNotLocal() {
        #expect(!SelectionGuess.isLocalDevURL(nil))
    }

    @Test func aLocalBuildLivesInDerivedDataOrDotBuild() {
        #expect(SelectionGuess.isLocalBuild(bundlePath: "/Users/me/Library/Developer/Xcode/DerivedData/App-abc/Build/Products/Debug/App.app"))
        #expect(SelectionGuess.isLocalBuild(bundlePath: "/Users/me/code/app/.build/debug/App.app"))
        #expect(!SelectionGuess.isLocalBuild(bundlePath: "/Applications/Safari.app"))
        #expect(!SelectionGuess.isLocalBuild(bundlePath: "/Users/me/Projects/DerivedDataTools/App.app"))
        #expect(!SelectionGuess.isLocalBuild(bundlePath: "/Users/me/code/app/.builder/App.app"))
        #expect(!SelectionGuess.isLocalBuild(bundlePath: nil))
    }

    @Test func otherLocalBuildsCountToo() {
        // xcodebuild with its own -derivedDataPath, a Tauri or Rust build, and Electron run from a project.
        #expect(SelectionGuess.isLocalBuild(bundlePath: "/Users/me/code/app/build/Build/Products/Debug/App.app"))
        #expect(SelectionGuess.isLocalBuild(bundlePath: "/Users/me/code/app/src-tauri/target/release/bundle/macos/App.app"))
        #expect(SelectionGuess.isLocalBuild(bundlePath: "/Users/me/code/app/target/debug/bundle/macos/App.app"))
        #expect(SelectionGuess.isLocalBuild(bundlePath: "/Users/me/code/app/node_modules/electron/dist/Electron.app"))
        #expect(!SelectionGuess.isLocalBuild(bundlePath: "/Applications/Target.app"))
    }

    @Test func noSignalGuessesPull() {
        #expect(SelectionGuess.choice(pageURL: nil, bundlePath: nil, hasSourceTag: false, pointedAtBefore: false) == .pull)
        #expect(SelectionGuess.choice(pageURL: "https://apple.com", bundlePath: "/Applications/Safari.app", hasSourceTag: false, pointedAtBefore: false) == .pull)
    }

    @Test func eachSignalAloneGuessesPoint() {
        #expect(SelectionGuess.choice(pageURL: "http://localhost:3000", bundlePath: nil, hasSourceTag: false, pointedAtBefore: false) == .point)
        #expect(SelectionGuess.choice(pageURL: nil, bundlePath: "/x/DerivedData/App.app", hasSourceTag: false, pointedAtBefore: false) == .point)
        #expect(SelectionGuess.choice(pageURL: nil, bundlePath: nil, hasSourceTag: true, pointedAtBefore: false) == .point)
        #expect(SelectionGuess.choice(pageURL: nil, bundlePath: nil, hasSourceTag: false, pointedAtBefore: true) == .point)
    }

    @Test func theGuessIsNeverBoth() {
        for url in [nil, "http://localhost", "https://apple.com"] {
            for tag in [false, true] {
                for before in [false, true] {
                    #expect(SelectionGuess.choice(pageURL: url, bundlePath: nil, hasSourceTag: tag, pointedAtBefore: before) != .both)
                }
            }
        }
    }

    @Test func flippingSwapsPointAndPullAndKeepsBoth() {
        #expect(SelectionChoice.point.flipped() == .pull)
        #expect(SelectionChoice.pull.flipped() == .point)
        #expect(SelectionChoice.both.flipped() == .both)
    }

    @Test func eachChoiceSaysWhatItSaves() {
        #expect(SelectionChoice.point.savesNote && !SelectionChoice.point.savesPull)
        #expect(!SelectionChoice.pull.savesNote && SelectionChoice.pull.savesPull)
        #expect(SelectionChoice.both.savesNote && SelectionChoice.both.savesPull)
        #expect(SelectionChoice.allCases.count == 3)
    }
}

@Suite struct PointedBundleTests {
    private func note(bundle: String?) -> Annotation {
        var a = Annotation(comment: "x", elementPath: "AXWindow > AXButton", x: 1, y: 1, element: "AXButton")
        var n = NativeContext(appName: "App", role: "AXButton")
        n.bundleId = bundle
        a.native = n
        return a
    }

    @Test func listsEachAppYouHavePointedAtOnce() throws {
        let store = try Store(path: ":memory:")
        let s = try store.createSession(url: "app://x/W")
        #expect(try store.pointedBundleIds().isEmpty)
        _ = try store.add(note(bundle: "dev.mine.App"), to: s.id)
        _ = try store.add(note(bundle: "dev.mine.App"), to: s.id)
        _ = try store.add(note(bundle: "com.other.Tool"), to: s.id)
        _ = try store.add(note(bundle: nil), to: s.id)
        #expect(try store.pointedBundleIds() == ["dev.mine.App", "com.other.Tool"])
    }
}
