import AppKit
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// Today and Reading Plans, kept while another place shows, never offer one
/// day's readings, or an older copy of a plan's, as another's.
@MainActor
struct KeptReadingsTests {
    fileprivate nonisolated static let planID = "kept-plan"

    @MainActor
    private final class Bench {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.keptreadings.")
        let model: LibraryModel
        var opened: [PlanReadingMode] = []
        private var window: NSWindow?
        private var host: NSHostingView<AnyView>?

        init() {
            model = LibraryModel(
                library: LampLibrary(rootURL: root.appendingPathComponent("Library")), defaults: temporary.defaults,
                agentApplicationSupportURL: root.appendingPathComponent("Support")
            )
        }

        /// A plan that reads one chapter of `book` every day.
        func install(book: Int) async throws {
            let days = (1...366).map { day -> [String: Any] in
                let chapter = book * 1_000_000 + (day % 20 + 1) * 1_000
                return ["day": day, "readings": [["sv": chapter + 1, "ev": chapter + 5]]]
            }
            let json = try JSONSerialization.data(withJSONObject: [
                "meta": [
                    "schemaVersion": LampModuleCompiler.formatVersion, "id": KeptReadingsTests.planID, "type": "plan",
                    "name": "Kept Plan", "duration": 366, "readingsPerDay": 1,
                ] as [String: Any],
                "days": days,
            ])
            let folder = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("\(KeptReadingsTests.planID).lamp")
            _ = try LampModuleCompiler().compile(data: json, sourceFilename: "\(KeptReadingsTests.planID).json", destinationURL: file)
            _ = try await model.library.install(from: file)
            await model.refreshNow()
            model.setPlanSelected(KeptReadingsTests.planID, selected: true)
        }

        func show(_ view: some View, isShown: Bool = true) {
            let content = AnyView(
                NavigationStack { view }
                    .environmentObject(model).defaultAppStorage(temporary.defaults)
                    .environment(\.isPlaceShown, isShown)
            )
            if let host { host.rootView = content; return }
            let window = NSWindow(
                contentRect: NSRect(x: -20_000, y: -20_000, width: 1_100, height: 900),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: content)
            window.contentView = host
            window.showOffScreen()
            (self.window, self.host) = (window, host)
            layOut()
        }

        var today: some View {
            TodayView(
                isMakingPlan: .constant(false), readerPlace: nil, showImporter: {}, showPlans: {},
                openReading: { [weak self] in self?.opened.append($0) }, openAllReadings: { _ in },
                continueReading: {}, openQuiz: { _ in }, openWriting: { _ in }
            )
        }

        var plans: some View {
            ReadingPlansView(
                initialPlanID: .constant(nil), isMakingPlan: .constant(false), showImporter: {},
                openReading: { _ in }, openAllReadings: { _ in }
            )
        }

        var names: [String] { SpokenElement.all(in: host).map(\.name) }
        func says(_ words: String) -> Bool { names.contains { $0.contains(words) } }
        func press(_ words: String) { for element in SpokenElement.all(in: host) where element.name.contains(words) { element.press() } }
        func layOut() { host?.layoutSubtreeIfNeeded() }

        func nextIdle() async throws {
            try Task.checkCancellation()
            layOut()
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }

        func until(_ done: () -> Bool) async throws {
            while !done() {
                layOut()
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        func tearDown() {
            window?.contentView = nil
            window?.close()
            (window, host) = (nil, nil)
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test(.timeLimit(.minutes(2))) func todayOffersNoOtherDaysReadings() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.install(book: 1)
        try await withAssistiveReading {
            bench.show(bench.today)
            try await bench.until { bench.says("Start Reading") && bench.says(": 0 of 1 readings done") }
            let today = Date().formatted(.dateTime.weekday(.wide).month(.wide).day())
            let other = try #require(bench.names.first { $0.contains(": 0 of 1 readings done") && !$0.hasPrefix(today) })
            // From the first drawing of the new day, before its readings are
            // read, what opens is that day's or nothing.
            let day = LampPlanCalendar.dayNumber(for: Date())
            bench.press(other)
            let shown = Date().formatted(.dateTime.month(.wide).day().year())
            for _ in 0..<500 where bench.says(shown) { try await bench.nextIdle() }
            try #require(!bench.says(shown), "\(other): \(bench.names)")
            while bench.opened.isEmpty {
                bench.press("Start Reading")
                try await bench.nextIdle()
            }
            let opened = try #require(bench.opened.first?.day)
            #expect(opened != day)
        }
    }

    @Test(.timeLimit(.minutes(2))) func aPlanReplacedWhileAnotherPlaceShowsIsReadAgain() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.install(book: 1)
        try await withAssistiveReading {
            bench.show(bench.plans)
            try await bench.until { bench.says("Genesis") }
            bench.show(bench.plans, isShown: false)
            bench.layOut()
            try await bench.install(book: 2)
            bench.show(bench.plans)
            for _ in 0..<50 where !bench.says("Exodus") {
                try await bench.nextIdle()
                #expect(!bench.says("Open Genesis"), "the replaced plan's passage could be opened")
            }
            try await bench.until { bench.says("Exodus") && !bench.says("Genesis") }
        }
    }
}
