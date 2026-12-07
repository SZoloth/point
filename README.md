# Point

Point at anything on your Mac, say what's wrong, and hand it to your coding agent.

Point is a native macOS menu bar app. Press ⌥⇧A, hover over any element in any app, click it and type a note. Point records what the element is: its role, label, accessibility identifier, element path, window and app, plus a screenshot. In SwiftUI apps that use the `PointSource` package, it also records the exact file and line that created the view. Your agent reads the notes over MCP, fixes the code, and resolves each note. The pin disappears from your screen when it does.

It does for native Mac apps what [Agentation](https://www.agentation.com) does for React pages. Notes use Agentation's open [Annotation Format Schema](https://www.agentation.com/schema) (AFS v1.1), and the local server follows Agentation's documented HTTP API, so tools written for that format can read Point's notes.

## Point and Agentation side by side

| | Agentation | Point |
|---|---|---|
| Works in | React web apps you add a component to | Any Mac app, plus web pages in Safari, Chrome and Dia |
| Finds elements through | The DOM and React fiber tree | The macOS Accessibility API |
| Source location | React component tree | `file:line` from the `.point()` modifier in SwiftUI |
| Install in your app | Required | Optional (only for exact source lines) |
| Agent connection | MCP, HTTP, webhooks | MCP, HTTP, server-sent events, webhooks |

## Install

Requires macOS 15 or later.

```sh
git clone https://github.com/SZoloth/point && cd point
scripts/build-app.sh            # builds dist/Point.app
cp -R dist/Point.app /Applications/
open /Applications/Point.app
```

The first time Point opens, it walks you through setup:

1. Pick a pin colour, or make your own with the hue and tone sliders, a hex value or the eyedropper. Point keeps every colour within a brightness range that stands out on light and dark pages and keeps the white number readable. The setup window has the same picker for later.
2. Grant **Accessibility**, so Point can read elements, and optionally **Screen Recording**, so it can attach screenshots. macOS reopens Point after a Screen Recording grant, and setup picks up where it left off.
3. Practise on a sample form: press ⌥⇧A, click Save, write a note, and see exactly what your agent would get. Point doesn't save the practice note, and Point itself sends nothing anywhere; an agent you connect may send notes and pictures to its model provider.
4. Copy the command that connects Claude Code. The step ticks itself when Claude Code connects. A second option also starts a Claude Code session that waits for your notes and fixes each one.

Later, open Point again from Finder or Spotlight to bring back the setup window with the shortcut and permissions. It's also the way in if a full menu bar hides Point's icon.

Connect Claude Code by hand:

```sh
claude mcp add --scope user point -- /Applications/Point.app/Contents/MacOS/point mcp
```

Any MCP client works the same way: run `point mcp` as a stdio server.

## Use it

| Keys | What happens |
|---|---|
| ⌥⇧A | Start or stop selecting. Point guesses whether you want to point or pull. With a card open, it brings the card back |
| Click or Return | Select the highlighted element |
| Drag | Select every element inside the rectangle |
| Tab | Flip the guess (Point or Pull) before you click |
| ⌘ (hold) | Look through wrappers and overlays to the smallest element under the pointer |
| ↑ / ↓ | Select the parent / go back toward the child |
| ⌘1 / ⌘2 / ⌘3 | In the card: Point, Pull or Both |
| Return / Shift-Return | In the card: save / new line in the note |
| Esc | Discard the card, or stop selecting |
| Right-click | Stop selecting |
| ⌥⇧C | Copy every open note as Markdown |
| ⌥⇧P | Start selecting with Pull chosen, whatever Point would guess (see below) |
| ⌥⇧D | Dial the web element under the pointer (see below) |

While you point, a toolbar in the bottom-right corner shows how many notes are open. Its buttons hide the pins, copy the notes as Markdown for pasting into a chat, clear them all (it asks first), and stop pointing. Point never touches your clipboard unless you ask it to.

A drag pins one note to everything inside the rectangle: the note lists each element by name, path and source line, and its pin is a rounded square instead of a circle. It is marked `isMultiSelect`, as Agentation marks its drag selections.

Click a pin to read the agent's replies, answer them, mark the note resolved, or reopen it. Replies arrive while the thread is open.

Then ask your agent: *"Address my Point notes."*

### Webhooks

Set a URL under **Webhook → Set URL…** in the menu bar menu, and Point posts your notes there as JSON in the same format as [Agentation's webhooks](https://www.agentation.com/webhooks), so a receiver written for Agentation works unchanged. Every request carries `annotation.add`, `annotation.update`, `annotation.delete`, `annotations.clear` or `submit` in its `event` field.

- With **Send every change automatically** on, each new, edited, resolved or deleted note goes out as it happens, and the toolbar's Clear sends `annotations.clear`.
- With it off, nothing goes out until you press the toolbar's paper plane or **Send open notes now**, which sends one `submit` holding every open note and the same Markdown Copy gives.
- **Copy detail → Clear notes after copying or sending** dismisses the notes you hand off, whether you copy them or send them.

Network errors, timeouts, 429 and 5xx answers are retried three times with backoff, honouring `Retry-After`. Every attempt carries the same `X-Point-Delivery-Id` (also sent as `X-Agentation-Delivery-Id`), so a receiver can drop duplicates. Pending deliveries live in memory and are lost if Point quits. Replies in a thread aren't sent.

## Note format your agent receives

```markdown
## UI feedback: PointDemo “Profile”

### 1. AXButton “Upload photo”
Feedback: Label should say Choose photo
Source: /Users/you/Projects/app/ProfileView.swift:19
Path: AXWindow > AXGroup > AXSplitGroup > AXGroup > AXScrollArea > AXGroup > AXButton#upload
Identifier: upload
Screenshot: ~/.point/shots/ann_62a80390acdf.png
```

The MCP server has fourteen tools: `point_get_all_pending`, `point_get_pending`, `point_list_sessions`, `point_get_session`, `point_acknowledge`, `point_reply`, `point_resolve`, `point_dismiss`, `point_get_screenshot`, `point_watch_annotations`, `point_get_pulls`, `point_get_pull`, `point_get_pull_sets` and `point_get_pull_set`. `point_get_screenshot` returns a note's picture as an image, so the agent sees it without reading files. `point_watch_annotations` blocks until you pin something or reply to a note the agent already has, so an agent can run in a loop and pick up notes and answers as you make them.

## Dial: tune a web page's CSS with sliders

Point at an element in a web page you're building in Chrome and press ⌥⇧D. Point finds the CSS rules that style it and turns each number they set (padding, gap, radius, font size, line height and the like) into a slider. Dragging changes the page as you go. **Save** writes the new values into the stylesheet or the page's `<style>` block they came from; **Esc** puts the page back. **Parent** moves to the element around the one you pointed at.

Dial needs Chrome's **View › Developer › Allow JavaScript from Apple Events**, and macOS asks once whether Point may control Chrome. It writes only to local files (`file://` pages), and only when it finds exactly one rule with that selector and one declaration of the property; anything else is copied to the clipboard as Markdown for your agent. Shorthands with several values (`padding: 8px 12px`) and pages served from a dev server aren't covered yet. It works on pages, not on other Mac apps: macOS doesn't let one app restyle another.

## Pull: grab someone else's UI as a reference

Pointing is feedback on your own app. Pulling is the reverse: you save someone else's UI as inspiration for your agent. Both start the same way. Press ⌥⇧A, hover over any element in any app (or drag a rectangle) and click once. Point guesses the action while you hover: Point for your own work, Pull for anything else. Your own work is a page on localhost or a `.test` domain, a `file://` page, an app run from a local build (Xcode, SwiftPM, Rust or Tauri, or Electron from a project), anything with a `PointSource` tag, and any app you have pointed at before (browsers excepted, since one note on one site says nothing about the next). The outline and the chip show the guess: solid and pin-coloured for Point, dashed and blue-green for Pull. Press Tab to flip it before you click, or press ⌥⇧P to start with Pull. A click saves exactly what is outlined.

A click opens one card with the picture, the element's name and three choices: Point, Pull or Both. The card opens on the guess, and ⌘1, ⌘2 and ⌘3 switch. Point saves a note for your agent ("What should change?"). Pull saves a reference ("What do you like?", optional) and Both saves each from the one selection, with a field for each (Tab moves between them). What you typed stays when you switch. Return saves and Esc discards. A pull records the element's size, a palette of its dominant colours, up to 40 of the elements inside it as role and position only, and a screenshot. A saved pull is copied to the clipboard as Markdown and drops into the bottom-right corner as a thumbnail, like a fresh screenshot: drag it into your agent, or click it to copy it again. It leaves after a few seconds unless the pointer is on it. It numbers each pull ("Pull 3") and never reuses a number.

Pulls are references, not notes: they aren't AFS annotations, nobody resolves them, and Point doesn't prune them. Mention one in a note ("make this card feel like pull 3") and the copied Markdown adds a `References:` line with its label and screenshot. Agents read pulls with `point_get_pulls` and `point_get_pull` (which also returns the picture). The menu bar menu lists the 12 newest, with Copy as Markdown and Delete for each, and Copy all pulls. Pulling uses the accessibility tree only: no browser JavaScript and no page HTML. A pull's label is the app and the element's kind ("Safari · Button"), never its title, because even a short title can be private (a link in a mail app is a subject line); your intent line says what the pull is. Point never reads titles, values or text content, and the inner elements carry no names, so a pull of an inbox or a form doesn't send what's written in it; the window title, web address (without its query) and screenshot are the exceptions, as with notes. Capture runs in the background and gives up after about a second and a half, keeping what it has. Without Screen Recording, a pull still saves, with no picture or palette.

```markdown
## Reference, not a bug: Pull 3 · Safari · Button “Sign up”
Use this as inspiration. Match its feel with this project's own tokens and components; don't copy its markup, copy or images.
Intent: the quiet rounded button
From: Safari “Home” https://example.com/
Size: 120×32 pt
Palette: #1A73E8 61%, #FFFFFF 33%
Screenshot: ~/.point/shots/pull_4f1c2a9b7d03.png
```

### Sets: several pulls as one look

Type `@name` anywhere on a pull's card to file it in a set (`@brutal the thick borders`). Once a set exists, the card shows it as a chip you can click instead of typing. A pull can be in several sets. A note that says `@brutal` ("make this card feel like @brutal") cites the whole set, and an agent reads it with `point_get_pull_set`. The Markdown starts with the colours the pulls share and what you liked about each, followed by every pull. Each pull's submenu in the menu bar has a checkmark for every set, and each set has Copy as Markdown and Delete set. Deleting a set keeps its pulls. A set name starts with a letter and holds only letters, digits and hyphens. An `@` inside an email address or a URL never counts.

## Exact source lines in SwiftUI

Add the `PointSource` library to your app and tag the views you want to point at:

```swift
import PointSource

Button("Save") { save() }
    .point("save")        // identifier becomes "save@/path/File.swift:42" in debug builds
```

In release builds `.point("save")` sets a plain `save` identifier and leaves out the path. Without the package, the agent still gets the element's label, role, path, window and screenshot, and usually finds the code by searching for them.

## Source-finding test results

`scripts/eval/run_eval.py` pins 20 seeded UI bugs in the demo app (`Examples/PointDemo`) through the real capture path. For each one, a fresh Claude Sonnet agent gets only the note text and the source folder and names the file and line of the view.

| Notes from | Correct file and line |
|---|---|
| The demo with `PointSource` tags | 20 of 20 |
| The same demo with every tag stripped from code and notes | 20 of 20 |

A line counts as correct when it falls inside the view's declaration. On a four-file demo with distinct labels, the agent finds every view from its label, window and role alone, so this test can't show what the source tags add. A larger app with repeated labels and shared components should; that test hasn't been run yet.

Accessibility coverage varies by app. In a probe of 11 apps (`scripts/ax-probe.swift`), Safari, Dia, Preview, Finder, Calendar and Passwords exposed a name or identifier for at least half their controls. Electron apps (Claude, Granola) exposed only empty containers, even with Chromium's manual accessibility flag set. For apps like these, the screenshot is what the agent has to go on.

## Command line

```sh
point serve                        # run the server without the app
POINT_WEBHOOK_URL=https://example.com/hook point serve   # and send every note change there
point pin --at 640,320 --comment "Too much padding"
point pin --rect 400,300,240,60 --comment "These don't line up"   # every element in a rectangle
point inspect --at 640,320         # what Point sees at a screen point
point pending --detail forensic
point pull --at 640,320 --intent "the quiet rounded button"   # save a reference
point pulls                        # list pulls as Markdown
point set brutal --add 3 --add 5   # put pulls in a set, then print the set
point sets                         # list sets
point resolve ann_123 --summary "Reduced to 12pt"
```

To review the card and the hover chip without driving the app, `Point.app/Contents/MacOS/PointApp --render-states <folder>` draws each of their states to PNGs at 2x and quits.

Notes and pulls live in `~/.point/store.db` and screenshots in `~/.point/shots/`, readable only by you. The server listens on `127.0.0.1:4848` only.

Every request except `GET /health` needs `Authorization: Bearer <token>`. Point creates the token on first start in `~/.point/token` (mode 0600; with `POINT_STORE` set it is `<store file>.token` instead), and `point mcp` and the other commands read it from there. To use another token, for example for a server on another machine, set `POINT_TOKEN` for both the server and the client. Browsers are refused unless their exact origin is listed in `POINT_CORS_ORIGINS` (comma-separated, such as `http://localhost:5173`), and they still need the token. With `curl`: `curl -H "Authorization: Bearer $(cat ~/.point/token)" http://127.0.0.1:4848/pending`.

Point itself sends nothing anywhere unless you set a webhook, which receives your notes' text and details (screenshots stay on your Mac; only their file paths go). An agent you connect may send notes and pictures to its model provider.

## Credits

Point was written from Agentation's public documentation and schema; it contains none of Agentation's code, which is licensed under PolyForm Shield. [Scrawl](https://github.com/kitlangton/scrawl) by Kit Langton showed how far the Accessibility API can go for agent context on the Mac.

## License

MIT
