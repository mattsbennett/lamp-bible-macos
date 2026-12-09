#if DEBUG || LAMP_MEASURE
import AppKit
import LampCore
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
    static func libraryLoaded(root: URL, openWindow: OpenWindowAction, showWriting: @escaping @MainActor () -> Void) {
        guard let launch, !started else { return }
        started = true
        Task { @MainActor in await run(launch, root: root, openWindow: openWindow, showWriting: showWriting) }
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

    /// The longest a launch may take before it's given up on.
    private static var limit: Duration {
        syncingMeasures.contains(launch?.measure ?? "") ? .seconds(420) : .seconds(120)
    }

    private static func run(
        _ launch: Launch, root: URL, openWindow: OpenWindowAction, showWriting: @MainActor () -> Void
    ) async {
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
            finish(failed: "gave up after \(limit)")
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
            if let measure = browseMeasures.first(where: { $0.name == launch.measure }) {
                try await pause(.seconds(3))
                try await browse(measure, root: root, showWriting: showWriting, recorder: recorder)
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

    /// Runs `body` once, as the main run loop next goes to sleep: after the
    /// turn in which it is asked, and after SwiftUI and Core Animation have
    /// committed what that turn changed (their observers run before this
    /// one's, at `Int.max`). A block queued on the main queue instead can run
    /// in the same turn, before the commit.
    static func onNextIdle(_ body: @escaping @MainActor (ContinuousClock.Instant) -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, false, Int.max
        ) { _, _ in
            let now = ContinuousClock.now
            MainActor.assumeIsolated { body(now) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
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

// MARK: - Browsing writings

extension LampMeasure {
    /// Stepping through the writing list in the library window: rows chosen
    /// one after another, as a reader clicks down the list or holds an arrow
    /// key, with the first row's editor open (`edits`) or not.
    struct BrowseMeasure {
        let name: String
        let edits: Bool
        /// The pause before each row is chosen.
        let gap: Duration
    }

    static let browseMeasures: [BrowseMeasure] = [
        // Twelve rows, 600 ms apart, read: each timed from its choosing to the
        // main thread next going idle ("drawn").
        BrowseMeasure(name: "writing-browse-reading", edits: false, gap: .milliseconds(600)),
        // The same with the first row being edited, so each row chosen opens
        // an editor of its own: "drawn", then "text", its page showing the
        // writing. Nothing may be written to the clone (`LibraryState`).
        BrowseMeasure(name: "writing-browse", edits: true, gap: .milliseconds(600)),
        // Twelve rows 40 ms apart, as a held arrow key would choose them, but
        // chosen directly, not through the list's arrow-key handling or its
        // scrolling; editing, timed as one:
        // from the last row being due to its "drawn", and to "settled", its
        // page showing its text; the pages loaded are noted. Nothing may be
        // written.
        BrowseMeasure(name: "writing-browse-held", edits: true, gap: .milliseconds(40)),
    ]

    /// What the harness may do in the library window's writing list, handed
    /// over as the list appears.
    struct ListControls {
        /// The writings that can be edited, in the list's order.
        let editableIDs: @MainActor () -> [String]
        /// Chooses a row, as a click does.
        let select: @MainActor (String) -> Void
        /// Edits a writing in place, as Edit does.
        let edit: @MainActor (String) -> Void
        /// Stops editing, as Done does.
        let stopEditing: @MainActor () -> Void
        /// Whether a writing is being edited in place.
        let isEditing: @MainActor () -> Bool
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

        // Taken before the first editor opens, so a write made by opening a
        // writing is caught for the first row too.
        let before = try LibraryState(root: root, revision: list.revision())
        list.select(rows[0])
        var window: NSWindow?
        if measure.edits {
            window = await page(for: nil, writing: rows[0]) { list.edit(rows[0]) }.window
        }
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
            if measure.edits, measure.gap >= .milliseconds(300) || isLast {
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
            } else {
                // Not awaited: the next row is due on its own time.
                onNextIdle {
                    sample.reach("drawn", at: $0)
                    sample.end()
                }
                list.select(id)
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

        guard measure.edits else { return }
        // Then the last editor closed, as Done closes it, and the editors'
        // leaving saves given time to land: a save made only on leaving is
        // caught for the last row too.
        list.stopEditing()
        // Done reads the page before it closes the editor, and the editor's
        // closing save is counted only as it goes: wait for it to go.
        let closeDeadline = ContinuousClock.now + .seconds(10)
        while list.isEditing() {
            guard ContinuousClock.now < closeDeadline else {
                throw MeasureError("the last editor was still open ten seconds after Done")
            }
            try await pause(.milliseconds(50))
        }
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
    private static var writingWaiter: (
        document: String, writing: String?, continuation: CheckedContinuation<WKWebView, Never>
    )?
    /// The writing each editor holds, by its part of its pages' keys
    /// (`DevotionalEditorView.pageScope`), as each editor appears.
    private static var editorWritings: [String: String] = [:]
    /// The writing pages that have shown their text while a waiter for a
    /// writing was not yet answered, by their editor's part of their keys: a
    /// pooled page can load before its editor has appeared and said which
    /// writing it holds. Let go once the waiter is answered, so no page is
    /// kept alive past its editor.
    private static var writingPages: [String: WKWebView] = [:]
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
        /// Brings a document to the front, as its tab does; nil is the
        /// writing's own prose.
        let select: @MainActor (String?) -> Void
        /// Switches the surface to the Markdown view, as its picker does.
        let showMarkdown: @MainActor () -> Void
    }

    /// Called by a writing editor as it appears.
    static func writingEditorAppeared(_ controls: EditorControls) {
        guard launch != nil else { return }
        editorControls = controls
        guard let writing = controls.writingID else { return }
        editorWritings[controls.pageScope] = writing
        if let waiter = writingWaiter, waiter.document == "#writing", waiter.writing == writing,
           let webView = writingPages[controls.pageScope] {
            writingWaiter = nil
            writingPages = [:]
            waiter.continuation.resume(returning: webView)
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
        if let writing = waiter.writing {
            let scope = String(documentKey.dropLast(waiter.document.count + 1))
            guard editorWritings[scope] == writing else {
                writingPages[scope] = webView
                return
            }
        }
        writingWaiter = nil
        writingPages = [:]
        waiter.continuation.resume(returning: webView)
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
            // Made before it is in a window: given a few turns to get there.
            var turns = 0
            while textView.window == nil, turns < 200 {
                turns += 1
                try await Task.sleep(for: .milliseconds(10))
            }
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

        /// When the turn running now woke.
        private var woke = 0.0

        func start() {
            guard observer == nil else { return }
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

        /// Reports each keydown's frame to the app, and puts the caret 20
        /// characters from the end of a long paragraph halfway down the
        /// writing, scrolled into view.
        private static let installScript = """
            (() => {
              const now = () => performance.timeOrigin + performance.now();
              let count = 0;
              window.addEventListener('keydown', event => {
                const i = count++;
                const key = event.key;
                const inPage = now();
                requestAnimationFrame(() => {
                  const frame = now();
                  setTimeout(() => {
                    window.webkit.messageHandlers.lampMeasureTyping.postMessage({ i, key, inPage, frame });
                  }, 0);
                });
              }, true);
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
