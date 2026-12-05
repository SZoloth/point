# Picky review: Point UI refinement (2026-12-04)

Job: a developer presses ⌥⇧A over a broken screen in any Mac app, clicks the element, types what's wrong, and their coding agent reads the note over MCP, fixes the code and resolves it.
Bar: Agentation's web toolbar (small dark popover, numbered pins at the click point, dark pill toolbar) and the best native Mac utilities.
Panel: round 1 Opus (screenshots) + GPT `ask challenge` (source and docs); round 2 Opus (fresh screenshots); swiftui-pro check; Codex diff review.

## Fixed

Wrong
- Saving a note silently replaced the clipboard. Now Point copies only on ⌥⇧C or the toolbar's Copy button.
- The menu bar icon is hidden on a crowded menu bar (Sam's Mac), so there was no visible way in. Point now shows a setup window on first launch, on reopen, and at launch whenever the icon is hidden.
- The editor header cut off the source line number ("ProfileView.swift…"). The file label now truncates from the front, so ":19" stays visible.
- An agent's question looked like "Agent is on it" (orange). Now a note whose last message came from the agent shows a red dot on its pin, "The agent is waiting for your reply" in the thread, and "N waiting on you" in the toolbar.
- `point_watch_annotations` never woke up for a person's reply to a note the agent already had. It now wakes on new human replies (verified end to end: the watcher returned the reply).
- The pin's hover label covered the next control. It now sits above the pin, and it's hidden while that note's thread is open.
- Toast said "Copied 1 notes". Fixed plural.
- The toolbar's delayed resets could close a fresh "Clear?" confirm early. They're now tasks that cancel when the state changes.
- Scale-in springs ignored Reduce Motion. They respect it now.

Missing
- An indicator for annotate mode: a toolbar at the bottom right shows the note count (or "Click anything to add a note"), hide/show pins, Copy (icon turns into a check), Clear (asks in place: "Clear 2?") and Stop.
- A setup window: the shortcut keys, live status for Accessibility and Screen Recording with Allow buttons, the Claude Code command with Copy, and warnings for a taken shortcut or port.
- `point_get_screenshot`: returns the note's picture as MCP image content, so the agent can see it without file access.
- Threads update live when the agent replies or resolves; Reopen on closed notes; a green check badge for resolved notes.
- Markdown export groups notes by app window instead of labelling the batch with the first note's window.
- The editor shows "No screenshot: Screen Recording is off for Point" in its details when capture failed.

Better
- The editor is 300pt, sits at the click point with a + marker on the target, and uses chip menus for intent and priority.
- The hover highlight animates over 90ms (none with Reduce Motion) and its chip shows File.swift:LINE when a source tag is found.
- Reply bubbles: your replies are tinted and indented right; the thread scrolls past 260pt.
- The setup command wraps instead of cutting off in the middle.

## Not done (deliberate or deferred)
- Pins stay at the click point rather than the element corner, to match Agentation and keep the exact spot. The label moved instead.
- The toolbar can't be dragged yet.
- Area (drag) selection for spots with no element, and a "record repro" attachment, are larger features (GPT findings 4 and 5).
- Pins don't re-find their element after in-window scrolling (GPT finding 6).
- Setup commands for other agents (Codex, Cursor) in the setup window.
- A searchable notes window with filters and "copy selected" (GPT finding 7).
- Screenshots always go to ~/.point/shots, even when POINT_STORE points elsewhere.
