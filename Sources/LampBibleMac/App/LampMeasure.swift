import Foundation

/// Runs `body` once, as the main run loop next goes to sleep: after the
/// turn in which it is asked, and after SwiftUI and Core Animation have
/// committed what that turn changed (their observers run before this
/// one's, at `Int.max`). A block queued on the main queue instead can run
/// in the same turn, before the commit.
@MainActor
func onNextIdle(_ body: @escaping @MainActor (ContinuousClock.Instant) -> Void) {
    let observer = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.beforeWaiting.rawValue, false, Int.max
    ) { _, _ in
        let now = ContinuousClock.now
        MainActor.assumeIsolated { body(now) }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    // SwiftUI may register us while beforeWaiting is already being
    // delivered. In that case our first opportunity is the next turn.
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

#if DEBUG || LAMP_MEASURE
import AppKit
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import ObjectiveC
import Observation
import os
import SwiftUI
import WebKit

/// Lamp's standing measurement harness: a launch with `--lamp-measure <name>
/// --lamp-measure-output <file>` runs one scripted measure, writes each
/// sample to the file as a line of JSON, marks it with signposts, and quits.
/// `scripts/measure.py` builds the copy it runs in, launches it against a
/// cloned library, and prints the table.
///
/// Compiled into Debug builds, so every check builds it, and into the Release
/// copy `scripts/measure.py` builds with `LAMP_MEASURE` set; never into the
/// Release Lamp ships. Without the argument it does nothing, and with it it
/// refuses a library outside the home `CFFIXED_USER_HOME` names, since it
/// writes a deck of its own and edits it.
///
/// Every wait awaits something Lamp signals: the library read, Studio open on
/// the harness's deck, a change the designer or the deck on screen makes. The
/// only clock is a pause a measure asks for by design (the gap between edits,
/// "half a second after Studio opens"), and a pause that comes back early or
/// cancelled fails the run rather than running on: a cancelled task that
/// skipped its own sleeps once gave a false timing.
@MainActor
enum LampMeasure {
    // MARK: - The measures

    /// A measure the harness can run, by the name the script launches it
    /// with. Adding one is an entry here and a line in `scripts/measure.py`.
    struct Measure {
        let name: String
        let run: @MainActor (StudioProbe, Recorder) async throws -> Void
    }

    static let measures: [Measure] = [
        // An edit, from its asking to the deck holding its drawing (G1).
        Measure(name: "studio-edit") { studio, recorder in
            let slide = try studio.designSlide()
            try await studio.controlsRead(of: slide)
            for _ in 0..<20 {
                try await pause(.milliseconds(300))
                let columns = studio.nextColumns(of: slide)
                let drawnBefore = studio.designer.drawn
                let sample = recorder.begin()
                studio.ask(columns: [columns], of: slide)
                try await studio.reach([
                    ("drawn", { studio.designer.drawn > drawnBefore }),
                    ("held", { studio.columns(of: slide) == columns }),
                ], in: sample)
                await mainQueueTurn()
                sample.reach("shown", at: .now)
            }
        },
        // A drag of eight steps asked at once, to the deck settled on its
        // last with nothing more drawing.
        Measure(name: "studio-drag") { studio, recorder in
            let slide = try studio.designSlide()
            try await studio.controlsRead(of: slide)
            for drag in 0..<8 {
                try await pause(.milliseconds(300))
                let steps: [Double] = drag % 2 == 0 ? [2, 3, 4, 2, 3, 4, 2, 3] : [4, 3, 2, 4, 3, 2, 4, 2]
                let drawnBefore = studio.designer.drawn
                let sample = recorder.begin()
                studio.ask(columns: steps, of: slide)
                // Latest-wins draws the first step and then the last.
                // "settled" holds once the drawing flag clears, a change
                // of its own, and is timed to it.
                try await studio.reach([
                    ("first drawn", { studio.designer.drawn > drawnBefore }),
                    ("last drawn", { studio.designer.drawn > drawnBefore + 1 }),
                    ("settled", { studio.columns(of: slide) == steps.last && !studio.designer.isDrawing(slide.id) }),
                ], in: sample)
                recorder.note(["drawings": studio.designer.drawn - drawnBefore])
            }
        },
        // The first drawing after Studio opens, asked as it opens.
        Measure(name: "studio-first-draw") { studio, recorder in
            try await firstDrawing(studio, recorder, after: .zero)
        },
        // The first drawing after Studio opens, asked half a second on.
        Measure(name: "studio-first-draw-later") { studio, recorder in
            try await firstDrawing(studio, recorder, after: .milliseconds(500))
        },
    ]

    /// A measure run in the writing editor rather than Studio: the library's
    /// longest writing, open in a writing window, its page loaded, typed into
    /// where `surface` says.
    struct WritingMeasure {
        let name: String
        var surface: WritingSurface = .prose
        let run: @MainActor (any TypingProbe, Recorder) async throws -> Void
    }

    /// Where a writing measure types, and what the clone is given first.
    /// Whatever a surface writes into the clone stays there for the measures
    /// after it in the same run, so those that write come last in
    /// `scripts/measure.py`, the review marks last of all.
    enum WritingSurface {
        /// The writing's own page.
        case prose
        /// The page of a document beside the writing, `companionName`, in
        /// front: the clone's workspace for the writing is given two.
        case companion
        /// The writing's Markdown view.
        case markdown
        /// The writing's page with the assistant's pane open beside it.
        case assistant
        /// The writing's page, with marks of an assistant's change standing
        /// in it for the review session to draw as the typing settles.
        case review
    }

    static let writingMeasures: [WritingMeasure] = [
        // Keystrokes into the visual editor after a pause, each timed from
        // when it was due to the app holding the page's frame that shows it:
        // runs of deletes and of letters, two seconds apart.
        WritingMeasure(name: "writing-typing") { writing, recorder in
            try await typing(writing, recorder) { _ in .seconds(2) }
        },
        // The same with pauses from 1.6 to 2.5 s, a writer's pauses varying,
        // so that some runs begin as the autosave after the last lands.
        WritingMeasure(name: "writing-typing-varied") { writing, recorder in
            try await typing(writing, recorder) { run in .milliseconds(1_600 + 100 * run) }
        },
        // The same writing with review marks off (`scripts/measure.py` sets
        // it), against the varied run with them on.
        WritingMeasure(name: "writing-typing-unmarked") { writing, recorder in
            try await typing(writing, recorder) { run in .milliseconds(1_600 + 100 * run) }
        },
        // The same with sync on, to a folder inside the scratch home: the
        // launch's pass done first, and each autosave then followed by the
        // pass the local-work check starts, as with the owner's server.
        WritingMeasure(name: "writing-typing-sync") { writing, recorder in
            try await syncPassed()
            try await typing(writing, recorder) { run in .milliseconds(1_600 + 100 * run) }
        },
        // The varied run in a document beside the writing, its page in front.
        WritingMeasure(name: "writing-typing-companion", surface: .companion) { writing, recorder in
            try await typing(writing, recorder) { run in .milliseconds(1_600 + 100 * run) }
        },
        // The varied run in the writing's Markdown view: each key is timed
        // from when it was due to the main thread next going idle, by then
        // having drawn what the key changed.
        WritingMeasure(name: "writing-typing-markdown", surface: .markdown) { writing, recorder in
            try await typing(writing, recorder) { run in .milliseconds(1_600 + 100 * run) }
        },
        // The varied run with the assistant's pane open.
        WritingMeasure(name: "writing-typing-assistant", surface: .assistant) { writing, recorder in
            try await typing(writing, recorder) { run in .milliseconds(1_600 + 100 * run) }
        },
        // The varied run with marks standing in the writing, which the review
        // session draws again each time the typing settles.
        WritingMeasure(name: "writing-typing-review", surface: .review) { writing, recorder in
            try await typing(writing, recorder) { run in .milliseconds(1_600 + 100 * run) }
        },
    ]

    /// The measures that sync, to a folder of their own in the scratch home.
    nonisolated static let syncingMeasures: Set<String> = ["writing-typing-sync"]

    /// Points sync at an empty folder in the scratch home, before anything
    /// reads the setting: a measure never syncs with a real server.
    private static func syncToScratchFolder() throws {
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !home.isEmpty else {
            throw MeasureError("no scratch home to sync in")
        }
        let folder = URL(fileURLWithPath: home).appendingPathComponent("sync-folder", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bookmark = try folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "sync.webdav.endpoint")
        defaults.removeObject(forKey: "sync.webdav.username")
        defaults.removeObject(forKey: "sync.lastCompleted")
        defaults.set(bookmark, forKey: "sync.folderBookmark")
        defaults.set("folder", forKey: "sync.provider")
        defaults.set(true, forKey: "sync.automatic")
    }

    /// Returns once a sync pass has completed in this launch.
    private static func syncPassed() async throws {
        let key = "sync.lastCompleted"
        if UserDefaults.standard.object(forKey: key) != nil { return }
        for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification) {
            if UserDefaults.standard.object(forKey: key) != nil { return }
        }
        throw MeasureError("no sync pass completed")
    }

    /// The keystrokes of one launch: five runs of deletes and five of
    /// letters, in turn, each of fifteen keys pressed 90 ms apart, as a
    /// writer deletes a phrase or types one, each run after the pause `gap`
    /// gives for it.
    private static func typing(
        _ writing: any TypingProbe, _ recorder: Recorder, pause gap: (Int) -> Duration
    ) async throws {
        try await writing.prepare()
        let interval = 90.0
        for run in 0..<10 {
            try await pause(gap(run))
            let key: TypingKey = run % 2 == 0 ? .delete : .letter
            let presses = try await writing.press(key, count: 15, every: interval)
            recorder.note(["run": run, "key": key.rawValue, "first due ms since 1970": writing.lastStart])
            for (index, press) in presses.enumerated() {
                let sample = recorder.begin()
                let place = index == 0 ? "first" : "later"
                for (stage, ms) in press.stages {
                    sample.record("\(place) \(key.rawValue): \(stage)", ms: ms)
                }
                sample.end()
            }
        }
        // The main thread at rest once the typing has settled: each turn of
        // its run loop, and each pass of the assistant pane's poll, so a
        // poll's cost can be read per pass against a launch without the pane.
        try await pause(.seconds(4))
        let rest = TurnWatch()
        assistantPolls = 0
        let began = ContinuousClock.now
        rest.start()
        try await pause(.seconds(10))
        rest.stop()
        // As long as it watched: a turn running over the end holds it open.
        let watched = milliseconds(.now - began)
        recorder.note(["at rest": ["ms": watched, "turns": rest.turns, "assistant polls": assistantPolls]])
        recorder.note(writing.notes())
    }

    /// The passes of the assistant pane's poll since the count was last set
    /// to 0 (`assistantPolled`).
    private static var assistantPolls = 0

    /// Called by the assistant pane as its poll runs a pass.
    static func assistantPolled() {
        guard launch != nil else { return }
        assistantPolls += 1
    }

    private static func firstDrawing(_ studio: StudioProbe, _ recorder: Recorder, after wait: Duration) async throws {
        let slide = try studio.designSlide()
        // Counted from Studio opening, not from when this task first ran.
        if wait > .zero { try await pause(until: studio.opened + wait) }
        let columns = studio.nextColumns(of: slide)
        let sample = recorder.begin()
        // Its own stage, timed from Studio's hook: "held" is from the ask.
        sample.record("asked after open", ms: milliseconds(sample.start - studio.opened))
        studio.ask(columns: [columns], of: slide)
        try await studio.reach([("held", { studio.columns(of: slide) == columns })], in: sample)
    }

    // MARK: - The launch

    struct Launch: Equatable {
        var measure: String
        var output: URL
    }

    /// The measure and output file the arguments name, or nil where they
    /// name neither: an ordinary launch.
    nonisolated static func launch(from arguments: [String]) -> Launch? {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        guard let measure = value(after: "--lamp-measure"), let output = value(after: "--lamp-measure-output") else {
            return nil
        }
        return Launch(measure: measure, output: URL(fileURLWithPath: output))
    }

    static let launch = launch(from: ProcessInfo.processInfo.arguments)

    /// The harness's own deck: one slide holding the kit's cards at three
    /// columns, in Lamp's dark theme, as item 10 of the slide design layer
    /// measured. Its still is named but absent, so the deck is the same at
    /// every launch however the last one left the library.
    static let deckID = "5D1DE0F7-11A5-4E7E-9A5B-0C4B1E95A3E1"

    static func deck() -> LampPresentationDeck {
        LampPresentationDeck(
            id: deckID,
            title: "Measure",
            slides: [
                LampPresentationSlide(
                    id: "measure-cards",
                    layout: .titleAndBody,
                    blocks: [
                        LampPresentationBlock(id: "title", kind: .title, text: "Three ways"),
                        LampPresentationBlock(id: "body", kind: .body, text: "One"),
                    ],
                    design: LampPresentationSlideDesign(
                        page: "lamp/kit/templates/cards.html", settings: ["columns": .number(3)],
                        still: "Assets/cards-0000000000000000.jpg", drawn: .init(with: "measure")
                    )
                ),
            ]
        )
    }

    /// Whether `root`, a library root, lies inside the home
    /// `CFFIXED_USER_HOME` names, and that home isn't the user's own: each
    /// with every link followed, so a link anywhere on the way can't lead
    /// out. A root that doesn't exist isn't one.
    nonisolated static func isScratchLibrary(_ root: URL, fixedHome: String?, realHome: String) -> Bool {
        guard let fixedHome, !fixedHome.isEmpty, let home = realPath(fixedHome), let library = realPath(root.path)
        else { return false }
        let real = realPath(realHome) ?? realHome
        guard home != real, home != "/" else { return false }
        return library.hasPrefix(home + "/")
    }

    /// `path` with every link followed, or nil where it doesn't exist.
    nonisolated static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // MARK: - Running

    private static var started = false
    private static var recorder: Recorder?
    private static var studioWaiter: CheckedContinuation<StudioProbe, Never>?
    private static var studio: StudioProbe?

    /// Called as the app starts: a measuring launch keeps every window it
    /// opens see-through, so nothing appears on the Mac's display while it
    /// runs.
    ///
    /// It checks the library root first, before the library is read or any
    /// window made: a launch whose library isn't inside its scratch home quits
    /// before it touches anything.
    static func prepare() {
        guard let launch else { return }
        // A copy that crashes exits, with no report of it on the Mac's display:
        // the script says that it ended without finishing.
        NSSetUncaughtExceptionHandler { exception in
            NSLog("LampMeasure: %@", exception.description)
            _exit(1)
        }
        for crash in [SIGTRAP, SIGABRT, SIGSEGV, SIGILL, SIGBUS] { signal(crash) { _ in _exit(1) } }
        do {
            recorder = try Recorder(launch)
        } catch {
            NSLog("LampMeasure: can't write %@: %@", launch.output.path, error.localizedDescription)
            exit(1)
        }
        // The root the library model opens, as it finds it.
        let root = LampLibrary().rootURL
        guard isScratchLibrary(
            root, fixedHome: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], realHome: realHome()
        ) else {
            recorder?.write(["kind": "failed", "reason": "the library \(root.path) isn't inside the home "
                + "CFFIXED_USER_HOME names, away from the user's own, with every link followed: "
                + "measures run only on a clone"])
            exit(1)
        }
        if syncingMeasures.contains(launch.measure) {
            do {
                try syncToScratchFolder()
            } catch {
                recorder?.write(["kind": "failed", "reason": "sync couldn't be pointed at the scratch folder: \(error)"])
                exit(1)
            }
        }
        LampMeasureWindows.keepOffScreen()
    }

    /// Called once the library has been read and its window shows it: the
    /// first call of a measuring launch runs its measure.
    static func libraryLoaded(
        model: LibraryModel, openWindow: OpenWindowAction,
        select: @escaping @MainActor (LibrarySection) -> Void, requestWriting: @escaping @MainActor (String) -> Void,
        plan: Binding<PlanReadingMode?>
    ) {
        guard let launch, !started else { return }
        started = true
        Task { @MainActor in
            await run(launch, model: model, openWindow: openWindow, select: select, requestWriting: requestWriting, plan: plan)
        }
    }

    /// Called by Studio whenever its deck or designer changes: Studio is
    /// open on the harness's deck once both are there.
    static func studioChanged(deckID: String?, designer: LampStudioDesigner?, deck: @escaping @MainActor () -> LampPresentationDeck?) {
        guard launch != nil else { return }
        if let studio {
            studio.deckChanged()
            return
        }
        guard deckID == Self.deckID, let designer, let waiter = studioWaiter else { return }
        studioWaiter = nil
        let probe = StudioProbe(designer: designer, deck: deck)
        studio = probe
        waiter.resume(returning: probe)
    }

    /// The longest a launch may take before it's given up on. The menu bar
    /// check takes over 100 seconds on a quiet Mac, and may run on a busy one.
    private static var limit: Duration {
        let measure = launch?.measure ?? ""
        return syncingMeasures.contains(measure) || measure == menusMeasure ? .seconds(420) : .seconds(120)
    }

    private static func run(
        _ launch: Launch, model: LibraryModel, openWindow: OpenWindowAction,
        select: @MainActor (LibrarySection) -> Void, requestWriting: @MainActor (String) -> Void,
        plan: Binding<PlanReadingMode?>
    ) async {
        let root = model.library.rootURL
        // None once the run has finished: a window showed before the library
        // was read.
        guard let recorder else { return }
        // Measured as an app in use: with every window see-through and the
        // app in the background, App Nap would otherwise slow it.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Measuring")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let watchdog = Task { @MainActor in
            do {
                try await Task.sleep(for: limit)
            } catch {
                return // the run finished
            }
            let waiting = openWait.map { " while waiting for " + $0 } ?? ""
            finish(failed: "gave up after \(limit)" + waiting)
        }
        do {
            recorder.note([
                "pid": Int(ProcessInfo.processInfo.processIdentifier),
                "library": root.path,
            ])
            guard isScratchLibrary(
                root, fixedHome: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], realHome: realHome()
            ) else {
                throw MeasureError("the library \(root.path) isn't inside CFFIXED_USER_HOME: measures run only on a clone")
            }
            if launch.measure == entriesMeasure {
                try await measureEntries(select: select, recorder: recorder)
                watchdog.cancel()
                finish(failed: nil)
                return
            }
            if launch.measure == placesMeasure {
                try await measurePlaces(model: model, select: select, recorder: recorder)
                watchdog.cancel()
                finish(failed: nil)
                return
            }
            if openMeasures.contains(launch.measure) {
                try await measureOpen(launch.measure, model: model, select: select, requestWriting: requestWriting, recorder: recorder)
                watchdog.cancel()
                finish(failed: nil)
                return
            }
            if launch.measure == menusMeasure {
                try await pause(.seconds(3))
                try await auditMenus(model: model, openWindow: openWindow, select: select, plan: plan, recorder: recorder)
                watchdog.cancel()
                finish(failed: nil)
                return
            }
            if let measure = browseMeasures.first(where: { $0.name == launch.measure }) {
                try await pause(.seconds(3))
                try await browse(measure, root: root, showWriting: { select(.devotionals) }, recorder: recorder)
                watchdog.cancel()
                finish(failed: nil)
                return
            }
            if let measure = writingMeasures.first(where: { $0.name == launch.measure }) {
                try await pause(.seconds(3))
                let writing = try await openWriting(root: root, openWindow: openWindow, surface: measure.surface)
                recorder.note(writing.notes())
                try await measure.run(writing, recorder)
                watchdog.cancel()
                finish(failed: nil)
                return
            }
            guard let measure = measures.first(where: { $0.name == launch.measure }) else {
                throw MeasureError("no measure named \(launch.measure)")
            }
            let store = LampPresentationDeckStore(rootURL: root)
            _ = try store.save(deck())
            SlideStudioInbox.shared.deckFilesChanged()
            // Studio opened three seconds into the launch, as item 10 opened
            // it, so the library's own start isn't measured with it.
            try await pause(.seconds(3))
            let asked = ContinuousClock.now
            let studio = await withCheckedContinuation { continuation in
                studioWaiter = continuation
                openWindow(id: "slide-studio", value: SlideStudioRequest(deckID: deckID))
            }
            var opened: [String: Any] = ["studio opened ms": milliseconds(studio.opened - asked)]
            opened.merge(LampMeasureWindows.describe()) { $1 }
            recorder.note(opened)
            try await measure.run(studio, recorder)
            watchdog.cancel()
            finish(failed: nil)
        } catch {
            watchdog.cancel()
            finish(failed: String(describing: error))
        }
    }

    /// A window showed on the display: the run stops at once, naming it.
    static func windowShowed(_ window: String) {
        finish(failed: "a window showed on screen: \(window)")
    }

    private static func finish(failed reason: String?) {
        guard let recorder else { return }
        self.recorder = nil
        recorder.note(LampMeasureWindows.describe())
        if let reason {
            recorder.write(["kind": "failed", "reason": reason])
        } else {
            recorder.write(["kind": "done"])
        }
        // A quit that hasn't ended in fifteen seconds is ended here, from
        // off the main thread in case that is what holds it: the run is
        // written, and the library is a clone.
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { exit(0) }
        // Asked from the run loop, as a writer's Quit is asked, not from
        // inside this task. A task runs on the main queue, and the main
        // queue is never served again inside one of its own blocks: asked
        // from here, the wait for the editors' last saves, and the five
        // seconds it gives them, both waited on the main queue, so the copy
        // never quit until the fifteen seconds above ended it.
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }

    private static func realHome() -> String {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return NSHomeDirectory() }
        return String(cString: directory)
    }

    // MARK: - Waiting

    struct MeasureError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// A pause a measure asks for by design. Never a wait for something to
    /// happen: those go through `StudioProbe.reach`. Cancelled, or back
    /// before its time, it fails the run.
    static func pause(_ duration: Duration) async throws {
        try await pause(until: .now + duration)
    }

    static func pause(until deadline: ContinuousClock.Instant) async throws {
        try await Task.sleep(until: deadline, clock: .continuous)
        let early = deadline - .now
        guard early <= .zero else { throw MeasureError("a pause came back \(early) early") }
    }

    /// Returns after one turn of the main queue: what an edit has been
    /// measured to with "shown".
    static func mainQueueTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    nonisolated static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}

// MARK: - Recording

extension LampMeasure {
    /// Writes a launch's lines to its output file and marks each sample with
    /// signposts, subsystem `com.neus.Lamp-Bible.measure`, for Instruments.
    @MainActor
    final class Recorder {
        let measure: String
        private let handle: FileHandle
        private let signposter = OSSignposter(subsystem: "com.neus.Lamp-Bible.measure", category: "Measure")
        private var count = 0

        init(_ launch: Launch) throws {
            measure = launch.measure
            if !FileManager.default.fileExists(atPath: launch.output.path) {
                guard FileManager.default.createFile(atPath: launch.output.path, contents: nil) else {
                    throw MeasureError("can't make \(launch.output.path)")
                }
            }
            handle = try FileHandle(forWritingTo: launch.output)
            try handle.seekToEnd()
        }

        func write(_ fields: [String: Any]) {
            var line = fields
            line["measure"] = measure
            guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
            try? handle.write(contentsOf: data + Data("\n".utf8))
        }

        func note(_ fields: [String: Any]) {
            write(fields.merging(["kind": "note"]) { $1 })
        }

        /// A sample begun now: each stage it reaches is written as the time
        /// since.
        func begin() -> Sample {
            begin(at: .now)
        }

        /// A sample timed from `start`, which may be past: a step that was
        /// due then, and ran late because the main thread was busy.
        func begin(at start: ContinuousClock.Instant) -> Sample {
            count += 1
            let id = signposter.makeSignpostID()
            let state = signposter.beginInterval("sample", id: id, "\(self.measure, privacy: .public) \(self.count)")
            return Sample(recorder: self, number: count, id: id, state: state, start: start)
        }

        @MainActor
        final class Sample {
            let start: ContinuousClock.Instant
            private let recorder: Recorder
            private let number: Int
            private let id: OSSignpostID
            private var state: OSSignpostIntervalState?

            fileprivate init(
                recorder: Recorder, number: Int, id: OSSignpostID, state: OSSignpostIntervalState,
                start: ContinuousClock.Instant
            ) {
                self.start = start
                self.recorder = recorder
                self.number = number
                self.id = id
                self.state = state
            }

            func reach(_ stage: String, at instant: ContinuousClock.Instant) {
                record(stage, ms: LampMeasure.milliseconds(instant - start))
            }

            /// A stage timed from somewhere other than the sample's start.
            func record(_ stage: String, ms: Double) {
                recorder.signposter.emitEvent("stage", id: id, "\(stage, privacy: .public) \(ms) ms")
                recorder.write(["kind": "sample", "sample": number, "stage": stage, "ms": ms])
            }

            func end() {
                guard let state else { return }
                self.state = nil
                recorder.signposter.endInterval("sample", state)
            }
        }
    }
}

// MARK: - Studio

extension LampMeasure {
    /// Studio, open on the harness's deck: what its measures ask and read,
    /// and the signal they wait on.
    @MainActor
    final class StudioProbe {
        let designer: LampStudioDesigner
        /// When Studio first held the harness's deck and its designer.
        let opened = ContinuousClock.now
        private let readDeck: @MainActor () -> LampPresentationDeck?

        init(designer: LampStudioDesigner, deck: @escaping @MainActor () -> LampPresentationDeck?) {
            self.designer = designer
            readDeck = deck
        }

        /// The deck as Studio holds it now.
        var deck: LampPresentationDeck? { readDeck() }

        func designSlide() throws -> LampPresentationSlide {
            guard let slide = deck?.slides.first(where: { $0.design?.page.map(LampDesignRenderer.isKitPage) == true }) else {
                throw MeasureError("Studio's deck has no kit design")
            }
            return slide
        }

        /// The slide's `columns` as the deck holds it now.
        func columns(of slide: LampPresentationSlide) -> Double? {
            if case .number(let value)? = deck?.slides.first(where: { $0.id == slide.id })?.design?.settings?["columns"] {
                return value
            }
            return nil
        }

        /// A count of columns other than the one the deck holds: 2, 3, 4 in
        /// turn.
        func nextColumns(of slide: LampPresentationSlide) -> Double {
            Double(Int(columns(of: slide) ?? 3) % 3 + 2)
        }

        /// Asks for each of `steps` in turn, at once, as Studio's Design
        /// section asks for a setting it changes.
        func ask(columns steps: [Double], of slide: LampPresentationSlide) {
            guard let deck, let current = deck.slides.first(where: { $0.id == slide.id }),
                  let page = current.design?.page else { return }
            let (theme, size) = LampDesignTool.theme(of: current, in: deck)
            for columns in steps {
                var settings = designer.pendingSettings(for: current) ?? current.design?.settings ?? [:]
                settings["columns"] = .number(columns)
                designer.ask(.init(
                    deckID: deck.id, slideID: current.id, page: page, settings: settings, theme: theme, size: size,
                    design: current.design, interaction: .choice
                ))
            }
        }

        /// Returns once the page's controls are read, as Studio's Design
        /// section reads them when it opens.
        func controlsRead(of slide: LampPresentationSlide) async throws {
            guard let page = slide.design?.page else { return }
            _ = try await until { self.designer.schemas[page] != nil }
        }

        /// Records each of `stages` at the instant it first holds, ending
        /// the sample once all have.
        func reach(_ stages: [(String, @MainActor () -> Bool)], in sample: Recorder.Sample) async throws {
            var left = stages
            try await wait { instant in
                left.removeAll { stage in
                    guard stage.1() else { return false }
                    sample.reach(stage.0, at: instant)
                    return true
                }
                return left.isEmpty
            }
            sample.end()
        }

        /// The instant `condition` first held, checked as the designer or the
        /// deck on screen changes.
        func until(_ condition: @escaping @MainActor () -> Bool) async throws -> ContinuousClock.Instant {
            var held: ContinuousClock.Instant?
            try await wait { instant in
                guard condition() else { return false }
                held = instant
                return true
            }
            return held ?? .now
        }

        /// The deck on screen changed: what's waited on is checked now, as
        /// of now.
        func deckChanged() {
            lastChange = .now
            check()
        }

        // How a stage is timed: every change the designer makes is noted as
        // it is made, and what's waited on is checked once the main queue
        // has run what made it, timed to the latest change made by then. A
        // stage that holds is never given the instant of a change before the
        // one that made it hold: a still written, the deck given its drawing
        // or the drawing flag cleared each come with a change of their own.

        private var lastChange = ContinuousClock.now
        private var waiters: [Waiter] = []

        private final class Waiter {
            let step: @MainActor (ContinuousClock.Instant) -> Bool
            var continuation: CheckedContinuation<Void, Error>?

            init(step: @escaping @MainActor (ContinuousClock.Instant) -> Bool) {
                self.step = step
            }
        }

        /// Returns once `step`, called now and after each change with the
        /// instant it is timed to, says it is done.
        private func wait(_ step: @escaping @MainActor (ContinuousClock.Instant) -> Bool) async throws {
            if !watching {
                watching = true
                watch()
            }
            if step(.now) { return }
            try Task.checkCancellation()
            let waiter = Waiter(step: step)
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    waiter.continuation = continuation
                    waiters.append(waiter)
                }
            } onCancel: {
                Task { @MainActor in self.end(waiter, throwing: CancellationError()) }
            }
        }

        private func end(_ waiter: Waiter, throwing error: Error? = nil) {
            waiters.removeAll { $0 === waiter }
            guard let continuation = waiter.continuation else { return }
            waiter.continuation = nil
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }

        private func check() {
            if let failure = designer.failures.values.first {
                waiters.forEach { end($0, throwing: MeasureError("a drawing failed: \(failure)")) }
                return
            }
            let instant = lastChange
            for waiter in waiters where waiter.step(instant) { end(waiter) }
        }

        private var watching = false

        /// Notes each change the designer makes to what Studio shows as it is
        /// made, watching again at once so a second change in the same turn
        /// is noted too, and checks once the main queue has run it.
        private func watch() {
            let designer = designer
            withObservationTracking {
                _ = designer.drawn
                _ = designer.timings
                _ = designer.drawingSlides
                _ = designer.failures
                _ = designer.schemas
            } onChange: { [weak self] in
                let instant = ContinuousClock.now
                // The designer is main-actor bound: its changes, and so this
                // call, are on the main thread.
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.lastChange = instant
                    self.watch()
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.check() } }
                }
            }
        }
    }

    /// Studio's part: tells the harness of its deck and designer as they
    /// change. Nothing at all outside a measuring launch.
    struct StudioHook: ViewModifier {
        let deck: LampPresentationDeck?
        let designer: LampStudioDesigner?
        let read: @MainActor () -> LampPresentationDeck?

        func body(content: Content) -> some View {
            if LampMeasure.launch == nil {
                content
            } else {
                content.onChange(of: Key(deck: deck, designer: designer.map(ObjectIdentifier.init)), initial: true) {
                    LampMeasure.studioChanged(deckID: deck?.id, designer: designer, deck: read)
                }
            }
        }

        private struct Key: Equatable {
            let deck: LampPresentationDeck?
            let designer: ObjectIdentifier?
        }
    }
}

// MARK: - Opening writings

/// Main-thread work during a selection. Bundle reads count packaged and cached
/// HTML, separately from whole companion files returned by a workspace look.
/// Hand-offs count the page commands issued, including the empty document.
struct WritingOpenTally {
    // Keep a value snapshot at text arrival, even as the watch counts
    // later turns. Only a measuring launch installs a process-wide tally.
    @MainActor final class Recording {
        var tally = WritingOpenTally()
        var editorAppeared: ((LampMeasure.EditorControls) -> Void)?
        var mountCommitted: ((WritingEditorMount, @escaping @MainActor () -> Void) -> Void)?
        var mounted: [WritingEditorMount] = []
        var mountedModuleName: String?
        var revisionsButtonAppeared = false
        /// Shown in place of the assistant's pane, which runs a provider's
        /// own views and reads what this Mac keeps for them.
        var assistantPane: (() -> AnyView)?
        /// Awaited by a new writing's first save, before it is written.
        var beforeFirstSave: (() async throws -> Void)?
        var firstSaved: (() -> Void)?
        /// Called as an editor has gone over to the copy its save was
        /// recovered as, before anything is drawn of it.
        var recovered: (() -> Void)?
        /// Autosaves that have started their wait, those whose typing has
        /// paused long enough, and those that are over, whether they saved,
        /// found nothing to save or were stopped.
        var autosavesBegun = 0
        var autosavesDue = 0
        var autosavesOver = 0
        /// Has none of them save, so that only what is asked for does.
        var holdsAutosaves = false
        /// Called as a newer stored copy is about to go in the page, which
        /// was read before it.
        var newerCopyGoesIn: (@MainActor () async -> Void)?
        var beforeBodySearch: (() async -> Void)?
        var bodySearches = 0
        var paneStages: [WritingPaneOpening.Stage] = []
        /// Each text handed to a page, by the media scope of its document,
        /// and each workspace read whole on the main thread. Named, since
        /// `measurement` hears of every editor in the process.
        var loads: [String] = []
        var workspacesReadOnMain: [URL] = []
        var deckMonitors: [String] = []
        var workspaceMonitors: [String] = []
    }

    @MainActor static var measurement: Recording?
    @TaskLocal static var testRecording: Recording?
    @MainActor static var current: Recording? { testRecording ?? measurement }

    private var pending = Set<WritingPaneOpening.Stage>()

    /// SwiftUI may draw a frame more than once, or draw another before
    /// the turn observer runs. Keep the first turn of each stage.
    mutating func mark(_ stage: WritingPaneOpening.Stage) {
        if stages[stage.rawValue] == nil { pending.insert(stage) }
    }

    var rowHosts = 0
    var rowBodies = 0
    private var rowsBeforeTurn = 0
    private(set) var stages: [String: [String: Double]] = [:]

    /// A stage marks the turn that actually renders it. Leave unmarked
    /// turns (for example, a later WebKit reply) in the overall watch.
    mutating func finishTurn(ms: Double) {
        for stage in pending {
            stages[stage.rawValue] = ["turn ms": ms, "row bodies": Double(rowBodies - rowsBeforeTurn)]
        }
        rowsBeforeTurn = rowBodies
        pending.removeAll(keepingCapacity: true)
    }

    var editorBodies = 0
    var pagesMade = 0
    var bundleReads = 0
    var pageLoads = 0
    var setContentCalls = 0
    var readBacks = 0
    var bytesHanded = 0
    var wholeFileReads = 0
    var rowSummaries = 0
    var rowSummaryMilliseconds = 0.0

    static func count(_ field: WritableKeyPath<Self, Int>, by amount: Int = 1) {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { current?.tally[keyPath: field] += amount }
    }

    var fields: [String: Any] {
        ["row bodies": rowBodies, "row hosts": rowHosts, "editor bodies": editorBodies, "pages made": pagesMade, "bundle reads": bundleReads,
         "page loads": pageLoads, "setContent": setContentCalls, "read-backs": readBacks,
         "bytes handed": bytesHanded, "whole files on main": wholeFileReads, "row summaries on main": rowSummaries,
         "row summary ms on main": rowSummaryMilliseconds]
    }
}

extension LampMeasure {
    enum OpenFixture: String, CaseIterable {
        case small, large, pictures, largePictures = "large-pictures"

        var name: String { "writing-open-" + rawValue }
        var id: String { "lamp-measure-" + rawValue }
        var pictureCount: Int { self == .pictures || self == .largePictures ? 40 : 0 }

        var content: String {
            let sentence = "The morning light reached the village beside the still water."
            let paragraph = Array(repeating: sentence, count: 10).joined(separator: " ")
            let count = self == .large || self == .largePictures ? 500 : 10
            var blocks: [String] = []
            for i in 0..<count {
                blocks.append(paragraph)
                for picture in (i * pictureCount / count)..<((i + 1) * pictureCount / count) {
                    blocks.append("![Picture](media/picture-\(picture))")
                }
            }
            return blocks.joined(separator: "\n\n")
        }

        /// Rich media ids in the Markdown resolve through the same metadata
        /// and owner folder the editor uses for a picture a writer inserts.
        func writing(root: URL, seededMedia: String? = nil) throws -> LampDevotional {
            var references: [LampMediaReference] = []
            if pictureCount > 0, seededMedia == nil {
                guard let folder = LampPortableDevotionalMedia.folderURL(rootURL: root, scope: .devotional, ownerID: id)
                else { throw MeasureError("invalid fixture id") }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for i in 0..<pictureCount {
                    let key = "picture-\(i)"
                    let filename = key + ".jpg"
                    let data = try Self.jpeg(i)
                    try data.write(to: folder.appendingPathComponent(filename), options: .atomic)
                    references.append(LampMediaReference(
                        id: key, type: .image, filename: filename, mimeType: "image/jpeg",
                        size: data.count, width: 640, height: 480, created: 1_700_000_000
                    ))
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            return LampDevotional(
                id: id, moduleID: "personal-devotionals", moduleName: "My Writing",
                title: "Measure \(rawValue)", content: content,
                mediaJSON: references.isEmpty ? seededMedia : String(decoding: try encoder.encode(references), as: UTF8.self),
                created: date, lastModified: date, isEditable: true
            )
        }

        private static func jpeg(_ index: Int) throws -> Data {
            guard let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 480, bitsPerSample: 8, samplesPerPixel: 3,
                hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 1920, bitsPerPixel: 24
            ), let pixels = bitmap.bitmapData else { throw MeasureError("could not make a picture") }
            for y in 0..<480 {
                for x in 0..<640 {
                    let offset = y * 1920 + x * 3
                    pixels[offset] = UInt8(truncatingIfNeeded: x + index * 5)
                    pixels[offset + 1] = UInt8(truncatingIfNeeded: y + index * 3)
                    pixels[offset + 2] = UInt8(truncatingIfNeeded: (x ^ y) + index)
                }
            }
            guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
            else { throw MeasureError("could not encode a picture") }
            return data
        }
    }

    // Every selection leaves the same short document. Letting go of the
    // outgoing editor reads back its text while the new editor mounts.
    private static let startingRow = "lamp-measure-start"

    static let openMeasures = ["writing-open-seed", "writing-place-open"] + OpenFixture.allCases.map(\.name)

    // Unlike the turn tally, this survives idle turns and is set even
    // while opening the unmeasured starting row.
    private static var openWait: String?

    static func writingStage(_ stage: WritingPaneOpening.Stage, selection: String?, pending: Bool = false) {
        guard let id = writingWaiter?.writing else { return }
        let step = pending ? "draw" : (stage == .editor ? "text" : "commit")
        openWait = "\(stage.rawValue) \(step) for \(id) (selected \(selection ?? "none"))"
    }

    /// Each launch shares the clone, including any last save a previous
    /// launch made as it quit. Record the evidence before replacing it.
    /// Save through the model because the list has already been read.
    static func prepareOpenFixtures(model: LibraryModel, recorder: Recorder) async throws {
        let seed = recorder.measure == "writing-open-seed"
        func reset(_ writing: LampDevotional, previous: LampDevotional?) async throws {
            if let previous {
                let actual = previous.content.utf8
                let expected = writing.content.utf8
                if !actual.elementsEqual(expected) {
                    var offset = 0
                    for (a, b) in zip(actual, expected) {
                        if a != b { break }
                        offset += 1
                    }
                    recorder.note([
                        "changed fixture": writing.id, "offset": offset,
                        "actual bytes": actual.count, "expected bytes": expected.count,
                        "actual": Array(actual.dropFirst(offset).prefix(16)),
                        "expected": Array(expected.dropFirst(offset).prefix(16)),
                    ])
                }
            } else if !seed {
                recorder.note(["missing fixture": writing.id])
            }
            try await model.savePersonalDevotional(writing)
        }
        let library = model.library
        try await reset(LampDevotional(
            id: startingRow, moduleID: "personal-devotionals", moduleName: "My Writing",
            title: "Measure start", content: OpenFixture.small.content, isEditable: true
        ), previous: library.heldWriting(id: startingRow))
        for fixture in OpenFixture.allCases {
            let previous = try await library.heldWriting(id: fixture.id)
            // Only the seed launch needs to encode all eighty pictures.
            let writing = try fixture.writing(
                root: library.rootURL, seededMedia: seed || fixture.pictureCount == 0 ? nil : previous?.mediaJSON
            )
            try await reset(writing, previous: previous)
            if seed {
                recorder.note(["seed": fixture.name, "bytes": writing.content.utf8.count, "pictures": fixture.pictureCount])
            }
        }
    }

    private static func measureOpen(
        _ name: String, model: LibraryModel, select: (LibrarySection) -> Void, requestWriting: (String) -> Void,
        recorder: Recorder
    ) async throws {
        try await pause(.seconds(3))
        try await prepareOpenFixtures(model: model, recorder: recorder)
        if name == "writing-open-seed" { return }
        let fixture = OpenFixture.allCases.first { $0.name == name } ?? .small
        if name == "writing-place-open" {
            for visit in ["cold", "warm"] {
                openWait = "Books \(visit) drawn"
                let control = recorder.begin()
                let drawn = await withCheckedContinuation { continuation in
                    onNextIdle { continuation.resume(returning: $0) }
                    select(.books)
                }
                control.reach("Books \(visit) drawn", at: drawn)
                control.end()
                openWait = nil
                try await pause(.seconds(1))
                requestWriting(fixture.id)
                try await timeOpen(fixture, visit: visit + " ", recorder: recorder) { select(.devotionals) }
                try await pause(.seconds(1))
            }
        } else {
            // Open a different row first so every selection mounts its own editor.
            openWait = "ground for \(startingRow)"
            requestWriting(startingRow)
            _ = await page(for: nil, writing: startingRow) { select(.devotionals) }
            openWait = nil
            try await pause(.seconds(1))
            guard let list = listControls, list.editableIDs().contains(fixture.id) else {
                throw MeasureError("no editable row for \(fixture.id)")
            }
            try await timeOpen(fixture, visit: "", recorder: recorder) { list.select(fixture.id) }
        }
    }

    private static func waitForWindow(_ view: NSView) async throws {
        for _ in 0..<200 {
            if view.window != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func finishOpenProbe(
        visit: String, watch: TurnWatch, sample: Recorder.Sample,
        removeKey: () async throws -> Void, recordTotals: () -> Void
    ) async throws -> [String: [String: Double]] {
        // A failed measurement quits through the editor's normal save path.
        // Wait for Backspace and its read-back before any other wait or check.
        openWait = visit + "remove typed key"
        try await removeKey()
        // A pooled page can report text before the editor turn commits.
        // Keep the full turn without delaying the key. Totals end at text.
        if WritingOpenTally.current?.tally.stages["editor"] == nil {
            openWait = visit + "editor commit after typing"
            await withCheckedContinuation { continuation in
                onNextIdle { _ in continuation.resume() }
            }
        }
        watch.stop()
        let stages = WritingOpenTally.current?.tally.stages ?? [:]
        recordTotals()
        let expected = visit.isEmpty ? ["highlight", "editor"] : ["ground", "list", "toolbar", "editor"]
        for name in expected {
            guard let ms = stages[name]?["turn ms"] else { throw MeasureError("missing writing stage: " + name) }
            sample.record(visit + name + " turn", ms: ms)
        }
        return stages
    }

    private static func timeOpen(
        _ fixture: OpenFixture, visit: String, recorder: Recorder, choose: () -> Void
    ) async throws {
        let watch = TurnWatch()
        let sample = recorder.begin()
        var drawn: ContinuousClock.Instant?
        defer {
            sample.end()
            watch.stop()
            WritingOpenTally.measurement = nil
            openWait = nil
        }
        openWait = (visit.isEmpty ? "highlight" : visit + "ground") + " for " + fixture.id
        // Only an editor appearing on this visit can identify its page.
        // A late reply from the same writing's previous scope cannot do so.
        editorWritings.removeAll()
        let loaded = await loadedPage(for: nil, writing: fixture.id) {
            onNextIdle { drawn = $0 }
            WritingOpenTally.measurement = .init()
            watch.start { WritingOpenTally.current?.tally.finishTurn(ms: $0) }
            choose()
        }
        openWait = visit + "editor window"
        let view = loaded.view
        try await waitForWindow(view)
        guard let window = view.window else { throw MeasureError("the writing has no window") }
        let probe = WritingProbe(
            webView: view, window: window, writingBytes: loaded.work.bytesHanded,
            openedMs: milliseconds(loaded.instant - sample.start)
        )
        defer { view.configuration.userContentController.removeScriptMessageHandler(forName: "lampMeasureTyping") }
        openWait = visit + "typed (text loaded)"
        let typed = try await probe.typeForOpen()
        let stages = try await finishOpenProbe(
            visit: visit, watch: watch, sample: sample, removeKey: probe.removeOpenKey
        ) {
            if let drawn { sample.reach(visit + "drawn", at: drawn) }
            sample.reach(visit + "text", at: loaded.instant)
            sample.reach(visit + "typed", at: typed)
            // A pooled page can report text before its editor identifies it.
            // Exclude that wait and the hop back to this task from both totals.
            let turns = watch.turns.map { max(0, min($0[1], loaded.epoch - $0[0])) }
            sample.record(visit + "busy", ms: turns.reduce(0, +))
            sample.record(visit + "longest turn", ms: turns.max() ?? 0)
        }
        sample.end()

        WritingOpenTally.measurement = nil
        openWait = visit + "page replay frames"
        guard let phases = try await view.callAsyncJavaScript("""
            const api = window.editorAPI;
            const body = api.getContent();
            const start = performance.now();
            api.load(body);
            const loaded = performance.now();
            api.getContent();
            const read = performance.now();
            const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
            await frame();
            await frame();
            return [loaded - start, read - loaded, performance.now() - read];
            """, arguments: [:], in: nil, contentWorld: .page) as? [Double], phases.count == 3
        else { throw MeasureError("the page gave no phase times") }
        guard let list = listControls else { throw MeasureError("the writing list did not appear") }
        var tally = loaded.work.fields
        tally["writings in list"] = list.writingCount()
        recorder.note([
            "open": visit + fixture.rawValue, "tally": tally, "stages": stages,
            "page ms": ["load": phases[0], "getContent": phases[1], "two frames": phases[2]],
        ])
    }
}

// MARK: - The Library's places

extension LampMeasure {
    /// Going round every place in the sidebar, down it and round again. The
    /// first round is cold.
    static let placesMeasure = "library-places"

    /// For each place, from its choosing: the first commit ("drawn"), the
    /// main thread's work over the second after ("busy", "longest turn"),
    /// and the end of the last turn of 4 ms or more ("settled").
    ///
    /// The library's longest book is the one last read, in the copy's own
    /// preferences: Books is then as slow as this library can make it.
    private static func measurePlaces(
        model: LibraryModel, select: (LibrarySection) -> Void, recorder: Recorder
    ) async throws {
        var longest: (section: LampBookSection, bytes: Int)?
        for book in try await model.library.bookModules() {
            let sections = try await model.library.bookSections(moduleID: book.id)
            let bytes = sections.reduce(0) { $0 + $1.contentJSON.utf8.count }
            if let first = sections.first, bytes > longest?.bytes ?? 0 { longest = (first, bytes) }
        }
        if let longest {
            LampBookReadingStateStore().save(
                position: LampBookReadingPosition(sectionID: longest.section.id, blockIndex: -1),
                for: longest.section.moduleID
            )
            recorder.note(["last read": longest.section.moduleID, "bytes": longest.bytes])
        }
        try await pause(.seconds(3))
        // `LAMP_MEASURE_PLACES=Dictionaries,Chats`: only those, more often,
        // for a profiler to watch.
        let only = (ProcessInfo.processInfo.environment["LAMP_MEASURE_PLACES"] ?? "")
            .split(separator: ",").compactMap { LibrarySection(rawValue: String($0)) }
        for round in 0..<(only.isEmpty ? 4 : max(5, 60 / only.count)) {
            let visit = round == 0 ? "cold" : "warm"
            for section in only.isEmpty ? LibrarySection.allCases : only {
                let stage = "\(section.rawValue) \(visit) "
                openWait = stage + "drawn"
                let watch = TurnWatch()
                let sample = recorder.begin()
                let began = TypingClock.now()
                watch.start()
                let drawn = await withCheckedContinuation { continuation in
                    onNextIdle { continuation.resume(returning: $0) }
                    select(section)
                }
                openWait = nil
                sample.reach(stage + "drawn", at: drawn)
                try await pause(.seconds(1))
                watch.stop()
                // A turn already running when the place was chosen counts
                // from the choosing.
                let turns = watch.turns.map { (end: $0[0] + $0[1] - began, ms: min($0[1], $0[0] + $0[1] - began)) }
                sample.record(stage + "busy", ms: turns.reduce(0) { $0 + max(0, $1.ms) })
                sample.record(stage + "longest turn", ms: turns.map(\.ms).max() ?? 0)
                sample.record(stage + "settled", ms: turns.last { $0.ms >= 4 }?.end ?? 0)
                sample.end()
            }
        }
    }
}

// MARK: - Dictionary entries

extension LampMeasure {
    /// Clicking entry after entry in Dictionaries & Lexicons, at places down
    /// the list.
    static let entriesMeasure = "dictionary-entries"

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] } ?? scrollViews(in: $0) }
    }

    /// For each click: the first commit ("drawn"), the commit that has the
    /// entry's first screen ("article"), the main thread's work in the second
    /// after ("busy", "longest turn", "settled", as the places'), and where the
    /// list is before and after. A list that moved by itself, or changed its
    /// width or height, fails the measure.
    ///
    /// `LAMP_MEASURE_ENTRIES=module/key,module/key` clicks those too, three
    /// times each in turn, with stages of their own.
    private static func measureEntries(
        select: (LibrarySection) -> Void, recorder: Recorder
    ) async throws {
        try await pause(.seconds(3))
        select(.dictionaries)
        try await pause(.seconds(3))
        // The entry list is the tallest scroll view of the narrow column.
        func entryList() throws -> (NSScrollView, NSWindow) {
            var lists: [(NSScrollView, NSWindow)] = []
            for window in NSApp.windows {
                guard let content = window.contentView else { continue }
                for view in scrollViews(in: content) {
                    let width = view.frame.width
                    let height: CGFloat = view.documentView?.frame.height ?? 0
                    if width > 150, width < 330, height > 5_000 { lists.append((view, window)) }
                }
            }
            guard let list = lists.max(by: { $0.0.documentView!.frame.height < $1.0.documentView!.frame.height }) else {
                throw MeasureError("no entry list on screen")
            }
            return list
        }
        var shown = 0
        /// Clicks a point of the list, given up from its foot.
        func click(up: CGFloat, stage: String = "", note: [String: Any]) async throws {
            let (list, window) = try entryList()
            let height = list.documentView?.frame.height ?? 0
            let before = list.contentView.bounds.origin.y
            let frame = list.convert(list.bounds, to: nil)
            let point = NSPoint(x: frame.minX + 60, y: frame.minY + up)
            let watch = TurnWatch()
            let sample = recorder.begin()
            let began = TypingClock.now()
            var article: ContinuousClock.Instant?
            entryShown = { article = $0 }
            watch.start()
            let drawn = await withCheckedContinuation { continuation in
                onNextIdle { continuation.resume(returning: $0) }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                        pressure: type == .leftMouseDown ? 1 : 0
                    ) else { continue }
                    window.sendEvent(event)
                }
            }
            sample.reach(stage + "drawn", at: drawn)
            try await pause(.seconds(2))
            watch.stop()
            entryShown = nil
            if let article {
                sample.reach(stage + "article", at: article)
                shown += 1
            }
            let turns = watch.turns.map { (end: $0[0] + $0[1] - began, ms: min($0[1], $0[0] + $0[1] - began)) }
            sample.record(stage + "busy", ms: turns.reduce(0) { $0 + max(0, $1.ms) })
            sample.record(stage + "longest turn", ms: turns.map(\.ms).max() ?? 0)
            sample.record(stage + "settled", ms: turns.last { $0.ms >= 4 }?.end ?? 0)
            sample.end()
            let now = try entryList().0
            recorder.note(note.merging([
                "list before": before, "list after": now.contentView.bounds.origin.y, "same list": now === list,
                "height before": height, "height after": now.documentView?.frame.height ?? 0,
                "width before": frame.width, "width after": now.frame.width,
                "chosen": UserDefaults.standard.string(forKey: "dictionaries.article") ?? "none",
                "turns": turns.filter { $0.ms >= 4 }.map { [$0.end.rounded(), $0.ms.rounded()] },
            ]) { $1 })
            guard now === list, now.contentView.bounds.origin.y == before, now.frame.width == frame.width,
                  now.documentView?.frame.height == height else {
                throw MeasureError("the entry list moved at a click")
            }
        }
        for part in 1...4 {
            let list = try entryList().0
            let height = list.documentView?.frame.height ?? 0
            list.contentView.scroll(to: NSPoint(x: 0, y: height * Double(part) / 5))
            list.reflectScrolledClipView(list.contentView)
            try await pause(.seconds(1))
            for each in 0..<6 {
                try await click(up: list.frame.height * (0.2 + 0.11 * Double(each)), note: ["entry click": each, "part": part])
            }
        }
        // A heading opens nothing, but most rows are entries.
        guard shown > 12 else { throw MeasureError("only \(shown) of 24 clicks opened an entry") }
        let named = (ProcessInfo.processInfo.environment["LAMP_MEASURE_ENTRIES"] ?? "").split(separator: ",")
        for round in 0..<3 {
            for name in named {
                let parts = name.split(separator: "/", maxSplits: 1).map(String.init)
                let list = try entryList().0
                guard parts.count == 2, let table = list.documentView as? DictionaryEntryTable.Table,
                      let row = table.coordinator?.rows.items.firstIndex(where: {
                          $0.entry?.words.first?.place == DictionaryArticlePlace(moduleID: parts[0], key: parts[1])
                      }) else { throw MeasureError("no row opens \(name)") }
                let rect = table.rect(ofRow: row)
                list.contentView.scroll(to: NSPoint(x: 0, y: rect.midY - list.frame.height / 2))
                list.reflectScrolledClipView(list.contentView)
                try await pause(.seconds(1))
                let middle = list.convert(NSPoint(x: rect.midX, y: rect.midY), from: table)
                try await click(up: list.isFlipped ? list.frame.height - middle.y : middle.y, stage: "\(parts[1]) ",
                                note: ["entry": String(name), "round": round])
            }
        }
    }

    /// Told when the entry on screen has been drawn.
    private static var entryShown: ((ContinuousClock.Instant) -> Void)?
}

// MARK: - The menu bar

extension LampMeasure {
    /// The menu bar as it stands on screen, held against `LampMenuBar`. It
    /// times nothing: it writes the whole bar in each state, how wide its
    /// titles are and the room beside the notch, and fails where the bar isn't
    /// the model's. Then it opens a window from each row of File that stands
    /// in for one of the system's.
    static let menusMeasure = "menus"

    /// A row of the bar as AppKit holds it.
    struct MenuRow {
        let title: String
        let shortcut: LampMenuShortcut?
        /// The key of a chord held with the Globe key, which Lamp gives no row.
        let globeKey: String?
        let isEnabled: Bool
        let state: LampMenuItem.State
        let action: String?
        let isHidden: Bool
        let isAlternate: Bool
        let isSeparator: Bool
        let isHeading: Bool
        /// Whether its chord works: a hidden row's doesn't, unless it asks to.
        let takesKey: Bool
        let items: [MenuRow]

        @MainActor init(_ item: NSMenuItem) {
            title = item.title
            let mask = item.keyEquivalentModifierMask
            globeKey = mask.contains(.function) ? item.keyEquivalent : nil
            shortcut = mask.contains(.function) ? nil : item.keyEquivalent.first.map { key in
                var modifiers: LampMenuShortcut.Modifiers = []
                if mask.contains(.control) { modifiers.insert(.control) }
                if mask.contains(.option) { modifiers.insert(.option) }
                // AppKit takes a capital letter for the letter with Shift.
                if mask.contains(.shift) || key.isUppercase { modifiers.insert(.shift) }
                if mask.contains(.command) { modifiers.insert(.command) }
                return LampMenuShortcut(Character(key.lowercased()), modifiers)
            }
            isEnabled = item.isEnabled
            state = switch item.state {
            case .on: .on
            case .mixed: .mixed
            default: .off
            }
            action = item.action.map(NSStringFromSelector)
            isHidden = item.isHidden
            isAlternate = item.isAlternate
            isSeparator = item.isSeparatorItem
            // The system's kind, or `MenuHeading`'s: text of its own style.
            isHeading = item.isSectionHeader || (item.action == nil && item.attributedTitle != nil)
            takesKey = !item.isHidden || item.allowsKeyEquivalentWhenHidden
            // Services lists other apps' commands, and only AppKit fills it.
            items = item.submenu === NSApp?.servicesMenu ? [] : item.submenu.map(Self.rows) ?? []
        }

        /// A menu's rows, brought up to date first as opening it does: asked
        /// for as accessibility elements, AppKit adds the rows it otherwise
        /// adds as a menu opens (Enter Full Screen, window tabs, tiling).
        @MainActor static func rows(of menu: NSMenu) -> [MenuRow] {
            open(menu)
            menu.update()
            return menu.items.map(MenuRow.init)
        }

        /// Has a menu fill itself in as opening it does. SwiftUI is asked for
        /// its changes first, since AppKit doesn't ask again for a menu it
        /// has just filled in. Not for the Window menu: SwiftUI takes out
        /// AppKit's rows with its own, and only AppKit's asking puts them back.
        @MainActor static func open(_ menu: NSMenu) {
            if menu !== NSApp?.windowsMenu { menu.delegate?.menuNeedsUpdate?(menu) }
            _ = menu.accessibilityChildren()
        }

        var isCommand: Bool { !isSeparator && !isHeading }
        /// One of the open windows that the Window menu lists.
        var isWindow: Bool { action == "makeKeyAndOrderFront:" }

        var fields: [String: Any] {
            var fields: [String: Any] = ["hidden": isHidden, "takes key": takesKey]
            if isSeparator { return fields.merging(["separator": true]) { $1 } }
            if isHeading { return fields.merging(["heading": title]) { $1 } }
            fields.merge(["title": title, "enabled": isEnabled]) { $1 }
            if let shortcut {
                fields["key"] = String(shortcut.key)
                fields["modifiers"] = shortcut.description.filter { "⌃⌥⇧⌘".contains($0) }
            }
            if state != .off { fields["state"] = state == .on ? "on" : "mixed" }
            if let globeKey { fields["globe key"] = globeKey }
            if let action { fields["action"] = action }
            if isAlternate { fields["alternate"] = true }
            if !items.isEmpty { fields["items"] = items.map(\.fields) }
            return fields
        }
    }

    /// Rows the bar enables by a focused value. The copy has no key window,
    /// so it has none, and these read disabled whatever is in front.
    static let focusedMenuRows: Set<String> = [
        "file.newTab", "edit.find.find", "edit.find.replace", "edit.find.next", "edit.find.previous",
    ]

    /// Rows with two separators after them, by place, each with whose doing
    /// it is. One the bar doesn't bear out fails the audit.
    static let doubledSeparators = ["File › Recovery Copies…": "SwiftUI’s own, above Close in any app"]

    /// The rows AppKit shows in another's place while Option is held, by
    /// place, each with its key. Quit's keeps the windows or closes them, by
    /// whichever Quit itself doesn't do (Desktop & Dock settings).
    static let systemAlternates: [Set<String>] = [
        ["Lamp Bible › Quit and Keep Windows ⌥⌘Q", "Lamp Bible › Quit and Close All Windows ⌥⌘Q"],
        ["File › Close All ⌥⌘W"], ["Window › Minimize All ⌥⌘M"], ["Window › Zoom All"], ["Window › Arrange in Front"],
    ]
    /// The rows of Lamp's shown in another's place while Shift is held, by
    /// the id of the row whose place it is.
    static let shiftAlternates = ["file.close": "File › Close Window ⇧⌘W"]
    /// The hidden copies AppKit gives its own rows for another key, likewise.
    static let systemHiddenCopies: Set<String> = [
        "Edit › Start Dictation… Globe-d", "Edit › Emoji & Symbols ⌃⌘Space", "Edit › Emoji & Symbols Globe-e",
    ]

    /// What holding the bar against the model found, each row by its place.
    struct MenuAudit {
        var differences: [String] = []
        /// Rows known to have two separators after them.
        var layout: [String] = []
        /// Rows whose enabled state the copy can't show, having no key window.
        var unfocused: [String] = []
    }

    /// Holds the bar against the model's rows: each is there once, with its
    /// chord, state and place in the order, and nothing else is there. The
    /// bar's app has no key window.
    static func compareMenus(
        _ live: [MenuRow], with menus: [LampMenu], doubled known: [String: String] = [:], unfocused: Set<String> = []
    ) -> MenuAudit {
        var audit = MenuAudit()
        var owners: [LampMenuShortcut: String] = [:]
        func claimChords(_ rows: [MenuRow], under path: String) {
            for row in rows where row.takesKey {
                let place = path + row.title
                if let shortcut = row.shortcut {
                    if let owner = owners[shortcut] {
                        audit.differences.append("\(place): \(shortcut), which \(owner) has")
                    }
                    owners[shortcut] = place
                }
                claimChords(row.items, under: place + " › ")
            }
        }
        claimChords(live, under: "")

        var doubled = known
        var alternates: [String] = []
        let shifted = menus.flatMap(\.items).compactMap { shiftAlternates[$0.id] }.map { Set([$0]) }
        func compare(_ all: [MenuRow], with items: [LampMenuItem], under path: String, isEnabled: Bool = true) {
            let rows = all.filter { !$0.isHidden && !$0.isAlternate && !$0.isWindow }
            var matched: [Int: LampMenuItem] = [:]
            for item in items where item.kind != .heading && item.kind != .separator {
                let place = path + item.title
                let found = rows.indices.filter { matched[$0] == nil && rows[$0].isCommand && rows[$0].title == item.title }
                guard let index = found.first(where: { rows[$0].shortcut == item.shortcut }) ?? found.first else {
                    audit.differences.append("\(place): not in the bar")
                    continue
                }
                matched[index] = item
                let row = rows[index]
                let isSystem = item.origin == .system
                if row.shortcut != item.shortcut, !(isSystem && item.shortcut == nil) {
                    audit.differences.append("\(place): \(row.shortcut?.description ?? "no key"), "
                        + "not \(item.shortcut?.description ?? "no key")")
                }
                if row.state != item.state { audit.differences.append("\(place): \(row.state), not \(item.state)") }
                let expected = item.isEnabled && isEnabled
                if !isSystem, item.items.isEmpty {
                    if unfocused.contains(item.id) {
                        audit.unfocused.append(place)
                        if row.isEnabled { audit.differences.append("\(place): enabled, with nothing in focus") }
                    } else if row.isEnabled != expected {
                        audit.differences.append("\(place): \(row.isEnabled ? "enabled" : "disabled")")
                    }
                }
                // What a system submenu holds is the system's.
                if !(isSystem && item.kind == .submenu) {
                    compare(row.items, with: item.items, under: place + " › ", isEnabled: expected)
                }
            }
            for (index, row) in rows.enumerated() where matched[index] == nil && !row.isSeparator {
                let place = path + row.title
                if row.isHeading {
                    if !items.contains(where: { $0.kind == .heading && $0.title == row.title }) {
                        audit.differences.append("\(place): a heading not in the model")
                    }
                } else if matched.values.contains(where: { $0.title == row.title }) {
                    audit.differences.append("\(place): in the bar twice")
                } else {
                    audit.differences.append("\(place): not in the model")
                }
            }

            for row in all where row.isHidden || row.isAlternate {
                let key = row.shortcut?.description ?? row.globeKey.map { "Globe-\($0)" }
                let known = ([path + row.title, key].compactMap { $0 }).joined(separator: " ")
                if row.isHidden {
                    if row.takesKey, let key, !systemHiddenCopies.contains(known) {
                        audit.differences.append("\(path)\(row.title): hidden, and takes \(key)")
                    }
                } else if (systemAlternates + shifted).contains(where: { $0.contains(known) }) {
                    alternates.append(known)
                } else {
                    audit.differences.append("\(path)\(row.title): shown while another key is held, with \(key ?? "no key")")
                }
            }

            // Separators side by side, or with nothing on one side.
            let visible = all.filter { !$0.isHidden && !$0.isAlternate }
            for (index, row) in visible.enumerated() where row.isSeparator {
                if index == 0 {
                    audit.differences.append("\(path.dropLast(3)): a separator before its first row")
                } else if visible[index - 1].isSeparator {
                    let above = path + (visible[..<index].last { !$0.isSeparator }?.title ?? "nothing")
                    if let settledBy = doubled.removeValue(forKey: above) {
                        audit.layout.append("\(above): two separators after it (\(settledBy))")
                    } else {
                        audit.differences.append("\(above): two separators after it")
                    }
                }
                if index == visible.count - 1 {
                    audit.differences.append("\(path.dropLast(3)): a separator after its last row")
                }
            }

            // The order, and what stands between each two rows.
            let placed = rows.indices.compactMap { matched[$0]?.id }
            let modelled = items.map(\.id).filter(placed.contains)
            let titles = Dictionary(uniqueKeysWithValues: matched.values.map { ($0.id, $0.title) })
            guard placed == modelled else {
                audit.differences.append("\(path.dropLast(3)): in the order "
                    + placed.compactMap { titles[$0] }.joined(separator: ", "))
                return
            }
            let standing = breaks(rows.enumerated().map { index, row in
                Standing(id: matched[index]?.id, isSeparator: row.isSeparator, heading: row.isHeading ? row.title : nil)
            })
            let expected = breaks(items.map {
                Standing(id: $0.id, isSeparator: $0.kind == .separator, heading: $0.kind == .heading ? $0.title : nil)
            })
            for id in placed {
                guard let live = standing[id], let model = expected[id] else { continue }
                let place = path + (titles[id] ?? "")
                if live != model {
                    audit.differences.append("\(place): after \(live), not \(model)")
                }
            }
        }

        var rest = live.filter { !$0.isHidden }
        let titles = menus.map(\.title)
        let order = rest.map(\.title).filter(titles.contains)
        for menu in menus {
            let row = rest.firstIndex { $0.title == menu.title }.map { rest.remove(at: $0) }
            compare(row?.items ?? [], with: menu.items, under: menu.title + " › ")
        }
        for spellings in systemAlternates + shifted
        where live.contains(where: { menu in spellings.contains { $0.hasPrefix(menu.title + " › ") } }) {
            let count = alternates.filter(spellings.contains).count
            if count != 1 {
                audit.differences.append("\(spellings.sorted().joined(separator: " or ")): "
                    + "shown \(count == 0 ? "nowhere" : "\(count) times") while another key is held")
            }
        }
        audit.differences += rest.map { "\($0.title): \(titles.contains($0.title) ? "in the bar twice" : "not in the model")" }
        if Set(order).count == order.count, order != titles.filter(order.contains) {
            audit.differences.append("The menus: in the order " + order.joined(separator: ", "))
        }
        audit.differences += doubled.sorted { $0.key < $1.key }
            .map { "\($0.key): two separators after it (\($0.value)), and there aren't" }
        return audit
    }

    /// A row as `breaks` reads it: `id` is nil for one the model hasn't got.
    private struct Standing {
        let id: String?
        let isSeparator: Bool
        let heading: String?
    }

    /// What stands between each row of the model's and whatever row is before
    /// it: a separator, and the heading it comes under. The first has only
    /// its heading.
    private static func breaks(_ rows: [Standing]) -> [String: String] {
        var found: [String: String] = [:]
        var isFirst = true
        var separated = false
        var heading: String?
        for row in rows {
            if row.isSeparator {
                separated = true
                heading = nil
            } else if let title = row.heading {
                heading = title
            } else if let id = row.id {
                let parts = [separated && !isFirst ? "a separator" : nil, heading.map { "“\($0)”" }].compactMap { $0 }
                found[id] = parts.isEmpty ? (isFirst ? "no heading" : "no separator") : parts.joined(separator: " and ")
                isFirst = false
                separated = false
                heading = nil
            } else {
                separated = false
                heading = nil
            }
        }
        return found
    }

    /// Each title's width in the menu bar's font, the app's own in bold.
    static func menuTitleWidths(_ titles: [String]) -> [Double] {
        let font = NSFont.menuBarFont(ofSize: 0)
        return titles.enumerated().map { index, title in
            let drawn = index == 0 ? NSFont.boldSystemFont(ofSize: font.pointSize) : font
            return Double(NSAttributedString(string: title, attributes: [.font: drawn]).size().width)
        }
    }

    /// Where the last title's text ends, at the least and at the most. The
    /// upper bound is also the right edge of its highlight. AppKit gives an
    /// app that isn't in front no positions, so these are of Finder's bar on
    /// macOS 27.3, as accessibility reports it: the first title's box starts
    /// at 43 points, and each box is 20 wider than its text. How the 20 lie
    /// either side of the text isn't reported, which is the range.
    static func menuBarEnd(_ widths: [Double]) -> ClosedRange<Double> {
        let box = widths.reduce(43) { $0 + $1 + 20 }
        return (box - 20)...box
    }

    private static var articleWaiter: CheckedContinuation<Void, Never>?
    private static let panesWithEntries = NSHashTable<StudyPaneState>.weakObjects()

    /// Called by the pin of a reader tab's `pane` as the chips of its
    /// headword's entries appear, and as they go.
    static func pinnedEntries(shown: Bool, in pane: StudyPaneState) {
        if shown { panesWithEntries.add(pane) } else { panesWithEntries.remove(pane) }
    }

    static func showsPinnedEntries(in pane: StudyPaneState) -> Bool { panesWithEntries.contains(pane) }

    /// Called by Dictionaries & Lexicons as it shows an entry.
    static func dictionaryArticleAppeared() {
        articleWaiter?.resume()
        articleWaiter = nil
        if let shown = entryShown {
            entryShown = nil
            onNextIdle(shown)
        }
    }

    private static func auditMenus(
        model: LibraryModel, openWindow: OpenWindowAction, select: @MainActor (LibrarySection) -> Void,
        plan: Binding<PlanReadingMode?>, recorder: Recorder
    ) async throws {
        // The bar is drawn some turns after what it reads has changed.
        func settled() async throws {
            try await pause(.milliseconds(300))
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
        var differing = 0
        func audit(_ name: String, _ context: LampMenuContext) async throws {
            // Read for more than its keys, a menu can be as it was for up to a
            // second after it filled itself in. A key looked for brings it up to date.
            try await pause(.milliseconds(1_100))
            var context = context
            if let reader = model.activeReader {
                context.history = .init(previous: reader.canGoBackInHistory, next: reader.canGoForwardInHistory)
                context.readingHistory = reader.recentLocations.enumerated().map {
                    .init(id: "\($0)", title: model.passageName($1))
                }
            }
            if let pane = CommandPaletteWindows.registry.library?.pane {
                context.study = pane.study
                context.isStudyColumnOpen = pane.isOpen
                context.recentPins = StudyPinControl.otherPins(pane.recentPins.entries, current: pane.study.pinned)
                    .enumerated().map { .init(id: "\($0)", title: StudyPinControl.title($1, modules: model.modules)) }
                if context.window == .library, let verse = model.activeReader?.selectedVerseReference {
                    context.selectedVerse = pane.hasNoteInTarget(verse, in: model) ? .withNote : .withoutNote
                }
            }
            context.pinnable = CommandPaletteWindows.registry.front?.pinnable
            context.itemInFront = CommandPaletteWindows.registry.front?.itemInFront
            if let reader = model.activeReader {
                let current = reader.selectedTranslationID
                context.translations = LampMenuBar.translations(model.menuTranslations(with: current), current: current, recent: [])
                let companions = model.readerCompanions.offer(beside: current, layout: ReaderLayoutChoice().mode, in: model)
                context.canAddCompanion = companions.canAdd
                context.canSwapCompanion = companions.canSwap
                let voice = SpeechVoices.language(of: model.translations.first { $0.id == reader.chapter?.translationID })
                context.canReadAloud = context.window == .library && SpeechVoices.hasVoice(for: voice)
                    && (context.step == .planReading ? !reader.planReadingChapters.isEmpty : reader.chapter != nil)
            }
            context.linksStudyScrolling = ReaderScrollLink.isLinked()
            context.layout = .init(rawValue: ReaderLayoutChoice().mode.rawValue) ?? context.layout
            context.showsCrossReferenceMarkers = UserDefaults.standard.object(forKey: ReaderCrossReferenceMarkers.key) as? Bool
                ?? ReaderCrossReferenceMarkers.defaultValue
            context.text = CommandPaletteWindows.registry.text
            // The Reader's is what is stored for it. Dictionaries has none, nor a writing being edited.
            let showsReader = context.window == .library && context.place == .reader
            if showsReader || context.place == .dictionaries || context.writing != nil {
                let size = showsReader ? UserDefaults.standard.object(forKey: "reader.fontSize") as? Double
                    ?? LampTextScale.readerText.defaultValue : nil
                guard context.text?.size == size else {
                    throw MeasureError("\(name): text of \(context.text.map { "\($0.size)" } ?? "no size"), not \(size ?? 0)")
                }
            }
            // A writing window has an editor ready, and ⌘S with it. Elsewhere
            // the library's Writing can, or what the caller has opened.
            let writing = CommandPaletteWindows.registry.front?.writing()
            guard context.window != .writing || writing?.isEditing == true else {
                throw MeasureError("\(name): no editor in the writing window")
            }
            context.writing = writing
            context.canSave = context.canSave || writing?.isEditing == true
            let recent = model.devotionals.filter(\.isEditable).map {
                LampMenuBar.RecentWriting(
                    id: LampMenuBar.writingKey(module: $0.moduleID, id: $0.id),
                    title: $0.title.isEmpty ? "Untitled" : $0.title, changed: $0.lastModified ?? .distantPast
                )
            }
            context.openRecent = LampMenuBar.openRecent(recent, clearedAt: nil)
            context.lastWriting = context.openRecent.first
            context.todaysReadings = try await todaysReadings(in: model, open: showsReader ? plan.wrappedValue : nil)
            guard let bar = NSApp.mainMenu else { throw MeasureError("the app has no menu bar") }
            openMenus()
            let live = MenuRow.rows(of: bar)
            let menus = LampMenuBar.menus(context)
            let result = compareMenus(live, with: menus, doubled: doubledSeparators, unfocused: focusedMenuRows)
            recorder.note([
                "menus": name, "bar": live.map(\.fields), "differences": result.differences,
                "separators known": result.layout, "enabled unchecked, no key window": result.unfocused,
            ])
            differing += result.differences.count
        }

        let titles = LampMenuBar.menus(LampMenuContext()).map(\.title)
        let widths = menuTitleWidths(titles)
        let end = menuBarEnd(widths)
        recorder.note([
            "menu titles": Dictionary(uniqueKeysWithValues: zip(titles, widths)),
            "order": titles, "text width": widths.reduce(0, +), "text ends at": [end.lowerBound, end.upperBound],
            "screens": NSScreen.screens.map { screen in
                [
                    "name": screen.localizedName, "width": Double(screen.frame.width),
                    "left of the notch": screen.auxiliaryTopLeftArea.map { Double($0.width) } ?? NSNull(),
                    "right of the notch": screen.auxiliaryTopRightArea.map { Double($0.width) } ?? NSNull(),
                ] as [String: Any]
            },
        ])

        var context = LampMenuContext()
        context.window = .library
        context.aiEnabled = true
        // As the system reads with no key window.
        context.isSidebarShown = false
        context.place = .reader
        context.step = .chapter
        context.steps = .init(previous: true, next: true)
        context.bibleBooks = .init(previous: true, next: true)
        context.tabs = .init(kind: .reader, count: 1)
        select(.reader)
        try await read(john11, in: model)
        try await audit("reader", context)

        guard case .dictionaries(let index) = try await model.dictionaryCatalog(for: model.dictionaryInventory)
            .load(.allDictionaries) else { throw MeasureError("the clone has no dictionaries") }
        let entries = index.sections.flatMap(\.entries)
        context.place = .dictionaries
        context.tabs = nil
        context.step = .entry
        context.steps = .init(next: (entries.first?.headwords.count ?? 0) > 1)
        await withCheckedContinuation { continuation in
            articleWaiter = continuation
            select(.dictionaries)
        }
        try await settled()
        try await audit("article", context)

        UserDefaults.standard.set(false, forKey: AIFeatures.key)
        context.aiEnabled = false
        context.place = .reader
        context.step = .chapter
        context.steps = .init(previous: true, next: true)
        context.tabs = .init(kind: .reader, count: 1)
        select(.reader)
        try await settled()
        try await audit("reader with AI off", context)
        UserDefaults.standard.set(true, forKey: AIFeatures.key)
        try await settled()

        try await countMenuRedraws(model: model, select: select, settled: settled)
        context.aiEnabled = true
        try await stepPlaces(model: model, entries: entries, context: context, select: select, plan: plan, audit: audit)
        try await studyByKeys(model: model, entries: entries, context: context, select: select, audit: audit)

        _ = try await openWriting(root: model.library.rootURL, openWindow: openWindow, surface: .prose)
        try await settled()
        context.window = .writing
        context.place = nil
        context.step = .writing
        context.tabs = nil
        context.writing = .init(id: "measured")
        try await stepWritingWindow(
            root: model.library.rootURL, openWindow: openWindow, context: &context, audit: audit
        )

        try await goThroughHistory(model: model, context: context, audit: audit)
        try await stepDocumentTabs(root: model.library.rootURL, openWindow: openWindow, context: context, audit: audit)

        if differing > 0 { throw MeasureError("the menu bar differs from LampMenuBar in \(differing) rows") }
        try await openFromFileMenu(settled: settled)
        try await goFromMenu()
        try await closeByKeys(model: model, openWindow: openWindow)
    }

    private static func todaysReadings(in model: LibraryModel, open: PlanReadingMode?) async throws -> [LampMenuContext.Group] {
        let day = LampPlanCalendar.dayNumber(for: Date()), year = LampPlanCalendar.year(for: Date())
        var plans: [LampMenuContext.Group] = []
        for plan in model.plans where model.selectedPlanIDs.contains(plan.id) {
            let readings = try await model.library.readingPlanDay(moduleID: plan.id, day: day)?.readings ?? []
            guard !readings.isEmpty else { continue }
            let isOpen = open.map { $0.planID == plan.id && $0.day == day && $0.year == year } ?? false
            plans.append(.init(title: plan.name, rows: readings.map {
                .init(id: "\(plan.id).\($0.id)", title: $0.displayDescription, isOn: isOpen && open?.activeReadingID == $0.id)
            }))
        }
        return plans
    }

    private static let john11 = 43_011_001

    /// Opens the passage at `reference` in the reader in front, and waits for
    /// it to be read in.
    private static func read(_ reference: Int, in model: LibraryModel) async throws {
        guard let translation = model.activeReader?.selectedTranslationID ?? model.translations.first?.id else {
            throw MeasureError("the clone has no translation to read")
        }
        let location = ReaderLocation.typed(reference: reference, through: reference, in: translation)
        CommandPaletteWindows.send(.route(.location(location, placement: .here))) {}
        try await waitFor("\(reference) on the page") { isReading(reference, in: model) }
        try await pause(.milliseconds(500))
    }

    private static func isReading(_ reference: Int, in model: LibraryModel) -> Bool {
        guard let reader = model.activeReader, !reader.isLoadingChapter, let chapter = reader.chapter else { return false }
        return chapter.book.id == reference / 1_000_000 && chapter.number == reference / 1_000 % 1_000
    }

    /// Counts what is drawn of the bar as the library window goes to another
    /// place, as its reader opens another tab, and as a setting that no row
    /// reads is written. It says nothing of what a focused value draws: with
    /// no key window the rows that read one have none.
    private static func countMenuRedraws(
        model: LibraryModel, select: @MainActor (LibrarySection) -> Void, settled: () async throws -> Void
    ) async throws {
        func redraws(_ change: () -> Void) async throws -> [String: Int] {
            try await settled()
            let before = CommandPaletteWindows.registry.menuRedraws
            change()
            try await settled()
            return CommandPaletteWindows.registry.menuRedraws.merging(before) { $0 - $1 }.filter { $0.value != 0 }
        }
        let place = try await redraws { select(.books) }
        select(.reader)
        let reader = model.activeReader
        guard let translation = reader?.selectedTranslationID ?? model.translations.first?.id else {
            throw MeasureError("the clone has no translation to read")
        }
        let place11 = ReaderLocation.typed(reference: john11, through: john11, in: translation)
        let tab = try await redraws { CommandPaletteWindows.send(.route(.location(place11, placement: .newTab))) {} }
        let setting = "lamp.measure.unread"
        let stored = try await redraws { UserDefaults.standard.set(true, forKey: setting) }
        UserDefaults.standard.removeObject(forKey: setting)
        recorder?.note([
            "menu redraws": ["place": place, "reader tab": tab, "setting": stored],
            "drawn since launch": CommandPaletteWindows.registry.menuRedraws,
        ])
        guard model.activeReader !== reader else { throw MeasureError("the reader opened no tab") }
        // The step pair reads the place, and the passage: each can take it
        // more than one drawing, off while a passage or a book is read in.
        // A new tab has a history of its own.
        // Books has no tabs, and the reader then has one more.
        // It has a study pane of its own too. Books offers its section to pin
        // once that is read in.
        let steps = "Go’s steps", tabs = "Window’s tabs", close = "Close", history = ["Go’s Back and Forward", "Reading History"]
        let tools = "Study’s tools", pin = "Study’s pin", text = "View’s text", aloud = "Read Aloud", note = "Add or Edit Note"
        let column = "View’s study column"
        let once = ["Go’s places", "Duplicate Tab", tabs, close, tools, note, "Link Study Tool Scrolling", column, "Layout and markers", "Translation", "Companions", "Today’s Readings"]
        guard place.filter({ ![steps, pin, text, aloud].contains($0.key) }) == Dictionary(uniqueKeysWithValues: once.map { ($0, 1) }),
              place[steps] != nil, place[pin] != nil, place[text] != nil, tab[tabs] == 1, tab[close] == 1,
              tab.allSatisfy({ ([steps, tabs, close, tools, pin, note, column, aloud] + history).contains($0.key) }), stored.isEmpty else {
            throw MeasureError("the menu bar drew \(place) for a place, \(tab) for a tab and \(stored) for a setting")
        }
    }

    /// Brings the bar's menus up to date as opening each does: SwiftUI leaves
    /// a menu's rows as they were until then, or until a key is looked for on
    /// a later turn than the change.
    private static func openMenus() {
        for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] {
            MenuRow.open(menu)
            guard ["File", "View", "Go", "Passage", "Study", "Writing"].contains(menu.title) else { continue }
            for list in menu.items.compactMap(\.submenu) { MenuRow.open(list) }
        }
    }

    /// A key typed with Command. With Shift it types one character and is
    /// known by another, which only an event of the system's own has right.
    static func commandKey(_ keyCode: UInt16, _ others: CGEventFlags = []) -> NSEvent? {
        let typed = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true)
        typed?.flags = others.union(.maskCommand)
        return typed.flatMap(NSEvent.init(cgEvent:))
    }

    /// Has `window` say that it has the keys for as long as `work` runs: no
    /// window of the copy's ever does, and what closes acts on the one that has.
    static func withKeys<T>(in window: NSWindow?, _ work: () throws -> T) rethrows -> T {
        let app = class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.keyWindow))!
        let own = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.isKeyWindow))!
        let key: @convention(block) (NSApplication) -> NSWindow? = { [weak window] _ in window }
        let isKey: @convention(block) (NSWindow) -> Bool = { [weak window] in $0 === window }
        let before = (method_setImplementation(app, imp_implementationWithBlock(key)),
                      method_setImplementation(own, imp_implementationWithBlock(isKey)))
        defer {
            method_setImplementation(app, before.0)
            method_setImplementation(own, before.1)
        }
        return try work()
    }

    /// Presses ⌘W, ⇧⌘W or ⌘0 in the window in front, with the menus as they
    /// were left, and waits for `isDone`.
    private static func pressClosing(_ chord: String, _ outcome: String, _ isDone: () -> Bool) async throws {
        guard let bar = NSApp.mainMenu, let event = commandKey(chord == "⌘0" ? 29 : 13, chord == "⇧⌘W" ? .maskShift : []) else {
            throw MeasureError("the app has no menu bar, or no key to press")
        }
        // ⌘0 is for whichever window ends up in front, which one said to have the keys would hide.
        let taken = chord == "⌘0" ? bar.performKeyEquivalent(with: event)
            : withKeys(in: CommandPaletteWindows.registry.front?.window) { bar.performKeyEquivalent(with: event) }
        guard taken else { throw MeasureError("\(chord): the bar didn't take it") }
        try await waitFor("\(chord): \(outcome)", isDone)
        try await pause(.milliseconds(500))
        guard isDone() else { throw MeasureError("\(chord): \(outcome), and then not") }
        recorder?.note(["chosen from File": ["\(chord): \(outcome)"]])
    }

    /// Presses a key of a menu's in the window in front, as AppKit gives it
    /// out: the window has it first, and the menu bar what the window leaves.
    /// A web page keeps it until it has looked, and AppKit is then given it again.
    private static func pressStudy(
        _ title: String, of menu: String = "Study", _ keyCode: UInt16, with others: CGEventFlags = [], _ outcome: String,
        _ isDone: () -> Bool
    ) async throws {
        guard let bar = NSApp.mainMenu, let window = CommandPaletteWindows.registry.front?.window,
              let event = commandKey(keyCode, others) else { throw MeasureError("no window in front, no menu bar, or no key to press") }
        let taken = withKeys(in: window) { window.performKeyEquivalent(with: event) || bar.performKeyEquivalent(with: event) }
        guard taken else { throw MeasureError("\(menu) › \(title): neither the window nor the bar took its key") }
        try await waitFor("\(menu) › \(title): \(outcome)", isDone)
        try await pause(.milliseconds(500))
        guard isDone() else { throw MeasureError("\(menu) › \(title): \(outcome), and then not") }
        recorder?.note(["chosen from \(menu)": ["\(title), by its key: \(outcome)"]])
    }

    private static func chooseStudy(_ title: String, _ outcome: String, _ isDone: () -> Bool) async throws {
        openMenus()
        guard let study = NSApp.mainMenu?.items.first(where: { $0.title == "Study" })?.submenu,
              let row = study.items.firstIndex(where: { $0.title == title && $0.isEnabled }) else {
            throw MeasureError("Study has no \(title) to choose")
        }
        study.performActionForItem(at: row)
        try await waitFor("Study › \(title): \(outcome)", isDone)
        try await pause(.milliseconds(500))
        recorder?.note(["chosen from Study": ["\(title): \(outcome)"]])
    }

    /// Opens a verse's note, and from inside it another tool. Then a tool and
    /// a pin from other places, the way back to the pin before, the place it
    /// is from, and none.
    private static func studyByKeys(
        model: LibraryModel, entries: [LampDictionaryIndex.Entry], context: LampMenuContext,
        select: @MainActor (LibrarySection) -> Void, audit: (String, LampMenuContext) async throws -> Void
    ) async throws {
        var context = context
        try await read(john11, in: model)
        guard let reader = model.activeReader, let pane = CommandPaletteWindows.registry.front?.pane else {
            throw MeasureError("no reader or study pane in front")
        }
        var place: LampLibraryPlace? { CommandPaletteWindows.registry.front?.place }
        func shows(_ showing: LampStudyPane.Showing) -> Bool {
            place == .reader && pane.column == .study && pane.study.showing == showing
        }
        reader.focusVerse(john11)
        pane.apply(.showTool(.commentary))
        try await pause(.milliseconds(500))
        let note = pane.hasNoteInTarget(john11, in: model) ? "Edit Note" : "Add Note"
        try await pressStudy(note, 45, with: .maskControl, "John 11:1’s note open, the caret in it") {
            shows(.tool(.notes)) && pane.noteToWrite == nil
                && CommandPaletteWindows.registry.front?.window?.firstResponder is TipTapWebView
        }
        context.place = .reader
        context.step = .chapter
        context.steps = .init(previous: true, next: true)
        context.bibleBooks = context.steps
        context.tabs = .init(kind: .reader, count: 2)
        // The caret is in it, and its page tells of typing only after a pause.
        context.canSave = true
        try await audit("reader, a note open", context)
        context.canSave = false
        try await pressStudy("Hide Study Tools", of: "View", 34, with: .maskShift, "from inside a note, the column shut") {
            pane.column == nil
        }
        try await audit("reader, its column shut", context)
        guard let size = CommandPaletteWindows.registry.text?.size else { throw MeasureError("the reader has no text size") }
        try await pressStudy("Larger", of: "View", 24, with: .maskShift, "the reader’s text a size up") {
            CommandPaletteWindows.registry.text?.size == size + 1
        }
        try await pressStudy("Smaller", of: "View", 27, "its size again") { CommandPaletteWindows.registry.text?.size == size }
        try await pressStudy("Show Study Tools", of: "View", 34, with: .maskShift, "the note’s tool again") { shows(.tool(.notes)) }
        try await pressStudy("Commentary", 18, "from inside a note, Commentary in its place") { shows(.tool(.commentary)) }
        select(.today)
        try await waitFor("Today in front") { place == .today }
        try await pressStudy("Notes", 20, "from Today, the Reader with Notes") { shows(.tool(.notes)) }

        var pages: [DictionaryArticlePage] = []
        for entry in entries where pages.count < 2 {
            for word in entry.headwords where pages.count < 2 {
                if let page = try await DictionaryArticlePage.read(word.place, library: model.library),
                   page.dictionaryPin.kind == .bibleDictionaryEntry { pages.append(page) }
            }
        }
        guard pages.count == 2 else { throw MeasureError("the clone has no two articles to pin") }
        let pins = pages.map(\.dictionaryPin)
        for (page, pin) in zip(pages, pins) {
            CommandPaletteWindows.send(.route(.dictionaryArticle(page.place.link))) {}
            try await waitFor("\(pin.title) in Dictionaries") {
                place == .dictionaries && CommandPaletteWindows.registry.front?.pinnable == pin
            }
            try await pressStudy("Pin \(pin.title) Beside Reader", 35, with: .maskControl, "it, beside the Reader") { shows(.pinned(pin)) }
        }
        try await pressStudy("Commentary", 18, "Commentary over the pin") { shows(.tool(.commentary)) }
        try await audit("reader, Commentary over a pin", context)
        try await pressStudy(pins[1].title, 23, "the pin again") { shows(.pinned(pins[1])) }
        pane.apply(.showTool(.commentary))
        try await chooseStudy("Back to \(pins[0].title)", "the pin before, showing") { shows(.pinned(pins[0])) }
        try await chooseStudy("Open in Dictionaries", "it in Dictionaries") {
            place == .dictionaries && CommandPaletteWindows.registry.front?.pinnable == pins[0]
        }
        try await chooseStudy("Unpin \(pins[0].title)", "nothing pinned, Dictionaries still in front") {
            place == .dictionaries && pane.study.pinned == nil
        }
        select(.reader)
        try await pause(.milliseconds(500))
        try await audit("reader with nothing pinned", context)
    }

    /// Closes the reader's tabs and then its window by ⌘W, once with the
    /// second tab only just open, and once with the palette over it. Then ⌘0 with no library window, and with
    /// one behind a writing's, and ⇧⌘W in a window with two tabs.
    private static func closeByKeys(model: LibraryModel, openWindow: OpenWindowAction) async throws {
        var front: CommandPaletteWindows.Host? { CommandPaletteWindows.registry.front }
        var libraries: [NSWindow] {
            NSApp.orderedWindows.filter { $0.isVisible && $0.identifier?.rawValue.hasPrefix("reader") == true }
        }
        func openTab() throws {
            guard let translation = model.activeReader?.selectedTranslationID ?? model.translations.first?.id else {
                throw MeasureError("the clone has no translation to read")
            }
            let location = ReaderLocation.typed(reference: john11, through: john11, in: translation)
            CommandPaletteWindows.send(.route(.location(location, placement: .newTab))) {}
        }
        func hasTabs(_ count: Int) -> Bool { front?.place == .reader && front?.tabs?.count == count }

        for window in libraries.dropFirst() { window.close() }
        CommandPaletteWindows.send(.route(.section(.reader))) {}
        try await waitFor("the Reader in front, with its tabs") { front?.place == .reader && front?.tabs != nil }
        while let count = front?.tabs?.count, count > 1 {
            try await pressClosing("⌘W", "a tab fewer, of \(count)") { hasTabs(count - 1) && libraries.count == 1 }
        }
        try openTab()
        try await waitFor("a second tab") { hasTabs(2) }
        try await keepUnsavedNote(model: model, isKept: { hasTabs(2) && libraries.count == 1 })
        // The palette first, and the tab by the ⌘W after it.
        CommandPaletteWindows.send(.palette) {}
        try await pause(.milliseconds(500))
        try await pressClosing("⌘W", "the palette gone, and both tabs still there") { hasTabs(2) && libraries.count == 1 }
        try await pressClosing("⌘W", "the tab just opened gone, and its window still there") { hasTabs(1) && libraries.count == 1 }
        // On the turn it opens.
        try openTab()
        for _ in 0..<2_000 where !hasTabs(2) {
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
        try await pressClosing("⌘W", "a tab gone on the turn it opened, and its window still there") {
            hasTabs(1) && libraries.count == 1
        }
        try await pressClosing("⌘W", "with one tab, the window closed") { libraries.isEmpty }
        try await pressClosing("⌘0", "a library window opened") { libraries.count == 1 && front?.kind == .library }
        openWindow(id: "devotional-editor", value: DevotionalEditorRequest())
        try await waitFor("a writing's window in front") { front?.kind == .writing }
        let writing = front?.window
        try await pressClosing("⌘0", "the library's in front of a writing's") {
            libraries.count == 1 && NSApp.orderedWindows.first === libraries.first && front?.kind == .library
        }
        writing?.close()
        CommandPaletteWindows.send(.route(.section(.reader))) {}
        try openTab()
        try await waitFor("several tabs") { (front?.tabs?.count ?? 0) > 1 }
        try await pressClosing("⇧⌘W", "the window closed, with its tabs") { libraries.isEmpty }
        try await pressClosing("⌘0", "a library window opened") { libraries.count == 1 && front?.kind == .library }
        try await waitFor("the Reader in front") { front?.place == .reader && front?.tabs != nil }
        while let count = front?.tabs?.count, count > 1 {
            try await pressClosing("⌘W", "a tab fewer, of \(count)") { hasTabs(count - 1) && libraries.count == 1 }
        }
        try await pressClosing("⇧⌘W", "with one tab, the window closed") { libraries.isEmpty }
    }

    /// ⌘W with a note in the tab in front that can't be saved unasked: the tab
    /// stays, with the note in place of the tool that was there. The note is
    /// then as it was stored, so the next ⌘W closes the tab.
    private static func keepUnsavedNote(model: LibraryModel, isKept: () -> Bool) async throws {
        let registry = CommandPaletteWindows.registry
        guard let pane = registry.front?.pane else { throw MeasureError("no study pane in front") }
        let beep = registry.beep
        var beeps = 0
        registry.beep = { beeps += 1 }
        defer { registry.beep = beep }
        pane.tool = LampStudyPane.Tool.commentary.rawValue
        let draft = typeOverAChangedNote(on: john11, in: pane, model: model)
        defer {
            draft.load(nil)
            pane.closeNoteDraft(draft)
        }
        try await pressClosing("⌘W", "a tab with a note changed elsewhere kept, with the note") {
            isKept() && beeps == 1 && pane.column == .study && pane.study.showing == .tool(.notes)
                && pane.noteToBringIntoView == nil && draft.isOnAPage
        }
    }

    /// Words begun from a note that isn't the one stored, so closing neither
    /// saves nor loses them, and the clone's own note is left alone.
    static func typeOverAChangedNote(on verse: Int, in pane: StudyPaneState, model: LibraryModel) -> PersonalNoteDraft {
        let draft = pane.openNoteDraft(on: verse, in: pane.target(in: model))
        draft.load(LampVerseNote(reference: verse, content: "As it was, before it changed elsewhere"))
        draft.current.content = "Typed"
        return draft
    }

    /// Presses a key a turn after the row it is for came on, with the menus
    /// as they were left: Forward after Back, and the next tab on reaching the
    /// Reader from a place with none.
    private static func pressInARow(model: LibraryModel) async throws {
        guard let reader = model.activeReader, let bar = NSApp.mainMenu else { throw MeasureError("no reader in front, or no menu bar") }
        // An event of its own each time: AppKit remembers one the bar didn't take.
        func press(_ keyCode: UInt16, _ others: CGEventFlags = []) -> Bool {
            commandKey(keyCode, others).map(bar.performKeyEquivalent(with:)) ?? false
        }
        func turn(until isReady: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(15)
            repeat {
                guard ContinuousClock.now < deadline else { throw MeasureError("nothing for a second key to do in 15 seconds") }
                await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
            } while !isReady()
        }
        let john12 = john11 + 1_000
        try await read(john11, in: model)
        try await read(john12, in: model)
        guard !reader.canGoForwardInHistory, !press(30) else { throw MeasureError("Go › Forward: on, with nothing to go forward to") }
        guard press(33) else { throw MeasureError("Go › Back: the bar didn't take its key") }
        try await turn(until: { reader.canGoForwardInHistory })
        guard press(30) else { throw MeasureError("Go › Forward: its key not taken straight after Back's") }
        try await waitFor("John 12 again") { isReading(john12, in: model) && !reader.canGoForwardInHistory }
        recorder?.note(["chosen from Go": ["Forward, by its key straight after Back's: John 12 again"]])

        CommandPaletteWindows.send(.route(.section(.books))) {}
        try await waitFor("Books, with no tabs") {
            CommandPaletteWindows.registry.front?.place == .books && CommandPaletteWindows.registry.tabs == nil
        }
        try await pause(.milliseconds(500))
        openMenus()
        CommandPaletteWindows.send(.route(.section(.reader))) {}
        try await turn(until: { CommandPaletteWindows.registry.tabs != nil })
        guard press(30, .maskShift) else { throw MeasureError("Window › Show Next Tab: its key not taken on reaching the Reader") }
        try await waitFor("the reader's other tab") { model.activeReader !== reader }
        recorder?.note(["chosen from Window": ["Show Next Tab, by its key on reaching the Reader: the other tab"]])
        try await pause(.milliseconds(500))
        try await pressStep("Show Previous Tab", "the first again") { model.activeReader === reader }
        try await read(john11, in: model)
    }

    /// Presses the key of a row that steps: one of Go's pairs, Back or
    /// Forward, or Window's pair for tabs. The bar takes it with its menus as
    /// they were left. Then waits for `isDone`.
    private static func pressStep(_ title: String, _ outcome: String, _ isDone: () -> Bool) async throws {
        let isTab = title.hasSuffix(" Tab"), menu = isTab ? "Window" : "Go"
        let isBracket = isTab || ["Back", "Forward"].contains(title)
        let forward = title.contains("Next ") || title == "Forward"
        let arrow = isBracket ? (forward ? "]" : "[")
            : String(UnicodeScalar(forward ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey)!)
        var modifiers: NSEvent.ModifierFlags = isTab ? [.command, .shift] : isBracket ? .command
            : [.command, .option, .function, .numericPad]
        if title.hasSuffix("Bible Book") { modifiers.insert(.shift) }
        let keyCode: UInt16 = isBracket ? (forward ? 30 : 33) : (forward ? 124 : 123)
        let event = isTab ? commandKey(keyCode, .maskShift) : NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: arrow, charactersIgnoringModifiers: arrow, isARepeat: false,
            keyCode: keyCode
        )
        guard let bar = NSApp.mainMenu, let event else { throw MeasureError("the app has no menu bar, or no key to press") }
        guard bar.performKeyEquivalent(with: event) else { throw MeasureError("\(menu) › \(title): the bar didn't take its key") }
        try await waitFor("\(menu) › \(title): \(outcome)", isDone)
        try await pause(.milliseconds(500))
        guard isDone() else { throw MeasureError("\(menu) › \(title): \(outcome), and then not") }
        openMenus()
        let rows = bar.items.first { $0.title == menu }?.submenu?.items.map(\.title) ?? []
        guard rows.contains(title) else { throw MeasureError("\(menu) has no \(title)") }
        recorder?.note(["chosen from \(menu)": ["\(title), by its key: \(outcome)"]])
    }

    /// Steps the reader's two tabs and then two of Search's, each way and
    /// past the end, by Window's keys.
    private static func stepTabs(
        model: LibraryModel, context: LampMenuContext, audit: (String, LampMenuContext) async throws -> Void
    ) async throws {
        var context = context
        guard let first = model.activeReader else { throw MeasureError("no reader in front") }
        try await pressStep("Show Next Tab", "the reader's other tab") { model.activeReader !== first }
        try await pressStep("Show Next Tab", "the first again, after the last") { model.activeReader === first }
        try await pressStep("Show Previous Tab", "the last, before the first") { model.activeReader !== first }
        try await pressStep("Show Previous Tab", "the first again") { model.activeReader === first }
        try await pressInARow(model: model)

        // The window's searches, kept as they change. Both are asked for in one
        // turn: neither takes the other's place.
        func searches() -> SearchTabCollection? {
            SearchTabSessionStore.sessions().first.map { SearchTabSessionStore.load(session: $0, resumingLastSession: false) }
        }
        let words = ["waited", "wept"]
        for words in words { CommandPaletteWindows.send(.route(.search(words))) {} }
        try await waitFor("a tab for each of two searches") {
            searches()?.tabs.map(\.query) == words && searches()?.selected.query == words.last
                && CommandPaletteWindows.registry.front?.place == .search
        }
        try await pause(.milliseconds(500))
        context.place = .search
        context.step = .none
        context.steps = .init()
        context.bibleBooks = .init()
        context.tabs = .init(kind: .search, count: 2)
        try await audit("two searches", context)
        try await pressStep("Show Next Tab", "the first search, after the last") { searches()?.selected.query == "waited" }
        try await pressStep("Show Previous Tab", "the last again") { searches()?.selected.query == "wept" }
        guard model.activeReader === first else { throw MeasureError("the reader's tab changed behind Search") }
    }

    /// Steps the documents of a writing in a window of its own by Window's
    /// keys, the prose among them.
    private static func stepDocumentTabs(
        root: URL, openWindow: OpenWindowAction, context: LampMenuContext, audit: (String, LampMenuContext) async throws -> Void
    ) async throws {
        for writing in try await LampLibrary(rootURL: root).personalDevotionals() {
            guard let window = OpenWritingEditors.window(showing: writing.id),
                  CommandPaletteWindows.registry.host(of: window)?.kind == .writing else { continue }
            window.close()
            try await waitFor("a writing's window closed") { !OpenWritingEditors.isOpen(writing.id) }
        }
        _ = try await openWriting(root: root, openWindow: openWindow, surface: .companion)
        guard let editor = editorControls else { throw MeasureError("the editor gave the harness no way in") }
        let tabs = editor.tabs()
        guard tabs.shown.count > 2, let start = tabs.shown.firstIndex(of: tabs.front) else {
            throw MeasureError("the writing has too few tabs: \(tabs)")
        }
        var context = context
        context.tabs = try await documentTabs()
        guard let steps = CommandPaletteWindows.registry.front?.steps else { throw MeasureError("the writing has no list to step through") }
        context.steps = steps.ends
        try await audit("writing window with several documents", context)
        for (title, way) in [("Show Next Tab", 1), ("Show Previous Tab", tabs.shown.count - 1)] {
            for step in 1...tabs.shown.count {
                let next = tabs.shown[(start + step * way) % tabs.shown.count]
                try await pressStep(title, next ?? "the prose") { editor.tabs().front == next }
            }
        }
        guard let window = CommandPaletteWindows.registry.front?.window else { throw MeasureError("no writing's window in front") }
        while case let count = editor.tabs().shown.count, count > 1 {
            try await pressClosing("⌘W", "a document's tab fewer, of \(count)") {
                editor.tabs().shown.count == count - 1 && window.isVisible
            }
        }
        try await pressClosing("⌘W", "with one tab, the writing's window closed") { !window.isVisible }
    }

    /// The tabs of the writing in front, as its editor has them, once its
    /// window has told the bar. One with no documents has no tab bar to tell.
    private static func documentTabs() async throws -> LampMenuContext.Tabs {
        guard let editor = editorControls else { throw MeasureError("the editor gave the harness no way in") }
        var tabs: LampMenuContext.Tabs { .init(kind: .document, count: editor.tabs().shown.count) }
        try await waitFor("the writing's window in front, with its tabs") { (CommandPaletteWindows.registry.tabs?.count ?? 1) == tabs.count }
        try await pause(.milliseconds(500))
        return tabs
    }

    private static func waitFor(_ outcome: String, _ isDone: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !isDone() {
            guard ContinuousClock.now < deadline else {
                let front = CommandPaletteWindows.registry.front, steps = front?.steps
                throw MeasureError("not so in 15 seconds: \(outcome); in front \(front?.window?.identifier?.rawValue ?? "none") "
                    + "on \(front?.place?.rawValue ?? "no place"), stepping by \(steps.map { "\($0)" } ?? "nothing")")
            }
            try await pause(.milliseconds(100))
        }
    }

    /// Steps there and back by Go's pair in each place of the library window
    /// that has one: the Reader, alone, beside a pinned headword's chips and
    /// in plan mode; a book's sections; and Writing. Then a place with none.
    /// In the Reader also a Bible book on and back, and out of the plan, by
    /// Back to a passage it doesn't hold and by Exit Plan Mode.
    private static func stepPlaces(
        model: LibraryModel, entries: [LampDictionaryIndex.Entry], context: LampMenuContext,
        select: @MainActor (LibrarySection) -> Void, plan: Binding<PlanReadingMode?>,
        audit: (String, LampMenuContext) async throws -> Void
    ) async throws {
        var context = context
        func show(
            _ place: LampLibraryPlace, _ step: LampMenuContext.Step, _ ends: LampMenuContext.Ends = .init(),
            books: LampMenuContext.Ends = .init()
        ) {
            context.place = place
            context.step = step
            context.steps = ends
            context.bibleBooks = books
            context.tabs = place == .reader && step != .planReading ? .init(kind: .reader, count: 2) : nil
        }
        let onward = LampMenuContext.Ends(next: true), both = LampMenuContext.Ends(previous: true, next: true)
        let john12 = john11 + 1_000

        try await read(john11, in: model)
        try await pressStep("Next Chapter", "John 12") { isReading(john12, in: model) }
        try await pressStep("Previous Chapter", "John 11 again") { isReading(john11, in: model) }
        try await pressStep("Next Bible Book", "Acts 1") { isReading(44_001_001, in: model) }
        try await pressStep("Previous Bible Book", "John 1") { isReading(43_001_001, in: model) }
        guard let books = model.activeReader?.books, let first = books.first, let last = books.last else {
            throw MeasureError("the reader has no books")
        }
        try await read(first.id * 1_000_000 + 1_001, in: model)
        show(.reader, .chapter, onward, books: onward)
        try await audit("the Bible's first chapter", context)
        try await read(last.id * 1_000_000 + last.chapterCount * 1_000 + 1, in: model)
        show(.reader, .chapter, .init(previous: true), books: .init(previous: true))
        try await audit("the Bible's last chapter", context)
        try await read(john11, in: model)
        try await stepTabs(model: model, context: context, audit: audit)

        var book: (id: String, first: LampBookSection)?
        for candidate in try await model.library.bookModules() where book == nil {
            let sections = try await model.library.bookSections(moduleID: candidate.id)
            if sections.count > 1, sections[0].title != sections[1].title { book = (candidate.id, sections[0]) }
        }
        guard let book, let library = CommandPaletteWindows.frontmostLibrary() else {
            throw MeasureError("the clone has no book to step through, or no library window")
        }
        CommandPaletteWindows.send(.route(.book(moduleID: book.id, sectionID: book.first.id))) {}
        try await waitFor("the book open") { library.subtitle == book.first.title }
        try await pause(.milliseconds(500))
        show(.books, .section, onward)
        try await audit("a book's first section", context)
        try await pressStep("Next Section", "another section") { library.subtitle != book.first.title }
        try await pressStep("Previous Section", "the first again") { library.subtitle == book.first.title }

        select(.devotionals)
        try await waitFor("a writing open in Writing") { listControls?.openID() != nil }
        guard let list = listControls, let first = list.editableIDs().first else {
            throw MeasureError("the clone has no writing in Writing")
        }
        list.select(first)
        try await waitFor("the first writing open") { list.openID() == first }
        // Two or more, as `openWriting` and the writing window need as well.
        try await pressStep("Next Writing", "another writing") { list.openID() != nil && list.openID() != first }
        try await pressStep("Previous Writing", "the first again") { list.openID() == first }

        guard let entry = entries.first(where: { $0.headwords.count > 1 }),
              let page = try await DictionaryArticlePage.read(entry.headwords[0].place, library: model.library) else {
            throw MeasureError("the clone has no headword with two entries")
        }
        select(.reader)
        guard let pane = CommandPaletteWindows.registry.front?.pane else { throw MeasureError("no study pane in front") }
        pane.pinBesideReader(page.dictionaryPin)
        try await waitFor("the pin's chips showing") { showsPinnedEntries(in: pane) }
        try await pause(.milliseconds(500))
        show(.reader, .chapter, both, books: both)
        try await audit("reader with a pin's chips", context)
        var isPinned: Bool { pane.study.showing == .pinned(page.dictionaryPin) }
        try await pressStep("Next Chapter", "John 12, the pin as it was") { isReading(john12, in: model) && isPinned }
        try await pressStep("Previous Chapter", "John 11, the pin as it was") { isReading(john11, in: model) && isPinned }

        // John 11, Psalm 23 and Romans 8, opened as a plan's row opens them.
        let readings = [(john11, 57), (19_023_001, 6), (45_008_001, 39)].enumerated().map { index, passage in
            LampPlanReading(id: index, startReference: passage.0, endReference: passage.0 + passage.1 - 1)
        }
        let opened = PlanReadingMode(
            planID: "lamp.measure", planName: "Measured", day: 1, year: 2026, readings: readings, activeReadingID: 0)
        plan.wrappedValue = opened
        func isOnReading(_ index: Int) -> Bool {
            guard let reader = model.activeReader else { return false }
            return plan.wrappedValue?.activeReadingID == index && !reader.isLoadingPlanReading
                && reader.loadedPlanReadingRequest?.startReference == readings[index].startReference
                && isReading(readings[index].startReference, in: model)
        }
        try await waitFor("the plan's first reading open") { isOnReading(0) }
        try await pause(.milliseconds(500))
        show(.reader, .planReading, onward)
        try await audit("a plan's first reading, a pin's chips beside it", context)
        // Within the reading, only the page's scrolling shows that Back did anything.
        guard let page = model.activeReader?.scrollMemory else { throw MeasureError("no reader") }
        try await read(john11 + 43, in: model)
        try await waitFor("the plan's page on John 11:44") { (page.offset ?? 0) > 100 && isOnReading(0) }
        try await pressStep("Back", "the top of the reading") { page.offset == 0 && isOnReading(0) }
        try await pressStep("Next Plan Reading", "the second reading") { isOnReading(1) }
        show(.reader, .planReading, both)
        try await audit("a plan's second reading", context)
        try await pressStep("Next Plan Reading", "the last reading") { isOnReading(2) }
        show(.reader, .planReading, .init(previous: true))
        try await audit("a plan's last reading", context)
        try await pressStep("Previous Plan Reading", "the second again") { isOnReading(1) }

        // Back through the readings, and then to what was read before them.
        guard let reader = model.activeReader else { throw MeasureError("no reader") }
        while plan.wrappedValue != nil {
            let visits = reader.recentLocations
            guard let start = visits.first?.startReference else { throw MeasureError("no passage before the plan") }
            let isInPlan = readings.contains { ($0.startReference...$0.endReference).contains(start) }
            try await pressStep("Back", isInPlan ? "\(start), a reading of the plan" : "\(start), out of the plan") {
                reader.recentLocations.count == visits.count - 1 && isReading(start, in: model)
                    && (plan.wrappedValue != nil) == isInPlan
            }
        }
        guard isReading(john12, in: model) || isReading(john11, in: model) else { throw MeasureError("Back out of the plan went elsewhere") }
        show(.reader, .chapter, both, books: both)
        try await audit("back out of a plan", context)
        plan.wrappedValue = opened
        try await read(john11, in: model)
        try await waitFor("the plan's first reading open again") { isOnReading(0) }
        try await pause(.milliseconds(500))
        openMenus()
        guard let go = NSApp.mainMenu?.items.first(where: { $0.title == "Go" })?.submenu,
              let exit = go.items.firstIndex(where: { $0.title == "Exit Plan Mode" }) else {
            throw MeasureError("Go has no Exit Plan Mode")
        }
        go.performActionForItem(at: exit)
        try await waitFor("chapters again out of the plan") {
            plan.wrappedValue == nil && CommandPaletteWindows.registry.steps?.kind == .chapter
        }
        recorder?.note(["chosen from Go": ["Exit Plan Mode: chapters again"]])

        select(.today)
        try await waitFor("Today, with nothing to step by") {
            CommandPaletteWindows.registry.front?.place == .today && CommandPaletteWindows.registry.steps == nil
        }
        try await pause(.milliseconds(500))
        show(.today, .none)
        try await audit("today, a pin in the reader", context)
        select(.reader)
        try await pause(.milliseconds(500))
    }

    /// Back and Forward by their keys, and the list between them: from a
    /// writing's window, which the library's comes in front of, and from
    /// Books, each landing in the Reader. Then Clear History, which leaves
    /// Books where it is.
    private static func goThroughHistory(
        model: LibraryModel, context: LampMenuContext, audit: (String, LampMenuContext) async throws -> Void
    ) async throws {
        var context = context
        var front: CommandPaletteWindows.Host? { CommandPaletteWindows.registry.front }
        guard front?.kind == .writing, let reader = model.activeReader else { throw MeasureError("no writing's window in front") }
        func isInReader(at location: ReaderLocation?) -> Bool {
            front?.kind == .library && front?.place == .reader && !reader.isLoadingChapter
                && reader.selectedBookNumber == location?.bookNumber && reader.selectedChapterNumber == location?.chapterNumber
        }
        func goToBooks() async throws {
            CommandPaletteWindows.send(.route(.section(.books))) {}
            try await waitFor("Books in front") { front?.place == .books }
            try await pause(.milliseconds(500))
        }
        func choose(_ row: Int) throws {
            openMenus()
            guard let list = NSApp.mainMenu?.items.first(where: { $0.title == "Go" })?.submenu?.items
                .first(where: { $0.title == "Reading History" })?.submenu, list.items.count > row else {
                throw MeasureError("Reading History has no row \(row + 1)")
            }
            list.performActionForItem(at: row < 0 ? list.items.count - 1 : row)
        }
        let latest = reader.currentLocation, visits = reader.recentLocations
        guard visits.count > 2 else { throw MeasureError("the reader has been nowhere") }
        try await pressStep("Back", "from a writing's window, the Reader on the passage before") { isInReader(at: visits[0]) }
        try await goToBooks()
        try await pressStep("Back", "from Books, the Reader on the one before that") { isInReader(at: visits[1]) }
        try await pressStep("Forward", "the later passage") { isInReader(at: visits[0]) }
        try await goToBooks()
        try await pressStep("Forward", "from Books, the Reader where it was") { isInReader(at: latest) }
        try await goToBooks()
        try choose(2)
        try await waitFor("the Reader on the third passage of the list") { isInReader(at: visits[2]) }
        try await goToBooks()
        try choose(-1)
        try await waitFor("the history cleared") { reader.recentLocations.isEmpty && front?.visits == [] }
        try await pause(.milliseconds(500))
        guard front?.place == .books, reader.selectedChapterNumber == visits[2].chapterNumber else { throw MeasureError("Clear History went somewhere") }
        recorder?.note(["chosen from Go": ["Reading History's third passage: the Reader on it", "Clear History: Books still in front"]])
        context.window = .library
        context.place = .books
        context.writing = nil
        context.tabs = nil
        // The book left open, at its first section.
        context.step = .section
        context.steps = .init(next: true)
        guard front?.steps != nil else { throw MeasureError("Books came back to its shelf, not the book left open") }
        try await audit("books, the history cleared", context)
    }

    /// Steps the writing's window once and back, its list as the library has
    /// it, sorted here. Then a second window on the writing it stepped to,
    /// back towards the first's, which is passed over, or comes forward
    /// where nothing lies past it.
    private static func stepWritingWindow(
        root: URL, openWindow: OpenWindowAction, context: inout LampMenuContext, audit: (String, LampMenuContext) async throws -> Void
    ) async throws {
        let ids = try await LampLibrary(rootURL: root).personalDevotionals()
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.map(\.id)
        guard ids.count > 1, let index = ids.firstIndex(where: OpenWritingEditors.isOpen) else {
            throw MeasureError("the clone has no second writing, or none is open")
        }
        func ends(_ index: Int) -> LampMenuContext.Ends { .init(previous: index > 0, next: index + 1 < ids.count) }
        context.steps = ends(index)
        context.tabs = try await documentTabs()
        try await audit("writing window", context)
        let windows = NSApp.orderedWindows.filter(\.isVisible).count
        let forward = index + 1 < ids.count, other = index + (forward ? 1 : -1)
        func shows(_ index: Int, not left: Int) -> Bool {
            OpenWritingEditors.isOpen(ids[index]) && !OpenWritingEditors.isOpen(ids[left])
                && NSApp.orderedWindows.filter(\.isVisible).count == windows
        }
        let names = ["Previous Writing", "Next Writing"]
        try await pressStep(names[forward ? 1 : 0], "the next in the window's list") { shows(other, not: index) }
        context.steps = ends(other)
        context.tabs = try await documentTabs()
        try await audit("writing window, stepped", context)
        try await pressStep(names[forward ? 0 : 1], "the first again") { shows(index, not: other) }
        context.steps = ends(index)

        let first = OpenWritingEditors.window(showing: ids[index])
        openWindow(id: "devotional-editor", value: DevotionalEditorRequest(devotionalID: ids[other]))
        try await waitFor("a second writing's window in front") {
            guard let second = OpenWritingEditors.window(showing: ids[other]) else { return false }
            return second !== first && CommandPaletteWindows.registry.front?.window === second
        }
        try await pause(.milliseconds(500))
        let past = index + (forward ? -1 : 1)
        if ids.indices.contains(past) {
            try await pressStep(names[forward ? 0 : 1], "the one past the writing open elsewhere") {
                OpenWritingEditors.isOpen(ids[past]) && OpenWritingEditors.isOpen(ids[index])
                    && !OpenWritingEditors.isOpen(ids[other])
            }
            OpenWritingEditors.window(showing: ids[past])?.close()
        } else {
            try await pressStep(names[forward ? 0 : 1], "the window with the only one left") {
                NSApp.orderedWindows.first === first && OpenWritingEditors.isOpen(ids[other])
            }
            OpenWritingEditors.window(showing: ids[other])?.close()
        }
        try await waitFor("the second window closed") { NSApp.orderedWindows.filter(\.isVisible).count == windows }
    }

    /// Chooses Go's rows from where they are hardest to answer: the passage
    /// field from another place, a place from a writing's window, and each of
    /// the two fields with no library window open.
    private static func goFromMenu() async throws {
        var libraries: [NSWindow] {
            NSApp.orderedWindows.filter { $0.isVisible && $0.identifier?.rawValue.hasPrefix("reader") == true }
        }
        var place: LampLibraryPlace? { CommandPaletteWindows.registry.front?.place }
        var hasPassageField: Bool {
            NSApp.windows.contains { $0.isVisible && $0.parent != nil && $0.parent === libraries.first }
        }
        var hasPalette: Bool {
            func holds(_ view: NSView?) -> Bool {
                guard let view else { return false }
                return (view as? NSTextField)?.accessibilityLabel() == CommandPaletteScope.everything.placeholder
                    || view.subviews.contains(where: holds)
            }
            return holds(libraries.first?.contentView)
        }
        func choose(_ title: String, _ outcome: String, _ isDone: () -> Bool) async throws {
            guard let go = NSApp.mainMenu?.items.first(where: { $0.title == "Go" })?.submenu,
                  let row = go.items.firstIndex(where: { $0.title == title }) else {
                throw MeasureError("Go has no \(title)")
            }
            go.performActionForItem(at: row)
            let deadline = ContinuousClock.now + .seconds(15)
            while !isDone() {
                guard ContinuousClock.now < deadline else {
                    let front = CommandPaletteWindows.registry.front
                    let order = NSApp.orderedWindows.filter(\.isVisible).map { $0.identifier?.rawValue ?? $0.className }
                    throw MeasureError("Go › \(title): not \(outcome); in front \(front?.window?.identifier?.rawValue ?? "none") "
                        + "on \(front?.place?.rawValue ?? "no place"), of \(order.joined(separator: ", "))")
                }
                try await pause(.milliseconds(100))
            }
            // Whatever would undo it comes after.
            try await pause(.milliseconds(500))
            guard isDone() else { throw MeasureError("Go › \(title): \(outcome), and then not") }
            chosen.append("\(title): \(outcome)")
        }
        var chosen: [String] = []
        try await choose("Books", "Books in front") { place == .books && NSApp.orderedWindows.first === libraries.first }
        try await choose("Go to Passage or Search…", "the field open in the Reader") { place == .reader && hasPassageField }
        try await choose("Go to Anything…", "the palette open and the field gone") { hasPalette && !hasPassageField }
        try await choose("Go to Anything…", "the palette gone") { !hasPalette }
        try await choose("Go to Passage or Search…", "the field open again") { place == .reader && hasPassageField }
        try await choose("Books", "Books with no field") { place == .books && !hasPassageField }
        try await choose("Reader", "the Reader with no field") { place == .reader && !hasPassageField }
        for (title, outcome, isDone) in [
            ("Go to Passage or Search…", "a window opened, its field open", { hasPassageField }),
            ("Go to Anything…", "a window opened, its palette open", { hasPalette }),
            ("Writing", "a window opened on Writing", { place == .writing }),
        ] as [(String, String, () -> Bool)] {
            libraries.forEach { $0.close() }
            guard libraries.isEmpty, place == nil else { throw MeasureError("a library window closed is still in front") }
            try await choose(title, outcome) { libraries.count == 1 && isDone() }
        }
        recorder?.note(["chosen from Go": chosen])
    }

    /// Chooses the rows of File that stand in for the system's own: each
    /// opens its window, a new one every time except Import or Create
    /// Content's, which no other menu lists and which comes forward again.
    private static func openFromFileMenu(settled: () async throws -> Void) async throws {
        func windows(_ scene: String) -> [NSWindow] {
            NSApp.orderedWindows.filter { $0.isVisible && $0.identifier?.rawValue.hasPrefix(scene) == true }
        }
        func choose(_ title: String) async throws {
            guard let file = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu,
                  let row = file.items.firstIndex(where: { $0.title == title }) else {
                throw MeasureError("File has no \(title)")
            }
            file.performActionForItem(at: row)
            try await settled()
        }
        var opened: [String: Int] = [:]
        for (title, scene, more) in [
            ("New Window", "reader", 1), ("New Writing Window", "devotional-editor", 1),
            ("New Book Reader Window", "book-reader", 1), ("New Book Reader Window", "book-reader", 1),
            ("Import or Create Content…", "add-to-library", 1), ("Import or Create Content…", "add-to-library", 0),
        ] {
            let before = windows(scene).count
            // Behind another window, so that coming forward shows.
            if more == 0 { windows("reader").first?.orderFront(nil) }
            try await choose(title)
            let now = windows(scene)
            opened[title] = now.count
            guard now.count == before + more, NSApp.orderedWindows.first == now.first else {
                throw MeasureError("File › \(title): \(before) \(scene) windows, then \(now.count); in front, "
                    + (NSApp.orderedWindows.first?.identifier?.rawValue ?? "none"))
            }
            // The one window here that doesn't register is the add window.
            guard scene == "add-to-library" || CommandPaletteWindows.registry.front?.window === now.first else {
                throw MeasureError("File › \(title): the menu bar doesn't read the window it opened")
            }
        }
        recorder?.note(["windows after choosing": opened])
    }
}

// MARK: - Browsing writings

extension LampMeasure {
    /// Stepping through the writing list in the library window: rows chosen
    /// one after another, as a reader clicks down the list or holds an arrow
    /// key, each of the writer's own opening in the editor as it is chosen.
    struct BrowseMeasure {
        let name: String
        /// The pause before each row is chosen.
        let gap: Duration
    }

    static let browseMeasures: [BrowseMeasure] = [
        // Twelve rows, 600 ms apart, each opening an editor of its own:
        // timed from its choosing to "drawn", the main thread next going
        // idle, then "text", its page showing the writing. Nothing may be
        // written to the clone (`LibraryState`).
        BrowseMeasure(name: "writing-browse", gap: .milliseconds(600)),
        // Twelve rows 40 ms apart, as a held arrow key would choose them, but
        // chosen directly, not through the list's arrow-key handling or its
        // scrolling; editing, timed as one:
        // from the last row being due to its "drawn", and to "settled", its
        // page showing its text; the pages loaded are noted. Nothing may be
        // written.
        BrowseMeasure(name: "writing-browse-held", gap: .milliseconds(40)),
    ]

    /// What the harness may do in the library window's writing list, handed
    /// over as the list appears.
    struct ListControls {
        let writingCount: @MainActor () -> Int
        /// The writings that can be edited, in the list's order.
        let editableIDs: @MainActor () -> [String]
        /// Chooses a row, as a click does.
        let select: @MainActor (String) -> Void
        /// The writing the pane's editor has open, if any.
        let openID: @MainActor () -> String?
        /// The library model's count of writing changes.
        let revision: @MainActor () -> Int
    }

    private static var listControls: ListControls?
    private static var listWaiter: CheckedContinuation<ListControls, Never>?

    /// Called by the library window's writing list as it appears.
    static func writingListAppeared(_ controls: ListControls) {
        guard launch != nil else { return }
        listControls = controls
        if let waiter = listWaiter {
            listWaiter = nil
            waiter.resume(returning: controls)
        }
    }

    private static func browse(
        _ measure: BrowseMeasure, root: URL, showWriting: () -> Void, recorder: Recorder
    ) async throws {
        // The list's controls as last registered, if Writing is already
        // showing: choosing it again would not make it appear again.
        // The library's files as they were before Writing showed: it opens
        // its first row in the editor, and a write made by that opening is
        // caught as well.
        let filesBefore = try LibraryState(root: root, revision: 0).files
        showWriting()
        let list: ListControls
        if let registered = listControls {
            list = registered
        } else {
            list = await withCheckedContinuation { continuation in listWaiter = continuation }
        }
        // The writings are read after the reader is ready, and may not be
        // listed yet.
        var editable = list.editableIDs()
        let listDeadline = ContinuousClock.now + .seconds(30)
        while editable.count < 4, ContinuousClock.now < listDeadline {
            try await pause(.milliseconds(250))
            editable = list.editableIDs()
        }
        // Writing opens on its first row, in the editor if it is the
        // writer's own: left to settle, and stepped from elsewhere, so the
        // first row timed loads a page of its own.
        try await pause(.seconds(2))
        if let open = list.openID() {
            editable = editable.filter { $0 != open } + editable.filter { $0 == open }
        }
        guard editable.count >= 4 else {
            throw MeasureError("the clone's list has \(editable.count) writings to edit; it needs four")
        }
        // The first thirteen with text in the list's order, with the longest
        // writing among them: the first is where the stepping starts. Not an
        // empty one, whose page has no text to wait for (`writingPageLoaded`).
        let writings = try await LampLibrary(rootURL: root).personalDevotionals()
        // By its text, not its bytes: a body of white space loads as an
        // empty document.
        let withText = Set(writings.filter {
            !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.map(\.id))
        editable = editable.filter(withText.contains)
        guard editable.count >= 4 else {
            throw MeasureError("the clone's list has \(editable.count) writings with text to edit; it needs four")
        }
        var rows = Array(editable.prefix(13))
        if let longest = writings.filter({ editable.contains($0.id) })
            .max(by: { $0.content.utf8.count < $1.content.utf8.count }), !rows.contains(longest.id) {
            rows[rows.count - 1] = longest.id
        }
        recorder.note([
            "rows": rows.count - 1,
            "longest bytes": writings.map(\.content.utf8.count).max() ?? 0,
            "gap ms": milliseconds(measure.gap),
        ])

        // The model's count taken here, once Writing's first editor has
        // settled; its files from before Writing showed.
        let before = LibraryState(files: filesBefore, revision: list.revision())
        // Chosen, the writer's own writing opens in the editor.
        let window = await page(for: nil, writing: rows[0]) { list.select(rows[0]) }.window
        // The toolbar's items, kept from one writing to the next. The items
        // themselves, held until compared: an item freed in a switch could
        // leave its address to its replacement.
        func toolbarItems() -> [NSToolbarItem] {
            window?.toolbar?.items ?? []
        }
        var itemsKept: [Int] = []
        var itemsShown: [Int] = []
        try await pause(.seconds(2))
        let pagesBefore = pagesLoaded

        let steps = rows.dropFirst()
        // Each row is due a gap after the last was due, not after it was
        // drawn: a held key repeats at its own rate, and repeats that arrive
        // while the main thread is busy run back to back once it is free.
        // Each is timed from when it was due, so the sleep is asked to wake
        // on time: the system's default slack, counted in every sample, added
        // about 10 ms to each.
        let clock = ContinuousClock()
        var due = clock.now
        for (index, id) in steps.enumerated() {
            due += measure.gap
            try await clock.sleep(until: due, tolerance: .zero)
            let isLast = index == steps.count - 1
            // Held, the rows before the last are chosen and not timed: rows
            // chosen while the main thread is busy are drawn together, if at
            // all, so a time for each would count rows never drawn.
            if measure.gap < .milliseconds(300), !isLast {
                list.select(id)
                // A turn of its own, as AppKit gives each key event: rows
                // chosen back to back in one turn never reached the list's
                // handler, which saw only a selection the table wrote back.
                await mainQueueTurn()
                continue
            }
            let sample = recorder.begin(at: due)
            do {
                let itemsBefore = toolbarItems()
                // The page's load is waited on from before the choosing, so a
                // page that loads at once is not missed; and only this
                // writing's, so a page still loading for the last is not
                // taken for it.
                // Ended once both stages are in, in whichever order they come:
                // the page can report its text before the main thread goes
                // idle.
                var stagesLeft = 2
                let reached = { (stage: String, at: ContinuousClock.Instant) in
                    sample.reach(stage, at: at)
                    stagesLeft -= 1
                    if stagesLeft == 0 { sample.end() }
                }
                _ = await page(for: nil, writing: id) {
                    onNextIdle { reached("drawn", $0) }
                    list.select(id)
                }
                reached(measure.gap >= .milliseconds(300) ? "text" : "settled", .now)
                let itemsAfter = toolbarItems()
                itemsKept.append(itemsAfter.filter { item in itemsBefore.contains { $0 === item } }.count)
                itemsShown.append(itemsAfter.count)
                // Paced, the next row is due a gap after this one's page
                // showed: a page slower than the gap would otherwise charge
                // its wait to the next row.
                if measure.gap >= .milliseconds(300) { due = clock.now }
            }
        }
        // The last row's "drawn", made as the main thread next goes idle,
        // before the samples are counted.
        try await pause(.milliseconds(200))
        recorder.note([
            "pages loaded": pagesLoaded - pagesBefore,
            "toolbar items kept": itemsKept,
            "toolbar items shown": itemsShown,
        ])

        // Then back to the first row, so the last row's editor goes too,
        // and the editors' leaving saves given time to land: a save made
        // only on leaving is caught for the last row too.
        _ = await page(for: nil, writing: rows[0]) { list.select(rows[0]) }
        await mainQueueTurn()
        try await pause(.seconds(3))
        guard LampPendingWrites.shared.isQuiet else {
            throw MeasureError("writes were still in flight three seconds after the last row")
        }
        let after = try LibraryState(root: root, revision: list.revision())
        let changes = before.changes(to: after)
        guard changes.isEmpty else {
            throw MeasureError("stepping through writings wrote to the library: \(changes.joined(separator: "; "))")
        }
        recorder.note(["library unchanged": true])
    }

    /// What a browse must leave as it was: the library model's count of
    /// writing changes, and the path, size and date of every file under the
    /// library root but SQLite's shared-memory index.
    struct LibraryState {
        let revision: Int
        let files: [String: String]

        init(files: [String: String], revision: Int) {
            self.files = files
            self.revision = revision
        }

        init(root: URL, revision: Int) throws {
            self.revision = revision
            var files: [String: String] = [:]
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
                throw MeasureError("can't list \(root.path)")
            }
            let prefix = root.standardizedFileURL.path + "/"
            // Not the derived indexes: a Strong's index rebuilt in the
            // background after launch is no writing's doing.
            for case let url as URL in walk where !url.lastPathComponent.hasSuffix("-shm")
                && !url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/Indexes/") {
                // A URL caches its values; each walk makes new ones.
                let values = try url.resourceValues(forKeys: Set(keys))
                guard values.isRegularFile == true else { continue }
                let path = url.standardizedFileURL.path.replacingOccurrences(of: prefix, with: "")
                let date = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                files[path] = "\(values.fileSize ?? -1) bytes, \(date)"
            }
            self.files = files
        }

        func changes(to after: LibraryState) -> [String] {
            var found: [String] = []
            if after.revision != revision { found.append("writing revision \(revision) → \(after.revision)") }
            for path in Set(files.keys).union(after.files.keys).sorted() where files[path] != after.files[path] {
                found.append("\(path): \(files[path] ?? "absent") → \(after.files[path] ?? "absent")")
            }
            return found
        }
    }
}

// MARK: - Writing

extension LampMeasure {
    private struct LoadedPage {
        let view: WKWebView
        let instant: ContinuousClock.Instant
        let epoch: Double
        let work: WritingOpenTally
    }

    private static var writingWaiter: (
        document: String, writing: String?, continuation: CheckedContinuation<LoadedPage, Never>
    )?
    /// The writing each editor holds, by its part of its pages' keys
    /// (`DevotionalEditorView.pageScope`), as each editor appears.
    private static var editorWritings: [String: String] = [:]
    /// The writing pages that have shown their text while a waiter for a
    /// writing was not yet answered, by their editor's part of their keys: a
    /// pooled page can load before its editor has appeared and said which
    /// writing it holds. Let go once the waiter is answered, so no page is
    /// kept alive past its editor.
    private static var writingPages: [String: LoadedPage] = [:]
    private static var markdownWaiter: CheckedContinuation<NSTextView, Never>?
    private static var editorControls: EditorControls?
    /// Pages that have shown their text in this launch, the writing's own and
    /// its documents', counted as `writingPageLoaded` hears of them.
    private static var pagesLoaded = 0

    /// The name of the measure's document beside the writing, and of the
    /// second it is given so the tab rank holds more than one.
    static let companionName = "Correspondence.md"
    static let secondCompanionName = "Sources.md"

    /// What the harness may do in the writing editor it opened, handed over
    /// as the editor appears.
    struct EditorControls {
        /// The editor's part of its pages' keys, and the writing it was
        /// asked for, if one that exists.
        var pageScope = ""
        var writingID: String?
        /// The documents beside the writing the editor holds, by id.
        let documentIDs: @MainActor () -> [String]
        /// Its tabs, and the one in front, the prose's as nil.
        let tabs: @MainActor () -> (shown: [String?], front: String?)
        /// Brings a document to the front, as its tab does; nil is the
        /// writing's own prose.
        let select: @MainActor (String?) -> Void
        /// Saves what is in front, as ⌘S does.
        let save: @MainActor () -> Void
        /// The decks its deck control opens, by id.
        let decks: @MainActor () -> [String]
        /// What Restore does in the offer that is open, or nil with none open.
        let restore: @MainActor () -> (() -> Void)?
        /// Why the last restore was refused, while that is being said.
        let restoreRefusal: @MainActor () -> String?
        /// The way out it takes as Lamp quits, with its window still open.
        let quit: @MainActor () -> Void
        /// Makes a document beside the writing, as New Markdown File does,
        /// and answers why it could not.
        let create: @MainActor (String) -> String?
        /// What Recovery Copies saves a copy as a new document through.
        let recoverySource: @MainActor () -> WorkspaceRecoverySheet.Source
        /// Answers a document's conflict with the file's version.
        let useFile: @MainActor (String) -> Void
        /// Switches the surface to the Markdown view, as its picker does.
        let showMarkdown: @MainActor () -> Void
        let showsAssistant: @MainActor () -> Bool
        let showsDetails: @MainActor () -> Bool
        let showsMarkdown: @MainActor () -> Bool
        /// The Details groups folded or opened by hand, by title.
        let folds: Binding<[String: Bool]>
        /// The writing's text as the editor holds it.
        let text: @MainActor () -> String
        /// Its waits for the page to take a newer copy.
        let pageAnswers: WritingPageAnswers
        /// Why the edits could not be kept beside a newer copy, if they could not.
        let keepingFailed: @MainActor () -> String?
        /// Tries that keep again, as the status bar's button does.
        let tryAgain: @MainActor () -> Void
    }

    /// Called by a writing editor as it appears.
    static func writingEditorAppeared(_ controls: EditorControls) {
        guard launch != nil else { return }
        editorControls = controls
        guard let writing = controls.writingID else { return }
        editorWritings[controls.pageScope] = writing
        if let waiter = writingWaiter, waiter.document == "#writing", waiter.writing == writing,
           let loaded = writingPages[controls.pageScope] {
            writingWaiter = nil
            writingPages = [:]
            waiter.continuation.resume(returning: loaded)
        }
    }

    /// Called by a writing editor's page once its document's text has gone
    /// in (a load given up on is not reported): the page for the document
    /// the harness is waiting on, by the end of its key
    /// (`DevotionalEditorView.pageKey`), is open and loaded.
    static func writingPageLoaded(_ webView: WKWebView, documentKey: String, isFirst: Bool, hasText: Bool) {
        guard launch != nil else { return }
        if isFirst { pagesLoaded += 1 }
        // Only a page holding text: an empty document taken before the
        // writing's own is not its text shown. The harness opens no empty one.
        guard hasText, let waiter = writingWaiter, documentKey.hasSuffix("/" + waiter.document) else { return }
        let loaded = LoadedPage(
            view: webView, instant: .now, epoch: TypingClock.now(), work: WritingOpenTally.current?.tally ?? .init()
        )
        if let writing = waiter.writing {
            let scope = String(documentKey.dropLast(waiter.document.count + 1))
            guard editorWritings[scope] == writing else {
                writingPages[scope] = loaded
                return
            }
        }
        writingWaiter = nil
        writingPages = [:]
        waiter.continuation.resume(returning: loaded)
    }

    /// Called by a Markdown view as it is made; `isWritingBody` is the
    /// writing editor's own, as against a field's in its details.
    static func markdownViewMade(_ textView: NSTextView, isWritingBody: Bool) {
        guard launch != nil, isWritingBody, let waiter = markdownWaiter else { return }
        markdownWaiter = nil
        waiter.resume(returning: textView)
    }

    /// The page made for `document` (nil: the writing's own) once it shows
    /// its text, after `ask` asks for it; only an editor of `writing`'s, if
    /// one is named.
    private static func page(
        for document: String?, writing: String? = nil, _ ask: () -> Void
    ) async -> WKWebView {
        await loadedPage(for: document, writing: writing, ask).view
    }

    private static func loadedPage(
        for document: String?, writing: String?, _ ask: () -> Void
    ) async -> LoadedPage {
        await withCheckedContinuation { continuation in
            writingWaiter = (document ?? "#writing", writing, continuation)
            ask()
        }
    }

    /// The library's longest writing, opened in a writing window of its own,
    /// once its page shows its text; then made ready for `surface`.
    static func openWriting(root: URL, openWindow: OpenWindowAction, surface: WritingSurface) async throws -> any TypingProbe {
        let writings = try await LampLibrary(rootURL: root).personalDevotionals()
        guard let longest = writings.max(by: { $0.content.utf8.count < $1.content.utf8.count }),
              !longest.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // Not left to the watchdog: an empty page is never reported loaded
            // (`writingPageLoaded`).
            throw MeasureError("the library has no writing with text to type in")
        }
        var seeded: [String: Any] = [:]
        switch surface {
        case .companion:
            seeded = try seedCompanions(of: longest, root: root)
        case .review:
            seeded = try seedMarks(on: longest, root: root)
        case .prose, .markdown, .assistant:
            break
        }
        let asked = ContinuousClock.now
        editorControls = nil
        let request = DevotionalEditorRequest(devotionalID: longest.id, opensAgentPane: surface == .assistant)
        let webView = await page(for: nil) { openWindow(id: "devotional-editor", value: request) }
        let opened = milliseconds(.now - asked)
        // A page kept ready can have its text before it is put in the window.
        try await waitFor("the writing's page in a window") { webView.window != nil }
        guard let window = webView.window else { throw MeasureError("the writing's page is in no window") }
        switch surface {
        case .companion:
            guard let editor = editorControls else { throw MeasureError("the editor gave the harness no way in") }
            // Listed as the editor appears, before its page has loaded.
            guard editor.documentIDs().contains(companionName) else {
                throw MeasureError("the editor doesn't list \(companionName): \(editor.documentIDs())")
            }
            let companion = await page(for: companionName) { editor.select(companionName) }
            guard companion.window === window else { throw MeasureError("the document's page is in another window") }
            return WritingProbe(
                webView: companion, window: window, writingBytes: longest.content.utf8.count,
                openedMs: opened, seeded: seeded
            )
        case .markdown:
            guard let editor = editorControls else { throw MeasureError("the editor gave the harness no way in") }
            let textView = await withCheckedContinuation { continuation in
                markdownWaiter = continuation
                editor.showMarkdown()
            }
            try await waitForWindow(textView)
            guard textView.window === window else { throw MeasureError("the Markdown view is in another window") }
            return MarkdownProbe(
                textView: textView, window: window, writingBytes: longest.content.utf8.count, openedMs: opened
            )
        case .prose, .assistant, .review:
            return WritingProbe(
                webView: webView, window: window, writingBytes: longest.content.utf8.count,
                openedMs: opened, seeded: seeded
            )
        }
    }

    /// Gives the writing's workspace in the clone two documents beside it,
    /// each about half the writing, made of its paragraphs: the one typed in
    /// and a second, so the tab rank holds more than one. Files already
    /// there by those names are written over: the clone is the harness's.
    private static func seedCompanions(of writing: LampDevotional, root: URL) throws -> [String: Any] {
        guard isScratchLibrary(root, fixedHome: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], realHome: realHome())
        else { throw MeasureError("the library isn't the clone") }
        let workspace = LampWritingWorkspace.url(libraryRootURL: root, writingID: writing.id)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let paragraphs = writing.content.components(separatedBy: "\n\n")
        var sizes: [String: Int] = [:]
        for (name, parity) in [(companionName, 0), (secondCompanionName, 1)] {
            let kept = paragraphs.enumerated().filter { $0.offset % 2 == parity }.map(\.element)
            let title = (name as NSString).deletingPathExtension
            let text = (["# \(title)"] + kept).joined(separator: "\n\n") + "\n"
            try Data(text.utf8).write(to: workspace.appendingPathComponent(name), options: .atomic)
            sizes[name] = text.utf8.count
        }
        return ["companion bytes": sizes]
    }

    /// Marks an assistant's change in the clone's marks file for the writing:
    /// every third paragraph of some length as though the assistant wrote
    /// it in place of a shorter one, so marks stand through the writing,
    /// around the caret among them.
    private static func seedMarks(on writing: LampDevotional, root: URL) throws -> [String: Any] {
        guard isScratchLibrary(root, fixedHome: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], realHome: realHome())
        else { throw MeasureError("the library isn't the clone") }
        let paragraphs = writing.content.components(separatedBy: "\n\n")
        var changed = 0
        let before = paragraphs.enumerated().map { index, paragraph -> String in
            guard index % 3 == 1, paragraph.count > 120, !paragraph.hasPrefix("#") else { return paragraph }
            changed += 1
            return "An earlier wording of this paragraph."
        }.joined(separator: "\n\n")
        let store = LampWritingReviewStore(rootURL: root)
        let review = try store.update(writingID: writing.id) {
            $0.markingAssistantChange(from: before, to: writing.content, turnID: UUID())
        }
        return ["paragraphs marked": changed, "marks": review.marks.count]
    }

    /// One key a writer presses: a delete, or the next letter of a phrase.
    enum TypingKey: String {
        case delete
        case letter

        /// The characters and key code of this key's `index`th press.
        func press(_ index: Int) -> (characters: String, keyCode: UInt16) {
            switch self {
            case .delete:
                return ("\u{7F}", 51)
            case .letter:
                let phrase = Array("the quick brown fox jumps over")
                let character = phrase[index % phrase.count]
                let codes: [Character: UInt16] = [
                    "t": 17, "h": 4, "e": 14, " ": 49, "q": 12, "u": 32, "i": 34, "c": 8, "k": 40,
                    "b": 11, "r": 15, "o": 31, "w": 13, "n": 45, "f": 3, "x": 7, "j": 38, "m": 46,
                    "p": 35, "s": 1, "v": 9,
                ]
                return (String(character), codes[character] ?? 0)
            }
        }
    }

    /// One keystroke's stages, each in milliseconds from when it was due,
    /// in the order they are recorded.
    struct TypingPress {
        let stages: [(String, Double)]
    }

    /// What the typing measures type into.
    @MainActor
    protocol TypingProbe: AnyObject {
        /// When the last run of presses was first due, in ms since 1970.
        var lastStart: Double { get }
        func prepare() async throws
        /// Presses `key` `count` times, one due every `interval` ms, each
        /// sent when due or, where the main thread was busy then, as soon
        /// as it is free; returns each press once it is shown.
        func press(_ key: TypingKey, count: Int, every interval: Double) async throws -> [TypingPress]
        func notes() -> [String: Any]
    }

    /// Notes each turn of the main run loop that runs longer than 12 ms,
    /// from waking to going back to sleep: when each began, in ms since
    /// 1970, and how long it ran.
    @MainActor
    final class StallWatch {
        private(set) var stalls: [[Double]] = []
        private var observer: CFRunLoopObserver?

        func start() {
            guard observer == nil else { return }
            var woke = TypingClock.now()
            let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
            let made = CFRunLoopObserverCreateWithHandler(nil, activities, true, Int.max) { [weak self] _, activity in
                let now = TypingClock.now()
                if activity == .afterWaiting {
                    woke = now
                } else if now - woke > 12 {
                    MainActor.assumeIsolated { self?.stalls.append([woke, now - woke]) }
                }
            }
            observer = made
            CFRunLoopAddObserver(CFRunLoopGetMain(), made, .commonModes)
        }
    }

    /// Notes every turn of the main run loop, from waking to going back to
    /// sleep, while it runs: when each began, in ms since 1970, and how long
    /// it ran.
    @MainActor
    final class TurnWatch {
        private(set) var turns: [[Double]] = []
        private var observer: CFRunLoopObserver?

        private var onTurn: (@MainActor (Double) -> Void)?

        /// When the turn running now woke.
        private var woke = 0.0

        func start(onTurn: (@MainActor (Double) -> Void)? = nil) {
            guard observer == nil else { return }
            self.onTurn = onTurn
            woke = TypingClock.now()
            let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
            let made = CFRunLoopObserverCreateWithHandler(nil, activities, true, Int.max) { [weak self] _, activity in
                let now = TypingClock.now()
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if activity == .afterWaiting {
                        self.woke = now
                    } else {
                        self.turns.append([self.woke, now - self.woke])
                        self.onTurn?(now - self.woke)
                    }
                }
            }
            observer = made
            CFRunLoopAddObserver(CFRunLoopGetMain(), made, .commonModes)
        }

        /// Stops, noting the turn it stops in up to now, so a poll that ran
        /// earlier in that turn is counted with its time.
        func stop() {
            guard let observer else { return }
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.observer = nil
            let now = TypingClock.now()
            turns.append([woke, now - woke])
            onTurn?(now - woke)
            onTurn = nil
        }
    }

    enum TypingClock {
        /// Milliseconds since 1970 by the app's clock, as the page's
        /// `performance.timeOrigin + performance.now()` counts.
        nonisolated static func now() -> Double { Date().timeIntervalSince1970 * 1000 }
    }

    /// Sends a key down and up to `window`, which hands them on as it hands
    /// a writer's.
    @MainActor
    static func send(_ press: (characters: String, keyCode: UInt16), to window: NSWindow) {
        let timestamp = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: timestamp,
                windowNumber: window.windowNumber, context: nil, characters: press.characters,
                charactersIgnoringModifiers: press.characters, isARepeat: false, keyCode: press.keyCode
            ) else { continue }
            window.sendEvent(event)
        }
    }

    /// The writing editor's page, typed into as a writer types: key events
    /// sent to its window, which hands them to the web view as it hands a
    /// writer's, and the page's own report of each one's frame.
    @MainActor
    final class WritingProbe: NSObject, WKScriptMessageHandler, TypingProbe {
        private struct Report {
            let key: String
            let inPage: Double
            let frame: Double
            let received: Double
        }

        let webView: WKWebView
        let window: NSWindow
        let writingBytes: Int
        let openedMs: Double
        let seeded: [String: Any]
        /// The page's clock less the app's, in milliseconds.
        private var offset = 0.0
        private var offsetSpread = 0.0
        private var reports: [Int: Report] = [:]
        private var sent = 0
        private var waiter: (count: Int, continuation: CheckedContinuation<Void, Error>)?
        private var lengths: [Int] = []
        private var placed = ""
        private var occlusionDetectionOff = false
        private(set) var lastStart = 0.0
        private let stalls = StallWatch()

        init(webView: WKWebView, window: NSWindow, writingBytes: Int, openedMs: Double, seeded: [String: Any] = [:]) {
            self.webView = webView
            self.window = window
            self.writingBytes = writingBytes
            self.openedMs = openedMs
            self.seeded = seeded
        }

        /// The window at the size of a writer's full screen, the page drawing
        /// as a window in view does, its clock set against the app's, the
        /// caret in a long paragraph halfway down, and the web view taking
        /// the keys.
        func prepare() async throws {
            var frame = window.frame
            frame.size = NSSize(width: 1470, height: 923)
            window.setFrame(frame, display: true)
            // A see-through window off the display counts as covered, and
            // WebKit draws nothing for a covered window: no frame would come.
            let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
            if webView.responds(to: occlusion) {
                webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
                occlusionDetectionOff = true
            }
            webView.configuration.userContentController.add(self, name: "lampMeasureTyping")
            var best = Double.infinity
            for _ in 0..<7 {
                let before = TypingClock.now()
                guard let page = try await webView.evaluateJavaScript("performance.timeOrigin + performance.now()") as? Double
                else { throw MeasureError("the page gave no time") }
                let after = TypingClock.now()
                if after - before < best {
                    best = after - before
                    offset = page - (before + after) / 2
                }
            }
            offsetSpread = best
            guard let answer = try await webView.evaluateJavaScript(Self.installScript) as? String,
                  answer.hasPrefix("placed") else {
                throw MeasureError("the caret couldn't be placed in the writing")
            }
            placed = answer
            guard window.makeFirstResponder(webView) else { throw MeasureError("the web view didn't take the keys") }
            lengths.append(try await length())
            stalls.start()
        }

        private var firstShown: ContinuousClock.Instant?

        /// The first key needs only focus and the page's frame report.
        /// No resizing, clock calibration or scroll to the middle.
        func typeForOpen() async throws -> ContinuousClock.Instant {
            if webView.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) {
                webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
            }
            // A covered page can still be waiting for its first paint.
            webView.isHidden = false
            webView.configuration.userContentController.add(self, name: "lampMeasureTyping")
            guard let initial = try await webView.evaluateJavaScript("""
                (() => {
                  \(Self.listenScript)
                  const root = document.querySelector('.ProseMirror');
                  root.focus();
                  document.getSelection().collapse(root.querySelector('p').firstChild, 1);
                  return root.textContent.length;
                })()
                """) as? Int, window.makeFirstResponder(webView)
            else { throw MeasureError("the web view didn't take the keys") }
            lengths.append(initial)
            do {
                _ = try await press(.letter, count: 1, every: 0)
                guard let firstShown, lengths.last == initial + 1 else { throw MeasureError("the key inserted no text") }
                return firstShown
            } catch {
                // A bad key report can still follow a successful insertion.
                if sent > 0, try await length() == initial + 1 { try await removeOpenKey() }
                throw error
            }
        }

        func removeOpenKey() async throws {
            _ = try await press(.delete, count: 1, every: 0)
            guard lengths.first == lengths.last else { throw MeasureError("the key was not removed") }
        }

        private func length() async throws -> Int {
            try await webView.evaluateJavaScript("document.querySelector('.ProseMirror').textContent.length") as? Int ?? -1
        }

        func press(_ key: TypingKey, count: Int, every interval: Double) async throws -> [TypingPress] {
            let first = sent
            let startInstant = ContinuousClock.now + .milliseconds(5)
            let startEpoch = TypingClock.now() + 5
            lastStart = startEpoch
            var due: [Double] = []
            var sentAt: [Double] = []
            for index in 0..<count {
                due.append(startEpoch + Double(index) * interval)
                // No tolerance: left to the default, the timer fired up to
                // 7 ms after a key was due, and that lateness was counted as
                // the app's. A writer's key isn't sent by a timer.
                try await Task.sleep(
                    until: startInstant + .milliseconds(Double(index) * interval), tolerance: .zero, clock: .continuous
                )
                LampMeasure.send(key.press(index), to: window)
                sentAt.append(TypingClock.now())
                sent += 1
            }
            try await reported(through: first + count)
            lengths.append(try await length())
            return try (0..<count).map { index in
                guard let report = reports[first + index] else { throw MeasureError("no report of key \(first + index)") }
                let expected = key == .delete ? "Backspace" : String(key.press(index).characters)
                guard report.key == expected else {
                    throw MeasureError("the page reported \(report.key) where \(expected) was pressed")
                }
                return TypingPress(stages: [
                    // When the page's keydown began.
                    ("in page", report.inPage - offset - due[index]),
                    // When the page's next frame began.
                    ("page frame", report.frame - offset - due[index]),
                    // When the app heard from the page, after that frame:
                    // the main thread has applied what the frame drew by then.
                    ("shown", report.received - due[index]),
                    // When the app sent it: late where the main thread was busy.
                    ("sent late", sentAt[index] - due[index]),
                ])
            }
        }

        private func reported(through count: Int) async throws {
            if reports.count >= count { return }
            try await withCheckedThrowingContinuation { continuation in
                waiter = (count, continuation)
            }
        }

        nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let received = TypingClock.now()
            MainActor.assumeIsolated {
                guard let body = message.body as? [String: Any], let index = body["i"] as? Int,
                      let key = body["key"] as? String, let inPage = body["inPage"] as? Double,
                      let frame = body["frame"] as? Double else { return }
                if index == 0 { firstShown = .now }
                reports[index] = Report(key: key, inPage: inPage, frame: frame, received: received)
                if let waiter, reports.count >= waiter.count {
                    self.waiter = nil
                    waiter.continuation.resume()
                }
            }
        }

        func notes() -> [String: Any] {
            [
                "writing bytes": writingBytes,
                "writing opened ms": openedMs,
                "seeded": seeded,
                "page clock offset ms": offset,
                "page clock read in ms": offsetSpread,
                "caret": placed,
                "text lengths": lengths,
                "occlusion detection off": occlusionDetectionOff,
                "window key": window.isKeyWindow,
                "window frame": NSStringFromRect(window.frame),
                "window occlusion visible": window.occlusionState.contains(.visible),
                "first responder": window.firstResponder.map { String(describing: type(of: $0)) } ?? "none",
                "web process": (webView.value(forKey: "_webProcessIdentifier") as? Int) ?? -1,
                "main thread stalls over 12 ms": stalls.stalls,
            ]
        }

        private static let listenScript = """
              const now = () => performance.timeOrigin + performance.now();
              let count = 0;
              if (window.lampTypingListener) window.removeEventListener('keydown', window.lampTypingListener, true);
              window.lampTypingListener = event => {
                const i = count++;
                const key = event.key;
                const inPage = now();
                requestAnimationFrame(() => {
                  const frame = now();
                  setTimeout(() => {
                    window.webkit.messageHandlers.lampMeasureTyping.postMessage({ i, key, inPage, frame });
                  }, 0);
                });
              };
              window.addEventListener('keydown', window.lampTypingListener, true);
            """

        /// Reports each keydown's frame to the app, and puts the caret 20
        /// characters from the end of a long paragraph halfway down the
        /// writing, scrolled into view.
        private static let installScript = """
            (() => {
              \(listenScript)
              const root = document.querySelector('.ProseMirror');
              const long = [...root.querySelectorAll(':scope > p')].filter(p => p.textContent.length > 300);
              if (!long.length) return 'no long paragraph';
              const paragraph = long[Math.floor(long.length / 2)];
              let node, last = null;
              const walker = document.createTreeWalker(paragraph, NodeFilter.SHOW_TEXT);
              while ((node = walker.nextNode())) { if (node.data.length > 60) last = node; }
              if (!last) return 'no long text';
              window.editorAPI.focus();
              const range = document.createRange();
              range.setStart(last, last.data.length - 20);
              range.collapse(true);
              const selection = window.getSelection();
              selection.removeAllRanges();
              selection.addRange(range);
              paragraph.scrollIntoView({ block: 'center' });
              return 'placed in a paragraph of ' + paragraph.textContent.length;
            })()
            """
    }

    /// The writing editor's Markdown view, typed into as a writer types: key
    /// events sent to its window. A key is in the view once the text view
    /// says its text changed, which it does inside the key's handling, and
    /// shown once the main thread next goes idle, having run what the change
    /// set off and committed what it drew.
    @MainActor
    final class MarkdownProbe: TypingProbe {
        let textView: NSTextView
        let window: NSWindow
        let writingBytes: Int
        let openedMs: Double
        private(set) var lastStart = 0.0
        private let stalls = StallWatch()
        private var lengths: [Int] = []
        private var placed = ""
        /// When the text last changed: inside a key's handling, or a turn
        /// later where the text input system hands the key on by itself.
        private var changedAt: Double?
        private var changeWaiter: CheckedContinuation<Void, Never>?
        /// What held the keys at the start of a run, each time it was not
        /// the text view.
        private var focusTakenBack: [String] = []
        /// The selections the text view moved to before the first key, with
        /// when: what a failed run is told.
        private var selectionsBeforeTyping: [String] = []
        private var selectionObserver: NSObjectProtocol?
        /// Keys sent and not yet shown, by index.
        private var unshown: [Int] = []
        private var shownAt: [Int: Double] = [:]
        private var waiter: CheckedContinuation<Void, Never>?
        private var idleObserver: CFRunLoopObserver?
        private var changeObserver: NSObjectProtocol?

        init(textView: NSTextView, window: NSWindow, writingBytes: Int, openedMs: Double) {
            self.textView = textView
            self.window = window
            self.writingBytes = writingBytes
            self.openedMs = openedMs
        }

        /// The window at a writer's full-screen size, the caret 20
        /// characters from the end of a long paragraph halfway down, in
        /// view, and the text view taking the keys.
        func prepare() async throws {
            var frame = window.frame
            frame.size = NSSize(width: 1470, height: 923)
            window.setFrame(frame, display: true)
            let text = textView.string as NSString
            var paragraphs: [NSRange] = []
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byParagraphs) { _, range, _, _ in
                if range.length > 300 { paragraphs.append(range) }
            }
            guard !paragraphs.isEmpty else { throw MeasureError("the Markdown view holds no long paragraph") }
            let paragraph = paragraphs[paragraphs.count / 2]
            let caret = NSRange(location: NSMaxRange(paragraph) - 20, length: 0)
            guard window.makeFirstResponder(textView) else { throw MeasureError("the Markdown view didn't take the keys") }
            // The view hands a caret on to its host a turn later, and an
            // update in between puts back the one the host held: placed
            // again until it stays, as a writer's click again would be.
            for _ in 0..<10 {
                textView.setSelectedRange(caret)
                textView.scrollRangeToVisible(caret)
                try await Task.sleep(for: .milliseconds(200))
                if textView.selectedRange() == caret { break }
            }
            guard textView.selectedRange() == caret else { throw MeasureError("the Markdown view's caret wouldn't stay put") }
            placed = "placed in a paragraph of \(paragraph.length)"
            lengths.append(text.length)
            let preparedAt = TypingClock.now()
            selectionObserver = NotificationCenter.default.addObserver(
                forName: NSTextView.didChangeSelectionNotification, object: textView, queue: nil
            ) { [weak self] _ in
                let now = TypingClock.now()
                MainActor.assumeIsolated {
                    guard let self, self.lastStart == 0, self.selectionsBeforeTyping.count < 20 else { return }
                    self.selectionsBeforeTyping.append(
                        "\(NSStringFromRange(self.textView.selectedRange())) at \(Int(now - preparedAt)) ms"
                    )
                }
            }
            changeObserver = NotificationCenter.default.addObserver(
                forName: NSText.didChangeNotification, object: textView, queue: nil
            ) { [weak self] _ in
                let now = TypingClock.now()
                MainActor.assumeIsolated { self?.textChanged(at: now) }
            }
            // After everything else the main thread does before it sleeps,
            // Core Animation's commit among it.
            let observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue, true, Int.max
            ) { [weak self] _, _ in
                let now = TypingClock.now()
                MainActor.assumeIsolated { self?.wentIdle(at: now) }
            }
            idleObserver = observer
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            stalls.start()
        }

        private func textChanged(at now: Double) {
            changedAt = now
            if let changeWaiter {
                self.changeWaiter = nil
                changeWaiter.resume()
            }
        }

        private func wentIdle(at now: Double) {
            guard !unshown.isEmpty else { return }
            for index in unshown { shownAt[index] = now }
            unshown = []
            if let waiter {
                self.waiter = nil
                waiter.resume()
            }
        }

        func press(_ key: TypingKey, count: Int, every interval: Double) async throws -> [TypingPress] {
            // The keys go to the text view, as a writer's do while they type
            // in it: taken back, before the run's clock starts, from a field
            // that took them in the pause, and counted.
            if window.firstResponder !== textView {
                focusTakenBack.append(window.firstResponder.map { String(describing: type(of: $0)) } ?? "none")
                guard window.makeFirstResponder(textView) else { throw MeasureError("the Markdown view didn't take the keys") }
                try await Task.sleep(for: .milliseconds(50))
            }
            let startInstant = ContinuousClock.now + .milliseconds(5)
            let startEpoch = TypingClock.now() + 5
            lastStart = startEpoch
            shownAt = [:]
            var due: [Double] = []
            var sentAt: [Double] = []
            var inView: [Double] = []
            for index in 0..<count {
                due.append(startEpoch + Double(index) * interval)
                try await Task.sleep(
                    until: startInstant + .milliseconds(Double(index) * interval), tolerance: .zero, clock: .continuous
                )
                changedAt = nil
                let sent = TypingClock.now()
                unshown.append(index)
                LampMeasure.send(key.press(index), to: window)
                if changedAt == nil {
                    // Given a second to arrive, which is far longer than
                    // any key takes: past it, the key went nowhere.
                    let timeout = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(1))
                        guard let self, let waiter = self.changeWaiter else { return }
                        self.changeWaiter = nil
                        waiter.resume()
                    }
                    await withCheckedContinuation { continuation in changeWaiter = continuation }
                    timeout.cancel()
                }
                guard let changed = changedAt else {
                    let responder = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
                    throw MeasureError("""
                        key \(index) of a run of \(key.rawValue) changed nothing in the Markdown view \
                        (keys held by \(responder), the view's own: \(window.firstResponder === textView), \
                        editable: \(textView.isEditable), in the window: \(textView.window === window), \
                        selection: \(NSStringFromRange(textView.selectedRange())), length: \((textView.string as NSString).length), \
                        taken back from: \(focusTakenBack), caret \(placed), \
                        moved before typing to: \(selectionsBeforeTyping))
                        """)
                }
                sentAt.append(sent)
                inView.append(changed)
            }
            if !unshown.isEmpty {
                await withCheckedContinuation { continuation in waiter = continuation }
            }
            lengths.append((textView.string as NSString).length)
            return try (0..<count).map { index in
                guard let shown = shownAt[index] else { throw MeasureError("key \(index) was never shown") }
                return TypingPress(stages: [
                    ("in view", inView[index] - due[index]),
                    ("shown", shown - due[index]),
                    ("sent late", sentAt[index] - due[index]),
                ])
            }
        }

        func notes() -> [String: Any] {
            [
                "writing bytes": writingBytes,
                "writing opened ms": openedMs,
                "caret": placed,
                "text lengths": lengths,
                "keys taken back from": focusTakenBack,
                "window key": window.isKeyWindow,
                "window frame": NSStringFromRect(window.frame),
                "first responder": window.firstResponder.map { String(describing: type(of: $0)) } ?? "none",
                "main thread stalls over 12 ms": stalls.stalls,
            ]
        }
    }
}

// MARK: - Windows

/// Keeps a measuring launch's windows off the Mac's display. Every window is
/// made see-through and passes clicks through as it is ordered in, before the
/// window server has it (`orderWindow(_:relativeTo:)`, which every way of
/// showing a window goes through), so none is ever composited where it can
/// be seen. It is moved off-screen too, though AppKit may place Studio's back
/// on the display, see-through. A see-through window may measure faster or
/// slower than one in front of the user: the first runs drew about 30 ms
/// slower than one where Studio showed. A run-loop check before each commit
/// catches any window that showed anyway, hides it, and stops the run at
/// once, naming it; `scripts/measure.py` watches the window server as well.
@MainActor
enum LampMeasureWindows {
    private static var observer: CFRunLoopObserver?
    /// Windows found showing that the hook didn't hide: each fails the run.
    private(set) static var missed: [String] = []

    static func keepOffScreen() {
        guard observer == nil else { return }
        if let original = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.order(_:relativeTo:))),
           let hidden = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.lampMeasureOrder(_:relativeTo:))) {
            method_exchangeImplementations(original, hidden)
        }
        // Order 0: before Core Animation commits what this turn drew.
        let made = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
            MainActor.assumeIsolated { check() }
        }
        observer = made
        CFRunLoopAddObserver(CFRunLoopGetMain(), made, .commonModes)
    }

    fileprivate static func hide(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        if window.frame.maxX > -10_000 {
            window.setFrameOrigin(NSPoint(x: -20_000 - window.frame.width, y: -20_000))
        }
    }

    private static func check() {
        for window in NSApp?.windows ?? [] where window.isVisible && window.alphaValue != 0 {
            let name = "\(type(of: window)) “\(window.title)”"
            missed.append(name)
            hide(window)
            LampMeasure.windowShowed(name)
        }
    }

    /// What the measure ran with, for its notes: Studio's window's scale and
    /// place, and any window that showed.
    static func describe() -> [String: Any] {
        var notes: [String: Any] = ["windows that showed": missed]
        if let window = NSApp?.windows.first(where: { $0.title == "Measure" }) {
            notes["window scale"] = Double(window.backingScaleFactor)
            notes["window frame"] = NSStringFromRect(window.frame)
        }
        return notes
    }
}

extension NSWindow {
    /// Exchanged with `order(_:relativeTo:)` in a measuring launch: hides the
    /// window, then orders it as asked (by the original, now under this name).
    @objc fileprivate func lampMeasureOrder(_ place: NSWindow.OrderingMode, relativeTo other: Int) {
        if place != .out { MainActor.assumeIsolated { LampMeasureWindows.hide(self) } }
        lampMeasureOrder(place, relativeTo: other)
    }
}
#endif
