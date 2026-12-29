import AppKit
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// Today and Reading Plans, kept while another place shows, never offer one
/// day's readings, or an older copy of a plan's, as another's.
///
/// One at a time: each reads its own window over and over on the main
/// thread, and all at once, on a busy Mac, they run out of time.
@MainActor
@Suite(.serialized)
struct KeptReadingsTests {
    fileprivate nonisolated static let planID = "kept-plan"

    @MainActor
    private final class Bench {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.keptreadings.")
        let model: LibraryModel
        var opened: [PlanReadingMode] = []
        /// The time it is, or the real one, by a clock and a centre of the
        /// test's own.
        var now: Date?
        var calendar = Calendar.current
        let notifications = NotificationCenter()
        /// How often a page has asked the time.
        private(set) var asked = 0
        private var window: NSWindow?
        private var host: NSHostingView<AnyView>?

        init() {
            model = LibraryModel(
                library: LampLibrary(rootURL: root.appendingPathComponent("Library")), defaults: temporary.defaults,
                agentApplicationSupportURL: root.appendingPathComponent("Support")
            )
        }

        /// A plan that reads one chapter of `book` every day.
        func install(book: Int, name: String = "Kept Plan") async throws {
            let days = (1...366).map { day -> [String: Any] in
                let chapter = book * 1_000_000 + (day % 20 + 1) * 1_000
                return ["day": day, "readings": [["sv": chapter + 1, "ev": chapter + 5]]]
            }
            let json = try JSONSerialization.data(withJSONObject: [
                "meta": [
                    "schemaVersion": LampModuleCompiler.formatVersion, "id": KeptReadingsTests.planID, "type": "plan",
                    "name": name, "duration": 366, "readingsPerDay": 1,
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

        private var clock: DayClock {
            DayClock(
                now: { [weak self] in
                    self?.asked += 1
                    return self?.now ?? Date()
                },
                calendar: { [weak self] in self?.calendar ?? .current }, notifications: notifications
            )
        }

        /// Noon that day.
        func noon(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
        }

        func mark(day: Int, year: Int) async throws {
            try await model.library.setReadingCompleted(
                planID: KeptReadingsTests.planID, day: day, readingIndex: 0, year: year, completed: true)
        }

        var today: some View {
            TodayView(
                isMakingPlan: .constant(false), readerPlace: nil, showImporter: {}, showPlans: {},
                openReading: { [weak self] in self?.opened.append($0) }, openAllReadings: { _ in },
                continueReading: {}, openQuiz: { _ in }, openWriting: { _ in }, clock: clock
            )
        }

        var plans: some View {
            ReadingPlansView(
                initialPlanID: .constant(nil), isMakingPlan: .constant(false), showImporter: {},
                openReading: { _ in }, openAllReadings: { _ in }, clock: clock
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

        /// Goes on as soon as `done`. What never comes fails with what the
        /// page says instead.
        func until(sourceLocation: SourceLocation = #_sourceLocation, _ done: () -> Bool) async throws {
            for _ in 0..<2_000 {
                if done() { return }
                layOut()
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(done(), "it never came: \(names)", sourceLocation: sourceLocation)
        }

        /// Tells the pages that the day may have changed, and lets one on
        /// screen take it in.
        func post(_ name: Notification.Name = .NSCalendarDayChanged, turns: Int = 5) async throws {
            let before = asked
            notifications.post(name: name, object: nil)
            for _ in 0..<500 where asked == before { try await nextIdle() }
            try #require(asked > before, "the page didn't ask what day it is")
            layOut()
            for _ in 0..<turns { try await nextIdle() }
        }

        func tearDown() {
            window?.contentView = nil
            window?.close()
            (window, host) = (nil, nil)
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test(.timeLimit(.minutes(5))) func todayOffersNoOtherDaysReadings() async throws {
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

    @Test(.timeLimit(.minutes(5))) func aPlanReplacedWhileAnotherPlaceShowsIsReadAgain() async throws {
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

    /// As sync or another window replaces one while the page is on screen.
    @Test(.timeLimit(.minutes(5)), arguments: [true, false])
    func aPlanReplacedWhileItsPageShowsIsReadAgain(isToday: Bool) async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.install(book: 1)
        try await withAssistiveReading {
            if isToday { bench.show(bench.today) } else { bench.show(bench.plans) }
            try await bench.until { bench.says("Mark Genesis") }
            try await bench.install(book: 2, name: "Another Plan")
            for _ in 0..<500 where !bench.says("Mark Exodus") {
                try await bench.nextIdle()
                bench.press("Mark Genesis")
            }
            #expect(bench.says("Mark Exodus") && !bench.says("Genesis"), "\(bench.names)")
            for _ in 0..<10 { try await bench.nextIdle() }
            #expect(try await bench.model.library.completedReadings().isEmpty, "the old passage was ticked in the new plan")
        }
    }

    /// The page's date, as its heading has it.
    private func heading(_ date: Date) -> String { date.formatted(.dateTime.month(.wide).day().year()) }
    /// A day of the week strip, as it is spoken.
    private func inStrip(_ date: Date, _ done: Int) -> String {
        "\(date.formatted(.dateTime.weekday(.wide).month(.wide).day())): \(done) of 1 readings done"
    }

    @Test(.timeLimit(.minutes(5)), arguments: [
        Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
    ])
    func todayMovesOnWithTheDay(name: Notification.Name) async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.install(book: 1)
        let last = try bench.noon(2026, 12, 31), first = try bench.noon(2027, 1, 1)
        bench.now = last
        try await withAssistiveReading {
            bench.show(bench.today)
            try await bench.until { bench.says(heading(last)) && bench.says("Start Reading") && bench.says(inStrip(last, 0)) }
            bench.now = first
            try await bench.post(name)
            try #require(bench.says(heading(first)) && !bench.says(heading(last)), "\(bench.names)")
            #expect(bench.says("TODAY · "))
            try await bench.until { bench.says("Day 1 · ") }
            for _ in 0..<500 where bench.opened.isEmpty {
                bench.press("Start Reading")
                try await bench.nextIdle()
            }
            #expect(bench.opened.first.map { [$0.day, $0.year] } == [1, 2027])
            // What is ticked is the new day's.
            bench.press("Mark Genesis 2")
            try await bench.until { !bench.model.completedReadingIDs.isEmpty }
            #expect(bench.model.completedReadingIDs == ["\(Self.planID)_1_0_2027"])
        }
    }

    @Test(.timeLimit(.minutes(5))) func aPageTurnedToAnotherDayStaysThere() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        bench.calendar.firstWeekday = 1
        try await bench.install(book: 1)
        let days = try (28...31).map { try bench.noon(2026, 12, $0) }
        bench.now = days[1]
        try await withAssistiveReading {
            bench.show(bench.today)
            try await bench.until { bench.says("Start Reading") && bench.says(inStrip(days[2], 0)) }
            // To the day after, which midnight then makes today.
            bench.press(inStrip(days[2], 0))
            try await bench.until { bench.says(heading(days[2])) }
            #expect(!bench.says("TODAY · "))
            bench.now = days[2]
            try await bench.post()
            #expect(bench.says(heading(days[2])) && bench.says("TODAY · "), "\(bench.names)")
            bench.now = days[3]
            try await bench.post()
            #expect(bench.says(heading(days[3])) && bench.says("TODAY · "), "\(bench.names)")
            // To one that has gone.
            try await bench.until { bench.says(inStrip(days[0], 0)) }
            bench.press(inStrip(days[0], 0))
            try await bench.until { bench.says(heading(days[0])) }
            bench.now = try bench.noon(2027, 1, 1)
            try await bench.post()
            #expect(bench.says(heading(days[0])) && !bench.says("TODAY · "), "\(bench.names)")
        }
    }

    @Test(.timeLimit(.minutes(5)), arguments: [true, false])
    func aPageOutOfViewAtMidnightIsRightWhenShown(isToday: Bool) async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.install(book: 1)
        bench.now = try bench.noon(2026, 12, 31)
        func page(isShown: Bool) {
            if isToday { bench.show(bench.today, isShown: isShown) } else { bench.show(bench.plans, isShown: isShown) }
        }
        try await withAssistiveReading {
            page(isShown: true)
            try await bench.until { bench.says("Day 366") }
            page(isShown: false)
            for _ in 0..<5 { try await bench.nextIdle() }
            let asked = bench.asked
            bench.now = try bench.noon(2027, 1, 1)
            bench.notifications.post(name: .NSCalendarDayChanged, object: nil)
            for _ in 0..<20 { try await bench.nextIdle() }
            #expect(bench.asked == asked, "a page out of view took in the day")
            page(isShown: true)
            for _ in 0..<5 { try await bench.nextIdle() }
            try #require(bench.asked > asked, "the page came back without asking what day it is")
            try await bench.until { bench.says("Day 1") && !bench.says("Day 366") }
        }
    }

    @Test(.timeLimit(.minutes(5))) func readingPlansMoveOnWithTheDay() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.install(book: 1)
        try await bench.mark(day: 366, year: 2026)
        bench.now = try bench.noon(2026, 12, 31)
        try await withAssistiveReading {
            bench.show(bench.plans)
            try await bench.until { bench.says("Day 366") && bench.says("1 of 1 read") }
            bench.now = try bench.noon(2027, 1, 1)
            try await bench.post(turns: 0)
            #expect(!bench.says("Day 366"), "the last day's readings could be ticked as the new year's")
            try await bench.until { bench.names.contains("Day 1") }
            #expect(bench.says("0 of 1 read"), "\(bench.names)")
            bench.press("Mark Genesis 2")
            try await bench.until { bench.says("1 of 1 read") }
            let kept = try await bench.model.library.completedReadings(year: 2027).map(\.day)
            #expect(kept == [1])
        }
    }

    /// The last reading of each year and the first of the next are done.
    /// 2028 is a leap year, and 2026 has 53 weeks.
    @Test(.timeLimit(.minutes(5)), arguments: [
        (2026, 1, true), (2026, 1, false), (2026, 2, true), (2028, 1, true), (2029, 2, false),
    ])
    func aWeekInTwoYearsShowsEachDaysOwnProgress(week: (year: Int, firstWeekday: Int, fromTheNewYear: Bool)) async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        bench.calendar.firstWeekday = week.firstWeekday
        try await bench.install(book: 1)
        try await bench.mark(day: 366, year: week.year)
        try await bench.mark(day: 1, year: week.year + 1)
        let last = try bench.noon(week.year, 12, 31), first = try bench.noon(week.year + 1, 1, 1)
        let shown = week.fromTheNewYear ? first : last
        bench.now = shown
        let start = try #require(bench.calendar.dateInterval(of: .weekOfYear, for: shown)).start
        let days = try (0..<7).map { try #require(bench.calendar.date(byAdding: .day, value: $0, to: start)) }
        try #require(days.contains { bench.calendar.isDate($0, inSameDayAs: last) })
        try #require(days.contains { bench.calendar.isDate($0, inSameDayAs: first) })
        try await withAssistiveReading {
            bench.show(bench.today)
            try await bench.until {
                let names = bench.names
                return days.allSatisfy { names.contains(inStrip($0, 0)) || names.contains(inStrip($0, 1)) }
            }
            for day in days {
                let isDone = [last, first].contains { bench.calendar.isDate($0, inSameDayAs: day) }
                #expect(bench.says(inStrip(day, isDone ? 1 : 0)), "\(bench.names)")
            }
        }
    }

    /// As the reader does, with last year's reading open on 1 January.
    @Test(.timeLimit(.minutes(5))) func aReadingIsMarkedInItsOwnYearWhateverTheDay() async throws {
        let bench = Bench()
        defer { bench.tearDown() }
        try await bench.install(book: 1)
        try await bench.mark(day: 1, year: 2027)
        await bench.model.loadPlanProgress()
        let thisYears = "\(Self.planID)_1_0_2027", lastYears = "\(Self.planID)_366_0_2026"
        #expect(bench.model.completedReadingIDs == [thisYears])
        func toggle() { bench.model.toggleReading(planID: Self.planID, day: 366, readingIndex: 0, year: 2026) }
        toggle()
        try await bench.until { bench.model.completedReadingIDs.contains(lastYears) }
        // Read again with the library, it is still there.
        await bench.model.refreshNow()
        #expect(bench.model.completedReadingIDs == [thisYears, lastYears])
        toggle()
        try await bench.until { !bench.model.completedReadingIDs.contains(lastYears) }
        #expect(try await bench.model.library.completedReadings().map(\.id) == [thisYears])
    }
}

/// The day a page shows as the time zone changes under it.
struct PageDayTests {
    private func clock(_ time: String, _ zone: String) throws -> DayClock {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        let now = try Date(time, strategy: .iso8601)
        return DayClock(now: { now }, calendar: { [calendar] in calendar })
    }

    @Test func aPageOnTodayTakesTheNewZonesDay() throws {
        // 11 at night on 31 December in New York.
        var day = PageDay(try clock("2027-01-01T04:00:00Z", "America/New_York"))
        #expect(day.number == 366 && day.year == 2026)
        try day.follow(clock("2027-01-01T04:05:00Z", "Europe/London"))
        #expect(day.isToday && day.number == 1 && day.year == 2027)
        try day.follow(clock("2027-01-01T04:10:00Z", "America/New_York"))
        #expect(day.isToday && day.number == 366 && day.year == 2026)
    }

    @Test func aPageTurnedToAnotherDayIsOnThatDayInTheNewZone() throws {
        var day = PageDay(try clock("2026-12-30T17:00:00Z", "America/New_York"))
        day.shown = try #require(day.calendar.date(byAdding: .day, value: -5, to: day.shown))
        #expect(day.number == 360 && day.year == 2026)
        for zone in ["America/Los_Angeles", "Pacific/Auckland", "Europe/London"] {
            try day.follow(clock("2026-12-30T17:05:00Z", zone))
            #expect(!day.isToday && day.number == 360 && day.year == 2026, "\(zone)")
        }
    }

    /// So that nothing is drawn again for a clock put right by a second.
    @Test func theSameDayIsNoChange() throws {
        var day = PageDay(try clock("2026-12-30T17:00:00Z", "America/New_York"))
        let before = day
        try day.follow(clock("2026-12-30T17:00:01Z", "America/New_York"))
        #expect(day == before)
    }
}
