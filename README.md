# Tack

Point at anything on your Mac, say what's wrong, and hand it to your coding agent.

Tack is a native macOS menu bar app. Press ⌥⇧A, hover over any element in any app, click it and type a note. Tack records what the element is: its role, label, accessibility identifier, element path, window and app, plus a screenshot. In SwiftUI apps that use the `TackSource` package, it also records the exact file and line that created the view. Your agent reads the notes over MCP, fixes the code, and resolves each note. The pin disappears from your screen when it does.

It does for native Mac apps what [Agentation](https://www.agentation.com) does for React pages. Notes use Agentation's open [Annotation Format Schema](https://www.agentation.com/schema) (AFS v1.1), and the local server follows Agentation's documented HTTP API, so tools written for that format can read Tack's notes.

## Tack and Agentation side by side

| | Agentation | Tack |
|---|---|---|
| Works in | React web apps you add a component to | Any Mac app, plus web pages in Safari, Chrome and Dia |
| Finds elements through | The DOM and React fiber tree | The macOS Accessibility API |
| Source location | React component tree | `file:line` from the `.tack()` modifier in SwiftUI |
| Install in your app | Required | Optional (only for exact source lines) |
| Agent connection | MCP, HTTP, webhooks | MCP, HTTP, server-sent events |

## Install

Requires macOS 15 or later.

```sh
git clone https://github.com/SZoloth/tack && cd tack
scripts/build-app.sh            # builds dist/Tack.app
open dist/Tack.app
```

On first use, macOS asks you to allow Tack under **Privacy & Security › Accessibility**, so it can read elements. It also asks under **Screen & System Audio Recording**, so it can save screenshots.

Connect Claude Code (the menu has **Copy MCP setup command**):

```sh
claude mcp add tack -- /Applications/Tack.app/Contents/MacOS/tack mcp
```

Any MCP client works the same way: run `tack mcp` as a stdio server.

## Use it

| Keys | What happens |
|---|---|
| ⌥⇧A | Start or stop annotating |
| Click | Pin a note to the highlighted element |
| Return / Shift-Return | Save the note / new line |
| Esc or right-click | Stop annotating |
| ⌥⇧C | Copy every open note as Markdown |

Saving a note also copies all open notes to the clipboard, ready to paste into a chat. Click a pin to read the agent's replies, answer them, or mark the note resolved.

Then ask your agent: *"Address my Tack notes."*

## Note format your agent receives

```markdown
## UI feedback: TackDemo “Profile”

### 1. AXButton “Upload photo” [fix]
Feedback: Label should say Choose photo
Source: /Users/you/Projects/app/ProfileView.swift:19
Path: AXWindow > AXGroup > AXSplitGroup > AXGroup > AXScrollArea > AXGroup > AXButton#upload
Identifier: upload
Screenshot: ~/.tack/shots/ann_62a80390acdf.png
```

The MCP server has nine tools: `tack_get_all_pending`, `tack_get_pending`, `tack_list_sessions`, `tack_get_session`, `tack_acknowledge`, `tack_reply`, `tack_resolve`, `tack_dismiss` and `tack_watch_annotations`. The last one blocks until you pin something, so an agent can run in a loop and pick up notes as you make them.

## Exact source lines in SwiftUI

Add the `TackSource` library to your app and tag the views you want to point at:

```swift
import TackSource

Button("Save") { save() }
    .tack("save")        // identifier becomes "save@/path/File.swift:42" in debug builds
```

In release builds `.tack("save")` sets a plain `save` identifier and leaves out the path. Without the package, the agent still gets the element's label, role, path, window and screenshot, and usually finds the code by searching for them.

## Source-finding test results

`scripts/eval/run_eval.py` pins 20 seeded UI bugs in the demo app (`Examples/TackDemo`) through the real capture path. For each one, a fresh Claude Sonnet agent gets only the note text and the source folder and names the file and line of the view.

| Notes from | Correct file and line |
|---|---|
| The demo with `TackSource` tags | 20 of 20 |
| The same demo with every tag stripped from code and notes | 20 of 20 |

A line counts as correct when it falls inside the view's declaration. On a four-file demo with distinct labels, the agent finds every view from its label, window and role alone, so this test can't show what the source tags add. A larger app with repeated labels and shared components should; that test hasn't been run yet.

Accessibility coverage varies by app. In a probe of 11 apps (`scripts/ax-probe.swift`), Safari, Dia, Preview, Finder, Calendar and Passwords exposed a name or identifier for at least half their controls. Electron apps (Claude, Granola) exposed only empty containers, even with Chromium's manual accessibility flag set. For apps like these, the screenshot is what the agent has to go on.

## Command line

```sh
tack serve                        # run the server without the app
tack pin --at 640,320 --comment "Too much padding"
tack inspect --at 640,320         # what Tack sees at a screen point
tack pending --detail forensic
tack resolve ann_123 --summary "Reduced to 12pt"
```

Notes live in `~/.tack/store.db` and screenshots in `~/.tack/shots/`. The server listens on `127.0.0.1:4848` only, and accepts browser requests only from localhost origins (add more with `TACK_CORS_ORIGINS`).

## Credits

Tack was written from Agentation's public documentation and schema; it contains none of Agentation's code, which is licensed under PolyForm Shield. [Scrawl](https://github.com/kitlangton/scrawl) by Kit Langton showed how far the Accessibility API can go for agent context on the Mac.

## License

MIT
