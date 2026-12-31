import AppKit
import Combine
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI
import UniformTypeIdentifiers

struct LibraryRootView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    /// ⌘K: the palette that goes anywhere in Lamp, over this window.
    @State private var paletteScope: CommandPaletteScope?
    /// The decks the palette can open by name, read as it opens.
    @State private var paletteDecks: [LampPresentationDeck] = []
    /// Whether this window is the one being used, which is how the library
    /// knows whose place to hand to the writing editor and Slide Studio.
    @Environment(\.controlActiveState) private var controlActiveState
    @EnvironmentObject private var model: LibraryModel
    /// This window's own place in scripture. Each reader window has one, which
    /// is what lets two of them sit on different chapters.
    // The reader's settings, for the window's reader toolbar.
    @AppStorage("reader.fontSize") private var fontSize = LampTextScale.readerText.defaultValue
    @AppStorage("reader.lineSpacing") private var lineSpacing = LampTextScale.readerLineSpacing.defaultValue
    @AppStorage("reader.typeface") private var typeface = ProseTypeface.readerDefault
    private var layoutChoice = ReaderLayoutChoice()
    private var companionChoices = ReaderCompanions()
    @AppStorage(ReaderCrossReferenceMarkers.key) private var showsCrossReferenceMarkers = ReaderCrossReferenceMarkers.defaultValue
    @AppStorage("reader.readAloud.rate") private var readAloudRate = 0.5
    /// The window's reader tabs kept laid out (`ReaderTabPool`). The window's
    /// reader is the current tab's.
    @StateObject private var readerPool = ReaderTabPool()
    private var workspace: ReaderWorkspace { readerPool.current }
    /// The window's own: its reader and its study pane scroll together,
    /// and another window's must not move them.
    @StateObject private var scrollLink = ReaderScrollLink()
    @AppStorage("library.readingAndStudyExpanded") private var readingAndStudyExpanded = true
    @AppStorage("library.myWorkExpanded") private var myWorkExpanded = true
    @State private var selection: LibrarySelection? = .section(.reader)
    /// The search's own query, so the reader's reference field can hand words
    /// to it. The same key the search reads, in the same scene.
    /// A passage waiting for the reader to say which Bible app to open it in,
    /// because they chose "Ask Each Time".
    @State private var externalBibleRequest: ExternalBibleRequest?
    @State private var showingImporter = false
    @State private var showingRecoveryCopies = false
    @State private var interfaceMounted = false
    @State private var showingStudyDataImporter = false
    @State private var refusedDeck: LampRefusedDeckImport?
    @State private var readerTabs = ReaderTabCollection()
    @State private var hasRestoredReaderTabs = false
    @State private var waitingTabs = WaitingReaderTabs()
    /// The window's searches, kept under the same session as its reader tabs
    /// (`SearchTabSessionStore`). Not `@SceneStorage`, which a clean quit
    /// wipes — remembering them past a relaunch is most of the point.
    @State private var searches = WindowSearches()
    /// Whether this window is picking up where the app left off, which decides
    /// whether it opens on the last tabs any window saved or on a fresh one.
    @State private var isResumingReaderSession = false
    private var readerSidebar: ReaderSidebar? {
        get { studyPane.column }
        nonmutating set { studyPane.column = newValue }
    }
    /// Whether AI features are shown (`AIFeatures`). Off, the reader's chat
    /// has no button, no shortcut and no pane, and no conversation is taken
    /// up or started; the chats on disk are kept for when it is on again.
    @AppStorage(AIFeatures.key) private var aiFeaturesEnabled = AIFeatures.defaultValue
    /// Whether this window has taken up the chats its tabs remember. Once
    /// only: they stay this window's while AI is off, and taking them again
    /// would find them held — by this window — and forget them.
    @State private var hasAdoptedRestoredChats = false
    @State private var lastReaderSidebar = ReaderSidebar.study
    /// The session this window keeps its tabs under, taken up once the library
    /// has been read. The chats are the tabs' own; see `ReaderTab.chatID`.
    ///
    /// This was `@SceneStorage`, which AppKit keeps in saved application state.
    /// That state is deleted on a clean quit unless the reader has turned off
    /// "Close windows when quitting an application", so on most Macs every
    /// launch invented an identifier, and with it an empty workspace, while the
    /// conversation from before sat in a folder nothing would ever open again.
    @State private var readerSession: UUID?
    @State private var requestedBookID: String?
    /// The item a search result asked for, handed to the section that shows
    /// it. Cleared by that view once taken, so returning later does not jump
    /// back to it.
    @State private var requestedWriting: WritingDestination?
    @State private var listedWritingOpening = ListedWritingOpening()
    /// How this window left Writing, whose views last only while it is the
    /// section shown (`LibraryPlaceStack.keeps`).
    @State private var writingPlaces = WritingPlaces()
    @State private var requestedPlanID: String?
    @State private var isMakingPlan = false
    @State private var requestedQuizModuleID: String?
    @State private var requestedBookSectionID: String?
    /// The block of that section a link named, cleared by Books once taken.
    @State private var requestedBookAnchor: String?
    @State private var isReaderSidebarMounted = false
    /// How much of the study column is on screen, in points. The single animated
    /// value behind the whole transition: it sets the reader's width, the gap, and
    /// the pane's opacity, so those three cannot disagree.
    @State private var readerSidebarRevealedWidth: Double = 0
    @State private var isReaderSidebarContentReady = false
    @State private var isReaderSidebarTransitioning = false
    @State private var planReadingMode: PlanReadingMode?
    /// Followed once the window has its first reader tab.
    @State private var pendingRoute: LibraryRoute?
    @State private var requestedArticle: DictionaryArticlePage?
    @State private var dictionaries = DictionaryBrowser()
    @State private var bookShelf = BookShelf()
    /// The order this window's commentary links arrived in.
    @State private var commentaryLinkArrivals = CommentaryLinkArrivals()
    // Keep hover mutations out of this view's observation graph. Only the small
    // readout observes the store, so moving between words cannot rebuild the
    // reader's selectable text hierarchy underneath the pointer.
    @State private var readerLexicalHoverStore = ReaderLexicalHoverStore()
    @AppStorage("studyInspector.width") private var studyInspectorWidth = StudyInspectorMetrics.defaultWidth
    /// The study tool last chosen in any tab, which a tab that has never
    /// chosen one starts on. Each tab's own is kept with the tab.
    @AppStorage("studyInspector.tab") private var lastStudyTool = "commentary"
    /// The open tab's study pane, written back to the tab as it changes.
    /// The window's study pane: the current tab's, kept with it.
    private var studyPane: StudyPaneState { readerPool.currentStudyPane }
    /// Set when moving to a tab whose column is open where this one's was
    /// shut, or the reverse: the column is that tab's, so it is simply there
    /// or not, rather than sliding in as if just asked for.
    @State private var readerSidebarSwitchesInstantly = false

    /// A new writing asked for from the menu or the palette, for Writing to
    /// take up and edit in place.
    @State private var requestedNewWriting: DevotionalEditorRequest?
    /// The sections: shown or folded, as the reader leaves them. Never kept
    /// across launches, so the window always opens with them: this state's
    /// first value wins over the column AppKit saved, which is observed, not
    /// documented, so look again after an Xcode update.
    @State private var sidebarVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        // The interface arrives at once, under the splash, and only the splash
        // fades. An animation on the switch itself also animated the
        // interface's first layout: the reader's text slid out from under the
        // sidebar and its tab in from nothing, so the tab had no title until
        // the slide was over.
        ZStack {
            if model.hasLoadedInitialContent {
                libraryInterface
                    .onAppear { interfaceMounted = true }
                    .onDisappear { interfaceMounted = false }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            RescueNoticeBanner(
                                showNote: { reference in
                                    openReferenceInCurrentTab(reference)
                                    studyPane.chooseNoteModule(LampPersonalModule.notes.id, in: model)
                                    studyPane.tool = "notes"
                                    readerSidebar = .study
                                },
                                showWriting: { id in
                                    go(to: .writing(id, module: LampExactID(LampPersonalModule.writing.id)))
                                })
                            KeptPresentationsBanner()
                        }
                    }
            } else {
                LampSplashView()
                    .transition(.opacity.animation(.easeInOut(duration: 0.28)))
                    // Above the interface while it fades, not behind it.
                    .zIndex(1)
            }
        }
        // The splash already belongs to a library window. Route commands
        // here until the split view can present them.
        .modifier(LibraryCommandReceiver(
            interfaceMounted: interfaceMounted, showingRecoveryCopies: $showingRecoveryCopies,
            pane: studyPane, readers: readerPool, scrollLink: scrollLink,
            paletteScope: $paletteScope, place: place, go: go,
            closePassageField: {
                guard workspace.isChoosingPassage else { return false }
                workspace.isChoosingPassage = false
                return true
            },
            keepWindow: keepWindow,
            showNote: { tab, note in
                if let pane = readerPool.studyPane(for: tab) { keepOpen(tab, showing: note, in: pane) }
            },
            clearHistory: { workspace.clearHistory() },
            isMakingPlan: $isMakingPlan, showingImporter: $showingImporter, showingStudyDataImporter: $showingStudyDataImporter
        ))
        // Kept outside the branch above so the library still loads while the
        // splash is what's on screen.
        .onAppear {
            model.start()
        }
        .onDisappear {
            // The window is closing: its session is free for the next one to
            // take up, which is how opening a window again returns to what it
            // was reading, and its tabs' conversations are free to be opened
            // again — in this window or another.
            if let readerSession { OpenReaderWindows.release(readerSession) }
            for chat in readerTabs.chatIDs { OpenReaderChats.release(chat) }
        }
        .onChange(of: model.hasReadLibrary, initial: true) { _, read in
            guard read else { return }
            // Before the tabs take up the chats they remember, so one that has
            // outstayed the reader's retention is let go of rather than opened.
            // Not with AI off: nothing is opened then, and turning it on
            // again sweeps what has outstayed retention in one pass.
            if aiFeaturesEnabled {
                ReaderChatHousekeeping.letGoOfOldChats(libraryRootURL: model.library.rootURL)
            }
            // Before the tabs, which are kept under the session taken up here.
            if readerSession == nil {
                let claimed = OpenReaderWindows.claim()
                readerSession = claimed.session
                isResumingReaderSession = claimed.resuming
            }
            restoreReaderTabs()
            restoreSearchTabs()
        }
        .onChange(of: model.hasLoadedInitialContent, initial: true) { _, loaded in
            guard loaded else { return }
            // The first tab opened under the splash, before the interface
            // was there to see it take its place.
            putBackWaitingTabs()
            // A writing editor waiting from the start, so the first writing
            // opened shows at once rather than after its web view loads.
            TipTapEditorPool.shared.prewarm(libraryRootURL: model.library.rootURL, compact: false)
            #if DEBUG || LAMP_MEASURE
            LampMeasure.libraryLoaded(
                model: model, openWindow: openWindow,
                select: select, requestWriting: { requestedWriting = WritingDestination(id: LampExactID($0)) }, plan: $planReadingMode
            )
            #endif
        }
        .onChange(of: model.isRefreshing) { _, refreshing in
            if !refreshing { restoreReaderTabs() }
        }
        .onChange(of: readerTabs) { _, tabs in
            guard hasRestoredReaderTabs, let readerSession else { return }
            ReaderTabSessionStore.save(tabs, session: readerSession, defaults: ReaderTabSessionStore.store)
            putBackWaitingTabs()
        }
        .onChange(of: searches.tabs) { _, tabs in
            guard searches.areRestored, let readerSession else { return }
            SearchTabSessionStore.save(tabs, session: readerSession)
        }
        .onChange(of: readerSidebar) { _, _ in ensureSelectedTabHasChat() }
        // Apply the AI setting on first appearance and whenever it changes.
        // With AI off, return from Chats to Reader and uncover the study pane.
        // With AI on, let restored tabs take up their chats.
        .onChange(of: aiFeaturesEnabled, initial: true) { _, enabled in
            selection = selection?.gated(aiEnabled: enabled)
            studyPane.applyAISetting(enabled: enabled)
            if enabled {
                guard hasRestoredReaderTabs else { return }
                // Swept only before this window first takes up its chats, as
                // at launch: once taken, they are this window's to keep.
                if !hasAdoptedRestoredChats {
                    ReaderChatHousekeeping.letGoOfOldChats(libraryRootURL: model.library.rootURL)
                }
                adoptRestoredChats()
                ensureSelectedTabHasChat()
            }
        }
        .environmentObject(workspace)
        .environmentObject(scrollLink)
        // Sync's own schedule, which watches sync for this window: this view
        // shows nothing of it (`LibrarySyncSchedule`).
        .modifier(LibrarySyncSchedule())
        // The library chooses a translation when it has read itself and this
        // window has nowhere of its own — the first translation installed
        // into an empty library. A window already reading something ignores
        // it.
        .onChange(of: model.selectedTranslationID) { _, _ in
            workspace.adoptIfUnplaced()
        }
        // A kept tab out of sight may be reading a translation just removed:
        // let them go, and each opens afresh when chosen. One holding unsaved
        // notes stays, and is read again when chosen (`showReaderTab`).
        .onChange(of: model.translations.map(\.id)) { before, now in
            readerPool.releaseHidden()
            workspace.translationsChanged()
            waitingTabs.translationsChanged(from: before, to: now)
            putBackWaitingTabs()
        }
        .onChange(of: controlActiveState) { _, state in
            // The reader last used is the one other windows mean by "the
            // current verse". Set as this window comes forward rather than as
            // another goes back, so closing one does not leave the library
            // pointing at a window that has gone.
            guard state == .key, hasRestoredReaderTabs else { return }
            workspace.becomeActive(in: model)
        }
    }

    private var libraryInterface: some View {
        NavigationSplitView(columnVisibility: $sidebarVisibility) {
            LibrarySidebar(
                selection: $selection, aiEnabled: aiFeaturesEnabled,
                readingAndStudyExpanded: $readingAndStudyExpanded, myWorkExpanded: $myWorkExpanded
            )
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .newReadingPlanSheet(isPresented: $isMakingPlan)
        .sheet(isPresented: $showingRecoveryCopies) {
            WorkspaceRecoverySheet(source: .library(
                root: model.writingRecoveryRoot,
                existingWritingIDs: model.devotionals.filter(\.isEditable).map(\.id)
            ), queue: model.writingRecoveries)
        }
        // ⌘T opens a tab in the pane being used, which is what it means
        // everywhere else on this Mac. The reader's asks which passage first;
        // a search tab has nothing to choose, so it opens and waits for
        // words. In any other section there is no rank of tabs to add to, so
        // the command is offered where it does something.
        .modifier(OffersMenuAction(key: \.newTabAction, isOffered: newTabAction != nil) { newTabAction?() })
        .modifier(OffersMenuAction(key: \.newWritingAction, ofScene: true) { startNewWriting() })
        // A modifier of its own: this body is at the type-checker's limit.
        .modifier(AgentTurnRouteReceiver(showReaderChat: showReaderChat))
        .onReceive(OpenReaderChats.deleted) { OpenReaderChats.close($0, in: &readerTabs, of: readerPool) }
        .overlay(alignment: .top) {
            if let scope = paletteScope {
                ZStack(alignment: .top) {
                    // A click outside closes it, as with a menu.
                    Color.lampPanelScrim
                        .ignoresSafeArea()
                        .onTapGesture { paletteScope = nil }
                    // It names writings, read in a view of its own, so a save
                    // draws this and not the root (`LibraryWritings`).
                    OwnObservationScope {
                        CommandPaletteView(
                            scope: scope, typedItems: paletteTypedItems,
                            namedItems: paletteNamedItems(decks: paletteDecks),
                            writingsState: model.writings.readState,
                            recentItems: scope == .everything ? paletteRecentItems() : [],
                            searchLibrary: { await paletteLibraryResults($0, level: $1) },
                            close: { paletteScope = nil }
                        )
                    }
                    .padding(.top, 72)
                }
                .transition(.opacity)
            }
        }
        .task(id: paletteScope) {
            guard paletteScope == .everything else { return }
            let root = model.library.rootURL
            paletteDecks = await Task.detached(priority: .userInitiated) {
                ((try? LampPresentationDeckStore(rootURL: root).decks()) ?? [])
                    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            }.value
        }
        .environment(\.readerReferenceActions, windowReferenceActions)
        .onOpenURL { handleOpenURL($0) }
        .onChange(of: model.hasReadLibrary && hasRestoredReaderTabs) { _, ready in
            if ready, let pendingRoute { go(to: pendingRoute) }
        }
        .confirmationDialog(
            "Open this passage in which Bible?",
            isPresented: Binding(
                get: { externalBibleRequest != nil },
                set: { if !$0 { externalBibleRequest = nil } }
            ),
            presenting: externalBibleRequest
        ) { request in
            ForEach(ExternalBibleApplication.openableOnThisMac) { application in
                Button(application.rawValue) {
                    if let destination = application.url(
                        startReference: request.startReference,
                        endReference: request.endReference
                    ) {
                        NSWorkspace.shared.open(destination)
                    }
                    externalBibleRequest = nil
                }
            }
            Button("Open in Lamp Bible") {
                workspace.openReference(request.startReference, translationID: nil)
                select(.reader)
                externalBibleRequest = nil
            }
            Button("Cancel", role: .cancel) { externalBibleRequest = nil }
        } message: { _ in
            Text("Choose a default in Settings to stop being asked.")
        }
        .onChange(of: workspace.requestedSearchTab) { _, tab in
            guard let tab else { return }
            showSearch(tab)
            workspace.requestedSearchTab = nil
        }
        .onChange(of: selection) { _, selected in
            revealGroup(for: selected)
            cancelArticleNavigation()
            listedWritingOpening.forget()
        }
        .onChange(of: workspace.currentLocation) { _, location in
            if hasRestoredReaderTabs, let location {
                readerTabs.updateSelected(location: location)
            }
            updateActivePlanReading(for: location)
        }
        .onChange(of: readerSidebar) { _, sidebar in
            if let sidebar { lastReaderSidebar = sidebar }
            recordTabSidebar()
        }
        .onChange(of: studyPane.study) { previous, study in
            if previous.tool != study.tool { lastStudyTool = study.tool.rawValue }
            recordTabSidebar()
        }
        .onChange(of: studyPane.dictionaryLookup) { _, _ in
            recordTabSidebar()
        }
        .onChange(of: studyPane.analysisKeys) { _, _ in
            recordTabSidebar()
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                model.install(urls)
            }
        }
        .fileImporter(
            isPresented: $showingStudyDataImporter,
            allowedContentTypes: [.json, .data],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                model.importPersonalStudyData(urls)
            }
        }
        .alert(
            "Lamp Bible",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "An unexpected error occurred.")
        }
        .modifier(OffersImportAsACopy(refused: $refusedDeck) { openDeck($0, isCopy: true) })
        .alert(
            "Study Data Imported",
            isPresented: Binding(
                get: { model.studyImportMessage != nil },
                set: { if !$0 { model.studyImportMessage = nil } }
            )
        ) {
            Button("OK") { model.studyImportMessage = nil }
        } message: {
            Text(model.studyImportMessage ?? "The study data was imported.")
        }
        .overlay(alignment: .bottomTrailing) {
            if model.isImporting || model.isImportingStudyData || model.isRefreshing {
                ProgressView(progressDescription)
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .padding()
            }
        }
    }

    private var progressDescription: String {
        if model.isImporting { return "Installing Module…" }
        if model.isImportingStudyData { return "Importing Study Data…" }
        return "Refreshing Library…"
    }

    private var shownSection: LibrarySection? {
        guard case .section(let section) = selection else { return nil }
        return section
    }

    /// The place this window shows.
    private var place: LampLibraryPlace? { shownSection?.place }

    private func select(_ section: LibrarySection) {
        // Its field hangs from the reader's toolbar, and would open again there.
        if section != .reader, workspace.isChoosingPassage { workspace.isChoosingPassage = false }
        selection = LibrarySelection.section(section).gated(aiEnabled: aiFeaturesEnabled)
        // Re-selecting a section after folding its group doesn't trigger onChange.
        revealGroup(for: selection)
    }

    private func revealGroup(for selected: LibrarySelection?) {
        let expanded = LibrarySelection.expansion(
            for: selected, readingAndStudy: readingAndStudyExpanded, myWork: myWorkExpanded
        )
        if expanded.readingAndStudy != readingAndStudyExpanded { readingAndStudyExpanded = expanded.readingAndStudy }
        if expanded.myWork != myWorkExpanded { myWorkExpanded = expanded.myWork }
    }

    private func isReaderSelection(_ selection: LibrarySelection?) -> Bool {
        switch selection {
        case .section(.reader):
            true
        default:
            false
        }
    }

    /// Brings a deck in from a file and opens it.
    private func openDeck(_ deck: LampPresentationDeck, isCopy: Bool = false) {
        do {
            let store = LampPresentationDeckStore(rootURL: model.library.rootURL)
            model.errorMessage = try LampSlideStudioSaving.bringIn(deck, to: store) ?? model.errorMessage
            SlideStudioInbox.shared.deckFilesChanged()
            openWindow(id: "slide-studio", value: SlideStudioRequest(deckID: deck.id))
        } catch {
            refusedDeck = isCopy ? nil : LampRefusedDeckImport(deck, error)
            if refusedDeck == nil { model.errorMessage = error.localizedDescription }
        }
    }

    private func handleOpenURL(_ url: URL) {
        if url.pathExtension.lowercased() == "lampdeck" {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                openDeck(try LampPresentationDeckStore.decode(Data(contentsOf: url)))
            } catch {
                model.errorMessage = error.localizedDescription
            }
            return
        }
        // Links the palette makes: a writing, a plan, a quiz, a deck, an
        // analysis. Core reads a writing link too, which an import writes
        // between writings; it is the same link and lands here first.
        if let route = LibraryRoute(macLink: url) {
            go(to: route)
            return
        }
        guard let deepLink = LampDeepLink(url: url) else { return }
        cancelArticleNavigation()
        switch deepLink {
        case .reader(let reference, let translationID):
            workspace.openReference(reference, translationID: translationID)
            select(.reader)
        case .reading(let reference, let endReference, let openExternal):
            let chosenApp = UserDefaults.standard.string(forKey: "plans.externalBibleApp")
                .flatMap(ExternalBibleApplication.init(rawValue:))
                .flatMap { ExternalBibleApplication.openableOnThisMac.contains($0) ? $0 : nil }
            if openExternal, chosenApp == nil {
                // "Ask Each Time" is the empty default, so there is no app to
                // resolve. This used to fall through and open Lamp's own
                // reader, which is the one thing the link was asking not to do.
                externalBibleRequest = ExternalBibleRequest(
                    startReference: reference, endReference: endReference
                )
            } else if openExternal,
               let application = chosenApp,
               let destination = application.url(
                   startReference: reference, endReference: endReference
               ) {
                NSWorkspace.shared.open(destination)
            } else {
                workspace.openReference(reference, translationID: nil)
                select(.reader)
            }
        case .dictionaryArticle(let link):
            go(to: .dictionaryArticle(link))
        case .strongs(let key):
            go(to: .dictionary(key, word: nil))
        case .book(let moduleID, let sectionID, let anchor):
            // Through go(to:), which asks afresh, so a link to the book last
            // asked for still opens it after going back to the shelf. A link
            // naming no book is a link to the shelf.
            if let moduleID {
                go(to: .book(moduleID: moduleID, sectionID: sectionID, anchor: anchor))
            } else {
                select(.books)
            }
        case .commentary(let link):
            go(to: .commentary(.link(link)))
        case .writing(let id):
            // A link from one imported writing to another.
            go(to: .writing(id, module: nil))
        case .section(let section):
            select(LibrarySection(link: section))
        case .moduleFile(let url):
            // A shared writing is shown once it is in, not Modules.
            let isWriting = LampWritingShareFile.isOne(url)
            model.install([url]) { go(to: .writing($0, module: nil)) }
            if !isWriting { select(.modules) }
        case .dataFile(let url):
            model.openDataFile(url)
        }
    }

    /// Shows a search asked for from somewhere else — the reader's ⌘L, a
    /// word looked up, a Strong's key followed, the palette's Search route.
    /// Which tab it lands in is `SearchTabCollection.show`.
    ///
    /// These used to be written to `@SceneStorage("search.query")` and its
    /// key, which the pane read. The pane reads its tabs now, so those
    /// writes went nowhere and every search asked for from the reader was
    /// silently dropped — found by a Codex review of the tabs, 2026-11-11.
    private func showSearch(_ tab: SearchTab) {
        searches.show(tab)
        select(.search)
    }

    /// Words, not a key: a key left from an analysis would keep the analysis
    /// on screen in place of the search.
    ///
    /// Called outright, not watched for as a value of the workspace's:
    /// SwiftUI drops a change that comes in the same frame as the last.
    private func showSearch(for words: String) {
        showSearch(SearchTab(query: words))
    }

    /// Scripture is named here rather than left to the pane. The pane moves
    /// the search to scripture when a key is typed into it, but a key
    /// arriving with the tab is not typed into anything, and the analysis
    /// only shows on scripture.
    private func showAnalysis(of key: String) {
        showSearch(SearchTab(query: key, kind: .translation, strongsKey: key))
    }

    /// What ⌘T does here, or nil where it does nothing.
    private var newTabAction: (() -> Void)? {
        switch selection {
        case .section(.search):
            return { searches.tabs.open() }
        case .section(.reader), .none:
            return { presentNewReaderTabChooser() }
        default:
            // A tab bar the section does not have: Books, Decks, Settings and
            // the rest. Returning nil greys the menu item rather than opening
            // a reader tab behind the pane being looked at.
            return nil
        }
    }

    /// The window's searches, once it holds a session. The reader's own
    /// restore waits for the library to have been read, because a tab names
    /// a place in a translation that has to still exist; a search names
    /// nothing that needs checking, so this only needs the session.
    private func restoreSearchTabs() {
        guard !searches.areRestored, let readerSession else { return }
        searches.restore(SearchTabSessionStore.load(
            session: readerSession,
            resumingLastSession: isResumingReaderSession
        ))
    }

    /// Opens this window's tabs, and its reader at the tab chosen in them,
    /// once the library has been read: which translations remain, for the
    /// tabs, and which note and highlight modules the chapter is read with.
    private func restoreReaderTabs() {
        guard !hasRestoredReaderTabs, let readerSession,
              model.hasReadLibrary, !model.isRefreshing else { return }
        // A failed library load must not replace saved tabs with an empty session.
        guard model.errorMessage == nil || !model.modules.isEmpty else { return }
        readerTabs = ReaderTabSessionStore.load(
            session: readerSession,
            resumingLastSession: isResumingReaderSession,
            defaults: ReaderTabSessionStore.store,
            translationIDs: Set(model.translations.map(\.id)),
            fallbackLocation: model.readerLocation
        )
        hasRestoredReaderTabs = true
        adoptRestoredChats()
        adoptTabSidebar()
        ensureSelectedTabHasChat()
        // A place asked for while no reader was open goes in the chosen tab,
        // at its verse: ⌥↩ on John 3:16 in the palette opens a new window
        // there, not at the top of John 3.
        let pending = model.takePendingReaderLocation()
        // The workspace the window started with is the open tab's.
        readerPool.claimFirst(for: readerTabs.selectedID, plan: $planReadingMode)
        // The open tab as it was left: where it was scrolled, and its
        // selected verse. A place asked for instead goes to its verse.
        if pending == nil {
            workspace.scrollMemory.prepare(tab: readerTabs.selectedID)
        } else {
            workspace.scrollMemory.track(tab: readerTabs.selectedID)
        }
        studyPane.scrollMemory.prepare(tab: readerTabs.selectedID)
        // The library's reader before it starts, so what it reads is
        // mirrored: if this window is in front, or no reader is yet. A window
        // behind finishing its restore last must not take the library from
        // the one being used.
        if model.activeReader == nil || controlActiveState == .key {
            model.activeReader = workspace
        }
        if pending == nil, readerTabs.selectedTab?.isBlank == true {
            // A new tab left empty reopens empty.
            workspace.startBlank(model: model)
            return
        }
        workspace.start(model: model, at: pending ?? readerTabs.selectedTab?.location)
        if let verse = (pending ?? readerTabs.selectedTab?.location)?.verseReference {
            workspace.focusVerse(verse)
        }
    }

    /// A new tab at once, empty, as Safari's and Finder's open before
    /// anything is chosen: its page is the passage chooser
    /// (`NewReaderTabPage`) until a passage is chosen in it. A copy of the
    /// chapter being read, with the picker over it, read as a duplicated
    /// tab; and a popover hanging from the new-tab button sat at the
    /// window's edge, where macOS pushed its arrow into its corner.
    private func presentNewReaderTabChooser() {
        _ = addBlankReaderTab()
        select(.reader)
    }

    private func addBlankReaderTab() -> ReaderWorkspace {
        readerTabs.updateSelected(location: workspace.currentLocation)
        workspace.scrollMemory.save(tab: readerTabs.selectedID)
        studyPane.scrollMemory.save(tab: readerTabs.selectedID)
        recordTabSidebar()
        let added = readerTabs.addBlank()
        showReaderTab(added, at: nil)
        return workspace
    }

    /// A blank tab has no location. Its copy still needs a reader of its own.
    static func duplicateTab(
        _ id: UUID, in tabs: inout ReaderTabCollection, reader: ReaderScrollMemory, study: ReaderScrollMemory
    ) -> ReaderTab? {
        let previous = tabs.selectedID
        tabs.duplicate(id)
        guard tabs.selectedID != previous else { return nil }
        reader.copyOffsets(from: id, to: tabs.selectedID)
        study.copyOffsets(from: id, to: tabs.selectedID)
        return tabs.selectedTab
    }

    /// Copies the tab that was asked for, which is not always the open one.
    ///
    /// The open tab's place lives in the workspace until it is written back,
    /// so it is written back first; otherwise duplicating the tab you are
    /// reading copies where it was when you left it rather than where you
    /// are.
    private func duplicateReaderTab(_ id: UUID) {
        guard planReadingMode == nil else { return }
        readerTabs.updateSelected(location: workspace.currentLocation)
        workspace.scrollMemory.save(tab: readerTabs.selectedID)
        studyPane.scrollMemory.save(tab: readerTabs.selectedID)
        recordTabSidebar()
        guard let copy = Self.duplicateTab(
            id, in: &readerTabs, reader: workspace.scrollMemory, study: studyPane.scrollMemory
        ) else { return }
        showReaderTab(copy.id, at: copy.location)
        select(.reader)
    }

    private func renameReaderTab(_ id: UUID, to name: String?) {
        readerTabs.rename(id, to: name)
    }

    private func openReaderTab(at location: ReaderLocation) {
        readerTabs.updateSelected(location: workspace.currentLocation)
        workspace.scrollMemory.save(tab: readerTabs.selectedID)
        studyPane.scrollMemory.save(tab: readerTabs.selectedID)
        recordTabSidebar()
        let added = readerTabs.add(location: location)
        showReaderTab(added, at: location)
        select(.reader)
    }

    /// Puts a tab on screen. A kept tab is shown as it was left, at once; any
    /// other gets a workspace of its own, opened at the tab's place and put
    /// back where it was scrolled. Either way the library's reader is it.
    private func showReaderTab(_ id: UUID, at location: ReaderLocation?) {
        // What a tab going out of sight should stop, done here: its reader is
        // kept as it is, not told, so as not to redraw it on the way out.
        let leaving = workspace
        // Only a change is published, here as everywhere a switch writes:
        // a set of the same value still lays out every view that watches.
        leaving.readAloud.stop()
        if leaving.isChoosingPassage { leaving.isChoosingPassage = false }
        if readerLexicalHoverStore.details != nil { readerLexicalHoverStore.details = nil }
        let wasOpen = studyPane.isOpen
        let (shown, isNew) = readerPool.show(id)
        // The window's shared stores, for the tab now on screen.
        scrollLink.switchReader(from: leaving, to: shown)
        readerLexicalHoverStore.configure(isDetailsEnabled: StrongsKey.hasAnnotations(
            (shown.chapter?.verses ?? []).lazy.flatMap { $0.annotations }.map(\.strongs)
        ))
        // The tab's column, open or shut, on its pane. Its pane's state is
        // its own and kept with it; a tab new to the pool takes it up from
        // what the tab saved.
        adoptTabSidebar(adoptingPane: isNew, wasOpen: wasOpen)
        // The library's reader before it reads, since only that one is
        // mirrored: if this window's reader was it, or the window is in
        // front, or no reader is yet — not a window behind.
        if model.activeReader == nil || model.activeReader === leaving || controlActiveState == .key {
            model.activeReader = shown
        }
        if isNew, readerTabs.tabs.first(where: { $0.id == id })?.isBlank == true {
            // Nothing to put back: a new tab has not been read or scrolled.
            shown.scrollMemory.track(tab: id)
            studyPane.scrollMemory.track(tab: id)
            shown.startBlank(model: model)
        } else if isNew {
            shown.scrollMemory.prepare(tab: id)
            studyPane.scrollMemory.prepare(tab: id)
            shown.start(model: model, at: location)
            if let verse = location?.verseReference { shown.focusVerse(verse) }
        } else {
            // Kept out of sight, it may have missed a highlight or a note:
            // read again quietly, and tell the library where the window is.
            shown.refreshQuietly()
        }
        // Two consecutive Chat tabs have the same sidebar value, even
        // when the second is a duplicate with no conversation of its own.
        ensureSelectedTabHasChat()
    }

    private func selectReaderTab(_ id: UUID) {
        guard id != readerTabs.selectedID else { return }
        readerTabs.updateSelected(location: workspace.currentLocation)
        workspace.scrollMemory.save(tab: readerTabs.selectedID)
        studyPane.scrollMemory.save(tab: readerTabs.selectedID)
        recordTabSidebar()
        let location = readerTabs.select(id)
        showReaderTab(id, at: location)
        select(.reader)
    }

    /// Closes a tab once its notes are saved. One with a note that can't be
    /// stays, and shows the note.
    private func closeReaderTabSavingNotes(_ id: UUID) {
        readerPool.closeKeepingNotes(id, model: model) { closeReaderTab(id) } keep: { pane, note in
            keepOpen(id, showing: note, in: pane)
            CommandPaletteWindows.registry.beep()
        }
    }

    private func closeReaderTab(_ id: UUID) {
        guard readerTabs.tabs.count > 1 else { return }
        let wasSelected = readerTabs.selectedID == id
        let chat = readerTabs.tabs.first { $0.id == id }?.chatID
        if wasSelected { readerTabs.updateSelected(location: workspace.currentLocation) }
        let destination = studyPane.closeTab(id, in: &readerTabs)
        readerPool.workspace(for: id)?.scrollMemory.forget(tab: id)
        readerPool.studyPane(for: id)?.scrollMemory.forget(tab: id)
        if let chat { letGoOfChat(chat) }
        if wasSelected {
            showReaderTab(readerTabs.selectedID, at: destination)
        }
        readerPool.close(id)
    }

    /// Closes the tab just `chosen`, or the open one, where there are others.
    private func closeReaderTabInFront(_ chosen: UUID?) -> Bool {
        // Its bar is there for a turn after another place is chosen.
        guard isReaderSelection(selection), planReadingMode == nil, readerTabs.tabs.count > 1 else { return false }
        closeReaderTabSavingNotes(chosen ?? readerTabs.selectedID)
        return true
    }

    /// Whether `window` stays open for now. It closes by itself once its notes
    /// are saved, unless one can't be.
    private func keepWindow(_ window: NSWindow) -> Bool {
        !readerPool.canCloseWindow(model: model) {
            CommandPaletteWindows.LibraryWindowClosing.close(window)
        } keep: { tab, pane, note in
            // Close All closes minimised windows too.
            if window.isMiniaturized { window.deminiaturize(nil) }
            keepOpen(tab, showing: note, in: pane)
            CommandPaletteWindows.registry.beep()
        }
    }

    private func keepOpen(_ tab: UUID, showing note: NoteDraftKey, in pane: StudyPaneState) {
        if tab != readerTabs.selectedID {
            planReadingMode = nil
            selectReaderTab(tab)
        }
        select(.reader)
        pane.bringIntoView(note)
    }

    /// Frees a closed tab's conversation, and takes the workspace with it
    /// where nothing was ever said in it.
    ///
    /// The transcript is what a conversation is, so one that was spoken in
    /// stays in the library for the list to offer. One that was not is a
    /// folder a pane was opened over, and is no more than that.
    private func letGoOfChat(_ chat: UUID, cleanEmpty: Bool = true) {
        OpenReaderChats.release(chat)
        let workspace = ReaderChatWorkspaceStore.workspaceURL(
            libraryRootURL: model.library.rootURL, chatID: chat
        )
        // And the chat itself, whichever provider it is on, which is kept for
        // the life of the app otherwise. Held off while a reply is arriving or
        // a pane shows it, and let go once neither is so. Only here, where the
        // tab is going: a kept reader let go (`ReaderTabPool`) keeps its chat.
        for provider in AIProviderCLI.allCases {
            KeptAgentChats.release(provider: provider, workspace: workspace)
        }
        // A Library selection leaves empty workspace cleanup to the launch
        // scrub, keeping transcript reads out of the click.
        guard cleanEmpty, ReaderChatWorkspaceStore.lastSpoken(in: workspace) == nil else { return }
        try? FileManager.default.removeItem(at: workspace)
    }

    /// Gives the open tab a conversation where its pane is on chat and it has
    /// none, which is how a chat is taken up: on opening the pane, never on
    /// making a tab, so a tab nobody chats in leaves nothing behind.
    private func ensureSelectedTabHasChat() {
        guard hasRestoredReaderTabs else { return }
        studyPane.ensureSelectedTabHasChat(in: &readerTabs, aiEnabled: aiFeaturesEnabled) {
            OpenReaderChats.start(libraryRootURL: model.library.rootURL)
        }
    }

    /// Puts the open tab on another conversation, chosen from the list.
    ///
    /// The one it leaves is let go of, so another tab can take it up, and goes
    /// from the library where nothing was ever said in it. Nil starts a new
    /// conversation, which is the list's "New Chat".
    private func resumeChat(_ chat: UUID?) {
        let root = model.library.rootURL
        OpenReaderChats.resume(chat, in: &readerTabs, root: root) { letGoOfChat($0) }
    }

    private func openListedWriting(_ chat: ListedWritingChat, isWanted: () -> Bool) async -> Bool {
        await listedWritingOpening.open(
            chat, in: model,
            isWanted: { aiFeaturesEnabled && selection == .section(.chats) && isWanted() }, show: openWriting
        )
    }

    private func openListedChat(_ chat: UUID, reading: LampAgentRemoteReading?) {
        listedWritingOpening.forget()
        guard aiFeaturesEnabled, hasRestoredReaderTabs, !OpenReaderChats.deleting.contains(chat) else { return }
        if OpenReaderChats.inUse.contains(chat) {
            // Bring the owning tab forward, even if it's in another window.
            NotificationCenter.default.post(
                name: .lampShowAgentTurn, object: AgentTurnRoute.readerChat(chat),
                userInfo: reading.map { ["reading": $0] }
            )
            return
        }
        openChatInSelectedTab(chat, reading: reading)
    }

    /// Brings forward the tab holding `chat`, with its chat shown, for a
    /// clicked turn notification (`AgentTurnRouteReceiver`). False where no
    /// tab in this window holds it.
    private func showReaderChat(_ chat: UUID, reading: LampAgentRemoteReading?) -> Bool {
        guard aiFeaturesEnabled,
              let tab = readerTabs.tabs.first(where: { $0.chatID == chat }) else { return false }
        selectReaderTab(tab.id)
        openChatInSelectedTab(chat, reading: reading)
        return true
    }

    private func openChatInSelectedTab(_ chat: UUID, reading: LampAgentRemoteReading?) {
        OpenReaderChats.open(
            chat, reading: reading, tabs: &readerTabs, reader: workspace, pane: studyPane, model: model,
            leave: { letGoOfChat($0, cleanEmpty: false) }, select: select
        )
    }

    /// Takes up the conversations the restored tabs remember, and forgets the
    /// ones this window cannot have.
    ///
    /// A chat another window holds is one of them: the last window's tabs are
    /// a fallback for a window resuming, so two windows can arrive holding the
    /// same identifiers, and sharing one transcript between two panes is worse
    /// than opening a new one. A chat a scrub has taken is the other.
    private func adoptRestoredChats() {
        // With AI off the tabs keep the chats they remember, untaken, so they
        // are theirs again when it is turned on.
        guard aiFeaturesEnabled, !hasAdoptedRestoredChats else { return }
        hasAdoptedRestoredChats = true
        let root = model.library.rootURL
        Self.takeUpChats(of: readerTabs.tabs.map(\.id), in: &readerTabs) {
            OpenReaderChats.take($0, libraryRootURL: root)
        }
    }

    /// Each tab of `ids` keeps its chat only where `take` could have it. Tab
    /// by tab: one put back may remember a chat another tab has since opened,
    /// and that one keeps it.
    static func takeUpChats(of ids: [UUID], in tabs: inout ReaderTabCollection, take: (UUID) -> Bool) {
        let selected = tabs.selectedID
        for tab in tabs.tabs where ids.contains(tab.id) {
            guard let chat = tab.chatID, !take(chat) else { continue }
            tabs.select(tab.id)
            tabs.updateSelected(chatID: nil)
        }
        tabs.select(selected)
    }

    private func putBackWaitingTabs() {
        // A window yet to open its tabs puts them back as it does.
        guard waitingTabs.areDue, hasRestoredReaderTabs else { return }
        var tabs = readerTabs
        tabs.updateSelected(location: workspace.currentLocation)
        let returned = waitingTabs.putBack(in: &tabs, holding: model.translations.map(\.id))
        guard !returned.isEmpty else { return }
        // Otherwise they are taken up with the rest, once AI is on.
        if hasAdoptedRestoredChats {
            let root = model.library.rootURL
            Self.takeUpChats(of: returned, in: &tabs) { OpenReaderChats.take($0, libraryRootURL: root) }
        }
        readerTabs = tabs
    }

    /// Each kept tab owns its study view and the conversation that covers it.
    private func tabSidebarContent(for id: UUID) -> AnyView {
        guard let reader = readerPool.workspace(for: id),
              let pane = readerPool.studyPane(for: id) else { return AnyView(EmptyView()) }
        let chatID = aiFeaturesEnabled ? readerTabs.tabs.first(where: { $0.id == id })?.chatID : nil
        let showsChat = pane.showsChat(chatID: chatID, fallback: lastReaderSidebar)
        return AnyView(ReaderSidebarContent(showsChat: showsChat) {
            StudyInspectorView(
                isPresented: pane.column == .study,
                recordTypedQuery: recordTabSidebar,
                readerTranslationID: reader.selectedTranslationID,
                choosePin: { select(.dictionaries) }
            )
            .environmentObject(model)
            .environmentObject(scrollLink)
            // The tab's, over the window's: its chapter and verse are what
            // the pane shows, on screen or kept out of sight.
            .environmentObject(reader)
            .environment(pane)
            // A passage outside the plan reading leaves plan mode first.
            .environment(\.readerReferenceActions, windowReferenceActions.leavingPlan(
                { planReadingMode }, leavePlan: { planReadingMode = nil }
            ))
        } chat: {
            if let chatID {
                ReaderChatSidebarView(
                    chatID: chatID,
                    isHidden: !showsChat,
                    resume: resumeChat,
                    backTo: pane.study.showing,
                    close: pane.closeChat,
                    reader: reader
                )
            }
        })
    }

    /// Writes the column as it stands into the open tab.
    private func recordTabSidebar() {
        guard hasRestoredReaderTabs else { return }
        studyPane.record(in: &readerTabs)
    }

    /// Shows the open tab's column: open or shut, on its pane and its tool.
    private func adoptTabSidebar(adoptingPane: Bool = true, wasOpen: Bool = false) {
        let sidebar = readerTabs.selectedTab?.sidebar ?? ReaderTabSidebar()
        studyPane.adoptTabSidebar(
            sidebar, adoptingPane: adoptingPane, defaultTool: lastStudyTool, aiEnabled: aiFeaturesEnabled
        )
        if studyPane.isOpen != wasOpen {
            readerSidebarSwitchesInstantly = true
        }
    }

    private func openReferenceInCurrentTab(_ reference: Int) {
        workspace.openReference(reference)
        select(.reader)
    }

    private func openReferenceInNewTab(_ reference: Int) {
        guard let location = workspace.readerLocation(for: reference, in: model) else { return }
        openReaderTab(at: location)
    }

    private func openPlanReading(_ mode: PlanReadingMode) {
        guard let reading = mode.activeReading else { return }
        planReadingMode = mode
        workspace.openPlanReading(reading)
        select(.reader)
    }

    private func openAllPlanReadings(_ mode: PlanReadingMode) {
        readerTabs.updateSelected(location: workspace.currentLocation)
        recordTabSidebar()
        var lastLocation: ReaderLocation?
        var lastReadingID = mode.activeReadingID
        for reading in mode.readings {
            guard let location = workspace.readerLocation(for: reading.startReference, in: model) else { continue }
            readerTabs.add(location: location)
            lastLocation = location
            lastReadingID = reading.id
        }
        guard let lastLocation else { return }
        var activatedMode = mode
        activatedMode.activeReadingID = lastReadingID
        planReadingMode = activatedMode
        showReaderTab(readerTabs.selectedID, at: lastLocation)
        select(.reader)
    }

    private func updateActivePlanReading(for location: ReaderLocation?) {
        guard var mode = planReadingMode, let reference = location?.startReference else { return }
        guard let reading = mode.reading(containing: reference), reading.id != mode.activeReadingID else { return }
        mode.activeReadingID = reading.id
        planReadingMode = mode
    }

    /// The reader is built once and kept, out of sight, while another section
    /// is shown: coming back is then showing it, not typesetting the passage
    /// and laying it out again. `TranslationReaderView.readerDidLeave()` and
    /// `readerDidReturn()` hold what being rebuilt used to do for it.
    private var detail: some View {
        let showsReader = isReaderSelection(selection)
        return LibraryPlaceStack(shown: shownSection, aiEnabled: aiFeaturesEnabled) { isShown, showsChrome in
            readerDetail(isShown: isShown, showsChrome: showsChrome)
                .environment(studyPane)
        } place: { section in
            sectionDetail(section)
        }
        // Here, not in the reader, which takes no updates out of sight and
        // so couldn't say that it no longer steps.
        .modifier(TakesSteps(
            steps: showsReader ? workspace.steps(in: planReadingMode) : nil,
            stepBook: stepReaderBook, exitPlan: { planReadingMode = nil }, step: stepReader
        ))
        .modifier(SaysReadingHistory(
            ends: .init(previous: workspace.canGoBackInHistory, next: workspace.canGoForwardInHistory),
            passages: workspace.recentLocations, model: model
        ))
        .modifier(SaysStudy(verse: workspace.verseForNote, pane: studyPane, model: model))
        .modifier(OffersText(settings: showsReader ? readerText : nil))
        .modifier(SaysPlanReading(mode: planReadingMode))
        .modifier(SaysTranslations(
            current: workspace.selectedTranslationID, canReadAloud: canReadAloud, companions: companionOffer, model: model
        ))
        // The separators inside the content run from here to the bottom of the
        // window and, with nothing across the top, stopped in mid-air under
        // the toolbar. This closes them off, in the same colour they are.
        //
        // On the content, not on the whole split view: across the sidebar too
        // it cut that column in half, and the sidebar reads as one continuous
        // column from the toolbar to Import or Create.
        .overlay(alignment: .top) { Divider() }
        .asksItsWindowForTheSameHeight()
    }


    // MARK: Reader toolbar

    /// The passage picker's flag, the current tab's.
    private var readerLocationPickerBinding: Binding<Bool> {
        Binding(get: { workspace.isChoosingPassage }, set: { workspace.isChoosingPassage = $0 })
    }

    private func stepReader(forward: Bool) {
        workspace.step(forward: forward, in: $planReadingMode)
    }

    private func stepReaderBook(forward: Bool) {
        workspace.stepBook(forward: forward, in: planReadingMode)
    }

    /// The toolbar's button for a row of Go: its name, whether it is on, and
    /// the key its tooltip gives are the row's.
    private func goButton(_ row: LampMenuItem, systemImage: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: systemImage) }
            .disabled(!row.isEnabled)
            .help(row.tooltip)
            .accessibilityLabel(row.title)
    }

    private func readerStepButton(forward: Bool) -> some View {
        let steps = workspace.steps(in: planReadingMode)
        return goButton(
            LampMenuBar.stepPair(steps.kind, steps.ends)[forward ? 1 : 0],
            systemImage: forward ? "chevron.right" : "chevron.left"
        ) { stepReader(forward: forward) }
    }

    private func bookStepButton(forward: Bool) -> some View {
        goButton(
            LampMenuBar.bibleBookPair(workspace.steps(in: planReadingMode).bibleBooks)[forward ? 1 : 0],
            systemImage: forward ? "chevron.right.2" : "chevron.left.2"
        ) { stepReaderBook(forward: forward) }
    }

    /// Back or Forward as Go's row has it, for this window's reader.
    private func historyButton(forward: Bool) -> some View {
        let ends = LampMenuContext.Ends(previous: workspace.canGoBackInHistory, next: workspace.canGoForwardInHistory)
        let row = LampMenuBar.historyPair(ends)[forward ? 1 : 0]
        return Button(row.title, systemImage: forward ? "arrow.uturn.forward" : "arrow.uturn.backward") {
            go(to: .history(forward: forward))
        }
        .disabled(!row.isEnabled)
        .help(row.tooltip)
    }

    /// Goes where the passage picker was pointed. A reference that named a
    /// verse is opened as a reference, so the reader lands on the verse; a
    /// chapter is a passage, which the history records as one move.
    private func goToPassage(_ location: ReaderLocation) {
        if let verse = location.verseReference {
            workspace.openReference(verse, translationID: location.translationID)
        } else {
            workspace.selectPassage(
                translationID: location.translationID,
                bookNumber: location.bookNumber,
                chapterNumber: location.chapterNumber
            )
        }
    }

    private var readerLocationTitle: String {
        if workspace.isBlank { return "New Tab" }
        // This window's translation, not the library's, which follows
        // whichever reader was used last.
        let translation = model.translations
            .first { $0.id == workspace.selectedTranslationID }?.abbreviation ?? "Translation"
        if let reading = planReadingMode?.activeReading {
            return "\(translation) \u{00B7} \(reading.displayDescription)"
        }
        // A book the translation lacks is still named: it is where the
        // reader was sent, and the page under the title says it is missing.
        let book = workspace.selectedBook?.name
            ?? workspace.selectedBookNumber.map { model.bookName($0, in: nil) } ?? "Book"
        return "\(translation) \u{00B7} \(book) \(workspace.selectedChapterNumber)"
    }

    private var readAloudButtonTitle: String {
        switch workspace.readAloud.state {
        case .stopped: "Read Aloud"
        case .playing: "Pause Read Aloud"
        case .paused: "Resume Read Aloud"
        }
    }

    /// The read-aloud button's name where the toolbar shows it.
    private var readAloudShortTitle: String {
        switch workspace.readAloud.state {
        case .stopped: "Read Aloud"
        case .playing: "Pause"
        case .paused: "Resume"
        }
    }

    private var readAloudButtonImage: String {
        switch workspace.readAloud.state {
        case .stopped: "play.fill"
        case .playing: "pause.fill"
        case .paused: "play.fill"
        }
    }

    private func toggleReadAloud() {
        switch workspace.readAloud.state {
        case .playing: workspace.readAloud.pause()
        case .paused: workspace.readAloud.resume()
        case .stopped: startReadAloud(at: workspace.selectedVerseReference)
        }
    }

    private func startReadAloud(at reference: Int?) {
        let verses = readAloudVerses
        guard !verses.isEmpty else { return }
        workspace.readAloud.play(
            items: verses.map {
                ReadAloudItem(reference: $0.id, verseNumber: $0.number, text: $0.text)
            },
            startingAt: reference,
            language: readAloudLanguage,
            rate: readAloudRate
        ) { [weak model, mode = planReadingMode] in
            guard let model else { return }
            mode?.completeActiveReading(in: model)
        }
    }

    /// Bumped when the speech voices change: read again in the background
    /// after a return to the app, or dropped because the system said they
    /// changed. The Read Aloud button
    /// reads it, so a voice just installed in System Settings enables it
    /// without waiting for some other redraw.
    @State private var speechVoicesRevision = 0

    private var readAloudHasVoice: Bool {
        _ = speechVoicesRevision
        return SpeechVoices.hasVoice(for: readAloudLanguage)
    }

    /// The language the verses read aloud are written in: their chapter's
    /// translation's, not the one chosen, which runs ahead of the chapter
    /// while another translation loads.
    private var readAloudLanguage: String {
        let id = readAloudChapters.first?.translationID
        return SpeechVoices.language(of: model.translations.first { $0.id == id })
    }

    /// Whether there is a passage to read, and a voice to read it.
    private var canReadAloud: Bool { !readAloudVerses.isEmpty && readAloudHasVoice }

    private var companionOffer: CommandPaletteWindows.Host.Companions {
        companionChoices.offer(beside: workspace.selectedTranslationID, layout: layoutChoice.mode, in: model)
    }

    /// The verses on screen.
    private var readAloudVerses: [LampVerse] {
        readAloudChapters.flatMap(\.verses)
    }

    /// The window's ways to a passage and a place, for every view under it.
    private var windowReferenceActions: ReaderReferenceActions {
        ReaderReferenceActions(
            // Any object this view keeps for as long as it lives will do.
            owner: ObjectIdentifier(readerLexicalHoverStore),
            openInCurrent: { openReferenceInCurrentTab($0) },
            openInNewTab: { openReferenceInNewTab($0) },
            go: go(to:),
            openPlace: { link in
                switch link {
                case .book(let moduleID?, let sectionID, let anchor):
                    // A book's section, from a commentary's link: Books, here.
                    go(to: .book(moduleID: moduleID, sectionID: sectionID, anchor: anchor))
                case .writing(let id):
                    go(to: .writing(id, module: nil))
                case .dictionaryEntry:
                    go(to: .dictionaryArticle(link))
                case .commentaryPassage, .commentaryFrontMatter:
                    // A commentary's place, from a book's link: this
                    // window's reader and commentary pane.
                    go(to: .commentary(.link(link)))
                default:
                    break
                }
            },
            followCommentary: { followCommentary($0, pending: $1, origin: $2) },
            beginCommentaryLink: {
                guard model.hasReadLibrary, hasRestoredReaderTabs else { return nil }
                return CommentaryLinkRoute.begin(in: commentaryLinkWindow)
            }
        )
    }

    /// The chapters on screen: a plan reading's, or the chapter.
    private var readAloudChapters: [LampChapter] {
        if let translationID = workspace.selectedTranslationID,
           let reading = planReadingMode?.activeReading,
           workspace.loadedPlanReadingRequest == PlanReadingChapterRequest(
               translationID: translationID,
               readingID: reading.id,
               startReference: reading.startReference,
               endReference: reading.endReference,
               revision: model.translationRevision(of: translationID)
           ),
           !workspace.planReadingChapters.isEmpty {
            return workspace.planReadingChapters
        }
        // While a plan loads, its chapter could be longer or shorter than the reading.
        guard planReadingMode == nil else { return [] }
        return workspace.chapter.map { [$0] } ?? []
    }

    private var readerText: ProseTextSettings {
        ProseTextSettings(
            fontSize: $fontSize, lineSpacing: $lineSpacing, typeface: $typeface, defaultTypeface: .readerDefault,
            fontScale: .readerText, lineSpacingScale: .readerLineSpacing
        )
    }

    @ToolbarContentBuilder
    private var readerToolbar: some ToolbarContent {
        // One capsule for the whole of where you are and how to move from it,
        // rather than five: the passage reads as the control, and the steps
        // either side of it as its own. The chapter steps stay one click
        // away; the book steps beside them are quieter.
        ToolbarItem(placement: .principal) {
            HStack(spacing: 0) {
                bookStepButton(forward: false)

                readerStepButton(forward: false)

                Button {
                    workspace.isChoosingPassage.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "books.vertical")
                        Text(readerLocationTitle)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize()
                }
                // Says what the field behind it takes, since the button
                // itself cannot show that it now accepts a reference, a
                // Strong's key or words to search for.
                .help("Go to a passage, or search (⌘L)")
                .accessibilityLabel("Go to a passage, or search")
                .popover(isPresented: readerLocationPickerBinding, arrowEdge: .bottom) {
                    PassagePickerPopover(
                        isPresented: readerLocationPickerBinding,
                        open: { goToPassage($0) },
                        openSearch: { showSearch(for: $0) },
                        openAnalysis: { showAnalysis(of: $0) }
                    )
                        .environmentObject(model)
                }

                readerStepButton(forward: true)

                bookStepButton(forward: true)
            }
            .buttonStyle(.accessoryBar)
            .controlSize(.regular)
        }

        ToolbarItemGroup(placement: .navigation) {
            historyButton(forward: false)

            historyButton(forward: true)

            Menu {
                if workspace.recentLocations.isEmpty {
                    Text("No Reading History")
                } else {
                    // By its place in the list: a passage can be there twice.
                    ForEach(Array(workspace.recentLocations.enumerated()), id: \.offset) { _, location in
                        Button(model.passageName(location)) {
                            go(to: .location(location, placement: .here))
                        }
                    }
                    Divider()
                    Button("Clear History", role: .destructive) {
                        workspace.clearHistory()
                    }
                }
            } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .fittingToolbarLabel()
            .accessibilityLabel("Reading History")
        }

        ToolbarItemGroup {
            // No Side by Side button here. The page offers it beside each
            // chapter's opening, a column's close button leaves it, and
            // Layout below holds it with the companions last read; a toggle
            // as well was a fourth way to one thing, at the cost of room.
            Menu {
                Picker("Layout", selection: layoutChoice.selection) {
                    ForEach(ReaderLayoutMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.systemImage)
                            .tag(mode)
                    }
                }
                .pickerStyle(.inline)

                // Beside Layout, as the phone's View Options has it. Only
                // cross-references' markers hide; a translator's note's
                // number always shows.
                Toggle("Cross-Reference Markers", isOn: $showsCrossReferenceMarkers)

                Divider()

                TextSizeMenuItems(text: readerText)

                Divider()
                Section("Verse marks") {
                    Text("Bar in the margin — selected verse")
                    Text("Orange note in the margin — your note")
                    Text("Purple book in the margin — study notes")
                    Text("Blue number in the text — translator’s note")
                    Text("Grey letter or † in the text — cross-reference")
                }
            } label: {
                Label("Appearance", systemImage: "textformat")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .fittingToolbarLabel()
            .accessibilityLabel("Reader Appearance")
            .help("Choose the reader layout, typeface, and text size, whether cross-references are marked, and see what the verse marks mean")

            // One control, as Music's play button is: a click plays or pauses,
            // and the arrow beside it holds where to start from and stop.
            Menu {
                ReadAloudStartRows(
                    beginning: planReadingMode == nil ? "Read Chapter from Beginning" : "Read Reading from Beginning",
                    selectedVerse: workspace.selectedVerseReference,
                    canStart: canReadAloud,
                    start: startReadAloud(at:)
                )
                if workspace.readAloud.state == .playing {
                    Button("Pause", systemImage: "pause") { workspace.readAloud.pause() }
                } else if workspace.readAloud.state == .paused {
                    Button("Resume", systemImage: "play") { workspace.readAloud.resume() }
                }
                Button("Stop", systemImage: "stop") { workspace.readAloud.stop() }
                    .disabled(workspace.readAloud.state == .stopped)
            } label: {
                Label(readAloudShortTitle, systemImage: readAloudButtonImage)
            } primaryAction: {
                toggleReadAloud()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .fittingToolbarLabel()
            .accessibilityLabel(readAloudButtonTitle)
            .disabled(!workspace.readAloud.state.menuEnabled(hasVerses: !readAloudVerses.isEmpty, hasVoice: readAloudHasVoice))
            .help(readAloudHasVoice
                ? "\(readAloudButtonTitle) — the arrow has where to start from"
                : "No \(SpeechVoices.languageName(readAloudLanguage)) voice is installed, so this translation can’t be read aloud")
            .onReceive(NotificationCenter.default.publisher(for: SpeechVoices.didChange)) { _ in
                speechVoicesRevision &+= 1
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            let column = LampMenuBar.studyColumn(menuContext)
            // With AI off there is no row and no button: nothing about the
            // reader mentions a chat at all.
            if column.count > 1 {
                Button {
                    studyPane.toggleChat(aiEnabled: aiFeaturesEnabled)
                } label: {
                    Label("Chat", systemImage: "bubble.left.and.bubble.right")
                }
                .fittingToolbarLabel()
                .accessibilityLabel("Reader Chat")
                .help(readerSidebar == .chat ? studyPane.study.showing.chatBackLabel : column[1].tooltip)
            }

            Button {
                studyPane.toggleTools()
            } label: {
                Label("Study", systemImage: "sidebar.trailing")
            }
            .fittingToolbarLabel()
            .accessibilityLabel("Study Tools")
            .help(column[0].tooltip)
        }
    }


    private func readerDetail(isShown: Bool, showsChrome: Bool) -> some View {
        VStack(spacing: 0) {
            if planReadingMode == nil {
                ReaderTabBar(
                    tabs: readerTabs.tabs,
                    selectedID: readerTabs.selectedID,
                    // By its shortcut too, which it can take for a turn after
                    // another place is chosen.
                    select: { if isReaderSelection(selection) { selectReaderTab($0) } },
                    close: closeReaderTabSavingNotes,
                    closeInFront: closeReaderTabInFront,
                    duplicate: duplicateReaderTab,
                    rename: renameReaderTab,
                    move: { readerTabs.move($0, to: $1) },
                    newTab: presentNewReaderTabChooser,
                    bookName: { model.bookName($0, in: $1) }
                )
            }
            // Laid out beside the reader rather than with `.inspector`, whose
            // column is chrome for the whole window: it rounds its top corners
            // for the titlebar it expects to meet, and takes the tab bar's
            // divider with it. Here the tab bar spans the window and the study
            // column starts underneath it.
            //
            // Every frame between here and the reader's ScrollView is measured
            // in exact points, and that is what keeps the app responsive. A
            // flexible frame (`maxWidth: .infinity`) has to ask its child how
            // big it wants to be, and a ScrollView answers that by measuring its
            // content — which makes the lazy passage lay out every paragraph.
            // Several nested flexible stacks each re-asking turns one layout
            // pass into minutes of spinning on the main thread.
            //
            // The GeometryReader supplies the real numbers: it reports its own
            // size without consulting its children, so sizing stops here and
            // everything below is told its size rather than asked for it.
            GeometryReader { geometry in
                let columnWidth = StudyInspectorMetrics.totalWidth(studyInspectorWidth)
                // The animated value only governs while the column is actually
                // moving. Once it has settled the width tracks the column
                // exactly, so dragging the resize handle widens the column
                // rather than leaving a stale reveal behind it — which showed
                // the pane spilling over the quiz panel, half faded, with the
                // handle no longer hit-testable because the reveal was short of
                // its own width.
                let revealedWidth = isReaderSidebarTransitioning
                    ? min(max(readerSidebarRevealedWidth, 0), columnWidth)
                    : (readerSidebar != nil ? columnWidth : 0)
                let revealProgress = columnWidth > 0 ? revealedWidth / columnWidth : 0
                // A plain row, not an overlay: the column is a sibling of the
                // reader so the layout itself decides where it sits.
                let readerSize = CGSize(
                    width: max(geometry.size.width - revealedWidth, 0),
                    height: geometry.size.height
                )
                // Noted, not published: the size a tab is laid out at when it
                // goes out of sight.
                let _ = (readerPool.liveSize = readerSize)
                HStack(spacing: 0) {
                    // A reader per kept tab (`ReaderTabPool`), each in a
                    // hosting view of its own (`ReaderTabHosts`): the one on
                    // screen shown, the rest hidden at the AppKit level and
                    // left out of layout, so choosing one shows a view already
                    // laid out. Not told when hidden: the window stops what a
                    // tab leaving should stop (`showReaderTab`), and a hidden
                    // reader neither hears nor speaks to what is shared
                    // (`TranslationReaderView.isActiveReader`).
                    ReaderTabHosts(
                        keptIDs: readerPool.keptIDs,
                        currentID: readerPool.currentID
                    ) { id in
                        guard let kept = readerPool.workspace(for: id) else { return AnyView(EmptyView()) }
                        if kept.isBlank {
                            return AnyView(
                                NewReaderTabPage(
                                    workspace: kept,
                                    recent: readerPool.recentChapters.places
                                )
                                .environmentObject(kept)
                            )
                        }
                        @Bindable var tabPane = readerPool.studyPane(for: id) ?? studyPane
                        return AnyView(
                            TranslationReaderView(
                                model: model,
                                workspace: kept,
                                isShown: isShown,
                                planReadingMode: $planReadingMode,
                                readerSidebar: $tabPane.column,
                                lexicalHoverStore: readerLexicalHoverStore,
                                isSidebarTransitioning: isReaderSidebarTransitioning,
                                showImporter: { showingImporter = true }
                            )
                            .equatable()
                            .environmentObject(kept)
                            .environment(tabPane)
                        )
                    }
                    .frame(width: readerSize.width, height: readerSize.height, alignment: .topLeading)
                    // No blur or opacity on the reader. Both force a full window
                    // of text into an offscreen buffer for every frame they are
                    // animated over.

                    if isReaderSidebarMounted {
                        StudyInspectorColumn(width: $studyInspectorWidth) {
                            if !isShown {
                                // Out of sight, the column keeps its place
                                // and nothing in it. What it holds observes
                                // the library, and would redraw for every
                                // change made in another section — beneath
                                // the reader's gate, which only stops what
                                // the reader is handed. The chat is kept by
                                // `KeptAgentChats`, a reply still arriving
                                // included, and is shown again on return.
                                Color.clear
                            } else if isReaderSidebarContentReady {
                                // A pane per kept tab, each in a hosting view of
                                // its own, as the readers are: the one shown is
                                // already laid out on its entry, chat or notes.
                                ReaderTabHosts(
                                    keptIDs: readerPool.keptIDs,
                                    currentID: readerPool.currentID
                                ) { id in
                                    tabSidebarContent(for: id)
                                }
                            } else {
                                ProgressView("Opening Study Tools…")
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        // Laid out at full width and pinned to the trailing edge,
                        // so the pane itself never moves — the gap opens around
                        // it and it fades up in place.
                        //
                        // It must not move. This column contains `ScrollView`s,
                        // which on macOS are `NSScrollView`s, and SwiftUI sets a
                        // hosted AppKit view's frame once at the end of an
                        // animation rather than on each frame. Slide the column
                        // by any means — offset, padding, or its position in this
                        // row — and the chrome travels while the entries snap
                        // straight to where they will finish. Opacity has no such
                        // problem: it is a layer property, and the hosted views
                        // inherit it.
                        .frame(width: columnWidth, height: geometry.size.height)
                        .frame(width: revealedWidth, alignment: .trailing)
                        .opacity(revealProgress)
                        .allowsHitTesting(revealProgress > 0.99)
                    }
                }
                // Owned by the view rather than driven by `withAnimation` at the
                // call site: the change happens inside an async `.task`, and a
                // transaction opened there does not reliably reach the update
                // that renders it.
                // Only while the column is opening or closing. Otherwise the
                // width is a resize being dragged, or a tab switch that shows
                // that tab's column as it is, and both should simply land.
                .animation(
                    isReaderSidebarTransitioning
                        ? .smooth(duration: StudyInspectorMetrics.revealDuration)
                        : nil,
                    value: revealedWidth
                )
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    ReaderLexicalHoverDetailsView(store: readerLexicalHoverStore)
                }
                // One animated width drives the whole transition: the reader
                // slides aside as the gap opens, and the pane fades up in the
                // space without moving.
                .task(id: readerSidebar != nil) {
                    let columnWidth = StudyInspectorMetrics.totalWidth(studyInspectorWidth)
                    if readerSidebarSwitchesInstantly {
                        readerSidebarSwitchesInstantly = false
                        let isOpen = readerSidebar != nil
                        isReaderSidebarTransitioning = false
                        isReaderSidebarMounted = isOpen
                        isReaderSidebarContentReady = isOpen
                        readerSidebarRevealedWidth = isOpen ? columnWidth : 0
                        return
                    }
                    if readerSidebar == nil,
                       !isReaderSidebarMounted,
                       readerSidebarRevealedWidth == 0 {
                        isReaderSidebarTransitioning = false
                        return
                    }
                    let duration = StudyInspectorMetrics.revealDuration
                    isReaderSidebarTransitioning = true
                    if readerSidebar != nil {
                        // Mount before moving. SwiftUI does not animate a view's
                        // first layout, so mounting and revealing in one pass
                        // would always look like a jump.
                        isReaderSidebarMounted = true
                        // Mount the real inspector immediately so a lookup made by
                        // the click that opens this column is adopted while the
                        // column arrives, rather than after the animation ends.
                        isReaderSidebarContentReady = true
                        await Task.yield()
                        guard !Task.isCancelled, readerSidebar != nil else { return }

                        // No `withAnimation`: the row carries its own.
                        readerSidebarRevealedWidth = columnWidth
                        do {
                            try await Task.sleep(for: .seconds(duration))
                        } catch {
                            return
                        }
                        guard !Task.isCancelled, readerSidebar != nil else { return }
                        isReaderSidebarTransitioning = false
                    } else {
                        readerSidebarRevealedWidth = 0
                        do {
                            try await Task.sleep(for: .seconds(duration))
                        } catch {
                            return
                        }
                        guard readerSidebar == nil else { return }
                        isReaderSidebarMounted = false
                        isReaderSidebarContentReady = false
                        isReaderSidebarTransitioning = false
                    }
                }
            }
        }
        // The window's toolbar and menus belong to whichever section is
        // shown. Here, the window's own, not in each tab's reader: kept tabs'
        // readers would each bring theirs, and the toolbar was rebuilt on
        // every switch — a third of a switch's work.
        .toolbar { if showsChrome { readerToolbar } }
        // The reader's own width, flipped only when the answer changes:
        // never this view's state, whose every write rebuilds the library.
        .toolbarLabelsFit(from: ToolbarLabelFit.reader)
        .toolbar(removing: showsChrome ? .title : nil)
    }

    /// The passage this window's reader is on, for Today's way back to it:
    /// the verse being studied, or else the chapter's first.
    private var todayReaderPlace: TodayReaderPlace? {
        guard let chapter = workspace.chapter else { return nil }
        let verse = chapter.verses.first { $0.id == workspace.selectedVerseReference }
            ?? chapter.verses.first { $0.number > 0 }
        let translation = model.translations.first { $0.id == chapter.translationID }
        return TodayReaderPlace(
            title: "\(chapter.book.name) \(chapter.number)",
            // The full name: a short one like "BSBs", with its s for
            // Strong's, read as a cryptic code at a card's foot.
            translation: translation?.name ?? translation?.abbreviation ?? "",
            verseNumber: verse?.number,
            verseText: verse?.text
        )
    }

    @ViewBuilder
    private func sectionDetail(_ section: LibrarySection?) -> some View {
        switch section {
        case .reader:
            EmptyView()
        case .today:
            TodayView(
                isMakingPlan: $isMakingPlan, readerPlace: todayReaderPlace,
                showImporter: { showingImporter = true },
                showPlans: { select(.plans) },
                openReading: openPlanReading,
                openAllReadings: openAllPlanReadings,
                continueReading: { select(.reader) },
                openQuiz: { moduleID in
                    requestedQuizModuleID = moduleID
                    select(.quizzes)
                },
                openWriting: { writing in
                    go(to: .writing(writing.id, module: LampExactID(writing.moduleID)))
                }
            )
        case .plans:
            ReadingPlansView(
                initialPlanID: $requestedPlanID, isMakingPlan: $isMakingPlan,
                showImporter: { showingImporter = true },
                openReading: openPlanReading,
                openAllReadings: openAllPlanReadings
            )
        case .books:
            BookModulesView(
                shelf: bookShelf,
                initialBookID: requestedBookID,
                initialSectionID: requestedBookSectionID,
                initialAnchor: $requestedBookAnchor,
                left: {
                    // Asked for once: a later visit isn't to this book.
                    requestedBookID = nil
                    requestedBookSectionID = nil
                    requestedBookAnchor = nil
                },
                showImporter: { showingImporter = true },
                openReference: { reference in
                    workspace.openReference(reference)
                    select(.reader)
                }
            )
        case .devotionals:
            DevotionalsView(
                requestedWriting: $requestedWriting,
                requestedNewWriting: $requestedNewWriting,
                showImporter: { showingImporter = true },
                openReference: { reference in
                    workspace.openReference(reference)
                    select(.reader)
                },
                places: writingPlaces
            )
        case .presentations:
            PresentationsLibraryView(openWriting: { id in
                go(to: .writing(id, module: nil))
            })
        case .quizzes:
            QuizzesView(
                initialModuleID: $requestedQuizModuleID,
                showImporter: { showingImporter = true },
                openReference: { reference in
                    workspace.openReference(reference)
                    select(.reader)
                }
            )
        case .search:
            UnifiedSearchView(
                tabs: $searches.tabs,
                showImporter: { showingImporter = true },
                openReference: { reference, translationID in
                    workspace.openReference(reference, translationID: translationID)
                    select(.reader)
                },
                // The same routes the palette and links take, so a result
                // opens alike from Search and from ⌘K.
                openBook: { result in go(to: Self.libraryRoute(for: result, placement: .here)) },
                openKind: { result in go(to: Self.libraryRoute(for: result, placement: .here)) },
                openDictionaryEntry: { key, word in go(to: .dictionary(key, word: word)) },
                openCommentary: { go(to: .commentary(.link($0))) }
            )
            .environment(\.bookLinkActions, articleLinks)
        case .notesAndHighlights:
            NotesAndHighlightsView(model: model) { item in
                item.open(in: workspace, pane: studyPane, model: model, select: select)
            }
        case .chats:
            if aiFeaturesEnabled {
                ChatsView(root: model.library.rootURL, writings: model.writings, open: openListedChat, openWriting: openListedWriting)
                    .disabled(!hasRestoredReaderTabs)
            }
        case .bibles:
            BiblesView(shelf: model.bibleShelf, download: model.offeredModuleDownload, startDownload: { offer in
                model.offeredModuleDownload.start(offer, into: model)
            }) { id, placement in
                placement.open(id, from: workspace, addTab: addBlankReaderTab, select: select)
                // Duplicating the same passage doesn't fire the location observer.
                readerTabs.updateSelected(location: workspace.currentLocation)
            }
        case .commentaries:
            CommentariesView(shelf: model.commentaryShelf) { row, action in
                _ = commentaryLinkArrivals.arrive()
                action.open(row, in: workspace, pane: studyPane, model: model, select: select)
            }
            .disabled(!hasRestoredReaderTabs)
        case .dictionaries:
            DictionariesView(
                browser: dictionaries, requestedArticle: $requestedArticle, search: showSearch,
                pinBesideReader: pinBesideReader
            )
            .environment(studyPane)
            .environment(\.bookLinkActions, articleLinks)
        case .modules:
            InstalledModulesView(showImporter: { showingImporter = true })
        case nil:
            ContentUnavailableView("Choose a Section", systemImage: "sidebar.left")
        }
    }

}

/// The column open beside the reader, when one is. Kept with each tab.
typealias ReaderSidebar = ReaderTabSidebar.Pane

/// Build each side on first use. Both scroll positions and the unsent
/// message belong to the mounted views for the lifetime of this column.
struct ReaderSidebarContent<Study: View, Chat: View>: View {
    let showsChat: Bool
    @ViewBuilder let study: () -> Study
    @ViewBuilder let chat: () -> Chat
    @State private var hasShownStudy = false
    @State private var hasShownChat = false

    var body: some View {
        ZStack {
            if hasShownStudy || !showsChat {
                study()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .opacity(showsChat ? 0 : 1)
                    .disabled(showsChat)
                    .allowsHitTesting(!showsChat)
                    .accessibilityHidden(showsChat)
                    .onAppear { hasShownStudy = true }
            }
            if hasShownChat || showsChat {
                // Both sides share the stack: each fills it from the top, or
                // a side shorter than the column would sit in its middle.
                chat()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .opacity(showsChat ? 1 : 0)
                    .disabled(!showsChat)
                    .allowsHitTesting(showsChat)
                    .accessibilityHidden(!showsChat)
                    .onAppear { hasShownChat = true }
            }
        }
        .background(SidebarFocus(showsChat: showsChat))
    }
}

/// Both sides live in this tab's sidebar hosting view. On a switch, resign
/// its editor or text selection without disturbing focus in the reader.
private struct SidebarFocus: NSViewRepresentable {
    let showsChat: Bool

    final class Marker: NSView {
        var showsChat: Bool?
    }

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        defer { view.showsChat = showsChat }
        guard let previous = view.showsChat, previous != showsChat,
              let window = view.window, let responder = window.firstResponder as? NSView else { return }
        var host = view.superview
        while let ancestor = host, !(ancestor is NSHostingView<AnyView>) {
            host = ancestor.superview
        }
        if let host, responder.isDescendant(of: host) {
            window.makeFirstResponder(nil)
        }
    }
}

/// Content that takes no updates while it is out of sight, and is brought up to
/// date as it comes back into view. Without it the reader's tab bar and frame
/// were rebuilt, unseen, on every library change made from another section,
/// and the writing window's hidden list drew every row on every save.
///
/// It holds back only what its maker hands it. An observable value read
/// inside `content` draws `content` again however this compares, so what it
/// shows is read outside and passed in (`WritingEditorLibrary`).
struct OutOfSightUpdates<Content: View>: View, Equatable {
    let isShown: Bool
    @ViewBuilder let content: () -> Content

    var body: some View { content() }

    static func == (lhs: Self, rhs: Self) -> Bool {
        !lhs.isShown && !rhs.isShown
    }
}

/// The study column beside the reader, with a draggable leading edge.
///
/// Square-cornered and flush to the top of the reader area: it sits below the tab
/// bar rather than against the titlebar, so rounded corners would read as a
/// floating panel rather than a column of the window.
enum StudyInspectorMetrics {
    /// Wide enough that the Strong's analysis shows its tabs as tabs rather
    /// than a pop-up menu, at their most: Overview to Verses, the Septuagint
    /// for a Greek key it uses, and the chart button beside them, which
    /// measured 483pt (Nov 2026). It was 410, where the analysis's row gave
    /// up its tabs once the chart button joined it.
    static let defaultWidth = 484.0
    /// Narrow enough to leave the reader its page, wide enough for the study
    /// panes' own controls. The tools fold into a menu before the pin shrinks.
    static let minimumWidth = 364.0
    static let maximumWidth = 580.0

    /// How long the column takes to arrive or leave.
    static let revealDuration: Double = 0.3

    static func clamped(_ width: Double) -> Double {
        min(max(width, minimumWidth), maximumWidth)
    }

    static func totalWidth(_ width: Double) -> Double {
        clamped(width) + 1
    }
}

private struct StudyInspectorColumn<Content: View>: View {
    @Binding var width: Double
    @ViewBuilder let content: Content

    @State private var widthAtDragStart: Double?
    @State private var isShowingResizeCursor = false

    var body: some View {
        HStack(spacing: 0) {
            resizeHandle
            content
                .frame(width: clampedWidth)
        }
        // A side pane, so it recedes one step from the page, as the slide
        // studio's lists and inspector do. `lampPaneGround` carries that step
        // in both appearances: lifting instead read as a patch, and a deeper
        // step read as a hole.
        .background(Color.lampPaneGround)
    }

    private var clampedWidth: Double {
        StudyInspectorMetrics.clamped(width)
    }

    private func setResizeCursor(_ isShowing: Bool) {
        guard isShowing != isShowingResizeCursor else { return }
        isShowingResizeCursor = isShowing
        if isShowing {
            NSCursor.resizeLeftRight.push()
        } else {
            NSCursor.pop()
        }
    }

    private var resizeHandle: some View {
        Divider()
            .overlay {
                // Wider than the divider it sits on, because a one-point drag
                // target is a one-point drag target.
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { isHovering in
                        setResizeCursor(isHovering)
                    }
                    .gesture(
                        DragGesture(coordinateSpace: .global)
                            .onChanged { value in
                                let start = widthAtDragStart ?? clampedWidth
                                widthAtDragStart = start
                                width = StudyInspectorMetrics.clamped(start - value.translation.width)
                            }
                            .onEnded { _ in widthAtDragStart = nil }
                    )
                    // Hiding the column mid-hover would otherwise leave the resize
                    // cursor pushed with nothing left to pop it.
                    .onDisappear { setResizeCursor(false) }
            }
    }
}

/// A passage waiting for its reader to choose a Bible app.
struct ExternalBibleRequest: Identifiable, Equatable {
    let startReference: Int
    let endReference: Int?

    var id: String { "\(startReference)-\(endReference ?? startReference)" }
}

// MARK: - Go anywhere

/// Somewhere in Lamp a window can go. One route for the ⌘K palette, the
/// links Lamp is opened with and the Search pane, so each way in arrives at
/// the same place by the same steps.
enum LibraryRoute: Equatable {
    init?(macLink url: URL) {
        guard let link = LampMacLink(url: url) else { return nil }
        switch link {
        case .writing(let id): self = .writing(id, module: nil)
        case .plan(let id): self = .plan(id)
        case .quiz(let id): self = .quiz(id)
        case .deck(let id): self = .deck(id)
        case .analysis(let key): self = .analysis(key)
        }
    }

    case passage(start: Int, end: Int?, translationID: String?, placement: CommandPalettePlacement)
    case location(ReaderLocation, placement: CommandPalettePlacement)
    case analysis(String)
    case dictionary(String, word: String?)
    case dictionaryArticle(LampApplicationLink)
    /// A commentary's note or front matter, or a block in either: the
    /// reader at its passage, the commentary pane at the place.
    case commentary(CommentaryLinkRoute.Target)
    case search(String)
    case section(LibrarySection)
    /// The reader, its passage field open.
    case passageField
    /// The reader, and what the Study menu asks of the pane beside it.
    case study(StudyRequest)
    /// What Passage asks of the reader.
    case reader(ReaderRequest)
    case duplicateTab, newReadingPlan, installModule, importStudyData
    /// The reader, one passage back in its history or forward.
    case history(forward: Bool)
    case book(moduleID: String, sectionID: String?, anchor: String? = nil)
    case writing(String, module: LampExactID?)
    case plan(String)
    /// The Reader, on one of a day's readings.
    case planReading(PlanReadingMode)
    case quiz(String)
    case deck(String)
    case settings(ReaderSettingsSection?)
    case searchResult(LampModuleSearchResult, placement: CommandPalettePlacement)
}

/// What the Passage menu asks of the Reader in front.
enum ReaderRequest: Equatable {
    case translation(String)
    case addCompanion, swapTranslations
    case readFromBeginning
    /// The chosen one, or the first where there is none, as the toolbar does.
    case readFromVerse
}

extension LibraryRootView {
    /// A new writing, edited in place in Writing, as one begun there is.
    private func startNewWriting() {
        requestedNewWriting = DevotionalEditorRequest()
        select(.devotionals)
    }

    private func pinBesideReader(_ item: LampPinnedItem) {
        studyPane.pinBesideReader(item)
        recordTabSidebar()
        select(.reader)
    }

    private func follow(_ request: StudyRequest) {
        switch request {
        case .openPin:
            guard let pin = studyPane.study.pinned else { return }
            if let article = pin.dictionaryPlace {
                // Its entry can have gone with its module.
                openArticle(article) { select(.dictionaries) }
            } else if pin.kind == .bookSection {
                go(to: .book(moduleID: pin.moduleID, sectionID: pin.key))
            } else {
                go(to: pin.writingRoute(in: model.devotionals) ?? .section(.devotionals))
            }
        case .note:
            guard let verse = workspace.verseForNote else { return }
            workspace.openChapter(holding: verse)
            studyPane.returnToReader(because: .verseChosen(verse), installedCommentaryIDs: model.commentaries.map(\.id))
            studyPane.composeNote(on: verse, in: workspace, model: model)
            select(.reader)
        case .pin(let item): pinBesideReader(item)
        case .tool, .pinned, .previousPin:
            if studyPane.follow(request) { select(.reader) }
        // They change nothing that can be seen from another place.
        case .toggleTools:
            if isReaderSelection(selection) { studyPane.toggleTools() }
        case .toggleChat:
            if isReaderSelection(selection) { studyPane.toggleChat(aiEnabled: aiFeaturesEnabled) }
        }
    }

    private func follow(_ request: ReaderRequest) {
        // The window can have gone to another place since the row was drawn.
        guard isReaderSelection(selection) else { return }
        switch request {
        case .translation(let id):
            // One removed since then can't be read in.
            guard model.translations.contains(where: { LampExactID.same($0.id, id) }) else { return }
            workspace.switchTranslation(to: id)
        case .addCompanion: companionChoices.add(beside: workspace.selectedTranslationID, layout: layoutChoice, in: model)
        case .swapTranslations:
            guard companionOffer.canSwap else { return }
            companionChoices.translations(beside: workspace.selectedTranslationID, in: model).first
                .map { workspace.switchTranslation(to: $0.id) }
        case .readFromBeginning: if canReadAloud { startReadAloud(at: nil) }
        case .readFromVerse: if canReadAloud { startReadAloud(at: workspace.selectedVerseReference) }
        }
    }

    private var articleLinks: BookLinkActions {
        BookLinkActions(open: { link, otherwise in
            if let place = DictionaryArticlePlace(link: link) {
                openArticle(place, otherwise: otherwise)
            } else {
                studyPane.openArticleReference(link, model: model, openPlace: windowReferenceActions.openPlace, otherwise: otherwise)
            }
        }, followed: { studyPane.supersedeLinks() })
    }

    private func openArticle(_ place: DictionaryArticlePlace, otherwise: @escaping @MainActor () -> Void = {}) {
        Self.openArticle(place, pane: studyPane, library: model.library,
                         request: { requestedArticle = $0 }, select: select, otherwise: otherwise)
    }

    static func openArticle(
        _ place: DictionaryArticlePlace, pane: StudyPaneState, library: LampLibrary,
        request: @escaping @MainActor (DictionaryArticlePage) -> Void,
        select: @escaping @MainActor (LibrarySection) -> Void,
        otherwise: @escaping @MainActor () -> Void = {}
    ) {
        let lookup = pane.beginLink()
        pane.articleTask = Task {
            let page = try? await DictionaryArticlePage.read(place, library: library)
            guard !Task.isCancelled, pane.isLatestLink(lookup) else { return }
            pane.articleTask = nil
            guard let page else { otherwise(); return }
            request(page)
            select(.dictionaries)
        }
    }

    private func cancelArticleNavigation() {
        pendingRoute = nil
        studyPane.cancelArticleRead()
    }

    fileprivate func go(to route: LibraryRoute) {
        cancelArticleNavigation()
        listedWritingOpening.forget()
        switch route {
        case .passage(let start, let end, let translationID, let placement):
            guard let translation = translationID ?? workspace.referenceTranslation(in: model) else { return }
            go(to: .location(
                ReaderLocation.typed(reference: start, through: end ?? start, in: translation),
                placement: placement
            ))
        case .location(let location, let placement):
            switch placement {
            case .here:
                workspace.openHistoryLocation(location, in: $planReadingMode)
                select(.reader)
            case .newTab:
                openReaderTab(at: location)
            case .newWindow:
                // The new window opens at it: a reader window takes a place
                // held for it as it starts.
                model.holdForNextReader(location)
                openWindow(id: "reader")
            }
        case .analysis(let key):
            showAnalysis(of: key)
        case .dictionaryArticle(let link):
            guard let place = DictionaryArticlePlace(link: link) else { return }
            // A launch URL can precede the window's first reader tab.
            guard model.hasReadLibrary && hasRestoredReaderTabs else { pendingRoute = route; return }
            openArticle(place)
        case .study(let request):
            // Its first tab would bring the study pane it was left with.
            guard model.hasReadLibrary && hasRestoredReaderTabs else { pendingRoute = route; return }
            follow(request)
        case .reader(let request):
            guard model.hasReadLibrary && hasRestoredReaderTabs else { pendingRoute = route; return }
            follow(request)
        case .dictionary(let key, let word):
            model.requestDictionaryLookup(keys: [key], word: word)
            studyPane.tool = "dictionary"
            readerSidebar = .study
            select(.reader)
        case .commentary(let target):
            followCommentary(target)
        case .search(let words):
            showSearch(for: words)
        case .section(let section):
            select(section)
        case .duplicateTab:
            duplicateReaderTab(readerTabs.selectedID)
        case .newReadingPlan:
            select(.plans)
            isMakingPlan = true
        case .installModule:
            showingImporter = true
        case .importStudyData:
            showingStudyDataImporter = true
        case .passageField:
            select(.reader)
            workspace.isChoosingPassage = true
        case .history(let forward):
            workspace.goThroughHistory(forward: forward, in: $planReadingMode, select: select)
        case .book(let moduleID, let sectionID, let anchor):
            // Cleared, then asked for on the next turn: Books follows a
            // change in what is asked for, and asking for the book it was
            // last asked for — another chosen by hand since — changes nothing.
            requestedBookID = nil
            requestedBookSectionID = nil
            requestedBookAnchor = nil
            select(.books)
            DispatchQueue.main.async {
                // Books left again meanwhile has nothing to open.
                guard selection == .section(.books) else { return }
                requestedBookAnchor = anchor
                requestedBookID = moduleID
                requestedBookSectionID = sectionID
            }
        case .writing:
            guard var destination = Self.writingDestination(for: route) else { return }
            // One an agent has asked to start, given as a link before Lamp
            // has made it: Writing shows at once and holds the request while
            // it is made, and lets go of it if it isn't, or if Writing has
            // been left meanwhile.
            destination.waitToken = model.isWaitingToStart(destination.id.string) ? UUID() : nil
            openWriting(destination)
            if destination.waitsToBeMade {
                Task { [destination] in
                    await destination.holdUntilMade(
                        in: $requestedWriting, model: model,
                        stillInWriting: { selection == .section(.devotionals) }
                    )
                }
            }
        case .plan(let id):
            requestedPlanID = id
            select(.plans)
        case .planReading(let mode):
            // The first tab would open over it.
            guard model.hasReadLibrary && hasRestoredReaderTabs else { pendingRoute = route; return }
            openPlanReading(mode)
        case .quiz(let moduleID):
            requestedQuizModuleID = moduleID
            select(.quizzes)
        case .deck(let id):
            openWindow(id: "slide-studio", value: SlideStudioRequest(deckID: id))
        case .settings(let section):
            SettingsDestination.shared.section = section
            openSettings()
        case .searchResult(let result, let placement):
            go(to: Self.libraryRoute(for: result, placement: placement))
        }
    }

    /// Follows a commentary link from outside the pane, in this window, as
    /// one request (`CommentaryLinkRoute`): read once the library is and the
    /// reader tab exists, bound to the tab on screen then, and dropped if
    /// that tab is no longer on screen or a newer link, Back, another
    /// commentary or a verse chosen overtakes it. The reader moves by
    /// `CommentaryReaderNumbering.readerMove` (leaving plan mode, as Exit
    /// Plan Mode does, where the plan reading on screen cannot show the
    /// passage); the commentary pane goes to the place, landed on once the
    /// reader's chapter draws it. The link's commentary is the pane's only
    /// while it is away there: the preference is the picker's alone (the
    /// owner's call, M4).
    private func followCommentary(
        _ target: CommentaryLinkRoute.Target, pending: CommentaryLinkRoute.Pending? = nil, origin: @escaping () -> Bool = { true }
    ) {
        Task { await CommentaryLinkRoute.follow(target, in: commentaryLinkWindow, origin: origin, pending: pending) }
    }

    private var commentaryLinkWindow: CommentaryLinkRoute.Window {
        let library = model.library
        return CommentaryLinkRoute.Window(
            ready: {
                // A link Lamp is launched with arrives before the library's
                // first read and before the tabs are put back (Codex).
                var waited = 0
                while !(model.hasReadLibrary && hasRestoredReaderTabs), waited < 1_200 {
                    try? await Task.sleep(for: .milliseconds(50))
                    waited += 1
                }
            },
            currentTab: { CommentaryLinkRoute.Tab(workspace: workspace, pane: studyPane) },
            isCurrent: { $0 === readerPool.currentStudyPane },
            installed: { model.commentaries.map(\.id) },
            resolve: { try await library.resolveCommentaryLink($0) },
            numbering: { translationID in
                let key = CommentaryNumberings.Key(
                    translation: LampExactID(translationID), revision: model.translationRevision(of: translationID)
                )
                return await CommentaryNumberings.read(key, translationID: translationID, library: library)
            },
            chapterCounts: { translationID in
                let books = (try? await library.translationBooks(moduleID: translationID)) ?? []
                return Dictionary(books.map { ($0.id, $0.chapterCount) }, uniquingKeysWith: { first, _ in first })
            },
            planReadings: { planReadingMode?.readingRanges },
            leavePlan: { planReadingMode = nil },
            show: { pane in
                if pane {
                    studyPane.tool = "commentary"
                    readerSidebar = .study
                }
                select(.reader)
            },
            defaultTranslation: { model.selectedTranslationID ?? model.translations.first?.id },
            arrivals: commentaryLinkArrivals
        )
    }

    /// Where a library search result goes, as the Search pane opens it.
    static func libraryRoute(for result: LampModuleSearchResult, placement: CommandPalettePlacement) -> LibraryRoute {
        // A commentary's front matter opens by its place, in the pane.
        if CommentaryFrontMatterPlace(searchHit: result) != nil, let link = CommentaryLinkOpening.link(ofSearchHit: result) {
            return .commentary(.link(link))
        }
        switch result.kind {
        case .devotional:
            guard let id = LampSearchResultIdentity.entryID(
                in: result.id, kind: "devotional", moduleID: result.moduleID
            ) else { return .section(.devotionals) }
            return .writing(id, module: LampExactID(result.moduleID))
        case .plan:
            return .plan(result.moduleID)
        case .quiz:
            return .quiz(result.moduleID)
        case .book:
            let prefix = "book:\(result.moduleID):"
            return .book(
                moduleID: result.moduleID,
                sectionID: result.id.hasPrefix(prefix) ? String(result.id.dropFirst(prefix.count)) : result.id
            )
        case .dictionary:
            if let place = DictionaryArticlePlace(searchHit: result) { return .dictionaryArticle(place.link) }
            if let key = result.entryKey { return .dictionary(key, word: result.title) }
            return .search(result.title)
        default:
            guard let start = result.startReference else { return .search(result.title) }
            let translationID: String? = switch result.kind {
            case .translation: result.moduleID
            case .highlights:
                result.moduleID.hasPrefix("highlights:")
                    ? String(result.moduleID.dropFirst("highlights:".count)).nonEmpty
                    : nil
            default: nil
            }
            return .passage(start: start, end: result.endReference, translationID: translationID, placement: placement)
        }
    }

    static func writingDestination(for route: LibraryRoute) -> WritingDestination? {
        guard case .writing(let id, let module) = route else { return nil }
        return WritingDestination(id: LampExactID(id), module: module)
    }

    /// Whether another window than the one with `pane` has the writing open
    /// to edit. An installed writing of the same id is another writing, and
    /// is read here: so is one whose module isn't listed yet.
    static func isOpenElsewhere(
        _ destination: WritingDestination, in writings: [LampDevotional], from pane: StudyPaneState
    ) -> Bool {
        guard let window = OpenWritingEditors.window(having: destination.id.string),
              CommandPaletteWindows.registry.host(of: window)?.pane !== pane else { return false }
        guard let module = destination.module else { return true }
        return writings.contains {
            LampExactID($0.id) == destination.id && LampExactID($0.moduleID) == module && $0.isEditable
        }
    }

    // MARK: Palette rows

    /// Brings forward the writing where another window than the one with
    /// `pane` has it open, with its assistant if that was asked for. False
    /// where none has.
    static func showOpenElsewhere(
        _ destination: WritingDestination, in writings: [LampDevotional], from pane: StudyPaneState
    ) -> Bool {
        guard isOpenElsewhere(destination, in: writings, from: pane) else { return false }
        OpenWritingEditors.bringForward(destination.id.string)
        if destination.showsAssistant {
            NotificationCenter.default.post(name: .lampShowWritingAssistant, object: destination.id.string)
        }
        return true
    }

    private func openWriting(_ destination: WritingDestination) {
        if Self.showOpenElsewhere(destination, in: model.devotionals, from: studyPane) { return }
        requestedWriting = destination
        select(.devotionals)
    }

    static func writingItem(
        _ writing: LampDevotional, recent: Bool = false, open: @escaping (WritingDestination) -> Void
    ) -> CommandPaletteItem {
        let destination = WritingDestination(id: LampExactID(writing.id), module: LampExactID(writing.moduleID))
        // The palette compares String ids. Preserve byte identity and the boundary between ids.
        let key = [writing.moduleID, writing.id].map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
        return CommandPaletteItem(
            id: (recent ? "recent-writing:" : "writing:") + key, group: recent ? .recent : .open,
            title: writing.title, detail: writing.isEditable ? "Writing" : "Writing · \(writing.moduleName)",
            systemImage: LampLibraryPlace.writing.systemImage, scope: .writings, perform: { _ in open(destination) }
        )
    }

    /// Rows for what has been typed: a passage, a Strong's key, words.
    fileprivate func paletteTypedItems(_ typed: String) -> [CommandPaletteItem] {
        var items: [CommandPaletteItem] = []
        // Opened in the translation being read, so read and named by its
        // book names too.
        let bookNames = model.bookNames(of: model.selectedTranslationID)
        if let reference = LampSearchQuery(typed).reference(bookNames: bookNames) {
            items.append(CommandPaletteItem(
                id: "go:\(reference.startReference)-\(reference.endReference)",
                group: .suggested,
                title: "Go to \(reference.description(bookNames: bookNames))",
                systemImage: LampLibraryPlace.reader.systemImage,
                opensPlaces: true,
                perform: { placement in
                    go(to: .passage(
                        start: reference.startReference, end: reference.endReference,
                        translationID: nil, placement: placement
                    ))
                }
            ))
        }
        if let key = LampStrongsKey.typedKey(typed) {
            items.append(CommandPaletteItem(
                id: "analyse:\(key)", group: .suggested, title: "Analyse \(key)",
                systemImage: "chart.bar.xaxis", perform: { _ in go(to: .analysis(key)) }
            ))
            items.append(CommandPaletteItem(
                id: "lookup:\(key)", group: .suggested, title: "Look Up \(key)",
                detail: "Lexicon",
                systemImage: "character.book.closed", perform: { _ in go(to: .dictionary(key, word: nil)) }
            ))
        }
        items.append(CommandPaletteItem(
            id: "search:\(typed)", group: .search, title: "Search for “\(typed)”",
            detail: "Everything, in Search",
            systemImage: LampLibraryPlace.search.systemImage, perform: { _ in go(to: .search(typed)) }
        ))
        return items
    }

    /// Matches in the library, a few of each kind, as Search would open them.
    /// The library's matches for the palette, by kind: on the main page the
    /// best few of every kind that matched, so a common word shows each kind
    /// rather than whichever won a merged list's ties; on one kind's page, a
    /// page of that kind, searched afresh rather than cut from the few.
    fileprivate func paletteLibraryResults(
        _ words: String, level: CommandPaletteLibraryLevel?
    ) async -> [CommandPaletteLibraryGroup] {
        // A module's short name where it has one: "NIC", not its full title.
        let abbreviations = Dictionary(
            model.modules.compactMap { module in module.abbreviation.map { (module.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let kind = level.flatMap { LampModuleKind(rawValue: $0.id) }
        let kinds: Set<LampModuleKind>? = kind.map { [$0] }
        // The main page is shared among the kinds that matched, a few each,
        // and the palette shows what fits; a kind's page is all one kind's.
        // Hidden modules are left out of the search itself, as Search leaves
        // them: filtered afterwards, their matches had already taken places.
        // Nil is every module: nothing is hidden.
        let searchable: Set<String>?
        do { searchable = try await model.searchableModuleIDs() } catch { return [] }
        // Scripture on the main page from the reading translation, as
        // Search's page of every kind takes it; Scripture's own page has
        // every translation.
        let groups = (try? await model.library.searchModulesByKind(
            query: words, kinds: kinds, moduleIDs: searchable,
            preferredTranslationID: kind == nil ? model.readingTranslationID : nil,
            includesCommentaryFrontMatter: CommentaryFrontMatterSearch.includesFrontMatter,
            includesDictionaryArticles: DictionaryArticleSearch.includesArticles,
            limit: kind == nil ? Self.paletteMainPage : Self.paletteKindPage
        )) ?? []
        // Sections in the order Search shelves them, which both apps follow.
        let shelved = groups.sorted {
            (LampModuleSearch.shelfOrder.firstIndex(of: $0.kind) ?? .max)
                < (LampModuleSearch.shelfOrder.firstIndex(of: $1.kind) ?? .max)
        }
        return shelved.map { group in
            CommandPaletteLibraryGroup(
                level: CommandPaletteLibraryLevel(id: group.kind.rawValue, title: group.kind.displayName),
                items: group.results.map { result in
                    let opensPlace = result.startReference != nil
                        && ![.devotional, .plan, .quiz, .book, .dictionary].contains(result.kind)
                    return CommandPaletteItem(
                        id: "result:\(result.id)",
                        group: .results,
                        title: result.title,
                        subtitle: result.snippet,
                        detail: abbreviations[result.moduleID] ?? result.moduleName,
                        systemImage: Self.paletteIcon(for: result.kind),
                        opensPlaces: opensPlace,
                        perform: { placement in go(to: .searchResult(result, placement: placement)) }
                    )
                },
                // Scripture from one translation offers the others.
                hasMore: group.hasMore || !group.alsoInTranslationIDs.isEmpty
            )
        }
    }

    /// The main page's matches, shared among the kinds; the palette shows
    /// one of each and more while there is room (CommandPaletteView's fill).
    private static let paletteMainPage = 36
    /// One kind's own page.
    private static let paletteKindPage = 50

    /// Things to open by name, commands, sections and settings.
    fileprivate func paletteNamedItems(decks: [LampPresentationDeck]) -> [CommandPaletteItem] {
        var items: [CommandPaletteItem] = []
        for book in model.modules where book.kind == .book && !model.hiddenModuleIDs.contains(book.id) {
            items.append(CommandPaletteItem(
                id: "book:\(book.id)", group: .open, title: book.name, detail: "Book",
                systemImage: LampLibraryPlace.books.systemImage, perform: { _ in go(to: .book(moduleID: book.id, sectionID: nil)) }
            ))
        }
        items += model.devotionals.map { writing in
            Self.writingItem(writing, open: openWriting)
        }
        for deck in decks {
            items.append(CommandPaletteItem(
                id: "deck:\(deck.id)", group: .open, title: deck.title, detail: "Deck",
                systemImage: LampLibraryPlace.decks.systemImage, perform: { _ in go(to: .deck(deck.id)) }
            ))
        }
        for plan in model.plans {
            items.append(CommandPaletteItem(
                id: "plan:\(plan.id)", group: .open, title: plan.name, detail: "Reading plan",
                systemImage: LampLibraryPlace.plans.systemImage, perform: { _ in go(to: .plan(plan.id)) }
            ))
        }
        for quiz in model.quizModules {
            items.append(CommandPaletteItem(
                id: "quiz:\(quiz.id)", group: .open, title: quiz.name, detail: "Quiz",
                systemImage: LampLibraryPlace.quizzes.systemImage, perform: { _ in go(to: .quiz(quiz.id)) }
            ))
        }
        items += paletteCommands()
        for place in LibrarySection.groups(aiEnabled: aiFeaturesEnabled).flatMap(\.places) {
            guard let section = LibrarySection(place: place) else { continue }
            items.append(CommandPaletteItem(
                id: "section:\(section.rawValue)", group: .sections, title: place.displayName,
                systemImage: place.systemImage, keywords: place == .decks ? ["Presentations"] : [],
                perform: { _ in go(to: .section(section)) }
            ))
        }
        for section in ReaderSettingsSection.allCases {
            items.append(CommandPaletteItem(
                id: "settings:\(section.rawValue)", group: .settings, title: "Settings › \(section.title)",
                systemImage: section.systemImage, keywords: section.paletteKeywords,
                perform: { _ in go(to: .settings(section)) }
            ))
        }
        return items
    }

    /// What the menus would read of this window's place and study pane.
    private var menuContext: LampMenuContext {
        var context = LampMenuContext()
        context.window = .library
        context.place = place
        context.aiEnabled = aiFeaturesEnabled
        context.study = studyPane.study
        context.isStudyColumnOpen = studyPane.isOpen
        return context
    }

    /// That and the translations, for the names of the palette's commands.
    private var paletteMenuContext: LampMenuContext {
        var context = menuContext
        context.translations = LampMenuBar.translations(model.menuTranslations(), current: nil, recent: [], limit: .max)
        return context
    }

    /// The menus' commands, each named as its row there is.
    private func paletteCommands() -> [CommandPaletteItem] {
        let menu = LampMenuBar.rows(paletteMenuContext)
        let isReading = place == .reader
        var items: [CommandPaletteItem?] = [
            CommandPaletteItem(
                id: "command:new-writing", row: menu["file.newWriting"],
                systemImage: "square.and.pencil", keywords: ["Write", "Devotional", "Note"],
                perform: { _ in startNewWriting() }
            ),
            CommandPaletteItem(
                id: "command:new-deck", row: menu["file.newDeck"],
                systemImage: "rectangle.stack.badge.plus", keywords: ["Slides", "Slide Studio"],
                perform: { _ in openWindow(id: "slide-studio", value: SlideStudioRequest(newDeckID: UUID().uuidString)) }
            ),
            CommandPaletteItem(
                id: "command:new-tab", row: menu["file.newTab"], detail: "Reader",
                systemImage: "plus.square.on.square", perform: { _ in presentNewReaderTabChooser() }
            ),
            CommandPaletteItem(
                id: "command:new-window", row: menu["file.newWindow"],
                systemImage: "macwindow.badge.plus", perform: { _ in openWindow(id: "reader") }
            ),
            CommandPaletteItem(
                id: "command:install", row: menu["file.installModule"],
                systemImage: "square.and.arrow.down", keywords: ["Add Translation", "Import Module"],
                perform: { _ in showingImporter = true }
            ),
            CommandPaletteItem(
                id: "command:import-study-data", row: menu["file.importStudyData"],
                systemImage: "tray.and.arrow.down", perform: { _ in showingStudyDataImporter = true }
            ),
        ]
        items += CommandPaletteItem.history(
            .init(previous: workspace.canGoBackInHistory, next: workspace.canGoForwardInHistory)
        ) { go(to: .history(forward: $0)) }
        items += [
            CommandPaletteItem(
                id: "command:study-tools", row: menu["view.studyTools"],
                systemImage: "sidebar.trailing",
                perform: { _ in
                    readerSidebar = isReading && readerSidebar == .study ? nil : .study
                    select(.reader)
                }
            ),
        ]
        for (tool, image) in [
            (LampStudyPane.Tool.commentary, "text.book.closed"), (.verse, "text.quote"),
            (.notes, "note.text"), (.lexicon, "character.book.closed"),
        ] {
            items.append(CommandPaletteItem(
                id: "command:study-\(tool.rawValue)", row: menu["study.tool.\(tool.rawValue)"],
                detail: "Study tools", systemImage: image, keywords: ["Study Tools"],
                perform: { _ in go(to: .study(.tool(tool))) }
            ))
        }
        // The menus have no such row with AI features off: nothing in Lamp
        // mentions a chat then.
        items.append(CommandPaletteItem(
            id: "command:reader-chat", row: menu["view.readerChat"],
            systemImage: "bubble.left.and.bubble.right", keywords: ["AI", "Ask", "Chat"],
            perform: { _ in
                readerSidebar = isReading && readerSidebar == .chat ? .study : .chat
                select(.reader)
            }
        ))
        for translation in model.translations {
            items.append(CommandPaletteItem.translation(
                id: translation.id, abbreviation: translation.abbreviation,
                row: menu["passage.translation.\(translation.id)"], workspace: workspace,
                showReader: { select(.reader) }
            ))
        }
        return items.compactMap { $0 }
    }

    /// Before anything is typed: where you were, what you searched for, the
    /// books you are reading and the writing you were last in.
    fileprivate func paletteRecentItems() -> [CommandPaletteItem] {
        var items: [CommandPaletteItem] = []
        for (index, location) in workspace.recentLocations.prefix(5).enumerated() {
            items.append(CommandPaletteItem(
                // By its place in the list: a passage can be there twice.
                id: "recent:\(index)",
                group: .recent, title: model.passageName(location), systemImage: "clock.arrow.circlepath",
                opensPlaces: true, perform: { placement in go(to: .location(location, placement: placement)) }
            ))
        }
        let history = LampSearchHistoryMigration.history(
            from: UserDefaults.standard.data(forKey: "search.history") ?? Data()
        )
        for entry in history.entries.prefix(3) {
            let words = entry.strongsKey ?? entry.query
            items.append(CommandPaletteItem(
                id: "recent-search:\(entry.id)", group: .recent, title: "Search for “\(words)”",
                systemImage: LampLibraryPlace.search.systemImage, perform: { _ in go(to: .search(words)) }
            ))
        }
        let positions = LampBookReadingStateStore().positions()
        let reading = positions.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(2)
        for (moduleID, position) in reading {
            guard let book = model.modules.first(where: { $0.id == moduleID }) else { continue }
            items.append(CommandPaletteItem(
                id: "recent-book:\(moduleID)", group: .recent, title: book.name, detail: "Continue reading",
                systemImage: LampLibraryPlace.books.systemImage,
                perform: { _ in go(to: .book(moduleID: moduleID, sectionID: position.sectionID)) }
            ))
        }
        let writings = model.devotionals
            .filter(\.isEditable)
            .sorted { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }
            .prefix(2)
        items += writings.map { Self.writingItem($0, recent: true, open: openWriting) }
        return items
    }

    private static func paletteIcon(for kind: LampModuleKind) -> String {
        switch kind {
        case .translation: "book"
        case .dictionary: "character.book.closed"
        case .commentary: "text.book.closed"
        case .book: LampLibraryPlace.books.systemImage
        case .devotional: LampLibraryPlace.writing.systemImage
        case .notes: "note.text"
        case .plan: LampLibraryPlace.plans.systemImage
        case .highlights: "highlighter"
        case .quiz: LampLibraryPlace.quizzes.systemImage
        default: "doc.text"
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// Lamp's open windows, each with its command object (`Host`): what the menu
/// bar reads of the window in front, and where a command for the library goes.
@MainActor
enum CommandPaletteWindows {
    static let registry = Registry()

    static func frontmostLibrary() -> NSWindow? { registry.frontmostLibrary()?.window }

    static func frontmostHost() -> Host? { registry.frontmostLibrary() }

    static func send(_ command: PendingLibraryCommands.Command, openLibrary: () -> Void) {
        registry.send(command, openLibrary: openLibrary)
    }

    /// As the system's Close does, which is off where this returns false: on
    /// a sheet, or a window without a close button.
    static func closeKeyWindow() -> Bool {
        let action = #selector(NSWindow.performClose(_:))
        let row = NSMenuItem(title: "Close", action: action, keyEquivalent: "")
        guard let target = NSApp.target(forAction: action, to: nil, from: row),
              (target as? NSMenuItemValidation)?.validateMenuItem(row) != false else { return false }
        return NSApp.sendAction(action, to: target, from: row)
    }

    /// One window's command object: what it tells the menu bar. Its window
    /// writes to it and a menu row reads it, and only the rows that read a
    /// property are drawn again when it changes. It holds no closures: a
    /// command goes to the library by `send`, and a step to the window in
    /// front by `Registry.step`.
    @MainActor @Observable final class Host {
        let kind: LampMenuContext.Window
        @ObservationIgnored fileprivate(set) weak var window: NSWindow?
        weak var pane: StudyPaneState?
        /// The Reader's tabs in a library window, whose notes quitting saves.
        @ObservationIgnored weak var readers: ReaderTabPool?
        /// The library window's own link between its reader and study pane.
        weak var scrollLink: ReaderScrollLink?
        /// The place a library window shows.
        var place: LampLibraryPlace?
        /// The verse chosen in its Reader, and what was pinned in its panes
        /// before, the last first (`SaysStudy`).
        var selectedVerse = LampMenuContext.SelectedVerse.none
        var recentPins: [RecentPin] = []
        /// What Passage lists for its Reader to read in (`SaysTranslations`),
        /// and whether that can be read aloud.
        var translations: [LampMenuContext.Group] = []
        var canReadAloud = false
        /// Whether that can have another column beside it, and swap its two.
        var companions = Companions()

        struct Companions: Equatable {
            var canAdd = false
            var canSwap = false
        }

        struct RecentPin: Equatable {
            let item: LampPinnedItem
            /// With the module it is from.
            let title: String
        }

        /// What Go's step pair moves by in the window, and whether it can
        /// each way. Then the same of its Bible books, where it has any.
        struct Steps: Equatable {
            let kind: LampMenuContext.Step
            let ends: LampMenuContext.Ends
            let bibleBooks: LampMenuContext.Ends

            init(_ kind: LampMenuContext.Step, _ ends: LampMenuContext.Ends, bibleBooks: LampMenuContext.Ends = .init()) {
                self.kind = kind
                self.ends = ends
                self.bibleBooks = bibleBooks
            }
        }

        /// What Go asks of the view that takes the steps, Window of the bar
        /// whose tabs are on screen and View of the text there.
        enum Step: Equatable {
            case pair(forward: Bool)
            case bibleBook(forward: Bool)
            case exitPlan
            case tab(forward: Bool)
            /// A change to the text on screen, asked by View.
            case text(LampTextAppearance.Change)
            /// Asked of the view that has what is being written (`TakesSave`).
            case save
            /// A row of the Writing menu, or one of View's for a writing's
            /// panes, by its id (`WritingEditorChrome.OffersWriting`).
            case writing(String)
        }

        /// Asks a window to close its tab in front, or its palette or passage
        /// field, or to stay open for a note, and has the answer.
        @MainActor final class CloseTab {
            var isDone = false
        }

        /// What the views in a window offer the menus, the last to come last.
        /// As one place gives way to another both can offer, and the one
        /// going can still speak, or be the one shown again before it has
        /// said that it was gone.
        struct Offers<Offer> {
            private var offers: [(view: UUID, offer: Offer)] = []
            var last: (view: UUID, offer: Offer)? { offers.last }

            /// Takes what `view` offers now, nil for nothing, and gives what
            /// the menus show.
            mutating func take(_ offer: Offer?, from view: UUID) -> Offer? {
                let index = offers.firstIndex { $0.view == view }
                switch (offer, index) {
                case (let offer?, let index?): offers[index].offer = offer
                case (let offer?, nil): offers.append((view, offer))
                case (nil, let index?): offers.remove(at: index)
                case (nil, nil): break
                }
                return last?.offer
            }
        }

        /// A passage the Reader has left, by its name in the history.
        struct Visit: Equatable {
            let location: ReaderLocation
            let title: String
        }

        /// Whether the Reader in a library window can go back and forward,
        /// and the passages behind it, the last first (`SaysReadingHistory`).
        var history = LampMenuContext.Ends()
        var visits: [Visit] = []

        /// As the view that takes the steps last said (`TakesSteps`).
        private(set) var steps: Steps?
        /// Duplicate Tab changes only at the boundary of plan mode.
        private(set) var inPlan = false
        @ObservationIgnored private var stepOffers = Offers<Steps>()

        /// The tabs on screen, as `StepsTabs` last said for their bar.
        private(set) var tabs: LampMenuContext.Tabs?
        @ObservationIgnored private var tabBars = Offers<LampMenuContext.Tabs>()

        init(kind: LampMenuContext.Window) { self.kind = kind }

        func publish(_ steps: Steps?, by view: UUID) {
            let steps = stepOffers.take(steps, from: view)
            // Set only when it differs: a set of an equal value still draws
            // the rows that read it.
            if self.steps != steps { self.steps = steps }
            let plan = steps?.kind == .planReading
            if inPlan != plan { inPlan = plan }
        }

        func isStepped(by view: UUID) -> Bool { stepOffers.last?.view == view }

        /// The article, book section or writing on screen, where it can be
        /// pinned, as the view that shows it last said (`OffersPin`).
        private(set) var pinnable: LampPinnedItem?
        /// What that view shows, though it can't be pinned as it is.
        private(set) var itemInFront: LampPinnedItem.ID?
        @ObservationIgnored private var pinOffers =
            Offers<(item: LampPinnedItem?, shown: LampPinnedItem.ID, place: PlaceCommands?)>()

        /// `pinnable`, unless its place has just been left for another.
        var pinToTake: LampPinnedItem? { pinOffers.last?.offer.place?.areTaken == false ? nil : pinnable }

        func publishPin(
            _ item: LampPinnedItem?, shown: LampPinnedItem.ID? = nil, in place: PlaceCommands? = nil, by view: UUID
        ) {
            let front = pinOffers.take((shown ?? item?.id).map { (item, $0, place) }, from: view)
            if pinnable != front?.item { pinnable = front?.item }
            if itemInFront != front?.shown { itemInFront = front?.shown }
        }

        /// The text on screen, where it has a size of its own to set, as the
        /// view that shows it last said (`OffersText`).
        private(set) var text: LampTextAppearance?
        @ObservationIgnored private var textOffers = Offers<LampTextAppearance>()

        func publishText(_ text: LampTextAppearance?, by view: UUID) {
            let text = textOffers.take(text, from: view)
            if self.text != text { self.text = text }
        }

        func hasText(of view: UUID) -> Bool { textOffers.last?.view == view }

        func publishTabs(_ tabs: LampMenuContext.Tabs?, by bar: UUID) {
            let tabs = tabBars.take(tabs, from: bar)
            if self.tabs != tabs { self.tabs = tabs }
        }

        func hasTabs(of bar: UUID) -> Bool { tabBars.last?.view == bar }

        /// Whether what is being written here can be saved, as `TakesSave` says.
        private(set) var canSave = false
        /// The views with something to save, the last to come last.
        @ObservationIgnored private var savers: [UUID] = []

        func publishSave(_ canSave: Bool, by view: UUID) {
            if !canSave {
                savers.removeAll { $0 == view }
            } else if !savers.contains(view) {
                savers.append(view)
            }
            if self.canSave == savers.isEmpty { self.canSave = !savers.isEmpty }
        }

        /// Of the views that say they can save as Save is chosen, the last to come.
        func saver(among able: Set<UUID>) -> UUID? { savers.last(where: able.contains) }

        /// Has each view that can save now say so. What it last said can be
        /// a moment old, or older where it is hidden.
        @MainActor final class CanSave {
            var views: Set<UUID> = []
        }

        /// The toolbar of the writing being edited here, whose state the
        /// menus read, and otherwise the writing being read.
        private(set) weak var editor: WritingEditorChrome?
        private(set) var writingRead: LampMenuContext.Writing?
        /// The view that shows it, for the same reason as the others.
        @ObservationIgnored private var writingOffer: UUID?

        func publishWriting(editedIn editor: WritingEditorChrome? = nil, read: LampMenuContext.Writing? = nil, by view: UUID) {
            guard editor != nil || read != nil || writingOffer == view else { return }
            writingOffer = editor == nil && read == nil ? nil : view
            if self.editor !== editor { self.editor = editor }
            if writingRead != read { writingRead = read }
        }

        func hasWriting(of view: UUID) -> Bool { writingOffer == view }

        /// The writing in front, with those `parts` of what its editor says.
        func writing(_ parts: WritingEditorChrome.MenuParts = .all) -> LampMenuContext.Writing? {
            writingRead ?? editor?.menuWriting(parts)
        }

        /// The plan its Reader is in, whether or not the Reader shows (`SaysPlanReading`).
        var planReading: PlanReading?

        struct PlanReading: Equatable {
            let planID: String
            let day: Int
            let year: Int
            let readingID: Int

            init(_ mode: PlanReadingMode) {
                (planID, day, year, readingID) = (mode.planID, mode.day, mode.year, mode.activeReadingID)
            }
        }
    }

    @MainActor @Observable final class Registry {
        /// The key window's object, else the frontmost registered window's:
        /// a window with nothing focused in it is still in front, and so is
        /// one behind Settings, which doesn't register.
        private(set) weak var front: Host?
        /// The object of the library window that `send` sends to, whose
        /// history Go lists. Nil with none open.
        private(set) weak var library: Host?
        /// Whether the keys are with a sheet, or a window that doesn't
        /// register: a step in `front` would then happen behind it.
        private(set) var isCovered = false
        /// The window that has the keys, a popover or a sheet included.
        private weak var keyed: NSWindow?
        /// The Readers reading aloud, in any window.
        @ObservationIgnored let readingAloud: ReadingAloud
        /// The editor with the caret, in any window.
        @ObservationIgnored let caret: EditorWithCaret
        /// What the menus list of the library, with any window in front or none.
        @ObservationIgnored let shelf: MenuShelf
        @ObservationIgnored private let hosts = NSMapTable<NSWindow, Host>.weakToWeakObjects()
        @ObservationIgnored private let keyWindow: @MainActor () -> NSWindow?
        /// Front to back, any minimised last.
        @ObservationIgnored private let windows: @MainActor () -> [NSWindow]
        @ObservationIgnored private let notifications: NotificationCenter
        @ObservationIgnored private let now: @MainActor () -> Date
        @ObservationIgnored private let nextTurn: @MainActor (@escaping @MainActor () -> Void) -> Void
        /// Closes the window that has the keys, or says that it can't.
        @ObservationIgnored private let closeKeyWindow: @MainActor () -> Bool
        /// The key press or click being answered.
        @ObservationIgnored private let event: @MainActor () -> NSEvent?
        @ObservationIgnored var beep: @MainActor () -> Void
        @ObservationIgnored private var watches: Set<AnyCancellable> = []
        /// Commands that, finding no library window, had one opened, which
        /// takes them as it registers. Past a few seconds the request is
        /// stale, so a window opened later for another reason doesn't inherit it.
        @ObservationIgnored private var requested: (commands: [PendingLibraryCommands.Command], asked: Date)?
        #if DEBUG || LAMP_MEASURE
        /// How often the bar, and each view in it that follows something,
        /// was drawn, by name.
        @ObservationIgnored var menuRedraws: [String: Int] = [:]
        #endif

        init(
            keyWindow: @escaping @MainActor () -> NSWindow? = { NSApp?.keyWindow },
            windows: @escaping @MainActor () -> [NSWindow] = {
                (NSApp?.orderedWindows ?? []) + (NSApp?.windows ?? []).filter(\.isMiniaturized)
            },
            notifications: NotificationCenter = .default,
            now: @escaping @MainActor () -> Date = { Date() },
            nextTurn: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { work in
                DispatchQueue.main.async { MainActor.assumeIsolated(work) }
            },
            closeKeyWindow: @escaping @MainActor () -> Bool = { CommandPaletteWindows.closeKeyWindow() },
            event: @escaping @MainActor () -> NSEvent? = { NSApp?.currentEvent },
            beep: @escaping @MainActor () -> Void = { NSSound.beep() },
            readingAloud: ReadingAloud? = nil,
            caret: EditorWithCaret? = nil,
            shelf: MenuShelf? = nil
        ) {
            self.readingAloud = readingAloud ?? .shared
            self.caret = caret ?? .shared
            self.shelf = shelf ?? MenuShelf()
            self.closeKeyWindow = closeKeyWindow
            self.event = event
            self.beep = beep
            self.keyWindow = keyWindow
            self.windows = windows
            self.notifications = notifications
            self.now = now
            self.nextTurn = nextTurn
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didChangeOcclusionStateNotification] {
                notifications.publisher(for: name).sink { [weak self] _ in self?.update() }.store(in: &watches)
            }
            // Said while the window is still open, and still key.
            notifications.publisher(for: NSWindow.willCloseNotification)
                .sink { [weak self] in self?.update(closing: $0.object as? NSWindow) }.store(in: &watches)
        }

        func register(_ host: Host, in window: NSWindow?) {
            if let left = host.window, left !== window, hosts.object(forKey: left) === host {
                hosts.removeObject(forKey: left)
            }
            host.window = window
            if let window {
                hosts.setObject(host, forKey: window)
                if host.kind == .library {
                    LibraryWindowClosing.attach(to: window) { [weak self] window in
                        self?.closes(.lampKeepWindow, in: window) != true
                    }
                }
            }
            update()
            guard let window, host.kind == .library, let taken = requested else { return }
            let isFresh = isWindowComing
            requested = nil
            guard isFresh else { return }
            // A turn later, once the receiver is listening.
            nextTurn { [weak self, weak window] in
                guard let self, let window else { return }
                for command in taken.commands { self.post(command, to: window) }
            }
        }

        /// Whether a window was opened for a command and hasn't taken it yet.
        private var isWindowComing: Bool {
            requested.map { now().timeIntervalSince($0.asked) < 5 } ?? false
        }

        /// The Reader's tabs in each library window, the frontmost window first.
        var readers: [(window: NSWindow, tabs: ReaderTabPool)] {
            // A window can be out of the list, as when Lamp is hidden, and has its notes still.
            let listed = windows(), all = (hosts.keyEnumerator().allObjects as? [NSWindow]) ?? []
            return (listed + all.filter { !listed.contains($0) }).compactMap { window in
                hosts.object(forKey: window)?.readers.map { (window, $0) }
            }
        }

        /// Brings a library window forward with a note of one of its tabs in it.
        func show(_ note: NoteDraftKey, in tab: UUID, of window: NSWindow) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            notifications.post(name: .lampShowNote, object: window, userInfo: ["tab": tab, "note": note])
        }

        /// Brings the frontmost library window forward to carry out
        /// `command`, or has `openLibrary` open one, which takes it as it
        /// registers. One window for all: it takes the last palette or place
        /// asked for before then, and Recovery Copies besides, whose copies
        /// may be all there is of what was typed.
        ///
        /// Some window always takes it, so a menu row that sends one is never
        /// disabled. One for a window already open goes by `sendIfOpen`.
        ///
        /// A view in a library window names its own as the one to do it.
        func send(_ command: PendingLibraryCommands.Command, in library: NSWindow? = nil, openLibrary: () -> Void) {
            if let library = libraryComingForward(library, for: command, openLibrary: openLibrary) { post(command, to: library) }
        }

        /// Brings the frontmost library window forward as it is, or has
        /// `openLibrary` open one.
        func showLibrary(openLibrary: () -> Void) {
            _ = libraryComingForward(nil, for: nil, openLibrary: openLibrary)
        }

        private func libraryComingForward(
            _ named: NSWindow?, for command: PendingLibraryCommands.Command?, openLibrary: () -> Void
        ) -> NSWindow? {
            guard let library = named ?? frontmostLibrary()?.window else {
                if !isWindowComing {
                    requested = (command.map { [$0] } ?? [], now())
                    openLibrary()
                } else if let command {
                    requested?.commands.removeAll { $0 == command || ($0 != .recovery && command != .recovery) }
                    requested?.commands.append(command)
                }
                return nil
            }
            if library.isMiniaturized { library.deminiaturize(nil) }
            // A popover of the window's has the keys: they go back to the
            // window, or what is typed next would go to the popover. Not for
            // the passage field, a popover itself, nor from under a sheet,
            // which keeps them.
            let key = keyWindow()
            let hasKeys = host(of: key)?.window === library
                && (key === library || library.attachedSheet != nil || command == .route(.passageField))
            if !hasKeys {
                library.makeKeyAndOrderFront(nil)
                // Nothing says that a window came forward without becoming key.
                update()
            }
            return library
        }

        /// Sends `command` as `send` does where a library window is open, and
        /// drops it where none is: the history it goes through went with the
        /// window. Its menu row can be a moment behind.
        func sendIfOpen(_ command: PendingLibraryCommands.Command) {
            guard frontmostLibrary() != nil else { return }
            send(command) {}
        }

        /// Sends what a row asks of the Reader in front to its own window.
        /// Another window, or another place, can have come to the front since
        /// the row was drawn, and then nothing is sent.
        func sendToReader(_ command: PendingLibraryCommands.Command) {
            guard let window = reader?.window else { return }
            send(command, in: window) {}
        }

        /// Forgets where the Reader has been in the frontmost library window,
        /// which stays where it is: there is nothing in it to see.
        func clearHistory() { sendInPlace(.clearHistory) }

        /// Lets go of the pinned item in that window, which stays where it is
        /// too: its place in the menu says that it has gone.
        func unpin() { sendInPlace(.unpin) }

        private func sendInPlace(_ command: PendingLibraryCommands.Command) {
            guard let library = frontmostLibrary()?.window else { return }
            post(command, to: library)
        }

        private func post(_ command: PendingLibraryCommands.Command, to library: NSWindow) {
            notifications.post(name: .lampLibraryCommand, object: library, userInfo: ["command": command])
        }

        /// The frontmost library window's object, a minimised one included.
        func frontmostLibrary() -> Host? { frontmostLibrary(closing: nil) }

        private func frontmostLibrary(closing: NSWindow?) -> Host? {
            if let key = host(of: keyWindow()), key.kind == .library, key.window !== closing { return key }
            let libraries = windows().filter { $0 !== closing && hosts.object(forKey: $0)?.kind == .library }
            return (libraries.first(where: \.isVisible) ?? libraries.first(where: \.isMiniaturized))
                .flatMap { hosts.object(forKey: $0) }
        }

        /// The object of `window`, or of the window whose sheet or popover it is.
        func host(of window: NSWindow?) -> Host? { owner(of: window)?.host }

        private func owner(of window: NSWindow?) -> (host: Host, bySheet: Bool)? {
            var window = window
            var bySheet = false
            while let next = window {
                if let host = hosts.object(forKey: next) { return (host, bySheet) }
                if next.sheetParent != nil { bySheet = true }
                window = next.sheetParent ?? next.parent
            }
            return nil
        }

        /// Whether the keys are with a sheet of a library window, as things
        /// stand when it is asked.
        var isBehindLibrarySheet: Bool { owner(of: keyWindow()).map { $0.bySheet && $0.host.kind == .library } ?? false }

        /// The window in front, for the rows that act on what it shows: none
        /// while a sheet or a window that doesn't register has the keys.
        var uncovered: Host? { isCovered ? nil : front }

        /// The window in front where that is a library window on its Reader.
        var reader: Host? { uncovered.flatMap { $0.kind == .library && $0.place == .reader ? $0 : nil } }

        /// What Go's steps do now.
        var steps: Host.Steps? { uncovered?.steps }

        /// The tabs that Window's pair steps through now.
        var tabs: LampMenuContext.Tabs? { uncovered?.tabs }

        /// The text that View's rows set now.
        var text: LampTextAppearance? { uncovered?.text }

        /// What Format's rows act on now: the editor with the caret, where
        /// that is in the window in front and the window itself has the keys.
        /// A popover of its can have them instead, with what is typed.
        var formatTarget: LampMenuContext.FormatTarget { formatTarget(in: uncovered) }

        func formatTarget(in host: Host?) -> LampMenuContext.FormatTarget {
            let target = caret.target
            guard let host, target != .none, let window = caret.editor?.window, window === keyed,
                  self.host(of: window) === host else { return .none }
            return target
        }

        func format(_ row: String) {
            guard formatTarget != .none, let editor = caret.editor, editor.window === keyWindow(),
                  editor.formatTarget != .none else { return }
            editor.format(row)
        }

        /// Steps the window in front, by the view that said it could. Each
        /// asks again whether it can, from what it has now.
        func step(_ step: Host.Step) {
            guard !isCovered, let front, let window = front.window else { return }
            var asking: [String: Any] = ["step": step]
            if step == .save {
                let asked = Host.CanSave()
                notifications.post(name: .lampCanSave, object: window, userInfo: ["asked": asked])
                guard let view = front.saver(among: asked.views) else { return }
                asking["view"] = view
            }
            notifications.post(name: .lampStep, object: window, userInfo: asking)
        }

        /// Closes one thing in the window that has the keys: its palette or
        /// passage field, or else the tab in front where it has several, by
        /// its bar as it stands now. Otherwise the window closes, as from a
        /// sheet, a panel or Settings. With no such window nothing does: the
        /// frontmost can be out of sight, in another Space.
        func closeTab() {
            guard !isHeldDown else { return }
            guard let key = keyWindow() else { return beep() }
            // The passage field is a popover, with the keys or about to have them.
            if let owner = owner(of: key), !owner.bySheet, closes(.lampCloseField, in: owner.host.window) { return }
            if hosts.object(forKey: key) != nil, closes(.lampCloseTab, in: key) { return }
            if !closeKeyWindow() { beep() }
        }

        private func closes(_ asking: Notification.Name, in window: NSWindow?) -> Bool {
            let asked = Host.CloseTab()
            notifications.post(name: asking, object: window, userInfo: ["asked": asked])
            return asked.isDone
        }

        /// Whether the key is only being held down, which closes one thing
        /// and not one after another.
        private var isHeldDown: Bool {
            guard let event = event(), event.type == .keyDown else { return false }
            return event.isARepeat
        }

        /// Closes the window that has the keys, or whose popover has them.
        func closeWindow() {
            guard !isHeldDown else { return }
            let key = keyWindow()
            if let owner = owner(of: key), !owner.bySheet, let window = owner.host.window, window !== key {
                window.performClose(nil)
            } else if !closeKeyWindow() {
                beep()
            }
        }

        fileprivate func update(closing: NSWindow? = nil) {
            let keyWindow = keyWindow()
            let owner = owner(of: keyWindow)
            let covered = keyWindow != nil && keyWindow !== closing && owner?.bySheet != false
            if covered != isCovered { isCovered = covered }
            let key = owner?.host
            let found = key?.window === closing ? nil : key
            let host = found ?? windows().first {
                $0 !== closing && $0.isVisible && hosts.object(forKey: $0) != nil
            }.flatMap { hosts.object(forKey: $0) }
            if host !== front { front = host }
            let library = frontmostLibrary(closing: closing)
            if library !== self.library { self.library = library }
            let keyed = keyWindow === closing ? nil : keyWindow
            if keyed !== self.keyed { self.keyed = keyed }
            // The caret never left a window that comes back with it, so its
            // text has nothing to say. A page says that it has it again.
            if let editor = keyed?.firstResponder as? any FormattedEditor, editor.formatTarget != .none { caret.moved(to: editor) }
        }
    }

    /// Asks a library window's view, however the window is closed, whether it
    /// can go (`lampKeepWindow`). The window keeps the delegate SwiftUI gave
    /// it, whose own answer to `windowShouldClose` this comes after: SwiftUI
    /// finds the window for a link or a file by that delegate, and with
    /// another in its place delivers neither.
    @MainActor final class LibraryWindowClosing: NSObject {
        private static var key: UInt8 = 0
        /// The answers already followed by this question, one for each class of delegate.
        private static var hooked: Set<IMP> = []
        private let canClose: (NSWindow) -> Bool
        private var isClear = false

        private init(canClose: @escaping (NSWindow) -> Bool) { self.canClose = canClose }

        static func attach(to window: NSWindow, canClose: @escaping (NSWindow) -> Bool) {
            guard closing(of: window) == nil, let delegate = window.delegate else { return }
            // The class it says it has: while something observes it, its real
            // one is a stand-in that goes when the observer does.
            hook((delegate as? NSObject)?.classForCoder ?? object_getClass(delegate))
            objc_setAssociatedObject(
                window, &key, LibraryWindowClosing(canClose: canClose), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }

        /// Closes a window that has been asked already.
        static func close(_ window: NSWindow) {
            let closing = closing(of: window)
            closing?.isClear = true
            window.performClose(nil)
            closing?.isClear = false
        }

        private static func closing(of window: NSWindow) -> LibraryWindowClosing? {
            objc_getAssociatedObject(window, &key) as? LibraryWindowClosing
        }

        private static func hook(_ delegate: AnyClass?) {
            let selector = #selector(NSWindowDelegate.windowShouldClose(_:))
            let method = class_getInstanceMethod(delegate, selector), own = method.map(method_getImplementation)
            if let own, hooked.contains(own) { return }
            let answer: @convention(block) (AnyObject, NSWindow) -> ObjCBool = { delegate, window in
                typealias Own = @convention(c) (AnyObject, Selector, NSWindow) -> ObjCBool
                // AppKit asks the window itself where its delegate has no answer.
                let asked: AnyObject = own == nil ? window : delegate
                let first = own ?? class_getMethodImplementation(object_getClass(window), selector)
                if own != nil || window.responds(to: selector), let first,
                   !unsafeBitCast(first, to: Own.self)(asked, selector, window).boolValue { return false }
                return MainActor.assumeIsolated {
                    guard let closing = closing(of: window) else { return true }
                    return ObjCBool(closing.isClear || closing.canClose(window))
                }
            }
            let implementation = imp_implementationWithBlock(answer)
            hooked.insert(implementation)
            let types = method.flatMap(method_getTypeEncoding)
                ?? protocol_getMethodDescription(NSWindowDelegate.self, selector, false, true).types.map { UnsafePointer($0) }
            class_replaceMethod(delegate, selector, implementation, types)
        }
    }

    struct Registrar: NSViewRepresentable {
        let host: Host

        final class Probe: NSView {
            var host: Host?
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard let host else { return }
                CommandPaletteWindows.registry.register(host, in: window)
            }
        }

        func makeNSView(context: Context) -> Probe {
            let probe = Probe()
            probe.host = host
            return probe
        }

        func updateNSView(_ probe: Probe, context: Context) {}
    }
}

/// Registers a window other than a library's, so that the menu bar reads it
/// while it is in front. A library window's `LibraryCommandReceiver` does.
struct RegistersWindow: ViewModifier {
    @State private var host: CommandPaletteWindows.Host

    init(_ kind: LampMenuContext.Window) {
        _host = State(initialValue: CommandPaletteWindows.Host(kind: kind))
    }

    func body(content: Content) -> some View {
        content
            .environment(\.commandHost, host)
            .background {
                CommandPaletteWindows.Registrar(host: host)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
    }
}

extension EnvironmentValues {
    /// The command object of the window a view is in, of any kind. A library
    /// window's is `studyPinHost` too, which is nil in the others.
    @Entry var commandHost: CommandPaletteWindows.Host?
}

/// Has Go's step pair move by what this view shows, for as long as `steps`
/// says so and the view is there.
struct TakesSteps: ViewModifier {
    /// Nil while the view shows nothing to step through.
    let steps: CommandPaletteWindows.Host.Steps?
    var stepBook: (_ forward: Bool) -> Void = { _ in }
    var exitPlan: () -> Void = {}
    let step: (_ forward: Bool) -> Void
    @Environment(\.commandHost) private var host
    @Environment(\.isPlaceShown) private var isPlaceShown
    @Environment(\.placeCommands) private var place
    @State private var id = UUID()

    /// None from a place kept out of sight.
    private var offered: CommandPaletteWindows.Host.Steps? { isPlaceShown ? steps : nil }

    func body(content: Content) -> some View {
        content
            .onAppear { host?.publish(offered, by: id) }
            .onChange(of: offered) { _, steps in host?.publish(steps, by: id) }
            .onDisappear { host?.publish(nil, by: id) }
            .onReceive(NotificationCenter.default.publisher(for: .lampStep)) { note in
                guard let host, let window = note.object as? NSWindow, window === host.window, host.isStepped(by: id),
                      place?.areTaken != false,
                      let asked = note.userInfo?["step"] as? CommandPaletteWindows.Host.Step else { return }
                switch asked {
                case .pair(let forward): step(forward)
                case .bibleBook(let forward): stepBook(forward)
                case .exitPlan: exitPlan()
                case .tab, .text, .save, .writing: break
                }
            }
    }
}

/// Has Window's tab pair, and ⌃⇥ and ⌃⇧⇥, step the tabs of the bar this is
/// on, and Close Tab close the one in front, for as long as the bar is there
/// and enabled: the Reader's stays, out of sight and disabled, behind the
/// library's other places.
struct StepsTabs: ViewModifier {
    let tabs: LampMenuContext.Tabs
    let step: (_ forward: Bool) -> Void
    /// Closes the tab in front, or says that there is only the one. Asked of
    /// the tabs themselves: one can open or close after the last drawing.
    let close: () -> Bool
    @Environment(\.commandHost) private var host
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.placeCommands) private var place
    @State private var id = UUID()

    func body(content: Content) -> some View {
        let shown = isEnabled ? tabs : nil
        content
            .background { TabKeys(step: { if place?.areTaken != false { step($0) } }) }
            .onAppear { host?.publishTabs(shown, by: id) }
            .onChange(of: shown) { _, shown in host?.publishTabs(shown, by: id) }
            .onDisappear { host?.publishTabs(nil, by: id) }
            .onReceive(NotificationCenter.default.publisher(for: .lampStep)) { note in
                guard let host, let window = note.object as? NSWindow, window === host.window, host.hasTabs(of: id),
                      place?.areTaken != false,
                      case .tab(let forward) = note.userInfo?["step"] as? CommandPaletteWindows.Host.Step else { return }
                step(forward)
            }
            .onReceive(NotificationCenter.default.publisher(for: .lampCloseTab)) { note in
                guard let host, let window = note.object as? NSWindow, window === host.window, host.hasTabs(of: id),
                      place?.areTaken != false,
                      let asked = note.userInfo?["asked"] as? CommandPaletteWindows.Host.CloseTab else { return }
                asked.isDone = close()
            }
    }
}

/// Has File's Save, the only ⌘S there is, save what is written in this view,
/// for as long as there is something to save and the view can be used. Out of
/// sight behind another place, or while its editor is covered, it is disabled.
struct TakesSave: ViewModifier {
    private let canSaveAsDrawn: Bool
    /// The same, asked again as Save is chosen.
    private let canSave: () -> Bool
    private let save: () -> Void
    @Environment(\.commandHost) private var host
    @Environment(\.isEnabled) private var isEnabled
    @State private var id = UUID()

    init(canSave: @escaping @autoclosure () -> Bool, save: @escaping () -> Void) {
        canSaveAsDrawn = canSave()
        self.canSave = canSave
        self.save = save
    }

    func body(content: Content) -> some View {
        let offered = canSaveAsDrawn && isEnabled
        content
            .onChange(of: offered, initial: true) { _, offered in host?.publishSave(offered, by: id) }
            .onDisappear { host?.publishSave(false, by: id) }
            .onReceive(NotificationCenter.default.publisher(for: .lampCanSave)) { note in
                guard isEnabled, let window = note.object as? NSWindow, window === host?.window, canSave() else { return }
                (note.userInfo?["asked"] as? CommandPaletteWindows.Host.CanSave)?.views.insert(id)
            }
            .onReceive(NotificationCenter.default.publisher(for: .lampStep)) { note in
                guard let window = note.object as? NSWindow, window === host?.window, note.userInfo?["view"] as? UUID == id,
                      case .save = note.userInfo?["step"] as? CommandPaletteWindows.Host.Step else { return }
                save()
            }
    }
}

/// Tells the menus which of a plan's readings a library window's Reader is on.
struct SaysPlanReading: ViewModifier {
    let mode: PlanReadingMode?
    @Environment(\.commandHost) private var host

    func body(content: Content) -> some View {
        content.onChange(of: mode.map(CommandPaletteWindows.Host.PlanReading.init), initial: true) { _, reading in
            host?.planReading = reading
        }
    }
}

/// Tells the menus where the Reader in a library window has been.
struct SaysReadingHistory: ViewModifier {
    let ends: LampMenuContext.Ends
    /// Those it can go back through, the last first.
    let passages: [ReaderLocation]
    /// Watched, since a book's new name changes nothing else given here.
    @ObservedObject var model: LibraryModel
    @Environment(\.commandHost) private var host

    /// All that a passage's name comes from. Naming them at every drawing of
    /// the window would look through the library for each.
    private struct Named: Equatable {
        let passages: [ReaderLocation]
        let modules: [LampInstalledModule]
        let books: [String: [Int: String]]
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: ends, initial: true) { _, ends in host?.history = ends }
            .onChange(
                of: Named(passages: passages, modules: model.modules, books: model.translationBookNames), initial: true
            ) { _, named in
                let visits = named.passages.map { CommandPaletteWindows.Host.Visit(location: $0, title: model.passageName($0)) }
                if host?.visits != visits { host?.visits = visits }
            }
    }
}

/// Offers the menus what this view shows as something to pin beside the
/// Reader, for as long as the view is there.
struct OffersPin: ViewModifier {
    /// Nil where it can't be pinned.
    let item: LampPinnedItem?
    /// What is shown all the same.
    var shown: LampPinnedItem.ID?
    @Environment(\.placeCommands) private var place
    @Environment(\.commandHost) private var host
    @Environment(\.isPlaceShown) private var isPlaceShown
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear(perform: publish)
            .onChange(of: item) { _, _ in publish() }
            .onChange(of: shown) { _, _ in publish() }
            .onChange(of: isPlaceShown) { _, _ in publish() }
            .onDisappear { host?.publishPin(nil, by: id) }
    }

    /// Nothing from a place kept out of sight.
    private func publish() {
        host?.publishPin(isPlaceShown ? item : nil, shown: isPlaceShown ? shown : nil, in: place, by: id)
    }
}

/// Tells the menus which verse is chosen in a library window's Reader, and
/// what else has been pinned beside it.
struct SaysStudy: ViewModifier {
    let verse: Int?
    let pane: StudyPaneState
    /// Watched, since a note saved, a module renamed or another chosen for
    /// notes in another window changes nothing else given here.
    @ObservedObject var model: LibraryModel
    @Environment(\.commandHost) private var host
    @State private var pins: [LampPinnedItem] = []

    /// All that the list and its titles come from.
    private struct Named: Equatable {
        let pins: [LampPinnedItem]
        let current: LampPinnedItem?
        let modules: [LampInstalledModule]
    }

    /// As the reader's own menu names the row: by the notes module chosen there.
    private var selected: LampMenuContext.SelectedVerse {
        guard let verse else { return .none }
        return pane.hasNoteInTarget(verse, in: model) ? .withNote : .withoutNote
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: selected, initial: true) { _, selected in host?.selectedVerse = selected }
            .onChange(of: ObjectIdentifier(pane), initial: true) { _, _ in pins = pane.recentPins.entries }
            .onReceive(NotificationCenter.default.publisher(for: LampRecentPins.didChange)) { _ in
                pins = pane.recentPins.entries
            }
            .onChange(of: Named(pins: pins, current: pane.study.pinned, modules: model.modules), initial: true) { _, named in
                let recent = StudyPinControl.otherPins(named.pins, current: named.current).map {
                    CommandPaletteWindows.Host.RecentPin(item: $0, title: StudyPinControl.title($0, modules: named.modules))
                }
                if host?.recentPins != recent { host?.recentPins = recent }
            }
    }
}

/// Tells the menus which translations a library window's Reader can read in,
/// what it can do with its columns, and whether it can be read aloud.
struct SaysTranslations: ViewModifier {
    let current: String?
    let canReadAloud: Bool
    let companions: CommandPaletteWindows.Host.Companions
    /// Watched, since a translation installed or hidden changes nothing else given here.
    @ObservedObject var model: LibraryModel
    @Environment(\.commandHost) private var host
    /// Those read in this window, in any tab, the last first.
    @State private var recent: [String] = []

    private struct Named: Equatable {
        let modules: [LampInstalledModule]
        let hidden: Set<String>
        let current: String?
        let recent: [String]
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: current, initial: true) { _, current in
                guard let current else { return }
                recent = [current] + recent.filter { !LampExactID.same($0, current) }
            }
            .onChange(of: Named(modules: model.modules, hidden: model.hiddenModuleIDs, current: current, recent: recent), initial: true) {
                let shown = LampMenuBar.translations(model.menuTranslations(with: current), current: current, recent: recent)
                if host?.translations != shown { host?.translations = shown }
            }
            .onChange(of: canReadAloud, initial: true) { _, canReadAloud in host?.canReadAloud = canReadAloud }
            .onChange(of: companions, initial: true) { _, companions in host?.companions = companions }
    }
}

extension LibraryModel {
    /// The translations as the menus name them, in the order and under the
    /// languages every list of them has. One being read is there though it is
    /// hidden from those.
    func menuTranslations(with current: String? = nil) -> [LampMenuBar.Translation] {
        var listed = translations
        if let current, !listed.contains(where: { LampExactID.same($0.id, current) }) {
            listed += modules.filter { $0.kind == .translation && LampExactID.same($0.id, current) }
        }
        return TranslationGroups.of(listed).flatMap { language in
            language.parts.flatMap(\.items).map {
                LampMenuBar.Translation(id: $0.id, name: $0.name, abbreviation: $0.abbreviation, language: language.title)
            }
        }
    }
}

/// One window's requests, in order, until its interface is there. Repeated
/// opens coalesce, two toggles cancel and the last of several routes is the
/// one followed.
///
/// Behind a sheet, recovery, a sheet itself, waits for it to close. The rest
/// are dropped. A route followed now would take the sheet away with whatever
/// was typed in it, and followed once the sheet closes, it could move the
/// reader long after it was asked for. The palette would open under the
/// sheet, which would take what is typed for it. All beep.
struct PendingLibraryCommands {
    enum Command: Equatable {
        case showPalette(CommandPaletteScope)
        static let palette = Self.showPalette(.everything)
        case recovery, clearHistory, unpin
        case route(LibraryRoute)

        var opensSheet: Bool {
            switch self {
            case .recovery, .route(.newReadingPlan), .route(.installModule), .route(.importStudyData): true
            default: false
            }
        }

        var isPalette: Bool { if case .showPalette = self { true } else { false } }
        var isRoute: Bool { if case .route = self { true } else { false } }
    }
    private var pending: [Command] = []

    mutating func request(_ command: Command, sheetAttached: Bool = false, beep: () -> Void = {}) {
        if sheetAttached { beep() }
        if sheetAttached && command != .recovery { return }
        let togglesOff = command == .palette && pending.last(where: { $0 != .clearHistory && $0 != .unpin }) == .palette
        pending.removeAll {
            $0 == command || ($0.isRoute && command.isRoute) || ($0.isPalette && command.isPalette)
        }
        if !togglesOff { pending.append(command) }
    }

    mutating func takeReady(interfaceMounted: Bool, sheetAttached: Bool, beep: () -> Void = {}) -> [Command] {
        guard interfaceMounted else { return [] }
        var ready: [Command] = []
        var isBehindSheet = sheetAttached
        var isDropped = false
        var waitsForSheet = false
        for command in pending {
            if isBehindSheet {
                if command == .recovery { waitsForSheet = true } else { isDropped = true }
            } else {
                ready.append(command)
                isBehindSheet = command.opensSheet
            }
        }
        pending = waitsForSheet ? [.recovery] : []
        if isDropped { beep() }
        return ready
    }
}

/// Only the library window named by the command responds.
struct LibraryCommandReceiver: ViewModifier {
    let interfaceMounted: Bool
    @Binding var showingRecoveryCopies: Bool
    let pane: StudyPaneState
    let readers: ReaderTabPool?
    var scrollLink: ReaderScrollLink?
    @Binding var paletteScope: CommandPaletteScope?
    let place: LampLibraryPlace?
    let go: (LibraryRoute) -> Void
    /// Says whether it was open.
    let closePassageField: () -> Bool
    /// Says whether the window stays open for now, for a note in it.
    let keepWindow: (NSWindow) -> Bool
    let showNote: (_ tab: UUID, NoteDraftKey) -> Void
    let clearHistory: () -> Void
    @Binding var isMakingPlan: Bool
    @Binding var showingImporter: Bool
    @Binding var showingStudyDataImporter: Bool

    private var openingSheet: Bool {
        isMakingPlan || showingImporter || showingStudyDataImporter || isShowingKeyboardChanges
    }

    var beep: () -> Void = { NSSound.beep() }
    @Environment(\.isShowingKeyboardChanges) private var isShowingKeyboardChanges
    @State private var host = CommandPaletteWindows.Host(kind: .library)
    @State private var pending = PendingLibraryCommands()

    func body(content: Content) -> some View {
        content
            .background {
                CommandPaletteWindows.Registrar(host: host)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .environment(\.studyPinHost, host)
            .environment(\.commandHost, host)
            .onChange(of: ObjectIdentifier(pane), initial: true) { _, _ in
                host.pane = pane
                host.readers = readers
                // The window's one, for every tab: a set would draw its row again.
                if host.scrollLink !== scrollLink { host.scrollLink = scrollLink }
            }
            .onChange(of: place, initial: true) { _, place in host.place = place }
            .onChange(of: openingSheet) { _, opening in
                if !opening { presentReadyCommands() }
            }
            .onChange(of: interfaceMounted) { _, _ in presentReadyCommands() }
            .onReceive(NotificationCenter.default.publisher(for: .lampLibraryCommand)) { note in
                guard let command = note.userInfo?["command"] as? PendingLibraryCommands.Command else { return }
                receive(command, from: note)
            }
            .onReceive(NotificationCenter.default.publisher(for: .lampCloseField)) { note in
                guard let window = note.object as? NSWindow, window === host.window,
                      let asked = note.userInfo?["asked"] as? CommandPaletteWindows.Host.CloseTab else { return }
                if paletteScope != nil {
                    paletteScope = nil
                    asked.isDone = true
                } else {
                    asked.isDone = closePassageField()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .lampKeepWindow)) { note in
                guard let window = note.object as? NSWindow, window === host.window,
                      let asked = note.userInfo?["asked"] as? CommandPaletteWindows.Host.CloseTab else { return }
                asked.isDone = keepWindow(window)
            }
            .onReceive(NotificationCenter.default.publisher(for: .lampShowNote)) { asked in
                guard let window = asked.object as? NSWindow, window === host.window,
                      let tab = asked.userInfo?["tab"] as? UUID,
                      let note = asked.userInfo?["note"] as? NoteDraftKey else { return }
                showNote(tab, note)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { note in
                guard let window = note.object as? NSWindow, window === host.window else { return }
                // Let AppKit detach the old sheet before checking for another.
                DispatchQueue.main.async { presentReadyCommands() }
            }
    }

    private func receive(_ command: PendingLibraryCommands.Command, from note: Notification) {
        guard let target = note.object as? NSWindow, target === host.window else { return }
        if command == .recovery && showingRecoveryCopies { return }
        pending.request(command, sheetAttached: hasSheet(target), beep: beep)
        presentReadyCommands()
    }

    /// Whether `window` has a sheet, or is about to: a sheet attaches some
    /// turns after it is asked for.
    private func hasSheet(_ window: NSWindow) -> Bool {
        showingRecoveryCopies || openingSheet || window.attachedSheet != nil
    }

    private func presentReadyCommands() {
        guard let window = host.window else { return }
        for command in pending.takeReady(
            interfaceMounted: interfaceMounted, sheetAttached: hasSheet(window), beep: beep
        ) {
            switch command {
            case .showPalette(let scope):
                // A popover, which would keep the keys from the palette.
                _ = closePassageField()
                paletteScope = scope == .everything && paletteScope == scope ? nil : scope
            case .recovery: showingRecoveryCopies = true
            case .clearHistory: clearHistory()
            case .unpin: pane.unpin()
            case .route(let route):
                paletteScope = nil
                go(route)
            }
        }
    }
}

/// When a library window syncs: as it opens, every six seconds if this Mac
/// has done something to publish, and every thirty if another device has.
///
/// Its own modifier, the one place in the window that watches sync. Watched
/// by the window itself, each word a pass reports (preparing, syncing,
/// done, and what it found) drew the whole window again, the reader
/// rebuilding each paragraph's text, though the window shows none of them.
struct LibrarySyncSchedule: ViewModifier {
    @EnvironmentObject private var model: LibraryModel
    @EnvironmentObject private var syncController: LibrarySyncController

    func body(content: Content) -> some View {
        content
            .task {
                await syncController.readRescueNotices(library: model.library)
                syncController.readKeptPresentations(library: model.library)
                // With sync off, launch can still make installed modules editable.
                if await syncController.syncAutomaticallyIfNeeded(library: model.library) {
                    model.refresh(quiet: true)
                }
            }
            // Publishing what is done here, without being asked for it. Checking
            // costs a couple of aggregates and a small blob, and only a change
            // since the last pass starts one — so this is quiet while nothing is
            // happening, and a few seconds behind a tick when something is.
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(6))
                    guard !Task.isCancelled else { return }
                    await model.syncLocalWorkIfAppeared(using: syncController)
                }
            }
            // And taking in what another device has done. Less often than the
            // local check, because this one asks the server rather than this
            // Mac's own database.
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    guard !Task.isCancelled else { return }
                    if await syncController.syncRemoteChangesIfAny(library: model.library) {
                        model.refresh(quiet: true)
                    }
                }
            }
    }
}

extension LibraryModel {
    func syncLocalWorkIfAppeared(using controller: LibrarySyncController) async {
        if await controller.syncLocalWorkIfAppeared(library: library) {
            await refresh(quiet: true).value
        }
    }
}

/// The presentations sync kept another file beside, all in one notice. The
/// status line says what the last pass did, and the next pass, seconds later,
/// writes over it.
struct KeptPresentationsBanner: View {
    @EnvironmentObject private var model: LibraryModel
    @EnvironmentObject private var syncController: LibrarySyncController

    var body: some View {
        let kept = syncController.keptPresentations
        if !kept.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "doc.on.doc")
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: LampKeptPresentations.message(kept))
                        .wrapsAsANotice()
                    Text(verbatim: LampKeptPresentations.files(kept))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .wrapsAsANotice()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Dismiss") { syncController.dismissKeptPresentations(kept, library: model.library) }
            }
            .font(.callout)
            .padding(12)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}

/// A rescue belongs to this Mac even when the next launch has sync turned off.
struct RescueNoticeBanner: View {
    @EnvironmentObject private var model: LibraryModel
    @EnvironmentObject private var syncController: LibrarySyncController
    let showNote: (Int) -> Void
    let showWriting: (String) -> Void

    static func message(_ notice: LampRescueNotice) -> String {
        var message = "“\(notice.moduleName)” was deleted on another device. "
        if notice.noteCount > 0 {
            message += notice.noteCount == 1
                ? "1 note you wrote here hadn’t synced, so it was kept in My Notes."
                : "\(notice.noteCount) notes you wrote here hadn’t synced, so they were kept in My Notes."
            if notice.appended {
                message += notice.noteCount == 1
                    ? " It was added under an existing note."
                    : " At least one was added under an existing note."
            }
        } else {
            let titles = notice.writingTitles.map { "“\($0.isEmpty ? "Untitled" : $0)”" }
            let one = titles.count == 1
            message += titles.formatted(.list(type: .and)) + " hadn’t synced, so "
                + (one ? "it was kept in My Writing." : "they were kept in My Writing.")
        }
        if notice.droppedPictures { message += " Some pictures could not be kept." }
        return message
    }

    var body: some View {
        if let notice = syncController.rescueNotice {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "tray.and.arrow.down")
                Text(verbatim: Self.message(notice))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .wrapsAsANotice()
                showButton(notice)
                Button("Dismiss") {
                    Task { await syncController.dismissRescueNotice(id: notice.id, library: model.library) }
                }
            }
            .font(.callout)
            .padding(12)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            .id(notice.id)
        }
    }

    @ViewBuilder
    private func showButton(_ notice: LampRescueNotice) -> some View {
        if let first = notice.writingIDs.first {
            if notice.writingIDs.count == 1 {
                Button("Show") { showWriting(first) }
            } else {
                Menu("Show") {
                    ForEach(notice.writingIDs.indices, id: \.self) { index in
                        let title = notice.writingTitles.indices.contains(index) ? notice.writingTitles[index] : ""
                        Button(title.isEmpty ? "Untitled" : title) { showWriting(notice.writingIDs[index]) }
                    }
                }.fixedSize()
            }
        } else if let first = notice.noteReferences.first, !model.translations.isEmpty {
            if notice.noteReferences.count == 1 {
                Button("Show") { showNote(first) }
            } else {
                Menu("Show") {
                    ForEach(notice.noteReferences, id: \.self) { reference in
                        Button(model.describeVerse(reference, in: model.selectedTranslationID)) { showNote(reference) }
                    }
                }.fixedSize()
            }
        }
    }
}
