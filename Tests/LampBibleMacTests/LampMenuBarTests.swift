import AppKit
import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

/// The menu bar's model: what each row reads, when it is enabled and which
/// chord it has, for every kind of window Lamp shows.
struct LampMenuBarTests {
    // MARK: - What is in front

    private static let bethany = LampPinnedItem(
        kind: .bibleDictionaryEntry, moduleID: "dictionary", key: "bethany", title: "Bethany"
    )
    private static let judea = LampPinnedItem(
        kind: .bookSection, moduleID: "book", key: "judea", title: "Villages of Judea"
    )
    private static let waited = LampPinnedItem.writing(moduleID: "writing", id: "waited", title: "Why Jesus Waited")

    /// The Reader at John 11, Commentary showing and Bethany pinned after Villages of Judea.
    private static func reader(_ change: (inout LampMenuContext) -> Void = { _ in }) -> LampMenuContext {
        var context = LampMenuContext()
        context.window = .library
        context.place = .reader
        context.aiEnabled = true
        context.step = .chapter
        context.steps = .init(previous: true, next: true)
        context.bibleBooks = .init(previous: true, next: true)
        context.history = .init(previous: true)
        context.readingHistory = [.init(id: "john10", title: "John 10 (BSB)")]
        context.todaysReadings = [.init(title: "Bible in a Year", rows: [.init(id: "john11", title: "John 11")])]
        context.translations = LampMenuBar.translations(
            [.init(id: "bsb", name: "Berean Standard Bible", abbreviation: "BSB", language: "English")], current: "bsb", recent: []
        )
        context.canAddCompanion = true
        context.canSwapCompanion = true
        context.canReadAloud = true
        context.selectedVerse = .withoutNote
        context.study = context.study.applying(.pin(judea)).pane.applying(.pin(bethany)).pane
            .applying(.showTool(.commentary)).pane
        context.isStudyColumnOpen = true
        context.text = text(20)
        context.recentPins = [.init(id: "judea", title: "Villages of Judea — Book")]
        context.tabs = .init(kind: .reader, count: 3)
        context.lastWriting = .init(id: "waited", title: "Why Jesus Waited")
        context.openRecent = [.init(id: "waited", title: "Why Jesus Waited")]
        change(&context)
        return context
    }

    private static func text(_ size: Double, _ typeface: LampProseTypeface = .serif) -> LampTextAppearance {
        LampTextAppearance(size: size, lineSpacing: LampTextScale.readerLineSpacing.minimum, typeface: typeface,
                           defaultTypeface: .serif, sizes: .readerText, lineSpacings: .readerLineSpacing)
    }

    private static func place(_ place: LampLibraryPlace, step: LampMenuContext.Step = .none) -> LampMenuContext {
        reader {
            $0.place = place
            if place != .books { $0.text = nil }
            $0.step = step
            $0.tabs = nil
        }
    }

    private static let article = reader {
        $0.place = .dictionaries
        $0.text = nil
        $0.step = .entry
        $0.tabs = nil
        $0.pinnable = bethany
        $0.itemInFront = bethany.id
    }

    private static func writing(_ change: (inout LampMenuContext) -> Void = { _ in }) -> LampMenuContext {
        reader {
            $0.window = .writing
            $0.place = nil
            $0.text = nil
            $0.step = .writing
            $0.pinnable = waited
            $0.itemInFront = waited.id
            $0.formatTarget = .visual
            $0.tabs = .init(kind: .document, count: 2)
            var writing = LampMenuContext.Writing(id: "waited")
            writing.canBuildDeck = true
            writing.canExport = true
            writing.hasHistory = true
            writing.isWorkspaceAvailable = true
            writing.review = .init(canMarkSelection: true, canRestoreWording: true, canStep: true)
            writing.files = [
                .init(id: "prose", title: "Main Prose", tab: .open),
                .init(id: "outline", title: "Outline.md", tab: .active),
                .init(id: "sources", title: "Sources.md", tab: .open),
                .init(id: "references", title: "References.md", tab: .closed),
            ]
            writing.trashableFile = "Outline.md"
            $0.writing = writing
            $0.canSave = true
            change(&$0)
        }
    }

    private static let planMode = reader { $0.step = .planReading }

    private static func window(_ window: LampMenuContext.Window, step: LampMenuContext.Step = .none) -> LampMenuContext {
        reader {
            $0.window = window
            $0.place = nil
            if window != .bookReader { $0.text = nil }
            $0.step = step
            $0.tabs = nil
        }
    }

    /// Every kind of window and place, with one tab and several, AI on and off.
    private static let everything: [LampMenuContext] = {
        let on = [
            LampMenuContext(), reader(), reader { $0.tabs = .init(kind: .reader, count: 1) }, planMode, article,
            place(.search), place(.books, step: .section), place(.today),
            reader { $0.place = .search; $0.step = .none; $0.tabs = .init(kind: .search, count: 2) },
            reader { $0.canSave = true; $0.formatTarget = .visual },
            writing(), writing { $0.formatTarget = .markdown }, writing { $0.formatTarget = .none },
            writing { $0.tabs = .init(kind: .document, count: 1) },
            writing { $0.window = .library; $0.place = .writing },
            window(.bookReader, step: .section), window(.skill), window(.slideStudio), window(.other), window(.none),
        ]
        return on + on.map { context in
            var off = context
            off.aiEnabled = false
            return off
        }
    }()

    private static func rows(_ context: LampMenuContext) -> [LampMenuItem] {
        LampMenuBar.menus(context).flatMap(\.items).flatMap(\.flattened)
    }

    private static func row(_ id: String, in context: LampMenuContext) throws -> LampMenuItem {
        try #require(rows(context).first { $0.id == id }, "no row \(id)")
    }

    private static func chords(_ row: LampMenuItem) -> [LampMenuShortcut] {
        [row.shortcut].compactMap { $0 } + row.alternates
    }

    // MARK: - The bar

    @Test func theBarHasElevenMenusInOrder() {
        for context in Self.everything {
            #expect(LampMenuBar.menus(context).map(\.title) == [
                "Lamp Bible", "File", "Edit", "Format", "View", "Go", "Passage", "Study", "Writing", "Window", "Help",
            ])
            let ids = Self.rows(context).map(\.id)
            #expect(Set(ids).count == ids.count)
        }
    }

    // MARK: - Chords

    @Test func everyChordIsUniqueInEachWindow() {
        for context in Self.everything {
            var owners: [LampMenuShortcut: String] = [:]
            for row in Self.rows(context) {
                for chord in Self.chords(row) {
                    #expect(owners[chord] == nil, "\(chord) is \(owners[chord] ?? "") and \(row.id)")
                    owners[chord] = row.id
                }
            }
        }
    }

    @Test func onlyTheSystemAndTheEditorsTakeReservedChords() {
        for row in Self.everything.flatMap(Self.rows) {
            for chord in Self.chords(row) where LampMenuBar.reserved[chord] != nil {
                #expect(row.origin != .lamp, "\(row.id) takes \(chord), \(LampMenuBar.reserved[chord] ?? "")")
            }
            // A Format row's key is the editor's own, or the row isn't one.
            if row.origin == .editor {
                #expect(row.id.hasPrefix("format."))
                #expect(Self.chords(row).allSatisfy { LampMenuBar.reserved[$0] != nil })
            }
        }
    }

    /// Every chord in the model, by row, as decided: the judged shortcuts.md,
    /// with the build order's changes and the owner's answers of 2026-12-21.
    /// The system prints Emoji & Symbols' and Enter Full Screen's itself.
    private static let decided: [String: String] = [
        "app.settings": "⌘,", "app.hide": "⌘H", "app.hideOthers": "⌥⌘H", "app.quit": "⌘Q",
        "file.newWindow": "⌘N", "file.newTab": "⌘T", "file.newWriting": "⇧⌘N", "file.newDeck": "⌥⇧⌘N",
        "file.openWriting": "⌘O", "file.importStudyData": "⌥⌘O", "file.importOrCreate": "⇧⌘M", "file.save": "⌘S",
        "file.closeTab": "⌘W", "file.closeWindow": "⇧⌘W", "file.close": "⌘W",
        "edit.undo": "⌘Z", "edit.redo": "⇧⌘Z", "edit.cut": "⌘X", "edit.copy": "⌘C", "edit.paste": "⌘V",
        "edit.selectAll": "⌘A",
        "edit.find.find": "⌘F", "edit.find.replace": "⌥⌘F", "edit.find.next": "⌘G", "edit.find.previous": "⇧⌘G",
        "format.bold": "⌘B", "format.italic": "⌘I", "format.underline": "⌘U", "format.strikethrough": "⇧⌘X",
        "format.heading1": "⌥⌘1", "format.heading2": "⌥⌘2", "format.heading3": "⌥⌘3",
        "format.quote": "⇧⌘B", "format.bulletedList": "⇧⌘8", "format.numberedList": "⇧⌘7",
        "view.sidebar": "⌃⌘S", "view.studyTools": "⇧⌘I", "view.readerChat": "⇧⌘J",
        "view.larger": "⌘+", "view.smaller": "⌘−",
        "go.back": "⌘[", "go.forward": "⌘]", "go.passage": "⌘L", "go.anything": "⌘K",
        "go.previousStep": "⌥⌘←", "go.nextStep": "⌥⌘→",
        "go.previousBibleBook": "⌥⇧⌘←", "go.nextBibleBook": "⌥⇧⌘→", "go.place.search": "⇧⌘F",
        "passage.readAloud": "⌃⌘R",
        "study.tool.commentary": "⌘1", "study.tool.verse": "⌘2", "study.tool.notes": "⌘3",
        "study.tool.dictionary": "⌘4", "study.pinned": "⌘5",
        "study.pin": "⌃⌘P", "study.note": "⌃⌘N", "study.linkScrolling": "⇧⌘L",
        "writing.done": "⇧⌘E",
        "window.minimize": "⌘M", "window.previousTab": "⇧⌘[", "window.nextTab": "⇧⌘]", "window.library": "⌘0",
    ]

    @Test func everyRowHasTheChordDecidedForIt() {
        var chords: [String: Set<String>] = [:]
        for row in Self.everything.flatMap(Self.rows) {
            if let shortcut = row.shortcut { chords[row.id, default: []].insert(shortcut.description) }
        }
        #expect(chords == Self.decided.mapValues { [$0] })
    }

    /// Lamp's own rows as the menus had them before any changed, written out
    /// by hand, and the row that each one's command has in the model; nil
    /// where the model has none by that title.
    private static let rowsBefore: [(menu: String, title: String, chord: String?, id: String?)] = [
        ("Lamp Bible", "Check for Updates…", nil, "app.checkForUpdates"),
        ("File", "Install Module…", "⌘O", "file.installModule"),
        ("File", "Import Personal Study Data…", "⌥⌘O", "file.importStudyData"),
        ("File", "New Tab", "⌘T", "file.newTab"),
        ("File", "New Reader Window", "⌥⌘N", nil),
        ("File", "New Book Reader Window", nil, "file.newBookReaderWindow"),
        ("File", "New Writing", "⇧⌘N", "file.newWriting"),
        ("File", "New Deck", "⌥⇧⌘N", "file.newDeck"),
        ("File", "Import or Create Content…", "⇧⌘M", "file.importOrCreate"),
        ("File", "Recovery Copies…", nil, "file.recoveryCopies"),
        ("File", "Save", "⌘S", "file.save"),
        ("File", "Close Tab", "⌘W", "file.closeTab"),
        ("Edit", "Find", nil, "edit.find"),
        ("Edit", "Find…", "⌘F", "edit.find.find"),
        ("Edit", "Find and Replace…", "⌥⌘F", "edit.find.replace"),
        ("Edit", "Find Next", "⌘G", "edit.find.next"),
        ("Edit", "Find Previous", "⇧⌘G", "edit.find.previous"),
        ("View", "Go to Anything…", "⌘K", "go.anything"),
        ("View", "Go to Passage or Search…", "⌘L", "go.passage"),
        ("View", "Link Study Tool Scrolling", "⇧⌘L", "study.linkScrolling"),
        ("View", "Show Sidebar", "⌃⌘S", "view.sidebar"),
        ("View", "Show Inspector", "⌃⌘I", nil),
        ("Help", "Third-Party Notices", nil, "help.notices"),
    ]

    /// The chords that were the system's rows' or a view's own, likewise.
    private static let chordsBefore: [(chord: String, id: String)] = [
        ("⌘N", "file.newWindow"), ("⌘W", "file.closeWindow"),
        ("⌘[", "go.previousStep"), ("⌘]", "go.nextStep"),
        ("⇧⌘[", "go.previousBibleBook"), ("⇧⌘]", "go.nextBibleBook"),
        ("⌥⌘[", "go.back"), ("⌥⌘]", "go.forward"),
        ("⇧⌘I", "view.studyTools"), ("⇧⌘J", "view.readerChat"), ("⌘+", "view.larger"), ("⌘−", "view.smaller"),
        ("⌃⇧⇥", "window.previousTab"), ("⌃⇥", "window.nextTab"),
        ("⌥⌘←", "go.previousStep"), ("⌥⌘→", "go.nextStep"),
        ("⇧⌘E", "writing.done"),
    ]

    @Test func everyFormerRowAndChordKeepsItsCommandOrIsADeclaredChange() throws {
        let context = Self.reader { $0.isSidebarShown = false }
        let moved = LampMenuBar.keyboardChanges.flatMap { change in
            zip(change.itemIDs, change.former).map { "\($1) \($0)" }
        }
        var before = Self.chordsBefore.map { (chord: Optional($0.chord), id: $0.id) }
        for former in Self.rowsBefore {
            if let id = former.id {
                #expect(try Self.row(id, in: context).title == former.title, "\(former.menu) › \(former.title)")
                before.append((former.chord, id))
            } else {
                for row in Self.everything.flatMap(Self.rows) {
                    #expect(row.title != former.title)
                    #expect(!Self.chords(row).contains { $0.description == former.chord }, "\(former.title)")
                }
            }
        }
        #expect(Set(moved).isSubset(of: before.map { "\($0.chord ?? "") \($0.id)" }))
        for (chord, id) in before {
            let row = try Self.row(id, in: context)
            let declared = moved.contains("\(chord ?? "") \(id)")
            #expect((row.shortcut?.description == chord) != declared, "\(id) had \(chord ?? "no key")")
        }
        #expect(try Self.row("file.newWindow", in: context).formerNames.contains("New Reader Window"))
    }

    @Test func theSixKeyboardChangesReadAsTheRowsDo() throws {
        func keys(_ chords: [LampMenuShortcut]) -> String { chords.map(\.description).joined(separator: " ") }
        #expect(LampMenuBar.keyboardChanges.map { "\($0.title): \(keys($0.former)) to \(keys($0.current))" } == [
            "Previous and Next Chapter: ⌘[ ⌘] to ⌥⌘← ⌥⌘→",
            "Previous and Next Bible Book: ⇧⌘[ ⇧⌘] to ⌥⇧⌘← ⌥⇧⌘→",
            "Back and Forward in Reading History: ⌥⌘[ ⌥⌘] to ⌘[ ⌘]",
            "Previous and Next Tab: ⌃⇧⇥ ⌃⇥ to ⇧⌘[ ⇧⌘]",
            "Close Window: ⌘W to ⇧⌘W",
            "Install Module…: ⌘O to ",
        ])
        for change in LampMenuBar.keyboardChanges {
            let rows = try change.itemIDs.map { try Self.row($0, in: Self.reader()) }
            #expect(rows.compactMap(\.shortcut) == change.current, "\(change.title)")
        }
        // The former keys that still work are the tabs' alternates.
        #expect(try Self.row("window.previousTab", in: Self.reader()).alternates.map(\.description) == ["⌃⇧⇥"])
        #expect(try Self.row("window.nextTab", in: Self.reader()).alternates.map(\.description) == ["⌃⇥"])
        #expect(LampMenuBar.keyboardChanges.compactMap(\.note) == [
            "⌃⇧⇥ and ⌃⇥ still work.", "With more than one tab open, ⌘W closes the tab in front.", "⌘O opens a writing.",
        ])
    }

    @Test func eachBracketAndArrowPairHasOneOwner() {
        for context in Self.everything {
            func owners(_ chord: String) -> [String] {
                Self.rows(context).filter { Self.chords($0).contains { $0.description == chord } }.map(\.id)
            }
            #expect(owners("⌘[") == ["go.back"])
            #expect(owners("⌘]") == ["go.forward"])
            #expect(owners("⇧⌘[") == ["window.previousTab"])
            #expect(owners("⇧⌘]") == ["window.nextTab"])
            #expect(owners("⌥⌘←") == ["go.previousStep"])
            #expect(owners("⌥⌘→") == ["go.nextStep"])
            #expect(owners("⌥⌘[").isEmpty)
            #expect(owners("⌥⌘]").isEmpty)
        }
    }

    @Test func aChordReadsAsAMenuPrintsIt() {
        #expect(LampMenuShortcut("n", [.command, .shift, .option]).description == "⌥⇧⌘N")
        #expect(LampMenuShortcut(LampMenuShortcut.leftArrow, [.command, .shift, .option]).description == "⌥⇧⌘←")
        #expect(LampMenuShortcut(LampMenuShortcut.backTab, [.shift, .control]).description == "⌃⇧⇥")
        #expect(LampMenuShortcut("-").description == "⌘−")
        #expect(LampMenuShortcut(" ", [.control, .command]).description == "⌃⌘Space")
        let reserved = Set(LampMenuBar.reserved.keys.map(\.description))
        #expect(reserved.isSuperset(of: ["⌥⌘Q", "⌃⌘Q", "⇧⌘Q", "⌃⌘D", "⌘⌫", "⌘⌦", "⌘←", "⌘→"]))
    }

    @Test func aButtonsTooltipGivesTheRowsKey() throws {
        let both = LampMenuContext.Ends(previous: true, next: true)
        #expect(LampMenuBar.stepPair(.chapter, both).map(\.tooltip) == ["Previous Chapter (⌥⌘←)", "Next Chapter (⌥⌘→)"])
        #expect(LampMenuBar.stepPair(.planReading, both).map(\.tooltip)
            == ["Previous Plan Reading (⌥⌘←)", "Next Plan Reading (⌥⌘→)"])
        #expect(LampMenuBar.bibleBookPair(both).map(\.tooltip) == ["Previous Bible Book (⌥⇧⌘←)", "Next Bible Book (⌥⇧⌘→)"])
        #expect(LampMenuBar.historyPair(both).map(\.tooltip) == ["Back (⌘[)", "Forward (⌘])"])
        #expect(try Self.row("go.exitPlanMode", in: Self.planMode).tooltip == "Exit Plan Mode")
        #expect(LampMenuBar.studyColumn(Self.reader()).map(\.tooltip) == ["Hide Study Tools (⇧⌘I)", "Show Reader Chat (⇧⌘J)"])
    }

    // MARK: - Titles

    @Test func theStepPairIsNamedByThePlaceInFront() throws {
        let cases: [(LampMenuContext, String)] = [
            (Self.reader(), "Chapter"), (Self.planMode, "Plan Reading"),
            (Self.place(.books, step: .section), "Section"), (Self.window(.bookReader, step: .section), "Section"),
            (Self.writing(), "Writing"), (Self.article, "Entry"),
        ]
        for (context, name) in cases {
            #expect(try Self.row("go.previousStep", in: context).title == "Previous \(name)")
            #expect(try Self.row("go.nextStep", in: context).title == "Next \(name)")
            #expect(try Self.row("go.previousStep", in: context).isEnabled)
            var last = context
            last.steps.next = false
            #expect(try !Self.row("go.nextStep", in: last).isEnabled)
            #expect(try Self.row("go.previousStep", in: last).isEnabled)
        }
        #expect(try !Self.row("go.nextStep", in: Self.place(.today)).isEnabled)

        // The Bible Book rows and Exit Plan Mode follow the pair everywhere.
        for context in Self.everything {
            let go = try #require(LampMenuBar.menus(context).first { $0.title == "Go" }).items
            let start = try #require(go.firstIndex { $0.id == "go.previousStep" })
            #expect(go[start...].filter { $0.kind != .separator }.prefix(5).map(\.id) == [
                "go.previousStep", "go.nextStep", "go.previousBibleBook", "go.nextBibleBook", "go.exitPlanMode",
            ])
            let reader = context.window == .library && context.place == .reader
            #expect(try Self.row("go.nextBibleBook", in: context).isEnabled == reader)
            #expect(try Self.row("go.exitPlanMode", in: context).isEnabled == (context.step == .planReading))
        }
        #expect(try Self.row("passage.readFromBeginning", in: Self.planMode).title == "Read Reading from Beginning")
        #expect(try Self.row("passage.readFromBeginning", in: Self.reader()).title == "Read Chapter from Beginning")
    }

    @Test func withAIOffNothingNamesAChatTheAssistantOrReview() {
        for context in Self.everything where !context.aiEnabled {
            for name in Self.rows(context).flatMap({ [$0.title] + $0.formerNames }) {
                for word in ["Chat", "Assistant", "Review"] {
                    #expect(!name.contains(word), "\(name)")
                }
            }
        }
        #expect(Self.rows(Self.reader()).contains { $0.title == "Show Reader Chat" })
    }

    @Test func noTitleUsesARetiredWord() {
        for title in Self.everything.flatMap(Self.rows).map(\.title) {
            for word in ["Devotional", "Presentation", "Inspector"] {
                #expect(!title.contains(word), "\(title)")
            }
        }
    }

    @Test func anEllipsisMarksOnlyWhatAsksForMore() {
        let asking = Set(Self.everything.flatMap(Self.rows).filter { $0.title.hasSuffix("…") }.map(\.id))
        #expect(asking == [
            "app.checkForUpdates", "app.settings",
            "file.newReadingPlan", "file.openWriting", "file.installModule", "file.importStudyData",
            "file.importOrCreate", "file.recoveryCopies",
            "edit.find.find", "edit.find.replace", "edit.startDictation",
            "go.passage", "go.anything", "passage.allTranslations", "study.choosePin",
            "writing.share", "writing.export", "writing.history", "writing.newFile", "writing.trashFile",
            "writing.openOtherFile", "writing.restoreWording",
            "help.report.email", "help.report.issue",
        ])
    }

    @Test func aFormerNameFindsARowThatIsNotCalledThat() {
        for context in Self.everything {
            let rows = Self.rows(context)
            let titles = Set(rows.map(\.title))
            for name in rows.flatMap(\.formerNames) {
                #expect(!titles.contains(name), "\(name)")
            }
            let names = Set(rows.flatMap(\.formerNames))
            for old in [
                "Previous Book", "Next Book", "Back in Reading History", "Forward in Reading History",
                "New Reader Window", "Done", "Workspace", "History", "Go Back", "Go Forward", "New Reader Tab",
                "Show Commentary", "Show Lexicon",
            ] {
                #expect(names.contains(old), "\(old)")
            }
            for (id, name) in [("view.studyTools", "Study Tools"), ("view.writingDetails", "Writing Details")] {
                let row = rows.first { $0.id == id }
                #expect(Set((row?.formerNames ?? []) + [row?.title ?? ""]) == ["Show \(name)", "Hide \(name)"])
            }
            let step = rows.first { $0.id == "go.nextStep" }
            #expect(Set((step?.formerNames ?? []) + [step?.title ?? ""]) == [
                "Next Chapter", "Next Plan Reading", "Next Section", "Next Writing", "Next Entry",
            ])
        }
    }

    // MARK: - Places, tools and the pin

    @Test(arguments: [true, false]) func goListsTheSidebarsPlaces(aiEnabled: Bool) throws {
        let context = Self.reader { $0.aiEnabled = aiEnabled }
        let go = try #require(LampMenuBar.menus(context).first { $0.title == "Go" }).items
        let rows = go.drop { $0.id != "go.place.today" }.filter { $0.kind != .separator }.map(\.title)
        let sidebar = LibrarySection.groups(aiEnabled: aiEnabled).flatMap { group in
            [group.title].compactMap { $0 } + group.places.map(\.displayName)
        }
        #expect(rows == sidebar)
        #expect(go.filter { $0.id.hasPrefix("go.place.") && $0.state == .on }.map(\.title) == ["Reader"])
        #expect(try Self.row("go.place.reader", in: Self.writing()).state == .off)
    }

    @Test func oneStudyRowIsMarkedAndNoneUnderChatOrShut() throws {
        func marked(_ change: (inout LampMenuContext) -> Void) -> [String] {
            Self.rows(Self.reader(change)).filter {
                ($0.id.hasPrefix("study.tool.") || $0.id == "study.pinned") && $0.state == .on
            }.map(\.title)
        }
        #expect(marked { _ in } == ["Commentary"])
        #expect(marked { $0.study = $0.study.applying(.showTool(.lexicon)).pane } == ["Lexicon"])
        #expect(marked { $0.study = $0.study.applying(.showPinned).pane } == ["Bethany"])
        #expect(marked { $0.study = $0.study.applying(.openChat).pane } == [])
        #expect(marked { $0.isStudyColumnOpen = false } == [])
        #expect(marked { $0.place = .books } == [])
        #expect(LampStudyPane.Tool.allCases.map(\.title) == ["Commentary", "Verse", "Notes", "Lexicon"])
        #expect(["study.tool.commentary", "study.tool.verse", "study.tool.notes", "study.tool.dictionary", "study.pinned"]
            .compactMap { try? Self.row($0, in: Self.writing()).shortcut?.description } == ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5"])
    }

    @Test func thePinsRowsNameIt() throws {
        let reader = Self.reader()
        #expect(try Self.row("study.pinned", in: reader).title == "Bethany")
        #expect(try Self.row("study.unpin", in: reader).title == "Unpin Bethany")
        #expect(try Self.row("study.pinBack", in: reader).title == "Back to Villages of Judea")
        #expect(try Self.row("study.pin", in: reader).title == "Pin Beside Reader")
        #expect(try !Self.row("study.pin", in: reader).isEnabled)
        #expect(try Self.row("study.pin", in: Self.article).title == "Pin Bethany Beside Reader")
        #expect(try Self.row("study.pin", in: Self.writing()).title == "Pin Why Jesus Waited Beside Reader")
        #expect(try Self.row("study.pin", in: Self.writing()).isEnabled)

        // Its own place, unless it is what is shown there.
        #expect(try Self.row("study.openPin", in: reader).title == "Open in Dictionaries")
        #expect(try Self.row("study.openPin", in: reader).isEnabled)
        #expect(try !Self.row("study.openPin", in: Self.article).isEnabled)
        let book = Self.reader { $0.study = $0.study.applying(.pin(Self.judea)).pane }
        #expect(try Self.row("study.openPin", in: book).title == "Open in Books")

        // A writing's own window is where it is already.
        let ownWindow = Self.writing { $0.study = $0.study.applying(.pin(Self.waited)).pane }
        #expect(try Self.row("study.openPin", in: ownWindow).title == "Open in Writing")
        #expect(try !Self.row("study.openPin", in: ownWindow).isEnabled)
        #expect(try Self.row("study.openPin", in: Self.writing()).isEnabled)
        for shown in [Self.judea.id, nil] {
            #expect(try Self.row("study.openPin", in: Self.place(.dictionaries, step: .entry)).isEnabled)
            var article = Self.article
            article.itemInFront = shown
            #expect(try Self.row("study.openPin", in: article).isEnabled)
        }
        // On its Outline.md, which can't be pinned, in either window.
        for window in [LampMenuContext.Window.writing, .library] {
            var outline = ownWindow
            (outline.window, outline.place, outline.pinnable) = (window, window == .library ? .writing : nil, nil)
            #expect(try !Self.row("study.openPin", in: outline).isEnabled)
        }
        // Choose Pin… goes to Dictionaries.
        #expect(try !Self.row("study.choosePin", in: Self.article).isEnabled)
        for context in [reader, Self.writing(), Self.place(.books)] {
            #expect(try Self.row("study.choosePin", in: context).isEnabled)
        }
        #expect(try Self.row("study.recentPins", in: reader).items.map(\.title) == ["Villages of Judea — Book"])

        let none = Self.reader { $0.study = LampStudyPane(); $0.recentPins = [] }
        #expect(try Self.row("study.recentPins", in: none).items.map(\.title) == ["No Recent Pins"])
        #expect(try Self.row("study.recentPins", in: none).items.allSatisfy { !$0.isEnabled })
        #expect(try Self.row("study.pinned", in: none).title == "No Pinned Item")
        for id in ["study.pinned", "study.unpin", "study.pinBack", "study.openPin", "study.recentPins"] {
            #expect(try !Self.row(id, in: none).isEnabled, "\(id)")
        }

        #expect(try Self.row("study.note", in: reader).title == "Add Note")
        #expect(try Self.row("study.note", in: Self.reader { $0.selectedVerse = .withNote }).title == "Edit Note")
        #expect(try !Self.row("study.note", in: Self.reader { $0.selectedVerse = .none }).isEnabled)
    }

    // MARK: - State

    @Test func aRowIsEnabledWhereItsCommandHasSomethingToActOn() throws {
        func enabled(_ id: String, _ context: LampMenuContext) throws -> Bool { try Self.row(id, in: context).isEnabled }
        let writingPlace = Self.writing { $0.window = .library; $0.place = .writing }
        // The Reader's column and layout are changed only where they are seen.
        let layouts = LampMenuContext.Layout.allCases.map { "view.layout.\($0.rawValue)" }
        for (context, isReader) in [
            (Self.reader(), true), (Self.planMode, true), (Self.place(.books), false), (Self.article, false),
            (Self.writing(), false), (Self.window(.bookReader), false), (LampMenuContext(), false),
        ] {
            for row in Self.rows(context).filter({
                (["view.studyTools", "view.readerChat", "view.crossReferenceMarkers"] + layouts).contains($0.id)
            }) {
                #expect(row.isEnabled == isReader, "\(row.id) in \(context.window), \(String(describing: context.place))")
            }
        }

        #expect(try enabled("file.newTab", Self.reader()))
        #expect(try enabled("file.newTab", Self.place(.search)))
        #expect(try !enabled("file.newTab", Self.place(.books)))
        #expect(try !enabled("file.newTab", Self.writing()))
        #expect(try !enabled("file.duplicateTab", Self.place(.search)))

        // A writing edited in the library is done with by leaving it.
        #expect(try enabled("writing.done", Self.writing()))
        #expect(try !enabled("writing.done", writingPlace))
        #expect(try !enabled("writing.done", Self.reader()))
        #expect(try enabled("writing.showEditor", Self.writing { $0.writing?.isEditedElsewhere = true }))
        #expect(try !enabled("writing.showEditor", Self.writing()))
        #expect(try !enabled("writing.showEditor", Self.reader()))

        for (id, disable) in [
            ("passage.addCompanion", { $0.canAddCompanion = false }),
            ("passage.swapTranslations", { $0.canSwapCompanion = false }),
        ] as [(String, (inout LampMenuContext) -> Void)] {
            #expect(try enabled(id, Self.reader()))
            #expect(try !enabled(id, Self.reader(disable)), "\(id)")
            #expect(try !enabled(id, Self.place(.books)), "\(id)")
        }
    }

    /// By the text itself, wherever it is: a writing being edited has none.
    @Test func theTextRowsStopWhereTheTextDoes() throws {
        func enabled(_ context: LampMenuContext) -> [String] {
            Self.rows(context).filter { LampMenuBar.textChanges[$0.id] != nil && $0.isEnabled }.map(\.title)
        }
        let typefaces = ["Serif", "Sans Serif"], reset = "Reset Text Appearance"
        // Its line spacing is at the least.
        for (size, titles) in [
            (LampTextScale.readerText.minimum, ["Larger", "Looser"]), (20, ["Larger", "Smaller", "Looser"]),
            (LampTextScale.readerText.maximum, ["Smaller", "Looser"]),
        ] {
            #expect(enabled(Self.reader { $0.text = Self.text(size) }) == titles + typefaces + [reset])
            #expect(enabled(Self.writing { $0.text = Self.text(size) }) == titles + typefaces + [reset])
        }
        for context in [Self.writing(), Self.article, Self.place(.today), Self.window(.slideStudio), LampMenuContext()] {
            #expect(enabled(context) == [])
            #expect(try !Self.row("view.lineSpacing", in: context).isEnabled && !Self.row("view.typeface", in: context).isEnabled)
        }
        func marked(_ context: LampMenuContext) -> [String] {
            Self.rows(context).filter { typefaces.contains($0.title) && $0.state == .on }.map(\.title)
        }
        #expect(marked(Self.reader { $0.text = Self.text(20, .sansSerif) }) == ["Sans Serif"])
        #expect(marked(Self.reader()) == ["Serif"] && marked(Self.writing()) == [])
        // Each row does something of its own.
        #expect(Self.rows(Self.reader()).filter { LampMenuBar.textChanges[$0.id] != nil }.count == LampMenuBar.textChanges.count)
    }

    @Test func reviewStandsApartAfterFiles() throws {
        let writing = try #require(LampMenuBar.menus(Self.writing()).first { $0.title == "Writing" }).items
        #expect(writing.suffix(5).map(\.title) == ["Write in", "Revision History…", "Files", "", "Review"])
        let off = Self.writing { $0.aiEnabled = false }
        #expect(LampMenuBar.menus(off).first { $0.title == "Writing" }?.items.last?.title == "Files")
    }

    @Test func showAndHideFollowTheColumn() throws {
        func titles(_ change: (inout LampMenuContext) -> Void) throws -> [String] {
            try ["view.studyTools", "view.readerChat"].map { try Self.row($0, in: Self.reader(change)).title }
        }
        #expect(try titles { _ in } == ["Hide Study Tools", "Show Reader Chat"])
        #expect(try titles { $0.study = $0.study.applying(.openChat).pane } == ["Show Study Tools", "Hide Reader Chat"])
        #expect(try titles { $0.isStudyColumnOpen = false } == ["Show Study Tools", "Show Reader Chat"])
        #expect(try Self.row("passage.readAloud", in: Self.reader { $0.isReadingAloud = true }).title == "Stop Read Aloud")
    }

    @Test func aToggleKeepsItsMarkWhereItIsDisabled() throws {
        let settings = ["view.layout.sideBySide", "view.crossReferenceMarkers", "study.linkScrolling"]
        for isOn in [true, false] {
            func set(_ context: inout LampMenuContext) {
                context.layout = isOn ? .sideBySide : .versePerLine
                context.showsCrossReferenceMarkers = isOn
                context.linksStudyScrolling = isOn
            }
            for id in settings {
                let expected = isOn ? LampMenuItem.State.on : .off
                #expect(try Self.row(id, in: Self.reader(set)).state == expected, "\(id)")
                #expect(try Self.row(id, in: Self.writing(set)).state == expected, "\(id) in a writing window")
            }
        }
        #expect(try !Self.row("study.linkScrolling", in: Self.writing()).isEnabled)
        #expect(try !Self.row("view.layout", in: Self.writing()).isEnabled)
    }

    @Test func filesMarkTheOneInFrontAndTheOthersOpen() throws {
        let files = try Self.row("writing.files", in: Self.writing()).items.filter { $0.id.hasPrefix("writing.file.") }
        #expect(files.map(\.title) == ["Main Prose", "Outline.md", "Sources.md", "References.md"])
        #expect(files.map(\.state) == [.mixed, .on, .mixed, .off])
        #expect(try Self.row("writing.trashFile", in: Self.writing()).title == "Move “Outline.md” to Trash…")
        #expect(try !Self.row("writing.trashFile", in: Self.writing { $0.writing?.trashableFile = nil }).isEnabled)
    }

    /// What the editor in front says decides its own rows and no others.
    @Test func eachThingAWritingSaysIsItsRowsOwn() {
        typealias Change = (name: String, rows: [String], change: (inout LampMenuContext) -> Void)
        let review = ["review", "nextChange", "previousChange", "markSelection", "markAll", "restoreWording"].map { "writing.\($0)" }
        let workspace = ["writing.openOtherFile", "writing.revealWorkspace"]
        let output = ["writing.present", "writing.share", "writing.export"]
        let surfaces = ["writing.surface", "writing.surface.visual", "writing.surface.markdown"]
        let files = ["prose", "outline", "sources", "references"].map { "writing.file.\($0)" }
        let panes = ["view.writingDetails", "view.writingAssistant"]
        let editors = review + workspace + surfaces + files + panes
            + ["writing.history", "writing.files", "writing.newFile", "writing.trashFile"]
        let changes: [Change] = [
            ("not My Writing's", ["writing.export"], { $0.writing?.canExport = false }),
            ("not saved yet", output, { $0.writing?.isSaved = false }),
            ("only Markdown will do", ["writing.surface.visual"], { $0.writing?.canWriteVisually = false }),
            ("no history", ["writing.history"], { $0.writing?.hasHistory = false }),
            ("nothing to build", ["writing.deck"], { $0.writing?.canBuildDeck = false }),
            ("no workspace", workspace, { $0.writing?.isWorkspaceAvailable = false }),
            ("nothing to trash", ["writing.trashFile"], { $0.writing?.trashableFile = nil }),
            ("no selection to mark", ["writing.markSelection"], { $0.writing?.review?.canMarkSelection = false }),
            ("nothing to restore", ["writing.restoreWording"], { $0.writing?.review?.canRestoreWording = false }),
            ("no change to step to", ["writing.nextChange", "writing.previousChange"], { $0.writing?.review?.canStep = false }),
            ("no marks", review, { $0.writing?.review = nil }),
            ("edited elsewhere", ["writing.showEditor"], { $0.writing?.isEditedElsewhere = true }),
            ("nothing to save", ["file.save"], { $0.canSave = false }),
            ("read", editors, { $0.writing?.isEditing = false }),
            ("no editor", editors + output + ["writing.deck", "writing.resume"], { $0.writing = nil }),
        ]
        func enabled(_ context: LampMenuContext) -> [String: Bool] {
            Dictionary(uniqueKeysWithValues: Self.rows(context).filter {
                $0.kind != .separator && $0.kind != .heading
                    && ["writing.", "view.writing", "file.save"].contains(where: $0.id.hasPrefix)
            }.map { ($0.id, $0.isEnabled) })
        }
        let before = enabled(Self.writing())
        for (name, rows, change) in changes {
            let after = enabled(Self.writing(change))
            #expect(Set(before.keys).union(after.keys).filter { before[$0] != after[$0] } == Set(rows), "\(name)")
        }
    }

    @Test func formatFollowsTheEditorWithTheCaret() throws {
        let inline = ["bold", "italic", "underline", "strikethrough"]
        let blocks = ["heading1", "heading2", "heading3", "quote", "bulletedList", "numberedList"]
        for (target, inlineEnabled, blockEnabled) in [
            (LampMenuContext.FormatTarget.visual, true, true), (.markdown, true, false), (.none, false, false),
        ] {
            let context = Self.reader { $0.formatTarget = target }
            for name in inline {
                let row = try Self.row("format.\(name)", in: context)
                #expect(row.isEnabled == inlineEnabled, "\(name) for \(target)")
                #expect(row.shortcut != nil)
            }
            for name in blocks {
                let row = try Self.row("format.\(name)", in: context)
                #expect(row.isEnabled == blockEnabled, "\(name) for \(target)")
                #expect((row.shortcut != nil) == blockEnabled, "\(name) for \(target)")
            }
        }
    }

    @Test func closeNamesTheTabOnlyWhenThereAreSeveral() throws {
        func closing(_ context: LampMenuContext) -> [String] {
            Self.rows(context).filter { ["⌘W", "⇧⌘W"].contains($0.shortcut?.description) }
                .map { "\($0.title) \($0.shortcut?.description ?? "")" }
        }
        let several = ["Close Tab ⌘W", "Close Window ⇧⌘W"]
        #expect(closing(Self.reader()) == several)
        #expect(closing(Self.writing()) == several)
        #expect(closing(Self.reader { $0.tabs = .init(kind: .reader, count: 1) }) == ["Close ⌘W"])
        // The new key closes the window however many tabs it has.
        #expect(try Self.row("file.close", in: Self.article).alternates.map(\.description) == ["⇧⌘W"])
        #expect(closing(Self.article) == ["Close ⌘W"])
        // The tab bar is hidden in plan mode.
        #expect(closing(Self.planMode) == ["Close ⌘W"])
        #expect(try !Self.row("file.duplicateTab", in: Self.planMode).isEnabled)
        #expect(try !Self.row("window.nextTab", in: Self.planMode).isEnabled)
        #expect(try Self.row("window.nextTab", in: Self.reader()).isEnabled)
    }

    @Test func aWritingsDecksDecideItsDeckRow() throws {
        let one = LampMenuContext.Row(id: "one", title: "Waiting")
        let two = LampMenuContext.Row(id: "two", title: "Four Days")
        func deck(_ decks: [LampMenuContext.Row]) throws -> LampMenuItem {
            try #require(Self.rows(Self.writing { $0.writing?.decks = decks }).first { $0.id.hasPrefix("writing.deck") })
        }
        #expect(try deck([]).title == "Build Deck")
        #expect(try deck([one]).title == "Open Deck")
        // By the deck, so that one unlinked meanwhile isn't built again.
        #expect(try deck([one]).id == "writing.deck.one")
        #expect(try deck([one, two]).title == "Decks")
        #expect(try deck([one, two]).items.map(\.title) == ["Waiting", "Four Days"])
        // Nor by the row that built one, where two have come since.
        #expect(try deck([]).id != deck([one, two]).id)
        #expect(try !Self.row("writing.deck", in: Self.reader()).isEnabled)
    }

    @Test func rowsOfferOneByItsNameWhileItIsOn() throws {
        let two = [LampMenuContext.Row(id: "one", title: "Waiting"), .init(id: "two", title: "Four Days")]
        let rows = Self.rows(Self.writing { $0.writing?.decks = two })
        let list = try #require(rows.first { $0.id == "writing.decks" }), deck = try #require(list.items.first)
        #expect([list].offers(deck) && ![list].offers(list))
        var other = deck
        other.isEnabled = false
        #expect(![other].offers(deck))
        other = deck
        (other.isEnabled, other.state) = (true, .on)
        #expect([other].offers(deck))
        #expect(!LampMenuBar.pinRows(Self.reader()).offers(deck))
    }

    @Test func resumeNamesTheLastWritingUnlessItIsInFront() throws {
        #expect(try Self.row("writing.resume", in: Self.reader()).title == "Resume Why Jesus Waited")
        #expect(try Self.row("writing.resume", in: Self.reader()).isEnabled)
        #expect(try !Self.row("writing.resume", in: Self.writing()).isEnabled)
        #expect(try Self.row("writing.resume", in: Self.writing { $0.writing = .init(id: "another") }).isEnabled)
        #expect(try !Self.row("writing.resume", in: LampMenuContext()).isEnabled)
    }

    @Test func layoutsAreTheReadersOwn() {
        #expect(LampMenuContext.Layout.allCases.map(\.rawValue) == ReaderLayoutMode.allCases.map(\.rawValue))
        #expect(LampMenuContext.Layout.allCases.map(\.title) == ReaderLayoutMode.allCases.map(\.title))
    }

    // MARK: - Lists

    @Test func translationsAreTheCurrentOneThenTheRecentThenTheLibrarys() throws {
        let library = [
            ("bsb", "English"), ("kjv", "English"), ("web", "English"), ("asv", "English"),
            ("sblgnt", "Greek"), ("wlc", "Hebrew"), ("vulgate", "Latin"), ("ylt", "English"),
        ].map { LampMenuBar.Translation(id: $0.0, name: $0.0.uppercased(), language: $0.1) }
        let groups = LampMenuBar.translations(library, current: "ylt", recent: ["ylt", "vulgate", "gone", "wlc"])
        #expect(groups.map(\.title) == ["English", "Hebrew", "Latin"])
        #expect(groups.map { $0.rows.map(\.id) } == [["bsb", "kjv", "web", "ylt"], ["wlc"], ["vulgate"]])
        #expect(groups.flatMap(\.rows).filter(\.isOn).map(\.id) == ["ylt"])
        // The palette's name for choosing one, and the reader's own.
        #expect(try Self.row("passage.translation.bsb", in: Self.reader()).formerNames
            == ["Read in Berean Standard Bible", "Read in BSB"])
        #expect(LampMenuBar.translations(library, current: nil, recent: []).flatMap(\.rows).map(\.id)
            == ["bsb", "kjv", "web", "asv", "sblgnt", "wlc"])
    }

    /// As every other list of translations has it.
    @Test func languagesAreNamedWhereThereIsMoreThanOne() {
        let library = [("bsb", "English"), ("web", "English"), ("wlc", "Hebrew")]
            .map { LampMenuBar.Translation(id: $0.0, name: $0.0.uppercased(), language: $0.1) }
        func rows(_ library: [LampMenuBar.Translation], in place: LampLibraryPlace = .reader) -> [LampMenuItem] {
            LampMenuBar.translation(in: Self.reader {
                $0.place = place
                $0.translations = LampMenuBar.translations(library, current: "web", recent: [])
            }).items.filter { $0.kind != .separator }
        }
        #expect(rows(library).map(\.title) == ["English", "BSB", "WEB", "Hebrew", "WLC", "All Translations…"])
        #expect(rows(library).filter { $0.kind == .heading }.map(\.title) == ["English", "Hebrew"])
        #expect(rows(Array(library.prefix(2))).map(\.title) == ["BSB", "WEB", "All Translations…"])
        #expect(rows([]).map(\.title) == ["All Translations…"])
        #expect(rows(library, in: .books).allSatisfy { $0.kind == .heading || !$0.isEnabled })
        #expect(rows(library, in: .books).filter { $0.state == .on }.map(\.title) == ["WEB"])
    }

    /// One reading can always be stopped, though its passage has gone.
    @Test func readAloudStartsWhereItCanAndAlwaysStops() {
        func enabled(_ change: (inout LampMenuContext) -> Void) -> [String] {
            LampMenuBar.readAloudRows(Self.reader(change)).filter(\.isEnabled).map(\.title)
        }
        let beginning = "Read Chapter from Beginning", verse = "Read from Selected Verse"
        #expect(enabled { _ in } == ["Read Aloud", beginning, verse])
        #expect(enabled { $0.selectedVerse = .none } == ["Read Aloud", beginning])
        #expect(enabled { $0.isReadingAloud = true } == ["Stop Read Aloud", beginning, verse])
        #expect(enabled { $0.canReadAloud = false } == [])
        #expect(enabled { ($0.canReadAloud, $0.isReadingAloud) = (false, true) } == ["Stop Read Aloud"])
        #expect(enabled { ($0.place, $0.isReadingAloud) = (.books, true) } == ["Stop Read Aloud"])
        #expect(enabled { ($0.window, $0.place, $0.isReadingAloud) = (.writing, nil, true) } == ["Stop Read Aloud"])
        // Help finds it by either name.
        #expect(LampMenuBar.readAloudRows(Self.reader())[0].formerNames == ["Stop Read Aloud"])
        #expect(LampMenuBar.readAloudRows(Self.reader { $0.isReadingAloud = true })[0].formerNames == ["Read Aloud"])
    }

    @Test func openRecentHoldsTenNewestSinceItWasCleared() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let writings = (0..<12).map {
            LampMenuBar.RecentWriting(id: "\($0)", title: "Writing \($0)", changed: start.addingTimeInterval(Double($0)))
        }.shuffled()
        #expect(LampMenuBar.openRecent(writings, clearedAt: nil).map(\.id) == (2..<12).reversed().map(String.init))
        #expect(LampMenuBar.openRecent(writings, clearedAt: start.addingTimeInterval(9)).map(\.id) == ["11", "10"])
        #expect(LampMenuBar.openRecent(writings, clearedAt: start.addingTimeInterval(11)).isEmpty)
    }

    // MARK: - The source

    /// The keys views take for themselves, outside `LampBibleCommands` and a
    /// sheet's default and cancel buttons, by each way `keysTaken` knows.
    /// It reads text, so a chord built elsewhere and passed in isn't seen.
    @Test func viewsTakeOnlyTheKeysListedHere() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "LampBibleCommands.swift" }
        var found: [String] = []
        for file in files {
            found += Self.keysTaken(in: try String(contentsOf: file, encoding: .utf8)).map { "\(file.lastPathComponent) \($0)" }
        }
        #expect(found.sorted() == [
            "CommandPaletteView.swift func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)",
            "CommentaryTextPane.swift func keyDown(with event: NSEvent)",
            "DevotionalAgentWorkspaceView.swift addLocalMonitorForEvents(matching: .keyDown)",
            "DictionaryEntryTable.swift func keyDown(with event: NSEvent)",
            "LibraryTabStrip.swift .keyboardShortcut(.tab, modifiers: .control)",
            #"LibraryTabStrip.swift .keyboardShortcut(KeyEquivalent("\u{19}"), modifiers: [.control, .shift])"#,
            "MarkdownTextEditor.swift func performKeyEquivalent(with event: NSEvent)",
            "PassagePicker.swift .onKeyPress(.escape)",
            "PassagePicker.swift .onKeyPress(.return)",
            "PassagePicker.swift .onKeyPress(.space)",
            "PassagePicker.swift .onKeyPress(keys: [.tab, Self.backTab])",
            "PassagePicker.swift .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow])",
            "ReaderTextViews.swift addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown])",
            "SlidePresentationView.swift addLocalMonitorForEvents(matching: .keyDown)",
            "SlideStudioView.swift .onDeleteCommand",
            "SlideStudioView.swift .onMoveCommand",
            "SlideStudioView.swift .keyboardShortcut(.delete, modifiers: [])",
            "UnifiedSearchView.swift .onKeyPress(.downArrow)",
            "UnifiedSearchView.swift .onKeyPress(.upArrow)",
            "WritingFindBar.swift .onExitCommand",
        ].sorted())
    }

    @Test func theScanSeesEveryWayAViewTakesAKey() {
        #expect(Self.keysTaken(in: """
        a.keyboardShortcut("a"); b.keyboardShortcut("b", modifiers: [.command, .shift])
        // c.keyboardShortcut("c")
        d.keyboardShortcut(.defaultAction).keyboardShortcut(.cancelAction)
        e.keyboardShortcut(
            KeyEquivalent("e"),
            modifiers: .control
        )
        let f = KeyboardShortcut("f", modifiers: .command)
        g.onKeyPress(.return) { act() }.onKeyPress { act($0) }
        override func performKeyEquivalent(with event: NSEvent) -> Bool { super.performKeyEquivalent(with: event) }
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { $0 }
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { $0 }
        view.onExitCommand { close() }.onMoveCommand(perform: move).onDeleteCommand(perform: canDelete ? delete : nil)
        let h: KeyboardShortcut? = .init("h", modifiers: .command); let i = KeyboardShortcut.init("i")
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool { false }
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool { false }
        override func keyDown(with event: NSEvent) { super.keyDown(with: event) }
        NSEvent.addLocalMonitorForEvents(matching: mask) { $0 }
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, extra]) { _ in }
        """) == [
            #".keyboardShortcut("a")"#, #".keyboardShortcut("b", modifiers: [.command, .shift])"#,
            #".keyboardShortcut(KeyEquivalent("e"), modifiers: .control)"#,
            #"KeyboardShortcut("f", modifiers: .command)"#,
            ".onKeyPress(.return)", ".onKeyPress, any key", "func performKeyEquivalent(with event: NSEvent)",
            "addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown])",
            ".onExitCommand", ".onMoveCommand(perform: move)", ".onDeleteCommand(perform: canDelete ? delete : nil)",
            #"KeyboardShortcut? = .init("h", modifiers: .command)"#, #"KeyboardShortcut.init("i")"#,
            "func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)",
            "func textView(_ textView: NSTextView, doCommandBy selector: Selector)",
            "func keyDown(with event: NSEvent)",
            "addLocalMonitorForEvents(matching: mask)", "addGlobalMonitorForEvents(matching: [.leftMouseDown, extra])",
        ])
    }

    /// Each call in Swift `source` that takes a key, with its arguments, in
    /// the source's order; lines that are comments, sheets' default and cancel
    /// buttons and monitors whose mask names the mouse alone left out.
    private static func keysTaken(in source: String) -> [String] {
        let code = source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("//") }.joined(separator: " ")
        let calls = #/\.keyboardShortcut\(|\bKeyboardShortcut\(|\.on(?:KeyPress|ExitCommand|MoveCommand|DeleteCommand)\s*[({]|\bKeyboardShortcut(?:\.init\(|\??\s*=\s*\.init\()|func (?:performKeyEquivalent|keyDown)\(|func \w+\([^()]*doCommandBy[^()]*\)|add(?:Local|Global)MonitorForEvents\(/#
        return code.matches(of: calls).compactMap { call in
            if call.output.contains("doCommandBy") { return String(call.output) }
            if call.output.hasSuffix("{") {
                let name = call.output.dropLast().trimmingCharacters(in: .whitespaces)
                return name == ".onKeyPress" ? "\(name), any key" : name
            }
            var depth = 0
            let open = code[call.range].firstIndex(of: "(")!
            let close = code[open...].indices.first { index in
                if code[index] == "(" { depth += 1 }
                if code[index] == ")" { depth -= 1 }
                return depth == 0
            }
            let arguments = code[code.index(after: open)..<(close ?? code.endIndex)].trimmingCharacters(in: .whitespaces)
            if arguments == ".defaultAction" || arguments == ".cancelAction" { return nil }
            if call.output.hasSuffix("MonitorForEvents("),
               arguments.wholeMatch(of: #/matching: (?:\[(?:\.\w+(?:, )?)+\]|\.\w+)/#) != nil,
               !arguments.contains(#/key|flagsChanged|any/#.ignoresCase()) { return nil }
            return "\(code[call.range.lowerBound..<open])(\(arguments))"
        }
    }
}
