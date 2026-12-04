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

    private static func firstDrawing(_ studio: StudioProbe, _ recorder: Recorder, after wait: Duration) async throws {
        let slide = try studio.designSlide()
        // Counted from Studio opening, not from when this task first ran.
        if wait > .zero { try await pause(until: studio.opened + wait) }
        let columns = studio.nextColumns(of: slide)
        let sample = recorder.begin()
        recorder.note(["asked after open ms": milliseconds(sample.start - studio.opened)])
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
    /// `CFFIXED_USER_HOME` names, and that home isn't the user's own.
    nonisolated static func isScratchLibrary(_ root: URL, fixedHome: String?, realHome: String) -> Bool {
        guard let fixedHome, !fixedHome.isEmpty else { return false }
        let home = URL(fileURLWithPath: fixedHome).resolvingSymlinksInPath().standardizedFileURL.path
        let real = URL(fileURLWithPath: realHome).resolvingSymlinksInPath().standardizedFileURL.path
        let library = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard home != real, home != "/" else { return false }
        return library.hasPrefix(home.hasSuffix("/") ? home : home + "/")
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
    /// It checks the home first, before the library is read or any window
    /// made: a launch outside a scratch home quits before it touches anything.
    static func prepare() {
        guard let launch else { return }
        do {
            recorder = try Recorder(launch)
        } catch {
            NSLog("LampMeasure: can't write %@: %@", launch.output.path, error.localizedDescription)
            exit(1)
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        guard isScratchLibrary(
            home.appendingPathComponent("Library"),
            fixedHome: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], realHome: realHome()
        ) else {
            recorder?.write(["kind": "failed", "reason": "the home \(home.path) isn't the one CFFIXED_USER_HOME names, "
                + "away from the user's own: measures run only on a clone"])
            exit(1)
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
    private static let limit: Duration = .seconds(120)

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
            guard let measure = measures.first(where: { $0.name == launch.measure }) else {
                throw MeasureError("no measure named \(launch.measure)")
            }
            guard isScratchLibrary(
                root, fixedHome: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], realHome: realHome()
            ) else {
                throw MeasureError("the library \(root.path) isn't inside CFFIXED_USER_HOME: measures run only on a clone")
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
        NSApp.terminate(nil)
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
                let ms = LampMeasure.milliseconds(instant - start)
                recorder.signposter.emitEvent("stage", id: id, "\(stage, privacy: .public) \(ms) ms")
                recorder.write(["kind": "sample", "sample": number, "stage": stage, "ms": ms])
            }

            /// Stages reached at a moment that can't be told: noted, not
            /// sampled, so the table counts only stages timed.
            func unknown(_ stages: [String]) {
                recorder.note(["sample": number, "stages untimed": stages])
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
        private var wakes: [Wake] = []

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

        /// Records each of `stages` as it first holds, ending the sample
        /// once all have. A wake is timed to the change that woke it, so
        /// where several stages are first seen at one wake, only the first
        /// listed is known to hold from then: the others came about at some
        /// moment before this task ran again (a still written, the deck
        /// given the drawing), and are noted as unknown rather than timed.
        func reach(_ stages: [(String, @MainActor () -> Bool)], in sample: Recorder.Sample) async throws {
            var left = stages
            var woken = ContinuousClock.now
            while true {
                let holding = left.filter { $0.1() }.map(\.0)
                if let first = holding.first {
                    sample.reach(first, at: woken)
                    if holding.count > 1 { sample.unknown(Array(holding.dropFirst())) }
                    left.removeAll { holding.contains($0.0) }
                }
                if left.isEmpty { break }
                woken = try await nextChange()
            }
            sample.end()
        }

        /// The instant `condition` first held, checked as the designer or the
        /// deck on screen changes.
        func until(_ condition: @MainActor () -> Bool) async throws -> ContinuousClock.Instant {
            var woken = ContinuousClock.now
            while !condition() { woken = try await nextChange() }
            return woken
        }

        /// The deck on screen changed.
        func deckChanged() {
            let now = ContinuousClock.now
            let woken = wakes
            wakes = []
            woken.forEach { $0.fire(at: now) }
        }

        /// The instant of the next change the designer makes to what Studio
        /// shows, or the deck on screen makes. Taken as it happens, so a
        /// stage is timed to the change that made it hold, not to when this
        /// task next ran.
        private func nextChange() async throws -> ContinuousClock.Instant {
            try Task.checkCancellation()
            let wake = Wake()
            let instant = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    wake.arm(continuation)
                    wakes.append(wake)
                    let designer = designer
                    withObservationTracking {
                        _ = designer.drawn
                        _ = designer.timings
                        _ = designer.drawingSlides
                        _ = designer.failures
                        _ = designer.schemas
                    } onChange: {
                        wake.fire(at: .now)
                    }
                }
            } onCancel: {
                wake.fire(at: .now)
            }
            wakes.removeAll { $0 === wake }
            try Task.checkCancellation()
            if let failure = designer.failures.values.first {
                throw MeasureError("a drawing failed: \(failure)")
            }
            return instant
        }

        /// One wait's wake-up: whichever signal comes first resumes it, once.
        private final class Wake: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<ContinuousClock.Instant, Never>?
            private var firedAt: ContinuousClock.Instant?

            func arm(_ continuation: CheckedContinuation<ContinuousClock.Instant, Never>) {
                lock.lock()
                if let firedAt {
                    lock.unlock()
                    continuation.resume(returning: firedAt)
                    return
                }
                self.continuation = continuation
                lock.unlock()
            }

            func fire(at instant: ContinuousClock.Instant) {
                lock.lock()
                guard firedAt == nil else {
                    lock.unlock()
                    return
                }
                firedAt = instant
                let continuation = continuation
                self.continuation = nil
                lock.unlock()
                continuation?.resume(returning: instant)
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
