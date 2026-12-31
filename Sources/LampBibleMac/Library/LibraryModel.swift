import AppKit
import Combine
import Foundation
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import Observation

struct DictionaryLookupRequest: Equatable {
    let id = UUID()
    let keys: [String]
    /// The word in the verse that was clicked, when the lookup came from the reader.
    let word: String?
    /// The word's lettered numbers, case kept (`LexiconLookupLink.subKeys`).
    var subKeys: [String] = []
    /// The reader's words the lookup was made from, which the reader marks
    /// while the entry shows; nil for a lookup made anywhere else.
    var lookupMark: ReaderLookupMark? = nil
    /// The reader those words are in: only its own pane marks them.
    var markedReader: ObjectIdentifier? = nil
}

enum BiblicalOriginalLanguage: String, CaseIterable {
    case greek
    case hebrew

    /// The language a Strong's key belongs to, or nil for ordinary words.
    ///
    /// Only from a real key. This used to read the first letter of whatever
    /// was typed, so searching "grace" looked in the Greek lexicon alone and
    /// "hope" in the Hebrew one — the wrong dictionary, with nothing on
    /// screen to say the others had been dropped.
    static func inferred(from key: String) -> Self? {
        guard let key = LampStrongsKey.typedKey(key) else { return nil }
        switch key.first {
        case "G": return .greek
        case "H": return .hebrew
        default: return nil
        }
    }

    /// The dictionaries this language falls back to when the reader has chosen
    /// none, ahead of the library's by-name order. Shared with iOS through core
    /// so the two apps cannot drift apart on which dictionary a default means.
    var preferredDictionaryIDs: [String] {
        switch self {
        case .greek: LampModuleSelection.preferredGreekDictionaryIDs
        case .hebrew: []
        }
    }
}

extension LampInstalledModule {
    var biblicalOriginalLanguage: BiblicalOriginalLanguage? {
        switch LampTranslationLanguages.strongsSide(of: language) {
        case .greek: return .greek
        case .hebrew: return .hebrew
        case nil: break
        }

        // Some older SWORD imports describe the language of their definitions as
        // English. Their stable ID/name still identifies the source lexicon.
        let identity = [id, name, abbreviation]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        if identity.contains("greek") { return .greek }
        if identity.contains("hebrew") { return .hebrew }
        return nil
    }
}

/// Remembers Strong's-to-lexicon mappings, off the main actor.
///
/// Deliberately its own actor rather than state on `LibraryModel`. The model is
/// `@MainActor`, so warming a cache through it has to be *scheduled on the main
/// thread* — which during a study-column open is busy reflowing the reader and
/// running the reveal for 130–210 ms. A prefetch that cannot start until that is
/// over is not a prefetch. Here the query begins on the click regardless of what
/// the main thread is doing.
actor LexiconMappingStore {
    private let library: LampLibrary
    private var mappingsByKey: [String: [String]] = [:]
    private var tasksByKey: [String: Task<[String], Error>] = [:]

    init(library: LampLibrary) {
        self.library = library
    }

    /// Concurrent callers for one key share a single query rather than queueing
    /// behind each other on the library actor.
    func mappings(sourceKey: String) async throws -> [String] {
        if let cached = mappingsByKey[sourceKey] { return cached }
        if let inFlight = tasksByKey[sourceKey] { return try await inFlight.value }

        let task = Task { [library] in try await library.lexiconMappings(sourceKey: sourceKey) }
        tasksByKey[sourceKey] = task
        defer { tasksByKey[sourceKey] = nil }
        let mappings = try await task.value
        mappingsByKey[sourceKey] = mappings
        return mappings
    }

    /// Fire-and-forget warming, for the moment a lookup is asked for rather than
    /// the moment a view exists to display it.
    nonisolated func prefetch(sourceKeys: [String]) {
        Task.detached(priority: .userInitiated) { [self] in
            for key in sourceKeys {
                _ = try? await mappings(sourceKey: key)
            }
        }
    }
}

/// The library's writings, published apart from the rest of the library.
///
/// Every autosave of a writing puts the saved copy in this list. Published by
/// the library model itself, each save drew everything that watches the
/// library: the main window's root, its reader and tab bar, and every other
/// window's views of the library, though none of them shows a writing.
///
/// Observed by what reads it, not by who holds it: a view that reads the
/// list while it draws, a row of a lazy list included, is drawn again as it
/// changes, and nothing else is. So a hot view (the editor, the root) reads
/// it only inside a small view of its own (`OwnObservationScope`), or in an
/// action rather than as it draws.
@MainActor
@Observable
final class LibraryWritings {
    enum ReadState { case reading, ready, failed }
    private(set) var readState: ReadState = .reading

    let summaries = WritingRowSummaries()
    fileprivate(set) var list: [LampDevotional] = []
    /// Bumped whenever `list` changes, so a view that works something out
    /// from the list off the main actor can tell whether its answer is still
    /// about the list in hand. A count and a newest date would nearly do;
    /// nearly is how a stale list gets shown.
    fileprivate(set) var revision = 0
    /// Each new list, once it is in place, for code that acts on a change
    /// rather than showing it. Starts with the list as it stands.
    @ObservationIgnored let changes = CurrentValueSubject<[LampDevotional], Never>([])

    /// Compare before publishing so unchanged rows never draw empty.
    /// If a save landed during the read or comparison, read again rather
    /// than publishing the older copy over it.
    func read(quiet: Bool, using load: () async throws -> [LampDevotional]) async throws {
        while !Task.isCancelled {
            let current = list, before = revision
            let listed: [LampDevotional]
            do {
                listed = try await load()
            } catch {
                if !Task.isCancelled, before == revision { readState = .failed }
                throw error
            }
            let keep = await Task.detached(priority: .userInitiated) { () -> Set<WritingRowSummaries.Key>? in
                let keys = WritingRowSummaries.reusable(from: current, in: listed)
                if quiet, keys.count == listed.count, listed == current { return nil }
                return keys
            }.value
            guard revision == before else { continue }
            guard !Task.isCancelled else { return }
            if readState != .ready { readState = .ready }
            guard let keep else { return }
            summaries.reset(keeping: keep)
            publish(listed)
            return
        }
    }

    fileprivate func publish(_ updated: [LampDevotional]) {
        summaries.prepareMissing(updated)
        list = updated
        revision += 1
        changes.send(updated)
    }
}

extension LampLibrary {
    /// Nil, and nothing changed, where a translation the offer stands for is
    /// held by now. One call on the library, so no other install can come
    /// between the look and this one.
    func installReporting(from url: URL, unlessHeld offer: LampOfferedModule) throws -> LampModuleInstallation? {
        let held = try installedModules().filter { $0.kind == .translation }.map(\.id)
        return offer.isHeld(among: held) ? nil : try installReporting(from: url)
    }
}

@MainActor
final class LibraryModel: ObservableObject {
    @Published private(set) var modules: [LampInstalledModule] = []
    @Published private(set) var editableModules: [LampEditableModule] = []
    struct HeldItemCaption: Equatable {
        let text: String
        let details: [String]
    }

    @Published private(set) var heldItemCaptions: [LampExactID: HeldItemCaption] = [:]
    /// Each installed commentary's file as it stood when the library was
    /// last read, by id: what tells a commentary installed again over the
    /// same id from the one before, which `modules` may not. Published only
    /// when it changes.
    @Published private(set) var commentaryRevisions: [LampExactID: CommentaryModuleRevision] = [:]
    /// Each installed translation's file as it stood when the library was
    /// last read, by id, as `commentaryRevisions` is: what tells the
    /// commentary pane a translation installed again under the same id has
    /// a numbering to read again (`CommentaryNumberings`).
    @Published private(set) var translationRevisions: [LampExactID: CommentaryModuleRevision] = [:]
    /// Each translation's file as it stood just before `modules` was read, so
    /// one installed since is never taken for the one listed.
    private(set) var listedTranslationRevisions: [LampExactID: LampModuleRevision] = [:]
    private var dictionaryCatalogCache: (DictionaryBrowser.Inventory, DictionaryCatalog)?
    @Published private(set) var bookRevisions: [LampExactID: LampModuleRevision] = [:]
    @Published private var dictionaryRevisions: [LampExactID: LampModuleRevision] = [:]
    /// Each translation's own book names, by translation and book number,
    /// read with the modules: a Spanish translation's Génesis rather than
    /// the app's Genesis.
    @Published private(set) var translationBookNames: [String: [Int: String]] = [:]
    let notesAndHighlightsChanged = PassthroughSubject<Void, Never>()
    private var noteRevision: LampLibrary.PersonalRevision?
    private var highlightRevision: LampLibrary.PersonalRevision?
    private var installedNoteAndHighlightRevisions: [LampExactID: LampModuleRevision] = [:]
    /// The reader's own highlight sets, for the search filters: a custom
    /// set's module ID is a UUID, which is no use in a menu.
    @Published private(set) var highlightSets: [LampHighlightSet] = []
    @Published private(set) var books: [LampTranslationBook] = []
    @Published private(set) var chapter: LampChapter?
    @Published private(set) var isRefreshing = false
    /// False until the library has been read once: which translations there
    /// are, and which note and highlight modules a chapter is read with. A
    /// window opens its first chapter after this, so that chapter is read
    /// once and whole.
    @Published private(set) var hasReadLibrary = false
    /// False until the library has been read and the opening chapter is on screen,
    /// so the window can hold a splash rather than assemble itself around empty
    /// states. One-way: later refreshes never send the interface away again.
    @Published private(set) var hasLoadedInitialContent = false
    @Published private(set) var isImporting = false
    @Published private(set) var isReadingTranslation = false
    /// A Bible file read and waiting for the user to name it.
    @Published var pendingTranslationImport: PendingTranslationImport?
    @Published var pendingWritingImport: PendingWritingImport?
    /// What the last writing import did, for the Import window's result
    /// sheet. The next agent import waits until it is closed.
    @Published var writingImportReceipt: WritingImportReceipt?
    @Published var translationUnlockRequest: TranslationUnlockRequest?
    @Published var translationImportMessage: String?
    /// What the last install of finished modules did, for the pane whose
    /// button started it to show. Installing used to succeed in silence.
    @Published var moduleInstallMessage: String?
    @Published private(set) var isImportingStudyData = false
    @Published private(set) var moduleSearchResults: [LampModuleSearchResult] = []
    /// The kinds that found more than the search across every kind kept of
    /// them: Search offers "More in …" for these, which searches that kind
    /// alone. Not how many more; core doesn't count past its limit.
    @Published private(set) var moduleSearchKindsWithMore: Set<LampModuleKind> = []
    /// The kinds cut short in what was shown — a "+" on their count. Not the
    /// same as offering more: Scripture from one translation offers the other
    /// translations, but that translation's own verses may all be there.
    @Published private(set) var moduleSearchCutKinds: Set<LampModuleKind> = []
    /// Where the search across every kind took Scripture from: the reading
    /// translation, or the one with the most matches where it had none.
    @Published private(set) var moduleSearchScripture: ModuleSearchScripture?
    @Published private(set) var isModuleSearching = false
    /// The last few searches and what they found, most recent last.
    private var recentModuleSearches: [(request: ModuleSearchRequest, answer: ModuleSearchAnswer)] = []
    @Published private(set) var selectedVerseReference: Int?
    @Published private(set) var dictionaryLookupRequest: DictionaryLookupRequest?
    @Published private(set) var highlightsByReference: [Int: [LampVerseHighlight]] = [:]
    @Published private(set) var installedHighlightsByReference: [Int: [LampVerseHighlight]] = [:]
    @Published private(set) var personalNoteModified: [Int: Date] = [:]
    @Published private(set) var noteReferences: Set<Int> = []
    /// The chapter read last taken into the sets here: see `adoptActiveReader`.
    private var lastAbsorbedContents = ReaderChapterContents.empty
    /// Moves on whenever what a chapter is read from may have changed: a note
    /// or highlight, or the library read again. A chapter read before a
    /// change is not taken after it, and a window coming forward with one
    /// reads it again (`ReaderWorkspace.becomeActive`).
    private(set) var chapterRevision = 0
    @Published private(set) var editableNotesByReference: [Int: [LampVerseNote]] = [:]
    @Published private(set) var installedNotesByReference: [Int: [LampVerseNote]] = [:]
    @Published private(set) var plans: [LampReadingPlan] = []
    /// The writings, published on their own (`LibraryWritings`): a change to
    /// them is not a change to the library this model publishes.
    let writings = LibraryWritings()
    /// The download Bibles offers, kept here so it goes on while the reader
    /// is elsewhere, and is one download in every window.
    var offeredModuleDownload = OfferedModuleDownload()
    /// The dictionaries' editions with pictures, kept here for the same reason.
    var pictureDownloads = PictureEditionDownloads()
    /// The editions Lamp publishes. A test gives its own.
    var pictureEditions = LampPictureEdition.all
    /// The writings as they stand. Read as a view draws, it is that view that
    /// is drawn again as they change (`LibraryWritings`).
    var devotionals: [LampDevotional] { writings.list }
    /// See `LibraryWritings.revision`.
    var devotionalsRevision: Int { writings.revision }
    @Published private(set) var quizModules: [LampQuizModule] = []
    @Published private(set) var selectedPlanIDs: Set<String> = []
    /// Every reading marked as read, whatever its year, which its ID holds. A
    /// week can be in two years, and a reading of last year's still be open.
    @Published private(set) var completedReadingIDs: Set<String> = []
    /// What the last take-in of plans asked for in other apps did, for the
    /// plans views to show. Nil when there is nothing to say.
    @Published var addedPlanMessage: String?
    /// What the last take-in of writings asked for in other apps did, for
    /// the Writing section to show. Nil when there is nothing to say. A
    /// writing started from a reader chat is shown in that chat instead.
    @Published var startedWritingMessage: String?
    /// Each writing a save put back after another device deleted it, with
    /// what was said of its latest put-back: a writing window shows it above
    /// that writing's editor (`saveHeldWriting`).
    @Published var writingsPutBack: [LampExactID: (message: String, event: UUID)] = [:]
    @Published var errorMessage: String?
    @Published var studyImportMessage: String?

    @Published private(set) var selectedTranslationID: String?
    @Published private(set) var selectedBookNumber: Int?
    @Published private(set) var selectedChapterNumber = 1

    let library: LampLibrary
    private var searchTask: Task<Void, Never>?
    private var moduleSearchTask: Task<Void, Never>?
    private var searchToken: UUID?
    private let lexiconMappingStore: LexiconMappingStore
    // Shared by all the app's windows. A standalone model used without
    // the app's sync schedule has no pass to coordinate with.
    weak var installController: LibrarySyncController?
    private let defaults: UserDefaults
    var readerCompanions: ReaderCompanions { ReaderCompanions(store: defaults) }

    /// Where the reader's place is kept: apart from the standard defaults,
    /// since a write there wakes every view that reads a setting, and the
    /// place changes with every chapter turned and every tab chosen.
    private let locationDefaults: UserDefaults
    /// The hidden modules, as the question is asked of what is installed.
    ///
    /// Distinct from what is stored. A hidden ID is never rewritten — it
    /// stays "ESVs" in settings, which sync shares with devices that still
    /// call it that — but the question asked of it resolves: hide the module
    /// whose own ID is hidden, and the module a hidden ID resolves to once
    /// that ID is gone. Resolved here, once, because five places test this
    /// set with an exact `contains`, and the alternative was fixing each of
    /// them and forgetting one, leaving a module the reader had hidden to
    /// reappear after the rename.
    @Published private(set) var hiddenModuleIDs: Set<String>
    /// The hidden list exactly as settings hold it, which is what is written
    /// back and what sync carries.
    private var storedHiddenModuleIDs: Set<String>
    /// The notes module last chosen, in any window, as settings hold it.
    @Published private var storedNoteModuleID: String?
    /// The background index build, cancelled when the library is read again
    /// so two refreshes do not index at once.
    private var strongsIndexTask: Task<Void, Never>?

    var translations: [LampInstalledModule] {
        visibleModules(kind: .translation)
    }

    /// Every installed translation, hidden ones included.
    ///
    /// This, not `translations`, is what a stored ID is resolved against. A
    /// rename asks "which installed module did this name?", and hiding one
    /// does not uninstall it: resolving against the visible ones made a
    /// hidden "ESVs" look gone, so a link or a tab naming it opened the
    /// separately installed "ESV" — another module's text, silently.
    /// Visibility is a question to ask afterwards, of the module found.
    var installedTranslationIDs: [String] {
        modules.filter { $0.kind == .translation }.map(\.id)
    }

    /// `book` as the translation names it, for a place named away from its
    /// text, as a tab or a history entry names it; the app's own name for
    /// a translation not yet read or one without that book.
    func bookName(_ book: Int, in translationID: String?) -> String {
        translationID.flatMap { translationBookNames[$0]?[book] }
            ?? LampBibleReferenceFormatter.bookName(book)
    }

    /// A translation that has `book`, for a reader sent to it in one that
    /// doesn't: one in the same language as `translationID` first, then the
    /// first listed.
    func translation(having book: Int, near translationID: String?) -> LampInstalledModule? {
        LampTranslationCoverage.alternative(
            having: book,
            near: translations.first { $0.id == translationID }?.language,
            among: translations.filter { $0.id != translationID },
            language: \.language,
            covers: { translationBookNames[$0.id]?[book] != nil }
        )
    }

    /// A translation's own book names, by number, for reading or naming a
    /// passage in it; none for a translation not yet read.
    func bookNames(of translationID: String?) -> [Int: String] {
        translationID.flatMap { translationBookNames[$0] } ?? [:]
    }

    /// "John 3 (BSB)": a passage as the Reader's history names it.
    func passageName(_ location: ReaderLocation) -> String {
        let translation = modules.first { $0.kind == .translation && $0.id == location.translationID }
        let name = translation?.abbreviation ?? translation?.name ?? location.translationID
        return "\(bookName(location.bookNumber, in: location.translationID)) \(location.chapterNumber) (\(name))"
    }

    /// "Génesis 1:1": one verse, its book as the translation names it.
    func describeVerse(_ reference: Int, in translationID: String?) -> String {
        let place = LampBibleReferenceFormatter.components(of: reference)
        return "\(bookName(place.book, in: translationID)) \(place.chapter):\(place.verse)"
    }

    var dictionaries: [LampInstalledModule] {
        visibleModules(kind: .dictionary)
    }

    /// The Commentary tool and Settings both offer every visible commentary,
    /// including cross-reference collections.
    var commentaries: [LampInstalledModule] {
        visibleModules(kind: .commentary)
    }

    /// The Bibles section's. It offers a download only once the modules are
    /// read, and not one the reader holds and has hidden.
    var bibleShelf: LampBibleShelf {
        LampBibleShelf(
            translations, offering: modulesLoaded ? LampOfferedModule.all : [], heldIDs: installedTranslationIDs
        )
    }

    /// The editions with pictures of the dictionaries here as the bundled
    /// copy alone, hidden ones included: none until the modules are read.
    var offeredPictureEditions: [LampPictureEdition] {
        pictureEditions.filter { $0.isOffered(among: modules) }
    }

    /// The one offered for this dictionary. An article asks as it draws, so
    /// the modules are looked at only for a dictionary that has an edition.
    func offeredPictureEdition(of moduleID: String) -> LampPictureEdition? {
        pictureEditions.first { LampExactID.same($0.moduleID, moduleID) && $0.isOffered(among: modules) }
    }

    var commentaryShelf: LampCommentaryShelf {
        let preferred = readingTranslationID
        let names = bookNames(of: preferred)
        lazy var english = translations.filter { LampTranslationLanguages.isEnglish($0.language) }
        return LampCommentaryShelf(commentaries) { book in
            if let name = LampCanonicalBooks.book(book)?.name { return name }
            if let name = names[book], english.contains(where: { $0.id == preferred }) { return name }
            for translation in english {
                if let name = translationBookNames[translation.id]?[book] { return name }
            }
            if let name = names[book] { return name }
            return bookName(book, in: translation(having: book, near: preferred)?.id)
        }
    }

    func setDefaultCommentary(_ moduleID: String) {
        defaults.set(moduleID, forKey: "studyInspector.commentaryModuleID")
    }

    var planModules: [LampInstalledModule] {
        modules.filter { $0.kind == .plan }
    }

    var noteModules: [LampInstalledModule] {
        modules.filter { $0.kind == .notes }
    }

    var highlightModules: [LampInstalledModule] {
        modules.filter { $0.kind == .highlights }
    }

    var devotionalModules: [LampInstalledModule] {
        modules.filter { $0.kind == .devotional }
    }

    var editableNoteModules: [LampEditableModule] {
        editableModules.filter { $0.kind == .notes }
    }

    var editableWritingModules: [LampEditableModule] {
        editableModules.filter { $0.kind == .devotional }
    }

    var quizModuleInstallations: [LampInstalledModule] {
        modules.filter { $0.kind == .quiz }
    }

    var selectedTranslation: LampInstalledModule? {
        translations.first { $0.id == selectedTranslationID }
    }

    var selectedBook: LampTranslationBook? {
        books.first { $0.id == selectedBookNumber }
    }

    var readerLocation: ReaderLocation? { currentReaderLocation }

    // The Mac keeps both the documents and their marks under the library root.
    static func makeLibrary(rootURL: URL? = nil, bundledModulesArchiveURL: URL?) -> LampLibrary {
        LampLibrary(rootURL: rootURL, bundledModulesArchiveURL: bundledModulesArchiveURL, movesWritingFiles: true)
    }

    /// `agentApplicationSupportURL` is where the helper's descriptor is
    /// published, and where what outside apps ask for waits. A test's model
    /// passes nil: given the real one, a model over a throwaway library
    /// withdrew the reader's own descriptor on every test run, pointing it at
    /// that library with outside apps turned off.
    init(
        library: LampLibrary? = nil,
        defaults: UserDefaults = .standard,
        agentApplicationSupportURL: URL? = LampAgentDescriptorStore.defaultApplicationSupportURL()
    ) {
        self.agentApplicationSupportURL = agentApplicationSupportURL
        let resolvedLibrary = library ?? Self.makeLibrary(
            bundledModulesArchiveURL: LampBundledModules.archiveURL
        )
        let settingsRecoveryError: Error?
        do {
            try LampSyncSettingsCommit.recover(
                from: resolvedLibrary.rootURL, to: defaults
            )
            settingsRecoveryError = nil
        } catch {
            settingsRecoveryError = error
        }
        self.library = resolvedLibrary
        self.lexiconMappingStore = LexiconMappingStore(library: resolvedLibrary)
        self.defaults = defaults
        let locationDefaults = defaults === UserDefaults.standard
            ? Self.locationStore(adoptingFrom: defaults)
            : defaults
        self.locationDefaults = locationDefaults
        let storedHidden = Set(defaults.stringArray(forKey: "modules.hiddenIDs") ?? [])
        storedHiddenModuleIDs = storedHidden
        // Nothing is installed yet to resolve against; `resolveHiddenModules`
        // runs when the modules arrive.
        hiddenModuleIDs = storedHidden
        storedNoteModuleID = defaults.string(forKey: "notes.moduleID")
        selectedTranslationID = locationDefaults.string(forKey: "reader.translationID")
        let storedBook = locationDefaults.integer(forKey: "reader.bookNumber")
        selectedBookNumber = storedBook > 0 ? storedBook : nil
        selectedChapterNumber = max(locationDefaults.integer(forKey: "reader.chapterNumber"), 1)
        errorMessage = settingsRecoveryError?.localizedDescription
        // Before any window draws, so a library that uses AI never shows a
        // moment without it; then whenever the preferences change, however
        // they changed — Settings, a sync from another device, an older
        // Lamp dropping the key — with or without a window open.
        settleSkillChoices(aiFeaturesEnabled: settleAIFeatures())
        // Once a launch, every workspace's Studio-edits marker without the
        // chart counts an earlier Lamp wrote into it (record 0110): a
        // workspace never opened again is just where an agent in a shell
        // would read them.
        let sweptRoot = resolvedLibrary.rootURL
        // And the pictures an import was bringing in as Lamp was stopped.
        LampPresentationDeckStore(rootURL: sweptRoot).removeLeftDeliveries()
        Task.detached(priority: .utility) {
            LampPresentationStudioEdits.sweepMarkers(libraryRootURL: sweptRoot)
        }
        aiFeaturesObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.aiPreferencesChanged() }
        }
        // An agent outside Lamp asks for an import, or starts a writing,
        // while the person is in that app; coming back to Lamp is when they
        // can review the import, and see the writing in the list. One
        // take-in for both, which plans the import first, as every take-in
        // does: planning only puts up the review sheet, and the two run one
        // after the other rather than side by side.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Nothing is made or opened as Lamp quits.
                guard let self, self.takesInWhenLampComesForward, !self.lampIsQuitting() else { return }
                Task { await self.takeInRequestedWritings() }
            }
        }
        // Any chat's reply, a writing's as well as a reader chat's: a writing
        // asked for in it is made, and one asked to be opened is opened, now
        // rather than when Writing is next shown.
        readerTurnObserver = NotificationCenter.default.addObserver(
            forName: .lampChatTurnFinished, object: nil, queue: .main
        ) { [weak self] note in
            let end = note.object as? AgentChatTurnEnd
            MainActor.assumeIsolated {
                guard let self, let end, end.isIn(libraryRootURL: self.library.rootURL) else { return }
                self.chatTurnFinished(end)
            }
        }
        // Not every pass is followed by a refresh: one that failed, or that
        // turning a setting on started, isn't. An open note left as it was
        // would be saved over what the pass brought.
        syncPassObserver = NotificationCenter.default.addObserver(
            forName: .lampSyncPassEnded, object: self.library, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.publishNotesAndHighlightsIfChanged() }
            }
        }
    }

    deinit {
        searchTask?.cancel()
        moduleSearchTask?.cancel()
        aiSettleTask?.cancel()
        if let aiFeaturesObserver { NotificationCenter.default.removeObserver(aiFeaturesObserver) }
        if let readerTurnObserver { NotificationCenter.default.removeObserver(readerTurnObserver) }
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        if let syncPassObserver { NotificationCenter.default.removeObserver(syncPassObserver) }
    }

    /// Reads the library for the first time. No reader is open yet to read
    /// a chapter again: each window reads its own once this is done.
    func start() {
        guard modules.isEmpty, !isRefreshing else { return }
        Task {
            await refreshLibrary(reloadingReader: false)
            await takeInRequestedReadingPlans()
            await takeInRequestedWritings()
        }
    }

    /// Reads the library again. `quiet` is for a read a sync pass asks for
    /// while the reader works: no overlay, and nothing published that did
    /// not change. A pass that brought nothing in used to show "Refreshing
    /// Library…" and rebuild the writing and the list under the writer's
    /// caret (owner, 2026-11-28; `decisions/0061`).
    @discardableResult
    func refresh(quiet: Bool = false) -> Task<Void, Never> {
        Task { await refreshLibrary(quiet: quiet) }
    }

    /// `refresh`, for a caller that goes on only once the library is read
    /// again: a paired phone's turn on a writing sync has just brought in.
    ///
    /// Including the part a launch does not wait for — the writings, the
    /// quizzes, the other translations' book names — because "read again" has
    /// to mean read. A test caught this the day the deferral landed: the
    /// caller here is a writing arriving from the phone, and it is the
    /// writings it is waiting for.
    func refreshNow() async {
        await refreshLibrary()
        await restOfTheLibrary?.value
    }

    /// Whether the AI features are shown, working it out where nothing is
    /// stored (`AIFeatures`), so a value an older Lamp dropped from the
    /// shared preferences is worked out again rather than read as off.
    ///
    /// Acts on each change of it, from whichever direction: off withdraws
    /// what an outside app may read; on again offers it once more, as the
    /// settings say. Neither waits for a window or the Settings pane.
    @discardableResult
    func settleAIFeatures() -> Bool {
        let enabled = AIFeatures.settleIfUnset(libraryRootURL: library.rootURL, defaults: defaults)
        guard enabled != lastAIFeaturesEnabled else { return enabled }
        let isFirst = lastAIFeaturesEnabled == nil
        lastAIFeaturesEnabled = enabled
        try? publishAgentAccessPolicy()
        let policyURL = agentAccessPolicyURL
        if !enabled {
            // Nothing opens with AI features off, then or later: not what a
            // reply asked before now, and, as a pass takes each from here
            // after its last wait, not what a pass under way has read.
            opensAsked = []
            aiSeenOff()
            AgentModuleAccessPreferences.withdrawIfPublished(
                policyURL: policyURL,
                libraryRootURL: library.rootURL,
                applicationSupportURL: agentApplicationSupportURL
            )
        } else if !isFirst {
            republishAgentAccess()
        }
        return enabled
    }

    /// Where the helper's descriptor is published, and where what this Mac
    /// alone keeps about its writings lives, or nil for none.
    let agentApplicationSupportURL: URL?

    /// The restores still to be written down, in any window.
    lazy var reviewObligations = WritingReviewObligations(
        fileURL: agentApplicationSupportURL?.appendingPathComponent("owed-restores.json")
    )

    lazy var writingRecoveries = WorkspaceRecoveryQueue(writes: .shared) { [weak self] message in
        self?.errorMessage = message
        NSLog("%@", message)
    }

    /// Local to this Mac, independent of the writing's workspace and sync.
    var writingRecoveryRoot: URL? {
        agentApplicationSupportURL.map {
            LampAgentDescriptorStore.directoryURL(inApplicationSupport: $0)
                .appendingPathComponent("Writing Recovery", isDirectory: true)
        }
    }

    /// The switch as last worked out; nil until it first is.
    private var lastAIFeaturesEnabled: Bool?
    private var aiFeaturesObserver: NSObjectProtocol?
    private var readerTurnObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var syncPassObserver: NSObjectProtocol?
    /// An agent's writing import is being planned for review.
    private var isTakingInWritingImport = false
    /// When this run of Lamp began, which says whether a reply that asked
    /// for a writing can still finish: one from an earlier run cannot.
    private let launchedAt = Date()
    /// A take-in of writings is under way, and whether another was asked for
    /// meanwhile. Take-ins are run one at a time: two at once could each see
    /// the same request waiting, and both start it.
    private var isTakingInWritings = false
    private var takeInWritingsAgain = false
    /// Those waiting for the take-in under way, and the one after it it
    /// was asked for, to finish.
    private var takeInWaiters: [CheckedContinuation<Void, Never>] = []
    /// The writings that ended turns asked to open, and may: each gets one
    /// try, by the first pass to begin after its turn ended
    /// (`routeAskedOpen`). Emptied when the AI switch is seen off, and when
    /// a pass begins as Lamp quits.
    private var opensAsked: [LampWritingOpens.Open] = []
    /// Whether the person's caret is in a writing's text, asked as a turn
    /// ends and as a writing is about to open: keystrokes must never land
    /// in another writing.
    var caretIsInAWriting: @MainActor () -> Bool = { WritingCaret.isInAWriting() }
    /// Whether Lamp is quitting (`KeptAgentChats.isQuitting`): then no
    /// take-in puts up a sheet, makes a writing or opens one. What was
    /// asked to start waits for the next launch.
    var lampIsQuitting: @MainActor () -> Bool = { KeptAgentChats.isQuitting }
    /// Whether Lamp coming forward takes in what agents asked for: always,
    /// but for a test that runs its own take-ins, which another test's
    /// activation would otherwise run as well, at a moment it didn't choose.
    var takesInWhenLampComesForward = true
    /// Whether a window is open that can open a writing
    /// (`AgentTurnRouteWindows`); with none, nothing opens.
    var hasAWindowToOpenFrom: @MainActor () -> Bool = { AgentTurnRouteWindows.hasAReceiver }
    /// Told when the AI switch is seen off: the app has every reply running
    /// then open nothing (`KeptAgentChats.openNothingThisTurn`). Nothing by
    /// default, so a test's model leaves other chats alone.
    var aiSeenOff: @MainActor () -> Void = {}
    /// Told when a writing's change may have written or removed decks: the
    /// app has the lists of them read again.
    var decksMayHaveChanged: @MainActor @Sendable () -> Void = { SlideStudioInbox.shared.lookAgain() }
    /// Bumped whenever a writing is started from a reader chat, for a chat
    /// pane to read its list again.
    @Published private(set) var startedWritingsRevision = 0
    private var aiSettleTask: Task<Void, Never>?

    /// Preferences change often (a reader's place, a text size), so the
    /// switch is settled on the next turn, once for a burst of changes.
    private func aiPreferencesChanged() {
        guard aiSettleTask == nil else { return }
        aiSettleTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.aiSettleTask = nil
            self.settleSkillChoices(aiFeaturesEnabled: self.settleAIFeatures())
            // A setting of module access may be what changed.
            try? self.publishAgentAccessPolicy()
        }
    }

    /// Lamp's skills as Settings has them, for an open writing or reader chat
    /// to prepare its folder again when they change, from Settings here or
    /// from another Mac's.
    @Published private(set) var skillChoices = LampSkillChoices.current()

    /// The helper reads what is off from the descriptor, so a change has to
    /// be published there too, or an app already connected goes on being
    /// served a skill turned off on another Mac.
    ///
    /// Compared with the descriptor itself rather than with the value last
    /// read, so a choice that reached the settings just before Lamp last quit
    /// is published at launch; and only that field is written, since at
    /// launch the modules a whole publish would allow are not loaded yet.
    private func settleSkillChoices(aiFeaturesEnabled: Bool) {
        let now = LampSkillChoices.current(defaults: defaults)
        if now != skillChoices { skillChoices = now }
        guard aiFeaturesEnabled, let support = agentApplicationSupportURL else { return }
        try? LampAgentDescriptorStore.updateSkillsTurnedOff(now.offEverywhere, inApplicationSupport: support)
    }

    /// Offers outside apps what the AI settings allow, as Settings would on
    /// showing its pane: for AI features turned on from somewhere else.
    private func republishAgentAccess() {
        AgentModuleAccessPreferences.publishDescriptor(
            model: self,
            bundledModulesArchiveURL: LampBundledModules.archiveURL,
            allowsExternalApps: defaults.bool(forKey: AgentModuleAccessPreferences.allowsExternalAppsKey),
            allowsExternalWriting: defaults.bool(forKey: AgentModuleAccessPreferences.allowsExternalWritingKey),
            allowsExternalReadingPlans: defaults.bool(forKey: AgentModuleAccessPreferences.allowsExternalReadingPlansKey),
            allowsWritingStarts: defaults.bool(forKey: AgentModuleAccessPreferences.allowsWritingStartsKey),
            skillsTurnedOff: LampSkillChoices.current(defaults: defaults).offEverywhere,
            applicationSupportURL: agentApplicationSupportURL
        )
    }

    /// The access policy every agent of this library reads: a function of
    /// the AI switch, the module-access settings and the modules, and of
    /// nothing else (record 0110).
    var agentAccessPolicy: LampAgentAccessPolicy {
        guard lastAIFeaturesEnabled == true else { return .disabled }
        return AgentModuleAccessPreferences.policy(
            isEnabled: defaults.object(forKey: "agent.moduleAccess.enabled") as? Bool ?? true,
            scope: defaults.string(forKey: "agent.moduleAccess.scope")
                .flatMap(AgentModuleAccessScope.init(rawValue:)) ?? .enabledModules,
            includesPersonalContent: defaults.bool(forKey: "agent.moduleAccess.personal"),
            modules: modules,
            editableModuleIDs: editableModules.map(\.id),
            hiddenModuleIDs: hiddenModuleIDs
        )
    }

    /// Whether the modules have been read once, before which a policy of
    /// enabled modules would allow none.
    private var modulesLoaded = false

    /// Where every writing session's helper reads this library's policy.
    var agentAccessPolicyURL: URL {
        LampAgentAccessPolicyFile.url(libraryRootURL: library.rootURL)
    }

    enum AgentAccessPolicyNotPublished: Error, LocalizedError {
        /// An allowlist of enabled modules, before the modules are read.
        case waitingForModules

        var errorDescription: String? {
            "Lamp is still reading the library, so its agent access policy isn't written yet."
        }
    }

    /// Writes `agentAccessPolicy` to the library's one policy file, the bytes
    /// every session's helper reads, and returns where. The only writer of
    /// that file: called when the hidden modules are resolved (a hide, an
    /// unhide, the modules read or installed), when a preference changes,
    /// and when the AI switch settles.
    ///
    /// Revocation first: a policy that turns access off is written at once,
    /// at launch too, since an older file may allow what the settings no
    /// longer do. Only an allowlist of enabled modules waits for the modules,
    /// which before they load would allow none (record 0110).
    ///
    /// Compared before it is written, so an unchanged policy touches nothing;
    /// written whole and renamed into place, so a failed write leaves the old
    /// file as it was, and throws.
    @discardableResult
    func publishAgentAccessPolicy() throws -> URL {
        let url = agentAccessPolicyURL
        let policy = agentAccessPolicy
        guard modulesLoaded || !policy.isEnabled || policy.allowedModuleIDs == nil else {
            throw AgentAccessPolicyNotPublished.waitingForModules
        }
        let data = try LampAgentAccessPolicyFile.encoded(policy, libraryRootURL: library.rootURL)
        if (try? Data(contentsOf: url)) != data {
            try data.write(to: url, options: .atomic)
        }
        return url
    }

    /// Asks the stored hidden list about the modules actually installed.
    private func resolveHiddenModules() {
        let installedIDs = modules.map(\.id)
        let resolved = Set(storedHiddenModuleIDs.compactMap {
            LampTranslationID.held($0, among: installedIDs)
        })
        if resolved != hiddenModuleIDs { hiddenModuleIDs = resolved }
        try? publishAgentAccessPolicy()
    }

    func setModuleHidden(_ moduleID: String, hidden: Bool) {
        // The ID of the module the reader picked, which is an installed one,
        // and every spelling of it that was hidden before: unhiding has to
        // clear the old spelling too, or the module stays hidden by a name
        // nothing shows any more.
        if hidden {
            storedHiddenModuleIDs.insert(moduleID)
        } else {
            // Every stored spelling that names THIS module, which is not
            // every spelling: with both ESVs and ESV installed they are two
            // modules, and unhiding one must leave the other hidden.
            let installed = modules.map(\.id)
            storedHiddenModuleIDs = storedHiddenModuleIDs.filter { stored in
                LampTranslationID.held(stored, among: installed) != moduleID
            }
        }
        defaults.set(Array(storedHiddenModuleIDs).sorted(), forKey: "modules.hiddenIDs")
        resolveHiddenModules()
        if hidden, activeReader?.selectedTranslationID == moduleID, let replacement = translations.first {
            activeReader?.selectTranslation(replacement.id)
        }
    }

    func setDefaultTranslation(_ moduleID: String?) {
        defaults.set(moduleID, forKey: "reader.defaultTranslationID")
        if let moduleID { activeReader?.selectTranslation(moduleID) }
    }

    /// Reads the active reader's chapter again, for notes and highlights
    /// just imported or edited, and tells what else shows them.
    func reloadCurrentChapterStudyData() {
        chapterRevision += 1
        activeReader?.reload()
        Task { await publishNotesAndHighlightsIfChanged() }
    }

    /// Installs finished `.lamp` modules, loose or inside `.lampbundle` files,
    /// adds the writings among the loose ones to My Writing, and says what it
    /// did. A module that would replace a different one is held in
    /// `pendingModuleReplacements` for the person to decide.
    /// `showModules` is called once a file proves to be no writing, and
    /// `openWriting` with the ID of each writing, once the library lists it.
    ///
    /// A file that is not a module is not turned away over its extension: a
    /// Bible in another format, chosen here rather than in the Bible
    /// importer, is read there instead. Which pane someone was standing in is
    /// not something the file has to agree with.
    @discardableResult
    func install(
        _ urls: [URL], temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        showModules: @escaping () -> Void = {}, openWriting: @escaping (String) -> Void = { _ in }
    ) -> Task<Void, Never>? {
        switch LampLibraryAddition.route(urls) {
        case .readBible(let url):
            guard !isImporting else { return nil }
            readTranslation(at: url)
        case .unusable:
            guard !isImporting else { return nil }
            errorMessage = LampLibraryError.invalidFileExtension.localizedDescription
        case .installModules(let lampURLs, let others):
            // Several files opened from Finder can arrive as a request each,
            // the later ones while the first installs: they wait their turn
            // rather than being dropped.
            waitingInstalls.append(ModuleInstallRequest(
                files: lampURLs, others: others, temporaryDirectory: temporaryDirectory,
                showModules: showModules, openWriting: openWriting
            ))
            return installWaitingModules()
        }
        return nil
    }

    /// Installs an offered module the reader downloaded, in its turn among
    /// the others, unless one has come another way by then. Returns once the
    /// library is read again; `errorMessage` says why it couldn't go in. The
    /// file is the caller's to remove. `begin` is asked as it is about to go
    /// in, and false leaves it out.
    func installDownload(_ file: URL, of offer: LampOfferedModule, begin: @escaping () -> Bool) async {
        let installed = await install(file, as: .module(offer), begin: begin).installed
        // Just asked for, it is shown, though the reader once hid it.
        for module in installed where hiddenModuleIDs.contains(module.id) {
            setModuleHidden(module.id, hidden: false)
        }
    }

    /// Installs a dictionary's downloaded edition with pictures as
    /// `installDownload` does an offered module, unless the reader has a copy
    /// of their own by then. A hidden dictionary stays hidden: the reader
    /// asked for its pictures, not to see it listed. Returns what
    /// `errorMessage` says of it, nil where every picture is in.
    @discardableResult
    func installPictures(
        _ file: URL, of edition: LampPictureEdition, begin: @escaping () -> Bool
    ) async -> String? {
        await install(file, as: .pictures(edition), begin: begin).failure
    }

    private func install(
        _ file: URL, as download: ModuleInstallRequest.Download, begin: @escaping () -> Bool
    ) async -> (installed: [LampInstalledModule], failure: String?) {
        // A sync pass can take minutes. Waited for here, it holds up no
        // other install.
        await installController?.passEnded()
        guard !Task.isCancelled else { return ([], nil) }
        return await withCheckedContinuation { continuation in
            waitingInstalls.append(ModuleInstallRequest(
                files: [file], others: [], temporaryDirectory: FileManager.default.temporaryDirectory,
                download: download, begin: begin, finished: { continuation.resume(returning: ($0, $1)) }
            ))
            installWaitingModules()
        }
    }

    /// Modules asked for and not yet installed, in the order asked.
    private struct ModuleInstallRequest {
        enum Download {
            case module(LampOfferedModule), pictures(LampPictureEdition)
        }

        let files: [URL]
        /// Files chosen alongside that are not modules.
        let others: [URL]
        let temporaryDirectory: URL
        /// What `files` is a download of.
        var download: Download?
        /// The question the person answered with Replace.
        var answer: LampModuleReplacementQuestion?
        /// Whether the download is still wanted, asked right before it goes in.
        var begin: () -> Bool = { true }
        /// Called once with what was installed and what stopped the rest,
        /// after the library is read again.
        var finished: ([LampInstalledModule], String?) -> Void = { _, _ in }
        var showModules: () -> Void = {}
        var openWriting: (String) -> Void = { _ in }
    }

    /// A module chosen that would replace a different one. `file` is a copy
    /// in a folder of its own, since the one chosen may be gone by the time
    /// it's answered.
    struct ModuleReplacement: Identifiable {
        struct FileChanged: LocalizedError {
            var errorDescription: String? { "It changed as Lamp was reading it. Try again." }
        }

        let id = UUID()
        let question: LampModuleReplacementQuestion
        let file: URL

        func remove() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }

    @Published private(set) var pendingModuleReplacements: [ModuleReplacement] = []

    /// Keeps a copy of the file asked about, and of no other.
    func hold(
        _ url: URL, for question: LampModuleReplacementQuestion, in temporaryDirectory: URL
    ) async throws {
        let folder = temporaryDirectory.appendingPathComponent("lamp-held-install-\(UUID().uuidString)", isDirectory: true)
        let held = ModuleReplacement(question: question, file: folder.appendingPathComponent(url.lastPathComponent))
        do {
            try await Task.detached(priority: .userInitiated) {
                let scope = LampSecurityScope(url)
                defer { scope.end() }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: url.resolvingSymlinksInPath(), to: held.file)
                guard try question.isAbout(held.file) else { throw ModuleReplacement.FileChanged() }
            }.value
        } catch {
            held.remove()
            throw error
        }
        pendingModuleReplacements.append(held)
    }

    /// Installs the modules held under `ids`, or leaves those installed.
    @discardableResult
    func answerModuleReplacements(_ ids: [UUID], replace: Bool) -> Task<Void, Never>? {
        let answered = pendingModuleReplacements.filter { ids.contains($0.id) }
        pendingModuleReplacements.removeAll { ids.contains($0.id) }
        guard replace else {
            answered.forEach { $0.remove() }
            return nil
        }
        waitingInstalls += answered.map { held in
            ModuleInstallRequest(
                files: [held.file], others: [],
                temporaryDirectory: held.file.deletingLastPathComponent().deletingLastPathComponent(),
                answer: held.question, finished: { _, _ in held.remove() }
            )
        }
        return installWaitingModules()
    }

    private var waitingInstalls: [ModuleInstallRequest] = []
    /// The task installing `waitingInstalls`, while there is one.
    private var moduleInstallTask: Task<Void, Never>?

    /// Installs what waits, one request after another, in one task, whose end
    /// is the end of all of them. While a Bible is being imported they wait
    /// for it, which calls this as it ends.
    ///
    /// Each request succeeds or fails by itself, and what every one of them
    /// did is said together, with `failure`, the Bible import's own, before
    /// them: a later one would otherwise clear what an earlier one reported.
    @discardableResult
    private func installWaitingModules(after failure: String? = nil) -> Task<Void, Never>? {
        if let moduleInstallTask { return moduleInstallTask }
        guard !isImporting, !waitingInstalls.isEmpty else { return nil }
        isImporting = true
        errorMessage = nil
        moduleInstallMessage = nil
        let task = Task {
            var summaries: [String] = []
            var failures = failure.map { [$0] } ?? []
            // The library is read again once for all that waited, and again
            // only for what was asked for during that read.
            var finished: [() -> Void] = []
            while !waitingInstalls.isEmpty {
                var changedAny = false
                var addedWriting = false
                while !waitingInstalls.isEmpty {
                    let request = waitingInstalls.removeFirst()
                    let result = await installModules(request)
                    finished.append {
                        request.finished(result.installed, result.failure)
                        result.writings.forEach(request.openWriting)
                    }
                    if !result.writings.isEmpty { addedWriting = true }
                    if let summary = result.summary {
                        summaries.append(summary)
                        changedAny = true
                    }
                    // Not installed, it may be here already, and not yet read.
                    if request.download != nil { changedAny = true }
                    if let failure = result.failure { failures.append(failure) }
                }
                if changedAny { await refreshLibrary() }
                // Writings are listed after the rest, and one is opened by
                // its row.
                if addedWriting { await restOfTheLibrary?.value }
            }
            if !failures.isEmpty { errorMessage = failures.joined(separator: "\n\n") }
            // Said even when one of several modules failed: what was
            // installed is installed, and the error names the one that
            // was not.
            moduleInstallMessage = summaries.isEmpty ? nil : summaries.joined(separator: "\n")
            moduleInstallTask = nil
            isImporting = false
            finished.forEach { $0() }
        }
        moduleInstallTask = task
        return task
    }

    /// Installs one request's modules and adds its writings, by whose IDs the
    /// caller opens them. Says what it did, nil for nothing, and what stopped
    /// it or needs knowing. The caller reads the library again.
    private func installModules(
        _ request: ModuleInstallRequest
    ) async -> (installed: [LampInstalledModule], writings: [String], summary: String?, failure: String?) {
        var installed: [LampInstalledModule] = []
        var writings: [(id: String, added: String)] = []
        var notes: [String] = []
        // What became of the pictures a module carried inside it,
        // which core places before the module goes in.
        var media = LampLibraryAddition.MediaTally()
        var unknownEntries = 0
        var showModules = Optional(request.showModules)
        var current: String?
        var failure: String?
        do {
            let scratch = request.temporaryDirectory.appendingPathComponent(
                "lamp-bundle-\(UUID().uuidString)", isDirectory: true
            )
            defer { try? FileManager.default.removeItem(at: scratch) }
            let unpacked = try await Task.detached(priority: .userInitiated) {
                try LampLibraryAddition.unpackingBundles(request.files, into: scratch)
            }.value
            unknownEntries = unpacked.unknownEntries
            for url in unpacked.files {
                current = unpacked.displayName(for: url)
                if request.download == nil, request.files.contains(url),
                   let file = try await Task.detached(operation: { try LampWritingShareFile.open(url) }).value {
                    let addition = try await library.addSharedWriting(file)
                    let added = LampLibraryAddition.sharedWritingAdded(
                        addition.writing.title, mediaFiles: addition.mediaAdded)
                    writings.append((addition.writing.id, added))
                    if let note = LampLibraryAddition.sharedWritingNote(
                        mediaLeftOut: addition.mediaLeftOut, alreadyHere: addition.alreadyHere, fault: addition.fault
                    ) {
                        notes.append(added + " " + note)
                    }
                    continue
                }
                showModules?()
                showModules = nil
                let installation: LampModuleInstallation
                if let download = request.download {
                    guard let new = try await install(url, from: download, begin: request.begin) else { continue }
                    installation = new
                } else {
                    let outcome = if let installController {
                        try await installController.installAsking(from: url, answering: request.answer, library: library)
                    } else {
                        try await library.installAsking(from: url, answering: request.answer)
                    }
                    switch outcome {
                    case .installed(let new): installation = new
                    case .asks(let question):
                        try await hold(url, for: question, in: request.temporaryDirectory)
                        continue
                    }
                }
                // In: a later failure is not this file's.
                current = nil
                let module = installation.module
                installed.append(module)
                media.add(LampLibraryAddition.MediaTally(installation.media))
                if module.kind == .plan {
                    try await library.setPlanSelected(moduleID: module.id, selected: true)
                }
            }
            if let translation = installed.last(where: { $0.kind == .translation }) {
                selectedTranslationID = translation.id
            }
        } catch {
            if let current, case LampLibraryError.reservedModuleIdentifier(let id) = error,
               let held = try? await library.editableModules().first(where: {
                   LampBookMediaFiles.fileSystemKey($0.id) == LampBookMediaFiles.fileSystemKey(id)
               }) {
                failure = "Couldn't install \(current): you already have an editable module named \(held.name)."
                    + " To replace it, delete that module first."
            } else {
                failure = current.map { LampLibraryAddition.installFailure(error, fileName: $0) }
                    ?? error.localizedDescription
            }
        }
        if installed.contains(where: { $0.kind == .notes || $0.kind == .devotional }) {
            await installController?.makeInstalledModulesEditable(library: library)
        }
        if case .pictures = request.download {
            guard let name = installed.first?.name else { return (installed, [], nil, failure) }
            // The offer has gone from the page by now, so pictures left out
            // are said where the reader is.
            return (installed, [], Self.picturesSummary(name, media: media), Self.picturesLeftOut(name, media: media))
        }
        if let failure { notes.append(failure) }
        return (installed, writings.map(\.id), LampLibraryAddition.installSummary(
            installed, media: media, writings: writings.map(\.added),
            notModules: request.others, unknownEntries: unknownEntries
        ), notes.isEmpty ? nil : notes.joined(separator: "\n\n"))
    }

    /// Nil, and nothing changed, where one is held by now or `begin` says no.
    private func install(
        _ file: URL, from download: ModuleInstallRequest.Download, begin: () -> Bool
    ) async throws -> LampModuleInstallation? {
        switch download {
        case .module(let offer):
            if let installController {
                return try await installController.installReporting(
                    from: file, unlessHeld: offer, library: library, begin: begin)
            }
            return begin() ? try await library.installReporting(from: file, unlessHeld: offer) : nil
        case .pictures(let edition):
            if let installController {
                return try await installController.installReporting(
                    pictureEdition: edition, from: file, library: library, begin: begin)
            }
            return begin() ? try await library.installReporting(pictureEdition: edition, from: file) : nil
        }
    }

    /// What to say of a dictionary that has its pictures now. The reader had
    /// the dictionary before, so it isn't said to be installed.
    nonisolated static func picturesSummary(_ name: String, media: LampLibraryAddition.MediaTally) -> String {
        picturesLeftOut(name, media: media) ?? "Added the pictures to “\(name)”."
    }

    /// Nil where every picture went in, or was there already.
    nonisolated static func picturesLeftOut(_ name: String, media: LampLibraryAddition.MediaTally) -> String? {
        let left = media.keptOther + media.inTheWay + media.noPlace
        guard left > 0 else { return nil }
        return "Added the pictures to “\(name)”. " + (left == 1
            ? "1 of them couldn’t be put in place."
            : "\(left) of them couldn’t be put in place.")
    }

    /// Reads a Bible the user has in another format. Reading a whole Bible
    /// takes a second or more, so it happens off the main actor; the sheet
    /// that names it opens when it is done.
    /// A locked SWORD module comes back as a request for its key, and is
    /// read again with it.
    func readTranslation(at url: URL, unlockKey: String? = nil) {
        guard !isReadingTranslation, !isImporting else { return }
        // A finished module offered here is installed rather than told it
        // "isn't a Bible format Lamp can import": it is a Bible, and one Lamp
        // converted already.
        guard !LampLibraryAddition.isModule(url) else {
            install([url])
            return
        }
        isReadingTranslation = true
        errorMessage = nil
        Task {
            do {
                let translation = try await Task.detached(priority: .userInitiated) {
                    try LampTranslationImporter().read(url, unlockKey: unlockKey)
                }.value
                pendingTranslationImport = PendingTranslationImport(
                    sourceName: url.lastPathComponent,
                    translation: translation
                )
            } catch let error as LampTranslationImportError where error.unlockPrompt != nil {
                translationUnlockRequest = TranslationUnlockRequest(url: url, prompt: error.unlockPrompt ?? "")
            } catch {
                errorMessage = error.localizedDescription
            }
            isReadingTranslation = false
        }
    }

    /// Imports a Bible, then the modules opened meanwhile. The task ends
    /// once those are in too; nil while something else is being imported.
    /// `agreed` is the installed edition the person has said it replaces.
    @discardableResult
    func importTranslation(
        _ pending: PendingTranslationImport,
        name: String,
        abbreviation: String,
        language: String,
        replacing agreed: LampModuleRevision?
    ) -> Task<Void, Never>? {
        guard !isImporting else { return nil }
        let destination = LampTranslationImporter.destination(abbreviation: abbreviation, installed: modules)
        let translation = pending.translation
        isImporting = true
        errorMessage = nil
        return Task {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("lamp-translation-import-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let compiled = try await Task.detached(priority: .userInitiated) {
                    try translation.compile(
                        into: directory,
                        id: destination.moduleID,
                        name: name,
                        abbreviation: abbreviation,
                        language: language
                    )
                }.value
                switch try await library.installAsking(from: compiled.outputURL, replacing: agreed) {
                case .installed(let installation):
                    selectedTranslationID = installation.module.id
                    await refreshLibrary()
                    translationImportMessage = translation.report.completionMessage(
                        translationName: name,
                        replaced: destination.replacedModuleID != nil
                    )
                case .asks(let question):
                    try await hold(compiled.outputURL, for: question, in: FileManager.default.temporaryDirectory)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            isImporting = false
            await installWaitingModules(after: errorMessage)?.value
        }
    }

    @discardableResult
    func openDataFile(_ url: URL) -> Task<Void, Never>? {
        guard !isImportingStudyData else { return nil }
        isImportingStudyData = true
        return Task {
            do {
                do {
                    let result = try await library.importPersonalDevotional(from: url)
                    await refreshLibrary()
                    if !result.skipped.isEmpty {
                        let count = result.skipped.count
                        let noun = count == 1 ? "writing" : "writings"
                        let titles = result.skipped.map { item in
                            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                            return title.isEmpty ? "Untitled" : title
                        }.joined(separator: ", ")
                        errorMessage = "Skipped \(count) \(noun) another module already holds: \(titles)"
                    }
                } catch {
                    _ = try await library.importPersonalStudyData(from: url)
                    reloadCurrentChapterStudyData()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            isImportingStudyData = false
        }
    }

    /// Opens a reference in the reader being used.
    ///
    /// Called from windows that are not readers — a search result, a deep
    /// link, a cross-reference in a writing — so it goes to the active reader
    /// rather than to a place of the library's own. With no reader open it is
    /// kept for the next one, which is what used to happen by the library
    /// simply holding the place itself.
    func openReference(_ encodedReference: Int, translationID: String?) {
        guard let activeReader else {
            let parts = LampBibleReferenceFormatter.components(of: encodedReference)
            let translation = translationID
                ?? selectedTranslationID
                ?? translations.first?.id
            guard let translation else { return }
            pendingReaderLocation = ReaderLocation(
                translationID: translation,
                bookNumber: parts.book,
                chapterNumber: parts.chapter,
                verseReference: encodedReference
            )
            return
        }
        let translation = translationID.flatMap { id in
            translations.contains { $0.id == id } ? id : nil
        }
        activeReader.openReference(encodedReference, translationID: translation)
    }

    func importPersonalStudyData(_ urls: [URL]) {
        guard !urls.isEmpty, !isImportingStudyData else { return }
        isImportingStudyData = true
        errorMessage = nil
        studyImportMessage = nil
        Task {
            do {
                var importedCount = 0
                var skippedCount = 0
                for url in urls {
                    let result = try await library.importPersonalStudyData(from: url)
                    importedCount += result.importedCount
                    skippedCount += result.skippedCount
                }
                await refreshHeldItemCaptions()
                studyImportMessage = skippedCount == 0
                    ? "Imported \(importedCount) note or highlight entr\(importedCount == 1 ? "y" : "ies")."
                    : "Imported \(importedCount); kept \(skippedCount) existing entr\(skippedCount == 1 ? "y" : "ies")."
            } catch {
                errorMessage = error.localizedDescription
            }
            // The files before one that failed are in.
            reloadCurrentChapterStudyData()
            isImportingStudyData = false
        }
    }

    /// Reads the chosen Markdown files or folders and plans their import,
    /// for the review sheet. Nothing is written here.
    func planWritingImport(_ urls: [URL]) {
        // Not over an import already waiting to be chosen, an agent's
        // included: it would replace that one's sheet.
        guard !urls.isEmpty, !isImportingStudyData, pendingWritingImport == nil else { return }
        isImportingStudyData = true
        errorMessage = nil
        studyImportMessage = nil
        Task {
            do {
                let files = try await Task.detached {
                    try urls.flatMap { url in
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        return try LampWritingImport.files(at: url)
                    }
                }.value
                guard !files.isEmpty else {
                    throw LampLibraryError.invalidPersonalContent("There are no Markdown files there.")
                }
                let plan = try await LampWritingImport.plan(
                    files, in: library, workspace: LampMacWritingImportWorkspace(libraryRootURL: library.rootURL)
                )
                pendingWritingImport = PendingWritingImport(
                    sourceName: urls.count == 1
                        ? urls[0].lastPathComponent
                        : "\(urls.count) Items",
                    plan: plan
                )
            } catch {
                errorMessage = error.localizedDescription
            }
            isImportingStudyData = false
        }
    }

    func applyWritingImport(_ pending: PendingWritingImport, selecting itemIDs: Set<String>) {
        guard !itemIDs.isEmpty else { return }
        let importing = WritingActivity(pending.plan.items.filter { itemIDs.contains($0.id) }.map(\.writingID))
        isImportingStudyData = true
        Task {
            defer { withExtendedLifetime(importing) {} }
            defer { decksMayHaveChanged() }
            do {
                let result = try await LampWritingImport.apply(
                    pending.plan, selecting: itemIDs, to: LampMacWritingImportStore(library: library),
                    workspace: LampMacWritingImportWorkspace(libraryRootURL: library.rootURL)
                )
                // Each deck read back from the library, off the main thread.
                let libraryRoot = library.rootURL
                let outcome = await Task.detached {
                    LampWritingImportRequests.Outcome(
                        requestID: pending.requestID ?? "", result: result, libraryRoot: libraryRoot
                    )
                }.value
                decideWritingImportRequest(pending, outcome: outcome)
                if let applicationSupportURL = agentApplicationSupportURL {
                    try? LampWritingImportUndoHistory.record(
                        result.undo, sourceName: pending.sourceName,
                        inApplicationSupport: applicationSupportURL
                    )
                    refreshWritingImportUndo()
                }
                await refreshLibrary()
                // After the review sheet has gone, so the two are not shown
                // at once; still importing meanwhile, so no agent's import is
                // taken in between. The next waits for this one to be closed.
                try? await Task.sleep(for: .milliseconds(400))
                writingImportReceipt = WritingImportReceipt(sourceName: pending.sourceName, outcome: outcome)
                isImportingStudyData = false
            } catch {
                errorMessage = error.localizedDescription
                isImportingStudyData = false
                await showNextWritingImport()
            }
        }
    }

    /// The result sheet closed: the next import waiting, if any.
    func closeWritingImportReceipt() {
        writingImportReceipt = nil
        Task { await showNextWritingImport() }
    }

    /// The import Undo Last Import would undo, if any.
    @Published private(set) var lastWritingImport: LampWritingImportUndoHistory.Entry?

    func refreshWritingImportUndo() {
        lastWritingImport = agentApplicationSupportURL.flatMap {
            LampWritingImportUndoHistory.entries(inApplicationSupport: $0).first
        }
    }

    /// Undoes the most recent writing import: what it made goes, what it
    /// changed is put back, and anything changed since is left and named.
    func undoLastWritingImport() {
        guard let applicationSupportURL = agentApplicationSupportURL,
              let entry = lastWritingImport, !isImportingStudyData else { return }
        // Not while an editor has any of its writings: the undo weighs only
        // what is on disk, which an open editor's typing, recordings and
        // companion documents are not yet. Asked again once they are closed.
        let open = writingsOpen(against: entry.undo)
        guard open.isEmpty else {
            studyImportMessage = Self.undoRefusal(open)
            return
        }
        // Barred with nothing awaited since the look, so no editor opens
        // one while the undo weighs it.
        let weighed = Self.writingIDs(of: entry.undo)
        WritingChatTurns.bar(weighed)
        isImportingStudyData = true
        studyImportMessage = nil
        Task {
            defer { WritingChatTurns.lift(weighed) }
            defer { decksMayHaveChanged() }
            do {
                let result = try await LampWritingImport.undo(
                    entry.undo,
                    in: LampMacWritingImportStore(library: library),
                    workspace: LampMacWritingImportWorkspace(libraryRootURL: library.rootURL)
                )
                // Kept while a file's taking back failed part way, so the
                // undo can be asked again and finish it.
                if result.failedFiles.isEmpty {
                    LampWritingImportUndoHistory.forget(id: entry.id, inApplicationSupport: applicationSupportURL)
                }
                try? LampWritingImportUndoHistory.carry(
                    restored: result.restored, inApplicationSupport: applicationSupportURL
                )
                refreshWritingImportUndo()
                await refreshLibrary()
                var message = "Undid the import from \(entry.sourceName): \(result.undone.count) taken away or put back as before."
                if !result.kept.isEmpty {
                    message += " Left as \(result.kept.count == 1 ? "it is" : "they are"), changed since: \(result.kept.joined(separator: ", "))."
                }
                if !result.removedFiles.isEmpty {
                    message += " Took back \(result.removedFiles.count) document\(result.removedFiles.count == 1 ? "" : "s") or source\(result.removedFiles.count == 1 ? "" : "s") it added."
                }
                if !result.keptFiles.isEmpty {
                    message += " " + result.keptFiles.joined(separator: " ")
                }
                if !result.goneFiles.isEmpty {
                    message += " No longer in the writing\u{2019}s workspace, so not taken back: \(result.goneFiles.joined(separator: ", "))."
                }
                if !result.failedFiles.isEmpty {
                    message += " " + result.failedFiles.joined(separator: " ") + " Undo it again to finish."
                }
                studyImportMessage = message
            } catch {
                errorMessage = error.localizedDescription
            }
            isImportingStudyData = false
        }
    }

    func cancelWritingImport(_ pending: PendingWritingImport) {
        decideWritingImportRequest(pending, outcome: .init(
            requestID: pending.requestID ?? "", imported: [], refused: [], cancelled: true
        ))
        Task { await showNextWritingImport() }
    }

    /// Once an import is decided and written, the next one waiting, if any.
    /// A moment after, so the sheet just closed has gone before the next
    /// one is presented.
    private func showNextWritingImport() async {
        try? await Task.sleep(for: .milliseconds(400))
        await takeInRequestedWritingImport()
    }

    /// Leaves what the person chose for the agent that asked.
    private func decideWritingImportRequest(
        _ pending: PendingWritingImport,
        outcome: LampWritingImportRequests.Outcome
    ) {
        guard pending.requestID != nil, let applicationSupportURL = agentApplicationSupportURL else { return }
        do {
            try LampWritingImportRequests.decide(outcome, inApplicationSupport: applicationSupportURL)
        } catch {
            errorMessage = "Could not record the writing import\u{2019}s review: \(error.localizedDescription)"
        }
    }

    /// Shows the oldest writing import an agent has asked for, for review.
    /// One at a time, and never over an import the person is choosing.
    /// Behind the AI switch: an agent's import is an AI feature; the Import
    /// window's own files are not.
    func takeInRequestedWritingImport() async {
        guard settleAIFeatures(), let applicationSupportURL = agentApplicationSupportURL,
              pendingWritingImport == nil, writingImportReceipt == nil, !isImportingStudyData,
              !isTakingInWritingImport,
              let request = LampWritingImportRequests.pending(
                inApplicationSupport: applicationSupportURL
              ).first else { return }
        // Claimed before the plan suspends, so a second take-in — Lamp coming
        // to the front as it launches — cannot plan the same request too.
        isTakingInWritingImport = true
        defer { isTakingInWritingImport = false }
        do {
            let plan = try await LampWritingImport.plan(
                LampWritingImportRequests.importFiles(of: request, inApplicationSupport: applicationSupportURL),
                in: library, workspace: LampMacWritingImportWorkspace(libraryRootURL: library.rootURL)
            )
            // Asked again after the wait: the switch may have been turned
            // off, the person may have started an import of their own, and
            // the request may have been decided elsewhere.
            guard settleAIFeatures(), pendingWritingImport == nil, writingImportReceipt == nil,
                  !isImportingStudyData,
                  LampWritingImportRequests.status(
                    id: request.id, inApplicationSupport: applicationSupportURL
                  ) == .waiting else { return }
            pendingWritingImport = PendingWritingImport(
                sourceName: request.sourceName,
                plan: plan,
                requestID: request.id,
                note: request.note
            )
        } catch {
            errorMessage = "Could not read the writing import an agent asked for: \(error.localizedDescription)"
        }
    }

    func importPersonalMarkdown(_ urls: [URL], as kind: LampPersonalMarkdownKind) {
        guard !urls.isEmpty, !isImportingStudyData else { return }
        isImportingStudyData = true
        errorMessage = nil
        studyImportMessage = nil
        Task {
            do {
                var importedCount = 0
                for url in urls {
                    let result = try await library.importPersonalMarkdown(from: url, as: kind)
                    importedCount += result.importedCount
                }
                switch kind {
                case .notes:
                    studyImportMessage = "Imported \(importedCount) Markdown note entr\(importedCount == 1 ? "y" : "ies")."
                case .devotionals:
                    studyImportMessage = "Imported \(importedCount) Markdown writing entr\(importedCount == 1 ? "y" : "ies")."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            // What was read before one that failed is in.
            switch kind {
            case .notes: reloadCurrentChapterStudyData()
            case .devotionals: await refreshLibrary()
            }
            isImportingStudyData = false
        }
    }

    @discardableResult
    func remove(_ module: LampInstalledModule) -> Task<Void, Never> {
        Task {
            do {
                try await library.removeQueuingForSync(module)
                if selectedTranslationID == module.id {
                    selectedTranslationID = nil
                    selectedBookNumber = nil
                    chapter = nil
                    highlightsByReference = [:]
                    installedHighlightsByReference = [:]
                }
                await refreshLibrary()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }


    /// Stops any running search and empties the results.
    ///
    /// For a caller that has taken over the list — the Strong's analysis
    /// shows its own occurrences — so that a search already in flight does
    /// not land afterwards and replace them.
    func clearModuleSearch() {
        moduleSearchTask?.cancel()
        moduleSearchTask = nil
        moduleSearchResults = []
        moduleSearchKindsWithMore = []
        moduleSearchCutKinds = []
        moduleSearchScripture = nil
        isModuleSearching = false
    }

    /// The modules a search may look in: all of them (nil) unless some are
    /// hidden, then every module but those, and the reader's own notes,
    /// writing and highlights. Given to core rather than filtered from its
    /// answer, so a hidden module's matches never take a place a shared page
    /// gives out.
    func searchableModuleIDs() async throws -> Set<String>? {
        guard !hiddenModuleIDs.isEmpty else { return nil }
        let personalSetIDs = Set((try await library.highlightSets()).map(\.id))
        return Set(modules.filter { !hiddenModuleIDs.contains($0.id) }.map(\.id))
            .union(["personal-notes", "personal-devotionals"])
            .union(personalSetIDs)
            .union(editableModules.map(\.id))
    }

    /// The themes of my highlight sets, one per mark, the first name kept:
    /// what Search finds highlights by besides colours and styles.
    func highlightThemesForSearch() async -> [LampHighlightTheme] {
        var seen = Set<LampHighlightMark>()
        var themes: [LampHighlightTheme] = []
        for set in (try? await library.highlightSets()) ?? [] {
            for theme in (try? await library.highlightThemes(setID: set.id)) ?? []
            where seen.insert(LampHighlightMark(color: theme.color, style: theme.style)).inserted {
                themes.append(theme)
            }
        }
        return themes
    }

    /// Searches the modules after the typing delay, and returns the search
    /// running, for a caller that goes on only once it has answered or been
    /// replaced: nil where there is nothing to search and the results are
    /// emptied at once.
    @discardableResult
    func searchModules(
        _ query: String,
        kind: LampModuleKind? = nil,
        moduleID: String? = nil,
        dictionaryScope: LampDictionaryShelf.Scope? = nil,
        bookRange: ClosedRange<Int>? = nil,
        strongsKey: String? = nil,
        highlightColors: Set<String>? = nil,
        highlightStyles: Set<LampHighlightStyle>? = nil,
        highlightThemes: Set<LampHighlightMark>? = nil,
        listsHighlights: Bool = false,
        devotionalCriteria: LampDevotionalSearchCriteria = .init()
    ) -> Task<Void, Never>? {
        moduleSearchTask?.cancel()
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // A date, tag or category is a search in its own right: core answers
        // one now, and without this the fields did nothing on their own.
        guard !trimmedQuery.isEmpty
            || strongsKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            || highlightColors?.isEmpty == false
            || highlightStyles?.isEmpty == false || highlightThemes?.isEmpty == false || listsHighlights
            || devotionalCriteria != LampDevotionalSearchCriteria() else {
            moduleSearchResults = []
            moduleSearchKindsWithMore = []
            moduleSearchCutKinds = []
            moduleSearchScripture = nil
            isModuleSearching = false
            return nil
        }
        // Scripture from the reading translation, on the page of every kind.
        let reading = kind == nil ? readingTranslationID : nil
        let request = ModuleSearchRequest(
            dictionaryScope: dictionaryScope,
            query: trimmedQuery, kind: kind, moduleID: moduleID, bookRange: bookRange,
            strongsKey: strongsKey, highlightColors: highlightColors,
            highlightStyles: highlightStyles, highlightThemes: highlightThemes, listsHighlights: listsHighlights,
            devotionalCriteria: devotionalCriteria, readingTranslationID: reading
        )
        // A search asked again — a Search tab chosen again, mostly — shows
        // what it found last time at once, then runs again quietly in case a
        // note or a writing has changed since. Switching tabs used to leave
        // the last tab's results up for the typing delay, then swap them.
        let recent = recentModuleSearches.last { $0.request == request }
        if let recent {
            show(recent.answer)
            isModuleSearching = false
        } else {
            isModuleSearching = true
        }
        let search = Task {
            do {
                // The delay is for typing; a search already on screen is only
                // being checked.
                if recent == nil { try await Task.sleep(for: .milliseconds(250)) }
                let includedModuleIDs: Set<String>?
                var includesArticles = DictionaryArticleSearch.includesArticles
                if let dictionaryScope, kind == .dictionary {
                    let shelf = try await dictionaryCatalog(for: dictionaryInventory).shelf
                    let plan = shelf.searchPlan(for: trimmedQuery, in: dictionaryScope)
                    includedModuleIDs = Set(plan.entries.map(\.string))
                    includesArticles = !plan.articles.isEmpty
                } else if let moduleID {
                    includedModuleIDs = [moduleID]
                } else {
                    includedModuleIDs = try await searchableModuleIDs()
                }
                // Across every kind, a page shared among the kinds that
                // matched, each kind's best, a dozen or so each: one merged
                // list cut at 250 gave a common word's every place to
                // Scripture, and commentaries and books matched unseen, but a
                // 250 shared would bury the second shelf fifty rows down (the
                // phone measured it at 100). "More in …" carries the depth:
                // one kind, chosen, gets a page of 250 to itself.
                let results: [LampModuleSearchResult]
                let kindsWithMore: Set<LampModuleKind>
                let cutKinds: Set<LampModuleKind>
                var scripture: ModuleSearchScripture?
                if let kind {
                    results = try await library.searchModules(
                        query: trimmedQuery,
                        kinds: [kind],
                        moduleIDs: includedModuleIDs,
                        bookRange: bookRange,
                        strongsKey: strongsKey,
                        highlightColors: highlightColors,
                        highlightStyles: highlightStyles,
                        highlightThemes: highlightThemes,
                        listsHighlights: listsHighlights,
                        devotionalCriteria: devotionalCriteria,
                        includesCommentaryFrontMatter: CommentaryFrontMatterSearch.includesFrontMatter,
                        includesDictionaryArticles: includesArticles,
                        limit: 250
                    )
                    kindsWithMore = []
                    cutKinds = []
                } else {
                    // Scripture from the reading translation: every
                    // translation searched together put the same verse on
                    // the page once per translation. "More in Scripture" has
                    // them all.
                    let groups = try await library.searchModulesByKind(
                        query: trimmedQuery,
                        moduleIDs: includedModuleIDs,
                        bookRange: bookRange,
                        strongsKey: strongsKey,
                        highlightColors: highlightColors,
                        highlightStyles: highlightStyles,
                        highlightThemes: highlightThemes,
                        listsHighlights: listsHighlights,
                        devotionalCriteria: devotionalCriteria,
                        preferredTranslationID: reading,
                        includesCommentaryFrontMatter: CommentaryFrontMatterSearch.includesFrontMatter,
                        includesDictionaryArticles: DictionaryArticleSearch.includesArticles,
                        limit: 60
                    )
                    results = groups.flatMap(\.results)
                    kindsWithMore = Set(groups.filter { $0.hasMore || !$0.alsoInTranslationIDs.isEmpty }.map(\.kind))
                    cutKinds = Set(groups.filter(\.hasMore).map(\.kind))
                    scripture = groups.first { $0.kind == .translation }?.translationID.map { shown in
                        ModuleSearchScripture(
                            translationID: shown,
                            readingTranslationID: reading,
                            alsoIn: groups.first { $0.kind == .translation }?.alsoInTranslationIDs ?? []
                        )
                    }
                }
                guard !Task.isCancelled else { return }
                let answer = ModuleSearchAnswer(
                    results: results, kindsWithMore: kindsWithMore, cutKinds: cutKinds, scripture: scripture
                )
                recentModuleSearches.removeAll { $0.request == request }
                recentModuleSearches.append((request, answer))
                if recentModuleSearches.count > 8 { recentModuleSearches.removeFirst() }
                show(answer)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                moduleSearchResults = []
                moduleSearchKindsWithMore = []
                moduleSearchCutKinds = []
                moduleSearchScripture = nil
            }
            if !Task.isCancelled { isModuleSearching = false }
        }
        moduleSearchTask = search
        return search
    }

    /// Puts a search's answer on screen, publishing only what changed: a
    /// search shown from the recent ones and run again unchanged would
    /// otherwise lay the list out twice.
    private func show(_ answer: ModuleSearchAnswer) {
        if moduleSearchResults != answer.results { moduleSearchResults = answer.results }
        if moduleSearchKindsWithMore != answer.kindsWithMore { moduleSearchKindsWithMore = answer.kindsWithMore }
        if moduleSearchCutKinds != answer.cutKinds { moduleSearchCutKinds = answer.cutKinds }
        if moduleSearchScripture != answer.scripture { moduleSearchScripture = answer.scripture }
    }

    /// The translation being read: the reader's open one, else the last
    /// chosen. What Search's page of every kind takes Scripture from.
    var readingTranslationID: String? {
        activeReader?.selectedTranslationID ?? selectedTranslationID
    }

    func focusVerse(_ reference: Int?) {
        selectedVerseReference = reference
    }

    /// `lookupMark` is the words in `reader` the lookup was clicked on.
    func requestDictionaryLookup(
        keys: [String], word: String? = nil, subKeys: [String] = [],
        lookupMark: ReaderLookupMark? = nil, in reader: ReaderWorkspace? = nil
    ) {
        let normalizedKeys = keys
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
        guard !normalizedKeys.isEmpty else { return }
        dictionaryLookupRequest = DictionaryLookupRequest(
            keys: normalizedKeys, word: word, subKeys: subKeys,
            lookupMark: reader == nil ? nil : lookupMark, markedReader: reader.map(ObjectIdentifier.init)
        )

        // Start the lookup on the click, rather than leaving it until the dictionary
        // pane exists. The pane's own load does not get a turn until the study column
        // has mounted and laid out — measured at 130–210 ms after the click. This
        // call does not touch the main actor, so the query runs during that window
        // instead of after it.
        lexiconMappingStore.prefetch(sourceKeys: normalizedKeys)
    }

    /// Strong's-to-lexicon mappings for a key, fetched once and remembered.
    func lexiconMappings(sourceKey: String) async throws -> [String] {
        try await lexiconMappingStore.mappings(sourceKey: sourceKey)
    }

    func consumeDictionaryLookupRequest(_ request: DictionaryLookupRequest) {
        guard dictionaryLookupRequest?.id == request.id else { return }
        dictionaryLookupRequest = nil
    }

    /// A chapter of another translation, with its highlights, for reading
    /// beside the selected one. Asked for by the reader rather than kept here:
    /// nothing else in the library follows it.
    func companionChapter(
        translationID: String,
        book: Int,
        chapter: Int
    ) async throws -> (chapter: LampChapter, highlights: [LampVerseHighlight]) {
        async let chapterRequest = library.chapter(
            moduleID: translationID,
            bookNumber: book,
            chapterNumber: chapter
        )
        async let highlightsRequest = library.verseHighlights(
            translationID: translationID,
            bookNumber: book,
            chapterNumber: chapter
        )
        let (loadedChapter, personalHighlights) = try await (chapterRequest, highlightsRequest)
        var installedHighlights: [LampVerseHighlight] = []
        for highlightsModule in highlightModules {
            installedHighlights += (try? await library.moduleVerseHighlights(
                moduleID: highlightsModule.id,
                bookNumber: book,
                chapterNumber: chapter
            )) ?? []
        }
        // Installed first, as `highlights(for:)` lays them, so the reader's
        // own are drawn over them.
        return (loadedChapter, installedHighlights + personalHighlights)
    }

    /// `translationID`: the translation the verse is read in. A highlight of
    /// the reader's own marks words by where they fall in the translation it
    /// was made in, and the library holds the chapters of every tab and
    /// window, so one is drawn on that translation's text alone. Nil for
    /// every translation's.
    func highlights(for reference: Int, in translationID: String? = nil) -> [LampVerseHighlight] {
        (installedHighlightsByReference[reference] ?? [])
            + personalHighlights(for: reference, in: translationID)
    }

    func personalHighlights(for reference: Int, in translationID: String? = nil) -> [LampVerseHighlight] {
        let highlights = highlightsByReference[reference] ?? []
        guard let translationID else { return highlights }
        // By translation, not by exact id: a highlight carries the id its
        // translation had first, so an exact test dropped every highlight
        // made before the rename.
        return highlights.filter {
            LampTranslationID.sameTranslation($0.translationID, translationID)
        }
    }

    /// Every verse in the chapter with a note of either kind, including any
    /// the translation being read leaves out.
    var notedReferences: Set<Int> {
        noteReferences.union(editableNotesByReference.keys).union(installedNotesByReference.keys)
    }

    func hasPersonalNote(for reference: Int) -> Bool {
        noteReferences.contains(reference)
    }

    func hasOwnNote(for reference: Int) -> Bool {
        hasPersonalNote(for: reference) || editableNotesByReference[reference]?.isEmpty == false
    }

    var preferredNoteModuleID: String {
        get {
            guard let id = storedNoteModuleID,
                  editableNoteModules.contains(where: { LampExactID($0.id) == LampExactID(id) })
            else { return LampPersonalModule.notes.id }
            return id
        }
        set {
            defaults.set(newValue, forKey: "notes.moduleID")
            // Published only for a change, which draws every window again.
            if storedNoteModuleID != newValue { storedNoteModuleID = newValue }
        }
    }

    func noteModuleName(_ id: String) -> String {
        if id == LampPersonalModule.notes.id { return LampPersonalModule.notes.name }
        let key = LampExactID(id)
        return editableNoteModules.first { LampExactID($0.id) == key }?.name
            ?? noteModules.first { LampExactID($0.id) == key }?.name ?? id
    }

    func installedNotes(for reference: Int) -> [LampVerseNote] {
        installedNotesByReference[reference] ?? []
    }

    func hasInstalledNote(for reference: Int) -> Bool {
        installedNotesByReference[reference]?.isEmpty == false
    }

    func personalNote(
        for reference: Int, moduleID: String = LampPersonalModule.notes.id
    ) async throws -> LampVerseNote? {
        try await library.verseNotes(reference: reference, moduleID: moduleID).first
    }

    /// `mediaJSON` nil leaves the note's media as it is, so a caller that
    /// only edits text cannot take the pictures off it. Returns the note as
    /// stored, or nil when the save was empty and removed it.
    @discardableResult
    func savePersonalNote(
        reference: Int,
        moduleID: String = LampPersonalModule.notes.id,
        title: String?,
        content: String,
        verseReferences: [Int],
        footnotes: [LampVerseFootnote],
        mediaJSON: String? = nil
    ) async throws -> LampVerseNote? {
        let note = try await library.setPersonalVerseNote(
            reference: reference,
            moduleID: moduleID,
            title: title,
            content: content,
            verseReferences: verseReferences,
            footnotes: footnotes,
            mediaJSON: mediaJSON
        )
        recordNote(note, reference: reference, moduleID: moduleID)
        await publishNotesAndHighlightsIfChanged()
        await refreshHeldItemCaptions()
        return note
    }

    /// Saves an edit only over the note it was begun from, for a save nobody
    /// asked for (`LampLibrary.savePersonalVerseNote(_:reference:moduleID:over:)`).
    func savePersonalNote(
        _ edit: LampLibrary.VerseNoteEdit, reference: Int, moduleID: String, over held: LampVerseNote?
    ) async throws -> LampHeldNoteSave {
        let save = try await library.savePersonalVerseNote(edit, reference: reference, moduleID: moduleID, over: held)
        guard case .saved(let note) = save else { return save }
        recordNote(note, reference: reference, moduleID: moduleID)
        await publishNotesAndHighlightsIfChanged()
        await refreshHeldItemCaptions()
        return save
    }

    /// Deletes a verse's note if `isAsked` says it is the one the reader was
    /// asked about. Returns the note it left if not.
    func deletePersonalNote(
        reference: Int, moduleID: String, if isAsked: @Sendable (LampVerseNote) -> Bool
    ) async throws -> LampVerseNote? {
        let kept = try await library.deleteNote(on: reference, in: moduleID, if: isAsked)
        recordNote(kept, reference: reference, moduleID: moduleID)
        await publishNotesAndHighlightsIfChanged()
        await refreshHeldItemCaptions()
        return kept
    }

    /// `note` is the one now in My Notes, or nil where the draft was empty.
    /// `held` is the version of the module's note that the draft was over.
    func recoverNote(
        _ draft: LampVerseNote, over held: LampVerseNote?
    ) async throws -> (note: LampVerseNote?, appended: Bool, droppedPictures: Bool) {
        let recovery = try await library.recoverNote(draft, over: held)
        await publishNotesAndHighlightsIfChanged()
        recordNote(nil, reference: draft.reference, moduleID: draft.moduleID)
        guard let recovery else { return (nil, false, false) }
        recordNote(recovery.note, reference: draft.reference, moduleID: LampPersonalModule.notes.id)
        await refreshHeldItemCaptions()
        return (recovery.note, recovery.appended, recovery.droppedPictures)
    }

    private func recordNote(_ note: LampVerseNote?, reference: Int, moduleID: String) {
        chapterRevision += 1
        if moduleID != LampPersonalModule.notes.id {
            var notes = editableNotesByReference[reference] ?? []
            notes.removeAll { LampExactID($0.moduleID) == LampExactID(moduleID) }
            if let note {
                let order = editableNoteModules.map { LampExactID($0.id) }
                let rank = order.firstIndex(of: LampExactID(moduleID)) ?? order.count
                let index = notes.firstIndex { (order.firstIndex(of: LampExactID($0.moduleID)) ?? order.count) > rank }
                notes.insert(note, at: index ?? notes.endIndex)
            }
            editableNotesByReference[reference] = notes.isEmpty ? nil : notes
        } else {
            personalNoteModified[reference] = note?.lastModified
            if note == nil { noteReferences.remove(reference) }
            else { noteReferences.insert(reference) }
        }
    }

    /// Highlights words, a span to a verse, in place of `replaced`: every
    /// change is made, or none is. A deletion kept from a choice that failed
    /// would lose the reader's highlights here, and by sync everywhere.
    ///
    /// They go in the translation's default set. A highlight in `replaced`
    /// that has gone meanwhile is passed over.
    func highlight(
        _ spans: [ReaderHighlightMarks.Span], replacing replaced: [LampVerseHighlight],
        style: LampHighlightStyle, color: String, translationID: String
    ) async throws {
        let set = try await library.ensureDefaultHighlightSet(translationID: translationID)
        try await library.replaceVerseHighlights(
            replaced.map(\.key),
            with: spans.map {
                .init(setID: set.id, reference: $0.reference, startOffset: $0.start, endOffset: $0.end,
                      style: style, color: color)
            },
            requiringOld: false
        )
        for reference in Set(spans.map(\.reference) + replaced.map(\.reference)).sorted() {
            try await reloadHighlights(reference, translationID: translationID)
        }
    }

    func saveVerseHighlight(
        reference: Int,
        startOffset: Int,
        endOffset: Int,
        style: LampHighlightStyle,
        color: String,
        setID: String,
        translationID asked: String? = nil
    ) async throws {
        // The translation the words were chosen in, where the caller knows it:
        // the reader may have moved on by the time this runs.
        guard let translationID = asked ?? selectedTranslationID else { return }
        // Only the default set is made where it is missing. Any other was
        // there to be chosen, so one that has gone was deleted, and stays so.
        let highlight = LampExactID.same(setID, Self.defaultHighlightSetID(of: translationID))
            ? try await library.saveVerseHighlight(
                translationID: translationID, reference: reference, startOffset: startOffset, endOffset: endOffset,
                style: style, color: color, setID: setID
            )
            : try await library.saveVerseHighlight(inExistingSet: .init(
                setID: setID, reference: reference, startOffset: startOffset, endOffset: endOffset,
                style: style, color: color
            ))
        await publishNotesAndHighlightsIfChanged()
        // A highlight records the translation by its first id; the one read
        // may be named by its new one.
        guard let selected = selectedTranslationID,
              LampTranslationID.sameTranslation(selected, translationID) else { return }
        if !LampExactID.same(highlight.setID, setID) {
            // The fold may have moved or joined other rows still on screen.
            try await reloadHighlights(reference, translationID: translationID)
            return
        }
        highlightsByReference[reference, default: []].append(highlight)
        highlightsByReference[reference]?.sort {
            ($0.startOffset, $0.endOffset, $0.id) < ($1.startOffset, $1.endOffset, $1.id)
        }
    }

    /// Named by the translation's first ID, as every device names it.
    static func defaultHighlightSetID(of translationID: String) -> String {
        "personal-highlights:\(LampTranslationID.original(translationID))"
    }

    /// Removes a set of the reader's own, and every highlight in it.
    ///
    /// The default set is not offered for deletion: it is where an ordinary
    /// highlight goes, so removing it would mean the next highlight recreated
    /// it with nothing in it.
    func deleteHighlightSet(id: String) async throws {
        // By the set's own translation: the reader may have moved to another
        // since the set was chosen.
        let set = try await library.highlightSets().first { LampExactID.same($0.id, id) }
        if let set, LampExactID.same(id, Self.defaultHighlightSetID(of: set.translationID)) { return }
        // Sync can have joined the default to another set named as one, where
        // ordinary highlights go from then on.
        if let set, id.utf8.starts(with: "personal-highlights:".utf8) {
            do {
                let primary = try await library.ensureDefaultHighlightSet(translationID: set.translationID)
                if LampExactID.same(id, primary.id) {
                    throw LampLibraryError.invalidPersonalContent("This set can’t be deleted, because new highlights are saved in it.")
                }
            } catch LampLibraryError.highlightSetNotFound {
                // The one it was joined to has gone, so it isn't this one.
            }
        }
        try await library.deleteHighlightSet(id: id)
        await publishNotesAndHighlightsIfChanged()
        for (reference, highlights) in highlightsByReference {
            let kept = highlights.filter { !LampExactID.same($0.setID, id) }
            if kept.isEmpty {
                highlightsByReference.removeValue(forKey: reference)
            } else {
                highlightsByReference[reference] = kept
            }
        }
    }

    // A fold can keep the survivor's identical row. Address the mark by
    // key and reread the verse because a move can also join an existing mark.
    func restyleVerseHighlight(
        _ old: LampVerseHighlight, color: String, style: LampHighlightStyle
    ) async throws {
        try await library.moveVerseHighlight(from: old.key, to: .init(
            setID: old.setID, reference: old.reference, startOffset: old.startOffset,
            endOffset: old.endOffset, style: style, color: color
        ))
        try await reloadHighlights(old.reference, translationID: old.translationID)
    }

    func deleteVerseHighlight(_ highlight: LampVerseHighlight) async throws {
        try await library.deleteVerseHighlight(key: highlight.key)
        try await reloadHighlights(highlight.reference, translationID: highlight.translationID)
    }

    private func reloadHighlights(_ reference: Int, translationID: String) async throws {
        await publishNotesAndHighlightsIfChanged()
        let marks = try await library.verseHighlights(translationID: translationID, reference: reference)
        func isOurs(_ id: String) -> Bool { LampTranslationID.sameTranslation(id, translationID) }
        let shown = highlightsByReference[reference] ?? []
        // Another window can draw this translation while a search here edits
        // its mark. A translation no page has loaded stays out.
        guard selectedTranslationID.map(isOurs) == true || shown.contains(where: { isOurs($0.translationID) })
        else { return }
        let updated = shown.filter { !isOurs($0.translationID) } + marks
        highlightsByReference[reference] = updated.isEmpty ? nil : updated
    }

    /// Adds a plan made in Lamp, includes it in Today, and reads the library
    /// again so it appears in the list.
    ///
    /// Core installs a made plan as an ordinary plan module — it syncs, and is
    /// ticked off, like any other — and does not select it. Selecting is this
    /// app's decision: someone who has just made a plan means to read it.
    @discardableResult
    func addReadingPlan(_ draft: LampReadingPlanDraft) async throws -> String {
        let module = try await library.installReadingPlan(draft)
        try await library.setPlanSelected(moduleID: module.id, selected: true)
        await refreshLibrary()
        return module.id
    }

    /// Adds the reading plans other apps have asked for.
    ///
    /// `add_reading_plan` runs in the MCP helper, a process of its own that
    /// must not install into the library Lamp has open, so it writes down what
    /// was asked for and this installs it. Called when the library is first
    /// read and whenever a plans view appears, which is where someone who
    /// asked for a plan will go looking for it.
    ///
    /// A request core refuses is forgotten rather than kept: words that could
    /// not be laid out today will not lay out tomorrow, and a plan nobody can
    /// use should not greet every launch with the same complaint. Any other
    /// failure — the install itself — is left to be tried again.
    func takeInRequestedReadingPlans() async {
        // Plans asked for by an agent in another app wait while AI features
        // are off, and arrive once they are on again.
        guard settleAIFeatures(), let applicationSupportURL = agentApplicationSupportURL else { return }
        let waiting = LampReadingPlanAdditions.pending(
            inApplicationSupport: applicationSupportURL
        )
        guard !waiting.isEmpty else { return }
        var added: [String] = []
        var refused: [String] = []
        for addition in waiting {
            do {
                let draft = try addition.request.request().draft(id: addition.id)
                try await library.installReadingPlan(draft)
                try await library.setPlanSelected(moduleID: addition.id, selected: true)
                LampReadingPlanAdditions.forget(
                    id: addition.id, inApplicationSupport: applicationSupportURL
                )
                added.append(draft.plan.name)
            } catch let error as LampReadingPlanError {
                LampReadingPlanAdditions.forget(
                    id: addition.id, inApplicationSupport: applicationSupportURL
                )
                refused.append(error.localizedDescription)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        if !added.isEmpty { await refreshLibrary() }
        if let message = LampReadingPlanAdditions.summary(added: added, refused: refused) {
            addedPlanMessage = message
        }
    }

    /// Starts a writing, carrying a reader chat's conversation into it where
    /// one is named.
    ///
    /// The conversation is copied first and the writing saved after, so a
    /// copy that fails leaves no writing behind that is missing what it was
    /// started for. Only a save that did not happen takes the copy away
    /// again: once the writing is in the library, the copy is its
    /// conversation, whatever goes wrong after.
    ///
    /// `providerID` is whose conversation in the chat comes across; nil
    /// means the one the chat is on now.
    @discardableResult
    func startWriting(
        id: String = UUID().uuidString,
        title: String,
        category: String? = nil,
        draft: String? = nil,
        fromReaderChat chatID: UUID? = nil,
        upTo turn: UUID? = nil,
        providerID: String? = nil
    ) async throws -> LampDevotional {
        let workspace = LampWritingWorkspace.url(libraryRootURL: library.rootURL, writingID: id)
        let starting = WritingActivity([id])
        defer { withExtendedLifetime(starting) {} }
        let hadWorkspace = FileManager.default.fileExists(atPath: workspace.path)
        func takeBackCopy() {
            if chatID != nil, !hadWorkspace { try? FileManager.default.removeItem(at: workspace) }
        }
        if let chatID {
            // Checked here, with nothing between it and the copy that could
            // let a reply begin: a message being prepared when the reader
            // confirmed can start sending at any suspension, and copied then
            // the conversation would end at its unanswered question.
            guard !KeptAgentChats.isRunning(in: ReaderChatWorkspaceStore.workspaceURL(
                libraryRootURL: library.rootURL, chatID: chatID
            )) else {
                throw ReaderChatWritingCopy.CopyError.replyArriving
            }
            do {
                try ReaderChatWritingCopy.copy(
                    chat: chatID, upTo: turn,
                    providerID: providerID ?? currentProvider(ofReaderChat: chatID),
                    libraryRootURL: library.rootURL, writingID: id
                )
            } catch {
                takeBackCopy()
                throw error
            }
        }
        let now = Date()
        let saved: LampDevotional
        do {
            saved = try await library.savePersonalDevotional(LampDevotional(
                id: id,
                moduleID: "personal-devotionals",
                moduleName: "My Writing",
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                category: LampWritingCategory.kindToStore(
                    shown: category ?? LampWritingCategory.suggestions.first, held: nil
                ),
                content: draft ?? "",
                created: now,
                lastModified: now,
                isEditable: true
            ))
        } catch {
            takeBackCopy()
            throw error
        }
        // Saved, and put in its place in the list: a new writing is one row,
        // not a reason to read every writing there is.
        let listed = await absorbDevotional(id: saved.id, orElse: saved)
        await refreshManuscriptNotes(for: listed ?? saved)
        if let chatID {
            // What the chat shows of it. A failure costs the chat its line
            // pointing to the writing, not the writing.
            try? ReaderChatWritingCopy.recordStarted(
                .init(writingID: saved.id, title: saved.title, startedAt: now),
                chat: chatID, libraryRootURL: library.rootURL
            )
            startedWritingsRevision += 1
        }
        return saved
    }

    /// The provider a reader chat is on now, as its pane would open it.
    private func currentProvider(ofReaderChat chatID: UUID) -> String {
        AgentChatChoicesStore.load(
            in: ReaderChatWorkspaceStore.workspaceURL(libraryRootURL: library.rootURL, chatID: chatID)
        ).value(
            for: AgentChatChoices.providerKey,
            orAppDefault: defaults.string(forKey: "reader.chat.provider")
        ) ?? AIProviderCLI.codex.rawValue
    }

    /// Starts the writings agents have asked for.
    ///
    /// `start_writing` runs in the MCP helper, which must not write into the
    /// library Lamp has open, so it writes down what was asked for and this
    /// starts it. Called when the library is first read, when Today, the
    /// Writing section or a reader chat appears, and whenever a reader chat's
    /// reply finishes — that last because the request came from inside the
    /// reply, and the conversation it carries should hold the whole of it.
    ///
    /// A request from a reader chat waits until the reply that made it is on
    /// disk; see `ReaderChatWritingCopy.isReady`. One take-in runs at a time,
    /// and one asked for while another runs is run after it; either way it
    /// returns once what was waiting when it was asked has been taken in.
    func takeInRequestedWritings() async {
        guard !isTakingInWritings else {
            takeInWritingsAgain = true
            await withCheckedContinuation { takeInWaiters.append($0) }
            return
        }
        isTakingInWritings = true
        repeat {
            takeInWritingsAgain = false
            await takeInRequestedWritingsOnce()
        } while takeInWritingsAgain
        isTakingInWritings = false
        let waiters = takeInWaiters
        takeInWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Whether a link to this writing must wait for it to be made: it isn't
    /// listed, and an agent's request to start it is waiting.
    func isWaitingToStart(_ id: String) -> Bool {
        guard title(ofWriting: id) == nil, let support = agentApplicationSupportURL else { return false }
        return LampWritingStarts.pending(inApplicationSupport: support).contains { LampExactID.same($0.id, id) }
    }

    /// A reply finished in one of Lamp's chats: what it asked for is taken
    /// in now.
    func chatTurnFinished(_ end: AgentChatTurnEnd) {
        noteTurnFinished(end)
        Task { await takeInRequestedWritings() }
    }

    /// Keeps the writing the reply that finished asked to open, for the
    /// next pass to try once: only if its turn may open one, and only if
    /// one could open now (`mayOpenAWriting`). Otherwise nothing opens,
    /// and the chat's line is there for the person to use.
    func noteTurnFinished(_ end: AgentChatTurnEnd) {
        guard let open = end.open, end.mayOpen, mayOpenAWriting() else { return }
        opensAsked.append(open)
    }

    /// Whether a writing an agent asked for may open now: AI features on,
    /// Lamp not quitting, the person's caret not in a writing, whose
    /// keystrokes must never land in another, and a window open to open it
    /// from. Asked as a turn ends, and again just before each opens, with
    /// nothing awaited after it.
    private func mayOpenAWriting() -> Bool {
        settleAIFeatures() && !lampIsQuitting() && !caretIsInAWriting() && hasAWindowToOpenFrom()
    }

    private func takeInRequestedWritingsOnce() async {
        // What ended turns had asked to open as this pass begins, by id:
        // each is looked up again when its turn to open comes, so one the
        // store has let go of since (the switch turned off) is not opened.
        // One asked while this pass runs is the next pass's: a writing its
        // reply started may have been asked for after this pass read the
        // starts, and would not be there yet.
        let asked = opensAsked.map(\.requestID)
        // Nor as Lamp quits, when nothing is made or opened: what was
        // asked to start waits for the next launch.
        guard !lampIsQuitting() else {
            opensAsked = []
            return
        }
        guard settleAIFeatures(), let applicationSupportURL = agentApplicationSupportURL else { return }
        await takeInRequestedWritingImport()
        takeInReached?(.importTakenIn)
        // Asked again after the wait: the switch may have been turned off,
        // or Lamp begun to quit, while the import was planned. What was
        // asked to start waits, as it does with the switch off.
        guard !lampIsQuitting(), settleAIFeatures() else { return }
        await takeInRequestedStarts(applicationSupportURL: applicationSupportURL)
        // After the starts, so a writing started and opened in one reply is
        // there to open.
        for id in asked { await routeAskedOpen(id) }
    }

    /// Opens, in a writing window of its own with its assistant, a writing
    /// an ended turn asked to open (`opensAsked`, by its request's id).
    /// Through the route a clicked turn notification takes, which brings
    /// forward a window already showing the writing: no editor is changed
    /// in place. One try: taken out of the store whether or not it opens,
    /// and never put back. It opens only if the library holds it and the
    /// list has it (`listsOwnWriting`), it is still asked for after that
    /// wait, and a writing may open now (`mayOpenAWriting`), asked last,
    /// with nothing awaited after it. The chat keeps its line, with a
    /// button to open it, whether or not it opens.
    ///
    /// Only what each turn's end carries: the chat that took the turn's
    /// requests owns their files, and nothing here reads or removes one.
    private func routeAskedOpen(_ id: UUID) async {
        guard let asked = opensAsked.first(where: { $0.requestID == id }) else { return }
        let listed = await listsOwnWriting(asked.writingID)
        guard let index = opensAsked.firstIndex(where: { $0.requestID == id }) else { return }
        opensAsked.remove(at: index)
        guard listed, mayOpenAWriting() else { return }
        NotificationCenter.default.post(name: .lampShowAgentTurn, object: AgentTurnRoute.writing(asked.writingID))
    }

    /// Whether the list an editor opens from holds the person's own
    /// writing by this exact identifier, putting the library's copy in it
    /// where the list lacks it: during a read of the library still under
    /// way, or a sync's refresh. An editor sent to a writing its list
    /// doesn't hold starts an empty new one (`WritingEditorLoad.open`), so
    /// nothing is routed to one until the list has it.
    func listsOwnWriting(_ id: String) async -> Bool {
        // The library first, even where the list has it: a list not yet
        // refreshed can hold one since deleted, and an editor sent to it
        // would start an empty new one. One the library says it doesn't
        // hold is taken out of the list, so what shows it (a chat's line,
        // say) shows it gone; a read that fails leaves the list as it is.
        let held: LampDevotional?
        do { held = try await library.heldWriting(id: id) } catch { return false }
        guard held != nil else {
            if Self.title(ofWriting: id, in: devotionals) != nil { await absorbDevotional(id: id, orElse: nil) }
            return false
        }
        // As the list stands after that wait.
        if Self.title(ofWriting: id, in: devotionals) == nil { await absorbDevotional(id: id, orElse: nil) }
        return Self.title(ofWriting: id, in: devotionals) != nil
    }

    /// One of the person's own writings' title, from the list, or nil where
    /// the list has no editable writing with this exact identifier: an
    /// installed collection's entry of the same id is not one Lamp opens.
    func title(ofWriting id: String) -> String? {
        Self.title(ofWriting: id, in: devotionals)
    }

    static func title(ofWriting id: String, in list: [LampDevotional]) -> String? {
        list.first { $0.isEditable && LampExactID.same($0.id, id) }?.title
    }

    /// The title of the person's own writing whose workspace is `folder`,
    /// as a chat that asked for something names it; nil where none is.
    func title(ofFolder folder: String) -> String? {
        Self.title(ofFolder: folder, in: devotionals)
    }

    static func title(ofFolder folder: String, in list: [LampDevotional]) -> String? {
        list.first { $0.isEditable && LampWritingWorkspace.directoryName(for: $0.id) == folder }?.title
    }

    /// Where a take-in of writings has got to, at the points where it has
    /// waited and something can change before it goes on.
    enum TakeInStep {
        /// An import asked for has been planned: the AI switch can have
        /// been turned off meanwhile.
        case importTakenIn
        /// The writings asked to be started have been read, and are about
        /// to be made: a reply can end meanwhile.
        case startsRead
    }

    /// For a test: told as a take-in reaches each `TakeInStep`.
    var takeInReached: (@MainActor (TakeInStep) -> Void)?

    private func takeInRequestedStarts(applicationSupportURL: URL) async {
        let waiting = LampWritingStarts.pending(inApplicationSupport: applicationSupportURL)
        takeInReached?(.startsRead)
        guard !waiting.isEmpty else { return }
        // Those asked for outside a reader chat, which says where its own
        // are: by the folder of the writing whose chat asked, or nil for an
        // app outside Lamp.
        var started: [(title: String, askedIn: String?)] = []
        for request in waiting {
            var providerID: String?
            var upTo: UUID?
            var copiesConversation = request.readerChatID != nil
            if let chatID = request.readerChatID {
                let provider = request.readerChatProviderID ?? currentProvider(ofReaderChat: chatID)
                guard ReaderChatWritingCopy.isReady(
                    askedAt: request.askedAt,
                    chat: chatID,
                    providerID: provider,
                    libraryRootURL: library.rootURL,
                    isRunning: KeptAgentChats.isRunning(in: ReaderChatWorkspaceStore.workspaceURL(
                        libraryRootURL: library.rootURL, chatID: chatID
                    )),
                    launchedAt: launchedAt
                ) else { continue }
                providerID = provider
                let asking = ReaderChatWritingCopy.requestingTurn(
                    askedAt: request.askedAt, chat: chatID,
                    providerID: provider, libraryRootURL: library.rootURL
                )
                // Cleared since it asked: what the chat holds now is not the
                // conversation the request was made in, so none is copied.
                copiesConversation = !asking.replaced
                upTo = asking.turn
            }
            // Made already, by a take-in that stopped before forgetting it.
            //
            // Asked of the library, not of the list in memory. The list is
            // filled after launch rather than during it, so at the moment
            // this runs it can be empty — and a request naming a writing that
            // already exists would then be started again, overwriting the
            // title and body with the ones the request was made with. Found
            // by a Codex review of the launch change, with a reproduction.
            let held = try? await library.heldWriting(id: request.id)
            if let held {
                // Listed first, as the list may not have it yet (the read
                // after launch still under way): a link waiting for it
                // would otherwise be let go as never made.
                if Self.title(ofWriting: request.id, in: devotionals) == nil {
                    _ = await absorbDevotional(id: request.id, orElse: held)
                }
                LampWritingStarts.forget(id: request.id, inApplicationSupport: applicationSupportURL)
                continue
            }
            do {
                let saved = try await startWriting(
                    id: request.id,
                    title: request.title,
                    category: request.category,
                    draft: request.draft,
                    fromReaderChat: copiesConversation ? request.readerChatID : nil,
                    upTo: upTo,
                    providerID: providerID
                )
                if !copiesConversation, let chatID = request.readerChatID {
                    try? ReaderChatWritingCopy.recordStarted(
                        .init(writingID: saved.id, title: saved.title),
                        chat: chatID, libraryRootURL: library.rootURL
                    )
                    startedWritingsRevision += 1
                }
                LampWritingStarts.forget(id: request.id, inApplicationSupport: applicationSupportURL)
                if request.readerChatID == nil { started.append((saved.title, request.writingWorkspaceFolder)) }
            } catch {
                errorMessage = "Could not start the writing \u{201C}\(request.title)\u{201D}: \(error.localizedDescription)"
            }
        }
        if let message = Self.startedMessage(started, titleOfFolder: { Self.title(ofFolder: $0, in: self.devotionals) }) {
            startedWritingMessage = message
        }
    }

    /// What Lamp says of writings it started for agents: where each was
    /// asked for, a writing's chat in Lamp or another app.
    static func startedMessage(
        _ started: [(title: String, askedIn: String?)],
        titleOfFolder: (String) -> String?
    ) -> String? {
        guard let first = started.first else { return nil }
        let inLamp = started.filter { $0.askedIn != nil }.count
        if started.count == 1 {
            guard let folder = first.askedIn else {
                return "Started the writing \u{201C}\(first.title)\u{201D}, asked for in another app."
            }
            return titleOfFolder(folder).map {
                "Started the writing \u{201C}\(first.title)\u{201D}, asked for in the chat of \u{201C}\($0)\u{201D}."
            } ?? "Started the writing \u{201C}\(first.title)\u{201D}, asked for in a writing\u{2019}s chat."
        }
        if inLamp == 0 { return "Started \(started.count) writings asked for in another app." }
        if inLamp == started.count { return "Started \(started.count) writings asked for in writings\u{2019} chats." }
        return "Started \(started.count) writings asked for in writings\u{2019} chats and in other apps."
    }

    func setPlanSelected(_ planID: String, selected: Bool) {
        Task {
            do {
                try await library.setPlanSelected(moduleID: planID, selected: selected)
                if selected {
                    selectedPlanIDs.insert(planID)
                } else {
                    selectedPlanIDs.remove(planID)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func quizQuestions(
        moduleID: String,
        day: Int,
        ageGroup: String
    ) async -> [LampQuizQuestion] {
        do {
            return try await library.quizQuestions(
                moduleID: moduleID,
                day: day,
                ageGroup: ageGroup
            )
        } catch {
            guard !Task.isCancelled else { return [] }
            errorMessage = error.localizedDescription
            return []
        }
    }

    var writingModuleIDs: Set<LampExactID> {
        Set(([LampPersonalModule.writing.id] + devotionalModules.map(\.id)
            + editableWritingModules.map(\.id)).map { LampExactID($0) })
    }

    func writingModuleName(_ id: String) -> String? {
        if id == LampPersonalModule.writing.id { return LampPersonalModule.writing.name }
        return editableWritingModules.first { LampExactID.same($0.id, id) }?.name
            ?? devotionalModules.first { LampExactID.same($0.id, id) }?.name
    }

    private func readWritings() async throws -> [LampDevotional] {
        try await library.devotionals(
            moduleIDs: Set(writingModuleIDs.map(\.string)),
            preferringEditable: Set(editableWritingModules.map { LampExactID($0.id) })
        )
    }

    /// `reviewTexts` are the texts the saver held of the writing (an
    /// editor's, an assistant's draft), which its review marks are carried
    /// from along with the body this replaces. Nobody else's: see
    /// `WritingReviewTexts`.
    @discardableResult
    func savePersonalDevotional(_ devotional: LampDevotional, reviewTexts: [String] = []) async throws -> LampDevotional {
        let outcome = try await savingPersonalDevotional(devotional, reviewTexts: reviewTexts) {
            .saved(try await self.library.savePersonalDevotional(devotional))
        }
        guard case .saved(let saved) = outcome else { preconditionFailure("an unconditional save is never refused") }
        return saved
    }

    /// What an editor's save of the writing it holds came to.
    enum HeldWritingSave: Equatable {
        /// Written; `putBack` when the writing had been deleted on another
        /// device and this save brought it back.
        case saved(LampDevotional, putBack: Bool)
        /// A newer copy is stored, from another device; nothing was written.
        case newer
        /// It, or the module it was in, was deleted on this Mac: nothing was
        /// written, and no later save can be.
        case deletedHere
        case discarded
    }

    #if DEBUG
    /// A test's answer for an editor's save, where nil leaves it to the library.
    var testHeldSave: (() async throws -> HeldWritingSave?)?
    /// Waited for by a skill's save before it writes.
    var testHeldSkillSave: (() async -> Void)?
    #endif

    /// An editor's save of the writing it holds, from the copy saved at
    /// `revision`. If its module disappeared, the editor follows the recovered
    /// copy in My Writing. If just the writing was deleted, it goes back under
    /// its own id: an edit made after a deletion arrived wins, as sync's own
    /// rule has it (`LampPersonalDeletionLedger.recordPresence`), and the
    /// owner deletes it again if they meant to (decisions 8 and 9 of the
    /// always-edit plan). Core decides that as it writes
    /// (`LampLibrary.putBackWriting`): a copy restored meanwhile, newer than
    /// `revision`, is not written over, and a writing deleted on this Mac is
    /// not put back (`.deletedHere`). A Delete here closes the writing's
    /// editors and waits for their way out before it deletes
    /// (`deletePersonalDevotional`). Only a save made while the editor still
    /// holds the writing puts it back (`mayPutBack`, asked at that moment):
    /// one from work that outlived the editor writes nothing, as `.newer`.
    func saveHeldWriting(
        _ devotional: LampDevotional, reviewTexts: [String] = [], heldAt revision: Date?,
        draftEditors: ModuleEditors? = nil, editor: WritingEditorClaim? = nil,
        onRecovery: (LampWritingRecovery) -> Void = { _ in },
        mayPutBack: @escaping () -> Bool
    ) async throws -> HeldWritingSave {
        #if DEBUG
        if let answer = try await testHeldSave?() { return answer }
        #endif
        let claim = editor ?? WritingEditorClaim()
        let saving = WritingActivity([devotional.id], editor: claim.token)
        defer { withExtendedLifetime(saving) {} }
        // The way out can finish reading a draft's page after the module
        // has gone. That first save belongs to the discarded draft.
        if revision == nil, draftEditors?.closedHere == true { return .discarded }
        do {
            guard let revision else {
                return .saved(try await savePersonalDevotional(devotional, reviewTexts: reviewTexts), putBack: false)
            }
            return try await saveExistingWriting(devotional, reviewTexts: reviewTexts, revision: revision,
                                                 mayPutBack: mayPutBack)
        } catch LampLibraryError.moduleNotFound(let id) where id != LampPersonalModule.writing.id
            && LampExactID.same(id, devotional.moduleID) {
            guard mayPutBack() else {
                await absorbDevotional(id: devotional.id, orElse: nil)
                return .newer
            }
            return try await recoverWriting(
                devotional, savedAt: revision, claim: claim, handsOff: editor != nil, onRecovery: onRecovery)
        } catch LampLibraryError.invalidPersonalContent(let reason) {
            // Core validates the draft before looking up its module. Never
            // turn an empty draft into a deletion of a writing with this ID.
            guard revision == nil, devotional.moduleID != LampPersonalModule.writing.id,
                  !LampLibrary.hasAuthoredContent(devotional),
                  try await library.editableModule(id: devotional.moduleID) == nil else {
                throw LampLibraryError.invalidPersonalContent(reason)
            }
            announceRecovery("\(devotional.moduleName) was deleted, so the empty draft was discarded.", id: devotional.id)
            return .discarded
        }
    }

    static func emptyWritingRecovery(savedAt: Date?) throws -> HeldWritingSave {
        guard savedAt == nil else {
            throw LampLibraryError.invalidPersonalContent("Add writing content before saving.")
        }
        return .discarded
    }

    private func recoverWriting(
        _ draft: LampDevotional, savedAt: Date?, claim: WritingEditorClaim, handsOff: Bool,
        onRecovery: (LampWritingRecovery) -> Void
    ) async throws -> HeldWritingSave {
        var handOffToEditor = false
        defer { if !handOffToEditor { claim.cancelReservation() } }
        guard let recovery = try await library.recoverWriting(draft, savedAt: savedAt, reserving: { id in
            await claim.reserve(id)
        }, inUse: { WritingActivity.inUse(otherThan: claim) }) else {
            // The row went with its module, whichever device deleted that.
            await absorbDevotional(id: draft.id, orElse: nil)
            // Core recovers nothing that was deleted on this Mac.
            if LampLibrary.hasAuthoredContent(draft) { return .deletedHere }
            return try Self.emptyWritingRecovery(savedAt: savedAt)
        }
        let saved = recovery.writing
        if recovery.destination != .rescuedCopy {
            claim.cancelReservation()
            // Claim the new ID before publishing it to the writing list.
            _ = claim.reserve(saved.id)
        }
        await library.copyRecoveredWorkspace(of: draft.id)
        handOffToEditor = handsOff
        // The old row may have gone or another writing may now hold its ID.
        await absorbDevotional(id: draft.id, orElse: nil)
        let listed = await absorbDevotional(id: saved.id, orElse: saved)
        await refreshManuscriptNotes(for: listed ?? saved)
        onRecovery(recovery)
        var message: String
        switch recovery.destination {
        case .rescuedCopy:
            message = "\(draft.moduleName) was deleted. Your edits were saved in the rescued copy of “\(saved.title)” in My Writing."
        case .newItem:
            message = "\(draft.moduleName) was deleted, so “\(saved.title)” was saved in My Writing as a new item."
        case .besideRescuedCopy:
            message = "\(draft.moduleName) was deleted. Your edits to “\(saved.title)” were saved as a new item beside the rescued copy in My Writing."
        }
        if recovery.droppedPictures {
            message += " Its pictures and recordings could not be kept."
        }
        announceRecovery(message, id: saved.id)
        return .saved(saved, putBack: true)
    }

    private func announceRecovery(_ message: String, id: String) {
        startedWritingMessage = message
        writingsPutBack[LampExactID(id)] = (message, UUID())
    }

    private func saveExistingWriting(
        _ devotional: LampDevotional, reviewTexts: [String], revision: Date, mayPutBack: @escaping () -> Bool
    ) async throws -> HeldWritingSave {
        // One save, so the review marks are carried once, from the copy
        // held, whichever write lands.
        var putBack = false
        let outcome = try await savingPersonalDevotional(devotional, reviewTexts: reviewTexts) {
            let held = try await self.library.savePersonalDevotional(devotional, overCopySavedAt: revision)
            guard held == .notStored else { return held }
            guard mayPutBack() else { return .newer }
            // Core puts nothing back over a newer copy, nor after a deletion here.
            switch try await self.library.putBackWriting(devotional, heldAt: revision) {
            case .saved(let restored):
                putBack = true
                return .saved(restored)
            case .newer: return .newer
            case .deletedHere: return .notStored
            }
        }
        let saved: LampDevotional
        switch outcome {
        case .saved(let stored): saved = stored
        case .newer: return .newer
        case .notStored: return .deletedHere
        }
        guard putBack else { return .saved(saved, putBack: false) }
        // Said in the library window, where the writing is listed again.
        let notice = "\u{201C}\(saved.title)\u{201D} was deleted on another device while it was "
            + "open here. Your edits brought it back."
        announceRecovery(notice, id: saved.id)
        return .saved(saved, putBack: true)
    }

    /// An edit of a writing the saver holds, saved over the copy it holds
    /// (`LampLibrary.savePersonalDevotional(_:overCopySavedAt:)`): `.newer`
    /// with the writings read again so the saver can see the newer copy,
    /// and `.notStored` with the writing taken out of the list, since it was
    /// deleted while held, here or by sync. Neither writes anything.
    func savePersonalDevotional(
        _ devotional: LampDevotional, reviewTexts: [String] = [], overCopySavedAt revision: Date?
    ) async throws -> LampHeldWritingSave {
        try await savingPersonalDevotional(devotional, reviewTexts: reviewTexts) {
            try await self.library.savePersonalDevotional(devotional, overCopySavedAt: revision)
        }
    }

    private func savingPersonalDevotional(
        _ devotional: LampDevotional, reviewTexts: [String], write: () async throws -> LampHeldWritingSave
    ) async throws -> LampHeldWritingSave {
        let saving = WritingActivity([devotional.id])
        defer { withExtendedLifetime(saving) {} }
        // The carry's place in line, and its generation, taken before the
        // save waits on the database: a turn's draft taken in meanwhile is
        // then marked after this carry, which cannot take its marks back.
        let carry = reviewCarry(for: devotional.id)
        let slot = carry.map { _ in reviewSaves.reserveCarry(for: devotional.id) }
        let outcome: LampHeldWritingSave
        do {
            outcome = try await write()
        } catch {
            slot?.reservation.giveUp()
            throw error
        }
        guard case .saved(let saved) = outcome else {
            // Refused: nothing was written, so nothing is carried, and the
            // place in line is given up rather than left to time out.
            slot?.reservation.giveUp()
            if outcome == .notStored {
                // Gone: one row out of the list, not every writing read again.
                await absorbDevotional(id: devotional.id, orElse: nil)
            } else {
                try await publishDevotionals()
            }
            return outcome
        }
        if let carry, let slot {
            slot.saved(
                in: carry.store, from: { carry.previous.displayMarkdown }, to: { saved.displayMarkdown },
                known: reviewTexts, stillStored: { [library] current in
                    guard let stored = try? await library.heldWriting(id: saved.id),
                          LampExactID.same(stored.moduleID, saved.moduleID) else { return false }
                    return stored.displayMarkdown == current
                }
            )
        }
        // The writing is written, and the copy read back is what the list
        // should show, so it is put in its place rather than the whole list
        // being read again. Autosave fires a second and a half after a
        // keystroke, and reading every writing then — 125 ms at four
        // thousand of them, measured, and the list's own filter run again
        // after it — was work the typist paid for a row they could already
        // see (`Documentation/decisions/0004`).
        //
        // What is *not* skipped: a copy that arrived from another device
        // while the editor was open is caught by the save itself refusing
        // (`overCopySavedAt`), which reads the list again below, and a pass
        // that brings writings in calls `refresh()` when it finishes.
        // The notes follow the copy the list now holds, which is the latest
        // save's if another landed while this one was being put in the list:
        // the refresh keeps the last request it is given, and this one's own
        // copy would have been the older.
        let listed = await absorbDevotional(id: saved.id, orElse: saved)
        await refreshManuscriptNotes(for: listed ?? saved)
        return .saved(saved)
    }

    /// Puts one writing in its place in the list, as the library now holds
    /// it — or takes it out, if the library no longer holds it at all.
    ///
    /// The row is read back rather than taken from the caller. A save hands
    /// back the copy it wrote, and two saves of one writing can finish in
    /// either order, so the question "which of these is the current body?"
    /// has one honest answer and it is the database's. The first version
    /// compared the two `lastModified` dates to the second. When a save was
    /// dated by the clock alone, a writing synced from a device whose clock
    /// ran ahead defeated that: the save's stamp came out *behind* the copy
    /// already in the list, which kept the old body while the file held the
    /// new one, and the editor's own check for a newer copy then restored
    /// that stale body over what was typed. Found by a Codex review. A save
    /// is now dated after the copy it replaces, but the read still answers
    /// without leaning on how stamps are chosen, and costs 0.2 ms against
    /// 125 ms for the list, so there is nothing to defend.
    ///
    /// In the order the library gives writings out in
    /// (`LampDevotional.libraryOrder`), not an order of this app's own, or
    /// the list would re-order itself the first time anything read it again.
    ///
    /// `orElse` is used only where the library cannot be read at all: a list
    /// that will not read is not a writing that was not saved.
    /// The copy put in the list, or nil where the writing is gone.
    @discardableResult
    private func absorbDevotional(id: String, orElse fallback: LampDevotional?) async -> LampDevotional? {
        // Prepare before the authoritative read. Keep the read and splice
        // in order even if another save finishes during preparation.
        var prepared: WritingRowSummaries.Entry?
        if let fallback {
            prepared = await Task.detached(priority: .userInitiated) { [summaries = writings.summaries] in
                summaries.entry(made: fallback)
            }.value
        }
        await refreshHeldItemCaptions()
        // Verify the saved text on the library actor. The database may
        // already hold a different copy with the same modification date.
        func read(_ library: isolated LampLibrary) throws -> (LampDevotional?, Bool) {
            let held = try library.heldWriting(id: id)
            guard let held, let fallback else { return (held, false) }
            return (held, WritingRowSummaries.sameInputs(held, fallback))
        }
        let current: LampDevotional?
        do {
            let (held, matches) = try await read(library)
            current = held
            if !matches { prepared = nil }
        } catch {
            current = fallback
        }
        var updated = devotionals
        // This writing's own row: one of the writer's, by its exact id. An
        // installed writing can share the id, and two of the writer's can
        // differ only in their Unicode spelling, which Swift's compare takes
        // for the same. Found by a Codex review.
        let key = LampExactID(id)
        let isThisWriting = { (listed: LampDevotional) in listed.isEditable && LampExactID(listed.id) == key }
        writings.summaries.splice(id: key, current: current, prepared: prepared)
        guard let current else {
            writings.publish(updated.filter { !isThisWriting($0) })
            return nil
        }
        if let at = updated.firstIndex(where: isThisWriting) {
            updated[at] = current
            // Its place can move: a title, a date or a series changes where
            // the library would have put it.
            if !updated.isSorted(by: LampDevotional.libraryOrder) {
                updated.sort(by: LampDevotional.libraryOrder)
            }
        } else {
            let at = updated.firstIndex { LampDevotional.libraryOrder(current, $0) }
            updated.insert(current, at: at ?? updated.endIndex)
        }
        writings.publish(updated)
        return current
    }

    private func publishDevotionals(quiet: Bool = false) async throws {
        try await writings.read(quiet: quiet, using: readWritings)
    }

    /// Takes a writing out of the list that something else deleted on this
    /// Mac, once a save beside it has found that out. Nothing read the list
    /// again for the deletion, so the row can still be there.
    ///
    /// Answers the writing if the library holds it again, as after sync
    /// brought it back: its row then stays. The row stays too where the
    /// library can't be read, which says nothing of the writing.
    func dropWritingDeletedHere(id: String) async -> LampDevotional? {
        do {
            _ = try await library.heldWriting(id: id)
        } catch {
            return nil
        }
        let key = LampExactID(id)
        let listed = devotionals.first { $0.isEditable && LampExactID($0.id) == key }
        return await absorbDevotional(id: id, orElse: listed)
    }

    /// What a save needs to carry the writing's review marks across its
    /// edit, or nil where there is nothing to carry: marks are off, or this
    /// writing has none. Asked before anything is rendered, so a save with
    /// no marks does no more work than it did before marks existed.
    private func reviewCarry(for writingID: String) -> (store: LampWritingReviewStore, previous: LampDevotional)? {
        // Whether the writing has marks is asked when the carry runs, not
        // now: a turn's first marks may still be in line, and a save that
        // looked now would carry nothing and leave them behind.
        guard let store = WritingReviewMarks.store(libraryRootURL: library.rootURL),
              let previous = devotionals.first(where: { $0.id == writingID })
        else { return nil }
        return (store, previous)
    }

    private let reviewSaves = LampWritingReviewWork.Saves(
        work: WritingReviewWork.shared, texts: WritingReviewTexts.shared
    )

    /// Re-splits the writing across any deck whose notes follow it, and reports
    /// each split into the writing's agent workspace.
    ///
    /// Every save comes through here — the editor, an agent's edit picked up
    /// from the workspace, a sync merge — which is the point: a speaker's notes
    /// keep up with the prose without anyone running anything, and an agent is
    /// told when an edit broke a slide's anchor. A deck whose notes are
    /// authored is untouched.
    ///
    /// Handed off rather than awaited: the work is coalesced across a burst of
    /// autosaves, so a save returns without waiting for every deck in the
    /// library to be decoded.
    private func refreshManuscriptNotes(for devotional: LampDevotional) async {
        let decksMayHaveChanged = decksMayHaveChanged
        await LampManuscriptNotesRefresh.shared.schedule(
            .init(
                libraryRootURL: library.rootURL,
                devotionalID: devotional.id,
                manuscript: devotional.displayMarkdown,
                // Named whether or not it exists: a writing with no workspace
                // has no status file, and the refresh then has nobody to tell
                // and says nothing. Checking here would put a stat on the save
                // path for no answer the refresh does not already have.
                workspaceURL: DevotionalAgentWorkspaceFiles.workspaceURL(
                    libraryRootURL: library.rootURL,
                    devotionalID: devotional.id
                ),
                rewrote: { Task { @MainActor in decksMayHaveChanged() } }
            )
        )
    }

    /// The writings an import's undo would weigh, by id: those it made or
    /// changed, and those it added workspace files to.
    static func writingIDs(of undo: LampWritingImportUndo) -> [String] {
        undo.writings.map(\.id) + (undo.workspaceFiles ?? []).map(\.writingID)
    }

    /// The titles of an undo's writings an editor is open on, or still
    /// saving on its way out of, each once.
    func writingsOpen(against undo: LampWritingImportUndo) -> [String] {
        var seen = Set<LampExactID>()
        return Self.writingIDs(of: undo).compactMap { id in
            guard WritingChatTurns.isHeld(id) || OpenWritingEditors.isOpen(id),
                  seen.insert(LampExactID(id)).inserted else { return nil }
            return undo.writings.first { LampExactID($0.id) == LampExactID(id) }?.title
                ?? devotionals.first { LampExactID($0.id) == LampExactID(id) }?.title
                ?? id
        }
    }

    /// What an undo refused for open writings says.
    static func undoRefusal(_ titles: [String]) -> String {
        let named = titles.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")
        let verb = titles.count == 1 ? "is" : "are"
        return "\(named) \(verb) open or still saving. Close \(titles.count == 1 ? "it" : "them"), or choose another writing, then undo again."
    }

    /// Asked of each open editor by a Delete here: the one on this writing,
    /// by its exact id, moves on (`done.gone`), saving on its way out.
    let writingsToClose = PassthroughSubject<String, Never>()
    /// How long a Delete waits for the writing's editors to finish their way
    /// out before it gives up, deleting nothing. Tests shorten it.
    var deleteWaitsForEditors: Duration = .seconds(15)

    /// One of the writer's writings as stored, once the editors that have
    /// it say what they had is in it (`WritingChatTurns.stored`): for Share
    /// and Export, which read the stored writing. Nil, with the reason said,
    /// where it is not, or the writing has gone.
    /// - Parameter doing: what is being done to it, as "shared".
    func storedWriting(_ id: String, title: String, doing: String) async -> LampDevotional? {
        let answer = await WritingChatTurns.stored(id)
        if let refusal = answer.refusal(title: title, doing: doing) {
            errorMessage = refusal
            return nil
        }
        let key = LampExactID(id)
        guard let stored = devotionals.first(where: { $0.isEditable && LampExactID($0.id) == key }) else {
            errorMessage = "\u{201C}\(title)\u{201D} is no longer in your library, so it was not \(doing)."
            return nil
        }
        return stored
    }

    struct WritingStillSaving: LocalizedError {
        let title: String
        var errorDescription: String? {
            "\u{201C}\(title)\u{201D} is still being saved, so it was not deleted. Try again in a moment."
        }
    }

    private func closeWritingEditors(_ ids: [String]) async throws {
        func busy(_ id: String) -> Bool {
            WritingChatTurns.isHeld(id) || OpenWritingEditors.isOpen(id)
        }
        for id in ids where busy(id) { writingsToClose.send(id) }
        let deadline = ContinuousClock.now + deleteWaitsForEditors
        while let id = ids.first(where: busy) {
            guard ContinuousClock.now < deadline else {
                throw WritingStillSaving(title: devotionals.first { LampExactID.same($0.id, id) }?.title ?? id)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
    }

    private func sweepWritingDecks(deleting ids: [String]) async throws {
        // Its decks go with it, now rather than at the next sync pass: the
        // pass would catch them anyway, from the same ledger by the same
        // sweep, but until it ran they would sit in Slide Studio pointing at
        // a writing that is gone.
        // The ledger also names unrelated deletions, whose writings may be
        // in use still. These were deleted here, whatever is using them.
        let deleted = Set(ids.map { LampExactID($0) })
        // After a failure too, which can come with some of them gone.
        defer { decksMayHaveChanged() }
        try await library.removeDecksOfDeletedWritings {
            WritingActivity.inUse()?.filter { !deleted.contains(LampExactID($0)) }
        }
    }

    nonisolated static func canNameModule(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    nonisolated static func moduleFailure(_ error: Error) -> LampLibraryError {
        let message: String
        switch error {
        case LampLibraryError.moduleNotFound:
            message = "This module is no longer in your library."
        case LampLibraryError.unsafeModuleIdentifier, LampLibraryError.reservedModuleIdentifier,
             LampLibraryError.invalidPersonalContent:
            message = "Lamp can’t use that module name. Try another name."
        default:
            message = "Lamp couldn’t update your modules. Check your library and try again."
        }
        return .invalidPersonalContent(message)
    }

    private func moduleName(_ name: String) throws -> String {
        guard Self.canNameModule(name) else {
            throw LampLibraryError.invalidPersonalContent("Enter a module name.")
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func createEditableModule(kind: LampModuleKind, name: String, description: String = "") async throws {
        let name = try moduleName(name)
        let details = description.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await library.createEditableModule(kind: kind, name: name, description: details.isEmpty ? nil : details)
        } catch {
            throw Self.moduleFailure(error)
        }
        await refreshNow()
    }

    func renameEditableModule(_ module: LampEditableModule, name: String) async throws {
        let name = try moduleName(name)
        do {
            try await library.renameEditableModule(id: module.id, name: name)
        } catch {
            throw Self.moduleFailure(error)
        }
        await refreshNow()
    }

    @Published private var deletingModules: Set<LampExactID> = []
    private var moduleEditors: [LampExactID: ModuleEditors] = [:]

    func isDeletingModule(_ id: String) -> Bool { deletingModules.contains(LampExactID(id)) }

    // A late page callback still holds the old group, even if the same
    // module ID has since been used again.
    @MainActor
    final class ModuleEditors {
        let notes = NSHashTable<StudyPaneState>.weakObjects()
        var drafts: Set<LampExactID> = []
        var closedHere = false
        /// By verse, the words last saved in My Notes because the module had gone.
        var recoveredNotes: [Int: LampVerseNote] = [:]
        /// By verse, the save of such words that is on its way.
        var recoveries: [Int: Task<(note: LampVerseNote?, appended: Bool, droppedPictures: Bool), Error>] = [:]
    }

    func editors(in id: String) -> ModuleEditors {
        let key = LampExactID(id)
        if let group = moduleEditors[key] { return group }
        let group = ModuleEditors()
        moduleEditors[key] = group
        return group
    }

    var readModuleDecks: @Sendable (LampPresentationDeckStore) throws -> [LampPresentationDeck] = { try $0.decks() }

    func deletionOfModule(_ module: LampEditableModule) async throws -> EditableModuleDeletion? {
        guard !isDeletingModule(module.id) else { return nil }
        do {
            return try await library.deletionPreview(module, readDecks: readModuleDecks)
        } catch {
            throw Self.moduleFailure(error)
        }
    }

    func deleteEditableModule(_ deletion: EditableModuleDeletion) async throws {
        let module = deletion.module
        let key = LampExactID(module.id)
        guard deletingModules.insert(key).inserted else { return }
        defer { deletingModules.remove(key) }
        guard try await library.checkDeletion(deletion) else { return }
        try Task.checkCancellation()

        // Closed to saves from here, so none lands in a module on its way out.
        // Its open notes stay until it has gone: a deletion that fails must not take their words.
        let group = editors(in: module.id)
        group.closedHere = true
        defer { for pane in group.notes.allObjects { pane.moduleDeletionEnded(group) } }
        let saved = Set(deletion.writingIDs.map { LampExactID($0) })
        let ids = deletion.writingIDs + group.drafts.subtracting(saved).map(\.string)
        WritingChatTurns.bar(ids)
        defer { WritingChatTurns.lift(ids) }
        let recorded: Bool
        do {
            try await closeWritingEditors(ids)
            guard let result = try await library.deleteIfUnchanged(deletion) else {
                group.closedHere = false
                return
            }
            recorded = result
        } catch {
            // A timed-out editor may still be open on a live module.
            group.closedHere = false
            throw error
        }
        UnrecordedDocumentSaves.shared.forget(ids)
        for pane in group.notes.allObjects { pane.closeNotes(in: group, model: self) }
        defer { moduleEditors[key] = nil }
        var sweepFailed = false
        if module.kind == .devotional {
            do { try await sweepWritingDecks(deleting: ids) } catch { sweepFailed = true }
        }
        await refreshNow()
        if !recorded {
            throw LampLibraryError.invalidPersonalContent(
                "Deleted here, but Lamp couldn’t record the deletion for sync. Your other devices may still have the module.")
        }
        if sweepFailed {
            throw LampLibraryError.invalidPersonalContent("The module was deleted, but Lamp couldn’t remove all its decks.")
        }
    }

    /// Deletes one of the writer's writings, here. Never while an editor
    /// holds it (decision 11): its editors are closed first, in any window,
    /// and the deletion waits for their way out, whose saves land before it;
    /// barred meanwhile, so none opens it again. An editor that does not
    /// finish in time leaves the writing, and the Delete says so.
    func deletePersonalDevotional(id: String, moduleID destination: String? = nil) async throws {
        let moduleID = destination ?? devotionals.first {
            $0.isEditable && LampExactID.same($0.id, id)
        }?.moduleID ?? LampPersonalModule.writing.id
        WritingChatTurns.bar([id])
        defer { WritingChatTurns.lift([id]) }
        try await closeWritingEditors([id])
        if moduleID == LampPersonalModule.writing.id {
            try await library.deletePersonalDevotional(id: id)
        } else {
            do {
                try await library.deleteEditableModuleWriting(moduleID: moduleID, id: id)
            } catch LampLibraryError.moduleNotFound(let missing) where LampExactID.same(missing, moduleID) {
                UnrecordedDocumentSaves.shared.forget([id])
                await absorbDevotional(id: id, orElse: nil)
                throw LampLibraryError.invalidPersonalContent("This writing’s module was already deleted.")
            }
        }
        UnrecordedDocumentSaves.shared.forget([id])
        try? await sweepWritingDecks(deleting: [id])
        // Gone from the library, so gone from the list: one row again rather
        // than a read of all of them. Asked of the library rather than
        // assumed, because an autosave or an agent can commit a save of this
        // writing while the deck sweep above is awaited, and a row put back
        // after the deletion is a row the list has to show. Found by a Codex
        // review.
        await absorbDevotional(id: id, orElse: nil)
    }

    func loadPlanProgress() async {
        do {
            let completed = Set(try await library.completedReadings().map(\.id))
            guard !Task.isCancelled else { return }
            if completed != completedReadingIDs { completedReadingIDs = completed }
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    func toggleReading(
        planID: String,
        day: Int,
        readingIndex: Int,
        year: Int
    ) {
        let id = LampLibrary.completedReadingID(
            planID: planID, day: day, readingIndex: readingIndex, year: year
        )
        setReadingCompleted(
            planID: planID,
            day: day,
            readingIndex: readingIndex,
            year: year,
            completed: !completedReadingIDs.contains(id)
        )
    }

    func setReadingCompleted(
        planID: String,
        day: Int,
        readingIndex: Int,
        year: Int,
        completed: Bool
    ) {
        let id = LampLibrary.completedReadingID(
            planID: planID, day: day, readingIndex: readingIndex, year: year
        )
        guard completedReadingIDs.contains(id) != completed else { return }
        Task {
            do {
                try await library.setReadingCompleted(
                    planID: planID,
                    day: day,
                    readingIndex: readingIndex,
                    year: year,
                    completed: completed
                )
                if completed {
                    completedReadingIDs.insert(id)
                } else {
                    completedReadingIDs.remove(id)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// The revisions of the installed files, read with the
    /// modules every time the library is read again: after every install,
    /// removal, and sync pass that brought something in.
    private func readModuleRevisions() async {
        let files = (try? await library.installedModuleFiles()) ?? []
        var revisions: [LampExactID: CommentaryModuleRevision] = [:]
        var translations: [LampExactID: CommentaryModuleRevision] = [:]
        var books: [LampExactID: LampModuleRevision] = [:]
        var dictionaries: [LampExactID: LampModuleRevision] = [:]
        var annotations: [LampExactID: LampModuleRevision] = [:]
        for file in files {
            switch file.module.kind {
            case .commentary: revisions[LampExactID(file.module.id)] = CommentaryModuleRevision(fileAt: file.fileURL)
            case .translation: translations[LampExactID(file.module.id)] = CommentaryModuleRevision(fileAt: file.fileURL)
            case .book: books[LampExactID(file.module.id)] = LampModuleRevision(fileAt: file.fileURL)
            case .notes, .highlights: annotations[LampExactID(file.module.id)] = LampModuleRevision(fileAt: file.fileURL)
            case .dictionary: dictionaries[LampExactID(file.module.id)] = LampModuleRevision(fileAt: file.fileURL)
            default: break
            }
        }
        if revisions != commentaryRevisions { commentaryRevisions = revisions }
        if translations != translationRevisions { translationRevisions = translations }
        if books != bookRevisions { bookRevisions = books }
        if dictionaries != dictionaryRevisions { dictionaryRevisions = dictionaries }
        await publishNotesAndHighlightsIfChanged(installed: annotations)
    }

    private func publishNotesAndHighlightsIfChanged(installed: [LampExactID: LampModuleRevision]? = nil) async {
        let notes = try? await library.personalRevision(of: .note)
        let highlights = try? await library.personalRevision(of: .highlight)
        let files = installed ?? installedNoteAndHighlightRevisions
        guard notes != noteRevision || highlights != highlightRevision ||
                files != installedNoteAndHighlightRevisions else { return }
        noteRevision = notes
        highlightRevision = highlights
        installedNoteAndHighlightRevisions = files
        chapterRevision += 1
        notesAndHighlightsChanged.send()
    }

    var dictionaryInventory: DictionaryBrowser.Inventory {
        let revisions = modules.filter { $0.kind == .dictionary }.map { dictionaryBrowseKey($0.id) }
        return .init(revisions: revisions, hidden: Set(hiddenModuleIDs.map(LampExactID.init)))
    }

    func firstLexiconEntry(for key: String, inventory: DictionaryBrowser.Inventory) async throws -> LampDictionaryResult? {
        let catalog = try await dictionaryCatalog(for: inventory)
        let plan = DictionaryPaneSearch(
            shelf: catalog.shelf, picked: nil, terms: [key], lexicons: catalog.lexicons(in: dictionaries),
            greek: defaults.string(forKey: "studyInspector.greekDictionaryModuleID") ?? "",
            hebrew: defaults.string(forKey: "studyInspector.hebrewDictionaryModuleID") ?? ""
        )
        let keys = try await DictionaryPaneSearch.keys(for: key, model: self)
        if let first = try await plan.exact(keys, library: library).first { return first }
        return try await plan.search(key, library: library, limit: 60).first { StrongsKey.matches($0.key, key) }
    }

    func dictionaryCatalog(for inventory: DictionaryBrowser.Inventory) async throws -> DictionaryCatalog {
        if let (key, catalog) = dictionaryCatalogCache, key == inventory { return catalog }
        let files = try await library.dictionarySourceFiles()
        try Task.checkCancellation()
        // Another caller may have populated the shared index while the files were read.
        if let (key, catalog) = dictionaryCatalogCache, key == inventory { return catalog }
        let catalog = DictionaryCatalog(files, hidden: inventory.hidden)
        if inventory == dictionaryInventory { dictionaryCatalogCache = (inventory, catalog) }
        return catalog
    }

    func dictionaryBrowseKey(_ moduleID: String) -> DictionaryBrowseKey {
        let id = LampExactID(moduleID)
        return DictionaryBrowseKey(moduleID: id, revision: dictionaryRevisions[id])
    }

    /// The revision of the translation `moduleID` names, by its id's bytes;
    /// nil for one with no file of its own, as a bundled one.
    func translationRevision(of moduleID: String) -> CommentaryModuleRevision? {
        translationRevisions[LampExactID(moduleID)]
    }

    /// The revision of the commentary `moduleID` names, by its id's bytes;
    /// nil for one with no file of its own.
    func commentaryRevision(of moduleID: String) -> CommentaryModuleRevision? {
        commentaryRevisions[LampExactID(moduleID)]
    }

    private func refreshHeldItemCaptions() async {
        guard let held = try? await library.itemsHeldElsewhere() else { return }
        let captions = Dictionary(grouping: held) { LampExactID($0.moduleID) }.mapValues { items in
            let details = items.map { "\($0.holder.title) stays in \($0.holder.moduleName)" }
            let first = items[0].holder
            let text: String
            if items.count == 1 {
                text = details[0]
            } else if items.allSatisfy({ LampExactID.same($0.holder.moduleID, first.moduleID) }) {
                text = "\(items.count) items stay in \(first.moduleName)"
            } else {
                text = "\(items.count) items stay in other modules"
            }
            return HeldItemCaption(text: text, details: details)
        }
        if captions != heldItemCaptions { heldItemCaptions = captions }
    }

    /// Reads what is installed, and chooses the translation a window with
    /// nowhere of its own opens. After the first read the active reader
    /// reads its chapter again, since what changed may be its notes and
    /// highlights.
    private func refreshLibrary(reloadingReader: Bool = true, quiet: Bool = false) async {
        if !quiet { isRefreshing = true }
        do {
            try LampSyncSettingsCommit.recover(from: library.rootURL, to: defaults)
            if errorMessage != nil { errorMessage = nil }
        } catch {
            errorMessage = error.localizedDescription
        }
        // What a quiet read finds changed: only then are the indexes built
        // again.
        var modulesChanged = !quiet
        do {
            var listedRevisions: [LampExactID: LampModuleRevision] = [:]
            for file in (try? await library.installedModuleFiles()) ?? [] where file.module.kind == .translation {
                listedRevisions[LampExactID(file.module.id)] = LampModuleRevision(fileAt: file.fileURL)
            }
            let installed = try await library.installedModules()
            let editable = (try? await library.editableModules()) ?? editableModules
            if editable != editableModules {
                recentModuleSearches.removeAll()
                editableModules = editable
            }
            await refreshHeldItemCaptions()
            let shown = Self.installedShown(installed, heldEditable: editable.map(\.id))
            if shown != modules {
                modules = shown
                modulesChanged = true
            }
            listedTranslationRevisions = listedRevisions
            modulesLoaded = true
            offeredModuleDownload.stop(ifHeldAmong: installedTranslationIDs)
            pictureDownloads.stop(exceptOffered: offeredPictureEditions)
            await readModuleRevisions()
            resolveHiddenModules()
            // The reader's own translation first, and the rest after the
            // reader is up (`loadTheRestOfTheLibrary`). Book names for every
            // installed translation means opening every translation's
            // database, and the reader's first chapter waited behind all of
            // them: a library of a few hundred modules spends that on every
            // launch. The reader needs the one it is opening.
            let reading = translationToOpen()
            var bookNames: [String: [Int: String]] = [:]
            if let reading, let books = try? await library.translationBooks(moduleID: reading) {
                bookNames[reading] = Dictionary(
                    books.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            }
            if translationBookNames != bookNames.merging(
                translationBookNames, uniquingKeysWith: { first, _ in first }
            ) {
                translationBookNames = bookNames.merging(
                    translationBookNames, uniquingKeysWith: { first, _ in first }
                )
            }
            // Each published only where it changed: a publish rebuilds every
            // view that reads the library, the open writing among them.
            let sets = (try? await library.highlightSets()) ?? []
            if sets != highlightSets { highlightSets = sets }
            let readPlans = try await library.readingPlans()
            if readPlans != plans { plans = readPlans }
            let selected = try await library.selectedPlanIDs()
            if selected != selectedPlanIDs { selectedPlanIDs = selected }
            let completed = Set(try await library.completedReadings().map(\.id))
            if completed != completedReadingIDs { completedReadingIDs = completed }
            // Where the reader's remembered translation enters the app, and
            // so where a renamed ID is resolved — once, here, rather than at
            // the dozen places that later compare one. `held` returns the ID
            // itself where it is installed, and its new spelling only where
            // the old one is gone, so a library holding both keeps them
            // apart. Without this a remembered "ESVs" failed an exact test
            // and the reader opened whatever translation happened to be
            // first.
            if let opening = translationToOpen() {
                if opening != selectedTranslationID { selectedTranslationID = opening }
            } else {
                selectedTranslationID = nil
                selectedBookNumber = nil
                books = []
                chapter = nil
                highlightsByReference = [:]
                installedHighlightsByReference = [:]
                personalNoteModified = [:]
                noteReferences = []
                editableNotesByReference = [:]
                installedNotesByReference = [:]
                // Nothing to open — an empty library is a loaded library.
                markInitialContentLoaded()
            }
            chapterRevision += 1
            if reloadingReader { activeReader?.reload() }
        } catch {
            errorMessage = error.localizedDescription
            markInitialContentLoaded()
        }
        if !hasReadLibrary { hasReadLibrary = true }
        if isRefreshing { isRefreshing = false }
        // What nothing on screen is waiting for: the writings, the quizzes,
        // and the other translations' book names. Each is published as it
        // arrives, so a section that opens before they land fills in rather
        // than staying empty.
        restOfTheLibrary?.cancel()
        restOfTheLibrary = Task { [weak self] in await self?.loadTheRestOfTheLibrary(quiet: quiet) }
        // Only once the reader is already up. On the launch pass this would
        // start in the same turn that sets `hasReadLibrary`, which is what
        // triggers the reader's restore — see `buildStrongsIndexes`.
        if hasLoadedInitialContent, modulesChanged { buildStrongsIndexes() }
    }

    private var restOfTheLibrary: Task<Void, Never>?
    /// The second stage of the last read, for a test to wait on.
    var restOfTheLibraryRead: Task<Void, Never>? { restOfTheLibrary }

    /// The translation the reader opens: the one last read, or the stored
    /// default. Where neither is held, or nothing was ever chosen, the BSB:
    /// modern English, with Strong's numbers. A stored default is left as it
    /// is, for when its translation is back. The first listed, where there is
    /// no BSB.
    func translationToOpen() -> String? {
        let chosen = [selectedTranslationID, defaults.string(forKey: "reader.defaultTranslationID")]
            .compactMap { $0 }.filter { !$0.isEmpty }
        // Not one whose file has gone since the list was read.
        let gone = Set(modules.filter { $0.kind == .translation && !$0.isBundled && isFileGone($0.id) }.map(\.id))
        let installed = installedTranslationIDs.filter { !gone.contains($0) }
        if let held = chosen.lazy.compactMap({ LampTranslationID.held($0, among: installed) }).first {
            return held
        }
        let shown = translations.map(\.id).filter { !gone.contains($0) }
        return LampTranslationID.held("BSB", among: shown) ?? shown.first
    }

    /// Whether the translation `id` names, under any of its names, has
    /// certainly been removed. Being hidden isn't that, and nor is being left
    /// out of the list, which passes over a file it couldn't read: the file
    /// has to be gone too. `notFound` is for a read that has just found
    /// neither the file nor a bundled copy, whatever the list still shows.
    func hasRemoved(_ id: String, notFound: Bool = false) -> Bool {
        guard modulesLoaded, notFound || LampTranslationID.held(id, among: installedTranslationIDs) == nil
        else { return false }
        return LampTranslationID.equivalents(of: id).allSatisfy(isFileGone)
    }

    private func isFileGone(_ id: String) -> Bool {
        (try? library.installedDatabaseExists(moduleID: id)) == false
    }

    /// Everything the first chapter does not wait for.
    ///
    /// Writings and quizzes are read here rather than in `refreshLibrary`
    /// because both open their own database — every devotional collection,
    /// every quiz module — and nothing the reader draws needs either. The
    /// book names of the translations not being read follow for the same
    /// reason: a Spanish translation's Génesis matters when something shows
    /// that translation.
    private func loadTheRestOfTheLibrary(quiet: Bool = false) async {
        try? await publishDevotionals(quiet: quiet)
        if Task.isCancelled { return }
        let quizzes = (try? await library.quizModules()) ?? quizModules
        if quizzes != quizModules { quizModules = quizzes }
        if Task.isCancelled { return }
        // Every translation, not only the ones with no names yet: sync
        // replaces a translation under the same ID, and skipping those would
        // keep its old book names for as long as the app ran — found by a
        // Codex review. The reader's own was read on the critical path and is
        // read again here, which is one open.
        var names = translationBookNames
        for translation in modules where translation.kind == .translation {
            if Task.isCancelled { return }
            guard let books = try? await library.translationBooks(moduleID: translation.id)
            else { continue }
            names[translation.id] = Dictionary(
                books.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }
            )
            // Published per translation: a picker opened while these arrive
            // fills in rather than waiting for the last of them.
            if translationBookNames != names { translationBookNames = names }
        }
    }

    /// Builds the Strong's index for the installed translations, in the
    /// background.
    ///
    /// The translation being read first, then the rest: the one the reader is
    /// in is the one they are most likely to search or analyse next, and the
    /// index is useful per translation rather than only when all of them are
    /// done. Core works a book at a time and yields between books, and reads
    /// verses directly until a translation's index is whole, so searches and
    /// analyses keep working throughout.
    ///
    /// Started once the reader's first chapter is in, not when the library
    /// has been read.
    ///
    /// Even when every index is current, this fingerprints each tagged
    /// translation: it reads every annotations_json row and hashes it, on the
    /// `LampLibrary` actor, and the cache is in memory only so every launch
    /// pays it. Core yields between *books of a build*, so the all-current
    /// path has no suspension point at all — it is one actor job of roughly
    /// 0.15–0.2 s over six translations. Started at `hasReadLibrary`, that
    /// job sits in the same turn that triggers the reader's restore and can
    /// land between its `translationBooks` and `chapterContents` calls,
    /// delaying the first chapter. Timed against clones of a real library's
    /// databases, not a synthetic one, since the cost is in how much
    /// annotation the translations actually carry.
    ///
    /// Later refreshes — an install, the launch sync's own refresh — call it
    /// from `refreshLibrary` as before, by which time the reader is up. Core
    /// rebuilds only what is out of date, so a repeated call costs that
    /// digest check and nothing more.
    private func buildStrongsIndexes() {
        strongsIndexTask?.cancel()
        let library = library
        let reading = selectedTranslationID
        strongsIndexTask = Task.detached(priority: .utility) {
            if let reading {
                try? await library.buildStrongsIndexes(moduleIDs: [reading])
            }
            try? await library.buildStrongsIndexes()
        }
    }

    /// Marked by the reader when its first chapter is in, even when that read
    /// fails: a splash that never leaves is worse than an interface that
    /// opens onto an error.
    func markInitialContentLoaded() {
        guard !hasLoadedInitialContent else { return }
        hasLoadedInitialContent = true
        // The first chapter is in, so the actor is free for the index's
        // fingerprint pass.
        buildStrongsIndexes()
    }

    /// Reads everything a reader shows for one chapter, and changes nothing.
    ///
    /// Separate from the model's own place in scripture on purpose: a reader
    /// window will ask for its own chapter, and the answer must not depend on,
    /// or disturb, where any other reader happens to be. What it needs from
    /// the library beyond the chapter itself — which note and highlight
    /// modules are installed — is library-wide and stays here.
    func chapterContents(
        translationID: String,
        book: Int,
        chapter: Int
    ) async throws -> ReaderChapterContents {
        async let chapterRequest = library.chapter(
            moduleID: translationID,
            bookNumber: book,
            chapterNumber: chapter
        )
        async let highlightsRequest = library.verseHighlights(
            translationID: translationID,
            bookNumber: book,
            chapterNumber: chapter
        )
        async let notesRequest = library.verseNotes(
            bookNumber: book,
            chapterNumber: chapter
        )
        let (loadedChapter, loadedHighlights, loadedNotes) = try await (
            chapterRequest,
            highlightsRequest,
            notesRequest
        )
        // Core batches installed modules only. Each editable notes module
        // costs one actor crossing and one chapter query per page turn.
        var editableNotes: [LampVerseNote] = []
        for module in editableNoteModules {
            try Task.checkCancellation()
            editableNotes += try await library.verseNotes(
                bookNumber: book, chapterNumber: chapter, moduleID: module.id)
        }
        // One crossing onto the library's actor for all of them, rather than
        // one per installed module per page turn.
        let installedNotes = await library.moduleVerseNotes(
            moduleIDs: noteModules.map(\.id), bookNumber: book, chapterNumber: chapter
        )
        let installedHighlights = await library.moduleVerseHighlights(
            moduleIDs: highlightModules.map(\.id), bookNumber: book, chapterNumber: chapter
        )
        return ReaderChapterContents(
            chapter: loadedChapter,
            translationID: translationID,
            highlights: loadedHighlights,
            notes: loadedNotes,
            installedHighlights: installedHighlights,
            editableNotes: editableNotes,
            installedNotes: installedNotes
        )
    }

    /// The reader window being used, which is the one other windows mean.
    ///
    /// The writing editor inserting a verse reference, Slide Studio, the
    /// highlight editor: each asks the library for the current verse, and once
    /// two readers disagree there is no answer in the data. The rule is the
    /// reader last used, and this is where it is kept.
    ///
    /// It also means a reader view that still reads from the library rather
    /// than from its own workspace shows the active window's place, which is
    /// what this app did for every window until now.
    /// The reader window being used, when one is open.
    ///
    /// Held weakly: a window owns its workspace, and the library outlives
    /// every window.
    weak var activeReader: ReaderWorkspace?

    /// A place asked for while no reader was open, for the next one to take.
    private(set) var pendingReaderLocation: ReaderLocation?

    /// Keeps a place for the next reader window to open at: ⌥↩ in the ⌘K
    /// palette opens a passage in a new window this way.
    func holdForNextReader(_ location: ReaderLocation) {
        pendingReaderLocation = location
    }

    func takePendingReaderLocation() -> ReaderLocation? {
        defer { pendingReaderLocation = nil }
        return pendingReaderLocation
    }

    /// `isCurrent`: whether nothing has changed in the library since
    /// `contents` was read (`chapterRevision`).
    func adoptActiveReader(
        translationID: String?,
        book: Int?,
        chapter: Int,
        verse: Int?,
        books: [LampTranslationBook],
        contents: ReaderChapterContents,
        isCurrent: Bool = true
    ) {
        // Only a change is published, and only a change is written: every
        // reader in every kept tab watches the library, and a write to the
        // standard defaults wakes every view that reads a setting. A tab
        // shown again reports the place it was already known to be.
        let moved = selectedTranslationID != translationID
            || selectedBookNumber != book
            || selectedChapterNumber != chapter
        if selectedTranslationID != translationID { selectedTranslationID = translationID }
        if selectedBookNumber != book { selectedBookNumber = book }
        if selectedChapterNumber != chapter { selectedChapterNumber = chapter }
        if selectedVerseReference != verse { selectedVerseReference = verse }
        if self.books != books { self.books = books }
        if self.chapter != contents.chapter { self.chapter = contents.chapter }
        // A reader hands over the chapter as it read it, and goes on handing
        // over that same read at every verse clicked. Taken again, it put
        // back what a note or highlight saved since had changed here, and
        // the note fell out of the Notes pane and its mark out of the
        // verse. So does another window's or tab's, read before the change:
        // only a read nothing has changed since is taken. One taken already
        // is taken again after another window's, whose translation of the
        // same chapter has other highlights.
        if isCurrent, contents != lastAbsorbedContents { absorbChapterContents(contents) }
        if moved { persistLocation() }
    }

    /// Takes in what a reader window read for a chapter.
    ///
    /// Highlights and notes stay here rather than going to the window,
    /// because a verse reference is unique across the whole Bible: two windows
    /// on different chapters never collide, and one made in either is seen by
    /// both. A window owning its own copy would mean a highlight made in one
    /// not appearing in the other, and not appearing in the window that made
    /// it until its chapter was read again.
    ///
    /// The chapter's own references are replaced rather than merged, so a
    /// highlight deleted on another device and synced away actually goes.
    func absorbChapterContents(_ contents: ReaderChapterContents) {
        guard let loaded = contents.chapter else { return }
        lastAbsorbedContents = contents
        let first = loaded.book.id * 1_000_000 + loaded.number * 1_000
        let references = first..<(first + 1_000)

        // Only a change is published: every reader watches these.
        let highlights = highlightsByReference
            .filter { !references.contains($0.key) }
            .merging(contents.highlightsByReference) { _, read in read }
        if highlights != highlightsByReference { highlightsByReference = highlights }
        let installedHighlights = installedHighlightsByReference
            .filter { !references.contains($0.key) }
            .merging(contents.installedHighlightsByReference) { _, read in read }
        if installedHighlights != installedHighlightsByReference {
            installedHighlightsByReference = installedHighlights
        }
        let editableNotes = editableNotesByReference
            .filter { !references.contains($0.key) }
            .merging(contents.editableNotesByReference) { _, read in read }
        if editableNotes != editableNotesByReference { editableNotesByReference = editableNotes }
        let installedNotes = installedNotesByReference
            .filter { !references.contains($0.key) }
            .merging(contents.installedNotesByReference) { _, read in read }
        if installedNotes != installedNotesByReference { installedNotesByReference = installedNotes }
        let modified = personalNoteModified
            .filter { !references.contains($0.key) }
            .merging(contents.personalNoteModified) { _, read in read }
        if modified != personalNoteModified { personalNoteModified = modified }
        let notes = noteReferences
            .filter { !references.contains($0) }
            .union(contents.noteReferences)
        if notes != noteReferences { noteReferences = notes }
    }

    private func persistLocation() {
        locationDefaults.set(selectedTranslationID, forKey: "reader.translationID")
        locationDefaults.set(selectedBookNumber ?? 0, forKey: "reader.bookNumber")
        locationDefaults.set(selectedChapterNumber, forKey: "reader.chapterNumber")
    }

    static let locationKeys = ["reader.translationID", "reader.bookNumber", "reader.chapterNumber"]

    /// The reader's own defaults, holding the place an earlier Lamp kept in
    /// `old` until it saves one of its own.
    static func locationStore(adoptingFrom old: UserDefaults) -> UserDefaults {
        let suiteName = (Bundle.main.bundleIdentifier ?? "Lamp") + ".reader-location"
        guard let suite = UserDefaults(suiteName: suiteName) else { return old }
        adoptEarlierLocation(from: old, into: suite)
        return suite
    }

    /// Copies the place kept in `old` into `new` where `new` has none yet.
    static func adoptEarlierLocation(from old: UserDefaults, into new: UserDefaults) {
        guard locationKeys.allSatisfy({ new.object(forKey: $0) == nil }) else { return }
        for key in locationKeys {
            if let value = old.object(forKey: key) { new.set(value, forKey: key) }
        }
    }

    private var currentReaderLocation: ReaderLocation? {
        guard let translationID = selectedTranslationID,
              let bookNumber = selectedBookNumber else { return nil }
        return ReaderLocation(
            translationID: translationID,
            bookNumber: bookNumber,
            chapterNumber: selectedChapterNumber,
            verseReference: selectedVerseReference
        )
    }

    /// An adopted module can still have its installed file pending removal.
    /// Only the editable copy belongs on the shelves and in the policy.
    nonisolated static func installedShown(
        _ installed: [LampInstalledModule], heldEditable ids: [String]
    ) -> [LampInstalledModule] {
        guard !ids.isEmpty else { return installed }
        let held = Set(ids.map(LampExactID.init))
        return installed.filter { module in
            !(module.kind == .notes || module.kind == .devotional) || !held.contains(LampExactID(module.id))
        }
    }

    private func visibleModules(kind: LampModuleKind) -> [LampInstalledModule] {
        LampModuleSelection.visible(
            modules.filter { $0.kind == kind }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
            hiddenIDs: hiddenModuleIDs, id: \.id
        )
    }
}

/// Where a search across every kind took Scripture from.
struct ModuleSearchScripture: Equatable {
    /// The translation the verses shown came from.
    let translationID: String
    /// The translation being read when the search ran. Differs from
    /// `translationID` when the reading translation had no match.
    let readingTranslationID: String?
    /// The other translations that matched, for "also in …".
    let alsoIn: [String]
}

/// Everything a module search was asked, to know it when asked again.
struct ModuleSearchRequest: Equatable {
    let dictionaryScope: LampDictionaryShelf.Scope?
    let query: String
    let kind: LampModuleKind?
    let moduleID: String?
    let bookRange: ClosedRange<Int>?
    let strongsKey: String?
    let highlightColors: Set<String>?
    let highlightStyles: Set<LampHighlightStyle>?
    let highlightThemes: Set<LampHighlightMark>?
    let listsHighlights: Bool
    let devotionalCriteria: LampDevotionalSearchCriteria
    let readingTranslationID: String?
}

/// What a module search found, as Search shows it.
struct ModuleSearchAnswer: Equatable {
    let results: [LampModuleSearchResult]
    let kindsWithMore: Set<LampModuleKind>
    let cutKinds: Set<LampModuleKind>
    let scripture: ModuleSearchScripture?
}

private extension Array {
    /// Whether this is already in the order `precedes` describes, so a list
    /// that a change did not move is not sorted again. One pass, no
    /// allocation; `sort` on an almost-sorted array is cheap, but a sort of
    /// four thousand writings on every autosave is not nothing.
    func isSorted(by precedes: (Element, Element) -> Bool) -> Bool {
        guard count > 1 else { return true }
        return !(1..<count).contains { precedes(self[$0], self[$0 - 1]) }
    }
}

private extension LampLibrary {
    private func moduleWritingIDs(_ module: LampEditableModule) throws -> [String] {
        guard module.kind == .devotional else { return [] }
        return try devotionals(moduleIDs: [module.id], preferringEditable: [LampExactID(module.id)]).map(\.id)
    }

    private func deckFiles() throws -> [LampExactID: EditableModuleDeletion.DeckFile] {
        let folder = LampPresentationDeckStore(rootURL: rootURL).decksDirectoryURL
        guard FileManager.default.fileExists(atPath: folder.path) else { return [:] }
        var files: [LampExactID: EditableModuleDeletion.DeckFile] = [:]
        for url in try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) where url.pathExtension.lowercased() == "lampdeck" {
            files[LampExactID(url.lastPathComponent)] = try .init(url)
        }
        return files
    }

    func deletionPreview(
        _ module: LampEditableModule,
        readDecks: @Sendable (LampPresentationDeckStore) throws -> [LampPresentationDeck]
    ) throws -> EditableModuleDeletion? {
        guard let current = try editableModule(id: module.id),
              current.kind == module.kind, current.created == module.created else { return nil }
        let revision = current.kind == .devotional ? try personalRevision(of: .devotional) : nil
        let ids = try moduleWritingIDs(current)
        let files = ids.isEmpty ? [:] : try deckFiles()
        // The deck sweep also matches writing IDs case-insensitively.
        let folded = Set(ids.map { $0.lowercased() })
        let titles = ids.isEmpty ? [] : try readDecks(.init(rootURL: rootURL)).filter {
            $0.writingID.map { folded.contains($0.lowercased()) } == true
        }.map(\.title).sorted()
        return EditableModuleDeletion(module: current, writingIDs: ids, writingRevision: revision,
                                      deckTitles: titles, deckFiles: files)
    }

    func checkDeletion(_ deletion: EditableModuleDeletion) throws -> Bool {
        guard let current = try editableModule(id: deletion.module.id) else { return false }
        let changed = LampLibraryError.invalidPersonalContent("The module changed. Review its contents and try again.")
        guard current == deletion.module else { throw changed }
        // The revision counts every writing. Only read the rows again when
        // it moved, and let edits that kept the same membership through.
        if let revision = deletion.writingRevision, try personalRevision(of: .devotional) != revision {
            let ids = try moduleWritingIDs(current)
            guard Set(ids.map { LampExactID($0) }) == Set(deletion.writingIDs.map { LampExactID($0) }) else {
                throw changed
            }
        }
        if !deletion.writingIDs.isEmpty, try deckFiles() != deletion.deckFiles { throw changed }
        return true
    }

    // No suspension between the last check and core's transaction. A missing
    // module is a no-op. Only a failure after commit leaves the row gone.
    func deleteIfUnchanged(_ deletion: EditableModuleDeletion) throws -> Bool? {
        guard try checkDeletion(deletion) else { return nil }
        try Task.checkCancellation()
        do {
            try deleteEditableModule(id: deletion.module.id)
            return true
        } catch LampLibraryError.moduleNotFound {
            return nil
        } catch {
            if try editableModule(id: deletion.module.id) == nil { return false }
            throw LibraryModel.moduleFailure(error)
        }
    }
}
