import AppKit
import Foundation
import LampCore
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
            [.init(id: "bsb", name: "Berean Standard Bible", language: "English")], current: "bsb", recent: []
        )
        context.canAddCompanion = true
        context.canSwapCompanion = true
        context.canReadAloud = true
        context.selectedVerse = .withoutNote
        context.study = context.study.applying(.pin(judea)).pane.applying(.pin(bethany)).pane
            .applying(.showTool(.commentary)).pane
        context.isStudyColumnOpen = true
        context.recentPins = [.init(id: "judea", title: "Villages of Judea — Book")]
        context.tabs = .init(kind: .reader, count: 3)
        context.lastWriting = .init(id: "waited", title: "Why Jesus Waited")
        context.openRecent = [.init(id: "waited", title: "Why Jesus Waited")]
        change(&context)
        return context
    }

    private static func place(_ place: LampLibraryPlace, step: LampMenuContext.Step = .none) -> LampMenuContext {
        reader {
            $0.place = place
            $0.step = step
            $0.tabs = nil
        }
    }

    private static let article = reader {
        $0.place = .dictionaries
        $0.step = .entry
        $0.tabs = nil
        $0.pinnable = "Bethany"
    }

    private static func writing(_ change: (inout LampMenuContext) -> Void = { _ in }) -> LampMenuContext {
        reader {
            $0.window = .writing
            $0.place = nil
            $0.step = .writing
            $0.pinnable = "Why Jesus Waited"
            $0.formatTarget = .visual
            $0.tabs = .init(kind: .document, count: 2)
            var writing = LampMenuContext.Writing(id: "waited")
            writing.canBuildDeck = true
            writing.files = [
                .init(id: "prose", title: "Main Prose", tab: .open),
                .init(id: "outline", title: "Outline.md", tab: .active),
                .init(id: "sources", title: "Sources.md", tab: .open),
                .init(id: "references", title: "References.md", tab: .closed),
            ]
            writing.trashableFile = "Outline.md"
            $0.writing = writing
            change(&$0)
        }
    }

    private static let planMode = reader { $0.step = .planReading }

    private static func window(_ window: LampMenuContext.Window, step: LampMenuContext.Step = .none) -> LampMenuContext {
        reader {
            $0.window = window
            $0.place = nil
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
            reader { $0.isEditingNote = true; $0.formatTarget = .visual },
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

    /// Each chord Lamp had before the menus were laid out by place, and its row now.
    private static let before: [(chord: String, id: String)] = [
        ("⌘N", "file.newWindow"), ("⌘T", "file.newTab"), ("⇧⌘N", "file.newWriting"), ("⌥⇧⌘N", "file.newDeck"),
        ("⌘O", "file.installModule"), ("⌥⌘O", "file.importStudyData"), ("⇧⌘M", "file.importOrCreate"),
        ("⌘S", "file.save"), ("⌘W", "file.closeTab"), ("⌘W", "file.closeWindow"),
        ("⌘F", "edit.find.find"), ("⌥⌘F", "edit.find.replace"), ("⌘G", "edit.find.next"), ("⇧⌘G", "edit.find.previous"),
        ("⌘K", "go.anything"), ("⌘L", "go.passage"), ("⇧⌘L", "study.linkScrolling"),
        ("⌘[", "go.previousStep"), ("⌘]", "go.nextStep"),
        ("⇧⌘[", "go.previousBibleBook"), ("⇧⌘]", "go.nextBibleBook"),
        ("⌥⌘[", "go.back"), ("⌥⌘]", "go.forward"),
        ("⇧⌘I", "view.studyTools"), ("⇧⌘J", "view.readerChat"), ("⌘+", "view.larger"), ("⌘−", "view.smaller"),
        ("⌃⇧⇥", "window.previousTab"), ("⌃⇥", "window.nextTab"),
        ("⌥⌘←", "go.previousStep"), ("⌥⌘→", "go.nextStep"),
        ("⇧⌘E", "writing.done"), ("⌃⌘S", "view.sidebar"),
    ]

    @Test func everyFormerChordKeepsItsCommandOrIsADeclaredMove() throws {
        let moved = LampMenuBar.keyboardChanges.flatMap { change in
            zip(change.itemIDs, change.former).map { "\($1) \($0)" }
        }
        #expect(Set(moved).isSubset(of: Self.before.map { "\($0.chord) \($0.id)" }))
        for (chord, id) in Self.before {
            let row = try Self.row(id, in: Self.reader())
            let declared = moved.contains("\(chord) \(id)")
            #expect((row.shortcut?.description == chord) != declared, "\(id) had \(chord)")
        }
        // The second New Window, and an inspector Lamp doesn't have.
        for retired in ["⌥⌘N", "⌃⌘I"] {
            #expect(!Self.everything.flatMap(Self.rows).flatMap(Self.chords).contains { $0.description == retired })
        }
        #expect(try Self.row("file.newWindow", in: Self.reader()).formerNames.contains("New Reader Window"))
    }

    @Test func theSixKeyboardChangesReadAsTheRowsDo() throws {
        #expect(LampMenuBar.keyboardChanges.map(\.title) == [
            "Previous and Next Chapter", "Previous and Next Bible Book", "Back and Forward in Reading History",
            "Previous and Next Tab", "Close Window", "Install Module…",
        ])
        for change in LampMenuBar.keyboardChanges {
            let rows = try change.itemIDs.map { try Self.row($0, in: Self.reader()) }
            #expect(rows.compactMap(\.shortcut) == change.current, "\(change.title)")
            #expect(change.former.count == change.itemIDs.count)
        }
        // The former keys that still work are the tabs' alternates.
        #expect(try Self.row("window.previousTab", in: Self.reader()).alternates.map(\.description) == ["⌃⇧⇥"])
        #expect(try Self.row("window.nextTab", in: Self.reader()).alternates.map(\.description) == ["⌃⇥"])
        #expect(try Self.row("file.openWriting", in: Self.reader()).shortcut?.description == "⌘O")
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

        // Its own place, unless that is where it already is.
        #expect(try Self.row("study.openPin", in: reader).title == "Open in Dictionaries")
        #expect(try Self.row("study.openPin", in: reader).isEnabled)
        #expect(try !Self.row("study.openPin", in: Self.article).isEnabled)
        let book = Self.reader { $0.study = $0.study.applying(.pin(Self.judea)).pane }
        #expect(try Self.row("study.openPin", in: book).title == "Open in Books")

        let none = Self.reader { $0.study = LampStudyPane(); $0.recentPins = [] }
        #expect(try Self.row("study.pinned", in: none).title == "No Pinned Item")
        for id in ["study.pinned", "study.unpin", "study.pinBack", "study.openPin", "study.recentPins"] {
            #expect(try !Self.row(id, in: none).isEnabled, "\(id)")
        }

        #expect(try Self.row("study.note", in: reader).title == "Add Note")
        #expect(try Self.row("study.note", in: Self.reader { $0.selectedVerse = .withNote }).title == "Edit Note")
        #expect(try !Self.row("study.note", in: Self.reader { $0.selectedVerse = .none }).isEnabled)
    }

    // MARK: - State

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
        let settings = ["view.layout.sideBySide", "view.crossReferenceMarkers", "view.typeface.sansSerif",
                        "study.linkScrolling"]
        for isOn in [true, false] {
            func set(_ context: inout LampMenuContext) {
                context.layout = isOn ? .sideBySide : .versePerLine
                context.showsCrossReferenceMarkers = isOn
                context.typeface = isOn ? .sansSerif : .serif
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
        #expect(closing(Self.article) == ["Close ⌘W"])
        // The tab bar is hidden in plan mode.
        #expect(closing(Self.planMode) == ["Close ⌘W"])
        #expect(try !Self.row("window.nextTab", in: Self.planMode).isEnabled)
        #expect(try Self.row("window.nextTab", in: Self.reader()).isEnabled)
    }

    @Test func aWritingsDecksDecideItsDeckRow() throws {
        let one = LampMenuContext.Row(id: "one", title: "Waiting")
        let two = LampMenuContext.Row(id: "two", title: "Four Days")
        func deck(_ decks: [LampMenuContext.Row]) throws -> LampMenuItem {
            try Self.row("writing.deck", in: Self.writing { $0.writing?.decks = decks })
        }
        #expect(try deck([]).title == "Build Deck")
        #expect(try deck([one]).title == "Open Deck")
        #expect(try deck([one, two]).title == "Decks")
        #expect(try deck([one, two]).items.map(\.title) == ["Waiting", "Four Days"])
        #expect(try !Self.row("writing.deck", in: Self.reader()).isEnabled)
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

    @Test func translationsAreTheCurrentOneThenTheRecentThenTheLibrarys() {
        let library = [
            ("bsb", "English"), ("kjv", "English"), ("web", "English"), ("asv", "English"),
            ("sblgnt", "Greek"), ("wlc", "Hebrew"), ("vulgate", "Latin"), ("ylt", "English"),
        ].map { LampMenuBar.Translation(id: $0.0, name: $0.0.uppercased(), language: $0.1) }
        let groups = LampMenuBar.translations(library, current: "ylt", recent: ["ylt", "vulgate", "gone", "wlc"])
        #expect(groups.map(\.title) == ["English", "Hebrew", "Latin"])
        #expect(groups.map { $0.rows.map(\.id) } == [["bsb", "kjv", "web", "ylt"], ["wlc"], ["vulgate"]])
        #expect(groups.flatMap(\.rows).filter(\.isOn).map(\.id) == ["ylt"])
        #expect(LampMenuBar.translations(library, current: nil, recent: []).flatMap(\.rows).map(\.id)
            == ["bsb", "kjv", "web", "asv", "sblgnt", "wlc"])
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

    /// Every key a view takes for itself, outside `LampBibleCommands` and a
    /// sheet's default and cancel buttons.
    @Test func viewsTakeOnlyTheKeysListedHere() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "LampBibleCommands.swift" }
        var found: [String] = []
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                guard let call = line.range(of: ".keyboardShortcut(") else { continue }
                let argument = line[call.upperBound...]
                if argument.hasPrefix(".defaultAction") || argument.hasPrefix(".cancelAction") { continue }
                found.append("\(file.lastPathComponent) \(argument.dropLast())")
            }
        }
        #expect(found.sorted() == [
            "BookModulesView.swift .leftArrow, modifiers: [.command, .option]",
            "BookModulesView.swift .rightArrow, modifiers: [.command, .option]",
            "DevotionalEditorView.swift \"e\", modifiers: [.command, .shift]",
            "DevotionalsAndQuizzesView.swift .leftArrow, modifiers: [.command, .option]",
            "DevotionalsAndQuizzesView.swift .leftArrow, modifiers: [.command, .option]",
            "DevotionalsAndQuizzesView.swift .rightArrow, modifiers: [.command, .option]",
            "DevotionalsAndQuizzesView.swift .rightArrow, modifiers: [.command, .option]",
            "DictionariesView.swift shortcut(for: chip.word.place)",
            "LibraryRootView.swift \"[\", modifiers: .command",
            "LibraryRootView.swift \"[\", modifiers: [.command, .option]",
            "LibraryRootView.swift \"[\", modifiers: [.command, .shift]",
            "LibraryRootView.swift \"]\", modifiers: .command",
            "LibraryRootView.swift \"]\", modifiers: [.command, .option]",
            "LibraryRootView.swift \"]\", modifiers: [.command, .shift]",
            "LibraryRootView.swift \"i\", modifiers: [.command, .shift]",
            "LibraryRootView.swift \"j\", modifiers: [.command, .shift]",
            "LibraryTabStrip.swift .tab, modifiers: .control",
            "LibraryTabStrip.swift KeyEquivalent(\"\\u{19}\"), modifiers: [.control, .shift]",
            "SkillEditorWindow.swift \"s\", modifiers: .command",
            "SlideStudioView.swift \"s\", modifiers: .command",
            "SlideStudioView.swift .delete, modifiers: []",
            "StudyInspectorView.swift \"s\", modifiers: .command",
            "TextSizeMenu.swift key, modifiers: .command",
        ].sorted())
    }
}
