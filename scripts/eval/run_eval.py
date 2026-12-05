"""Can a fresh agent find the code behind a Point note?

Pins 20 seeded UI bugs in the running PointDemo app through the real capture path (`point pin`),
then asks a fresh `claude -p` agent, given only the note text and the demo source, for the file:line
of the view. Runs two conditions:

  tagged    the demo uses PointSource, so notes carry `Source: file:line`
  untagged  identifiers and `.point()` calls stripped from notes and code: an app without the package

Usage: python3 scripts/eval/run_eval.py   (needs PointDemo running and a Point server at POINT_URL)
"""
import concurrent.futures as cf
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
DEMO = ROOT / "Examples/PointDemo"
POINT = ROOT / ".build/debug/point"
FIND = os.environ.get("POINT_FIND")  # helper that prints the centre of an element by identifier prefix
OUT = pathlib.Path(os.environ.get("POINT_EVAL_OUT", ROOT / "scripts/eval/results"))

CASES = [
    ("Profile", "name", "The full name field should be marked required"),
    ("Profile", "email", "Email field needs validation feedback when the address is invalid"),
    ("Profile", "bio", "Bio placeholder should say how long it can be"),
    ("Profile", "avatar", "Avatar is too small next to the buttons"),
    ("Profile", "upload", "Label should say Choose photo"),
    ("Profile", "remove-avatar", "Remove needs a confirmation"),
    ("Profile", "profile-cancel", "Cancel should be disabled until something changes"),
    ("Profile", "profile-save", "Save should show a spinner while saving"),
    ("Notifications", "email-toggle", "Email toggle label should be sentence case: Email updates"),
    ("Notifications", "push-toggle", "Push toggle should explain it needs permission"),
    ("Notifications", "digest-picker", "Digest picker should default to Daily"),
    ("Notifications", "digest-help", "Help text uses British spelling, change summarise to summarize"),
    ("Notifications", "notifications-save", "This Save button is misaligned with the form edge"),
    ("Billing", "plan", "Plan name should link to the pricing page"),
    ("Billing", "change-plan", "Change plan should open a sheet, not navigate"),
    ("Billing", "card", "Show the card brand next to the last four digits"),
    ("Billing", "update-card", "Update card button is too close to the row above"),
    ("Billing", "download-November 2026", "Download should be an icon button with a tooltip"),
    ("Billing", "cancel-subscription", "Cancel subscription is too prominent, make it a plain link"),
    ("Billing", "billing-save", "There is nothing to save on this page, remove this button"),
]

PROMPT = """A teammate pinned this feedback to an element in the running PointDemo macOS app.
The app's SwiftUI source is in the current directory.

{note}

Find the line of SwiftUI source that creates the element the feedback points at.
Answer with one line only, in the form `FileName.swift:LINE`, and nothing else."""


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, check=True, **kw).stdout.strip()


def truth(ident):
    """(file, first line, last line) of the view expression that ends in .point("ident")."""
    for f in sorted(DEMO.glob("*.swift")):
        lines = f.read_text().splitlines()
        for i, line in enumerate(lines, 1):
            m = re.search(r'\.point\("([^"]+)"\)', line)
            if m and (m.group(1) == ident or (m.group(1).startswith("download-") and ident.startswith("download-"))):
                indent = len(line) - len(line.lstrip())
                j = i - 1  # walk up through modifier lines, closing braces and nested content
                while j > 0 and (lines[j].lstrip().startswith((".", "}")) or len(lines[j]) - len(lines[j].lstrip()) > indent):
                    j -= 1
                start = j + 1
                return f.name, start, i
    raise SystemExit(f"no .point(\"{ident}\") in demo")


def element_center(ident):
    out = run([FIND, "PointDemo", ident])
    x, y = out.split()
    return int(x), int(y)


def show_pane(pane):
    subprocess.run(["osascript", "-e", 'tell application "System Events" to set frontmost of process "PointDemo" to true'], check=True)
    x, y = element_center(f"sidebar-{pane}")
    run([str(pathlib.Path(FIND).with_name("drive")), "click", str(x), str(y)])
    time.sleep(0.8)


def pin_all():
    notes = []
    current = None
    for pane, ident, comment in CASES:
        if pane != current:
            show_pane(pane)
            current = pane
        x, y = element_center(ident)
        note = json.loads(run([str(POINT), "pin", "--at", f"{x},{y}", "--comment", comment, "--no-screenshot", "--json"]))
        notes.append({"pane": pane, "ident": ident, "truth": truth(ident), "note": note})
    return notes


def strip_tags(note):
    """What the same note would look like from an app that doesn't use PointSource."""
    n = json.loads(json.dumps(note))
    n.pop("sourceFile", None)
    n.pop("attributes", None)
    nat = n.get("native", {})
    nat.pop("identifier", None)
    tagged_ids = {c[1] for c in CASES} | {f"sidebar-{p}" for p in ("Profile", "Notifications", "Billing")}
    for key in ("elementPath", "fullPath", "nearbyElements"):
        if key in n:
            n[key] = re.sub(r"#([\w\- ]+?)(?=( > |, |$))", lambda m: "" if m.group(1) in tagged_ids else m.group(0), n[key])
    if "accessibility" in n:
        n["accessibility"] = re.sub(r", identifier=[^,]+", "", n["accessibility"])
    return n


def markdown(note):
    return run([str(POINT), "render"], input=json.dumps([note]))


def ask(workdir, note_md):
    out = subprocess.run(
        ["claude", "-p", PROMPT.format(note=note_md), "--model", "sonnet",
         "--allowedTools", "Read", "Grep", "Glob", "--max-turns", "12"],
        cwd=workdir, capture_output=True, text=True, timeout=300)
    return out.stdout.strip().splitlines()[-1] if out.stdout.strip() else f"ERROR {out.stderr[-200:]}"


def score(answer, truth_):
    """Correct when the answer names the right file and a line inside the view's declaration (±1)."""
    m = re.search(r"([\w]+\.swift):(\d+)", answer)
    file, first, last = truth_
    return bool(m) and m.group(1) == file and first - 1 <= int(m.group(2)) <= last + 1


def condition(name, notes, workdir, transform):
    jobs = []
    with cf.ThreadPoolExecutor(5) as pool:
        for case in notes:
            md = markdown(transform(case["note"]))
            jobs.append((case, md, pool.submit(ask, workdir, md)))
        rows = [{"ident": c["ident"], "truth": c["truth"], "answer": f.result(), "note": md}
                for c, md, f in jobs]
    for r in rows:
        r["correct"] = score(r["answer"], r["truth"])
    hits = sum(r["correct"] for r in rows)
    print(f"{name}: {hits}/{len(rows)} correct ({hits * 100 // len(rows)}%)")
    for r in rows:
        if not r["correct"]:
            print(f"   miss {r['ident']}: expected {r['truth'][0]}:{r['truth'][1]}-{r['truth'][2]}, got {r['answer']}")
    return {"condition": name, "correct": hits, "total": len(rows), "rows": rows}


def rescore(path):
    """Re-score saved answers without pinning or asking again."""
    for res in json.loads(pathlib.Path(path).read_text()):
        hits = 0
        for r in res["rows"]:
            r["truth"] = list(truth(r["ident"]))
            r["correct"] = score(r["answer"], r["truth"])
            hits += r["correct"]
            if not r["correct"]:
                print(f"   miss {r['ident']}: expected {r['truth']}, got {r['answer']}")
        print(f"{res['condition']}: {hits}/{len(res['rows'])} correct")


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--rescore":
        return rescore(sys.argv[2])
    if not FIND:
        sys.exit("set POINT_FIND to the element-finder helper (scripts/eval/find.swift, compiled)")
    OUT.mkdir(parents=True, exist_ok=True)
    notes = pin_all()
    (OUT / "notes.json").write_text(json.dumps(notes, indent=2))

    with tempfile.TemporaryDirectory() as tmp:
        tagged = pathlib.Path(tmp) / "tagged"
        untagged = pathlib.Path(tmp) / "untagged"
        shutil.copytree(DEMO, tagged)
        shutil.copytree(DEMO, untagged)
        for f in untagged.glob("*.swift"):
            f.write_text(re.sub(r'\.point\("[^"]*"\)', "", f.read_text()).replace("import PointSource\n", "\n"))
        results = [
            condition("tagged", notes, tagged, lambda n: n),
            condition("untagged", notes, untagged, strip_tags),
        ]
    (OUT / "results.json").write_text(json.dumps(results, indent=2))


if __name__ == "__main__":
    main()
