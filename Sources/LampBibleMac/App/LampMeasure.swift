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
    /// longest writing, open in a writing window, its page loaded.
    struct WritingMeasure {
        let name: String
        let run: @MainActor (WritingProbe, Recorder) async throws -> Void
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
        _ writing: WritingProbe, _ recorder: Recorder, pause gap: (Int) -> Duration
    ) async throws {
        try await writing.prepare()
        let interval = 90.0
        for run in 0..<10 {
            try await pause(gap(run))
            let key: WritingProbe.Key = run % 2 == 0 ? .delete : .letter
            let presses = try await writing.press(key, count: 15, every: interval)
            recorder.note(["run": run, "key": key.rawValue, "first due ms since 1970": writing.lastStart])
            for (index, press) in presses.enumerated() {
                let sample = recorder.begin()
                let place = index == 0 ? "first" : "later"
                sample.record("\(place) \(key.rawValue): in page", ms: press.inPage)
                sample.record("\(place) \(key.rawValue): page frame", ms: press.pageFrame)
                sample.record("\(place) \(key.rawValue): shown", ms: press.shown)
                sample.record("\(place) \(key.rawValue): sent late", ms: press.sentLate)
                sample.end()
            }
        }
        recorder.note(writing.notes())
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
    static func libraryLoaded(root: URL, openWindow: OpenWindowAction) {
        guard let launch, !started else { return }
        started = true
        Task { @MainActor in await run(launch, root: root, openWindow: openWindow) }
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

    private static func run(_ launch: Launch, root: URL, openWindow: OpenWindowAction) async {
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
            if let measure = writingMeasures.first(where: { $0.name == launch.measure }) {
                try await pause(.seconds(3))
                let writing = try await openWriting(root: root, openWindow: openWindow)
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
            count += 1
            let id = signposter.makeSignpostID()
            let state = signposter.beginInterval("sample", id: id, "\(self.measure, privacy: .public) \(self.count)")
            return Sample(recorder: self, number: count, id: id, state: state)
        }

        @MainActor
        final class Sample {
            let start = ContinuousClock.now
            private let recorder: Recorder
            private let number: Int
            private let id: OSSignpostID
            private var state: OSSignpostIntervalState?

            fileprivate init(recorder: Recorder, number: Int, id: OSSignpostID, state: OSSignpostIntervalState) {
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

// MARK: - Writing

extension LampMeasure {
    private static var writingWaiter: CheckedContinuation<WKWebView, Never>?

    /// Called by a writing editor's page once it first shows its document's
    /// text: the writing the harness asked for is open and loaded.
    static func writingPageLoaded(_ webView: WKWebView) {
        guard launch != nil, let waiter = writingWaiter else { return }
        writingWaiter = nil
        waiter.resume(returning: webView)
    }

    /// The library's longest writing, opened in a writing window of its own,
    /// once its page shows its text.
    static func openWriting(root: URL, openWindow: OpenWindowAction) async throws -> WritingProbe {
        let writings = try await LampLibrary(rootURL: root).personalDevotionals()
        guard let longest = writings.max(by: { $0.content.utf8.count < $1.content.utf8.count }) else {
            throw MeasureError("the library has no writing to type in")
        }
        let asked = ContinuousClock.now
        let webView = await withCheckedContinuation { continuation in
            writingWaiter = continuation
            openWindow(id: "devotional-editor", value: DevotionalEditorRequest(devotionalID: longest.id))
        }
        guard let window = webView.window else { throw MeasureError("the writing's page is in no window") }
        return WritingProbe(
            webView: webView, window: window, writingBytes: longest.content.utf8.count,
            openedMs: milliseconds(.now - asked)
        )
    }

    /// The writing editor's page, typed into as a writer types: key events
    /// sent to its window, which hands them to the web view as it hands a
    /// writer's, and the page's own report of each one's frame.
    @MainActor
    final class WritingProbe: NSObject, WKScriptMessageHandler {
        enum Key: String {
            case delete
            case letter

            /// The characters and key code of this key's `index`th press: a
            /// delete, or the next letter of a phrase.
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

        /// One keystroke, each time in milliseconds from when it was due.
        struct Press {
            /// When the app sent it: late where the main thread was busy.
            let sentLate: Double
            /// When the page's keydown began.
            let inPage: Double
            /// When the page's next frame began.
            let pageFrame: Double
            /// When the app heard from the page, after that frame: the main
            /// thread has applied what the frame drew by then.
            let shown: Double
        }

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
        /// The page's clock less the app's, in milliseconds.
        private var offset = 0.0
        private var offsetSpread = 0.0
        private var reports: [Int: Report] = [:]
        private var sent = 0
        private var waiter: (count: Int, continuation: CheckedContinuation<Void, Error>)?
        private var lengths: [Int] = []
        private var placed = ""
        private var occlusionDetectionOff = false
        /// When the last run of presses was first due, in ms since 1970.
        private(set) var lastStart = 0.0
        /// The main thread's busy stretches over 12 ms while typing: when
        /// each began, in ms since 1970, and how long it ran.
        private var stalls: [[Double]] = []
        private var stallObserver: CFRunLoopObserver?

        /// Notes each turn of the main run loop that runs longer than 12 ms,
        /// from waking to going back to sleep.
        private func watchStalls() {
            var woke = Self.now()
            let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
            let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, Int.max) { [weak self] _, activity in
                let now = Self.now()
                if activity == .afterWaiting {
                    woke = now
                } else if now - woke > 12 {
                    MainActor.assumeIsolated { self?.stalls.append([woke, now - woke]) }
                }
            }
            stallObserver = observer
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }

        init(webView: WKWebView, window: NSWindow, writingBytes: Int, openedMs: Double) {
            self.webView = webView
            self.window = window
            self.writingBytes = writingBytes
            self.openedMs = openedMs
        }

        /// Milliseconds since 1970 by the app's clock, as the page's
        /// `performance.timeOrigin + performance.now()` counts.
        private nonisolated static func now() -> Double { Date().timeIntervalSince1970 * 1000 }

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
                let before = Self.now()
                guard let page = try await webView.evaluateJavaScript("performance.timeOrigin + performance.now()") as? Double
                else { throw MeasureError("the page gave no time") }
                let after = Self.now()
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
            watchStalls()
        }

        private func length() async throws -> Int {
            try await webView.evaluateJavaScript("document.querySelector('.ProseMirror').textContent.length") as? Int ?? -1
        }

        /// Presses `key` `count` times, one due every `interval` ms, each sent
        /// when due or, where the main thread was busy then, as soon as it is
        /// free; returns each press once the page has reported its frame.
        func press(_ key: Key, count: Int, every interval: Double) async throws -> [Press] {
            let first = sent
            let startInstant = ContinuousClock.now + .milliseconds(5)
            let startEpoch = Self.now() + 5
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
                send(key.press(index))
                sentAt.append(Self.now())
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
                return Press(
                    sentLate: sentAt[index] - due[index],
                    inPage: report.inPage - offset - due[index],
                    pageFrame: report.frame - offset - due[index],
                    shown: report.received - due[index]
                )
            }
        }

        private func send(_ press: (characters: String, keyCode: UInt16)) {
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

        private func reported(through count: Int) async throws {
            if reports.count >= count { return }
            try await withCheckedThrowingContinuation { continuation in
                waiter = (count, continuation)
            }
        }

        nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let received = Self.now()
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
                "main thread stalls over 12 ms": stalls,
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
