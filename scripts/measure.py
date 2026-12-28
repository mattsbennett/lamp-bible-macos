#!/usr/bin/env python3
"""Lamp's standing measurement harness: times what the app does, in the app.

    scripts/measure.py --work <scratch folder> [--measures studio-edit,studio-drag]

Builds a Release copy of the app with `LAMP_MEASURE` set, which compiles in
`LampMeasure` (Sources/LampBibleMac/App/LampMeasure.swift); clones the library
into a scratch home; launches the copy once per sample set, in the background,
with sync off and its windows off-screen; and prints each measure's stages:
n, median, p90, min and max, in milliseconds.

- Writing opens run last, after an automatic writing-open-seed launch.
  Each launch records any fixture differences and resets the text before
  timing. The details pane is hidden. Each sidebar launch alternates Books and
  Writing twice, cold then warm. Writing opens the small fixture. Row
  selections leave the same short writing. Each stage reports its full
  main-thread turn and row bodies. Totals end at text. The page replays
  load and getContent after the typing probe removes its key.
- Measure on a quiet Mac. Before each launch the script waits until the
  one-minute load is under --max-load and no swift-frontend runs, and gives
  up after --quiet-wait minutes.
- The build takes the machine's build lock (~/.claude/bin/buildlock) where
  there is one. Exit 75 means the lock wasn't free in time: wait and run
  again.
- The copy has its own bundle id, so it has its own preferences, and the
  script deletes them afterwards. It reads only the clone: the app refuses a
  library outside CFFIXED_USER_HOME, and the script checks the files the
  copy has open.
- No window of the copy may show on the display. The app makes each window
  see-through and click-through as it is ordered in, and if one shows anyway
  it quits at once with "a window showed on screen: <window>" as its failed
  line, which stops this script's run there. This script also watches the
  window server: a helper it compiles into --work kills any process running
  the copy's executable that has a window on screen that isn't see-through,
  and the run stops there, naming it.
- See-through windows cost little: a drawing took 134 ms with Studio's
  window showing and 133-139 ms see-through. The drag is eight steps asked
  at once, timed from the asking, and latest-wins draws the first step and
  the last: two drawings. Item 10's 212 ms drag was timed from the last
  step, so it isn't this figure.
- --work must be outside ~/Documents (a copy reading there asks for access
  at every launch), and is kept between runs for its derived data.
- `menus` times nothing. It writes the menu bar in each state it reaches, and fails
  where the bar isn't the built rows of the app's model and the extras it lists,
  where a row of File that stands in for one of the system's opens no window,
  where another reader tab draws any of the bar but Go's steps and history, its
  own tab rows, Study's and View's rows for the study column, or a setting no row reads draws any of it, or where a row of Go doesn't get to its
  place, a step of its pair doesn't move the reader, a plan's readings, a
  book, Writing or a writing's window and move it back, its Bible Book pair
  doesn't move the reader, Exit Plan Mode, or Back past the plan's readings, doesn't leave the plan, Back, Forward
  or a passage of Reading History doesn't show the Reader there from Books or a
  writing's window, or Clear History leaves Books,
  or where a key of Study's, from inside a note or from another place, doesn't
  show its tool or the pin, a row of the pin's doesn't pin, go back, open its
  place or unpin, or the chosen verse's note doesn't open with the caret in it,
  or where View's key for the study tools doesn't shut and open them from there, or its keys for the text's size
  don't set the reader's,
  or where Window's tab pair doesn't step the Reader's tabs, Search's and a
  writing's documents, each past its end.
  The copy has no key window, so what the rows that follow the focus do, and
  what draws them, isn't checked.

Adding a measure: an entry in `LampMeasure.measures` (or its writing, open or browse
lists) and a line in MEASURES.
"""

import argparse
import json
import math
import os
import shutil
import signal
import statistics
import subprocess
import sys
import time
from pathlib import Path

# Each measure `LampMeasure.measures` names, and how many launches it gets:
# one where a launch takes many samples, several where a launch is one.
MEASURES = [
    ("studio-edit", 1),
    ("studio-drag", 1),
    ("studio-first-draw", 6),
    ("studio-first-draw-later", 6),
    # Going round every place in the sidebar (`LampMeasure.placesMeasure`).
    # Run alone, its clone keeps the library's decks, for Decks to list.
    ("library-places", 3),
    # Clicking entry after entry in Dictionaries (`LampMeasure.entriesMeasure`).
    ("dictionary-entries", 1),
    # Stepping through the writing list (`LampMeasure.browseMeasures`). They
    # write nothing, and fail if anything was written; before the measures
    # that type or write into the clone, so they step through the writings as
    # the library has them.
    ("writing-browse", 1),
    ("writing-browse-held", 1),
    # The menu bar against the app's model of it (`LampMeasure.menusMeasure`).
    # It writes nothing either, and turns AI features on.
    ("menus", 1),
    ("writing-typing", 1),
    ("writing-typing-varied", 1),
    ("writing-typing-unmarked", 1),
    ("writing-typing-sync", 1),
    # These write into the clone (`LampMeasure.WritingSurface`): the companions
    # stay for the measures after them, and the review marks come last.
    ("writing-typing-companion", 1),
    ("writing-typing-markdown", 1),
    ("writing-typing-assistant", 1),
    ("writing-typing-review", 1),
    # The seed changes which writing is longest. Keep this group last.
    ("writing-open-seed", 1),
    ("writing-place-open", 6),
    ("writing-open-small", 6),
    ("writing-open-large", 6),
    ("writing-open-pictures", 6),
    ("writing-open-large-pictures", 6),
]

# Measures that time nothing, and so don't wait for a quiet Mac. They get
# longer, as a busy one is slow.
UNTIMED = {"menus"}

# Measures whose copy syncs, to an empty folder the app makes in the scratch
# home (`LampMeasure.syncToScratchFolder`); every other launch has sync off.
# Their launch's first pass publishes the whole clone, so they get longer.
SYNCING = {"writing-typing-sync"}

# Preferences a measure's launches start with, written to the copy's own
# domain: the writing editor as the owner keeps it, with AI features (and so
# Writing Tools) on, the details pane and review marks shown and the window's
# writing list hidden.
WRITING_PREFERENCES = [
    ("ai.enabled", "-bool", "true"),
    ("devotional.editor.showsDetails", "-bool", "true"),
    ("writing.reviewMarks", "-bool", "true"),
    ("writing.editorShowsLibrary", "-bool", "false"),
    ("devotional.editor.fontSize", "-float", "15"),
]
PREFERENCES = {name: WRITING_PREFERENCES for name, _ in MEASURES if name.startswith("writing-")}
PREFERENCES["writing-typing-unmarked"] = [
    (key, kind, "false" if key == "writing.reviewMarks" else value)
    for key, kind, value in WRITING_PREFERENCES
]

PREFERENCES["menus"] = [("ai.enabled", "-bool", "true")]
PREFERENCES["library-places"] = [("ai.enabled", "-bool", "true")]

OPENING = {name for name, _ in MEASURES if name.startswith("writing-open-") or name == "writing-place-open"}
for name in OPENING:
    PREFERENCES[name] = [
        (key, kind, "false" if key == "devotional.editor.showsDetails" else value)
        for key, kind, value in WRITING_PREFERENCES
    ]

BUNDLE_ID = "com.neus.Lamp-Bible.macOS.measure"
REPO = Path(__file__).resolve().parent.parent
REAL_SUPPORT = Path.home() / "Library" / "Application Support" / "Lamp Bible"
LAUNCH_LIMIT = 180  # seconds; the app gives itself up a minute sooner
FOOTNOTE = ("Windows see-through, as the harness keeps them (a few ms a drawing at most against a visible window). "
            "The drag is timed from its asking, and draws twice.")

# Watches the window server for a window of the copy that shows: any window on
# screen, not see-through and bigger than a point, owned by a process running
# the executable named. It kills that process, prints the window, and exits 1.
GUARD_SOURCE = r"""
import CoreGraphics
import Darwin
import Foundation

let executable = CommandLine.arguments[1]
var paths: [pid_t: String] = [:]
func path(of pid: pid_t) -> String {
    if let known = paths[pid] { return known }
    var buffer = [CChar](repeating: 0, count: 4096)
    let found = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
    paths[pid] = found
    return found
}
while true {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in windows {
        guard let pid = window[kCGWindowOwnerPID as String] as? pid_t else { continue }
        let alpha = window[kCGWindowAlpha as String] as? Double ?? 1
        let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
        guard alpha > 0, (bounds["Width"] ?? 0) > 1, (bounds["Height"] ?? 0) > 1 else { continue }
        paths[pid] = nil  // a pid can be reused by the next launch
        guard path(of: pid) == executable else { continue }
        kill(pid, SIGKILL)
        let name = window[kCGWindowName as String] as? String ?? "untitled"
        print("“\(name)” at \(Int(bounds["X"] ?? 0)),\(Int(bounds["Y"] ?? 0)), \(Int(bounds["Width"] ?? 0))×\(Int(bounds["Height"] ?? 0)), alpha \(alpha)")
        exit(1)
    }
    usleep(20_000)
}
"""
RUNNING = {}  # the copy's pid while a launch runs, to stop it if this script is stopped


def die(message, code=1):
    print(f"measure: {message}", file=sys.stderr)
    sys.exit(code)


def run(command, **kwargs):
    subprocess.run(command, check=True, stdin=subprocess.DEVNULL, **kwargs)


def git_head(repo):
    head = subprocess.run(["git", "-C", str(repo), "rev-parse", "--short=8", "HEAD"],
                          capture_output=True, text=True, stdin=subprocess.DEVNULL).stdout.strip()
    dirty = subprocess.run(["git", "-C", str(repo), "status", "--porcelain", "--untracked-files=no"],
                           capture_output=True, text=True, stdin=subprocess.DEVNULL).stdout.strip()
    return head + ("-modified" if dirty else "")


def swift_frontends():
    found = subprocess.run(["pgrep", "-x", "swift-frontend"], capture_output=True, text=True,
                           stdin=subprocess.DEVNULL).stdout.split()
    return len(found)


def wait_until_quiet(max_load, minutes):
    """The one-minute load once it is under max_load with no compiler running."""
    deadline = time.monotonic() + minutes * 60
    said = False
    while True:
        load = os.getloadavg()[0]
        compilers = swift_frontends()
        if load < max_load and compilers == 0:
            return load
        if time.monotonic() > deadline:
            die(f"the Mac didn't go quiet in {minutes} min (load {load:.2f}, {compilers} swift-frontend)")
        if not said:
            print(f"waiting for a quiet Mac (load {load:.2f}, {compilers} swift-frontend)…", flush=True)
            said = True
        time.sleep(15)


def revisions():
    return f"Mac {git_head(REPO)}, core {git_head(REPO.parent / 'lamp-bible-core')}"


def build(work, lock_name):
    """The built app, under the build lock; its commits taken as it starts."""
    revisions_built = revisions()
    derived = work / "dd"
    command = [
        "xcodebuild", "-project", str(REPO / "Lamp Bible.xcodeproj"), "-scheme", "Lamp Bible",
        "-configuration", "Release", "-destination", "platform=macOS,arch=arm64",
        "-derivedDataPath", str(derived),
        # Added to what each target sets: the package targets keep their own.
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) LAMP_MEASURE",
        "CODE_SIGNING_ALLOWED=NO", "build",
    ]
    lock = Path.home() / ".claude" / "bin" / "buildlock"
    if lock.exists():
        command = [str(lock), "--name", lock_name, "--"] + command
    log = work / "build.log"
    print(f"building a Release copy with LAMP_MEASURE (log: {log})…", flush=True)
    with open(log, "w") as out:
        code = subprocess.run(command, cwd=REPO, stdout=out, stderr=subprocess.STDOUT,
                              stdin=subprocess.DEVNULL).returncode
    if code == 75:
        die("the build lock wasn't free in time (exit 75): wait and run again", 75)
    if code != 0:
        die(f"the build failed (exit {code}): see {log}")
    built = derived / "Build" / "Products" / "Release" / "Lamp Bible.app"
    (derived / "measure-built-from.txt").write_text(revisions_built + "\n")
    return built


def built_from(work):
    """The commits the copy in --work was built from, as its build wrote them."""
    try:
        return (work / "dd" / "measure-built-from.txt").read_text().strip()
    except FileNotFoundError:
        die("the copy built last time doesn't say what it was built from: drop --skip-build")


def window_guard(work, copy):
    """Starts the window guard on the copy's executable, compiling it first."""
    folder = work / "guard"
    folder.mkdir(exist_ok=True)
    source, binary = folder / "guard.swift", folder / "measure-window-guard"
    current = source.read_text() if source.exists() else ""
    if not binary.exists() or current != GUARD_SOURCE:
        source.write_text(GUARD_SOURCE)
        run(["xcrun", "swiftc", "-O", str(source), "-o", str(binary)], stdout=subprocess.DEVNULL)
    return subprocess.Popen([str(binary), str(copy / "Contents" / "MacOS" / "Lamp Bible")],
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)


def guard_tripped(guard):
    """The window that showed, once the guard has seen one."""
    if guard.poll() is None:
        return None
    return guard.stdout.read().strip() or f"the window guard stopped (exit {guard.returncode})"


def make_copy(built, work):
    binary = built / "Contents" / "MacOS" / "Lamp Bible"
    if not binary.exists():
        die(f"no app at {built}: build first, or drop --skip-build")
    if b"--lamp-measure-output" not in binary.read_bytes():
        die(f"{built} was built without LAMP_MEASURE: build it with this script")
    folder = work / "app"
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    copy = folder / "Lamp Bible.app"
    run(["cp", "-cR", str(built), str(copy)])
    run(["/usr/libexec/PlistBuddy", "-c", f"Set :CFBundleIdentifier {BUNDLE_ID}",
         str(copy / "Contents" / "Info.plist")])
    run(["codesign", "--force", "--deep", "--sign", "-", str(copy)], stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL)
    return copy


def clone_library(source, work, keep_decks=False):
    """A scratch home holding a clone of the library, where the app looks for
    it, less its decks unless `keep_decks`, so Studio lists only the
    harness's own. A clone
    holding any link at all, wherever it leads, is refused, naming it,
    before anything in it is deleted or the copy reads it."""
    home = work / "home"
    shutil.rmtree(home, ignore_errors=True)
    support = home / "Library" / "Application Support"
    support.mkdir(parents=True)
    clone = support / "Lamp Bible"
    run(["cp", "-cR", str(source), str(clone)])
    link = first_link(clone)
    if link:
        die(f"the library holds a link, {link.relative_to(clone)} -> {os.readlink(link)}: "
            "measures run only on a clone with none")
    decks = [] if keep_decks else (clone / "Library" / "Presentations").glob("*.lampdeck")
    for deck in decks:
        shutil.rmtree(deck) if deck.is_dir() else deck.unlink()
    shutil.rmtree(clone / "SlideStudioDrafts", ignore_errors=True)
    return home


def first_link(folder):
    """The first symbolic link under `folder`, or None."""
    for parent, folders, files in os.walk(folder):
        for name in folders + files:
            path = Path(parent) / name
            if path.is_symlink():
                return path
    return None


def forget_preferences(home):
    """Empties the copy's preferences: its own domain and the suites the app
    names after it (`<id>.reader-tabs` and the like)."""
    preferences = Path.home() / "Library" / "Preferences"
    domains = {BUNDLE_ID} | {path.stem for path in preferences.glob(f"{BUNDLE_ID}.*.plist")}
    for domain in sorted(domains):
        subprocess.run(["defaults", "delete", domain], stdin=subprocess.DEVNULL,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for root in (Path.home(), home):
        shutil.rmtree(root / "Library" / "Saved Application State" / f"{BUNDLE_ID}.savedState",
                      ignore_errors=True)


def read_lines(path):
    lines = []
    try:
        text = path.read_text()
    except FileNotFoundError:
        return lines
    for line in text.splitlines():
        try:
            lines.append(json.loads(line))
        except json.JSONDecodeError:
            pass  # a line still being written
    return lines


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def is_our_copy(pid, copy):
    command = subprocess.run(["ps", "-o", "command=", "-p", str(pid)], capture_output=True, text=True,
                             stdin=subprocess.DEVNULL).stdout.strip()
    return command.startswith(str(copy / "Contents" / "MacOS" / "Lamp Bible"))


def copy_pids(copy):
    """The processes running the copy's executable: its path is the script's own."""
    executable = str(copy / "Contents" / "MacOS" / "Lamp Bible")
    found = subprocess.run(["pgrep", "-f", executable], capture_output=True, text=True,
                           stdin=subprocess.DEVNULL).stdout.split()
    return [int(pid) for pid in found if is_our_copy(int(pid), copy)]


def stop(pid, copy):
    """Quits the copy by its own bundle id, and only if it still runs; ends a
    pid only once it is known to be the copy's. With no pid from the app, the
    copy's are found by its executable's path."""
    script = f'if application id "{BUNDLE_ID}" is running then tell application id "{BUNDLE_ID}" to quit'
    try:
        subprocess.run(["osascript", "-e", script], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=30)
    except subprocess.TimeoutExpired:
        pass
    pids = [pid] if pid is not None else copy_pids(copy)
    for _ in range(50):
        if not any(alive(each) for each in pids):
            return
        time.sleep(0.2)
    for each in pids:
        if alive(each) and is_our_copy(each, copy):
            os.kill(each, signal.SIGKILL)


def check_open_files(pid, home):
    """Stops with an error if the copy has the real library open, or none of
    the clone."""
    listed = subprocess.run(["lsof", "-Fn", "-p", str(pid)], capture_output=True, text=True,
                            stdin=subprocess.DEVNULL).stdout.splitlines()
    paths = [line[1:] for line in listed if line.startswith("n/")]
    real = [path for path in paths if path.startswith(str(REAL_SUPPORT) + "/")]
    library = home / "Library" / "Application Support" / "Lamp Bible"
    clone = [path for path in paths if path.startswith(str(library) + "/")]
    if real:
        return f"it has the real library open: {real[0]}"
    if not clone:
        return "it has nothing of the clone open"
    return None


# How the app names a window that showed, as it stops the run.
WINDOW_SHOWED = "a window showed on screen"


class WindowShowed(Exception):
    pass


def launch(copy, home, measure, output, log, guard):
    """Runs one launch to its end; the reason it failed, or None."""
    for key, kind, value in PREFERENCES.get(measure, []):
        run(["defaults", "write", BUNDLE_ID, key, kind, value], stdout=subprocess.DEVNULL)
    environment = {key: value for key, value in os.environ.items() if not key.startswith("CLAUDE")}
    command = [
        "open", "-n", "-g", "-W", "--env", f"CFFIXED_USER_HOME={home}",
        "--env", f"LAMP_MEASURE_PLACES={os.environ.get('LAMP_MEASURE_PLACES', '')}",
        "--env", f"LAMP_MEASURE_ENTRIES={os.environ.get('LAMP_MEASURE_ENTRIES', '')}",
        "--stdout", str(log), "--stderr", str(log), str(copy), "--args",
        "--lamp-measure", measure, "--lamp-measure-output", str(output),
    ] + ([] if measure in SYNCING else ["-sync.provider", "off", "-sync.automatic", "NO"]) + [
        "-ApplePersistenceIgnoreState", "YES", "-SUEnableAutomaticChecks", "NO",
        "-NSAppSleepDisabled", "YES",
    ]
    process = subprocess.Popen(command, env=environment, stdin=subprocess.DEVNULL,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    limit = LAUNCH_LIMIT + (300 if measure in SYNCING | UNTIMED else 0)
    deadline = time.monotonic() + limit
    pid = None
    problem = None
    while process.poll() is None:
        shown = guard_tripped(guard)
        if shown:
            stop(pid, copy)
            raise WindowShowed(shown)
        if pid is None:
            pid = next((line["pid"] for line in read_lines(output) if "pid" in line), None)
            if pid is not None:
                RUNNING["pid"] = pid
                problem = check_open_files(pid, home)
                if problem:
                    stop(pid, copy)
                    break
        if time.monotonic() > deadline:
            problem = f"still running after {limit} s"
            stop(pid, copy)
            break
        time.sleep(0.2)
    try:
        process.wait(timeout=60)
    except subprocess.TimeoutExpired:
        stop(None, copy)
        process.kill()
        process.wait()
        problem = problem or "it didn't end once stopped"
    RUNNING.pop("pid", None)
    shown = guard_tripped(guard)
    if shown:
        raise WindowShowed(shown)
    # A window the app reports wins over any other reason the launch failed.
    lines = read_lines(output)
    failed = next((line["reason"] for line in lines if line.get("kind") == "failed"), None)
    if failed and failed.startswith(WINDOW_SHOWED):
        raise WindowShowed(failed[len(WINDOW_SHOWED):].lstrip(": "))
    if problem:
        return problem
    if failed:
        return failed
    if not any(line.get("kind") == "done" for line in lines):
        return "it ended without finishing"
    return None


def p90(values):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(0.9 * len(ordered)) - 1)]


def table(samples):
    """measure, stage, n, median, p90, min, max: in MEASURES' order, each
    measure's stages in the order they were first reached."""
    order = {name: index for index, (name, _) in enumerate(MEASURES)}
    groups = {}
    for sample in samples:
        groups.setdefault((sample["measure"], sample["stage"]), []).append(sample["ms"])
    keys = sorted(groups, key=lambda key: order.get(key[0], len(order)))
    rows = [("measure", "stage", "n", "median", "p90", "min", "max")]
    for measure, stage in keys:
        values = groups[(measure, stage)]
        rows.append((measure, stage, str(len(values)), f"{statistics.median(values):.1f}",
                     f"{p90(values):.1f}", f"{min(values):.1f}", f"{max(values):.1f}"))
    widths = [max(len(row[column]) for row in rows) for column in range(len(rows[0]))]
    return "\n".join(
        "  ".join(cell.ljust(width) if column < 2 else cell.rjust(width)
                  for column, (cell, width) in enumerate(zip(row, widths)))
        for row in rows
    )


def menu_report(line):
    """What the menus measure found, in a few lines."""
    if "menu titles" in line:
        report = [f"{title}: {line['menu titles'][title]:.1f}" for title in line["order"]]
        report = ["titles, in points: " + ", ".join(report),
                  f"{len(line['order'])} titles, {line['text width']:.1f} of text; the last one's text ends "
                  f"between {line['text ends at'][0]:.1f} and {line['text ends at'][1]:.1f}"]
        for screen in line["screens"]:
            left = screen["left of the notch"]
            room = f"{left:.1f} left of the notch" if left is not None else "no notch"
            report.append(f"{screen['name']}: {screen['width']:.0f} wide, {room}")
        return report
    if "menu redraws" in line:
        return [f"drawn again for a {change}: " + (", ".join(f"{name} {times}" for name, times in drawn.items()) or "nothing")
                for change, drawn in line["menu redraws"].items()]
    for chosen in ("chosen from View", "chosen from Go", "chosen from Study", "chosen from Window", "chosen from File"):
        if chosen in line:
            return [f"{chosen}:"] + [f"  {outcome}" for outcome in line[chosen]]
    report = [f"{line['menus']}: {len(line['differences'])} differences"]
    report += [f"  {difference}" for difference in line["differences"]]
    for name in ("separators known", "enabled unchecked, no key window"):
        if line[name]:
            report.append(f"  {name}: " + "; ".join(line[name]))
    return report


def descriptor_stamp():
    descriptor = REAL_SUPPORT / "agent-descriptor.json"
    try:
        status = descriptor.stat()
        return (status.st_mtime_ns, status.st_size)
    except FileNotFoundError:
        return None


def main():
    # Stopped from outside, still stop the copy and clean up (the `finally` below).
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--work", required=True, type=Path,
                        help="a scratch folder outside ~/Documents, kept between runs for its derived data")
    parser.add_argument("--measures", default=",".join(name for name, _ in MEASURES),
                        help="comma-separated, of: " + ", ".join(name for name, _ in MEASURES))
    parser.add_argument("--lock-name", default="lamp-measure", help="the name the build lock shows")
    parser.add_argument("--skip-build", action="store_true", help="run the copy built last time")
    parser.add_argument("--library", type=Path, default=REAL_SUPPORT,
                        help="the Application Support folder to clone (default: this Mac's)")
    parser.add_argument("--max-load", type=float, default=4.0, help="the one-minute load a quiet Mac is under")
    parser.add_argument("--quiet-wait", type=float, default=30, help="minutes to wait for a quiet Mac")
    arguments = parser.parse_args()

    work = arguments.work.expanduser().resolve()
    library = arguments.library.expanduser().resolve()
    documents = (Path.home() / "Documents").resolve()
    if work == documents or documents in work.parents:
        die("--work must be outside ~/Documents")
    if work == library or library in work.parents or work in library.parents:
        die("--work and the library must not hold each other")
    if not (library / "Library").is_dir():
        die(f"no library at {library}")
    for sibling in ("lamp-bible-core", "lamp-bible-modules"):
        if not (REPO.parent / sibling).exists():
            die(f"the Xcode project reads ../{sibling}, and there is none beside {REPO}")
    known = dict(MEASURES)
    # Each measure once, preserving order within the two groups.
    chosen = list(dict.fromkeys(name.strip() for name in arguments.measures.split(",") if name.strip()))
    unknown = [name for name in chosen if name not in known]
    if unknown:
        die(f"no measure named {', '.join(unknown)}")

    opening = [name for name in chosen if name in OPENING and name != "writing-open-seed"]
    if OPENING.intersection(chosen):
        chosen = [name for name in chosen if name not in OPENING] + ["writing-open-seed"] + opening

    work.mkdir(parents=True, exist_ok=True)
    built = work / "dd" / "Build" / "Products" / "Release" / "Lamp Bible.app"
    if not arguments.skip_build:
        built = build(work, arguments.lock_name)
    commits = built_from(work)
    copy = make_copy(built, work)
    results = work / "results" / time.strftime("%Y%m%d-%H%M%S")
    (results / "logs").mkdir(parents=True)
    descriptor = descriptor_stamp()

    samples = []
    opening_notes = []
    menu_notes = []
    loads = []
    failures = []
    guard = None
    home = work / "home"
    # Whatever ends the run, a refused clone included, the guard and the copy
    # stop and the scratch home goes.
    try:
        guard = window_guard(work, copy)
        home = clone_library(library, work, keep_decks=set(chosen) == {"library-places"})
        forget_preferences(home)
        stopped = False
        for measure in chosen:
            if stopped:
                break
            for number in range(1, (1 if os.environ.get("LAMP_MEASURE_PLACES") else known[measure]) + 1):
                if measure in UNTIMED:
                    load = os.getloadavg()[0]
                else:
                    load = wait_until_quiet(arguments.max_load, arguments.quiet_wait)
                    loads.append(load)
                output = results / f"{measure}-{number}.jsonl"
                print(f"{measure} {number}/{known[measure]} (load {load:.2f})", flush=True)
                try:
                    problem = launch(copy, home, measure, output, results / "logs" / f"{measure}-{number}.log", guard)
                except WindowShowed as shown:
                    failures.append(f"{measure} {number}: a window showed on screen, and the run stopped: {shown}")
                    print(f"  a window showed on screen: {shown}", flush=True)
                    stopped = True
                    break
                if problem:
                    # A launch that failed partway counts for nothing.
                    failures.append(f"{measure} {number}: {problem}")
                    print(f"  failed: {problem}", flush=True)
                for line in read_lines(output):
                    if any(name in line for name in (
                            "menus", "menu titles", "menu redraws", "chosen from View", "chosen from Go",
                            "chosen from Study", "chosen from Window", "chosen from File")):
                        menu_notes += menu_report(line)
                    elif not problem and line.get("kind") == "sample":
                        samples.append(line)
                    elif "changed fixture" in line or "missing fixture" in line or (
                            not problem and ("open" in line or "seed" in line)):
                        opening_notes.append(f"{measure} {number} " + json.dumps(
                            {k: v for k, v in line.items() if k not in ("kind", "measure")}, sort_keys=True))
                if problem and measure == "writing-open-seed":
                    stopped = True
                for root in (Path.home(), home):
                    shutil.rmtree(root / "Library" / "Saved Application State" / f"{BUNDLE_ID}.savedState",
                                  ignore_errors=True)
    finally:
        if guard is not None and guard.poll() is None:
            guard.kill()
            guard.wait()
        if RUNNING.get("pid") and alive(RUNNING["pid"]):
            stop(RUNNING["pid"], copy)
        forget_preferences(home)
        shutil.rmtree(home, ignore_errors=True)
        shutil.rmtree(work / "app", ignore_errors=True)

    if descriptor_stamp() != descriptor:
        failures.append(f"{REAL_SUPPORT / 'agent-descriptor.json'} changed while measuring: check it")
    header = f"Lamp measures, {time.strftime('%Y-%m-%d %H:%M')}, {commits}, Release arm64"
    if loads:
        header += f", load {min(loads):.2f}–{max(loads):.2f}, ms"
    report = header + "\n\n" + (table(samples) if samples else "no samples")
    if opening_notes:
        report += "\n\nWriting opens (full turns and row bodies by stage, totals through text, page replay after typing)\n" + "\n".join(opening_notes)
    if menu_notes:
        report += "\n\nMenu bar (every row is in the lines)\n" + "\n".join(menu_notes)
    if samples:
        report += "\n\n" + FOOTNOTE
    if failures:
        report += "\n\nfailed:\n" + "\n".join(f"- {failure}" for failure in failures)
    (results / "table.txt").write_text(report + "\n")
    print("\n" + report + f"\n\n(lines and logs in {results})")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
