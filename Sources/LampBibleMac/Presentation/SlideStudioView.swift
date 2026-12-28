import AppKit
import AVFoundation
import CoreText
import ImageIO
import LampCore
import LampModuleKit
import LampPresentationUI
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI
import UniformTypeIdentifiers

struct SlideStudioRequest: Codable, Hashable {
    var deckID: String?
    var devotionalID: String?
    /// A deck to make when the window opens, if it is not there already.
    ///
    /// New Deck names the deck it wants rather than asking for
    /// "something new", because this request is what a restored window comes
    /// back with: "something new" would make another empty deck on every
    /// launch, and naming it means the restored window simply reopens the deck
    /// that was made the first time.
    var newDeckID: String?

    init(deckID: String? = nil, devotionalID: String? = nil, newDeckID: String? = nil) {
        self.deckID = deckID
        self.devotionalID = devotionalID
        self.newDeckID = newDeckID
    }
}

/// Slides sent to a deck from elsewhere in the app — a chart from the
/// Strong's analysis — and the Slide Studio windows that would receive them.
///
/// A window holding a deck takes a sent slide into the deck it has on screen,
/// as an edit of its own, rather than finding it on disk: a window with
/// unsaved edits, or an unfinished deck held as a draft, does not reread the
/// disk, and its next save would write over a slide saved behind its back.
@MainActor
final class SlideStudioInbox: ObservableObject {
    static let shared = SlideStudioInbox()

    @Published private(set) var pending: [String: [LampPresentationSlide]] = [:]
    /// The library's decks by title, for a menu that offers them. Shared, so
    /// a deck made from one menu, or in Slide Studio, is in every other.
    @Published private(set) var decks: [DeckSummary] = []
    /// Moves on whenever a deck's file is written, removed or listed
    /// differently: what a list showing more than titles (covers, dates,
    /// order) reloads on. An ordinary save keeps the summaries the same.
    @Published private(set) var revision = 0
    /// The library's decks as last read, with their dates: what Decks draws
    /// from. Kept while Decks isn't showing, so coming back to it lists them
    /// at once, and read again whenever a deck's file changes.
    @Published private(set) var kept: Kept?

    struct DeckSummary: Identifiable, Equatable {
        let id: String
        let title: String
    }

    /// A deck, and when its file was last written.
    struct DatedDeck: Identifiable, Equatable, Sendable {
        let deck: LampPresentationDeck
        let modified: Date
        var id: String { deck.id }
    }

    struct Kept {
        let rootURL: URL
        /// Nil until a read has succeeded: no decks is an answer, and this
        /// is none.
        var decks: [DatedDeck]?
        /// Why the latest read failed, where it did.
        var error: String?
    }

    private let read: @Sendable (URL) throws -> [DatedDeck]
    private var listing: Task<Void, Never>?
    private var listedAt: Date?
    /// A forced refresh asked for while a load was running. That load began
    /// before whatever prompted the force, a deck just saved, so it runs again.
    private var refreshAgain = false

    init(read: @escaping @Sendable (URL) throws -> [DatedDeck] = SlideStudioInbox.decksOnDisk) {
        self.read = read
    }

    @Sendable nonisolated static func decksOnDisk(rootURL: URL) throws -> [DatedDeck] {
        let store = LampPresentationDeckStore(rootURL: rootURL)
        return try store.decks().map { DatedDeck(deck: $0, modified: store.modificationDate(ofDeck: $0.id)) }
    }

    /// Reads the library's decks, once for however many menus ask together,
    /// and not again for a few seconds. Every deck is looked at to list it,
    /// and an analysis pane holds seven menus, so seven loads on each open
    /// were seven reads of every deck for nothing.
    func refreshDecks(rootURL: URL, force: Bool = false) {
        if kept?.rootURL != rootURL {
            kept = Kept(rootURL: rootURL)
            listedAt = nil
            if listing != nil { refreshAgain = true }
        }
        if listing != nil {
            if force { refreshAgain = true }
            return
        }
        if !force, let listedAt, Date().timeIntervalSince(listedAt) < 10 { return }
        let read = read
        listing = Task { [weak self] in
            let found = await Task.detached(priority: force ? .userInitiated : .utility) {
                Result { try read(rootURL) }
            }.value
            guard let self else { return }
            listing = nil
            // One asked for again meanwhile began before the decks as they
            // are now, whose titles may be listed already.
            if kept?.rootURL == rootURL, !refreshAgain { take(found) }
            if refreshAgain, let latest = kept?.rootURL {
                refreshAgain = false
                refreshDecks(rootURL: latest, force: true)
            }
        }
    }

    private func take(_ found: Result<[DatedDeck], Error>) {
        switch found {
        case .failure(let error):
            // The decks as they were stay listed. Nothing is stamped, so the
            // next menu tries again rather than waiting ten seconds.
            listedAt = nil
            kept?.error = error.localizedDescription
        case .success(let decks):
            listedAt = Date()
            list(decks.map(\.deck))
            guard decks != kept?.decks || kept?.error != nil else { return }
            kept?.decks = decks
            kept?.error = nil
            revision &+= 1
        }
    }

    private func list(_ decks: [LampPresentationDeck]) {
        let summaries = decks
            .map { DeckSummary(id: $0.id, title: $0.title) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        if summaries != self.decks { self.decks = summaries }
    }

    /// The decks as a studio window found them on disk or saved them. Their
    /// titles are listed now. Any other change, a cover or a deck an agent
    /// made, is read again for its date.
    func note(_ decks: [LampPresentationDeck], rootURL: URL) {
        list(decks)
        if kept?.rootURL != rootURL || kept?.decks?.map(\.deck) != decks {
            refreshDecks(rootURL: rootURL, force: true)
        }
    }

    /// A deck's file was written or removed: at once, so a window about to
    /// close after a deletion still tells the lists before it goes.
    func deckFilesChanged() {
        revision &+= 1
        lookAgain()
    }

    /// Decks may have been written or removed, by a sync pass or with their
    /// writing: read again where a list of them is kept.
    func lookAgain() {
        if let kept { refreshDecks(rootURL: kept.rootURL, force: true) }
    }

    /// The deck each open window shows.
    private var windows: [UUID: String] = [:]
    /// The slide a window opening a deck should show first.
    private var selections: [String: String] = [:]

    /// Whether a window shows `deckID`. That window takes a slide sent to it
    /// and brings itself forward.
    func isShowing(_ deckID: String) -> Bool {
        windows.values.contains(deckID)
    }

    func setWindow(_ window: UUID, showing deckID: String?) {
        windows[window] = deckID
    }

    func send(_ slide: LampPresentationSlide, to deckID: String) {
        pending[deckID, default: []].append(slide)
    }

    func take(for deckID: String) -> [LampPresentationSlide] {
        guard pending[deckID] != nil else { return [] }
        return pending.removeValue(forKey: deckID) ?? []
    }

    func select(_ slideID: String, in deckID: String) {
        selections[deckID] = slideID
    }

    func takeSelection(for deckID: String) -> String? {
        selections.removeValue(forKey: deckID)
    }
}

/// The window a view is in, held weakly.
final class HostWindowBox {
    weak var window: NSWindow?
}

/// Records its window in a box as it moves into one. Nothing happens on an
/// update, which runs on every redraw of the view it backs.
private struct HostWindowReader: NSViewRepresentable {
    let box: HostWindowBox

    func makeNSView(context: Context) -> NSView { Reader(box: box) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Reader: NSView {
        let box: HostWindowBox

        init(box: HostWindowBox) {
            self.box = box
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            box.window = window
        }
    }
}

/// A window with no deck in it, and why where one was asked for.
struct SlideStudioNoDeck: View {
    let reason: String?
    /// Opens the unfinished changes to it, where there are some.
    var openDraft: (() -> Void)?
    /// Starts a new one past those changes, for a writing with no other.
    var startBlank: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label(reason == nil ? "No Deck" : "Can’t Open Presentation", systemImage: "rectangle.on.rectangle.slash")
        } description: {
            Text(verbatim: reason ?? "Open a deck from the library to begin building slides.")
            if openDraft != nil {
                Text("Your unfinished changes to it are kept on this Mac. You can open them as a new presentation.")
            }
        } actions: {
            if let openDraft { Button("Open as a New Presentation", action: openDraft) }
            if let startBlank { Button("Start a Blank Presentation", action: startBlank) }
        }
    }
}

/// Offers a refused deck as a copy, beside the refusal.
struct OffersImportAsACopy: ViewModifier {
    @Binding var refused: LampRefusedDeckImport?
    let bringIn: (LampPresentationDeck) -> Void

    func body(content: Content) -> some View {
        content.alert("Presentation Not Imported", isPresented: Binding(
            get: { refused != nil }, set: { if !$0 { refused = nil } }
        ), presenting: refused) { refused in
            Button("Import as a Copy") { bringIn(LampSlideStudioSaving.copy(of: refused.deck)) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(verbatim: $0.message) }
    }
}

struct SlidePresentationRequest: Codable, Hashable {
    let deckID: String
}

/// What saving the deck on screen came to: whether the library now holds
/// the deck as it is.
enum SlideStudioSave: Equatable {
    /// Stored now, or already as stored.
    case stored
    /// Not valid, so kept beside the app as a draft, not in the library.
    case heldAsDraft
    /// Couldn't be written; the error was shown.
    case failed
    case noDeck

    /// Whether Play may cue a presenter, which reads the deck from the
    /// library: only once it holds the deck as edited.
    var letsPlayCue: Bool { self == .stored }
}

/// The slide rail's tiles in view, by slide id, kept out of SwiftUI's
/// state: read only when a key arrives.
final class SlideRailVisibility {
    var ids: Set<String> = []
}

/// What a key the slide rail takes does with the chosen slide.
enum SlideRailKeys {
    enum Response: Equatable {
        /// Acts on it: an arrow moves from it, Delete removes it.
        case act
        /// Only brings it into view: it is scrolled out of sight, where the
        /// rail's focus, shown on its tile, can't be seen.
        case reveal(String)
    }

    /// With nothing chosen, an arrow chooses the first slide, so it acts.
    static func response(selected: String?, inView: Set<String>) -> Response {
        guard let selected, !inView.contains(selected) else { return .act }
        return .reveal(selected)
    }

    /// The slide to bring into view as the rail takes the keyboard: the
    /// chosen one, where it is scrolled out of sight, so tabbing into the
    /// rail shows where the keys will act (Codex, round 5).
    static func revealOnFocus(selected: String?, inView: Set<String>) -> String? {
        if case .reveal(let id) = response(selected: selected, inView: inView) { return id }
        return nil
    }
}

/// How the slide rail marks the chosen slide: a soft tile in the text's own
/// colour, and the link blue, edged, while the rail has the keyboard.
enum SlideRailTile {
    static func fill(isSelected: Bool, railHasKeyboard: Bool) -> Color {
        guard isSelected else { return .clear }
        return railHasKeyboard ? Color.lampLink.opacity(0.16) : Color.primary.opacity(0.1)
    }

    static func edge(isSelected: Bool, railHasKeyboard: Bool) -> Color? {
        isSelected && railHasKeyboard ? Color.lampLink : nil
    }
}

/// What the validator said of a deck, held with the deck it said it of, so
/// it is never read against another (Codex, round 1).
struct SlideStudioDeckCheck {
    let deck: LampPresentationDeck
    let issues: [LampPresentationDeckIssue]
    /// The deck's slides and blocks, by id, in order, as checked.
    private let shape: [[String]]

    init(deck: LampPresentationDeck, issues: [LampPresentationDeckIssue]) {
        self.deck = deck
        self.issues = issues
        shape = Self.shape(of: deck)
    }

    /// Each slide's id followed by its blocks' ids: what an issue's path,
    /// which names a slide and a block by place, is read against.
    private static func shape(of deck: LampPresentationDeck) -> [[String]] {
        deck.slides.map { [$0.id] + $0.blocks.map(\.id) }
    }

    /// What this says of `deck`: its issues where it checked that deck with
    /// the same slides and blocks in the same places, as it stood a moment
    /// before words still being checked were typed; nil for any other deck,
    /// or this one with a slide or block added, removed or moved, where a
    /// path would name the wrong one (Codex, rounds 1 and 2).
    func issues(for deck: LampPresentationDeck?) -> [LampPresentationDeckIssue]? {
        guard let deck, deck.id == self.deck.id, Self.shape(of: deck) == shape else { return nil }
        return issues
    }
}

/// Validates one Studio window's deck off the main thread, one check at a
/// time: a moment after the last edit to a deck already asked about, at once
/// for one newly opened, and not at all for a check superseded before it
/// began. Before, the pause waited on the last check to finish, so edits
/// made while a large deck's first check ran each began another, detached,
/// all running together (Codex, round 1).
@MainActor
final class SlideStudioDeckChecker {
    /// The checks, in turn. A call cancelled while it waited is let go
    /// without running; one already running runs to its end, the validator
    /// having no point to stop at, and its answer is dropped.
    private actor Worker {
        let validate: @Sendable (LampPresentationDeck) -> [LampPresentationDeckIssue]

        init(validate: @escaping @Sendable (LampPresentationDeck) -> [LampPresentationDeckIssue]) {
            self.validate = validate
        }

        func issues(in deck: LampPresentationDeck) -> [LampPresentationDeckIssue]? {
            guard !Task.isCancelled else { return nil }
            return validate(deck)
        }
    }

    private let worker: Worker
    private let pause: Duration
    /// The deck last asked about, checked or not.
    private var asked: String?

    init(
        pause: Duration = .milliseconds(200),
        validate: @escaping @Sendable (LampPresentationDeck) -> [LampPresentationDeckIssue] = {
            SlideStudioView.issues(in: $0)
        }
    ) {
        self.pause = pause
        worker = Worker(validate: validate)
    }

    /// What the validator says of `deck`; nil where the caller was cancelled
    /// first, as a window's check is by the next edit.
    func check(_ deck: LampPresentationDeck) async -> [LampPresentationDeckIssue]? {
        if asked == deck.id {
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return nil }
        }
        asked = deck.id
        let found = await worker.issues(in: deck)
        return Task.isCancelled ? nil : found
    }
}

struct SlideStudioView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var model: LibraryModel
    @EnvironmentObject private var remoteHost: LampPresentationRemoteHost
    @ObservedObject private var inbox = SlideStudioInbox.shared
    /// This window, to the inbox.
    @State private var windowToken = UUID()
    /// This window, to bring forward when a slide is sent to it.
    @State private var hostWindow = HostWindowBox()

    let request: SlideStudioRequest

    @State private var decks: [LampPresentationDeck] = []
    /// The decks in the deck menu's order: most recently changed first, as
    /// the Decks section sorts them. Read when the decks change,
    /// not on every redraw of the window.
    @State private var menuDeckIDs: [String] = []
    /// The decks the menu's order was read for: read again when they change.
    private struct MenuOrderKey: Equatable {
        let revision: Int
        let deckIDs: [String]
    }
    @State private var selectedDeckID: String?
    @State private var deck: LampPresentationDeck?
    /// The decks this window has moved on from, so an edit can be taken back.
    @State private var history = LampDeckEditHistory()
    /// True while an undo or redo is being applied, so putting the old deck
    /// back is not itself recorded as an edit to undo.
    @State private var isRestoring = false
    /// Mirrored into state rather than read from `history`, which is a class
    /// SwiftUI does not watch: read directly, these buttons would be right
    /// only because every change to the history happens to accompany a change
    /// to the deck, which is not a thing to rely on.
    @State private var canUndoEdit = false
    @State private var canRedoEdit = false
    @State private var savedDeck: LampPresentationDeck?
    /// The library's version the deck on screen was made from, as this window
    /// last read or wrote it. A draft's can be older than `savedDeck`.
    @State private var madeFrom: LampPresentationDeck?
    /// The autosave has said that it can't save over another version.
    @State private var saidNotSaved = false
    /// What the validator last said, and of which deck (`validateDeck`).
    @State private var check: SlideStudioDeckCheck?
    /// Runs those checks one at a time, a moment after the last edit.
    @State private var checker = SlideStudioDeckChecker()
    @State private var selectedSlideID: String?
    /// Whether the slide list has the keyboard. Arrow keys step between slides
    /// only while it does, so they still move the caret in the editors.
    @FocusState private var slideListFocused: Bool
    /// The rail's tiles in view (`SlideRailKeys`).
    @State private var railVisibility = SlideRailVisibility()
    /// Whether this window is the one in front, where the rail's keyboard
    /// focus is shown.
    @Environment(\.appearsActive) private var appearsActive
    @AppStorage("slideStudio.inspectorWidth") private var inspectorWidth = 340.0
    @State private var inspectorPane: InspectorPane = .slide
    /// Empty until the list arrives from `PresentationTypefaces`.
    @State private var typefaceFamilies: [String] = []
    @State private var saveTask: Task<Void, Never>?
    @State private var statusMessage = ""
    /// The picture blocks a chosen video is being prepared for, by slide id
    /// and block id, each with the choice that is to land: its still taken,
    /// and a copy made smaller where it must be. A later choice for the same
    /// block replaces the token, so the earlier one is dropped when it ends.
    @State private var preparingVideos: [String: UUID] = [:]
    @State private var errorMessage: String?
    @State private var isLoading = true
    /// Why there is no deck here, where one was asked for.
    @State private var nothingToOpen: String?
    /// The unfinished changes kept of that deck.
    @State private var draftOfNothing: LampPresentationDeck?
    /// The deck whose draft the one on screen was made from, until it is
    /// stored.
    @State private var fromDraftOf: String?
    @State private var refusedImport: LampRefusedDeckImport?
    @State private var showingDeleteConfirmation = false
    @State private var showingRemotePairing = false
    /// A PDF export is drawing. Drawing is main-actor work that yields between
    /// pages, so the window stays live and a second export could otherwise be
    /// started on top of the first.
    @State private var isExportingPDF = false
    /// Draws the slides' designs again as their settings change (the slide
    /// design layer plan's item 10), made once the window is up.
    @State private var designer: LampStudioDesigner?
    /// The slides whose design an edit here left drawn in the old look,
    /// as a theme edit does: said, with Redraw Designs beside it, and never
    /// redrawn by themselves (core records 0130 and 0138).
    @State private var designsInOldLook: Set<String> = []
    /// The look each still was seen drawn in, from which
    /// `designsInOldLook` is read for whatever deck is on screen, after an
    /// undo, a redo or a copied slide as after an edit.
    @State private var looks = LampStudioLooks()
    /// How many designs the last Redraw Designs couldn't draw.
    @State private var redrawFailures = 0
    @State private var showingGallery = false
    /// The template the gallery is drawing to insert, if one.
    @State private var insertingTemplate: String?
    /// Counts drawings that left the deck as it was, so the canvas is drawn
    /// again for a still written back under its own name.
    @State private var stillsRedrawn = 0
    /// How the writing splits across the slides, kept rather than worked out
    /// in `body`: splitting it reads the whole writing, and the notes pane
    /// asked on every redraw. Refreshed when what it depends on changes.
    @State private var resolution: LampPresentationManuscriptNotes.Resolution?
    /// What `resolution` was worked out from, so a change it already reflects
    /// isn't split again.
    @State private var resolvedInputs: ManuscriptNotesInputs?

    /// Laid over the slides in the strip that are not selected: nothing in
    /// light, a fifth of black in dark. Resolved as it is drawn, so it
    /// follows the window's appearance.
    private static let restingThumbnailShade = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            // Enough to keep the rail from glaring, not so much that the
            // slides not being worked on look disabled.
            ? NSColor.black.withAlphaComponent(0.1)
            : .clear
    })

    private var store: LampPresentationDeckStore {
        LampPresentationDeckStore(rootURL: model.library.rootURL)
    }

    /// Studio's designer: its stills into the library, each drawing that
    /// lands written into the deck whole while its slide still asks for it
    /// (core record 0133), as one step of undo per edit, a drag's drawings
    /// one.
    private func makeDesigner() -> LampStudioDesigner? {
        guard let three = LampAnimationRuntime.threeFolderURL else { return nil }
        final class Session { var renderer: LampDesignRenderer? }
        let session = Session()
        let made = LampStudioDesigner(assets: store.assetsDirectoryURL, library: model.library.rootURL) {
            if let renderer = session.renderer { return renderer }
            let renderer = LampDesignRenderer(three: three)
            session.renderer = renderer
            return renderer
        }
        // Redraw Designs, written when its last drawing lands or fails, as
        // one step of its own (core record 0138).
        made.batchLanded = { [weak made] batch in
            guard let made, let current = deck, current.id == batch.deckID else { return }
            for batched in batch.drawings {
                looks.note(
                    batched.drawing.still, with: batched.drawing.with,
                    drawnIn: .init(theme: batched.drawing.theme, size: batched.drawing.size)
                )
            }
            // Drawn again unchanged in the look the slide has now: that look
            // is its still's, though nothing in the deck changes.
            for (slideID, seen) in batch.confirmed {
                guard let slide = current.slides.first(where: { $0.id == slideID }), let look = batch.looks[slideID],
                      LampStudioLook(of: slide, in: current).same(as: look)
                else { continue }
                looks.note(seen.still, with: seen.with, drawnIn: look)
            }
            // A design it couldn't draw says why in its own settings; here,
            // how many (Codex, round 4 on item 10's sixth commit).
            // Said apart from saving, which says its own (Codex, round 5).
            redrawFailures = batch.failed.count
            guard let edited = LampStudioDesign.applyingBatch(
                batch, to: current, skipping: { made.isWriting($0, in: current) }, altText: Self.designAltText(of:)
            ) else {
                // Nothing to write: what it says, and a still put back where
                // it was gone, drawn afresh.
                designsInOldLook = looks.oldLook(in: current, drawable: drawable(in: current))
                stillsRedrawn += 1
                return
            }
            history.noteInteraction(.choice)
            deck = edited
            history.onScreen = edited
        }
        made.landed = { [weak made] drawing, request in
            guard let made, let current = deck,
                  let slide = current.slides.first(where: { $0.id == drawing.slideID }),
                  let edited = made.applying(drawing, for: request, to: current, altText: Self.designAltText(of: slide))
            else { return }
            // The same design drawn again, as Draw Again draws a still that
            // was gone: the deck is unchanged and records no step, but the
            // canvas reads the still afresh (Codex, round 5 on item 10's
            // fifth commit).
            guard edited != current else {
                // Drawn again as it was, as Draw Again may: its look is
                // known now (Codex, round 7 on item 10's sixth commit).
                looks.note(drawing.still, with: drawing.with, drawnIn: .init(theme: drawing.theme, size: drawing.size))
                designsInOldLook = looks.oldLook(in: current, drawable: drawable(in: current))
                stillsRedrawn += 1
                return
            }
            looks.note(drawing.still, with: drawing.with, drawnIn: .init(theme: drawing.theme, size: drawing.size))
            if let interaction = request.interaction { history.noteInteraction(interaction) }
            deck = edited
            // Held now, before the drawing lets go of its still (core 0137).
            history.onScreen = edited
            if let timing = made.timings.last { LampStudioDesignTiming.note(timing, edited: drawing.slideID) }
        }
        return made
    }

    /// Whether the deck may hold a design Redraw Designs would draw: a kit
    /// design, or one whose page is in a writing's workspace in a deck from a
    /// writing. Read from the deck alone, since the menu is read as the deck
    /// changes, a typed word included; one whose workspace isn't here is
    /// passed over when the batch is asked.
    private var deckHasDrawableDesign: Bool {
        guard let deck else { return false }
        return deck.slides.contains { slide in
            guard let page = slide.design?.page else { return false }
            return LampDesignRenderer.isKitPage(page) || (deck.writingID != nil && LampDesignRenderer.isWorkspacePage(page))
        }
    }

    /// Whether a design's page in `deck` can be drawn here: a kit page, or
    /// one in the deck's writing's workspace on this Mac.
    private func drawable(in deck: LampPresentationDeck) -> (String) -> Bool {
        let designer = designer
        return { page in
            LampDesignRenderer.isKitPage(page) || designer?.source(of: page, writingID: deck.writingID).isDrawable == true
        }
    }

    /// Draws `template` and inserts it after the selected slide, as one
    /// step of undo, its still held from the prune until the deck on screen
    /// names it (core records 0137 and 0139).
    private func insertTemplate(_ template: LampStudioGallery.Template) {
        guard let designer, insertingTemplate == nil, let opened = deck else { return }
        insertingTemplate = template.name
        // After the slide chosen now, and not where the selection has moved
        // by the time it is drawn; dropped if an undo, a redo or another
        // deck comes first (Codex, round 8 on item 10's seventh commit).
        let anchor = selectedSlideID ?? opened.slides.last?.id
        let generation = designer.generation
        Task { @MainActor in
            let hold = LampPresentationAssetHolds.hold()
            defer {
                hold.release()
                insertingTemplate = nil
            }
            do {
                let drawn = try await designer.drawTemplate(template.page, in: opened, holding: hold)
                guard designer.generation == generation, deck?.id == opened.id else { return }
                guard let current = deck,
                      let (edited, slideID) = LampStudioGallery.inserting(
                        template, drawn: drawn, into: current, after: anchor
                      )
                else {
                    errorMessage = "Lamp couldn’t add the \(template.title) design to this deck as it is now."
                    return
                }
                looks.note(
                    drawn.drawing.still, with: drawn.drawing.with,
                    drawnIn: .init(theme: drawn.drawing.theme, size: drawn.drawing.size)
                )
                history.noteInteraction(.choice)
                deck = edited
                history.onScreen = edited
                selectedSlideID = slideID
                showingGallery = false
            } catch is CancellationError {
                // Overtaken: nothing to say.
            } catch {
                errorMessage = "Lamp couldn’t draw the \(template.title) design: \(error.localizedDescription)"
            }
        }
    }

    private func redrawDesigns() {
        guard let deck else { return }
        redrawFailures = 0
        designer?.redrawAll(deck)
    }

    /// What a design's still is said to show, for the block an older Lamp
    /// draws: the block's own words where it has them, else the slide's
    /// title.
    static func designAltText(of slide: LampPresentationSlide) -> String {
        let named = slide.blocks.first { $0.isBackground && $0.assetPath == slide.design?.still }?.altText
        if let named, !named.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return named }
        return slide.blocks.first { $0.kind == .title }?.text ?? "The slide's design"
    }

    /// Reads the decks' file dates off the main thread and orders the menu
    /// by them: a read per deck on every autosave held up typing.
    private func refreshMenuOrder() async {
        let store = store
        let summaries = decks.map { ($0.id, $0.title) }
        let ordered = await Task.detached(priority: .utility) {
            LampPresentationShelf.sorted(
                summaries.map {
                    LampPresentationShelf.Deck(
                        id: $0.0, title: $0.1, writingID: nil, writingTitle: nil,
                        modified: store.modificationDate(ofDeck: $0.0)
                    )
                },
                by: .recent
            ).map(\.id)
        }.value
        guard !Task.isCancelled else { return }
        if ordered != menuDeckIDs { menuDeckIDs = ordered }
    }

    /// The decks most recently changed first; any not yet ordered, last.
    private var menuDecks: [LampPresentationDeck] {
        let byID = Dictionary(decks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = menuDeckIDs.compactMap { byID[$0] }
        return ordered + decks.filter { !menuDeckIDs.contains($0.id) }
    }

    /// Brings the library window forward on Decks, opening one if
    /// none is open.
    private func showAllPresentations() {
        CommandPaletteWindows.send(.route(.section(.presentations))) { openWindow(id: "reader") }
    }

    /// The remembered width, held to the range the handle allows, so a stored
    /// value from elsewhere can't size the inspector outside it.
    private var shownInspectorWidth: Double {
        min(max(inspectorWidth, 300), 430)
    }

    private func typefaceName(_ typeface: String?, unset: String) -> String {
        switch typeface {
        case nil, "": unset
        case "system-rounded": "Lamp Rounded"
        case "system-sans": "System Sans"
        case "system-serif": "System Serif"
        case let family?: family
        }
    }

    /// A deck typeface: Lamp's three, then the families this Mac has. `unset`
    /// names what nil means here — Lamp Rounded for the body, the body's own
    /// for headings, which can then still choose Lamp Rounded by name.
    private func typefaceMenu(_ typeface: Binding<String?>, unset: String) -> some View {
        let named = ["", "system-rounded", "system-sans", "system-serif"]
        return Menu(typefaceName(typeface.wrappedValue, unset: unset)) {
            Picker(unset, selection: Binding(
                get: { typeface.wrappedValue ?? "" },
                set: { typeface.wrappedValue = $0.isEmpty ? nil : $0 }
            )) {
                Text(unset).tag("")
                if unset != "Lamp Rounded" {
                    Text("Lamp Rounded").tag("system-rounded")
                }
                Text("System Sans").tag("system-sans")
                Text("System Serif").tag("system-serif")
                Divider()
                ForEach(typefaceFamilies, id: \.self) { family in
                    Text(family).tag(family)
                }
                // Before the list arrives, and for a family this Mac doesn't
                // have, the deck's own still needs a tag.
                if let family = typeface.wrappedValue, !named.contains(family),
                   !typefaceFamilies.contains(family) {
                    Text(family).tag(family)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .lampMenu()
        .controlSize(.small)
    }

    /// What the deck would be saved as, so a heading cleared to leave it off
    /// is not an error (`withoutEmptyTextBlocks`).
    ///
    /// Checked as the editor holds it, so a path names the block the author
    /// sees, less the errors of text blocks cleared to leave them off.
    nonisolated static func issues(in deck: LampPresentationDeck) -> [LampPresentationDeckIssue] {
        let cleared = Set(deck.slides.enumerated().flatMap { slideIndex, slide in
            slide.blocks.enumerated().compactMap { blockIndex, block in
                block.kind != .image && block.kind != .chart
                    && block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "slides[\(slideIndex)].blocks[\(blockIndex)]" : nil
            }
        })
        let asEdited = LampPresentationDeckValidator.validate(deck).filter { issue in
            !cleared.contains { issue.path == $0 || issue.path.hasPrefix($0 + ".") }
        }
        // What only the saved form has wrong: a slide left with no blocks
        // once its cleared heading is left off. Slide and deck paths only,
        // which mean the same in both.
        let known = Set(asEdited.map(\.id))
        let asSaved = LampPresentationDeckValidator.validate(deck.withoutEmptyTextBlocks).filter { issue in
            !issue.path.contains(".blocks[") && !known.contains(issue.id)
        }
        return asEdited + asSaved
    }

    /// Whether `deck` may be exported: it has no error, checked as it is now,
    /// not as the validator last found it.
    nonisolated static func canPublish(_ deck: LampPresentationDeck) -> Bool {
        !issues(in: deck).contains { $0.severity == .error }
    }

    /// Checks the deck on screen off the main thread (`SlideStudioDeckChecker`):
    /// at once for a deck just opened, and a moment after an edit, so a
    /// burst of typing is checked once. Asked of the deck in `body`, every
    /// keystroke validated the whole deck twelve times over, twice for each
    /// of the four toolbar controls it gates and the bar beneath: on a
    /// ninety-one slide deck four fifths of the main thread's time as it was
    /// typed in. Play, Export Deck and Export PDF check again as they are
    /// chosen, so a deck edited into an error a moment ago is never
    /// presented or exported.
    private func validateDeck() async {
        guard let deck else {
            check = nil
            return
        }
        guard check?.deck != deck, let found = await checker.check(deck) else { return }
        check = SlideStudioDeckCheck(deck: deck, issues: found)
    }

    /// What the validator says of the deck on screen: none while a deck
    /// just opened is still being checked (`isChecking`).
    private var issues: [LampPresentationDeckIssue] {
        check?.issues(for: deck) ?? []
    }

    /// Whether the deck on screen has not been checked yet: what was found
    /// is of another deck, whose paths name other blocks (Codex, round 1).
    private var isChecking: Bool {
        deck != nil && check?.issues(for: deck) == nil
    }

    private var hasErrors: Bool {
        issues.contains { $0.severity == .error }
    }

    private var hasUnsavedChanges: Bool {
        deck != savedDeck
    }

    private var canSave: Bool { deck != nil && !hasErrors && hasUnsavedChanges }

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Opening Slide Studio…")
            } else if let deckBinding = bindingToDeck {
                // A sidebar of its own, as the reader has: window content runs
                // up under the toolbar, so a plain split view drew its divider
                // through the title bar and the deck's title across it.
                NavigationSplitView {
                    slideNavigator(deck: deckBinding)
                        .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 300)
                } detail: {
                    editor(deck: deckBinding)
                        .frame(minWidth: 820)
                }
            } else {
                SlideStudioNoDeck(
                    reason: nothingToOpen,
                    openDraft: draftOfNothing.map { draft in { openAsNew(draftOf: draft.id) } },
                    startBlank: draftOfNothing != nil && blankIsOffered ? { loadInitialDeck(pastDraft: true) } : nil
                )
            }
        }
        .navigationTitle(deck?.title ?? "Slide Studio")
        .toolbar { studioToolbar }
        .modifier(TakesSave(canSave: canSave) { _ = saveNow() })
        .toolbarLabelsFit(from: ToolbarLabelFit.slideStudio)
        .task(id: request) { loadInitialDeck() }
        .task(id: deck) { await validateDeck() }
        .task {
            typefaceFamilies = await Task.detached(priority: .utility) {
                PresentationTypefaces.families
            }.value
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                await refreshDecksFromDisk()
            }
        }
        .onChange(of: selectedDeckID) { _, deckID in selectDeck(deckID) }
        .onChange(of: deck?.id, initial: true) { _, deckID in
            inbox.setWindow(windowToken, showing: deckID)
            if let deckID, let slideID = inbox.takeSelection(for: deckID),
               deck?.slides.contains(where: { $0.id == slideID }) == true {
                selectedSlideID = slideID
            }
            receiveSentSlides()
        }
        // Not `.onReceive(inbox.$pending)`: a published value's publisher
        // fires before the value changes, so the slide was not there yet.
        .onChange(of: inbox.pending) { receiveSentSlides() }
        .background(HostWindowReader(box: hostWindow))
        .task(id: MenuOrderKey(revision: inbox.revision, deckIDs: decks.map(\.id))) { await refreshMenuOrder() }
        .onChange(of: decks, initial: true) { _, decks in
            if !isLoading { inbox.note(decks, rootURL: model.library.rootURL) }
        }
        .task { if designer == nil { designer = makeDesigner() } }
        #if DEBUG || LAMP_MEASURE
        .modifier(LampMeasure.StudioHook(deck: deck, designer: designer) { deck })
        #endif
        // The designer's callback holds this window's state: let go with
        // the window (Codex, on item 10's fifth commit).
        // What it asked is forgotten, so a drawing still to start draws
        // nothing and one drawing writes no still (Codex, round 6 on item
        // 10's fifth commit).
        .onDisappear {
            designer?.forgetAll()
            designer?.landed = nil
            designer = nil
        }
        .onChange(of: deck) { previousDeck, updatedDeck in
            // Another deck: what was asked of a design no longer stands. An
            // undo or a redo forgets it before the deck changes (`undoEdit`),
            // and a drawing lands only where the slide's design is still the
            // one it was asked over (`LampStudioDesigner.applying`).
            if LampStudioDesigner.isAnotherDeck(from: previousDeck, to: updatedDeck) { redrawFailures = 0 }
            // What it says of designs in an old look, read from the deck now,
            // where what it reads changed: not on a typed word.
            if LampStudioLooks.inputsChanged(from: previousDeck, to: updatedDeck) {
                if let updatedDeck {
                    looks.noteUnseen(in: updatedDeck)
                    designsInOldLook = looks.oldLook(in: updatedDeck, drawable: drawable(in: updatedDeck))
                } else {
                    designsInOldLook = []
                }
            }
            // Another deck, or the same deck relinked to another writing,
            // forgets what was asked; a slide gone, what was asked of it.
            designer?.deckChanged(from: previousDeck, to: updatedDeck)
            if let previousDeck, !isRestoring, previousDeck.id == updatedDeck?.id {
                // Only an edit to the deck on screen. Changing deck is a move,
                // not something to undo, and `applySelection` clears the
                // history for that.
                history.record(previousDeck)
                // A theme, ground or shape edit redraws nothing (core record
                // 0130): Studio says what it left in the old look and offers
                // Redraw Designs, and stops one under way (0138).
                if let updatedDeck, designer?.batch != nil || redrawFailures > 0,
                   LampStudioLooks.inputsChanged(from: previousDeck, to: updatedDeck),
                   !LampStudioDesign.designsInOldLook(
                       from: previousDeck, to: updatedDeck, drawable: drawable(in: updatedDeck)
                   ).isEmpty {
                    designer?.cancelBatch()
                    // What the last batch couldn't draw is moot in a new look.
                    redrawFailures = 0
                }
            }
            isRestoring = false
            history.onScreen = updatedDeck
            canUndoEdit = history.canUndo
            canRedoEdit = history.canRedo
            scheduleAutosave(updatedDeck)
        }
        // Off the main thread: a long writing over many slides takes a while
        // to split, and opening a deck waited for it.
        .task(id: manuscriptNotesInputs) {
            let inputs = manuscriptNotesInputs
            guard inputs != resolvedInputs else { return }
            guard let deck, deck.followsManuscript, let manuscript = inputs.manuscript else {
                resolution = nil
                resolvedInputs = inputs
                return
            }
            let resolved = await Task.detached(priority: .userInitiated) {
                LampPresentationManuscriptNotes.resolve(deck: deck, manuscript: manuscript)
            }.value
            guard !Task.isCancelled else { return }
            resolution = resolved
            resolvedInputs = inputs
        }
        .alert("Slide Studio", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .modifier(OffersImportAsACopy(refused: $refusedImport) { bringIn($0, isCopy: true) })
        .confirmationDialog(
            "Delete \(deck?.title ?? "this deck")?",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Deck", role: .destructive) { deleteSelectedDeck() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the editable .lampdeck document from the library.")
        }
        .onDisappear {
            inbox.setWindow(windowToken, showing: nil)
            saveTask?.cancel()
            saveNow(closing: true)
            // A video still being prepared would land after the save, in a
            // deck no longer shown; it is dropped, and its files with it.
            preparingVideos.removeAll()
        }
    }

    /// Slides sent to the deck on screen, added at its end as an edit like any
    /// other: saved by the autosave, and undoable.
    private func receiveSentSlides() {
        guard let deckID = deck?.id else { return }
        let sent = inbox.take(for: deckID)
        guard !sent.isEmpty else { return }
        deck?.slides += sent
        selectedSlideID = sent.last?.id
        // The window raises itself: it alone knows it is the one, whatever
        // its deck is called on disk or on screen.
        // Ordering front leaves a minimized window in the Dock;
        // deminiaturizing brings it forward itself.
        if let window = hostWindow.window {
            if window.isMiniaturized { window.deminiaturize(nil) } else { window.makeKeyAndOrderFront(nil) }
        }
        statusMessage = sent.count == 1 ? "Added a slide" : "Added \(sent.count) slides"
    }

    /// Whether the slide rail has the keyboard in the window in front.
    private var railHasKeyboard: Bool {
        slideListFocused && appearsActive
    }

    private var bindingToDeck: Binding<LampPresentationDeck>? {
        guard deck != nil else { return nil }
        return Binding(
            get: { deck ?? LampPresentationDeck.starter() },
            set: { deck = $0 }
        )
    }

    @ToolbarContentBuilder
    private var studioToolbar: some ToolbarContent {
        ToolbarItemGroup {
            // Deliberately without a key equivalent. In AppKit a menu or
            // toolbar shortcut is consulted before the responder chain, so
            // taking Command-Z here would take it from the text field being
            // typed in, and undoing a word would undo the whole slide
            // instead. Wiring these to the window's UndoManager is what lets
            // both live together, and is a piece of work in its own right.
            Button("Undo Edit", systemImage: "arrow.uturn.backward") { undoEdit() }
                .help("Take back the last change to this deck")
                .disabled(!canUndoEdit)
            Button("Redo Edit", systemImage: "arrow.uturn.forward") { redoEdit() }
                .help("Put back the change that was taken back")
                .disabled(!canRedoEdit)
        }

        // The deck's file actions in one labelled menu, as a document app
        // keeps them under File: four icons of one weight in a row — import,
        // export, PDF, delete — were the densest stretch of a toolbar judged
        // a row of look-alike glyphs.
        ToolbarItem {
            Menu {
                // Saving is automatic — the status bar says when it is done —
                // so Save is kept here, rather than as a lone checkmark in the
                // toolbar that read as a status light. ⌘S is File's.
                Button("Save", systemImage: "checkmark.circle") { saveNow() }
                    .disabled(!canSave)
                Divider()
                // Draws every design it can again in the deck's look now, as
                // one step of undo (core record 0138).
                Button("Redraw Designs", systemImage: "arrow.triangle.2.circlepath") { redrawDesigns() }
                    .disabled(designer == nil || !deckHasDrawableDesign || designer?.batch != nil)
                Divider()
                Button("Import Deck…", systemImage: "square.and.arrow.down") { importDeck() }
                Button("Export Deck…", systemImage: "square.and.arrow.up") { exportDeck() }
                    .disabled(deck == nil || hasErrors)
                Menu("Export PDF", systemImage: "doc.richtext") {
                    Button("Slides Only…") { exportPDF(includesSpeakerNotes: false) }
                    Button("Slides with Speaker Notes…") { exportPDF(includesSpeakerNotes: true) }
                }
                .disabled(deck == nil || hasErrors || isExportingPDF)
                Divider()
                Button("Delete Deck…", systemImage: "trash", role: .destructive) {
                    showingDeleteConfirmation = true
                }
                .disabled(deck == nil)
            } label: {
                Label("Deck", systemImage: LampLibraryPlace.decks.systemImage)
                    .labelStyle(.titleAndIcon)
            }
            .help("Save, import, export or delete this deck")
        }

        ToolbarItem {
            Button {
                remoteHost.start()
                showingRemotePairing = true
            } label: {
                Label(
                    remoteHost.connectedClientNames.isEmpty ? "Remote" : "Remote Connected",
                    systemImage: remoteHost.connectedClientNames.isEmpty ? "qrcode" : "iphone.and.arrow.forward"
                )
            }
            .fittingToolbarLabel()
            .accessibilityLabel(remoteHost.connectedClientNames.isEmpty ? "Pair Remote" : "Remote Connected")
            .popover(isPresented: $showingRemotePairing, arrowEdge: .bottom) {
                SlideRemotePairingView(
                    pairingCode: remoteHost.pairingCode,
                    remembered: remoteHost.rememberedRemotes,
                    forget: { remoteHost.forget($0) },
                    forgetAll: { remoteHost.forgetAllRemotes() }
                )
                // Read when the list is about to be shown, never at launch.
                .onAppear { remoteHost.refreshRememberedRemotes() }
            }
            .help("Pair an iPhone or iPad before presenting")
        }

        ToolbarItem {
            // Named, as Keynote names its own: the one action the window
            // is for, and the only one in the accent.
            Button { presentDeck() } label: {
                Label("Play", systemImage: "play.fill")
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.lampProminent)
            .disabled(deck == nil || hasErrors)
            .help("Present this deck")
        }
    }

    private func slideNavigator(
        deck deckBinding: Binding<LampPresentationDeck>
    ) -> some View {
        VStack(spacing: 0) {
            // The deck's title in full, as the head of the rail, with the
            // other decks a click away: a pop-up cut a talk's title — often
            // a question — off after a few words.
            Menu {
                Picker("Deck", selection: $selectedDeckID) {
                    ForEach(menuDecks) { candidate in
                        Text(candidate.title).tag(Optional(candidate.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                // The way back to every deck, in the library window.
                Button("Show All Decks", systemImage: LampLibraryPlace.decks.systemImage) {
                    showAllPresentations()
                }
            } label: {
                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(deckBinding.wrappedValue.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text("\(deckBinding.wrappedValue.slides.count) slides")
                            .font(.caption)
                            .foregroundStyle(Color.lampSecondaryText)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.lampSecondaryText)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help("Choose another deck")
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(deckBinding.slides.wrappedValue.enumerated()), id: \.element.id) { index, slide in
                        Button {
                            selectedSlideID = slide.id
                            slideListFocused = true
                        } label: {
                            let isSelected = selectedSlideID == slide.id
                            HStack(alignment: .top, spacing: 8) {
                                // Numbered in a column of their own, as
                                // Keynote numbers its slides, so the number
                                // is found without reading the caption.
                                Text("\(index + 1)")
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                    .frame(width: 20, alignment: .trailing)
                                    .padding(.top, 3)
                            VStack(alignment: .leading, spacing: 5) {
                                ZStack(alignment: .topTrailing) {
                                    // The thumbnail is kept clear of the
                                    // selection, so moving between slides
                                    // redraws two rings rather than every
                                    // slide in the deck. Drawing a slide is
                                    // not cheap — a picture behind one has
                                    // its page laid out three times, to find
                                    // the words, read the picture under them
                                    // and set them again — and the strip was
                                    // paying that for every slide on every
                                    // keystroke.
                                    SlideThumbnail(
                                        slide: slide,
                                        style: .init(deck: deckBinding.wrappedValue),
                                        store: store
                                    )
                                    .equatable()
                                    // In dark, the slides not being worked
                                    // on step back a little: a column of
                                    // bright pages glared beside the canvas.
                                    .overlay {
                                        if !isSelected {
                                            RoundedRectangle(cornerRadius: 5)
                                                .fill(Self.restingThumbnailShade)
                                                .allowsHitTesting(false)
                                        }
                                    }
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 5)
                                            .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                                    }


                                    if slide.isHidden {
                                        Image(systemName: "eye.slash.fill")
                                            .font(.caption2)
                                            .padding(5)
                                            .background(.ultraThinMaterial, in: Circle())
                                            .padding(4)
                                    }
                                }
                            }
                            }
                            .padding(6)
                            // The selected slide sits on a soft tile, as
                            // Keynote's rail marks it, rather than in a red
                            // ring that competed with Play for the accent.
                            // With the rail holding the keyboard, the tile
                            // is in the link blue, edged, so a keyboard user
                            // sees where the arrow keys move from, with no
                            // ring round the whole rail (Codex, round 1).
                            .background(
                                SlideRailTile.fill(isSelected: isSelected, railHasKeyboard: railHasKeyboard),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .overlay {
                                if let edge = SlideRailTile.edge(isSelected: isSelected, railHasKeyboard: railHasKeyboard) {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(edge, lineWidth: 2)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        // The slide's name in the tooltip rather than under it,
                        // as Keynote's rail has it: printed beneath, it repeated
                        // the title the thumbnail already shows, and spaced the
                        // rail so that fewer slides were in view.
                        .help("\(index + 1). \(slide.displayTitle)")
                        .accessibilityLabel("\(index + 1). \(slide.displayTitle)")
                        .id(slide.id)
                        // Which tiles are in view, for the keys the rail
                        // takes (`SlideRailKeys`). Held aside, not as state:
                        // a tile scrolling past redraws nothing.
                        .onScrollVisibilityChange(threshold: 0.5) { visible in
                            if visible { railVisibility.ids.insert(slide.id) } else { railVisibility.ids.remove(slide.id) }
                        }
                        .contextMenu {
                            Button("Duplicate") { duplicateSlide(slide.id) }
                            Button(slide.isHidden ? "Show Slide" : "Hide Slide") {
                                toggleHidden(slide.id)
                            }
                            Divider()
                            Button("Delete Slide", role: .destructive) { deleteSlide(slide.id) }
                                .keyboardShortcut(.delete, modifiers: [])
                                .disabled(deckBinding.slides.wrappedValue.count == 1)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
            .focusable()
            .focused($slideListFocused)
            // Without the focus ring: the rail takes the keyboard whenever a
            // slide is clicked, so the ring stood round the whole strip all
            // the time. The chosen slide's tile marks where the arrow keys
            // move from, as Keynote's rail does.
            .focusEffectDisabled()
            // A key acts on the chosen slide only where it can be seen:
            // scrolled out of view, the first press brings it back, and does
            // nothing else (Codex, round 3). Its tile is what shows the rail
            // has the keyboard, so out of view nothing did.
            .onMoveCommand { direction in
                if case .reveal(let id) = SlideRailKeys.response(selected: selectedSlideID, inView: railVisibility.ids) {
                    withAnimation(.easeOut(duration: 0.15)) { scroller.scrollTo(id, anchor: .center) }
                    return
                }
                switch direction {
                case .up, .left: selectSlide(by: -1)
                case .down, .right: selectSlide(by: 1)
                @unknown default: break
                }
            }
            // Delete or Backspace with the rail in focus deletes the slide
            // chosen, as the context menu does and as Keynote's rail does:
            // undoable, so not asked about first. Never the deck's last.
            .onDeleteCommand {
                switch SlideRailKeys.response(selected: selectedSlideID, inView: railVisibility.ids) {
                case .reveal(let id):
                    withAnimation(.easeOut(duration: 0.15)) { scroller.scrollTo(id, anchor: .center) }
                case .act:
                    if let selectedSlideID { deleteSlide(selectedSlideID) }
                }
            }
            .onChange(of: selectedSlideID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.15)) { scroller.scrollTo(id, anchor: .center) }
            }
            .onChange(of: slideListFocused) { _, focused in
                guard focused, let id = SlideRailKeys.revealOnFocus(
                    selected: selectedSlideID, inView: railVisibility.ids
                ) else { return }
                withAnimation(.easeOut(duration: 0.15)) { scroller.scrollTo(id, anchor: .center) }
            }
            }

            Divider()
            HStack {
                Button("Add Slide", systemImage: "plus") { addSlide() }
                .buttonStyle(.lampSecondary)
                .controlSize(.small)
                // The kit's templates, drawn in this deck's look (core
                // record 0139).
                Button("Add Design", systemImage: "square.grid.3x3") { showingGallery = true }
                    .buttonStyle(.lampSecondary)
                    .controlSize(.small)
                    .disabled(designer == nil || deck == nil)
                    .popover(isPresented: $showingGallery, arrowEdge: .top) {
                        if let designer, let deck {
                            StudioGallery(deck: deck, designer: designer, inserting: insertingTemplate) { template in
                                insertTemplate(template)
                            }
                        }
                    }
                Spacer()
                Button("Move Up", systemImage: "arrow.up") { moveSlide(by: -1) }
                    .labelStyle(.iconOnly)
                    .disabled(!canMoveSlide(by: -1))
                Button("Move Down", systemImage: "arrow.down") { moveSlide(by: 1) }
                    .labelStyle(.iconOnly)
                    .disabled(!canMoveSlide(by: 1))
            }
            .controlSize(.small)
            .padding(10)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func editor(deck deckBinding: Binding<LampPresentationDeck>) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack {
                        Color(nsColor: .underPageBackgroundColor)
                        if let slide = selectedSlide {
                            LampPresentationSlideCanvas(
                                slide: slide,
                                deck: deckBinding.wrappedValue,
                                store: store
                            )
                            .id(stillsRedrawn)
                            .aspectRatio(deckBinding.wrappedValue.aspectRatio.ratio, contentMode: .fit)
                            .slideStudioReadsFrameTreatments()
                            .overlay { SlideStudioFrameOutlines(slide: slide) }
                            // A lighter shadow: the slide is lifted off the
                            // canvas, not weighed down on it.
                            .shadow(color: .black.opacity(0.16), radius: 9, y: 3)
                            // Tighter, so the slide takes more of the canvas.
                            .padding(30)
                        }
                    }
                    .frame(minHeight: 440)

                    Divider()
                    // Held lower than before: a slide's notes run to a few
                    // lines, and the pane stood mostly empty beneath them
                    // while taking height from the slide.
                    speakerNotesEditor
                        .frame(minHeight: 120, idealHeight: 150, maxHeight: 190)
                }

                PaneResizeHandle(
                    axis: .horizontal,
                    preferredSize: $inspectorWidth,
                    displayedSize: shownInspectorWidth,
                    minimumSize: 300,
                    maximumSize: 430
                )
                inspector(deck: deckBinding)
                    .frame(width: shownInspectorWidth)
            }

            Divider()
            validationBar
        }
        .slideStudioFrameFocus()
        .environment(\.slideStudioEditHistory, history)
    }

    @ViewBuilder
    /// Slide Studio's inspector: what the selected slide holds, or the deck's
    /// look, one at a time, as Keynote's Format and Document panes are.
    ///
    /// With both stacked, the slide's own content sat below the fold behind
    /// the deck's settings, and every group in its own card made a column of
    /// nested boxes. Now each pane is flat: headings and hairlines on the
    /// window's ground, with the controls given the width.
    private func inspector(deck deckBinding: Binding<LampPresentationDeck>) -> some View {
        VStack(spacing: 0) {
            inspectorTabs
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch inspectorPane {
                    case .slide:
                        if let slideBinding = bindingToSelectedSlide {
                            // The layouts as pictures, as a slide tool shows
                            // them: chosen by how the slide will look, not by
                            // a name in a pop-up.
                            StudioInspectorSection("Layout") {
                                VStack(alignment: .leading, spacing: 12) {
                                    StudioLayoutPicker(slide: slideBinding)
                                    StudioVariantControl(slide: slideBinding)
                                    Toggle("Skip while presenting", isOn: slideBinding.isHidden)
                                    .tint(Color.lampAccentMuted)
                                    StudioRevealControls(slide: slideBinding)
                                }
                            }
                            Divider().padding(.vertical, 18)
                            StudioInspectorSection("Background") {
                                StudioSlideBackground(
                                    slide: slideBinding,
                                    theme: deckBinding.wrappedValue.theme
                                )
                            }
                            Divider().padding(.vertical, 18)
                            StudioInspectorSection("Theme") {
                                StudioSlideLook(
                                    slide: slideBinding,
                                    deck: deckBinding.wrappedValue.theme,
                                    typefaceMenu: { AnyView(typefaceMenu($0, unset: $1)) }
                                )
                            }
                            // A kit design, or one whose page is in its
                            // writing's workspace: drawn here where that
                            // workspace is on this Mac, else said why not.
                            if let designer, slideBinding.wrappedValue.design?.page != nil {
                                Divider().padding(.vertical, 18)
                                StudioInspectorSection("Design") {
                                    StudioDesignSettings(
                                        slide: slideBinding.wrappedValue, deck: deckBinding.wrappedValue, designer: designer
                                    )
                                }
                            }
                            if slideBinding.wrappedValue.composition != nil {
                                Divider().padding(.vertical, 18)
                                // Its frames' look; Studio neither adds
                                // nor moves a frame (core records 0058, 0071).
                                StudioInspectorSection("Arrangement") {
                                    SlideStudioArrangement(slide: slideBinding, deckTheme: deckBinding.wrappedValue.theme)
                                }
                            }
                            Divider().padding(.vertical, 18)
                            StudioInspectorSection("Content") {
                                VStack(spacing: 18) {
                                    ForEach(slideBinding.blocks) { $block in
                                        LampSlideBlockEditor(
                                            block: $block,
                                            imageURL: store.assetURL(for: block),
                                            updateCitation: { citation in
                                                updateScriptureCitation(citation, after: block.id)
                                            },
                                            chooseImage: { chooseImage(for: block.id) },
                                            chooseVideo: { chooseMovie(for: block.id, as: .loop) },
                                            chooseClip: { chooseMovie(for: block.id, as: .clip) },
                                            addClipLink: { addClipLink(for: block.id) },
                                            isPreparingVideo: preparingVideos["\(selectedSlide?.id ?? "")/\(block.id)"] != nil,
                                            // What each choice would leave the slide
                                            // drawing, and why it isn't drawn (record 0084).
                                            offers: SlideStudioPictureChoices.offers(for: block.id, on: slideBinding.wrappedValue),
                                            undrawnReason: SlideStudioPictureChoices.reason(for: block.id, on: slideBinding.wrappedValue),
                                            isArranged: slideBinding.wrappedValue.composedPlan != nil,
                                            // Solved by drawing the slide (record 0111).
                                            washes: SlideStudioWash.offered(block, on: slideBinding.wrappedValue),
                                            isDesignsStill: SlideStudioPictureChoices.isDesignsStill(block, on: slideBinding.wrappedValue),
                                            isDesignsFallback: SlideStudioPictureChoices.isDesignsFallback(block, on: slideBinding.wrappedValue),
                                            leastWash: {
                                                // What it was solved for, and the deck as it is
                                                // once solved, found again by IDs: never through
                                                // the row's binding, which may be gone by then
                                                // (Codex, round 3 on item 5).
                                                let slide = slideBinding.wrappedValue
                                                let deck = deckBinding.wrappedValue
                                                let blockID = block.id
                                                let solved = await LampWashSolve.solve(
                                                    slide: slide, deck: deck, assetURL: { store.assetURL(for: $0) }
                                                )
                                                guard let edited = SlideStudioWash.applying(
                                                    solved, toBlock: blockID, onSlide: slide.id, solvedFrom: slide, style: deck,
                                                    in: deckBinding.wrappedValue
                                                ) else { return false }
                                                SlideStudioUndo.write(edited, to: deckBinding, as: .choice, history: history)
                                                return true
                                            },
                                            remove: { removeBlock(block.id) }
                                        )
                                        .slideStudioFramedBlock(block.id, on: slideBinding.wrappedValue, in: deckBinding.wrappedValue)
                                        if block.kind == .chart,
                                           let reason = SlideStudioPictureChoices.reason(for: block.id, on: slideBinding.wrappedValue) {
                                            Text(reason)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        if block.id != slideBinding.blocks.wrappedValue.last?.id {
                                            Divider()
                                        }
                                    }

                                    Menu("Add Content", systemImage: "plus") {
                                        // A chart is offered only where the slide
                                        // it makes draws it and loses nothing
                                        // (records 0084 and 0094).
                                        let chartWithheld = SlideStudioPictureChoices.chartWithheld(
                                            on: slideBinding.wrappedValue, aspectRatio: deckBinding.wrappedValue.aspectRatio,
                                            theme: deckBinding.wrappedValue.theme
                                        )
                                        // And a picture only where it is drawn
                                        // (record 0084).
                                        let pictureWithheld = Self.pictureWithheld(on: slideBinding.wrappedValue)
                                        ForEach(LampPresentationBlockKind.authorableHere) { kind in
                                            let withheld = kind == .chart ? chartWithheld : kind == .image ? pictureWithheld : nil
                                            // Withheld, it says why as its second line.
                                            SlideStudioWithholdableItem(kind.displayName, withheld: withheld) { addBlock(kind) }
                                        }
                                        // A video is a picture that moves, so
                                        // each of these adds a picture block
                                        // and asks for the video at once.
                                        Divider()
                                        Button("Looping Video…", systemImage: "film") { addMovie(.loop) }
                                        Button("Clip with Sound…", systemImage: "play.rectangle") { addMovie(.clip) }
                                        Button("YouTube or Vimeo…", systemImage: "play.tv") { addMovie(nil) }
                                    }
                                    .lampMenu()
                                    .controlSize(.small)
                                    .fixedSize()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    if preparingVideos.keys.contains(where: {
                                        $0.hasPrefix("\(slideBinding.wrappedValue.id)/\(Self.newVideoBlock)-")
                                    }) {
                                        HStack(spacing: 6) {
                                            ProgressView().controlSize(.small)
                                            Text("Preparing video…").font(.callout).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        } else {
                            Text("Choose a slide to edit it.")
                                .foregroundStyle(Color.lampSecondaryText)
                        }
                    case .deck:
                        StudioInspectorSection(nil) {
                            VStack(alignment: .leading, spacing: 12) {
                                StudioInspectorRow("Title") {
                                    // Wraps rather than scrolls: a talk's title is
                                    // often a question, longer than the inspector.
                                    TextField("Title", text: deckBinding.title, axis: .vertical)
                                        .lineLimit(1...3)
                                        .labelsHidden()
                                }
                                StudioInspectorRow("Aspect") {
                                Picker("Aspect", selection: deckBinding.aspectRatio) {
                                    ForEach(LampPresentationAspectRatio.allCases) { ratio in
                                        Text(ratio.displayName).tag(ratio)
                                    }
                                }
                                .labelsHidden()
                                }
                                // A dissolve or a cut, and nothing showier: a
                                // slide that moves draws the eye from what it
                                // says. Absent in the file means a dissolve.
                                StudioInspectorRow("Transition") {
                                    Picker("Transition", selection: Binding(
                                        get: { deckBinding.wrappedValue.transition ?? .dissolve },
                                        set: { deckBinding.transition.wrappedValue = $0 == .dissolve ? nil : $0 }
                                    )) {
                                        ForEach(LampPresentationTransition.allCases) { transition in
                                            Text(transition.displayName).tag(transition)
                                        }
                                    }
                                    .labelsHidden()
                                }
                                // The themes as the deck's own first slide
                                // drawn in each, so the choice is seen rather
                                // than named.
                                StudioStackedField("Theme") {
                                    themeChoices(deck: deckBinding.wrappedValue)
                                }
                                // Headings and body apart, the commonest way a
                                // deck looks designed: a serif title over sans
                                // body text, or the reverse.
                                StudioInspectorRow("Headings") {
                                    typefaceMenu(
                                        deckBinding.theme.headingTypeface,
                                        unset: "Same as Body"
                                    )
                                }
                                StudioInspectorRow("Body") {
                                    typefaceMenu(deckBinding.theme.typeface, unset: "Lamp Rounded")
                                }
                            }
                        }
                        Divider().padding(.vertical, 18)
                        StudioInspectorSection("Type") {
                            StudioTypeControls(tokens: deckBinding.theme.type)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func themeChoices(deck: LampPresentationDeck) -> some View {
        let builtIn = LampPresentationTheme.builtIn
        let isCustom = !builtIn.contains { $0.id == deck.theme.id }
        let themes: [(theme: LampPresentationTheme, name: String)] =
            (isCustom ? [(deck.theme, "This Deck’s")] : [])
            + builtIn.map { ($0, LampPresentationTheme.displayName(of: $0.id) ?? $0.id) }
        let sample = deck.slides.first ?? LampPresentationSlide(layout: .title, blocks: [])
        // Three across: seven side by side were too small to judge by.
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3),
            spacing: 12
        ) {
            ForEach(themes, id: \.theme.id) { entry in
                let isChosen = entry.theme.id == deck.theme.id
                // Drawn as choosing it would leave the deck: its typefaces,
                // and its highlights in this theme's palette.
                let shown = isChosen ? deck.theme : entry.theme.applied(over: deck.theme)
                Button {
                    if !isChosen { applyTheme(entry.theme.id) }
                } label: {
                    VStack(spacing: 5) {
                        LampPresentationSlideCanvas(
                            slide: sample,
                            style: .init(theme: shown, aspectRatio: deck.aspectRatio),
                            compact: true,
                            assetURL: { store.assetURL(for: $0) }
                        )
                        .aspectRatio(deck.aspectRatio.ratio, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(
                                    isChosen ? Color.primary.opacity(0.7) : Color.lampCardStroke,
                                    lineWidth: isChosen ? 2 : 1
                                )
                        }
                        .allowsHitTesting(false)
                        Text(entry.name)
                            .font(.caption.weight(isChosen ? .semibold : .regular))
                            .foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.lampSecondaryText))
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(entry.name) theme")
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }


    private enum InspectorPane: String, CaseIterable, Identifiable {
        case slide = "Slide"
        case deck = "Deck"
        var id: String { rawValue }
    }

    /// The two panes, chosen in the text's own colour: a segmented control
    /// would have filled the chosen one with the accent, one more red mark.
    ///
    /// `LampSegmentedPicker` in all but shape — it is drawn here because
    /// these two span the inspector's width, which that control does not do
    /// (it sizes to its items). Its capsule and its height are matched by
    /// hand, so a toggle does not change shape from one pane to the next.
    private var inspectorTabs: some View {
        HStack(spacing: 4) {
            ForEach(InspectorPane.allCases) { pane in
                let isChosen = inspectorPane == pane
                Button {
                    inspectorPane = pane
                } label: {
                    Text(pane.rawValue)
                        .font(.callout.weight(isChosen ? .semibold : .regular))
                        .foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.lampSecondaryText))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(
                            isChosen ? Color.primary.opacity(0.09) : Color.clear,
                            in: Capsule(style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.04), in: Capsule(style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspector")
    }

    @ViewBuilder
    private var speakerNotesEditor: some View {
        if let slideBinding = bindingToSelectedSlide {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Presenter Notes", systemImage: "person.crop.rectangle.badge.plus")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Toggle("Follow the writing", isOn: followsManuscriptBinding)
                    .tint(Color.lampAccentMuted)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption)
                        .disabled(manuscript == nil)
                        .help(manuscript == nil
                            ? "Link this deck to a writing to derive its notes from it."
                            : "Split the writing across the slides instead of typing notes.")
                }

                if deck?.followsManuscript == true {
                    manuscriptNotes(for: slideBinding)
                } else {
                    TextEditor(text: slideBinding.speakerNotes)
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(.background, in: RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.primary.opacity(0.1))
                        }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    /// In manuscript mode the notes are derived, so the anchor is the only
    /// thing to edit and the passage is shown as it will be spoken.
    ///
    /// The anchor is the phrase the notes begin at, so it is always the first
    /// words of the passage below it. Shown as a field of its own above them it
    /// read as a title for each note — a title that was only the note's own
    /// opening sentence. It is a lookup phrase, so it is labelled as one and
    /// kept small, and the words it matched are tinted where they occur in the
    /// passage: the repetition then reads as a mark on the join rather than a
    /// heading.
    @ViewBuilder
    private func manuscriptNotes(
        for slideBinding: Binding<LampPresentationSlide>
    ) -> some View {
        // Found until the split says otherwise, so the warning never flashes
        // while it is still being worked out; not found when there is no
        // writing to find it in.
        let anchorFound = resolution.map { $0.notesBySlideID[slideBinding.wrappedValue.id] != nil }
            ?? (resolvedInputs.map { $0.manuscript != nil } ?? true)
        let anchor = (slideBinding.wrappedValue.notesAnchor ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAnchor = !anchor.isEmpty
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Begins at")
                    .foregroundStyle(.secondary)
                TextField(
                    "the first words this slide is spoken over",
                    text: Binding(
                        get: { slideBinding.wrappedValue.notesAnchor ?? "" },
                        set: { anchor in
                            let typed = anchor.isEmpty ? nil : anchor
                            // The field writes back what it shows as it takes
                            // focus, which is not a change to split for.
                            guard typed != slideBinding.wrappedValue.notesAnchor else { return }
                            slideBinding.wrappedValue.notesAnchor = typed
                            // Re-split as the phrase is typed, so the passage
                            // below is always what this anchor actually claims.
                            resolveNotesFromManuscript()
                        }
                    )
                )
                .textFieldStyle(.plain)
                .foregroundStyle(hasAnchor && !anchorFound ? Color.orange : .secondary)
                if hasAnchor && !anchorFound {
                    // The last good notes stay on screen beneath this.
                    Label("Not in the writing", systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.orange)
                        .help("This phrase is no longer in the writing. The notes below "
                            + "are the last that resolved.")
                }
            }
            .font(.caption)
            ScrollView {
                notesPassage(
                    slideBinding.wrappedValue.speakerNotes,
                    openingAt: anchorFound ? anchor : ""
                )
                .font(.system(size: 14))
                .lineSpacing(3)
                .textSelection(.enabled)
                // A speaker reads these at a glance, mid-sentence; a line the
                // width of the canvas is too long to find one's place in.
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.primary.opacity(0.1))
            }
        }
    }

    /// The writing this deck is linked to, when there is one.
    private var manuscript: String? {
        guard let writingID = deck?.writingID,
              let devotional = model.devotionals.first(where: { $0.id == writingID })
        else { return nil }
        return devotional.displayMarkdown
    }

    /// What the split depends on: the writing, and each slide's anchor in
    /// order. Not the notes, which the split itself writes.
    private struct ManuscriptNotesInputs: Equatable {
        let manuscript: String?
        let anchors: [String]
    }

    private var manuscriptNotesInputs: ManuscriptNotesInputs {
        manuscriptNotesInputs(for: deck)
    }

    private func manuscriptNotesInputs(for deck: LampPresentationDeck?) -> ManuscriptNotesInputs {
        guard let deck, deck.followsManuscript else {
            return ManuscriptNotesInputs(manuscript: nil, anchors: [])
        }
        return ManuscriptNotesInputs(
            manuscript: manuscript,
            anchors: deck.slides.map { "\($0.id)\u{0}\($0.notesAnchor ?? "")" }
        )
    }

    private var followsManuscriptBinding: Binding<Bool> {
        Binding(
            get: { deck?.followsManuscript == true },
            set: { follows in
                guard var current = deck else { return }
                // Turning this off keeps whatever is on screen as authored
                // notes, so nothing a speaker was relying on disappears.
                current.speakerNotesSource = follows ? .manuscript : .authored
                deck = current
                if follows { resolveNotesFromManuscript() }
            }
        )
    }

    /// Re-splits the writing across the slides.
    private func resolveNotesFromManuscript() {
        guard let current = deck, current.followsManuscript, let manuscript else { return }
        let resolved = LampPresentationManuscriptNotes.resolve(deck: current, manuscript: manuscript)
        resolution = resolved
        resolvedInputs = manuscriptNotesInputs(for: current)
        deck = LampPresentationManuscriptNotes.applying(resolved, to: current)
    }

    private var validationBar: some View {
        HStack(spacing: 8) {
            if let firstIssue = issues.first {
                Image(systemName: firstIssue.severity == .error
                    ? "exclamationmark.triangle.fill" : "exclamationmark.circle")
                    .foregroundStyle(firstIssue.severity == .error ? .red : .orange)
                Text("\(deck.map { SlideStudioIssuePlace.name(of: firstIssue.path, in: $0) } ?? "Deck"): \(firstIssue.message)")
                    .help(firstIssue.path)
                    .lineLimit(1)
                if issues.count > 1 {
                    Text("+\(issues.count - 1) more")
                        .foregroundStyle(.secondary)
                }
            } else if isChecking {
                Image(systemName: "circle.dotted")
                    .foregroundStyle(Color.secondary)
                Text("Checking…")
            } else {
                Image(systemName: hasUnsavedChanges ? "circle.dotted" : "checkmark.circle.fill")
                    .foregroundStyle(hasUnsavedChanges ? Color.secondary : Color.green)
                Text(statusMessage.isEmpty
                    ? (hasUnsavedChanges ? "Waiting to save…" : "Saved")
                    : statusMessage)
            }
            Spacer()
            if let batch = designer?.batch {
                ProgressView().controlSize(.mini)
                Text("Redrawing designs: \(batch.drawn) of \(batch.total)")
                    .foregroundStyle(.secondary)
            } else if redrawFailures > 0 || !designsInOldLook.isEmpty {
                // Each said apart: what the last batch couldn't draw, and
                // what is drawn in an old look now (Codex, round 7).
                if redrawFailures > 0 {
                    Text(redrawFailures == 1
                        ? "1 design couldn’t be drawn again"
                        : "\(redrawFailures) designs couldn’t be drawn again")
                        .foregroundStyle(.orange)
                }
                if !designsInOldLook.isEmpty {
                    Text(designsInOldLook.count == 1
                        ? "1 design is drawn in the old look"
                        : "\(designsInOldLook.count) designs are drawn in the old look")
                        .foregroundStyle(.secondary)
                }
                Button("Redraw Designs") { redrawDesigns() }
                    .buttonStyle(.link)
            }
            // The slide count is under the deck's title at the head of the
            // rail; said here as well it was one more grey caption.
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(.bar)
    }

    private var selectedSlide: LampPresentationSlide? {
        guard let selectedSlideID else { return deck?.slides.first }
        return deck?.slides.first { $0.id == selectedSlideID }
    }

    private var bindingToSelectedSlide: Binding<LampPresentationSlide>? {
        guard let slideID = selectedSlide?.id else { return nil }
        return Binding(
            get: {
                deck?.slides.first { $0.id == slideID }
                    ?? LampPresentationSlide(layout: .blank)
            },
            set: { updated in
                guard let index = deck?.slides.firstIndex(where: { $0.id == slideID }) else { return }
                deck?.slides[index] = updated
            }
        )
    }

    /// A writing whose only presentation is the draft can have a new one.
    private var blankIsOffered: Bool { nothingToOpen == LampSlideStudioOpening.writingHasOnlyADraft }

    /// The draft as a deck of its own, with an ID nothing has had. The draft
    /// goes once that deck is stored. Another window can have opened it since
    /// this one offered it, and then this one looks again.
    private func openAsNew(draftOf id: String) {
        guard let draft = LampSlideStudioDrafts.read(forDeck: id, inApplicationSupport: applicationSupportURL)
        else { return loadInitialDeck() }
        var new = draft
        new.id = LampSlideStudioOpening.freshID()
        applySelection(new)
        (savedDeck, madeFrom, fromDraftOf) = (nil, nil, draft.id)
        saveNow()
    }

    private func loadInitialDeck(pastDraft: Bool = false) {
        saveTask?.cancel()
        do {
            // A new deck is asked for by name: opening the first one there
            // meant File → New Deck handed you a deck you had already
            // written, and Slide Studio saves as you type.
            var newDeck = starterDeck(devotionalID: request.devotionalID)
            if let id = request.newDeckID { newDeck.id = id }
            let opening = try LampSlideStudioOpening.open(
                deck: request.newDeckID ?? request.deckID, orWriting: request.devotionalID, new: newDeck, in: store,
                drafts: applicationSupportURL, pastDraft: pastDraft
            )
            decks = opening.decks
            switch opening.found {
            case .opens(let deck):
                if deck.id == newDeck.id { inbox.deckFilesChanged() }
                applySelection(deck)
            case .makes: throw CocoaError(.fileWriteFileExists)
            case .nothing(let reason): (nothingToOpen, draftOfNothing) = (reason, opening.draft)
            }
            isLoading = false
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func refreshDecksFromDisk() async {
        guard !isLoading else { return }
        // Read and decoded off the main thread: every deck, every second,
        // is long enough there to drop a frame while someone types.
        let store = store
        let knownDecks = decks
        let knownSavedDeck = savedDeck
        let result = await Task.detached(priority: .utility) {
            Result { () throws -> [LampPresentationDeck]? in
                let refreshed = try store.decks()
                return refreshed == knownDecks ? nil : refreshed
            }
        }.value
        // A save or a deck change while it was read makes what was read
        // older than what's here: taking it would put the save back.
        guard !Task.isCancelled, !isLoading, decks == knownDecks, savedDeck == knownSavedDeck else { return }
        do {
            guard let refreshed = try result.get() else { return }
            if let selectedDeckID,
               let diskDeck = refreshed.first(where: { $0.id == selectedDeckID }),
               deck == savedDeck,
               // Against what was saved, which leaves cleared blocks out.
               diskDeck != savedDeck?.withoutEmptyTextBlocks {
                let priorSlideID = selectedSlideID
                deck = diskDeck
                savedDeck = diskDeck
                madeFrom = diskDeck
                selectedSlideID = diskDeck.slides.contains { $0.id == priorSlideID }
                    ? priorSlideID : diskDeck.slides.first?.id
                statusMessage = "Updated from agent workspace"
            }
            decks = refreshed
            // The deck this window was asked for has come, or can be read now.
            if deck == nil, nothingToOpen != nil, let id = request.newDeckID ?? request.deckID,
               let arrived = refreshed.first(where: { $0.id == id }) {
                applySelection(arrived)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func starterDeck(devotionalID: String?) -> LampPresentationDeck {
        guard let devotionalID,
              let devotional = model.devotionals.first(where: { $0.id == devotionalID }) else {
            return .starter()
        }
        return .starter(
            title: devotional.title,
            subtitle: devotional.subtitle ?? devotional.author,
            // `writing`, the format's current name; `devotional` is still
            // read, as every deck made before says it.
            source: .init(kind: .writing, id: devotional.id)
        )
    }

    private func applySelection(_ selected: LampPresentationDeck) {
        (nothingToOpen, draftOfNothing, fromDraftOf) = (nil, nil, nil)
        // A different deck is a different history. Undoing across that
        // boundary would put one deck's slides into another.
        if selected.id != deck?.id {
            history.forget()
            canUndoEdit = false
            canRedoEdit = false
        }
        // An unfinished version of this deck outranks the stored one: it is
        // what the writer last had on screen, and the only reason it is not in
        // the library is that it does not validate yet. `savedDeck` stays the
        // stored deck, so the draft still counts as unsaved work.
        let draft = LampSlideStudioDrafts.kept(
            forDeck: selected.id, inApplicationSupport: applicationSupportURL
        )
        deck = draft?.deck ?? selected
        savedDeck = selected
        // The file can have changed since the draft was made from it.
        madeFrom = draft.map(\.madeFrom) ?? selected
        saidNotSaved = false
        selectedDeckID = selected.id
        selectedSlideID = (draft?.deck ?? selected).slides.first?.id
        statusMessage = LampSlideStudioSaving.status(openingWith: draft?.deck)
    }

    /// Where this machine's own unfinished work is kept. Not the library: the
    /// library syncs, and a broken deck is not something to send to a phone.
    private var applicationSupportURL: URL {
        model.agentApplicationSupportURL ?? FileManager.default.temporaryDirectory
    }

    private func undoEdit() {
        guard let current = deck, let previous = history.undo(from: current, forgetting: designer) else { return }
        isRestoring = true
        deck = previous
        selectedSlideID = previous.slides.first { $0.id == selectedSlideID }?.id
            ?? previous.slides.first?.id
    }

    private func redoEdit() {
        guard let current = deck, let next = history.redo(from: current, forgetting: designer) else { return }
        isRestoring = true
        deck = next
        selectedSlideID = next.slides.first { $0.id == selectedSlideID }?.id
            ?? next.slides.first?.id
    }

    private func selectDeck(_ deckID: String?) {
        guard let deckID, deckID != deck?.id,
              let selected = decks.first(where: { $0.id == deckID }) else { return }
        saveNow()
        applySelection(selected)
    }

    private func scheduleAutosave(_ updatedDeck: LampPresentationDeck?) {
        saveTask?.cancel()
        guard let updatedDeck, updatedDeck != savedDeck else { return }
        statusMessage = "Waiting to save…"
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, deck == updatedDeck else { return }
            saveNow(byItself: true)
        }
    }

    /// Writes the deck as it stands, whether or not it validates.
    ///
    /// Validity used to gate this, and that lost people's work. Every error the
    /// validator raises is a state you pass through while editing — a title
    /// cleared to retype it, a half-typed hex colour, every slide deleted to
    /// start again — so a deck sitting invalid for a few seconds is ordinary.
    /// Closing the window or changing deck in those seconds threw away
    /// everything since the deck last validated, and said so only in a status
    /// message.
    ///
    /// Validity governs publishing instead, which is where it was always
    /// enforced anyway: `presentDeck` refuses an invalid deck, and the agent's
    /// preview and the workspace import each validate what they read. An editor
    /// that will not remember what you typed is a worse failure than a deck
    /// that is briefly unpresentable.
    @discardableResult
    private func saveNow(byItself: Bool = false, closing: Bool = false) -> SlideStudioSave {
        saveTask?.cancel()
        guard let deck else { return .noDeck }
        guard deck != savedDeck else { return .stored }
        // A window that is closing can show nothing: the library's says it.
        func tell(_ message: String) {
            if closing { model.errorMessage = message } else { errorMessage = message }
        }
        do {
            let stored: LampPresentationDeck
            switch try LampSlideStudioSaving.save(
                deck, madeFrom: &madeFrom, fromDraftOf: fromDraftOf, in: store, inApplicationSupport: applicationSupportURL
            ) {
            case .unfinished:
                // Held rather than stored, so closing the window does not
                // throw the work away.
                statusMessage = LampSlideStudioSaving.unfinishedStatus
                return .heldAsDraft
            case .notSavedOver(let message):
                // Once, not at every autosave while it lasts.
                if !byItself || !saidNotSaved { tell(message) }
                saidNotSaved = true
                statusMessage = LampSlideStudioSaving.notSavedStatus
                return .heldAsDraft
            case .stored(let saved, let notice):
                stored = saved
                if let notice { tell(notice) }
            }
            saidNotSaved = false
            fromDraftOf = nil
            inbox.deckFilesChanged()
            // The editor's own copy, empty blocks and all; but the list holds
            // what is on disk, so a refresh does not take the save for a
            // change from elsewhere.
            savedDeck = deck
            if let index = decks.firstIndex(where: { $0.id == deck.id }) {
                decks[index] = stored
            } else {
                decks.append(stored)
            }
            decks.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            statusMessage = "Saved"
            return .stored
        } catch {
            tell(error.localizedDescription)
            return .failed
        }
    }

    private func deleteSelectedDeck() {
        guard let deck else { return }
        saveTask?.cancel()
        do {
            guard try store.deleteEverywhere(id: deck.id) else {
                errorMessage = "“\(deck.title)” wasn’t deleted, because it was changed at the same moment. "
                    + "Look at it again before you delete it."
                return
            }
            inbox.deckFilesChanged()
            decks.removeAll { $0.id == deck.id }
            // Its history first: the prune keeps what an open history could
            // bring back, and nothing will bring this deck back.
            history.forget()
            // Images the removed deck owned, unless another deck shares them.
            LampPresentationDeckSync.pruneAssetsAfterRemovingDecks(in: model.library.rootURL)
            // The window closes rather than opening some other deck in its
            // place, which read as a deck chosen at random. The deck is let
            // go first: the window saves what it holds as it closes, and
            // would write the deleted deck straight back.
            LampSlideStudioDrafts.discard(forDeck: fromDraftOf ?? deck.id, inApplicationSupport: applicationSupportURL)
            self.deck = nil
            savedDeck = nil
            madeFrom = nil
            // Its own window, closed directly: the dismiss action left a
            // studio window open on "No Deck".
            hostWindow.window?.close()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func addSlide() {
        guard deck != nil else { return }
        let slide = LampPresentationSlide(
            layout: .titleAndBody,
            blocks: [
                .init(kind: .title, text: "New Slide"),
                .init(kind: .body, text: "Add your thought here."),
            ]
        )
        deck?.slides.append(slide)
        selectedSlideID = slide.id
    }

    private func duplicateSlide(_ slideID: String) {
        guard let index = deck?.slides.firstIndex(where: { $0.id == slideID }),
              var copy = deck?.slides[index] else { return }
        copy.id = UUID().uuidString.lowercased()
        copy.blocks = copy.blocks.map { block in
            var updated = block
            updated.id = UUID().uuidString.lowercased()
            return updated
        }
        deck?.slides.insert(copy, at: index + 1)
        selectedSlideID = copy.id
    }

    private func deleteSlide(_ slideID: String) {
        guard let index = deck?.slides.firstIndex(where: { $0.id == slideID }),
              (deck?.slides.count ?? 0) > 1 else { return }
        deck?.slides.remove(at: index)
        let nextIndex = min(index, (deck?.slides.count ?? 1) - 1)
        selectedSlideID = deck?.slides[nextIndex].id
    }

    private func toggleHidden(_ slideID: String) {
        guard let index = deck?.slides.firstIndex(where: { $0.id == slideID }) else { return }
        deck?.slides[index].isHidden.toggle()
    }

    /// The notes, with the phrase they were found by tinted where it opens
    /// them. Nothing is tinted when the anchor no longer matches, because then
    /// the passage below is the last one that resolved and does not begin with
    /// what the field now says.
    private func notesPassage(_ notes: String, openingAt opening: String) -> Text {
        guard !notes.isEmpty else {
            return Text("This slide is silent. Give it an opening phrase to speak over it.")
                .foregroundColor(.secondary)
        }
        guard !opening.isEmpty, notes.hasPrefix(opening) else { return Text(notes) }
        // Marked as the join it is, in the text's own colour: drawn in the
        // accent, a sentence of red on the dark notes was hard to read and
        // was one more red mark in a window that had too many.
        return Text(opening)
            .fontWeight(.semibold)
            .underline(true, color: Color.accentColor.opacity(0.55))
            + Text(notes.dropFirst(opening.count))
    }

    /// Steps the selection through the deck. Arrow keys reach every slide the
    /// navigator shows, hidden ones included: they are still in the deck, and
    /// skipping them would make the list disagree with the keyboard.
    private func selectSlide(by offset: Int) {
        guard let slides = deck?.slides else { return }
        guard let next = LampSlideSelection.stepping(
            from: selectedSlideID,
            by: offset,
            through: slides.map(\.id)
        ) else { return }
        selectedSlideID = next
    }

    private func canMoveSlide(by offset: Int) -> Bool {
        guard let selectedSlideID,
              let index = deck?.slides.firstIndex(where: { $0.id == selectedSlideID }) else {
            return false
        }
        let destination = index + offset
        return destination >= 0 && destination < (deck?.slides.count ?? 0)
    }

    private func moveSlide(by offset: Int) {
        guard let selectedSlideID,
              let index = deck?.slides.firstIndex(where: { $0.id == selectedSlideID }) else { return }
        let destination = index + offset
        guard destination >= 0, destination < (deck?.slides.count ?? 0),
              let slide = deck?.slides.remove(at: index) else { return }
        deck?.slides.insert(slide, at: destination)
    }

    /// Copies a chosen image into the library and points the block at it.
    ///
    /// The file is copied rather than referenced: a deck travels to other Macs
    /// and to iPhone and iPad, where a path into this machine's home folder
    /// would mean nothing. The stored name is generated so two images called
    /// `photo.jpg` cannot collide in the one flat assets directory.
    private func chooseImage(for blockID: String) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose an image to copy into this deck."
        guard panel.runModal() == .OK, let source = panel.url else { return }

        guard let slideID = selectedSlide?.id,
              let slideIndex = deck?.slides.firstIndex(where: { $0.id == slideID }),
              let blockIndex = deck?.slides[slideIndex].blocks.firstIndex(where: { $0.id == blockID })
        else { return }

        // A photo not already HEIC is offered as HEIC, and one larger than any
        // slide shows at slide size: the same picture on screen, in a
        // fraction of the space on every device the deck syncs to.
        let smaller = Self.smallerPicture(of: source)
        if let smaller {
            let formatter = ByteCountFormatter()
            let alert = NSAlert()
            let oversized = max(smaller.width, smaller.height) > Self.largestPicturePixels
            alert.messageText = "Save this picture as HEIC?"
            alert.informativeText = "It is \(formatter.string(fromByteCount: smaller.bytes))"
                + (oversized
                    ? ", \(smaller.width) × \(smaller.height) pixels, and a slide shows at most "
                        + "\(Self.largestPicturePixels) across. "
                    : ". ")
                + "Lamp can save a HEIC copy that looks the same on screen in "
                + "\(formatter.string(fromByteCount: Int64(smaller.data.count))). Your original is left as it is."
            alert.addButton(withTitle: "Save Smaller Copy")
            alert.addButton(withTitle: "Use As It Is")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: break
            case .alertSecondButtonReturn: return copyPicture(source, data: nil, into: slideIndex, blockIndex, slideID: slideID, blockID: blockID)
            default: return
            }
            return copyPicture(source, data: smaller.data, into: slideIndex, blockIndex, slideID: slideID, blockID: blockID)
        }
        copyPicture(source, data: nil, into: slideIndex, blockIndex, slideID: slideID, blockID: blockID)
    }

    /// The most pixels across a picture needs: a 4K display's width.
    static let largestPicturePixels = 3_840

    /// HEIC's quality for a copy no one can tell apart: measured on a 4K
    /// picture of soft gradients, small type and grain, 0.9 kept it 41.7 dB
    /// from its source (above the usual 40 dB mark) and 0.8 only 39.2.
    static let pictureQuality = 0.9

    /// A HEIC copy of the picture at `source`, no larger than a slide shows,
    /// where the photo is not HEIC already or is larger than that, and the
    /// copy comes out smaller.
    private static func smallerPicture(of source: URL) -> (data: Data, width: Int, height: Int, bytes: Int64)? {
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let bytes = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let isHEIC = ["heic", "heif"].contains(source.pathExtension.lowercased())
        guard max(width, height) > largestPicturePixels || !isHEIC else { return nil }
        guard let scaled = CGImageSourceCreateThumbnailAtIndex(image, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), largestPicturePixels),
        ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.heic" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: Self.pictureQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination), Int64(data.length) < bytes else { return nil }
        return (data as Data, width, height, bytes)
    }

    /// Writes the picture, as chosen or as `data` (a HEIC copy), into the
    /// library and points the block at it.
    private func copyPicture(
        _ source: URL,
        data: Data?,
        into slideIndex: Int,
        _ blockIndex: Int,
        slideID: String,
        blockID: String
    ) {
        let extensionName = data != nil ? "heic" : source.pathExtension.isEmpty ? "img" : source.pathExtension.lowercased()
        let name = SlideStudioAssetName.copy(of: source, extension: extensionName, fallback: "picture")
        let destination = store.assetsDirectoryURL.appendingPathComponent(name)
        // Held from a prune until the edit naming it is on screen (core 0137).
        history.holdUntilOnScreen([name])
        do {
            try FileManager.default.createDirectory(
                at: store.assetsDirectoryURL,
                withIntermediateDirectories: true
            )
            try (data ?? Data(contentsOf: source)).write(to: destination, options: .atomic)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        // A picture chosen now outranks a video still being prepared.
        preparingVideos["\(slideID)/\(blockID)"] = nil
        deck?.slides[slideIndex].blocks[blockIndex].assetPath =
            "\(LampPresentationDeckStore.assetsDirectoryName)/\(name)"
        if deck?.slides[slideIndex].blocks[blockIndex].altText?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            deck?.slides[slideIndex].blocks[blockIndex].altText =
                source.deletingPathExtension().lastPathComponent
        }
    }

    /// What a chosen video is for: a picture's silent loop, or a clip the
    /// talk stops to watch, with its sound.
    enum MoviePurpose {
        case loop
        case clip

        var largestFileBytes: Int64 {
            self == .loop ? LampPresentationVideo.largestFileBytes : LampPresentationClip.largestFileBytes
        }
    }

    /// Copies a video into the library, as a picture's looping video or as
    /// its clip, and makes its first frame the picture: the still shown
    /// everywhere it is not playing, and what the words over it are
    /// coloured for.
    ///
    /// Kept to the purpose's largest size, since every file a deck names
    /// travels with it to each device it syncs to; and offered as HEVC when
    /// it is not, which is about half the size for the same picture.
    @discardableResult
    private func chooseMovie(for blockID: String?, as purpose: MoviePurpose) -> Bool {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = LampPresentationVideo.extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = purpose == .loop
            ? "Choose a short video to play, silent and looping, while this slide is presented."
            : "Choose a clip to play, with its sound, when the slide reaches it."
        guard panel.runModal() == .OK, let source = panel.url else { return false }
        // Block ids are unique within a slide, not across the deck, so the
        // block is found again in the slide it was chosen on.
        guard let slideID = selectedSlide?.id, let deckID = deck?.id else { return false }
        guard LampPresentationVideo.isPlayable(source.lastPathComponent) else {
            errorMessage = "Lamp plays .mp4, .mov and .m4v video."
            return false
        }
        let formatter = ByteCountFormatter()
        let limit = formatter.string(fromByteCount: purpose.largestFileBytes)
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let what = purpose == .loop ? "videos" : "clips"
        let reencodes: Bool
        if size > purpose.largestFileBytes {
            // Too large to copy as it is: offered in HEVC at a quality no one
            // can tell from the original, which usually brings it to a
            // fraction of its size.
            let alert = NSAlert()
            alert.messageText = "Make this video smaller?"
            alert.informativeText = "It is \(formatter.string(fromByteCount: size)). A deck's \(what) travel with it to "
                + "every device it syncs to, so Lamp keeps each to \(limit). Lamp can save a copy in HEVC that looks "
                + "the same\(purpose == .loop ? ", without sound" : ""); your original is left as it is."
            alert.addButton(withTitle: "Make Smaller")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            reencodes = true
        } else if !Self.isHEVC(source) {
            let alert = NSAlert()
            alert.messageText = "Save this video as HEVC?"
            alert.informativeText = "HEVC keeps a picture no one can tell from this one in about half the space, so the "
                + "deck syncs faster and takes less room on every device. Lamp saves a copy, up to 4K; your original "
                + "is left as it is."
            alert.addButton(withTitle: "Save as HEVC")
            alert.addButton(withTitle: "Use As It Is")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: reencodes = true
            case .alertSecondButtonReturn: reencodes = false
            default: return false
            }
        } else {
            reencodes = false
        }

        let assets = store.assetsDirectoryURL
        let videoName = SlideStudioAssetName.copy(
            of: source, extension: reencodes ? "mp4" : source.pathExtension, fallback: "video"
        )
        let stillName = (videoName as NSString).deletingPathExtension + ".jpg"
        let preparing = "\(slideID)/\(blockID ?? "\(Self.newVideoBlock)-\(UUID().uuidString)")"
        let token = UUID()
        preparingVideos[preparing] = token
        Task { @MainActor in
            defer { if preparingVideos[preparing] == token { preparingVideos[preparing] = nil } }
            var tones: LampPresentationVideoRange?
            // Made and measured apart from the assets, and moved in only once
            // a block will name them: a prune meanwhile would take them away.
            let staging: URL
            do { staging = try SlideStudioVideoImport.stagingDirectory(for: assets) } catch {
                errorMessage = "Lamp could not use that video: \(error.localizedDescription)"
                return
            }
            defer { try? FileManager.default.removeItem(at: staging) }
            let video = staging.appendingPathComponent(videoName)
            let stillFile = staging.appendingPathComponent(stillName)
            do {
                let still = try await Self.firstFrameJPEG(of: source)
                if reencodes {
                    var made = try await LampVisuallyLosslessVideo.encode(
                        source, to: video, keepingSound: purpose == .clip
                    )
                    // Too large at up to 4K: offered at 1080p, which still
                    // looks the same at the size most rooms see it.
                    if made.bytes > purpose.largestFileBytes,
                       let at1080p = LampVisuallyLosslessVideo.longestSideAt1080p(width: made.width, height: made.height) {
                        let alert = NSAlert()
                        alert.messageText = "Save it at 1080p?"
                        alert.informativeText = "At full size this video is \(formatter.string(fromByteCount: made.bytes)), "
                            + "over Lamp's \(limit) for a deck's \(what). At 1080p it keeps every detail a projector "
                            + "or a 1080p screen shows, in less space."
                        alert.addButton(withTitle: "Save at 1080p")
                        alert.addButton(withTitle: "Cancel")
                        guard alert.runModal() == .alertFirstButtonReturn else { return }
                        made = try await LampVisuallyLosslessVideo.encode(
                            source, to: video, keepingSound: purpose == .clip, largestSide: at1080p
                        )
                    }
                    guard made.bytes <= purpose.largestFileBytes else {
                        errorMessage = "Even in HEVC, this video is \(formatter.string(fromByteCount: made.bytes)), over "
                            + "Lamp's \(limit) for a deck's \(what). Choose a shorter one"
                            + (purpose == .clip ? ", or stream it from YouTube or Vimeo." : ".")
                        return
                    }
                } else {
                    try FileManager.default.copyItem(at: source, to: video)
                }
                try still.write(to: stillFile, options: .atomic)
                // The greys it shows, read from the file the deck will hold
                // (record 0072).
                tones = try? await LampVideoPreparation.videoRange(of: video)
            } catch {
                errorMessage = "Lamp could not use that video: \(error.localizedDescription)"
                return
            }
            // Dropped, and its files with it, when the author has since
            // chosen another video for the block, opened another deck, or
            // removed the slide or block: nothing would name the files, and
            // a video is too large to leave for a later prune.
            guard preparingVideos[preparing] == token,
                  deck?.id == deckID,
                  let slideIndex = deck?.slides.firstIndex(where: { $0.id == slideID }),
                  var block = Self.target(blockID, in: deck?.slides[slideIndex]),
                  let slide = deck?.slides[slideIndex]
            else { return }
            let directory = LampPresentationDeckStore.assetsDirectoryName
            block.assetPath = "\(directory)/\(stillName)"
            // A picture plays a loop or a clip, never both: with both, the
            // clip plays and the loop is never seen.
            switch purpose {
            case .loop:
                block.video = "\(directory)/\(videoName)"
                block.clip = nil
            case .clip:
                block.clip = LampPresentationClip(source: "\(directory)/\(videoName)")
                block.video = nil
            }
            block.videoRange = tones
            if block.altText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                block.altText = source.deletingPathExtension().lastPathComponent
            }
            // Judged on the slide as it is now, which may have changed while
            // the video was prepared: dropped, with why, where the slide
            // would lose a picture it draws (record 0084).
            if case .dropped(let reason) = SlideStudioPictureChoices.attaching(block, to: slide) {
                errorMessage = "Lamp didn't add that video. " + reason
                return
            }
            // Both moved in and there, or neither, before the block names
            // them, held from a prune until it does (core 0137).
            history.holdUntilOnScreen([videoName, stillName])
            do { _ = try SlideStudioVideoImport.publish([video, stillFile], into: assets) } catch {
                errorMessage = "Lamp could not use that video: \(error.localizedDescription)"
                return
            }
            place(block, in: slideIndex)
        }
        return true
    }

    /// Asks for a YouTube or Vimeo address and makes it the picture's clip,
    /// with the site's own picture of the video as its still.
    @discardableResult
    private func addClipLink(for blockID: String?) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Play a video from YouTube or Vimeo"
        alert.informativeText = "Paste the video's address. It plays in the site's own player while you present, "
            + "which needs an internet connection; without one the slide shows its still."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.placeholderString = "https://www.youtube.com/watch?v=…"
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        let address = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = LampPresentationClip.origin(of: address)
        switch origin {
        case .youtube, .vimeo: break
        case .file, .unplayable:
            errorMessage = "That is not a YouTube or Vimeo video's address."
            return false
        }
        guard let slideID = selectedSlide?.id, let deckID = deck?.id else { return false }
        let assets = store.assetsDirectoryURL
        let stillName = "\(UUID().uuidString.lowercased()).jpg"
        let preparing = "\(slideID)/\(blockID ?? "\(Self.newVideoBlock)-\(UUID().uuidString)")"
        let token = UUID()
        preparingVideos[preparing] = token
        Task { @MainActor in
            defer { if preparingVideos[preparing] == token { preparingVideos[preparing] = nil } }
            let stillFile = assets.appendingPathComponent(stillName)
            // The site's own picture, or where it cannot be had, a plain one
            // of Lamp's: a picture needs a still, or its deck will not open.
            async let title = Self.title(of: origin)
            var still = await Self.thumbnail(of: origin) ?? Self.plainStill()
            let videoTitle = await title
            if let data = still {
                // Held from a prune until the edit naming it is on screen.
                history.holdUntilOnScreen([stillName])
                do {
                    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
                    try data.write(to: stillFile, options: .atomic)
                } catch {
                    // Not written, so not named: the block keeps what it had.
                    still = nil
                }
            }
            guard preparingVideos[preparing] == token,
                  deck?.id == deckID,
                  let slideIndex = deck?.slides.firstIndex(where: { $0.id == slideID }),
                  var block = Self.target(blockID, in: deck?.slides[slideIndex]),
                  let slide = deck?.slides[slideIndex]
            else {
                try? FileManager.default.removeItem(at: stillFile)
                return
            }
            if still != nil {
                block.assetPath = "\(LampPresentationDeckStore.assetsDirectoryName)/\(stillName)"
            }
            // A picture with no still is a deck that will not open.
            guard block.assetPath != nil else {
                errorMessage = "Lamp could not make a still for that video."
                return
            }
            block.clip = LampPresentationClip(source: address)
            block.video = nil
            // A streamed clip can't be measured: it may show anything.
            block.videoRange = nil
            // Described by its title, as a file is by its name.
            if block.altText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                block.altText = videoTitle ?? LampSlideBlockEditor.clipSummary(block.clip!)
            }
            // As a file's import is judged (record 0084).
            if case .dropped(let reason) = SlideStudioPictureChoices.attaching(block, to: slide) {
                try? FileManager.default.removeItem(at: stillFile)
                errorMessage = "Lamp didn't add that video. " + reason
                return
            }
            place(block, in: slideIndex)
        }
        return true
    }

    /// A streamed video's title, from its site's oEmbed answer.
    private static func title(of origin: LampPresentationClip.Origin) async -> String? {
        let page: String
        let endpoint: String
        switch origin {
        case .youtube(let id):
            page = "https://www.youtube.com/watch?v=\(id)"
            endpoint = "https://www.youtube.com/oembed?format=json&url="
        case .vimeo(let id, let hash):
            page = "https://vimeo.com/\(id)" + (hash.map { "/\($0)" } ?? "")
            endpoint = "https://vimeo.com/api/oembed.json?url="
        case .file, .unplayable:
            return nil
        }
        guard let encoded = page.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: endpoint + encoded),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty
        else { return nil }
        return title
    }

    /// The site's own picture of a streamed video, as JPEG: YouTube's at its
    /// largest, else its standard size; Vimeo's from its oEmbed answer.
    private static func thumbnail(of origin: LampPresentationClip.Origin) async -> Data? {
        func fetch(_ address: String) async -> Data? {
            guard let url = URL(string: address),
                  let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200
            else { return nil }
            return data
        }
        switch origin {
        case .youtube(let id):
            if let data = await fetch("https://i.ytimg.com/vi/\(id)/maxresdefault.jpg") { return data }
            return await fetch("https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
        case .vimeo(let id, let hash):
            let page = "https://vimeo.com/\(id)" + (hash.map { "/\($0)" } ?? "")
            guard let encoded = page.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                  let json = await fetch("https://vimeo.com/api/oembed.json?url=\(encoded)&width=1920"),
                  let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
                  let address = object["thumbnail_url"] as? String
            else { return nil }
            return await fetch(address)
        case .file, .unplayable:
            return nil
        }
    }

    /// A dark 16:9 still with a play mark, for a streamed clip whose site
    /// gave no picture of its own.
    private static func plainStill() -> Data? {
        let width = 1_280, height = 720
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 0.07, green: 0.09, blue: 0.15, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        let middle = CGPoint(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        context.move(to: CGPoint(x: middle.x - 40, y: middle.y - 50))
        context.addLine(to: CGPoint(x: middle.x - 40, y: middle.y + 50))
        context.addLine(to: CGPoint(x: middle.x + 50, y: middle.y))
        context.closePath()
        context.fillPath()
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.9])
    }

    /// Whether `url`'s pictures are already HEVC.
    private static func isHEVC(_ url: URL) -> Bool {
        guard let track = AVURLAsset(url: url).tracks(withMediaType: .video).first,
              let format = track.formatDescriptions.first
        else { return false }
        // swiftlint:disable:next force_cast
        return CMFormatDescriptionGetMediaSubType(format as! CMFormatDescription) == kCMVideoCodecType_HEVC
    }

    /// The video's first frame, upright, as a JPEG.
    private static func firstFrameJPEG(of url: URL) async throws -> Data {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, _) = try await generator.image(at: .zero)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    private func addBlock(_ kind: LampPresentationBlockKind) {
        guard let slideID = selectedSlide?.id,
              let index = deck?.slides.firstIndex(where: { $0.id == slideID }) else { return }
        let block: LampPresentationBlock
        if kind == .image {
            // The picture is asked for at once, as a video is, and the block
            // is taken away again if none is chosen: a picture of no file is
            // a deck that will not save. Behind the slide where its layout
            // frames none beside the words.
            var picture = LampPresentationBlock(kind: .image)
            if let slide = deck?.slides[index] {
                picture.placement = Self.placement(for: picture, on: slide)
            }
            // Where the slide already draws a still picture in that place, the
            // new one takes it: a second picture there would never be drawn.
            if let slide = deck?.slides[index], let taken = Self.stillTaking(picture, on: slide),
               let takenIndex = slide.blocks.firstIndex(where: { $0.id == taken }) {
                // The old picture's description goes with it, or VoiceOver
                // would read it of the new one; it comes back if none is
                // chosen.
                let before = slide.blocks[takenIndex]
                deck?.slides[index].blocks[takenIndex].altText = nil
                chooseImage(for: taken)
                if let slideIndex = deck?.slides.firstIndex(where: { $0.id == slideID }),
                   let after = deck?.slides[slideIndex].blocks.firstIndex(where: { $0.id == taken }),
                   let slide = deck?.slides[slideIndex] {
                    if slide.blocks[after].assetPath == before.assetPath {
                        deck?.slides[slideIndex].blocks[after].altText = before.altText
                    } else {
                        Self.askToCheckCredit(of: taken, on: slide)
                    }
                }
                return
            }
            deck?.slides[index].blocks.append(picture)
            chooseImage(for: picture.id)
            if let slideIndex = deck?.slides.firstIndex(where: { $0.id == slideID }),
               deck?.slides[slideIndex].blocks.first(where: { $0.id == picture.id })?.assetPath == nil {
                deck?.slides[slideIndex].blocks.removeAll { $0.id == picture.id }
            }
            return
        } else if kind == .chart {
            // With a translation already chosen, so the block is one field
            // short of valid rather than two. The key has no sensible default
            // — it is the whole question the chart asks. Placed where the
            // slide draws it, in a frame of its own on an arranged slide
            // (record 0094).
            let chart = LampPresentationBlock(
                kind: .chart,
                text: "",
                chart: LampPresentationChart(
                    source: .init(
                        strongs: "",
                        translationID: model.selectedTranslationID
                            ?? model.translations.first?.id
                            ?? ""
                    ),
                    by: .book
                )
            )
            guard let current = deck, let added = SlideStudioPictureChoices.addingChart(
                chart, to: current.slides[index], aspectRatio: current.aspectRatio, theme: current.theme
            ) else { return }
            deck?.slides[index] = added
            return
        } else {
            block = .init(kind: kind, text: kind == .title ? "New Title" : "New content")
        }
        deck?.slides[index].blocks.append(block)
    }

    /// Asks for a video and, once it is ready, adds a picture block that
    /// plays it: a looping video or a clip from a file, or (nil) a YouTube or
    /// Vimeo address. Nothing is added until then, so a cancelled or failed
    /// video leaves nothing behind, and the new block is one edit to undo.
    private func addMovie(_ purpose: MoviePurpose?) {
        if let purpose { chooseMovie(for: nil, as: purpose) } else { addClipLink(for: nil) }
    }

    /// Whether a new picture goes behind `slide` rather than beside its
    /// words: where it draws none beside them, as an arranged slide never
    /// does. Asked of core, which says what a slide draws in one place
    /// (record 0058).
    static func placesBehind(_ picture: LampPresentationBlock, on slide: LampPresentationSlide) -> Bool {
        SlideStudioPictureChoices.placesBehind(picture, on: slide)
    }

    /// Where a new still picture goes on `slide`: behind it where it draws
    /// none beside the words, and where the place beside them is taken but
    /// none is behind, so the new one is drawn and the one there kept; else
    /// beside, where it takes the still there. A chart there can't be taken
    /// (`stillTaking`), so the new picture goes behind, drawn there or
    /// taking the still behind (Codex, round 3 on 0094). A movie is placed
    /// by what the slide would play instead (`placing(_:on:locate:exists:)`).
    static func placement(
        for picture: LampPresentationBlock, on slide: LampPresentationSlide
    ) -> LampPresentationImagePlacement? {
        if placesBehind(picture, on: slide) { return .background }
        var beside = picture
        beside.placement = nil
        let takesBeside = slide.pictureBeside.map { $0.kind == .image && $0.video == nil && $0.clip == nil } ?? false
        // An image slide's picture is the slide, not a picture beside its
        // words: a new one takes its place there, a still's.
        if slide.layout == .image, takesBeside || slide.wouldDraw(beside) { return nil }
        if slide.wouldDraw(beside) { return nil }
        return takesBeside && slide.pictureBehind != nil ? nil : .background
    }

    /// Why Add Content's Picture is withheld on `slide`, where it is: where
    /// a new still would be neither drawn where `placement` puts it nor take
    /// a still's place there, as where a chart a frame holds fills the place
    /// beside the words and the picture behind plays a video. A picture is
    /// offered only where it is drawn (record 0084); the reason is what is
    /// said of a picture the slide doesn't draw.
    static func pictureWithheld(on slide: LampPresentationSlide) -> String? {
        var picture = LampPresentationBlock(kind: .image)
        picture.placement = placement(for: picture, on: slide)
        if slide.wouldDraw(picture) || stillTaking(picture, on: slide) != nil { return nil }
        var probe = slide
        probe.blocks.append(picture)
        return SlideStudioPictureChoices.reason(for: picture.id, on: probe) ?? "This slide can't show another picture."
    }

    /// A new picture put on a slide: the slide it makes, the picture's id
    /// there, and the picture whose place it took, if it took one.
    struct Placing: Equatable {
        var slide: LampPresentationSlide
        var pictureID: String
        var replaced: String?
    }

    /// Where a new movie goes on `slide`, judged by the slide each way would
    /// make rather than by the pictures there (record 0069): behind the
    /// slide, beside its words, then in place of the picture beside them or
    /// behind, the first whose slide draws the new picture, plays its movie
    /// and stops no movie that was playing but the one it replaces. What
    /// plays is core's `playback`, which the canvas plays by. On an image
    /// slide laid out, whose picture is the slide, behind is tried last.
    /// Where nothing passes, the first way that draws it, else beside.
    static func placing(
        _ picture: LampPresentationBlock,
        on slide: LampPresentationSlide,
        locate: (LampPresentationBlock) -> URL?,
        exists: (URL) -> Bool
    ) -> Placing {
        func added(_ placement: LampPresentationImagePlacement?) -> Placing {
            var placed = picture
            placed.placement = placement
            // A caption drawn in a frame it only inherits would become the
            // new picture's credit, at the slide's foot, once a picture lies
            // behind: pinned to its frame first, it stays words there.
            var result = placement == .background ? Self.pinningFramedCaptions(on: slide) : slide
            result.blocks.append(placed)
            return Placing(slide: result, pictureID: placed.id, replaced: nil)
        }
        func replacing(_ shown: LampPresentationBlock?) -> Placing? {
            guard let shown, shown.kind == .image,
                  let index = slide.blocks.firstIndex(where: { $0.id == shown.id }) else { return nil }
            // The movie becomes that picture's, which keeps how it is
            // cropped, tinted and moved; new media, so its own description.
            var existing = slide.blocks[index]
            existing.assetPath = picture.assetPath
            existing.video = picture.video
            existing.clip = picture.clip
            existing.videoRange = picture.videoRange
            existing.altText = picture.altText
            var result = slide
            result.blocks[index] = existing
            return Placing(slide: result, pictureID: existing.id, replaced: existing.id)
        }
        // An image slide's picture is the slide, so a movie goes behind it
        // only where nothing else will do: where a chart is the slide, or
        // where it is arranged and draws pictures only behind its frames
        // (record 0058). There, adding behind and replacing the picture
        // behind never both draw the movie, so trying behind last chooses as
        // trying it first would.
        let besideIsTheSlide = slide.layout == .image
        var ways = besideIsTheSlide ? [] : [added(.background)]
        ways.append(added(nil))
        ways += [replacing(slide.pictureBeside), replacing(slide.pictureBehind)].compactMap { $0 }
        if besideIsTheSlide { ways.append(added(.background)) }

        let before = slide.playback(locate: locate, exists: exists)
        func draws(_ way: Placing) -> Bool {
            way.slide.blocks.first { $0.id == way.pictureID }.map { way.slide.draws($0) } ?? false
        }
        func works(_ way: Placing) -> Bool {
            guard draws(way) else { return false }
            // It loses nothing the slide draws but the picture it replaces
            // (record 0084).
            guard SlideStudioPictureChoices.lost(from: slide, to: way.slide).allSatisfy({ $0.block.id == way.replaced })
            else { return false }
            let after = way.slide.playback(locate: locate, exists: exists)
            if picture.clip != nil, after.clip?.blockID != way.pictureID { return false }
            if picture.clip == nil, picture.video != nil, after.loop?.blockID != way.pictureID { return false }
            if let clip = before.clip, clip.blockID != way.pictureID, after.clip?.blockID != clip.blockID { return false }
            if let loop = before.loop, loop.blockID != way.pictureID, after.loop?.blockID != loop.blockID { return false }
            return true
        }
        return ways.first(where: works) ?? ways.first(where: draws) ?? added(nil)
    }

    /// `slide` with every caption its arrangement draws in a frame naming
    /// that frame, so a picture added behind it can't take one for its
    /// credit. A slide not arranged is returned as it is.
    static func pinningFramedCaptions(on slide: LampPresentationSlide) -> LampPresentationSlide {
        guard let composed = slide.composedPlan else { return slide }
        var result = slide
        for placed in composed.frames {
            for block in placed.blocks where block.kind == .caption {
                guard let index = result.blocks.firstIndex(where: { $0.id == block.id }),
                      result.blocks[index].frame?.trimmingCharacters(in: .whitespacesAndNewlines) != placed.id
                else { continue }
                result.blocks[index].frame = placed.id
            }
        }
        return result
    }

    /// The still picture a new `picture` replaces, where `slide` already
    /// draws one in the place it would go and it would not be drawn beside
    /// it. Nil where it is drawn as added, where the picture there plays a
    /// video or clip, which a new still would leave out of step with it,
    /// and where the picture behind is a design's still (core record 0127):
    /// the page drew it, and its fallback block for an older Lamp is the
    /// design's, not a picture to replace (Codex, round 2 on item 8).
    static func stillTaking(_ picture: LampPresentationBlock, on slide: LampPresentationSlide) -> String? {
        guard !slide.wouldDraw(picture) else { return nil }
        if picture.placement == .background, slide.design?.drawnStill != nil { return nil }
        guard let shown = picture.placement == .background ? slide.pictureBehind : slide.pictureBeside,
              shown.kind == .image, shown.video == nil, shown.clip == nil
        else { return nil }
        return shown.id
    }

    /// Shows the author the words crediting the picture `blockID` replaced
    /// on `slide`, which stay until they change them.
    static func askToCheckCredit(of blockID: String, on slide: LampPresentationSlide) {
        guard let credit = credit(of: blockID, on: slide) else { return }
        let alert = NSAlert()
        alert.messageText = "Check the picture's credit"
        alert.informativeText = "This slide credits its picture “\(credit)”. "
            + "If that names the picture you replaced, change it in the slide's caption."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// The words crediting the picture `blockID` on `slide`, where a
    /// caption credits it: the composed slide's credit, or the layout's
    /// caption under its picture.
    static func credit(of blockID: String, on slide: LampPresentationSlide) -> String? {
        let text = slide.credit(of: blockID)?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// Whether `slide` would draw `block` if it were added to it.
    static func drawn(_ block: LampPresentationBlock, on slide: LampPresentationSlide) -> Bool {
        slide.wouldDraw(block)
    }

    /// What `preparingVideos` calls a video on its way to a new block.
    static let newVideoBlock = "new"

    /// The block a prepared video goes to: the one named, as it is now, or a
    /// new picture block. Nil where the named block has gone.
    private static func target(_ blockID: String?, in slide: LampPresentationSlide?) -> LampPresentationBlock? {
        guard let slide else { return nil }
        guard let blockID else { return LampPresentationBlock(kind: .image) }
        return slide.blocks.first { $0.id == blockID }
    }

    /// Puts `block` on the slide at `slideIndex`: in its own place where it
    /// is there, else at the end. One change, so one undo.
    private func place(_ block: LampPresentationBlock, in slideIndex: Int) {
        if let index = deck?.slides[slideIndex].blocks.firstIndex(where: { $0.id == block.id }) {
            deck?.slides[slideIndex].blocks[index] = block
        } else if let slide = deck?.slides[slideIndex] {
            // Where the new movie is drawn and plays, and stops none that
            // played, judged by the slide it makes (record 0069).
            let placing = Self.placing(
                block, on: slide,
                locate: { store.assetURL(for: $0) },
                exists: { FileManager.default.fileExists(atPath: $0.path) }
            )
            deck?.slides[slideIndex].blocks = placing.slide.blocks
            if let replaced = placing.replaced { Self.askToCheckCredit(of: replaced, on: slide) }
        }
    }

    private func removeBlock(_ blockID: String) {
        guard let slideID = selectedSlide?.id,
              let slideIndex = deck?.slides.firstIndex(where: { $0.id == slideID }) else { return }
        deck?.slides[slideIndex].blocks.removeAll { $0.id == blockID }
    }

    private func updateScriptureCitation(_ citation: String, after scriptureBlockID: String) {
        guard let slideID = selectedSlide?.id,
              let slideIndex = deck?.slides.firstIndex(where: { $0.id == slideID }),
              let scriptureIndex = deck?.slides[slideIndex].blocks.firstIndex(
                where: { $0.id == scriptureBlockID }
              ) else { return }

        if let citationIndex = deck?.slides[slideIndex].blocks.firstIndex(
            where: { $0.kind == .citation }
        ) {
            deck?.slides[slideIndex].blocks[citationIndex].text = citation
        } else {
            deck?.slides[slideIndex].blocks.insert(
                .init(kind: .citation, text: citation),
                at: scriptureIndex + 1
            )
        }
    }

    /// Changes the deck's colours and keeps what the author chose besides
    /// them: the typefaces, and the highlights emphasised words name, each
    /// recoloured from the new theme's palette in the hue it had, so it reads
    /// on the new ground (`LampPresentationTheme.applied(over:)`).
    private func applyTheme(_ themeID: String) {
        guard let current = deck?.theme,
              let chosen = LampPresentationTheme.builtIn.first(where: { $0.id == themeID }) else { return }
        deck?.theme = chosen.applied(over: current)
    }

    private func presentDeck() {
        // Only the deck as stored is presented: a presenter reads the
        // library, so cueing after a save that failed would reset a live
        // presentation to the deck before these edits (Codex, round 4).
        // `saveNow` has already said why it couldn't store it.
        guard saveNow().letsPlayCue, let deck,
              LampPresentationDeckValidator.errors(in: deck.withoutEmptyTextBlocks).isEmpty else { return }
        remoteHost.start()
        // From the slide chosen here, not the deck's first; the request
        // names the deck alone, so a presenter already open on it is the
        // one brought forward (`SlidePresenterCues`).
        // The deck as this window shows and has stored it goes with the cue:
        // a presenter reading the library could find a revision written
        // since by sync or another window (Codex, round 5).
        SlidePresenterCues.shared.cue(selectedSlide?.id, in: deck.withoutEmptyTextBlocks)
        openWindow(id: "slide-presenter", value: SlidePresentationRequest(deckID: deck.id))
    }

    private func exportDeck() {
        // Checked before asking where to save, as Play and Export PDF are:
        // the menu's state follows the validator a moment behind the last
        // edit (`validateDeck`; Codex, round 3).
        guard let deck, Self.canPublish(deck) else { return }
        let panel = NSSavePanel()
        panel.title = "Export Deck"
        panel.nameFieldStringValue = "\(sanitizedFilename(deck.title)).lampdeck"
        panel.allowedContentTypes = [.lampPresentationDeck]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try store.encoded(deck.withoutEmptyTextBlocks).write(to: destination, options: [.atomic])
            statusMessage = "Exported \(destination.lastPathComponent)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Writes the slides to a PDF, one to a page, with or without the notes.
    ///
    /// Which of the two it is, is chosen in the menu rather than in the save
    /// panel. A panel accessory view is easy to put there and easy not to see,
    /// and this choice decides who the file is for — an audience, or the
    /// speaker at a lectern — so it is named in full where it is picked.
    ///
    /// The save panel is answered before any drawing starts, so the export is
    /// never waiting behind a sheet. Drawing then runs on the main actor —
    /// `ImageRenderer` is main-isolated — yielding between pages so a long deck
    /// does not stop the window answering, which is why the button disables
    /// itself for the duration rather than relying on it being quick.
    private func exportPDF(includesSpeakerNotes includesNotes: Bool) {
        // Checked as it is chosen: the menu's state follows the validator a
        // moment behind the last edit (`validateDeck`).
        guard let deck, Self.canPublish(deck) else { return }
        let panel = NSSavePanel()
        panel.title = includesNotes ? "Export Slides and Notes as PDF" : "Export Slides as PDF"
        // Two files a person keeps apart — one to hand out, one to read from —
        // so they are not offered the same name by default.
        panel.nameFieldStringValue = includesNotes
            ? "\(sanitizedFilename(deck.title)) (Notes).pdf"
            : "\(sanitizedFilename(deck.title)).pdf"
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        isExportingPDF = true
        Task {
            do {
                try await LampPresentationPDFExport.write(
                    deck: deck,
                    store: store,
                    to: destination,
                    options: .init(includesSpeakerNotes: includesNotes),
                    progress: { page, total in
                        statusMessage = "Exporting slide \(page) of \(total)…"
                    }
                )
                statusMessage = "Exported \(destination.lastPathComponent)"
            } catch {
                errorMessage = error.localizedDescription
            }
            isExportingPDF = false
        }
    }

    private func importDeck() {
        let panel = NSOpenPanel()
        panel.title = "Import Deck"
        panel.allowedContentTypes = [.lampPresentationDeck]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let source = panel.url else { return }
        let didAccess = source.startAccessingSecurityScopedResource()
        defer { if didAccess { source.stopAccessingSecurityScopedResource() } }
        do {
            bringIn(try store.decode(Data(contentsOf: source)))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func bringIn(_ imported: LampPresentationDeck, isCopy: Bool = false) {
        do {
            errorMessage = try LampSlideStudioSaving.bringIn(imported, to: store)
            inbox.deckFilesChanged()
            if let index = decks.firstIndex(where: { $0.id == imported.id }) {
                decks[index] = imported
            } else {
                decks.append(imported)
            }
            decks.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            applySelection(imported)
        } catch {
            refusedImport = isCopy ? nil : LampRefusedDeckImport(imported, error)
            if refusedImport == nil { errorMessage = error.localizedDescription }
        }
    }

    private func sanitizedFilename(_ value: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:")
        return value.components(separatedBy: invalid).joined(separator: "-")
    }
}

private extension UTType {
    static let lampPresentationDeck = UTType(
        "com.neus.lamp-bible.presentation-deck"
    ) ?? UTType(filenameExtension: "lampdeck", conformingTo: .json) ?? .json
}

private struct LampSlideBlockEditor: View {
    /// What to type for each line of a figure.
    static func figureHint(_ figure: LampPresentationFigure?) -> String? {
        switch figure {
        case .timeline?: "One event per line: a date, a spaced dash, and what happened — “c. 1000 BC — David king in Jerusalem”."
        case .chiasm?: "One member per line, in order; the first pairs with the last, and an odd line is the centre."
        case .parallel?: "Lines in pairs: each line, then the line that answers it."
        case .map?: "One place per line, as OpenBible.info names it. After a dash, what the map should call it — “Antioch 2 — Pisidian Antioch”."
        default: nil
        }
    }

    /// A clip in a word or two: its file's name, or its site.
    static func clipSummary(_ clip: LampPresentationClip) -> String {
        switch clip.origin {
        case .file(let path): (path as NSString).lastPathComponent
        case .youtube: "YouTube video"
        case .vimeo: "Vimeo video"
        case .unplayable: clip.source
        }
    }

    /// Seconds as minutes:seconds, or empty for none.
    static func clipTime(_ seconds: Double?) -> String {
        // Past a day is no time a clip has; shown as seconds, not converted
        // to a whole number that cannot hold it.
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "" }
        guard seconds < 86_400 else { return String(format: "%.0f", seconds) }
        // Rounded to hundredths first, so 59.996 carries to 1:00 rather
        // than showing a hundred hundredths.
        let hundredthsInAll = Int((seconds * 100).rounded())
        let whole = hundredthsInAll / 100
        let hundredths = hundredthsInAll % 100
        let fraction = hundredths == 0 ? "" : hundredths % 10 == 0
            ? ".\(hundredths / 10)" : "." + String(format: "%02d", hundredths)
        return "\(whole / 60):" + String(format: "%02d", whole % 60) + fraction
    }

    /// Minutes:seconds, or seconds alone, as seconds; nil for empty or
    /// anything else.
    static func clipSeconds(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part), value.isFinite, value >= 0 else { return nil }
            total = total * 60 + value
        }
        // Nothing that cannot be saved: a time too large for a number.
        return total.isFinite ? total : nil
    }

    @Binding var block: LampPresentationBlock
    /// Where an image block's picture is, so the inspector can show it.
    var imageURL: URL? = nil
    let updateCitation: (String) -> Void
    let chooseImage: () -> Void
    let chooseVideo: () -> Void
    let chooseClip: () -> Void
    let addClipLink: () -> Void
    var isPreparingVideo = false
    /// The choices this picture's row offers: each only where the slide it
    /// makes still draws what it draws now (`SlideStudioPictureChoices`,
    /// record 0084).
    var offers = SlideStudioPictureChoices.Offers()
    /// Why the slide doesn't draw this picture, where it doesn't.
    var undrawnReason: String?
    /// Whether the slide is arranged in frames, where a picture or chart is
    /// added by Add Content, which places it where the slide draws it.
    var isArranged = false
    /// Whether this block is the picture the slide draws behind it, the
    /// only one washed.
    var washes = false
    /// Whether this block names the still of the design the slide draws
    /// (core record 0127), which is offered no picture controls.
    var isDesignsStill = false
    /// Whether this block is a frameless design's fallback for an older
    /// Lamp (`SlideStudioPictureChoices.isDesignsFallback`), offered no
    /// role, frame or removal.
    var isDesignsFallback = false
    /// Solves and sets the least wash at which the slide's words need no
    /// cover: two drawings on the main actor, the judging off it. False
    /// where nothing was set.
    var leastWash: @MainActor () async -> Bool = { false }
    /// Whether Least is solving, shown on the button.
    @State private var solvingWash = false
    let remove: () -> Void
    @Environment(\.slideStudioEditHistory) private var history
    /// The slider's drag under way, one step of undo however long.
    @State private var washDrag: String?
    /// Whether the picture's file could not be read.
    @State private var isPictureMissing = false

    /// A design's still: the page drew it, its colour and its motion
    /// included, and the slide draws it as it is (core record 0127), so
    /// there is nothing here to choose but what it shows.
    private var designsStill: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                StudioImageThumbnail(url: imageURL, isMissing: $isPictureMissing)
                Text("The design’s still, drawn as its page drew it. Draw the design again to change it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            StudioStackedField("Description") {
                TextField("What it shows", text: Binding(
                    get: { block.altText ?? "" },
                    set: { block.altText = $0 }
                ), axis: .vertical)
                .lineLimit(2...3)
                .labelsHidden()
                .help("Read by VoiceOver while presenting, names an untitled slide in the list, and tells the deck agent what is pictured")
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if isDesignsFallback {
                // Its role as a plain heading: it is the design's, for an
                // older Lamp, and goes only when the design is drawn again.
                Text(block.studioName)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .help("Drawn by a Lamp that doesn’t know designs; drawing the design again replaces it")
            } else {
                HStack {
                    // Including this block's own role even when it is one Studio
                    // cannot add. A picker whose selection has no matching tag
                    // draws blank and can reset the value, which would turn an
                    // agent's chart into a title the moment it was looked at.
                    // The block's role as its heading, a menu that says what it
                    // is: as a bordered pop-up it read as one more form field.
                    Menu {
                        Picker("Role", selection: $block.kind) {
                            // On an arranged slide a picture or chart is drawn
                            // only where Add Content places it, behind the slide
                            // or in a frame of its own (records 0080 and 0094);
                            // so a block can't become either there.
                            // A block that still carries a chart's data may go
                            // back to being one.
                            ForEach(LampPresentationBlockKind.authorableHere(including: block.kind).filter {
                                !(isArranged && ($0 == .chart || $0 == .image) && block.kind != $0
                                    && !($0 == .chart && block.chart != nil))
                            }) { kind in
                                // The picture's row named as the heading is, so
                                // the checked role is the one shown.
                                Text(kind == block.kind ? block.studioName : kind.displayName).tag(kind)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        HStack(spacing: 4) {
                            Text(block.studioName)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.primary)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Role")
                    .accessibilityValue(block.studioName)
                    .help("What this block is on the slide")
                    Spacer()
                    SlideStudioFrameMenu(block: $block)
                    Button("Remove Content", systemImage: "minus.circle", role: .destructive, action: remove)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }

            if block.kind == .image, isDesignsStill {
                designsStill
            } else if block.kind == .image {
                // The picture itself, as a design tool shows what is placed.
                // Its file's path is shown only where the file is missing,
                // the one time it tells the author anything.
                HStack(alignment: .top, spacing: 12) {
                    StudioImageThumbnail(url: imageURL, isMissing: $isPictureMissing)
                    VStack(alignment: .leading, spacing: 6) {
                        // The picture's file, read only: which one it is. A
                        // video's still is named in its row below instead.
                        // A path that names nothing inside the deck is missing too.
                        let missing = isPictureMissing || (block.assetPath != nil && imageURL == nil)
                        if let path = block.assetPath, missing || (block.video == nil && block.clip == nil) {
                            Label(
                                missing ? "Missing: \((path as NSString).lastPathComponent)" : (path as NSString).lastPathComponent,
                                systemImage: missing ? "exclamationmark.triangle" : "photo"
                            )
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
                        }
                        // A video keeps a picture: its still, shown before it
                        // plays, in thumbnails and PDFs, and wherever it
                        // cannot play. Adding the video made one from its
                        // frames; this replaces it.
                        let isStill = block.video != nil || block.clip != nil
                        Button(isStill ? "Choose Still…" : "Choose Image…", systemImage: "photo", action: chooseImage)
                            // The video being prepared sets the picture when done.
                            .disabled(isPreparingVideo)
                            .buttonStyle(.lampSecondary)
                            .controlSize(.small)
                            .help(isStill
                                ? "The picture shown before the video plays, in thumbnails and PDFs, and wherever it cannot play"
                                : "Copy an image into this library and use it here")
                        // A video plays only while presenting; the picture
                        // above is its still everywhere else.
                        if isPreparingVideo {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Preparing video…").font(.callout).foregroundStyle(.secondary)
                            }
                        } else if let clip = block.clip {
                            HStack(spacing: 6) {
                                Label(Self.clipSummary(clip), systemImage: clip.isStreamed ? "play.tv" : "play.rectangle")
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .foregroundStyle(.secondary)
                                    .help(clip.isStreamed
                                        ? "Plays in the site's own player while presenting, which needs an internet connection"
                                        : "Plays with its sound while presenting; the picture is its still")
                                Button("Remove Clip", systemImage: "xmark.circle") {
                                    block.clip = nil
                                    block.videoRange = nil
                                }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .help("Show the picture alone")
                            }
                        } else if let video = block.video {
                            HStack(spacing: 6) {
                                Label((video as NSString).lastPathComponent, systemImage: "film")
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .foregroundStyle(.secondary)
                                    .help("Plays silently, looping, while the slide is presented; the picture is its still")
                                Button("Remove Video", systemImage: "xmark.circle") {
                                    block.video = nil
                                    block.videoRange = nil
                                }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                                    .help("Show the picture alone")
                            }
                        } else if !offers.offers(.video), !offers.offers(.clip) {
                            // Neither would leave the slide drawing what it
                            // draws now: why, in core's words where it has some.
                            Text(offers.reason(.video) ?? offers.reason(.clip) ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Menu {
                                // A withheld one says why as its second line.
                                SlideStudioWithholdableItem(
                                    "Looping Video…", systemImage: "film", withheld: offers.reason(.video),
                                    help: "A short video that plays silently in the picture's place while presenting",
                                    action: chooseVideo
                                )
                                SlideStudioWithholdableItem(
                                    "Clip with Sound…", systemImage: "play.rectangle", withheld: offers.reason(.clip),
                                    help: "A video the talk stops to watch, played once with its sound", action: chooseClip
                                )
                                SlideStudioWithholdableItem(
                                    "YouTube or Vimeo…", systemImage: "play.tv", withheld: offers.reason(.clip),
                                    help: "A clip played from the site, which needs an internet connection while presenting",
                                    action: addClipLink
                                )
                            } label: {
                                Label("Add Video", systemImage: "film")
                            }
                            .lampMenu()
                            .controlSize(.small)
                            .fixedSize()
                            .help("Make the picture move: a looping video, a clip with sound, or one from YouTube or Vimeo")
                        }
                    }
                }
                StudioStackedField("Description") {
                    TextField("What it shows", text: Binding(
                        get: { block.altText ?? "" },
                        set: { block.altText = $0 }
                    ), axis: .vertical)
                    .lineLimit(2...3)
                    .labelsHidden()
                    .help("Read by VoiceOver while presenting, names an untitled slide in the list, and tells the deck agent what is pictured")
                }
                // Two pictures of where it goes, in the text's own colour:
                // the choice is read more than it is changed, and a filled
                // red segment was one more red mark in the window.
                StudioStackedField("Placement") {
                    VStack(alignment: .leading, spacing: 4) {
                        // Only the places that keep what the slide draws, and
                        // where it is now (record 0084).
                        StudioChoiceTiles(
                            // A picture moved from behind the slide loses its
                            // wash, through its one writer (record 0111).
                            selection: Binding(
                                get: { block.placement },
                                set: { LampStudioWash.place($0, on: &block) }
                            ),
                            choices: (offers.offers(.beside)
                                ? [.init(value: nil, title: "Beside the text", systemImage: "rectangle.split.2x1")]
                                : [])
                                + (offers.offers(.behind)
                                    ? [.init(value: .background, title: "Behind the slide", systemImage: "rectangle.inset.filled")]
                                    : [])
                        )
                        // Why it isn't drawn; else why a place it could go
                        // isn't offered, so the author knows what to move or
                        // remove first (record 0084).
                        ForEach(SlideStudioPictureChoices.placementLines(offers: offers, undrawnReason: undrawnReason), id: \.self) {
                            Text($0)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .help("Behind the slide, Lamp chooses the colour of the words and covers the picture only as far as they need")
                // Drawn in the deck's colours, so pictures from different
                // places look as if they belong to one deck.
                StudioStackedField("Tint") {
                    LampSegmentedPicker(
                        "Tint",
                        selection: Binding(
                            get: { block.tint == LampPresentationImageTint.none ? nil : block.tint },
                            set: { block.tint = $0 }
                        ),
                        items: [.init(id: nil, title: "None")]
                            + [LampPresentationImageTint.duotone, .muted].map { .init(id: Optional($0), title: $0.displayName) }
                    )
                    .controlSize(.small)
                }
                .help("Duotone draws the picture in the theme’s accent and ground; Muted quiets it toward the ground")
                // The theme's ground over the whole picture, after its tint
                // and under any cover (record 0111): only behind the slide.
                if washes {
                    StudioStackedField("Wash") {
                        HStack(spacing: 8) {
                            Slider(
                                value: Binding(
                                    get: { SlideStudioWash.shown(block) },
                                    set: {
                                        SlideStudioWash.set(
                                            $0, on: $block,
                                            as: washDrag.map { LampDeckEditHistory.Interaction.gesture($0) } ?? .choice,
                                            history: history
                                        )
                                    }
                                ),
                                in: 0...1,
                                onEditingChanged: { washDrag = $0 ? UUID().uuidString : nil }
                            )
                            .controlSize(.small)
                            Text("\(Int((SlideStudioWash.shown(block) * 100).rounded()))%")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(Color.lampSecondaryText)
                                .frame(width: 38, alignment: .trailing)
                            Button {
                                solvingWash = true
                                Task { @MainActor in
                                    // Set by the inspector, by IDs, only where a wash
                                    // was found for the slide as it still is.
                                    let applied = await leastWash()
                                    solvingWash = false
                                    if !applied { NSSound.beep() }
                                }
                            } label: {
                                if solvingWash {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Text("Least")
                                }
                            }
                            .disabled(solvingWash)
                            .controlSize(.small)
                            .help("The least wash at which this slide’s words need no cover, found by drawing the slide")
                        }
                    }
                    .help("Lays the theme’s ground over the whole picture, darkening or lightening it, so the words need less cover")
                }
                // Off unless asked for, and only while presenting: Studio
                // and thumbnails keep the picture still.
                StudioStackedField("Motion") {
                    LampSegmentedPicker(
                        "Motion",
                        selection: Binding(
                            get: { block.motion == LampPresentationImageMotion.none ? nil : block.motion },
                            set: { block.motion = $0 }
                        ),
                        items: [.init(id: nil, title: LampPresentationImageMotion.none.displayName)]
                            + [.init(id: Optional(LampPresentationImageMotion.drift), title: LampPresentationImageMotion.drift.displayName)]
                    )
                    .controlSize(.small)
                }
                .help("While presenting, Drift closes in on the picture by 3% over a minute and back, too slowly to see it move")
                if block.clip != nil {
                    StudioStackedField("Clip") {
                        VStack(alignment: .leading, spacing: 6) {
                            LampSegmentedPicker(
                                "Starts",
                                selection: Binding(
                                    get: { block.clip?.starts ?? .click },
                                    set: { block.clip?.starts = $0 == .click ? nil : $0 }
                                ),
                                items: LampPresentationClip.Starting.allCases.map { .init(id: $0, title: $0.displayName) }
                            )
                            .controlSize(.small)
                            HStack(spacing: 8) {
                                StudioClipTimeField(title: "Start", seconds: Binding(
                                    get: { block.clip?.start },
                                    set: { block.clip?.start = $0 }
                                ))
                                .frame(width: 70)
                                Text("to").foregroundStyle(.secondary)
                                StudioClipTimeField(title: "End", seconds: Binding(
                                    get: { block.clip?.end },
                                    set: { block.clip?.end = $0 }
                                ))
                                .frame(width: 70)
                            }
                            .font(.callout)
                            .textFieldStyle(.roundedBorder)
                            .help("Where the clip starts and stops, as minutes:seconds; empty is its beginning or its end")
                        }
                    }
                }
                // Only a picture behind the slide is cropped, so only it has
                // a focus to set.
                if block.placement == .background {
                    StudioStackedField("Focus") {
                        StudioFocusPicker(url: imageURL, focus: $block.focus)
                    }
                }
            } else {
                if block.kind == .body {
                    LampSegmentedPicker(
                        "Body format",
                        selection: $block.listStyle,
                        items: [.init(id: nil, title: "Text")]
                            + LampPresentationListStyle.allCases.map { .init(id: Optional($0), title: $0.displayName) }
                    )
                    .controlSize(.small)

                    if block.listStyle != nil {
                        Text("Enter one list item per line.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    // The lines drawn as a timeline or a passage's structure;
                    // anything that does not know the figure shows the list.
                    StudioStackedField("Figure") {
                        LampSegmentedPicker(
                            "Figure",
                            selection: Binding(
                                get: { block.figure == LampPresentationFigure.none ? nil : block.figure },
                                set: { figure in
                                    block.figure = figure
                                    // Only a timeline zooms, and only a map
                                    // takes a route.
                                    if figure != .timeline { block.zoom = nil }
                                    if figure != .map { block.map = nil }
                                }
                            ),
                            items: [.init(id: nil, title: "None")]
                                + [LampPresentationFigure.timeline, .chiasm, .parallel, .map]
                                    .map { .init(id: Optional($0), title: $0.displayName) }
                        )
                        .controlSize(.small)
                    }
                    if let hint = Self.figureHint(block.figure) {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if block.figure == .timeline {
                        StudioTimelineZoomControls(block: $block)
                    }
                    if block.figure == .map {
                        StudioMapControls(block: $block)
                    }
                }

                if block.kind == .scripture {
                    LampSlideScripturePicker(
                        block: $block,
                        updateCitation: updateCitation
                    )
                }

                if block.kind == .chart {
                    LampSlideChartEditor(block: $block)
                    Text("An optional heading, drawn over the bars.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                TextEditor(text: $block.text)
                    .font(.body)
                    .frame(minHeight: block.kind == .body ? 90 : 52)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.background, in: RoundedRectangle(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.primary.opacity(0.12))
                    }
            }
        }
        .onChange(of: block.kind) { _, kind in
            if kind != .body {
                block.listStyle = nil
            }
            if kind != .scripture {
                block.scriptureReference = nil
            }
            if kind != .image {
                LampStudioWash.place(nil, on: &block)
            }
        }
    }
}

/// Builds a chart block: what to count, where, and how to group it.
///
/// The values themselves are never typed. They are worked out from the
/// library whenever the source changes, which is the same rule the build
/// command and the deck import follow — a chart is a question about the
/// library, and only the library can answer it.
private struct LampSlideChartEditor: View {
    @Binding var block: LampPresentationBlock
    @EnvironmentObject private var model: LibraryModel
    @State private var status: String?
    @State private var isWorking = false

    /// What a refill depends on.
    ///
    /// The values are deliberately not part of this: writing them back would
    /// change the chart, which would ask for them again, for ever.
    private struct Source: Equatable {
        var source = LampPresentationChart.Source(strongs: "", translationID: "")
        var by = LampPresentationChart.Grouping.book
        var feature: LampGrammarFeature?
        var measure = LampPresentationChart.Measure.occurrences
        /// Part of the key, because the values themselves depend on it: a
        /// grid carries each book's chapters, a share drops the empty
        /// divisions, and columns keep them.
        var style = LampPresentationChart.Style.bars
    }

    private var source: Source {
        guard let chart = block.chart else { return Source() }
        return Source(
            source: chart.source,
            by: chart.by,
            feature: chart.feature,
            measure: chart.measure,
            style: chart.drawnStyle
        )
    }

    var body: some View {
        if let chart = Binding($block.chart) {
            let current = chart.wrappedValue
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    TextField("Strong's key", text: chart.source.strongs)
                        .frame(width: 110)
                        .help("A key such as G26 or H3068")
                    if current.by == .translation {
                        comparedTranslations(chart)
                    } else {
                        // Through the map, so a chart written when the
                        // translation was called "ESVs" shows ESV selected
                        // rather than an empty picker. Only the reading is
                        // resolved; picking writes the id of the module
                        // picked, as everywhere else.
                        Picker("Translation", selection: Binding(
                            get: {
                                LampTranslationID.held(
                                    chart.wrappedValue.source.translationID,
                                    among: model.installedTranslationIDs
                                ) ?? chart.wrappedValue.source.translationID
                            },
                            set: { chart.wrappedValue.source.translationID = $0 }
                        )) {
                            // Every translation, not only the tagged ones: Lamp
                            // says below when one has no tags for this key, which
                            // is a more useful answer than a shorter menu.
                            TranslationPickerOptions(
                                translations: model.translations,
                                title: { $0.abbreviation ?? $0.name },
                                tag: \.id
                            )
                        }
                        .labelsHidden()
                    }
                    TextField("Books", text: Binding(
                        get: { chart.wrappedValue.source.range ?? "" },
                        set: { chart.wrappedValue.source.range = $0.isEmpty ? nil : $0 }
                    ))
                    .help("Whole books: NT, Romans, Matthew-John. Empty means the whole translation.")
                }
                // One per row. Side by side, the inspector is too narrow for
                // two labelled pickers and the measure drew as "Occurr…".
                Picker("Draw as", selection: Binding(
                    get: { chart.wrappedValue.drawnStyle },
                    set: { style in
                        chart.wrappedValue.style = style
                        // A grid and a card are of books, so choosing one
                        // moves the grouping with it. Disabling the control
                        // alone would leave a deck that fails to validate
                        // behind a picker nobody can reach.
                        if style.isOfBooks { chart.wrappedValue.by = .book }
                        if style == .share, !chart.wrappedValue.by.isPartOfWhole {
                            chart.wrappedValue.by = .rendering
                        }
                    }
                )) {
                    ForEach(LampPresentationChart.Style.allCases) { style in
                        Text(studioStyleName(style)).tag(style)
                    }
                }
                Picker("Group by", selection: Binding(
                    get: { chart.wrappedValue.by },
                    set: { grouping in
                        chart.wrappedValue.by = grouping
                        // A feature only means something to a chart of
                        // grammar, and the validator says so of a stray one.
                        if grouping == .grammar {
                            chart.wrappedValue.feature = chart.wrappedValue.feature ?? .grammaticalCase
                        } else {
                            chart.wrappedValue.feature = nil
                        }
                        if grouping != .translation { chart.wrappedValue.source.translations = nil }
                        if !grouping.isPartOfWhole, chart.wrappedValue.drawnStyle == .share {
                            chart.wrappedValue.style = .bars
                        }
                    }
                )) {
                    ForEach(LampPresentationChart.Grouping.allCases) { grouping in
                        Text(studioGroupingName(grouping)).tag(grouping)
                    }
                }
                .disabled(current.drawnStyle.isOfBooks)
                .help(current.drawnStyle.isOfBooks
                    ? "A \(current.drawnStyle == .grid ? "grid" : "card") draws each book, so it charts by book"
                    : "")
                if current.by == .grammar {
                    Picker("Feature", selection: Binding(
                        get: { chart.wrappedValue.feature ?? .grammaticalCase },
                        set: { chart.wrappedValue.feature = $0 }
                    )) {
                        ForEach(LampGrammarFeature.allCases, id: \.self) { feature in
                            Text(feature.title).tag(feature)
                        }
                    }
                }
                Picker("Measure", selection: chart.measure) {
                    Text("Occurrences").tag(LampPresentationChart.Measure.occurrences)
                    Text("Per 1,000 words").tag(LampPresentationChart.Measure.perThousandWords)
                }
                .disabled(current.drawnStyle == .share || !current.by.usesMeasure)
                .help(current.drawnStyle == .share
                    ? "A share is of occurrences: rates do not add up to a whole"
                    : current.by.usesMeasure ? "" : "Companions are measured against chance")
                filterFields(chart)
                HStack(spacing: 6) {
                    if isWorking { ProgressView().controlSize(.small) }
                    if let status {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            .task(id: source) { await fill() }
        } else {
            // A chart block that arrived with no chart in it. Invalid, and the
            // validator says so, but it is repairable here rather than only in
            // a text editor.
            Button("Add Chart Details") {
                block.chart = LampPresentationChart(
                    source: .init(strongs: "", translationID: defaultTranslationID),
                    by: .book
                )
            }
            .buttonStyle(.lampSecondary)
            .controlSize(.small)
        }
    }

    /// Only some occurrences: a rendering, a form, a grammatical value. Each
    /// field narrows further, as the deck's filter does.
    private func filterFields(_ chart: Binding<LampPresentationChart>) -> some View {
        func field(_ path: WritableKeyPath<LampPresentationChart.Filter, String?>) -> Binding<String> {
            Binding(
                get: { chart.wrappedValue.source.filter?[keyPath: path] ?? "" },
                set: { text in
                    var filter = chart.wrappedValue.source.filter ?? .init()
                    filter[keyPath: path] = text.isEmpty ? nil : text
                    chart.wrappedValue.source.filter = filter.isEmpty && filter.grammar == nil ? nil : filter
                }
            )
        }
        let grammar = Binding<LampGrammarFeature?>(
            get: { chart.wrappedValue.source.filter?.grammar?.feature },
            set: { feature in
                var filter = chart.wrappedValue.source.filter ?? .init()
                filter.grammar = feature.map { .init(feature: $0, value: filter.grammar?.value ?? "") }
                chart.wrappedValue.source.filter =
                    filter.rendering == nil && filter.form == nil && filter.grammar == nil ? nil : filter
            }
        )
        return VStack(alignment: .leading, spacing: 5) {
            Text("Only occurrences")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                TextField("Translated as", text: field(\.rendering))
                    .help("An English translation of the word, as Translated As lists it: love")
                TextField("Form", text: field(\.form))
                    .help("An original-language form, as Forms lists it: ἀγάπης")
            }
            HStack(spacing: 6) {
                Picker("Grammar", selection: grammar) {
                    Text("Any grammar").tag(LampGrammarFeature?.none)
                    ForEach(LampGrammarFeature.allCases, id: \.self) { feature in
                        Text(feature.title).tag(LampGrammarFeature?.some(feature))
                    }
                }
                .labelsHidden()
                if grammar.wrappedValue != nil {
                    TextField("Value", text: Binding(
                        get: { chart.wrappedValue.source.filter?.grammar?.value ?? "" },
                        set: { chart.wrappedValue.source.filter?.grammar?.value = $0 }
                    ))
                    .help("As Grammar lists it: Genitive, Aorist")
                }
            }
        }
    }

    /// The translations a comparison counts: every tagged one, or those ticked.
    private func comparedTranslations(_ chart: Binding<LampPresentationChart>) -> some View {
        let chosen = chart.wrappedValue.source.translations
        return Menu(chosen.map { $0.count == 1 ? "1 translation" : "\($0.count) translations" }
            ?? "Every tagged translation") {
            Button("Every Tagged Translation") { chart.wrappedValue.source.translations = nil }
            // Only where the chart compares them all. A named list is drawn
            // as named — ticking the Greek text below is how it is asked for
            // there — so the option would be a toggle that did nothing.
            if chart.wrappedValue.source.translations == nil {
                Toggle("Include the Hebrew and Greek Texts", isOn: Binding(
                    get: { chart.wrappedValue.source.includesOriginalLanguages },
                    set: { chart.wrappedValue.source.includesOriginalLanguages = $0 }
                ))
                .tint(Color.lampAccentMuted)
            }
            Divider()
            // Only those tagged with Strong's: no other can be compared.
            let tagged = model.translations.filter(\.tagsStrongs)
            let groups = TranslationGroups.of(tagged)
            ForEach(groups) { group in
                Section(groups.count > 1 ? group.title : "") {
                    TranslationGroups.parts(of: group) { items in
                        compareToggles(items, chart: chart, chosen: chosen)
                    }
                }
            }
        }
        .fixedSize()
        .help("The translations to set side by side")
    }

    private func compareToggles(
        _ translations: [LampInstalledModule],
        chart: Binding<LampPresentationChart>,
        chosen: [String]?
    ) -> some View {
        let installedIDs = model.installedTranslationIDs
        return ForEach(translations, id: \.id) { translation in
                Toggle(translation.abbreviation ?? translation.name, isOn: Binding(
                    // The deck's list is as it was written, so a chart
                    // naming "ESVs" ticks the installed ESV — but by
                    // resolving each stored id to the module it names, not by
                    // calling the two the same translation. With both
                    // spellings installed they are two modules: matching by
                    // translation ticked both and unticking one removed the
                    // other's entry.
                    get: {
                        chosen?.contains {
                            LampTranslationID.held($0, among: installedIDs) == translation.id
                        } == true
                    },
                    set: { isOn in
                        var list = chart.wrappedValue.source.translations ?? []
                        // Whatever spelling names THIS module, so unticking
                        // a deck's older "ESVs" really removes it, while an
                        // independently installed "ESV" keeps its own entry.
                        list.removeAll {
                            LampTranslationID.held($0, among: installedIDs) == translation.id
                        }
                        if isOn { list.append(translation.id) }
                        chart.wrappedValue.source.translations = list.isEmpty ? nil : list
                    }
                ))
                .tint(Color.lampAccentMuted)
            }
    }

    private func studioGroupingName(_ grouping: LampPresentationChart.Grouping) -> String {
        switch grouping {
        case .book: "Book"
        case .section: "Section"
        case .rendering: "Translated As"
        case .form: "Form"
        case .grammar: "Grammar"
        case .translation: "Translation (compare)"
        case .companion: "Companion words"
        }
    }

    /// What this style draws, for counting them in the status line. A grid
    /// draws a row per book, not a bar.
    private func drawnThings(_ style: LampPresentationChart.Style) -> String {
        switch style {
        case .bars: "bars"
        case .columns: "columns"
        case .grid, .card: "books"
        case .share: "slices"
        }
    }

    /// Too much to read, in the terms that style is read in.
    ///
    /// Each style has its own limit and they are not interchangeable: 27
    /// columns are exactly what columns are for, while 27 bars are a wall.
    /// The same split is in `LampPresentationDeckValidator` and in the
    /// skill's `validate_deck.py`, so all three say one thing.
    private func crowding(_ count: Int, style: LampPresentationChart.Style) -> String? {
        switch style {
        case .bars where count > LampPresentationChart.readableBars:
            "\(count) bars — hard to read from the back of a room; try grouping by section."
        case .grid where count > LampPresentationChart.readableGridRows:
            "A grid of \(count) books is too dense to read. Narrow the range."
        case .share where count > LampPresentationChart.shareSlices:
            "\(count) slices cannot be told apart; the smallest are gathered."
        default:
            nil
        }
    }

    /// Named for what the chart shows rather than by its raw value, which
    /// is the deck format's word and not a reader's.
    private func studioStyleName(_ style: LampPresentationChart.Style) -> String {
        switch style {
        case .bars: "Bars"
        case .columns: "Columns in Bible order"
        case .grid: "Chapter grid"
        case .share: "Share of the whole"
        case .card: "Headword card"
        }
    }

    private var defaultTranslationID: String {
        model.selectedTranslationID ?? model.translations.first?.id ?? ""
    }

    /// A translation as a reader knows it, not by its id ("BSB", not "BSBs").
    ///
    /// A deck carries the ID as it was written, and a deck written before
    /// the rename names "ESVs". Resolved, so that an older deck still shows
    /// the name of the translation it meant; falling through to the raw ID
    /// is what this helper exists to avoid.
    private func translationName(_ id: String) -> String {
        // Every installed translation, hidden ones included: hiding one does
        // not stop a deck naming it, and resolving against the visible list
        // would hand the name of a different module.
        let held = LampTranslationID.held(id, among: model.installedTranslationIDs) ?? id
        return model.modules.first { $0.id == held }.map { $0.abbreviation ?? $0.name } ?? id
    }

    private func fill() async {
        guard var chart = block.chart,
              !chart.source.strongs.trimmingCharacters(in: .whitespaces).isEmpty,
              chart.by == .translation || !chart.source.translationID.isEmpty
        else {
            status = "Name a key and a translation to draw."
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            guard let worked = try await model.library.workedOut(chart) else {
                status = chart.by == .translation
                    ? "No translation here tags \(chart.source.strongs), so the chart draws empty."
                    : "\(translationName(chart.source.translationID)) has no tags for "
                        + "\(chart.source.strongs) here, so the chart draws empty."
                return
            }
            let values = worked.values ?? []
            // Only when they differ, so opening a slide does not mark its deck
            // changed and send it round the sync for nothing.
            if chart.values != worked.values || chart.headword != worked.headword
                || chart.sources != worked.sources {
                chart.values = worked.values
                chart.headword = worked.headword
                chart.sources = worked.sources
                block.chart = chart
            }
            if values.isEmpty {
                status = "Nothing to chart in this range."
            } else {
                status = crowding(values.count, style: chart.drawnStyle)
                    ?? "\(values.count) \(drawnThings(chart.drawnStyle)) from "
                        + (chart.by == .translation ? "the translations." : "\(translationName(chart.source.translationID)).")
            }
        } catch {
            // An unreadable range arrives here, which is the one mistake easy
            // to make in the books field.
            status = error.localizedDescription
        }
    }
}

private struct LampSlideScripturePicker: View {
    @EnvironmentObject private var model: LibraryModel
    @Binding var block: LampPresentationBlock
    let updateCitation: (String) -> Void

    @State private var translationID: String
    @State private var books: [LampTranslationBook] = []
    @State private var bookNumber: Int
    @State private var chapterNumber: Int
    @State private var verses: [LampVerse] = []
    @State private var startVerse: Int
    @State private var endVerse: Int
    @State private var isExpanded: Bool
    @State private var isLoadingBooks = false
    @State private var isLoadingChapter = false
    @State private var errorMessage: String?

    init(
        block: Binding<LampPresentationBlock>,
        updateCitation: @escaping (String) -> Void
    ) {
        _block = block
        self.updateCitation = updateCitation
        let reference = block.wrappedValue.scriptureReference
        _translationID = State(initialValue: reference?.translationID ?? "")
        _bookNumber = State(initialValue: reference?.bookNumber ?? 0)
        _chapterNumber = State(initialValue: reference?.chapterNumber ?? 1)
        _startVerse = State(initialValue: reference?.startVerse ?? 1)
        _endVerse = State(initialValue: reference?.endVerse ?? reference?.startVerse ?? 1)
        // Open only for a block that has nothing in it yet. A passage already
        // on the slide shows as its text; the five pickers that chose it fold
        // away until they are wanted again.
        _isExpanded = State(
            initialValue: reference == nil
                && block.wrappedValue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Translation", selection: $translationID) {
                    TranslationPickerOptions(
                        translations: model.translations,
                        title: { $0.abbreviation ?? $0.name },
                        tag: \.id
                    )
                }

                Picker("Book", selection: $bookNumber) {
                    if books.isEmpty {
                        Text(isLoadingBooks ? "Loading…" : "No books available").tag(0)
                    }
                    ForEach(books) { book in
                        Text(book.name).tag(book.id)
                    }
                }
                .disabled(books.isEmpty)

                Picker("Chapter", selection: $chapterNumber) {
                    if let selectedBook {
                        ForEach(1...selectedBook.chapterCount, id: \.self) { chapter in
                            Text(chapter.formatted()).tag(chapter)
                        }
                    } else {
                        Text("—").tag(1)
                    }
                }
                .disabled(selectedBook == nil)

                HStack(spacing: 8) {
                    Picker("Start", selection: $startVerse) {
                        ForEach(verses) { verse in
                            Text(verse.number.formatted()).tag(verse.number)
                        }
                    }
                    Picker("End", selection: $endVerse) {
                        ForEach(verses.filter { $0.number >= startVerse }) { verse in
                            Text(verse.number.formatted()).tag(verse.number)
                        }
                    }
                }
                .disabled(isLoadingChapter || verses.isEmpty)

                if isLoadingBooks || isLoadingChapter {
                    ProgressView("Loading scripture…")
                        .controlSize(.small)
                } else if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button(
                    block.scriptureReference == nil ? "Insert Passage" : "Update Passage",
                    systemImage: "quote.opening"
                ) {
                    applyPassage()
                }
                // Bordered, not filled: Play is the window's one filled
                // button, and this one beside the selected slide and the
                // placement control made four red marks competing.
                .buttonStyle(.lampSecondary)
                .controlSize(.small)
                .disabled(selectedVerses.isEmpty)
            }
            .padding(.top, 8)
        } label: {
            Label("Choose Scripture", systemImage: "quote.opening")
                .font(.callout.weight(.medium))
        }
        .disclosureGroupStyle(LampDisclosureStyle())
        .onAppear { chooseDefaultTranslationIfNeeded() }
        .onChange(of: model.translations.map(\.id)) { _, _ in
            chooseDefaultTranslationIfNeeded()
        }
        .onChange(of: translationID) { oldValue, newValue in
            guard oldValue != newValue else { return }
            books = []
            verses = []
            bookNumber = 0
            chapterNumber = 1
            startVerse = 1
            endVerse = 1
        }
        .onChange(of: bookNumber) { oldValue, newValue in
            guard oldValue != newValue else { return }
            chapterNumber = 1
            startVerse = 1
            endVerse = 1
            verses = []
        }
        .onChange(of: chapterNumber) { oldValue, newValue in
            guard oldValue != newValue else { return }
            startVerse = 1
            endVerse = 1
            verses = []
        }
        .onChange(of: startVerse) { _, newValue in
            if endVerse < newValue { endVerse = newValue }
        }
        .task(id: translationID) { await loadBooks() }
        .task(id: chapterLoadID) { await loadChapter() }
    }

    private var selectedBook: LampTranslationBook? {
        books.first { $0.id == bookNumber }
    }

    private var selectedVerses: [LampVerse] {
        verses.filter { $0.number >= startVerse && $0.number <= endVerse }
    }

    private var chapterLoadID: String {
        "\(translationID):\(bookNumber):\(chapterNumber):\(books.count)"
    }

    private func chooseDefaultTranslationIfNeeded() {
        // A slide names its translation as it was written, so resolve before
        // judging it missing. Judged exactly, a block saved in "ESVs" was
        // replaced by whatever the reader happened to be in, and the
        // translation-changed handler then reset the book, chapter and verses
        // — so applying the picker could overwrite the quotation.
        if !translationID.isEmpty,
           let held = LampTranslationID.held(translationID, among: model.installedTranslationIDs) {
            if held != translationID { translationID = held }
            return
        }
        translationID = model.selectedTranslationID ?? model.translations.first?.id ?? ""
    }

    @MainActor
    private func loadBooks() async {
        guard !translationID.isEmpty else {
            books = []
            return
        }
        let requestedTranslationID = translationID
        isLoadingBooks = true
        errorMessage = nil
        do {
            let loaded = try await model.library.translationBooks(moduleID: requestedTranslationID)
            guard translationID == requestedTranslationID else { return }
            books = loaded
            if !loaded.contains(where: { $0.id == bookNumber }) {
                bookNumber = loaded.first?.id ?? 0
            }
            if let selectedBook {
                chapterNumber = min(max(chapterNumber, 1), selectedBook.chapterCount)
            }
        } catch {
            guard translationID == requestedTranslationID else { return }
            books = []
            errorMessage = error.localizedDescription
        }
        if translationID == requestedTranslationID { isLoadingBooks = false }
    }

    @MainActor
    private func loadChapter() async {
        guard !translationID.isEmpty, bookNumber > 0, selectedBook != nil else {
            verses = []
            return
        }
        let requestedLoadID = chapterLoadID
        isLoadingChapter = true
        errorMessage = nil
        do {
            let loaded = try await model.library.chapter(
                moduleID: translationID,
                bookNumber: bookNumber,
                chapterNumber: chapterNumber
            )
            guard chapterLoadID == requestedLoadID else { return }
            verses = loaded.verses
            let verseNumbers = Set(loaded.verses.map(\.number))
            if !verseNumbers.contains(startVerse) {
                startVerse = loaded.verses.first?.number ?? 1
            }
            if !verseNumbers.contains(endVerse) || endVerse < startVerse {
                endVerse = startVerse
            }
        } catch {
            guard chapterLoadID == requestedLoadID else { return }
            verses = []
            errorMessage = error.localizedDescription
        }
        if chapterLoadID == requestedLoadID { isLoadingChapter = false }
    }

    private func applyPassage() {
        guard let selectedBook, !selectedVerses.isEmpty else { return }
        let reference = LampPresentationScriptureReference(
            translationID: translationID,
            bookNumber: bookNumber,
            chapterNumber: chapterNumber,
            startVerse: startVerse,
            endVerse: endVerse
        )
        // A slide's scripture reference names its translation as it was
        // written, so an older deck's "ESVs" is resolved to what is held.
        let heldID = LampTranslationID.held(translationID, among: model.installedTranslationIDs)
            ?? translationID
        let translation = model.translations.first { $0.id == heldID }
        let translationName = translation?.abbreviation ?? translation?.name ?? translationID
        let verseRange = startVerse == endVerse
            ? startVerse.formatted()
            : "\(startVerse.formatted())–\(endVerse.formatted())"

        block.scriptureReference = reference
        block.text = selectedVerses.map(\.text).joined(separator: " ")
        updateCitation("\(selectedBook.name) \(chapterNumber):\(verseRange) (\(translationName))")
    }
}

/// Every font family on this Mac, listed once for the app and off the main
/// thread: the first ask costs tens of milliseconds, for a menu few open.
private enum PresentationTypefaces {
    static let families: [String] = (CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? [])
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

/// One section of Slide Studio's inspector: a heading, then its controls,
/// flat on the inspector's ground. Sections are parted by hairlines rather
/// than each boxed: cards inside a column of cards read as fragments.
private struct StudioInspectorSection<Content: View>: View {
    let title: String?
    let content: Content

    init(_ title: String?, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title)
                    .lampSectionHeading()
            }
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A labelled row whose label sits in a column shared by every row, so the
/// controls line up down the inspector as a form's do.
struct StudioInspectorRow<Content: View>: View {
    static var labelWidth: CGFloat { 66 }
    let label: String
    let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.callout)
                .foregroundStyle(Color.lampSecondaryText)
                .frame(width: Self.labelWidth, alignment: .trailing)
                .accessibilityHidden(label.isEmpty)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A label over its field, for the inspector's longer entries, where a label
/// column beside them took width the text needed.
private struct StudioStackedField<Content: View>: View {
    let label: String
    let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.callout)
                .foregroundStyle(Color.lampSecondaryText)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The picture an image block places, small, from the library's copy.
///
/// Read once per file as a thumbnail, off the main thread: the pictures
/// behind slides are paintings at full resolution, and decoding one whole on
/// every redraw of the inspector would stall typing beside it.
private struct StudioImageThumbnail: View {
    let url: URL?
    /// Set when there is a file named that cannot be read.
    @Binding var isMissing: Bool
    @State private var image: CGImage?

    var body: some View {
        RoundedRectangle(cornerRadius: LampMetrics.tileRadius, style: .continuous)
            .fill(Color.lampTileFill)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(Color.lampSecondaryText)
                }
            }
            .frame(width: 84, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: LampMetrics.tileRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LampMetrics.tileRadius, style: .continuous)
                    .strokeBorder(Color.lampCardStroke)
            }
            .accessibilityHidden(true)
            .task(id: url) {
                guard let url else {
                    image = nil
                    isMissing = false
                    return
                }
                // Missing means no file there; one ImageIO cannot read (an
                // SVG, which the slide draws through NSImage) is drawn that
                // way here too.
                let (thumbnail, exists) = await Task.detached(priority: .utility) { () -> (CGImage?, Bool) in
                    guard FileManager.default.fileExists(atPath: url.path) else { return (nil, false) }
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 240,
                    ]
                    if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                       let made = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                        return (made, true)
                    }
                    var rect = CGRect(x: 0, y: 0, width: 240, height: 160)
                    return (NSImage(contentsOf: url)?.cgImage(forProposedRect: &rect, context: nil, hints: nil), true)
                }.value
                guard !Task.isCancelled else { return }
                image = thumbnail
                isMissing = !exists
            }
    }
}

/// A small set of choices drawn as tiles with a picture each, the chosen one
/// outlined. In the text's colour rather than the accent: the window keeps
/// red for Play and the selected slide.
private struct StudioChoiceTiles<Value: Hashable>: View {
    struct Choice: Identifiable {
        let value: Value
        let title: String
        let systemImage: String
        var id: String { title }
    }

    @Binding var selection: Value
    let choices: [Choice]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(choices) { choice in
                let isChosen = choice.value == selection
                Button {
                    selection = choice.value
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: choice.systemImage)
                            .font(.system(size: 15, weight: .regular))
                        Text(choice.title)
                            .font(.caption)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.lampSecondaryText))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        isChosen ? Color.lampTileFill : Color.clear,
                        in: RoundedRectangle(cornerRadius: LampMetrics.tileRadius, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: LampMetrics.tileRadius, style: .continuous)
                            .strokeBorder(
                                isChosen ? Color.primary.opacity(0.55) : Color.lampCardStroke,
                                lineWidth: isChosen ? 1.5 : 1
                            )
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }
}

/// The slide layouts as small drawings of the slide each makes — a title
/// bar, lines of body, a picture, two columns — chosen by look, as Keynote
/// shows its layouts. The chosen one is outlined in the text colour; the
/// window keeps its accent for Play and the selected slide.
private struct StudioLayoutPicker: View {
    @Binding var slide: LampPresentationSlide
    @Environment(\.slideStudioEditHistory) private var history

    /// The slide's layout, written as a choice with any form it has none of
    /// dropped in the same write (`StudioFormEdit.layout`).
    private var selection: Binding<LampPresentationSlideLayout> {
        StudioFormEdit.layout($slide, history: history)
    }

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 8, alignment: .top),
        count: 4
    )

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            ForEach(LampPresentationSlideLayout.allCases) { layout in
                let isChosen = layout == slide.layout
                Button {
                    selection.wrappedValue = layout
                } label: {
                    VStack(spacing: 4) {
                        LayoutSketch(layout: layout)
                            .padding(6)
                            .aspectRatio(16 / 10, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                            .background(
                                Color(nsColor: .textBackgroundColor),
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(
                                        isChosen ? Color.primary.opacity(0.7) : Color.lampCardStroke,
                                        lineWidth: isChosen ? 2 : 1
                                    )
                            }
                        Text(layout.displayName)
                            .font(.system(size: 10.5, weight: isChosen ? .semibold : .regular))
                            .foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.lampSecondaryText))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(layout.displayName)
                .accessibilityLabel(layout.displayName)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Layout")
    }
}

/// A schematic of one layout, in the text colour at low strength.
private struct LayoutSketch: View {
    let layout: LampPresentationSlideLayout

    private var ink: Color { Color.primary.opacity(0.45) }
    private var faint: Color { Color.primary.opacity(0.22) }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            switch layout {
            case .title:
                VStack(spacing: height * 0.1) {
                    bar(width * 0.7, height * 0.16, ink)
                    bar(width * 0.4, height * 0.08, faint)
                }
                .frame(width: width, height: height)
            case .titleAndBody:
                VStack(alignment: .leading, spacing: height * 0.09) {
                    bar(width * 0.6, height * 0.13, ink)
                    lines(width, height, count: 3)
                }
                .frame(width: width, height: height, alignment: .topLeading)
            case .scripture:
                VStack(spacing: height * 0.09) {
                    Image(systemName: "quote.opening")
                        .font(.system(size: height * 0.24, weight: .bold))
                        .foregroundStyle(ink)
                    lines(width, height, count: 2, centred: true)
                }
                .frame(width: width, height: height)
            case .quotation:
                HStack(spacing: width * 0.06) {
                    Rectangle().fill(ink).frame(width: max(1.5, width * 0.03))
                    lines(width * 0.8, height, count: 3)
                }
                .frame(width: width, height: height * 0.6)
                .frame(width: width, height: height)
            case .twoColumn:
                VStack(alignment: .leading, spacing: height * 0.1) {
                    bar(width * 0.5, height * 0.12, ink)
                    HStack(alignment: .top, spacing: width * 0.08) {
                        lines(width * 0.46, height, count: 3)
                        lines(width * 0.46, height, count: 3)
                    }
                }
                .frame(width: width, height: height, alignment: .topLeading)
            case .image:
                HStack(spacing: width * 0.07) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(faint)
                        .overlay {
                            Image(systemName: "photo")
                                .font(.system(size: height * 0.28))
                                .foregroundStyle(ink)
                        }
                        .frame(width: width * 0.52)
                    lines(width * 0.4, height, count: 3)
                }
                .frame(width: width, height: height)
            case .closing:
                VStack(spacing: height * 0.12) {
                    bar(width * 0.45, height * 0.14, ink)
                    bar(width * 0.25, height * 0.06, faint)
                }
                .frame(width: width, height: height)
            case .blank:
                Color.clear
            }
        }
    }

    private func bar(_ width: CGFloat, _ height: CGFloat, _ color: Color) -> some View {
        RoundedRectangle(cornerRadius: height / 2)
            .fill(color)
            .frame(width: width, height: max(1.5, height))
    }

    private func lines(_ width: CGFloat, _ height: CGFloat, count: Int, centred: Bool = false) -> some View {
        VStack(alignment: centred ? .center : .leading, spacing: height * 0.08) {
            ForEach(0..<count, id: \.self) { index in
                bar(index == count - 1 ? width * 0.62 : width, height * 0.07, faint)
            }
        }
    }
}

/// A map's places as Lamp finds them, each line marked found, unsure, or not
/// found, so a name that will not draw is caught here and not in front of a
/// room; and whether the places are joined as a route.
private struct StudioMapControls: View {
    @Binding var block: LampPresentationBlock

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Join the places as a route", isOn: Binding(
                get: { block.map?.route == true },
                set: { block.map = $0 ? LampPresentationMapOptions(route: true) : nil }
            ))
            .tint(Color.lampAccentMuted)
            .help("A line from each place to the next, in the order written, as for a journey")
            ForEach(Array(block.mapStops.enumerated()), id: \.offset) { _, stop in
                Label {
                    Text(Self.describe(stop))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: Self.symbol(stop))
                        .foregroundStyle(stop.place.map { $0.isUncertain ? Color.lampSecondaryText : Color.lampAccentMuted } ?? .orange)
                }
                .font(.caption)
                .foregroundStyle(Color.lampSecondaryText)
            }
            Text("Places from OpenBible.info, land from Natural Earth; both are credited on the map. Coastlines are today's.")
                .font(.caption2)
                .foregroundStyle(Color.lampSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func symbol(_ stop: LampMapStop) -> String {
        switch stop.match {
        case .place(let place): place.isUncertain ? "questionmark.circle" : "mappin.circle.fill"
        case .ambiguous, .unknown: "exclamationmark.triangle.fill"
        }
    }

    private static func describe(_ stop: LampMapStop) -> String {
        switch stop.match {
        case .place(let place):
            let named = stop.label == place.name ? place.name : "\(stop.label) (\(place.name))"
            return place.isUncertain
                ? "\(named): an uncertain site, \(place.confidence / 10)% sure; drawn as an open ring"
                : "\(named), \(place.firstVerse)"
        case .ambiguous(let places):
            let named = places.prefix(4).map { "\($0.name) (\($0.firstVerse))" }.joined(separator: ", ")
            return "\(stop.name) could be \(named); write one of these"
        case .unknown:
            return "\(stop.name) is not a place Lamp knows, so it is left off"
        }
    }
}

/// A timeline too long for one slide, shown whole, then a few events at a
/// time along the stretch chosen, then whole again with that stretch marked.
/// Says how many clicks that takes, since the presenter has to know.
private struct StudioTimelineZoomControls: View {
    @Binding var block: LampPresentationBlock

    var body: some View {
        let count = block.listItemRuns.count
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Zoom in a few events at a time", isOn: Binding(
                get: { block.zoom != nil },
                set: { block.zoom = $0 ? LampPresentationTimelineZoom() : nil }
            ))
            .tint(Color.lampAccentMuted)
            .help("Starts with the whole timeline; each click moves in and along it, then back out")
            if let zoom = block.zoom {
                let spans = LampPresentationTimelineZoom.spans
                let span = min(max(zoom.span, spans.lowerBound), spans.upperBound)
                Stepper(value: Binding(
                    get: { span },
                    set: { block.zoom?.span = $0 }
                ), in: spans) {
                    Text("\(span) events in view")
                }
                .controlSize(.small)
                if count > 1 {
                    // The stretch as stored, held to the events, whether or
                    // not there are yet enough events to zoom.
                    let from = min(max(zoom.from ?? 1, 1), count)
                    let through = max(min(max(zoom.through ?? count, 1), count), from)
                    VStack(alignment: .leading, spacing: 4) {
                        Stepper(value: Binding(
                            get: { from },
                            set: { value in
                                block.zoom?.from = value == 1 ? nil : value
                                if let through = block.zoom?.through, through < value { block.zoom?.through = value }
                            }
                        ), in: 1...count) {
                            Text("Explore from event \(from)")
                        }
                        Stepper(value: Binding(
                            get: { through },
                            set: { value in
                                block.zoom?.through = value == count ? nil : value
                                if let from = block.zoom?.from, from > value { block.zoom?.from = value }
                            }
                        ), in: 1...count) {
                            Text("through event \(through)")
                        }
                    }
                    .controlSize(.small)
                }
                Text(Self.summary(block, count: count, span: span))
                    .font(.caption)
                    .foregroundStyle(Color.lampSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func summary(_ block: LampPresentationBlock, count: Int, span: Int) -> String {
        guard count > span else {
            return "A view of \(span) shows all \(count) events, so the timeline is drawn whole. "
                + "Add events, or show fewer at a time."
        }
        // Read as a slide that draws figures would, since that is where the
        // zoom is drawn; elsewhere the timeline is a list.
        let moves = max(block.timelineViews(on: .titleAndBody).count - 2, 0)
        guard moves > 0 else { return "Only a timeline zooms." }
        let along = moves == 1 ? "one click zooms in" : "\(moves) clicks zoom in and move along"
        return "Starts whole; \(along), and one more zooms back out with the stretch explored marked."
    }
}

/// Whether a slide brings its content in a part at a time while presenting,
/// and whether its emphasised words light up last. Says how many clicks that
/// makes, since that is what the presenter has to remember.
private struct StudioRevealControls: View {
    @Binding var slide: LampPresentationSlide

    var body: some View {
        let plan = slide.revealPlan
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Reveal one part at a time", isOn: Binding(
                get: { slide.reveal == .stepwise },
                set: { slide.reveal = $0 ? .stepwise : nil }
            ))
            .tint(Color.lampAccentMuted)
            .help("Each passage, list item or column fades in on a click")
            Toggle("Light up emphasis last", isOn: Binding(
                get: { slide.revealsEmphasis == true },
                set: { slide.revealsEmphasis = $0 ? true : nil }
            ))
            .tint(Color.lampAccentMuted)
            .help("Emphasised words take their colour on a click of their own")
            if slide.reveal == .stepwise || slide.revealsEmphasis == true {
                Text(Self.summary(plan))
                    .font(.caption)
                    .foregroundStyle(Color.lampSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static func summary(_ plan: LampPresentationRevealPlan) -> String {
        // A zoomed timeline's moves are steps too, but not parts arriving;
        // its own controls count those.
        let moves = plan.units.flatMap { $0 }.filter {
            if case .view(_, let index) = $0 { index > 0 } else { false }
        }.count
        let parts = max(plan.units.count - 1 - moves, 0)
        let rest = parts == 1 ? "one click brings in the rest" : "\(parts) clicks bring in the rest"
        switch (parts > 0, plan.emphasisStep) {
        case (true, true): return "Arrives with its first part; \(rest), then one more lights the emphasis."
        case (true, false): return "Arrives with its first part; \(rest)."
        case (false, true): return "Arrives whole; one click lights the emphasised words."
        case (false, false): return "Nothing here to bring in a part at a time, and no emphasis to light, so the slide arrives whole."
        }
    }
}

/// A slide's own ground: the theme's, the theme's accent or its words' colour
/// (a slide set apart, such as a section break), or any colour. Lamp sets the
/// words in whichever of the theme's colours reads on it, so there is nothing
/// else to choose.
private struct StudioSlideBackground: View {
    @Binding var slide: LampPresentationSlide
    let theme: LampPresentationTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                swatch(nil, name: "Theme")
                swatch(theme.accentColor, name: "Accent")
                swatch(theme.foregroundColor, name: "Inverse")
                ColorPicker(
                    "Other colour",
                    selection: Binding(
                        get: { Color(slideHex: slide.backgroundColor ?? theme.backgroundColor) },
                        set: { slide.backgroundColor = $0.slideHex }
                    ),
                    supportsOpacity: false
                )
                .labelsHidden()
                .help("Any colour; the words take whichever of the theme’s colours reads on it")
            }
            if let ground = slide.backgroundColor,
               let ink = theme.ink(on: ground), ink.contrast < 4.5 {
                Text("The words are hard to read on this colour. Choose a lighter or darker one.")
                    .font(.caption)
                    .foregroundStyle(Color.lampSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func swatch(_ hex: String?, name: String) -> some View {
        let isChosen = slide.backgroundColor?.uppercased() == hex?.uppercased()
        let shown = hex ?? theme.backgroundColor
        return Button {
            slide.backgroundColor = hex
        } label: {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(slideHex: shown))
                    .frame(width: 34, height: 22)
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(
                                isChosen ? Color.primary.opacity(0.7) : Color.lampCardStroke,
                                lineWidth: isChosen ? 2 : 1
                            )
                    }
                Text(name)
                    .font(.caption2.weight(isChosen ? .semibold : .regular))
                    .foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.lampSecondaryText))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) background")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

extension Color {
    init(slideHex: String) {
        let color = LampPresentationColor(hex: slideHex) ?? LampPresentationColor(red: 0, green: 0, blue: 0)
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue)
    }

    /// `#RRGGBB` in sRGB, as a deck stores a colour.
    var slideHex: String? {
        guard let srgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        func channel(_ value: CGFloat) -> String {
            String(format: "%02X", Int((min(max(value, 0), 1) * 255).rounded()))
        }
        return "#" + channel(srgb.redComponent) + channel(srgb.greenComponent) + channel(srgb.blueComponent)
    }
}

/// Where a picture's subject is, set by clicking it: the slide's crop keeps
/// that point in view (`LampPresentationFocus`). A ring marks it.
private struct StudioFocusPicker: View {
    let url: URL?
    @Binding var focus: LampPresentationFocus?
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                // The overlay is on the fitted picture itself, before the
                // frame that caps its height: after it, the margins either
                // side of a narrow picture counted as picture and every click
                // was stored a little off.
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay {
                        GeometryReader { proxy in
                            let shown = focus ?? .centre
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                                    focus = Self.focus(at: drag.location, in: proxy.size)
                                })
                            Circle()
                                .fill(Color.black.opacity(0.3))
                                .overlay { Circle().strokeBorder(Color.white, lineWidth: 2) }
                                .frame(width: 16, height: 16)
                                .position(x: shown.x * proxy.size.width, y: shown.y * proxy.size.height)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(maxHeight: 150)
                    .accessibilityLabel("Picture focus")
                    .accessibilityValue(focus.map { "\(Int($0.x * 100))% across, \(Int($0.y * 100))% down" } ?? "Centre")
            }
            HStack {
                Text("Click where the subject is; the crop keeps it in view.")
                    .font(.caption)
                    .foregroundStyle(Color.lampSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("Centre") { focus = nil }
                    .buttonStyle(.lampSecondary)
                    .controlSize(.small)
                    .disabled(focus == nil)
            }
        }
        // Read again when the file changes as well as when the path does: a
        // reimported deck can replace a picture under the same name, and
        // focus clicked on the old one would be saved against the new.
        .task(id: PictureIdentity(url: url, modified: url.flatMap(LampFileModification.date(of:)))) {
            image = url.flatMap(NSImage.init(contentsOf:))
        }
    }

    private struct PictureIdentity: Equatable {
        let url: URL?
        let modified: Date?
    }

    /// The point clicked, as fractions of the picture, held inside it and
    /// rounded to a hundredth so a drag does not write noise into the deck.
    private static func focus(at point: CGPoint, in size: CGSize) -> LampPresentationFocus {
        func fraction(_ value: CGFloat, _ length: CGFloat) -> Double {
            guard length > 0 else { return 0.5 }
            return (Double(min(max(value / length, 0), 1)) * 100).rounded() / 100
        }
        return LampPresentationFocus(x: fraction(point.x, size.width), y: fraction(point.y, size.height))
    }
}

/// A layout's forms, where it has any: a title slide as a statement or a
/// word, columns that mark where they differ. Kept beside the layout rather
/// than as layouts of their own, so an older Lamp draws the plain layout.
/// Slide Studio's edits of a slide's layout and form, each one write, made
/// as a choice and so a step of its own to undo however soon it follows
/// another edit, such as typing in the notes. A comparison's mode
/// (`compare`, core record 0105), which Studio doesn't offer yet, goes with
/// the comparison, or it would be saved behind no control and warned of
/// with no way to clear it.
enum StudioFormEdit {
    /// `slide` in the form `variant`, and without a comparison's mode unless
    /// the form is a comparison. The one place Studio writes a slide's
    /// `variant`, so no edit of the form can leave `compare` behind (Codex,
    /// rounds 1 to 3 on item 3).
    static func setting(_ variant: LampPresentationSlideVariant?, on slide: LampPresentationSlide) -> LampPresentationSlide {
        var edited = slide
        edited.variant = variant
        if variant != .comparison { edited.compare = nil }
        return edited
    }

    /// `slide` with its columns' differences marked, or not.
    static func marking(_ marks: Bool, on slide: LampPresentationSlide) -> LampPresentationSlide {
        setting(marks ? .comparison : nil, on: slide)
    }

    /// The "Mark where the columns differ" checkbox: a choice, so a step of
    /// its own to undo however soon it follows another edit, such as typing
    /// in the notes (Codex, round 1 on item 3).
    static func marks(
        _ slide: Binding<LampPresentationSlide>, history: LampDeckEditHistory?
    ) -> Binding<Bool> {
        Binding(
            get: { slide.wrappedValue.drawnVariant == .comparison },
            set: { SlideStudioUndo.write(marking($0, on: slide.wrappedValue), to: slide, as: .choice, history: history) }
        )
    }

    /// `slide` in `layout`, without a form `layout` has none of, and a
    /// comparison's mode with it: dropped in the layout's own write, so in
    /// its own step to undo (Codex, round 2 on item 3).
    static func choosing(_ layout: LampPresentationSlideLayout, for slide: LampPresentationSlide) -> LampPresentationSlide {
        var edited = slide
        edited.layout = layout
        if let variant = edited.variant, variant != .none, !variant.layouts.contains(layout) {
            edited = setting(nil, on: edited)
        }
        return edited
    }

    /// The layout picker's selection: each pick a choice.
    static func layout(
        _ slide: Binding<LampPresentationSlide>, history: LampDeckEditHistory?
    ) -> Binding<LampPresentationSlideLayout> {
        Binding(
            get: { slide.wrappedValue.layout },
            set: { SlideStudioUndo.write(choosing($0, for: slide.wrappedValue), to: slide, as: .choice, history: history) }
        )
    }

    /// The title or closing slide's Form: each pick a choice.
    static func form(
        _ slide: Binding<LampPresentationSlide>, history: LampDeckEditHistory?
    ) -> Binding<LampPresentationSlideVariant?> {
        Binding(
            get: { slide.wrappedValue.drawnVariant == .none ? nil : slide.wrappedValue.drawnVariant },
            set: { SlideStudioUndo.write(setting($0, on: slide.wrappedValue), to: slide, as: .choice, history: history) }
        )
    }
}

private struct StudioVariantControl: View {
    @Binding var slide: LampPresentationSlide
    @Environment(\.slideStudioEditHistory) private var history

    /// A form the new layout has none of is dropped by the layout's own
    /// write (`StudioFormEdit.choosing`).
    var body: some View {
        controls
    }

    @ViewBuilder
    private var controls: some View {
        switch slide.layout {
        case .title, .closing:
            VStack(alignment: .leading, spacing: 6) {
                LampSegmentedPicker(
                    "Form",
                    selection: StudioFormEdit.form($slide, history: history),
                    items: [.init(id: nil, title: "Title")]
                        + [LampPresentationSlideVariant.statement, .word]
                            .map { .init(id: Optional($0), title: $0.displayName) }
                )
                .controlSize(.small)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(Color.lampSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .twoColumn:
            Toggle("Mark where the columns differ", isOn: StudioFormEdit.marks($slide, history: history))
            .tint(Color.lampAccentMuted)
            .help("Words one column has and the others do not are drawn in the accent: for translations of one passage, or two accounts of one event")
        default:
            EmptyView()
        }
    }

    private var caption: String {
        switch slide.drawnVariant {
        case .statement: "The heading as large as the slide allows."
        case .word: "The heading is the word; a subtitle its transliteration, a body line its gloss."
        default: "A heading with a line beneath it."
        }
    }
}

/// A clip's start or end, typed as minutes:seconds. What is typed is kept
/// as typed, and read only on Return or on leaving the field, so "1:30" is
/// not turned into "0:01" at its first keystroke; and only when it was
/// typed, so a time is never changed by being looked at. Something that does
/// not read as a time puts the last good one back; an empty field is none.
/// Nothing is written as the field goes away: the block may be gone with it.
private struct StudioClipTimeField: View {
    let title: String
    @Binding var seconds: Double?
    @State private var text = ""
    @State private var isEditing = false
    @State private var typed = false

    var body: some View {
        TextField(title, text: $text, onEditingChanged: { editing in
            isEditing = editing
            if !editing { commit() }
        })
        .onSubmit(commit)
        .onAppear { text = LampSlideBlockEditor.clipTime(seconds) }
        .onChange(of: text) { _, _ in if isEditing { typed = true } }
        .onChange(of: seconds) { _, value in
            if !isEditing { text = LampSlideBlockEditor.clipTime(value) }
        }
    }

    private func commit() {
        guard typed else { return }
        typed = false
        let entry = text.trimmingCharacters(in: .whitespaces)
        if entry.isEmpty {
            seconds = nil
        } else if let value = LampSlideBlockEditor.clipSeconds(entry) {
            seconds = value
        }
        text = LampSlideBlockEditor.clipTime(seconds)
    }
}

/// A design's settings in Studio (the slide design layer plan's item 10):
/// a control for each the page offers but a picture, each change asking
/// for a drawing, which is written into the deck when it lands (core record
/// 0133). Shown as asked while a drawing is in flight, else as the deck
/// holds them. A design whose page is in a writing's workspace not on this
/// Mac gets one sentence saying so, and nothing to change or draw.
private struct StudioDesignSettings: View {
    let slide: LampPresentationSlide
    let deck: LampPresentationDeck
    let designer: LampStudioDesigner
    @State private var drag = UUID().uuidString
    /// Where the page is drawn from, looked for as the slide's page or
    /// writing changes, not on every redraw of the view, by the key it was
    /// looked for under: another slide's is not this one's.
    @State private var found: (key: String, source: LampStudioPage)?

    private var key: String { LampStudioDesigner.schemaKey(page: page, writingID: deck.writingID) }
    private var source: LampStudioPage? { found?.key == key ? found?.source : nil }

    private var page: String { slide.design?.page ?? "" }

    private var settings: [String: LampPresentationSlideDesign.Setting] {
        designer.pendingSettings(for: slide) ?? slide.design?.settings ?? [:]
    }

    private func request(
        _ settings: [String: LampPresentationSlideDesign.Setting], writes: Bool = true,
        interaction: LampDeckEditHistory.Interaction? = nil
    ) -> LampStudioDesigner.Request {
        let (theme, size) = LampDesignTool.theme(of: slide, in: deck)
        return .init(
            deckID: deck.id, slideID: slide.id, page: page, settings: settings, theme: theme, size: size,
            design: slide.design, writes: writes, interaction: interaction, writingID: deck.writingID
        )
    }

    private func set(_ name: String, _ value: LampPresentationSlideDesign.Setting, as interaction: LampDeckEditHistory.Interaction) {
        var edited = settings
        edited[name] = value
        designer.ask(request(edited, interaction: interaction))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .notHere(let absence)? = source {
                Text(absence.sentence)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                settingsControls
            }
        }
        // The page's controls, from a drawing that writes nothing: a page's
        // own in each writing's workspace, and only where it is here.
        // Looked for again after each drawing, as one Redraw Designs makes of
        // a page put back since (Codex, round 1 on item 10's eighth commit).
        .task(id: "\(key)\u{0}\(designer.drawn)") {
            let source = designer.source(of: page, writingID: deck.writingID)
            found = (key, source)
            if source.isDrawable, designer.schema(for: page, writingID: deck.writingID) == nil {
                designer.ask(request(slide.design?.settings ?? [:], writes: false))
            }
        }
    }

    /// Draws the design again, and looks for its page again: one gone
    /// since it was last looked for is said, not left behind a button that
    /// does nothing (Codex, round 2 on item 10's eighth commit).
    private func drawAgain() {
        designer.drawAgain(slide, in: deck)
        found = (key, designer.source(of: page, writingID: deck.writingID))
    }

    @ViewBuilder
    private var settingsControls: some View {
        if let schema = designer.schema(for: page, writingID: deck.writingID) {
            let shown = schema.filter { $0.kind != .picture }
            if shown.isEmpty {
                Text("This design has no settings to change.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(shown, id: \.name) { setting in
                // The control shows the value asked; beside it, that its
                // drawing is on the way.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    control(setting)
                    if let pending = designer.pendingSettings(for: slide),
                       pending[setting.name] != slide.design?.settings?[setting.name] {
                        ProgressView().controlSize(.mini).help("Drawing the design")
                    }
                }
            }
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Reading the design’s settings…").font(.callout).foregroundStyle(.secondary)
            }
        }
        if designer.isDrawing(slide.id) {
            Text("Drawing the design…").font(.caption).foregroundStyle(.secondary)
        } else if designer.offersDrawAgain(slide, in: deck) {
            // Gone from the library, as another Mac's prune may take it
            // whatever this Mac holds: the slide draws its ground meanwhile.
            HStack(spacing: 8) {
                Text("This design’s picture is missing.").font(.caption).foregroundStyle(.secondary)
                Button("Draw Again") { drawAgain() }
                    .controlSize(.small)
            }
        } else if designer.isStale(slide, in: deck) {
            // Its page drew otherwise when last drawn here, as after an edit
            // to the page outside Studio: said, and drawn again only when the
            // author asks.
            HStack(spacing: 8) {
                Text("This design’s picture is no longer what its page draws.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Draw Again") { drawAgain() }
                    .controlSize(.small)
            }
        }
        if let failure = designer.failures[slide.id] {
            Text(failure).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The setting as the page reads it, and so as it drew it: a stored
    /// `"3"` is the count 3 (`LampDesignRenderer.Setting.applied`).
    private func current(_ setting: LampDesignRenderer.Setting) -> LampPresentationSlideDesign.Setting? {
        let given = settings[setting.name].flatMap { LampDesignTool.pageValues(of: ["v": $0])["v"] }
        return setting.applied(given).flatMap { LampDesignTool.designSettings(of: ["v": $0])["v"] }
    }

    private func number(_ setting: LampDesignRenderer.Setting) -> Double {
        if case .number(let value)? = current(setting) { return value }
        return setting.min ?? 0
    }

    @ViewBuilder
    private func control(_ setting: LampDesignRenderer.Setting) -> some View {
        let label = setting.label ?? setting.name
        let low = setting.min ?? 0, high = max(setting.max ?? 100, setting.min ?? 0)
        switch setting.kind {
        case .toggle:
            Toggle(label, isOn: Binding(
                get: { if case .bool(let on)? = current(setting) { on } else { false } },
                set: { set(setting.name, .bool($0), as: .choice) }
            ))
            .tint(Color.lampAccentMuted)
        case .count:
            // Shown as drawn, within the page's bounds: a stored count past
            // them is no number to show (Codex, on item 10's fifth commit).
            let shown = min(max(number(setting), low), high)
            Stepper(value: Binding(
                get: { shown },
                set: { set(setting.name, .number($0.rounded()), as: .choice) }
            ), in: low...high, step: max(setting.step ?? 1, 1)) {
                Text("\(label): \(LampStudioDesign.countText(shown))")
            }
        case .amount:
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.callout)
                Slider(value: Binding(
                    get: { min(max(number(setting), low), high) },
                    set: { set(setting.name, .number($0), as: .gesture(drag)) }
                ), in: low...high) { editing in
                    // A drag is one step of undo: its drawings share it.
                    if editing { drag = UUID().uuidString }
                }
            }
        case .choice:
            Picker(label, selection: Binding(
                get: { if case .text(let text)? = current(setting) { text } else { setting.choices?.first ?? "" } },
                set: { set(setting.name, .text($0), as: .choice) }
            )) {
                ForEach(setting.choices ?? [], id: \.self) { Text($0).tag($0) }
            }
        case .picture:
            EmptyView()
        }
    }
}

/// Timings of Studio's design edits, for measuring them in the app: each
/// written to the file `LAMP_STUDIO_TIMING` names, where it names one.
enum LampStudioDesignTiming {
    static func note(_ timing: Duration, edited slideID: String) {
        guard let path = ProcessInfo.processInfo.environment["LAMP_STUDIO_TIMING"] else { return }
        let seconds = Double(timing.components.seconds) + Double(timing.components.attoseconds) / 1e18
        let line = "\(Date().timeIntervalSince1970) \(slideID) \(String(format: "%.4f", seconds))\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: URL(fileURLWithPath: path))
        }
    }
}

/// The kit's templates, each drawn small in the deck's look, in memory:
/// one chosen is drawn whole and inserted (core record 0139).
private struct StudioGallery: View {
    let deck: LampPresentationDeck
    let designer: LampStudioDesigner
    let inserting: String?
    let insert: (LampStudioGallery.Template) -> Void
    @State private var tiles: [String: CGImage] = [:]
    /// The templates whose tile couldn't be drawn: said so, and still
    /// offered (Codex, round 8 on item 10's seventh commit).
    @State private var untiled: Set<String> = []

    private struct LookKey: Equatable {
        let theme: LampPresentationTheme
        let aspect: LampPresentationAspectRatio
    }

    private var look: LampStudioLook { LampStudioLook(of: LampPresentationSlide(layout: .blank), in: deck) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a Design").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(168), spacing: 10), count: 3), spacing: 10) {
                ForEach(LampStudioGallery.templates, id: \.name) { template in
                    Button { insert(template) } label: {
                        VStack(spacing: 5) {
                            ZStack {
                                Color.lampCardStroke.opacity(0.2)
                                if let tile = tiles[template.name] {
                                    Image(decorative: tile, scale: 1).resizable().aspectRatio(contentMode: .fit)
                                } else if untiled.contains(template.name) {
                                    Text("No preview").font(.caption2).foregroundStyle(.secondary)
                                } else {
                                    ProgressView().controlSize(.small)
                                }
                                if inserting == template.name {
                                    Color.black.opacity(0.35)
                                    ProgressView().controlSize(.small)
                                }
                            }
                            .aspectRatio(deck.aspectRatio.ratio, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.lampCardStroke)
                            }
                            Text(template.title).font(.caption)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(inserting != nil)
                    .help("Add a \(template.title) slide after this one")
                }
            }
        }
        .padding(14)
        // Drawn one after another in the deck's look; another look draws
        // them again.
        .task(id: LookKey(theme: deck.theme, aspect: deck.aspectRatio)) {
            tiles = [:]
            untiled = []
            let look = look
            for template in LampStudioGallery.templates {
                if let tile = await designer.tile(template.page, in: look) {
                    tiles[template.name] = tile
                } else {
                    untiled.insert(template.name)
                }
            }
        }
    }
}
