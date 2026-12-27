import Foundation
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI
import WebKit

/// What a click on a footnote's marker does while writing.
///
/// The page's own default is `jump`, which is what the phone wants and what
/// read mode has always done. Every editor says which it wants on attach
/// rather than only the one that differs: pages are pooled, so an editor
/// taking a page another has used would otherwise inherit its answer.
enum TipTapFootnoteClicks: String {
    /// The caret goes to the start of the note, where the note is on the page.
    case jump
    /// The note opens in a panel by its marker, to be written in there. A note
    /// that isn't on the page is reported to the host instead.
    case popover
}

/// The selection-dependent state reported by TipTap. Keeping this in Swift lets
/// the native toolbar show which formatting is active without interpreting HTML.
struct TipTapSelectionState: Equatable {
    var bold = false
    var italic = false
    var underline = false
    var strikethrough = false
    var heading = 0
    var blockquote = false
    var bulletList = false
    var orderedList = false
    var link = false
    var table = false
}

enum TipTapTextStyle {
    case paragraph
    case heading1
    case heading2
    case heading3
    case bold
    case italic
    case underline
    case strikethrough
    case quote
    case bullet
    case numberedList
    case indent
    case outdent
}

/// The first hand-off, including the quoted JavaScript argument. Only the
/// exact text it was made from can use it, even if the page waits for a read.
struct TipTapOpening: Sendable {
    let markdown: String
    let argument: String
    let byteCount: Int
    let media: TipTapEditorCoordinator.MediaSource
    let map: [String: String]

    nonisolated init(markdown: String, media: TipTapEditorCoordinator.MediaSource) {
        self.markdown = markdown
        let editor = LampPortableDevotionalMedia.editorMarkdown(from: markdown)
        argument = TipTapEditorCoordinator.javascriptString(editor)
        byteCount = editor.utf8.count
        self.media = media
        map = media.list()
    }
}

/// A native macOS host for the same TipTap bundle used by the iOS devotional
/// editor. Markdown remains the persisted source of truth; the web editor only
/// provides a visual editing surface for it.
struct TipTapEditorView: NSViewRepresentable {
    @Binding var markdownContent: String
    let fontSize: Double
    /// Which media folder this document's relative image and audio links belong
    /// to. A devotional passes its own identifier; a document with no media of
    /// its own passes a scope that simply has no folder.
    let mediaScopeID: String
    /// Which media folder `mediaScopeID` names. Writing is the default
    /// because it had media to itself until notes gained it.
    var mediaScope: LampMediaScope = .devotional
    let libraryRootURL: URL
    let isVisible: Bool
    var mediaReferences: [LampDevotionalMediaReference] = []
    /// Sizes the page to its content instead of the viewport, for hosts that
    /// place the editor inside their own scrolling column rather than giving it
    /// a pane of its own. See `TipTapEditorCoordinator.applyCompactLayout`.
    var compactLayout = false
    /// What the page shows the writing as. A preview passes `.read`.
    var viewMode: TipTapViewMode = .edit
    /// What the empty editor says, when not the bundle's own.
    var placeholder: String?
    /// Whether a single line break is a line break rather than a space. Notes
    /// are plain lines as often as Markdown: typed on the phone, each line is
    /// its own, and read as Markdown they would run together on save.
    var lineBreaks = false
    /// What a click on a footnote's marker does here.
    var footnoteClicks: TipTapFootnoteClicks = .jump
    /// The face the writing is set in, when the host has one: the writing
    /// editor sets its prose as the preview does, so a writer sees the page
    /// their readers will. Nil keeps the bundle's own system sans.
    var proseTypeface: ProseTypeface?
    /// Which document this page is, for an editor that gives each document
    /// a page of its own. With one, the page is read as it is let go, and the
    /// document's next page waits for that read (`PageReleaseReads`). Nil for
    /// an editor whose binding moves between documents, which must not read
    /// one document's page into the next one's binding.
    var documentKey: String?
    /// Where the reads of pages let go are counted.
    var reads = PageReleaseReads.shared
    var pinScroll: ReaderScrollMemory.WritingPin?
    /// Only the writing's own first page has a prepared document.
    var opening: TipTapOpening?
    /// How many newer copies of the document, from outside this editor, have
    /// come in: text that came with one is given to the page as a document of
    /// its own, and any other as an edit (`setContent`).
    var arrivals = 0
    /// For a host that can move the document to a copy with other media:
    /// what turns the text of the document this was made for into the copy's,
    /// once its binding reads the copy (`TipTapEditorCoordinator.followRelinking`).
    var relinking: (() -> ((String) -> String)?)?
    var onLoadFailure: (() -> Void)?
    var onCoordinatorReady: (TipTapEditorCoordinator) -> Void

    func makeCoordinator() -> TipTapEditorCoordinator {
        TipTapEditorCoordinator(
            mediaScopeID: mediaScopeID,
            richMediaIDs: Set(mediaReferences.map(\.id))
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        // A page already loaded and waiting, when the pool has one: making a
        // web view costs tens of milliseconds and tens of megabytes, and a
        // note inspector made one every time a verse was selected.
        let page = TipTapEditorPool.shared.page(libraryRootURL: libraryRootURL, compact: compactLayout)
        let webView = page.webView
        context.environment.writingEditorFocus?.register(coordinator)
        webView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        webView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        coordinator.hostWantsVisible = isVisible
        coordinator.updateMediaScopeID(mediaScopeID)
        coordinator.updateRichMediaIDs(Set(mediaReferences.map(\.id)))
        coordinator.onContentChanged = bindingUpdater
        coordinator.currentText = bindingReader
        coordinator.relinking = relinking
        coordinator.documentKey = documentKey
        coordinator.reads = reads
        coordinator.pinScroll = pinScroll
        coordinator.usesCompactLayout = compactLayout
        coordinator.setViewMode(viewMode)
        coordinator.usesLineBreaks = lineBreaks
        coordinator.setFootnoteClicks(footnoteClicks)
        coordinator.seed(opening)
        coordinator.setMediaMap(coordinator.mediaMap(
            scopeID: mediaScopeID,
            scope: mediaScope,
            references: mediaReferences,
            libraryRootURL: libraryRootURL
        ))
        coordinator.setContent(markdownContent)
        coordinator.arrivals = arrivals
        coordinator.setFontSize(fontSize)
        coordinator.setTheme(isDark: context.environment.colorScheme == .dark)
        coordinator.setProseTypeface(proseTypeface)
        coordinator.setPlaceholder(placeholder)
        coordinator.onLoadFailure = onLoadFailure
        coordinator.onReady = { [weak coordinator] in coordinator.map(onCoordinatorReady) }
        // Last: a page that is already ready takes everything above at once.
        coordinator.attach(page)
        applyBackgroundColor(to: webView, coordinator: coordinator)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isInUse = context.environment.isEnabled
        coordinator.hostWantsVisible = isVisible
        // A pooled page comes back in whatever mode its last host left it.
        coordinator.setViewMode(viewMode)
        // Under the last document's folder and binding, which these replace.
        coordinator.followRelinking()
        coordinator.updateMediaScopeID(mediaScopeID)
        coordinator.updateRichMediaIDs(Set(mediaReferences.map(\.id)))
        coordinator.onContentChanged = bindingUpdater
        coordinator.currentText = bindingReader
        coordinator.relinking = relinking
        coordinator.setFootnoteClicks(footnoteClicks)
        coordinator.setMediaMap(coordinator.mediaMap(
            scopeID: mediaScopeID,
            scope: mediaScope,
            references: mediaReferences,
            libraryRootURL: libraryRootURL
        ))
        coordinator.setFontSize(fontSize)
        coordinator.setTheme(isDark: context.environment.colorScheme == .dark)
        coordinator.setProseTypeface(proseTypeface)
        applyBackgroundColor(to: webView, coordinator: coordinator)

        // Changes made by TipTap have already updated lastKnownMarkdown. A
        // different value here therefore came from loading a devotional or from
        // the Markdown editor and needs to be pushed into the visual editor.
        if markdownContent != coordinator.lastKnownMarkdown {
            coordinator.setContent(markdownContent, asNewDocument: arrivals > coordinator.arrivals)
        } else {
            coordinator.giveRelinkedText()
        }
        coordinator.arrivals = arrivals
    }

    static func dismantleNSView(
        _ webView: WKWebView,
        coordinator: TipTapEditorCoordinator
    ) {
        coordinator.detach()
    }

    /// The page paints no colour of its own and lets the window's ground show
    /// through, which is how it matches the reader and every other surface.
    ///
    /// It used to resolve `NSColor.windowBackgroundColor` and hand that to the
    /// web view, on the reasoning that the Markdown text view draws nothing
    /// and so "shows the window colour straight through". The second half is
    /// right and the first is not: what the window shows is not that colour.
    /// Measured in one capture, the window's ground came out 0.1863 while
    /// `windowBackgroundColor` came out 0.1569, so the writing page sat a step
    /// darker than the reader's page and the writing list beside it. Showing
    /// the ground rather than naming a colour cannot drift that way again.
    private func applyBackgroundColor(
        to webView: WKWebView,
        coordinator: TipTapEditorCoordinator
    ) {
        if Self.webViewCanBeTransparent {
            webView.underPageBackgroundColor = .clear
            webView.setValue(false, forKey: "drawsBackground")
            coordinator.setBackgroundColor("transparent")
        } else {
            let color = NSColor.windowBackgroundColor
            webView.underPageBackgroundColor = color
            coordinator.setBackgroundColor(cssColor(for: color, in: webView.effectiveAppearance))
        }
    }

    /// Whether this WebKit still lets a web view draw no background of its own.
    ///
    /// `drawsBackground` is not public API, so it is asked for rather than
    /// assumed: if a future WebKit drops it, the editor paints
    /// `windowBackgroundColor` as it did before, which is a shade off the
    /// window's ground rather than a white page.
    ///
    /// Nothing public reaches this. `underPageBackgroundColor` covers only the
    /// rubber-band area, and clearing the view's layer does not survive — both
    /// were tried, and each left the page flat white over the window.
    ///
    /// **Revisit this if the Mac app is ever submitted to the App Store.** It
    /// ships as a notarized disk image updated through Sparkle, so an
    /// undocumented key is a maintenance risk and not a review one; under App
    /// Review it would be neither, and the page would need a colour again.
    /// Asked of the class, not of an instance: a `static let` is initialised
    /// on whichever thread first reads it, and a `WKWebView` has to be built
    /// on the main one, so constructing a throwaway here to ask put a
    /// main-thread requirement on an innocent-looking property access.
    fileprivate static let webViewCanBeTransparent: Bool =
        WKWebView.instancesRespond(to: NSSelectorFromString("_setDrawsBackground:"))

    private func cssColor(for color: NSColor, in appearance: NSAppearance) -> String {
        Self.cssColor(for: color, in: appearance)
    }

    /// Dynamic system colours have no fixed value until they are resolved against
    /// an appearance, and CSS needs a literal.
    fileprivate static func cssColor(for color: NSColor, in appearance: NSAppearance) -> String {
        var resolved = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        let red = Int((resolved.redComponent * 255).rounded())
        let green = Int((resolved.greenComponent * 255).rounded())
        let blue = Int((resolved.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }

    /// Where the page's text goes: the binding this page was made with, in
    /// the same turn the coordinator learns it, so the two never disagree
    /// (`TipTapEditorCoordinator.deliver`). Only ever called from WebKit's
    /// answers, never inside a view update.
    private var bindingUpdater: (String) -> Void {
        let binding = $markdownContent
        return { markdown in binding.wrappedValue = markdown }
    }

    /// The binding's text as it stands when asked, for a page that waited on
    /// its document's last page.
    private var bindingReader: () -> String {
        let binding = $markdownContent
        return { binding.wrappedValue }
    }

    /// WKWebView grants local-file access relative to the loaded document. Cache
    /// the bundled single-file editor under the library root so it can also render
    /// devotional media without granting access to unrelated folders.
    fileprivate static func cachedEditorURL(in libraryRootURL: URL) throws -> URL {
        #if SWIFT_PACKAGE
        let resourceBundle = Bundle.module
        #else
        let resourceBundle = Bundle.main
        #endif

        guard let bundledURL = resourceBundle.url(
            forResource: "index",
            withExtension: "html",
            subdirectory: "TipTapEditor"
        ) else {
            throw TipTapEditorError.missingBundle
        }

        let cacheDirectory = libraryRootURL
            .appendingPathComponent(".TipTapEditor", isDirectory: true)
        let cachedURL = cacheDirectory.appendingPathComponent("index.html")
        #if DEBUG || LAMP_MEASURE
        WritingOpenTally.count(\.bundleReads)
        #endif
        let bundledData = try Data(contentsOf: bundledURL)
        let cachedData = try? Data(contentsOf: cachedURL)
        #if DEBUG || LAMP_MEASURE
        if cachedData != nil { WritingOpenTally.count(\.bundleReads) }
        #endif
        if cachedData != bundledData {
            try FileManager.default.createDirectory(
                at: cacheDirectory,
                withIntermediateDirectories: true
            )
            try bundledData.write(to: cachedURL, options: .atomic)
        }
        return cachedURL
    }
}

private enum TipTapEditorError: LocalizedError {
    case missingBundle

    var errorDescription: String? {
        "The bundled TipTap editor could not be found."
    }
}

@MainActor
final class TipTapEditorCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var webView: WKWebView?
    /// The pooled page this editor is showing, while it holds one.
    private(set) var page: TipTapEditorPage?
    /// Whether the page shows this editor's text yet: set when the read-back
    /// after the first text it gave the page returns. A pooled page holds the
    /// last document until then, and the editor serialises what is on the
    /// page, so before this nothing is read from the page — content comes from
    /// Swift's own copy instead, and a change the page reports is not this
    /// editor's.
    private(set) var hasLoadedContent = false { didSet { if hasLoadedContent != oldValue { tellCaretLater() } } }
    /// The first text after taking a page starts a fresh undo history, so
    /// nothing of the page's last document can be undone back into.
    private var needsFreshHistory = true

    var onContentChanged: ((String) -> Void)?
    /// The host's text as it stands, read when a page that waited on its
    /// document's last page loads.
    var currentText: (() -> String)?
    /// Which document this page is; see `TipTapEditorView.documentKey`.
    var documentKey: String?
    /// See `TipTapEditorView.reads`.
    var reads = PageReleaseReads.shared
    /// Ready, but holding back the document's text until its last page has
    /// been read: loading now would load the text from before that read.
    private var waitingForRelease = false { didSet { if waitingForRelease != oldValue { tellCaretLater() } } }
    /// Given the last selection this document's page reported as soon as it
    /// is set, on the next turn. The page reports one as it loads a
    /// document, before its read-back, and an editor with a key reports
    /// ready only after that (`contentDidLoad`): a host that sets this once
    /// ready would otherwise show a document opening on a heading as body
    /// text until the caret moved.
    var onSelectionChanged: ((TipTapSelectionState) -> Void)? {
        didSet {
            guard onSelectionChanged != nil, lastSelection != nil else { return }
            DispatchQueue.main.async { [weak self] in
                // The latest by then, which a report since may have changed.
                guard let self, self.page != nil, let selection = self.lastSelection else { return }
                self.onSelectionChanged?(selection)
            }
        }
    }
    /// The last selection the page reported about this editor's document;
    /// nil once the page is given another document.
    private var lastSelection: TipTapSelectionState?
    /// Called once the editor can take commands, on a later turn of the run
    /// loop than the one that made it ready. See `reportReady`.
    var onReady: (() -> Void)?
    var onLoadFailure: (() -> Void)?
    /// Called once the editor has given its page back, also on a later turn,
    /// so a host can let go of it. Another editor may have reported ready
    /// first, so a host clears only the editor it still holds.
    var onDetached: (() -> Void)?
    /// Reported by the compact layout only, so a host that lets the editor grow
    /// can size it to its text.
    var onContentHeightChanged: ((Double) -> Void)?
    /// The web view is opaque to `@FocusState`, so caret focus is reported out.
    var onFocusChanged: ((Bool) -> Void)?
    /// A footnote's marker was clicked while writing and its note is not on
    /// the page, so the page has done nothing and left it to the host. Carries
    /// the writing's own label for the note, not the number a reader sees.
    var onFootnoteNotInPage: ((String) -> Void)?
    var onFindStatusChanged: ((WritingFindStatus) -> Void)?
    /// The writer cleared marks from the page, by its ✓ button: the writing's
    /// Markdown with a marker at each edge of what was cleared
    /// (`LampWritingReview.markedRange(in:of:)` reads it).
    /// The ✓ pressed: the writing's Markdown with markers round what to
    /// clear, and the page's own Markdown of the same document, unmarked,
    /// where the page sends it.
    var onReviewClear: ((TipTapReviewClear) -> Void)?
    /// The page asking for passages to be put back as the assistant found
    /// them, named by the id it was given with the marks. Sent before it
    /// changes anything: the host works out the writing that results and
    /// hands it back through `restoreWording`.
    var onReviewRestore: ((TipTapReviewRestore) -> Void)?
    /// The review commands of the page's context menu, as the Markdown
    /// editor's has them: each acts on the page's selection, and the menu
    /// offers them only while the page shows marks. Without them a writer
    /// right-clicking a marked passage found nothing to accept it with
    /// (owner, 2026-11-26).
    var onMenuMarkAsReviewed: (() -> Void)?
    var onMenuRestoreWording: (() -> Void)?
    /// Whether anything marked could be put back, which the record knows.
    var menuCanRestoreWording: () -> Bool = { false }
    /// Each of these answers is given what the marks it answers were sent
    /// for (`setReviewMarks(_:changes:askedIn:)`), not what the host is
    /// showing when it arrives: the page answers after a turn of its own,
    /// and the writer can have moved to another document meanwhile.
    ///
    /// The page could not place the marks it was sent — its text was a
    /// moment ahead of the host's — so the host sends them again.
    var onReviewMarksRejected: ((AnyHashable?) -> Void)?
    /// An undo or a redo in the page changed what its marks describe —
    /// it may have taken them all off — so it wants them again. Not a
    /// refusal: answered every time, with no warning.
    var onReviewMarksStale: ((AnyHashable?) -> Void)?
    /// The page took the marks and drew them.
    var onReviewMarksDrawn: ((AnyHashable?) -> Void)?
    /// The page holds this text and could not draw every mark: one mark's
    /// markers made the document another where they fell, so it placed the
    /// rest without them. With how many it drew, which may be none.
    var onReviewMarksPartlyDrawn: ((AnyHashable?, Int) -> Void)?
    /// What the review marks last sent were sent for.
    private var reviewMarksAskedIn: AnyHashable?
    /// Whether the page has cleared a block since it was last sent marks:
    /// the next marks go to it then, though they match the last.
    private var pageClearedSinceMarks = false
    /// The review marks shown, as the writing's Markdown with markers, kept
    /// so every load puts them back: a document loaded into the page starts
    /// with none.
    private var reviewMarks: String?
    private var reviewChanges: [LampWritingReview.Change?] = []
    var usesCompactLayout = false
    /// Set before the first text, since it decides how that text is read.
    var usesLineBreaks = false

    private(set) var lastKnownMarkdown = ""
    /// `TipTapEditorView.arrivals` as of the host's last update.
    var arrivals = 0
    private var mediaScopeID: String
    private var richMediaIDs: Set<String>
    private var isReady = false
    /// What the page is showing the writing as. The page is editable only in
    /// `edit`; in `read` it draws the same writing, with its own marks,
    /// footnotes and media, and refuses to be typed into.
    private(set) var viewMode: TipTapViewMode = .edit
    private var pendingContent: String?
    /// The page's own Markdown for the text it was last given, before any
    /// edit, as the page spells it: its media links are not yet made
    /// portable, so a media list that changes while the text is open does
    /// not change it.
    private var markdownAsLoaded: String?
    /// Whether the text has been edited since the editor was last given text.
    private var hasEdits = false
    private var pendingMediaMap: [String: String]?
    private var loadAttempts = 0
    /// What the page should show besides its text, kept so a page started
    /// again after a failed load is given it again.
    private var shownMediaMap: [String: String]?
    private var shownFontSize: Double?
    private var shownPlaceholder: String?
    private var shownTheme: Bool?
    private var shownBackgroundColor: String?
    /// Which text the last read-back answers for: one from an earlier text
    /// arriving after a newer one went in says nothing about the page now.
    private var loadGeneration = 0
    /// The token this editor's last `load` gave its document, which the page
    /// returns on every message about it. Unique across editors, so a message
    /// still in flight from a page's last document never matches the next.
    private var documentToken: Int?
    private static var nextDocumentToken = 0
    private var pendingFontSize: Double?
    private var pendingPlaceholder: String?
    private var pendingTheme: Bool?
    private var pendingBackgroundColor: String?
    private var appliedBackgroundColor: String?
    private var shownProseTypeface: ProseTypeface??
    private var pendingProseTypeface: ProseTypeface??
    private var appliedProseTypeface: ProseTypeface??
    private var appliedTheme: Bool?
    private var appliedMediaMap: [String: String]?
    private var appliedFontSize: Double?
    private var shownFootnoteClicks: TipTapFootnoteClicks?
    private var pendingFootnoteClicks: TipTapFootnoteClicks?
    private var appliedFootnoteClicks: TipTapFootnoteClicks?
    /// The media listing and what it was listed from, so the folder is read
    /// again only when it could have changed.
    private var listedMedia: (source: MediaSource, map: [String: String])?

    /// Whether the host wants the editor on screen at all. Kept apart from
    /// `hasPainted` so switching surfaces never re-exposes an unpainted view.
    var hostWantsVisible = true {
        didSet {
            guard hostWantsVisible != oldValue else { return }
            updateVisibility()
        }
    }
    private var hasPainted = false
    var pinScroll: ReaderScrollMemory.WritingPin?
    private var waitingForPinOffset = false
    private var pinOffset: Double?

    init(mediaScopeID: String, richMediaIDs: Set<String> = []) {
        self.mediaScopeID = mediaScopeID
        self.richMediaIDs = richMediaIDs
    }

    func updateMediaScopeID(_ mediaScopeID: String) {
        self.mediaScopeID = mediaScopeID
    }

    func updateRichMediaIDs(_ ids: Set<String>) {
        richMediaIDs = ids
    }

    // MARK: - A document moved to a copy

    /// `TipTapEditorView.relinking`, as of the host's last update.
    var relinking: (() -> ((String) -> String)?)?

    /// How to read a page that still shows a picture its document's copy has
    /// not got: as the text of the document before the copy, and then as the
    /// copy's. Nil once the page has the copy's text.
    private struct Relinked {
        let mediaScopeID: String
        let richMediaIDs: Set<String>
        let relink: (String) -> String
        var isAsked = false
    }
    private var relinked: Relinked?

    /// The host's binding reads a copy of the document now, with its links
    /// changed. That is no text the page has yet to see: what the page was
    /// known to hold is known by the copy's links, and what is typed in it
    /// and not reported yet is still taken.
    func followRelinking() {
        // A page with nothing loaded is given the copy's text as any other.
        guard let relink = relinking?(), canBeRead else { return }
        let before = lastKnownMarkdown
        lastKnownMarkdown = relink(before)
        lastExchanged = relink(lastExchanged)
        // A media folder's name is not in the page's text (`editorMarkdown`),
        // so most often the page has the copy's text already.
        guard editorMarkdown(from: before) != editorMarkdown(from: lastKnownMarkdown) else { return }
        let earlier = relinked
        relinked = Relinked(
            mediaScopeID: earlier?.mediaScopeID ?? mediaScopeID,
            richMediaIDs: richMediaIDs.union(earlier?.richMediaIDs ?? []),
            relink: { relink(earlier?.relink($0) ?? $0) }
        )
    }

    /// Gives the page the copy's text once the document has all that was
    /// typed in it: a page typed in keeps its text, which goes to the document
    /// first, and is asked again with that.
    func giveRelinkedText() {
        guard relinked?.isAsked == false, canBeRead, !hostHasUnseenText else { return }
        relinked?.isAsked = true
        let text = lastKnownMarkdown
        takeNewerCopy(text, if: { [weak self] in
            guard let self else { return false }
            return relinked != nil && lastKnownMarkdown == text && !hostHasUnseenText
        }) { [weak self] _ in
            // Taken, the page has the copy's text, and there is no more to ask.
            self?.relinked?.isAsked = false
            self?.giveRelinkedText()
        }
    }

    private var opening: TipTapOpening?

    func seed(_ opening: TipTapOpening?) {
        guard let opening else { return }
        self.opening = opening
        listedMedia = (opening.media, opening.map)
    }

    /// What the document's media folder holds, as the page addresses it: a map
    /// from each filename, and from each reference's identifier, to a URL the
    /// web view may load.
    ///
    /// Remembered against what it was listed from, because the host asks for
    /// this on every update — which in the writing editor is several times a
    /// second while the writer types, and again on every change anywhere in the
    /// library. Reading the folder each of those times put the filesystem on
    /// the keystroke path for an answer that almost never differs. The folder's
    /// own change time is part of what is remembered, so a file put there by
    /// anything other than Lamp still appears.
    func mediaMap(
        scopeID: String,
        scope: LampMediaScope,
        references: [LampMediaReference],
        libraryRootURL: URL
    ) -> [String: String] {
        let source = MediaSource(scopeID: scopeID, scope: scope, references: references, libraryRootURL: libraryRootURL)
        if let listedMedia, listedMedia.source == source { return listedMedia.map }
        let map = source.list()
        listedMedia = (source, map)
        return map
    }

    /// Everything a media listing is drawn from.
    struct MediaSource: Equatable, Sendable {
        let directory: URL
        let references: [LampDevotionalMediaReference]
        let changedAt: Date?

        nonisolated init(scopeID: String, scope: LampMediaScope, references: [LampMediaReference], libraryRootURL: URL) {
            directory = LampPortableDevotionalMedia.folderURL(
                rootURL: libraryRootURL, scope: scope, ownerID: scopeID
            ) ?? libraryRootURL
                .appendingPathComponent("Media", isDirectory: true)
                .appendingPathComponent(scope.folder, isDirectory: true)
                .appendingPathComponent(scopeID, isDirectory: true)
            self.references = references
            changedAt = LampFileModification.date(of: directory)
        }

        nonisolated func list() -> [String: String] {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: []
            )) ?? []
            var map = Dictionary(uniqueKeysWithValues: files.map {
                ($0.lastPathComponent, $0.absoluteString)
            })
            for reference in references where
                LampPortableDevotionalMedia.isSafePathComponent(reference.filename) {
                let url = directory.appendingPathComponent(reference.filename)
                if FileManager.default.fileExists(atPath: url.path) {
                    map[reference.id] = url.absoluteString
                }
            }
            return map
        }
    }

    /// Driven by the page reporting that it has produced a frame. Neither `ready`
    /// nor `didFinish` is that moment — both fire while the web view is still
    /// showing its blank white backing, and revealing on either put the flash back.
    private func markPainted() {
        guard !hasPainted else { return }
        hasPainted = true
        updateVisibility()
    }

    /// A page that loads but never reports painting must still be shown, or the
    /// editor is a permanently blank pane.
    private func scheduleRevealFallback() {
        guard !hasPainted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.markPainted()
        }
    }

    /// Hidden until the page shows this editor's own text: a pooled page holds
    /// the last document until then, and nothing should be typed into that.
    private func updateVisibility() {
        let visible = hostWantsVisible && hasPainted && hasLoadedContent && !waitingForPinOffset
        if visible, let y = pinOffset {
            pinOffset = nil
            evaluate("window.scrollTo(0, \(y))")
        }
        guard let webView, webView.isHidden == visible else { return }
        webView.isHidden = !visible
        // Format has nothing to do in a page that isn't shown.
        tellCaretLater()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        scheduleRevealFallback()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "ready":
            becomeReady()

        case "painted":
            markPainted()

        default:
            receiveFromReadyPage(type: type, body: body)
        }
    }

    /// Shows this editor in a pooled page, which may already be loaded.
    @MainActor
    func attach(_ page: TipTapEditorPage) {
        self.page = page
        webView = page.webView
        needsFreshHistory = true
        lastSelection = nil
        page.owner = self
        if page.isUnfitForReuse {
            // Construction or navigation failed before there was an owner.
            // Report outside makeNSView, while this page is still ours.
            DispatchQueue.main.async { [weak self, weak page] in
                guard let self, let page, self.page === page else { return }
                self.giveUpLoading()
            }
            return
        }
        if let pinScroll {
            // A quick return can beat the last page's answer.
            waitingForPinOffset = true
            reads.whenSettled(pinScroll.readKey) { [weak self] in
                guard let self, self.page != nil else { return }
                self.pinOffset = pinScroll.offset
                self.waitingForPinOffset = false
                self.updateVisibility()
            }
        }
        if page.isReady { becomeReady() }
        if page.hasPainted {
            markPainted()
        } else if page.hasFinishedLoading {
            scheduleRevealFallback()
        }
        updateVisibility()
    }

    /// Gives the page back to the pool. Nothing this editor sent the page is
    /// read after this, and nothing the page reports reaches this editor.
    ///
    /// With a `documentKey`, the page is read first: what was typed since its
    /// last report goes down the road like any other (`deliver`), and the page
    /// goes back to the pool, which empties it, once it has answered. The
    /// document's next page waits for it (`PageReleaseReads`).
    @MainActor
    func detach() {
        guard let page else { return }
        let wasLoaded = hasLoadedContent
        if let pinScroll, wasLoaded, hasPainted, !waitingForPinOffset {
            // Queue the read before the pool clears the document. WebKit
            // executes both scripts in order, even if the page is reused.
            let key = pinScroll.readKey
            let token = reads.begin(key)
            page.webView.evaluateJavaScript("window.scrollY") { [reads] result, _ in
                guard reads.isOwed(key, token) else { return }
                if let y = result as? Double { pinScroll.save(y) }
                reads.end(key, token)
            }
        }
        page.owner = nil
        self.page = nil
        webView = nil
        hasLoadedContent = false
        waitingForRelease = false
        awaitingReadBack = false
        // Not ready for anything any more: the host lets go of this editor a
        // turn later, and a command in that turn should be answered as one
        // to an editor that isn't ready, not sent to a page it no longer has.
        isReady = false
        if let key = documentKey, wasLoaded, page.isReady {
            let token = reads.begin(key)
            owesLastWords = true
            let generation = loadGeneration
            var answered = false
            // A page that never answers is torn down when its read is given
            // up on, not left holding this editor and its document's binding.
            reads.afterPatience { [weak page] in
                guard !answered else { return }
                answered = true
                page?.tearDown()
            }
            page.webView.evaluateJavaScript(Self.releaseScript) { result, _ in
                guard !answered else { return }
                answered = true
                // Only while still owed: given up on, the document's next page
                // has loaded without it, and may hold typing this would replace.
                if self.reads.isOwed(key, token), let editorMarkdown = result as? String,
                   generation == self.loadGeneration, !self.hostHasUnseenText {
                    self.deliver(pageMarkdown: editorMarkdown)
                    self.owesLastWords = false
                }
                TipTapEditorPool.shared.giveBack(page)
                self.reads.end(key, token)
            }
        } else {
            TipTapEditorPool.shared.giveBack(page)
        }
        // Detaching happens as SwiftUI takes the view down, inside a view
        // update, where state a host sets is dropped.
        // This editor is kept until then, for its host to ask what came of the read.
        let report = onDetached
        DispatchQueue.main.async {
            self.tellCaret()
            report?()
        }
    }

    /// Reads a page being let go: nil, not a thrown error, if it can't.
    private static let releaseScript = """
        (function () { try { return window.editorAPI.getContent(); } catch (error) { return null; } })()
        """

    func becomeReady() {
        guard !isReady, !gaveUpLoading else { return }
        isReady = true
        // The document's last page is still being read: its text loads once
        // that read is in, as the host then holds it.
        if let key = documentKey, reads.isOwed(key) {
            waitingForRelease = true
            reads.whenSettled(key) { [weak self] in
                guard let self, self.waitingForRelease else { return }
                self.waitingForRelease = false
                let text = self.currentText?() ?? self.pendingContent
                // Reloading meanwhile: kept for when it is ready again.
                guard self.isReady else {
                    self.pendingContent = text
                    return
                }
                self.pendingContent = nil
                // Ready is reported once this text is read back
                // (`contentDidLoad`): a command sent to the page before its
                // text would be lost when the text went in. With no text
                // there is no load to wait on.
                if let text { self.setContent(text) } else { self.reportReady() }
            }
        }
        if usesCompactLayout { applyCompactLayout() }
        applyViewMode()
        evaluate("window.editorAPI.setLineBreaks(\(usesLineBreaks))")
        if let mediaMap = pendingMediaMap {
            pendingMediaMap = nil
            setMediaMap(mediaMap)
        }
        if !waitingForRelease, let content = pendingContent {
            pendingContent = nil
            setContent(content)
        }
        if let behaviour = pendingFootnoteClicks {
            pendingFootnoteClicks = nil
            setFootnoteClicks(behaviour)
        }
        if let fontSize = pendingFontSize {
            pendingFontSize = nil
            setFontSize(fontSize)
        }
        if let placeholder = pendingPlaceholder {
            pendingPlaceholder = nil
            setPlaceholder(placeholder)
        }
        if let isDark = pendingTheme {
            pendingTheme = nil
            setTheme(isDark: isDark)
        }
        if let color = pendingBackgroundColor {
            pendingBackgroundColor = nil
            setBackgroundColor(color)
        }
        if let typeface = pendingProseTypeface {
            pendingProseTypeface = nil
            setProseTypeface(typeface)
        }
        // An editor with a key reports ready once its text is loaded
        // (`contentDidLoad`). One without keeps this earlier signal.
        if !waitingForRelease, documentKey == nil { reportReady() }
    }

    /// The page shows this editor's text from now on. An editor with a key
    /// reports ready here, the first time, rather than when its page is
    /// ready: a command sent before the text is read back waits behind the
    /// load, and a page let go then is not read (`detach`), so a formatting
    /// command followed at once by a tab switch would be lost. Reporting ready
    /// only now leaves the host nothing to send in that time.
    private func contentDidLoad() {
        let isFirst = !hasLoadedContent
        hasLoadedContent = true
        wentUnread = false
        if isFirst, documentKey != nil { reportReady() }
        #if DEBUG || LAMP_MEASURE
        // As the text goes in, not as the page is shown: the measures' windows
        // are see-through, where WebKit sends no first paint and a page shows
        // only by its fallback (`scheduleRevealFallback`), so a time to the
        // showing would time the fallback. Every load that went in, with
        // whether it carried text. A load given up on is not reported, nor a
        // note's page, which is the compact kind.
        if let documentKey, let webView, !usesCompactLayout {
            LampMeasure.writingPageLoaded(
                webView, documentKey: documentKey, isFirst: isFirst,
                hasText: !(markdownAsLoaded ?? "").isEmpty
            )
        }
        #endif
    }

    /// A pooled page is ready as it is attached, which is inside SwiftUI's view
    /// update, and a host told then sets state that SwiftUI drops: its toolbar
    /// stays disabled and its commands go nowhere. So the host is told on the
    /// next turn, and not at all if the editor has given its page back by then.
    private func reportReady() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.page != nil, self.isReady else { return }
            self.onReady?()
        }
    }

    private func receiveFromReadyPage(type: String, body: [String: Any]) {
        // About another document: one this page held before, still in flight.
        // The caret has gone all the same, whichever it was in.
        let hasLostCaret = type == "focusChanged" && body["focused"] as? Bool != true
        if let token = body["token"] as? Int, token != documentToken, !hasLostCaret { return }
        switch type {
        case "contentChanged":
            // Before this editor's own text is on the page, a change is the last
            // document's, never an edit to this one.
            // Nor over text the host put in the document that this page has
            // not been given yet: typed in the Markdown view, say, which goes
            // to the page on the next update.
            guard hasLoadedContent, !awaitingReadBack, !hostHasUnseenText,
                  let editorMarkdown = body["markdown"] as? String else { return }
            deliver(pageMarkdown: editorMarkdown)

        case "selectionChanged":
            let selection = TipTapSelectionState(
                bold: body["bold"] as? Bool ?? false,
                italic: body["italic"] as? Bool ?? false,
                underline: body["underline"] as? Bool ?? false,
                strikethrough: body["strike"] as? Bool ?? false,
                heading: body["heading"] as? Int ?? 0,
                blockquote: body["blockquote"] as? Bool ?? false,
                bulletList: body["bulletList"] as? Bool ?? false,
                orderedList: body["orderedList"] as? Bool ?? false,
                link: body["link"] as? Bool ?? false,
                table: body["table"] as? Bool ?? false
            )
            // Kept only when it is this document's: carrying its token (any
            // other was turned away above), or, from a page that sends none,
            // once this editor's text is on it.
            if body["token"] != nil || hasLoadedContent { lastSelection = selection }
            onSelectionChanged?(selection)

        case "contentHeight":
            guard let height = body["height"] as? Double else { return }
            onContentHeightChanged?(height)

        case "focusChanged":
            if body["focused"] as? Bool == true {
                caret.page = self
                mayHoldTyping = true
            } else if hasCaret {
                caret.page = nil
            }
            tellCaret()
            onFocusChanged?(hasCaret)

        case "footnoteTapped":
            // Only the writing case is the host's: reading a devotional, the
            // page takes a tap to the note itself.
            guard body["editing"] as? Bool == true,
                  let id = body["id"] as? String
            else { return }
            onFootnoteNotInPage?(id)

        case "searchChanged":
            onFindStatusChanged?(Self.findStatus(from: body))

        case "reviewClear":
            // The page has taken the block's marks off already, so the
            // marks sent next go to it even if they are the ones it was
            // last sent: they may be what puts back a mark it took off.
            pageClearedSinceMarks = true
            guard let clear = reviewClear(from: body) else { return }
            onReviewClear?(clear)

        // An undo or a redo can bring back words a passage could be put
        // back from, or a mark that was deleted, so what the page was told
        // no longer describes it. And the marks sent next go to it even if
        // they are the ones it was last sent: the undo may have taken every
        // mark off the page — one of a whole-document replace does — and
        // the host, working from the same text, works out the same marks.
        // Held back as "already sent", they were lost until the writing was
        // opened again.
        case "reviewMarksStale":
            pageClearedSinceMarks = true
            onReviewMarksStale?(reviewMarksAskedIn)


        case "reviewRestore":
            guard let id = body["id"] as? String else { return }
            onReviewRestore?(TipTapReviewRestore(
                id: id, pageText: (body["plain"] as? String).map(portableMarkdown(from:))
            ))

        default:
            break
        }
    }

    /// Frees the page from viewport-sized layout so the editor is exactly as tall
    /// as what has been written, and has it report that height and caret focus.
    ///
    /// The bundle sizes itself for a full pane — `100vh` minimums and a deep
    /// bottom padding for the on-screen keyboard — which inside a host's own
    /// scrolling column would leave an empty webview swallowing scroll events.
    /// `load` reports the height of the text it puts in, even when unchanged, so
    /// an editor given a pooled page learns its height.
    private func applyCompactLayout() {
        evaluate("window.editorAPI.setReportsHeight(true)")
    }

    /// Gives the page the host's text: in place of its own, as an edit that
    /// Undo takes back; or, `asNewDocument`, as a page's first text goes in,
    /// so that no Undo goes back past it. That is for a copy newer than what
    /// the page held: Undo brought the older words back, and they were saved
    /// over it.
    func setContent(_ markdown: String, asNewDocument: Bool = false) {
        lastKnownMarkdown = markdown
        lastExchanged = markdown
        markdownAsLoaded = nil
        hasEdits = false
        relinked = nil
        loadGeneration += 1
        // Only the first text in a page waits to be shown and read: before it,
        // the page may hold another document. Later text replaces this
        // editor's own — from the Markdown editor, say — and reads after it are
        // ordered after it, so hiding the editor then would only flicker.
        if needsFreshHistory {
            hasLoadedContent = false
            updateVisibility()
        }
        guard isReady, !waitingForRelease else {
            pendingContent = markdown
            return
        }
        let generation = loadGeneration
        // The first text an editor gives its page starts a fresh undo history
        // where the bundle can, so neither the page's last document nor an empty
        // page is one undo away. Later text replaces in place, as an edit would,
        // unless it is a document of its own.
        let loads = needsFreshHistory || asNewDocument
        let content: String
        let byteCount: Int
        if let opening, LampExactID.same(opening.markdown, markdown) {
            content = opening.argument
            byteCount = opening.byteCount
        } else {
            let text = editorMarkdown(from: markdown)
            content = Self.javascriptString(text)
            byteCount = text.utf8.count
        }
        opening = nil
        #if DEBUG || LAMP_MEASURE
        WritingOpenTally.current?.loads.append(mediaScopeID)
        WritingOpenTally.count(loads ? \.pageLoads : \.setContentCalls)
        WritingOpenTally.count(\.bytesHanded, by: byteCount)
        WritingOpenTally.count(\.readBacks)
        #endif
        let replace: String
        if loads {
            Self.nextDocumentToken += 1
            documentToken = Self.nextDocumentToken
            // The page is given a new document: a selection kept from the
            // one it held is not this one's.
            lastSelection = nil
            replace = needsFreshHistory
                ? "if (window.editorAPI.load) { window.editorAPI.load(\(content), \(Self.nextDocumentToken)); } else { window.editorAPI.setContent(\(content)); }"
                : Self.newerCopyScript(content, token: documentToken)
        } else {
            replace = "window.editorAPI.setContent(\(content));"
        }
        needsFreshHistory = false
        // Until this text's read-back, a report is from before it: posted by
        // the page ahead of the replace, about the text it replaced. The token
        // tells only a page's first text from what came before it.
        awaitingReadBack = true
        // Text and read-back in one script, so no keystroke can fall between
        // them and be taken for the text as it was given.
        evaluate("""
            \(replace)
            window.editorAPI.getContent();
            """) { [weak self] result in
            guard let self, self.loadGeneration == generation else { return }
            self.awaitingReadBack = false
            guard let editorMarkdown = result as? String else {
                self.recoverFromFailedLoad()
                return
            }
            self.markdownAsLoaded = Self.nativeText(editorMarkdown)
            self.contentDidLoad()
            self.loadAttempts = 0
            self.applyReviewMarks()
            self.applyPendingReveal()
            self.updateVisibility()
        }
    }

    /// Loads a newer copy over the one shown. The caret stays by the text it
    /// was in, whatever changed above it: at the start, where a load leaves
    /// it, the next key of someone typing would land. In text that changed
    /// itself, it stays as far into the document as it was, or at its end.
    /// TipTap keeps its editor on the element it edits; without it, only the
    /// caret is not kept.
    private static func newerCopyScript(_ content: String, token: Int?) -> String {
        """
        (() => {
          const editor = document.querySelector('.ProseMirror')?.editor;
          const before = editor?.state;
          window.editorAPI.load(\(content), \(token.map(String.init) ?? "null"));
          try {
            const { doc, selection, tr } = editor.state;
            let caret = before.selection.head;
            // The two can overlap where text repeats: a caret with nothing
            // changed before it stays, though the same text follows further on.
            const start = before.doc.content.findDiffStart(doc.content);
            const end = before.doc.content.findDiffEnd(doc.content);
            if (end && caret > start && caret >= end.a) { caret += end.b - end.a; }
            const place = doc.resolve(Math.min(caret, doc.content.size));
            editor.view.dispatch(tr.setSelection(selection.constructor.near(place, -1)));
          } catch (error) {}
        })();
        """
    }

    private var gaveUpLoading = false

    /// Invalidate outstanding reads before the host can switch surfaces or
    /// release the page. Nothing on a failed page can become a saved edit.
    fileprivate func giveUpLoading() {
        guard !gaveUpLoading else { return }
        gaveUpLoading = true
        invalidateLoad()
        onLoadFailure?()
    }

    private func invalidateLoad() {
        loadGeneration += 1
        isReady = false
        hasLoadedContent = false
        awaitingReadBack = false
        updateVisibility()
        page?.markUnfitForReuse()
    }

    /// A failed read-back or terminated process gets one reload.
    private func recoverFromFailedLoad() {
        guard let webView, !gaveUpLoading else { return }
        if hasLoadedContent, mayHoldTyping { wentUnread = true }
        loadAttempts += 1
        guard loadAttempts <= 1 else { return giveUpLoading() }
        invalidateLoad()
        hasPainted = false
        appliedTheme = nil
        appliedBackgroundColor = nil
        appliedProseTypeface = nil
        appliedMediaMap = nil
        appliedFontSize = nil
        appliedFootnoteClicks = nil
        needsFreshHistory = true
        pendingContent = lastKnownMarkdown
        pendingMediaMap = shownMediaMap
        pendingFontSize = shownFontSize
        pendingFootnoteClicks = shownFootnoteClicks
        pendingPlaceholder = shownPlaceholder
        pendingTheme = shownTheme
        pendingBackgroundColor = shownBackgroundColor
        pendingProseTypeface = shownProseTypeface
        page?.prepareForReload()
        webView.reload()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        recoverFromFailedLoad()
    }

    // MARK: - The page's text

    /// The one way the page's text reaches the host: a report, or a read's
    /// answer. The host never takes page text any other way, nor compares
    /// it with what it holds; what it holds is what came down here
    /// (`lamp-bible-core/Documentation/PageTextHandOffPlan.md`).
    ///
    /// Soon after it is given text, the editor reports its own restyling of
    /// it — list markers, escapes, spacing — as a change. Until something is
    /// edited, that isn't one, and taking it would rewrite a document that
    /// was only opened.
    ///
    /// So it takes the page's own Markdown and compares that, before its
    /// media links are made portable. Made portable, the same text reads
    /// differently once the media list has changed — a sync dropping a
    /// picture's ID, say — and an untouched file would be saved as edited.
    private func deliver(pageMarkdown pageText: String) {
        let editorMarkdown = Self.nativeText(pageText)
        // A release or flush can already be in flight when the load fails.
        guard let markdownAsLoaded else { return }
        if !hasEdits, editorMarkdown == markdownAsLoaded { return }
        let markdown = portableMarkdown(from: editorMarkdown)
        hasEdits = true
        pageTextDelivered = editorMarkdown
        lastKnownMarkdown = markdown
        lastExchanged = markdown
        // Against what the document holds, not what the page was known to:
        // a restore the page made is known before the document has it.
        guard markdown != currentText?() else { return }
        onContentChanged?(markdown)
    }

    /// Text has gone to the page and its read-back hasn't come: reports are
    /// about the text before it, and are not taken.
    private(set) var awaitingReadBack = false { didSet { if awaitingReadBack != oldValue { tellCaretLater() } } }

    /// The last text this page and its document agreed on: delivered, or
    /// given to the page. Not changed by a restore the page made, which the
    /// document may not have taken.
    private var lastExchanged = ""

    /// Whether the document holds text this page never saw: the host put it
    /// there itself — a file changed on disk, adopted after the page was let
    /// go — and gave the page none of it. A read answered then is about the
    /// page before that text, and is not delivered over it.
    private var hostHasUnseenText: Bool {
        guard let held = currentText?() else { return false }
        if held == lastExchanged || held == lastKnownMarkdown { return false }
        // The same text with a copy's links, until the host's next update.
        guard let relink = relinking?() else { return true }
        return held != relink(lastExchanged) && held != relink(lastKnownMarkdown)
    }

    /// Brings the page's latest text to the host, then runs `then`. The page
    /// reports typing only after a pause, so anything that leaves it or uses
    /// its text asks first. Answered always: the page is held until it
    /// answers, and with no page loaded `then` runs at once. A read answered
    /// after newer text went to the page is about the text before it, and is
    /// not delivered.
    func flush(then: @escaping () -> Void) {
        flush { _ in then() }
    }

    private var hasCaret: Bool { caret.page === self }

    /// Where Format's rows learn which editor has the caret.
    var caret = EditorWithCaret.shared
    /// Whether what is around the editor lets it be used. The page keeps its
    /// caret all the same when it is covered or saving.
    var isInUse = true {
        didSet {
            // Set as SwiftUI updates the view.
            if isInUse != oldValue { tellCaretLater() }
        }
    }

    private func tellCaretLater() {
        DispatchQueue.main.async { [weak self] in self?.tellCaret() }
    }

    private func tellCaret() {
        if formatTarget == .none { caret.left(self) } else { caret.moved(to: self) }
    }

    /// Whether the page has had the caret, or been given a picture, since it
    /// was last read. One that hasn't holds nothing it has yet to report.
    private(set) var mayHoldTyping = false

    /// Whether the page was let go of and its last words haven't been taken. Once
    /// that read is settled (`PageReleaseReads`), they never will be.
    private(set) var owesLastWords = false

    /// Whether the page's process ended with typing it may not have reported,
    /// until the page has its text again.
    private var wentUnread = false

    /// Whether the page has a document to read.
    var canBeRead: Bool { webView != nil && isReady && hasLoadedContent }

    /// As above, and says whether the host now has the page's words: false
    /// from a page that didn't answer, or whose answer wasn't delivered, and
    /// while a page typed into is loading again after its process ended. Of
    /// one that never came back it is said once: no later read can bring the
    /// words, and a note's tab that waited for them would never close.
    func flush(answered: @escaping (Bool) -> Void) {
        guard canBeRead else {
            let isKnown = !wentUnread
            if gaveUpLoading { wentUnread = false }
            answered(isKnown)
            return
        }
        // Once, whichever comes first: the answer, or a page that has stopped
        // answering, which must not hold Done, a save or quitting for ever.
        var waiting = true
        let proceed = { (isKnown: Bool) in
            guard waiting else { return }
            waiting = false
            answered(isKnown)
        }
        reads.afterPatience { proceed(false) }
        let generation = loadGeneration
        // Only this read's answer is the page's last read: one given up on
        // leaves none, rather than an older one standing in for it.
        pageTextAtLastRead = nil
        evaluate("window.editorAPI.getContent()") { result in
            if waiting, let editorMarkdown = result as? String, generation == self.loadGeneration {
                self.pageTextAtLastRead = Self.nativeText(editorMarkdown)
            }
            // Given up on, it delivers nothing: the step went ahead without it,
            // and a page made since may hold typing it would replace.
            guard waiting, let editorMarkdown = result as? String, generation == self.loadGeneration,
                  !self.hostHasUnseenText else { return proceed(false) }
            self.deliver(pageMarkdown: editorMarkdown)
            self.mayHoldTyping = self.hasCaret
            proceed(true)
        }
    }

    /// What the page held at its last read (`flush`), as the page spells it.
    private var pageTextAtLastRead: String?
    /// The page's text last taken by the host, as the page spells it.
    private var pageTextDelivered: String?

    /// Puts `markdown` in the page in place of its text, as the host's own
    /// text, but only if the page still holds what it held at its last read:
    /// one script compares and replaces, so no keystroke falls between them.
    /// For text the host takes in over a document that looked clean once the
    /// page was read, such as a file changed on disk. Typed after that read,
    /// a keystroke is not reported yet, and a push of the new text would
    /// overwrite it.
    ///
    /// `then(true)` once the text is in, or at once with no page loaded to
    /// hold typing, when the host's next update gives the page its text as
    /// any other. `then(false)` if the page had changed: it keeps its text,
    /// which goes to the document first, as typing, and `markdown` is the
    /// host's to hold beside it. Only while this editor still holds the page
    /// it asked: one let go meanwhile is read as it goes (`detach`), and a
    /// late answer could put its old text over a document reopened since.
    ///
    /// `asNewDocument` as `setContent` has it.
    func replaceIfUnchanged(
        _ markdown: String, asNewDocument: Bool = false, then: @escaping (Bool) -> Void
    ) {
        guard webView != nil, isReady, hasLoadedContent, !waitingForRelease, !awaitingReadBack else {
            then(true)
            return
        }
        // As a push does: the host's next update finds the page has this,
        // and reports are about the text before it until the answer.
        lastKnownMarkdown = markdown
        // With no read to go by, a page nothing was typed into still holds
        // its text as loaded; one with edits is taken to have changed.
        replace(
            with: markdown, asNewDocument: asNewDocument,
            ifHolding: pageTextAtLastRead ?? (hasEdits ? nil : markdownAsLoaded), then: then
        )
    }

    /// Puts a newer copy of the document in the page as a document of its
    /// own, if the page holds nothing its host has not taken, for a host that
    /// keeps its own text until then: `then(true)` is where it lets that go,
    /// in the turn the page answers. A page not loaded holds nothing.
    ///
    /// `then(false)`, always from a page that keeps its text: it was typed in,
    /// which has gone to the document; or it was given other text, or let go,
    /// meanwhile; or `isWanted` says so before the page is given the copy. The
    /// host asks again once it has read the page.
    func takeNewerCopy(
        _ markdown: String, if isWanted: @escaping () -> Bool = { true }, then: @escaping (Bool) -> Void
    ) {
        guard canBeRead, !waitingForRelease else {
            return then(documentKey.map { !reads.isOwed($0) } ?? true)
        }
        // Behind text still on its way in: the page answers in order.
        guard !awaitingReadBack else {
            return evaluate("true") { [weak self] _ in
                guard let self, isWanted() else { return then(false) }
                takeNewerCopy(markdown, if: isWanted, then: then)
            }
        }
        replace(
            with: markdown, asNewDocument: true, ifHolding: hasEdits ? pageTextDelivered : markdownAsLoaded,
            overtaken: { then(false) }, then: then
        )
    }

    private func replace(
        with markdown: String, asNewDocument: Bool, ifHolding baseline: String?,
        overtaken: @escaping () -> Void = {}, then: @escaping (Bool) -> Void
    ) {
        loadGeneration += 1
        let generation = loadGeneration
        let asked = page
        awaitingReadBack = true
        let expected = baseline.map(Self.javascriptString) ?? "null"
        let content = Self.javascriptString(editorMarkdown(from: markdown))
        // Under the document's own token: the page may refuse, and keep it.
        // The host reads a lone surrogate as a replacement character
        // (`nativeText`), so the page compares its text read the same way.
        let replace = asNewDocument
            ? Self.newerCopyScript(content, token: documentToken)
            : "window.editorAPI.setContent(\(content));"
        evaluate("""
            (() => {
              const held = window.editorAPI.getContent();
              if ((held.toWellFormed?.() ?? held) !== \(expected)) { return { replaced: false, markdown: held }; }
              \(replace)
              return { replaced: true, markdown: window.editorAPI.getContent() };
            })()
            """) { [weak self] result in
            guard let self, self.loadGeneration == generation else { return overtaken() }
            self.awaitingReadBack = false
            guard let answer = result as? [String: Any],
                  let replaced = answer["replaced"] as? Bool,
                  let editorMarkdown = answer["markdown"] as? String
            else {
                self.recoverFromFailedLoad()
                then(true)
                return
            }
            if replaced {
                self.lastKnownMarkdown = markdown
                self.lastExchanged = markdown
                self.markdownAsLoaded = Self.nativeText(editorMarkdown)
                self.hasEdits = false
                self.relinked = nil
                then(true)
                self.applyReviewMarks()
                return
            } else if self.page === asked, self.relinked == nil || !self.hostHasUnseenText {
                // Changed since it was read, so typed into: an edit, which
                // goes to the document though it holds text the page never
                // saw. That text is the one being refused.
                self.hasEdits = true
                self.deliver(pageMarkdown: editorMarkdown)
            }
            then(false)
        }
    }

    func applyStyle(_ style: TipTapTextStyle) {
        guard isReady else { return }
        let command = switch style {
        case .paragraph: "setParagraph()"
        case .heading1: "setHeading(1)"
        case .heading2: "setHeading(2)"
        case .heading3: "setHeading(3)"
        case .bold: "toggleBold()"
        case .italic: "toggleItalic()"
        case .underline: "toggleUnderline()"
        case .strikethrough: "toggleStrike()"
        case .quote: "toggleBlockquote()"
        case .bullet: "toggleBulletList()"
        case .numberedList: "toggleOrderedList()"
        case .indent: "indent()"
        case .outdent: "outdent()"
        }
        evaluate("window.editorAPI.\(command)")
    }

    func insertLink(url: String) {
        guard isReady else { return }
        evaluate("window.editorAPI.insertLink(\(Self.javascriptString(url)))")
    }

    /// TipTap's link command formats a selection. For an empty selection, set a
    /// link mark, type the friendly scripture label through WebKit, then clear the
    /// mark so subsequent typing is ordinary text.
    func insertTextLink(label: String, url: String) {
        guard isReady else { return }
        evaluate("""
            window.editorAPI.insertLink(\(Self.javascriptString(url)));
            document.execCommand('insertText', false, \(Self.javascriptString(label)));
            window.editorAPI.insertLink('');
            """)
    }

    func getSelectedText(completion: @escaping (String) -> Void) {
        guard isReady else {
            completion("")
            return
        }
        evaluate("window.editorAPI.getSelectedText()") { result in
            completion(result as? String ?? "")
        }
    }

    /// What is selected, as WebKit reads it: a line break a break, and
    /// nothing the page keeps out of a selection.
    func getSelectionString(completion: @escaping (String) -> Void) {
        guard isReady else {
            completion("")
            return
        }
        evaluate("String(window.getSelection() || '')") { result in
            completion(result as? String ?? "")
        }
    }

    func insertImage(mediaID: String, caption: String, localURL: URL) {
        guard isReady else { return }
        mayHoldTyping = true
        evaluate("window.editorAPI.insertImage(\(Self.javascriptString(mediaID)), \(Self.javascriptString(caption)), \(Self.javascriptString(localURL.absoluteString)))")
    }

    func insertAudio(mediaID: String, caption: String) {
        guard isReady else { return }
        evaluate("window.editorAPI.insertAudioBlock(\(Self.javascriptString(mediaID)), \(Self.javascriptString(caption)))")
    }

    /// Puts a footnote's marker where the caret is, and its definition with
    /// the writing's others beneath the prose. An empty note is the ordinary
    /// case: the panel opens on the new marker for it to be written in.
    func insertFootnote(id: String, content: String = "") {
        guard isReady else { return }
        evaluate("window.editorAPI.insertFootnote(\(Self.javascriptString(id)), \(Self.javascriptString(content)))")
    }

    // MARK: - Showing a place

    /// A place to show, as `revealMarked` takes it, until the page has loaded
    /// its text. Tried once: refused, the page holds another text, and a
    /// place found in one text is never looked for in a later one.
    private var pendingReveal: String?

    /// Shows a place in the page: the writing's Markdown with a marker at
    /// each edge of it (`LampWritingReview.markedMarkdown(_:ranges:)`). The
    /// caret goes to its start and the place flashes; nothing in the text or
    /// its undo changes. A chat link to the writing leads here.
    func reveal(_ marked: String) {
        pendingReveal = marked
        applyPendingReveal()
    }

    /// Lets go of a place not yet shown.
    func cancelReveal() {
        pendingReveal = nil
    }

    private func applyPendingReveal() {
        guard isReady, hasLoadedContent, let pending = pendingReveal else { return }
        pendingReveal = nil
        // The page's own focus means nothing to the keyboard while the
        // window's first responder is elsewhere: the chat that was clicked.
        if let webView { webView.window?.makeFirstResponder(webView) }
        let argument = Self.javascriptString(editorMarkdown(from: pending))
        evaluate("window.editorAPI.revealMarked ? window.editorAPI.revealMarked(\(argument)) : true")
    }

    /// Puts the caret in the page, and gives it the keyboard.
    func takeCaret() {
        guard isReady, let webView else { return }
        webView.window?.makeFirstResponder(webView)
        evaluate("window.editorAPI.focus()")
    }

    // MARK: - Review marks

    /// Shows the writing's review marks: its Markdown with a marker at each
    /// edge of what is still marked (`LampWritingReview.markedMarkdown`), or
    /// nil for none, and what a restore of each would come to. Kept, and
    /// put back after each load.
    func setReviewMarks(_ marked: String?, changes: [LampWritingReview.Change?] = [], askedIn: AnyHashable? = nil) {
        reviewMarksAskedIn = askedIn
        guard marked != reviewMarks || changes != reviewChanges || pageClearedSinceMarks else { return }
        reviewMarks = marked
        reviewChanges = changes
        applyReviewMarks()
    }

    private func applyReviewMarks() {
        guard isReady, hasLoadedContent else { return }
        pageClearedSinceMarks = false
        // Marks are drawn while a writing is being written, never while it
        // is being read, and the count follows them. Owner's decision,
        // 2026-11-22. Refused here rather than left to each caller not to
        // ask: a page shows a writing in both modes, and the preview takes
        // its page from the same pool the editor does.
        let marks = viewMode == .edit ? reviewMarks : nil
        let argument = marks.map { Self.javascriptString(editorMarkdown(from: $0)) } ?? "null"
        // One to each marked passage, in the order the page finds them. A
        // page from before this takes the marks and ignores the rest.
        let changes = (try? JSONEncoder().encode(reviewChanges))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let askedIn = reviewMarksAskedIn
        evaluate(
            "window.editorAPI.setReviewMarks ? window.editorAPI.setReviewMarks(\(argument), \(changes)) : true"
        ) { [weak self] placed in
            // Both answers, not only the refusal. Whether the marks are
            // drawn is what the writer is told about, and that is this
            // one fact — not whether there are ranges to send, which
            // there are in exactly the cases the page turns down.
            if placed as? Bool == false {
                self?.onReviewMarksRejected?(askedIn)
            } else if placed as? Bool == true {
                self?.onReviewMarksDrawn?(askedIn)
            } else if let partly = placed as? [String: Any], (partly["unshown"] as? Int ?? 0) > 0 {
                self?.onReviewMarksPartlyDrawn?(askedIn, partly["drawn"] as? Int ?? 0)
            }
        }
    }

    /// Hands the page the writing a restore makes, for it to put in place
    /// as one undoable edit of its own, and says what it holds afterwards.
    ///
    /// `expected` is the text the restore was worked out in: the page
    /// refuses unless that is what it is showing, so a press that raced the
    /// writer's typing changes nothing. Nil where it refused, or where the
    /// page is older than this.
    func restoreWording(
        _ markdown: String, expected: String, completion: @escaping (TipTapRestore) -> Void
    ) {
        guard isReady else { return completion(.unsupported) }
        let wanted = Self.javascriptString(editorMarkdown(from: markdown))
        let base = Self.javascriptString(editorMarkdown(from: expected))
        // Whether the page can do this at all is answered apart from
        // whether it would: a page older than this cannot, and the writing
        // is then put in place the way a turn's draft is, while a page that
        // refuses has seen the text move, and nothing should go anywhere.
        let script = "window.editorAPI.restoreWording"
            + " ? { known: true, held: window.editorAPI.restoreWording(\(wanted), \(base)) }"
            + " : { known: false }"
        let generation = loadGeneration
        evaluate(script) { [weak self] answer in
            guard let self, let answer = answer as? [String: Any],
                  answer["known"] as? Bool == true else { return completion(.unsupported) }
            guard let held = answer["held"] as? String else { return completion(.refused) }
            // What the page now holds, known here as soon as it holds it.
            // The host writes the same text back to its binding, and an
            // update that found it newer than this would hand it to the page
            // again as a whole-document replace — a step of the page's undo
            // history that changes nothing, whose undo takes every mark off.
            // Only while no newer text has gone to the page since: that text
            // is what it holds now, and this answer is about the one before.
            let markdown = self.portableMarkdown(from: held)
            if generation == self.loadGeneration {
                self.hasEdits = true
                self.lastKnownMarkdown = markdown
            }
            completion(.done(markdown))
        }
    }

    /// Puts the review commands at the top of the page's context menu while
    /// it shows marks, over a separator.
    fileprivate func addReviewItems(to menu: NSMenu) {
        guard viewMode == .edit, reviewMarks != nil else { return }
        var items: [NSMenuItem] = []
        if onMenuMarkAsReviewed != nil {
            items.append(NSMenuItem(
                title: "Mark as Reviewed", action: #selector(menuMarkAsReviewed(_:)), keyEquivalent: ""
            ))
        }
        if onMenuRestoreWording != nil, menuCanRestoreWording() {
            // Its ellipsis is the promise that nothing changes yet: what
            // would come back is shown first.
            items.append(NSMenuItem(
                title: "Restore Original Wording…", action: #selector(menuRestoreWording(_:)), keyEquivalent: ""
            ))
        }
        guard !items.isEmpty else { return }
        for (index, item) in items.enumerated() {
            item.target = self
            menu.insertItem(item, at: index)
        }
        menu.insertItem(.separator(), at: items.count)
    }

    @objc private func menuMarkAsReviewed(_ item: NSMenuItem) { onMenuMarkAsReviewed?() }

    @objc private func menuRestoreWording(_ item: NSMenuItem) { onMenuRestoreWording?() }

    /// What the page's own selection stands in, for a restore asked for
    /// from the menu rather than from a passage's own button.
    ///
    /// The ids are the page's, given to it with the marks. A selection
    /// that touches a passage the page was told nothing about is reported
    /// as `unnamed`, and is then asked about by its text instead — the
    /// record refuses the lot, with the reason, rather than quietly
    /// putting back the half it can.
    func reviewChangesForSelection(completion: @escaping (TipTapReviewSelection?) -> Void) {
        guard isReady else { return completion(nil) }
        evaluate(
            "window.editorAPI.reviewChangesForSelection ? window.editorAPI.reviewChangesForSelection() : null"
        ) { [weak self] result in
            guard let self, let body = result as? [String: Any] else { return completion(nil) }
            // One string, comma separated, as the page names a passage
            // everywhere else. Read as a list it was always empty, and
            // the menu's restore said nothing was selected.
            let ids: [String]
            if let named = body["ids"] as? String {
                ids = named.split(separator: ",").map(String.init)
            } else {
                ids = (body["ids"] as? [String]) ?? []
            }
            completion(TipTapReviewSelection(
                ids: ids,
                unnamed: body["unnamed"] as? Bool ?? false,
                isCaret: body["caret"] as? Bool ?? false,
                marked: (body["markdown"] as? String).map(self.portableMarkdown(from:)),
                pageText: (body["plain"] as? String).map(self.portableMarkdown(from:))
            ))
        }
    }

    /// Shows the next marked passage after the selection, or the one
    /// before it, wrapping at either end; false where there are none or
    /// the page is older than this.
    func goToReviewMark(forward: Bool, completion: ((Bool) -> Void)? = nil) {
        guard isReady else { return completion?(false) ?? () }
        evaluate(
            "window.editorAPI.goToReviewMark ? window.editorAPI.goToReviewMark(\(forward)) : false"
        ) { moved in
            completion?(moved as? Bool ?? false)
        }
    }

    /// The selection as the writing's Markdown with markers at its edges,
    /// for clearing what of the marks it covers; nil outside the visual
    /// page or before it is ready.
    func reviewMarkdownForSelection(completion: @escaping (TipTapReviewClear?) -> Void) {
        guard isReady else { return completion(nil) }
        evaluate("window.editorAPI.reviewMarkdownForSelection ? window.editorAPI.reviewMarkdownForSelection() : null") { [weak self] result in
            guard let self else { return completion(nil) }
            if let marked = result as? String {
                return completion(TipTapReviewClear(marked: self.portableMarkdown(from: marked), pageText: nil))
            }
            completion((result as? [String: Any]).flatMap(self.reviewClear(from:)))
        }
    }

    /// A clear as the page sends it: `markdown`, marked, and `plain`, the
    /// same document unmarked, both made portable as the page's reported
    /// text is. A page from before `plain` sends the marked text alone.
    private func reviewClear(from body: [String: Any]) -> TipTapReviewClear? {
        guard let marked = body["markdown"] as? String else { return nil }
        return TipTapReviewClear(
            marked: portableMarkdown(from: marked),
            pageText: (body["plain"] as? String).map(portableMarkdown(from:))
        )
    }

    func insertHorizontalRule() {
        guard isReady else { return }
        evaluate("window.editorAPI.insertHorizontalRule()")
    }

    func insertTable(rows: Int, columns: Int) {
        guard isReady else { return }
        evaluate("window.editorAPI.insertTable(\(rows), \(columns), true)")
    }

    func removeLink() {
        guard isReady else { return }
        evaluate("window.editorAPI.removeLink()")
    }

    func setMediaMap(_ map: [String: String]) {
        shownMediaMap = map
        guard isReady else {
            pendingMediaMap = map
            return
        }
        // Every host update calls this; only a real change is worth a round
        // trip into the page.
        guard appliedMediaMap != map else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: map),
              let json = String(data: data, encoding: .utf8) else { return }
        appliedMediaMap = map
        evaluate("window.editorAPI.setMediaMap(\(json))")
    }

    /// Pages are pooled per kind of editor, and every editor of one kind says
    /// the same thing, so one without its own leaves the bundle's default.
    func setPlaceholder(_ text: String?) {
        guard let text else { return }
        shownPlaceholder = text
        guard isReady else {
            pendingPlaceholder = text
            return
        }
        evaluate("window.editorAPI.setPlaceholder(\(Self.javascriptString(text)))")
    }

    func setFootnoteClicks(_ behaviour: TipTapFootnoteClicks) {
        shownFootnoteClicks = behaviour
        guard isReady else {
            pendingFootnoteClicks = behaviour
            return
        }
        guard appliedFootnoteClicks != behaviour else { return }
        appliedFootnoteClicks = behaviour
        evaluate("window.editorAPI.setFootnoteClicks('\(behaviour.rawValue)')")
    }

    func setFontSize(_ size: Double) {
        shownFontSize = size
        guard isReady else {
            pendingFontSize = size
            return
        }
        guard appliedFontSize != size else { return }
        appliedFontSize = size
        evaluate("window.editorAPI.setFontSize(\(Int(size)))")
    }

    func setTheme(isDark: Bool) {
        shownTheme = isDark
        guard isReady else {
            pendingTheme = isDark
            return
        }
        // Every host update calls this; only a real change is worth a round trip
        // into the page.
        guard appliedTheme != isDark else { return }
        appliedTheme = isDark
        evaluate("window.editorAPI.setTheme(\(isDark))")
    }

    /// Paints the page the colour the surrounding window is painted, so the visual
    /// editor sits in the window rather than as a black rectangle inside it. The
    /// bundled stylesheet hardcodes pure black for its dark theme, which is far
    /// darker than any native surface beside it.
    ///
    /// Only needed when the appearance changes after load; the same style is
    /// already injected at document start so the first paint never flashes.
    func setBackgroundColor(_ cssColor: String) {
        shownBackgroundColor = cssColor
        guard isReady else {
            pendingBackgroundColor = cssColor
            return
        }
        guard appliedBackgroundColor != cssColor else { return }
        appliedBackgroundColor = cssColor
        evaluate("window.editorAPI.setBackgroundColor(\(Self.javascriptString(cssColor)))")
    }

    /// Sets the writing in the face the host reads it in. Only the writing
    /// page's own stylesheet (`writingPageStyleScript`) gives the class a
    /// meaning, so a compact note editor is never restyled by it.
    func setProseTypeface(_ typeface: ProseTypeface?) {
        shownProseTypeface = .some(typeface)
        guard isReady else {
            pendingProseTypeface = .some(typeface)
            return
        }
        guard appliedProseTypeface != .some(typeface) else { return }
        appliedProseTypeface = .some(typeface)
        evaluate("document.documentElement.classList.toggle('lamp-serif', \(typeface == .serif))")
    }

    /// How wide the writing page is, edge to edge: the `max-width` of
    /// `writingPageStyleScript`. Fixed, whatever the text size: it is the
    /// width 35 `em`s and the 56-point sides made at the default size, 17,
    /// when the column was in `em`s and narrowed as the type shrank — which
    /// read as the margins closing in (owner, 2026-11-28).
    static let writingPageWidth: CGFloat = 784

    /// How far in from the page's edges its text starts while it is read:
    /// the bundle's padding in read mode, which takes the place of the
    /// 56-point sides above.
    static let readingPageSideInset: CGFloat = 16

    /// The writing editor's page, set as a page rather than a form.
    ///
    /// The bundle is built for a phone: prose runs edge to edge inside a 16pt
    /// margin, which on a Mac window made lines of 150 characters. Here the
    /// text sits in a centred column of about 70 characters, with the leading
    /// and list spacing of the preview, so writing and reading look alike.
    /// The column is a fixed width, so changing the size changes the type and
    /// not the page: smaller type sets more words to the line.
    /// Every rule leads with `html`: this sheet goes in at document start,
    /// before the bundle's, which would otherwise win each tie.
    ///
    /// The editor's size setting is shared with the Markdown surface, which
    /// starts smaller because monospaced text reads larger; the visual page
    /// is scaled back up by that difference (15 → 17) so it opens at the
    /// size the writing is read at.
    static let writingPageStyleScript = """
    (function () {
      var style = document.createElement('style');
      style.id = 'lamp-writing-page';
      style.textContent = [
        'html #tiptap-editor { font-size: calc(var(--font-size) * 1.13); max-width: \(Int(writingPageWidth))px;',
        '  margin: 0 auto; padding: 48px 56px 160px; }',
        // A warm page can take its writing in makeNSView, before SwiftUI
        // gives it a frame. With no room between the two 56pt sides WebKit
        // wraps every letter onto a line of its own on the first layout.
        // Use the normal column until the viewport has room for text.
        '@media (max-width: 112px) { html #tiptap-editor { width: \(Int(writingPageWidth))px; } }',
        'html.lamp-serif .tiptap { font-family: ui-serif, "New York", "Iowan Old Style", Georgia, serif; }',
        'body:not(.dark) { --text-color: #1f1f21 !important; }',
        'body.dark { --text-color: rgba(255, 255, 255, 0.88) !important; }',
        'html .tiptap p { line-height: 1.7; margin-bottom: 0.85em; }',
        'html .tiptap ul, html .tiptap ol { padding-left: 1.35em; margin-bottom: 0.9em; }',
        'html .tiptap li { line-height: 1.65; margin-bottom: 0.4em; padding-left: 0.15em; }',
        'html .tiptap li > ul, html .tiptap li > ol { margin-top: 0.4em; }',
        'html .tiptap li::marker { color: color-mix(in srgb, var(--text-color) 62%, transparent); }',
        'html .tiptap h1, html .tiptap h2, html .tiptap h3 { letter-spacing: -0.01em; }',
        'html .tiptap h1 { font-size: 1.95em; line-height: 1.2; margin-top: 1.3em; margin-bottom: 0.5em; }',
        'html .tiptap h2 { font-size: 1.5em; line-height: 1.25; margin-top: 1.3em; margin-bottom: 0.45em; }',
        'html .tiptap h3 { font-size: 1.22em; margin-top: 1.15em; }',
        'html .tiptap > :first-child { margin-top: 0; }',
        'html .tiptap blockquote { padding: 10px 16px; border-left-width: 3px; }',
        // What the writing assistant changed that the writer has not yet
        // read (the bundle's review-marks.js): a wash and a dotted rule,
        // a check in the margin to clear a paragraph, none while presenting.
        'html .review-mark { background: rgba(232, 176, 44, 0.22); border-bottom: 1px dotted rgba(178, 120, 0, 0.7); }',
        // Not a target: a pointer on the bar, an uneditable box in the line,
        // landed inside it, and WebKit then put the selection at the line's
        // start, or held it short of the bar. Passed through, it lands in
        // the text beside it.
        'html .review-point { display: inline-block; width: 0; height: 1.1em; vertical-align: text-bottom; border-left: 2px solid rgba(178, 120, 0, 0.7); margin: 0 1px; pointer-events: none; }',
        // In a block of text, inline at its first line's start, and taking
        // no room in the line: no width, its margins giving back what its
        // box takes (the ✓ alone, -30 + 22 + 8; with the ↺ beside it,
        // -56 + 22 + 4 and 0 + 22 + 8), and no height, its margins above
        // and below giving back the circle's (-11 + 22 - 11), so a line
        // shorter than the circle (small type, a note's) keeps its height,
        // and the first line is laid out as it is once the marks are
        // cleared. The box is still the circle, so what is placed by it
        // (the restore offer's panel, a focus ring) lands round the circle.
        // Inline so that `vertical-align: middle` sets it on the middle of
        // the line's lower-case letters: centred on the line's box instead,
        // in a serif whose letters sit low in their line, the buttons rode
        // high of the words.
        // Lifted two points, circle and mark together, where the circle's
        // middle is the middle of the line's lower-case letters: the lift was
        // the mark's alone, by padding, and left it high in its own circle
        // (owner, 2026-11-25; measured 1.6 and 2.4 points high).
        'html .ProseMirror .review-clear, html .ProseMirror .review-restore { position: relative; display: inline-flex; align-items: center; justify-content: center; vertical-align: middle; transform: translateY(-2px); box-sizing: border-box; width: 22px; height: 22px; padding: 0; border-radius: 11px; border: none; background: transparent; color: rgba(178, 120, 0, 0.8); font: inherit; cursor: pointer; user-select: none; }',
        'html .ProseMirror .review-clear { margin: -11px 8px -11px -30px; }',
        'html .ProseMirror .review-restore { margin: -11px 8px -11px 0; }',
        // With a ↺ beside it, which is shown only while editing, further out.
        'html body.mode-edit .ProseMirror .review-clear:has(~ .review-restore) { margin: -11px 4px -11px -56px; }',
        // Drawn marks rather than characters: a character's ink sits where
        // its font puts it, and no face put a ✓ or a ↺ in the middle of its
        // box. These are centred in the circle to a tenth of a point.
        'html .ProseMirror .review-clear::before, html .ProseMirror .review-restore::before { content: ""; width: 14px; height: 14px; background: currentColor; -webkit-mask: center / contain no-repeat; }',
        'html .ProseMirror .review-clear::before { -webkit-mask-image: url("data:image/svg+xml;base64,PHN2ZyB4bWxucz0naHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmcnIHZpZXdCb3g9JzAgMCAxNiAxNic+PHBhdGggZD0nTTMuNiA4LjQgNi42IDExLjQgMTIuNCA0LjgnIGZpbGw9J25vbmUnIHN0cm9rZT0nYmxhY2snIHN0cm9rZS13aWR0aD0nMS45JyBzdHJva2UtbGluZWNhcD0ncm91bmQnIHN0cm9rZS1saW5lam9pbj0ncm91bmQnLz48L3N2Zz4="); }',
        'html .ProseMirror .review-clear:hover, html .ProseMirror .review-restore:hover { background: rgba(232, 176, 44, 0.22); }',
        // A focus ring round the circle, for a writer moving by keyboard: on
        // the button, which fills the circle (the page's reviewButton).
        'html .ProseMirror :is(.review-clear, .review-restore) > button:focus-visible { outline: 2px solid -webkit-focus-ring-color; outline-offset: 1px; }',
        // A list item's buttons sit past its bullet, not on it: the list's
        // indent (1.35em) and the item's (0.15em) further into the margin,
        // in the item's own em, taken where the item is and handed down
        // as a length: in the button's em, a heading in the item, its
        // type twice the size, moved them off the window's edge. Still
        // taking no width: what goes out on the left comes back on the
        // right.
        '@property --lamp-review-item-em { syntax: "<length>"; inherits: true; initial-value: 0px; }',
        'html .tiptap li { --lamp-review-item-em: 1em; }',
        'html .ProseMirror li .review-clear { margin-left: calc(-30px - 1.5 * var(--lamp-review-item-em)); margin-right: calc(8px + 1.5 * var(--lamp-review-item-em)); }',
        'html body.mode-edit .ProseMirror li .review-clear:has(~ .review-restore) { margin-left: calc(-56px - 1.5 * var(--lamp-review-item-em)); margin-right: 4px; }',
        'html .ProseMirror li .review-restore { margin-right: calc(8px + 1.5 * var(--lamp-review-item-em)); }',
        // Beside a rule, a picture or an audio block, which has no line to
        // stand in, at the top of the page or in a quote, a list item or a
        // cell: out of the flow there, where the block starts, or inline
        // they took a line of their own above it, which went when they did.
        // Centred on the first line's box.
        'html body :is(.ProseMirror, blockquote, li, td, th) > .review-clear, html body :is(.ProseMirror, blockquote, li, td, th) > .review-restore { position: absolute; float: none; transform: none; margin: calc((1lh - 22px) / 2) 0 0 -30px; }',
        'html body.mode-edit :is(.ProseMirror, blockquote, li, td, th) > .review-clear:has(~ .review-restore) { margin: calc((1lh - 22px) / 2) 0 0 -56px; }',
        // More particular than the rule above, or a list item's offset lost
        // to it and the ✓ and ↺ came apart.
        'html body .ProseMirror li > .review-clear, html body .ProseMirror li > .review-restore { margin-left: calc(-30px - 1.5 * var(--lamp-review-item-em)); }',
        'html body.mode-edit .ProseMirror li > .review-clear:has(~ .review-restore) { margin-left: calc(-56px - 1.5 * var(--lamp-review-item-em)); }',
        // In a quote inside a list item, the quote's own offset, not the
        // item's: later than the item's rule, and as particular, so the ✓
        // does not take the item's offset and the ↺ the quote's.
        'html body.mode-edit .ProseMirror blockquote > .review-clear:has(~ .review-restore) { margin-left: -56px; }',
        // In a quote, in the same column as the page's: the quote's rule and
        // padding (3 + 16, set above) further out, or its ✓ stood inside it,
        // 19 points in from every other (owner, 2026-11-26). Still taking no
        // width. Only in a quote of the page's own, not one in a list item or
        // a cell, which have offsets and sides of their own.
        'html .ProseMirror > blockquote > :not(ul, ol, blockquote) > .review-clear { margin-left: -49px; margin-right: 27px; }',
        'html body.mode-edit .ProseMirror > blockquote > :not(ul, ol, blockquote) > .review-clear:has(~ .review-restore) { margin-left: -75px; margin-right: 4px; }',
        'html .ProseMirror > blockquote > :not(ul, ol, blockquote) > .review-restore { margin-right: 27px; }',
        'html body .ProseMirror > blockquote > :is(.review-clear, .review-restore) { margin-left: -49px; }',
        'html body.mode-edit .ProseMirror > blockquote > .review-clear:has(~ .review-restore) { margin-left: -75px; }',
        // In a cell, which has no margin to stand in: at its right instead,
        // the ✓ outermost, measured from the cell, which is placed for it.
        'html .tiptap :is(td, th) { position: relative; }',
        'html body .ProseMirror :is(td, th) > .review-clear, html body .ProseMirror :is(td, th) :is(blockquote, li) > .review-clear { left: auto; right: 4px; }',
        'html body .ProseMirror :is(td, th) > .review-restore, html body .ProseMirror :is(td, th) :is(blockquote, li) > .review-restore { left: auto; right: 30px; }',
        // A table's cell has no margin of its own to hold them, so there
        // they go at the right of its first line, as the phone has them,
        // and its words wrap a little sooner: in the margin, a cell's
        // buttons sat over the cell before it.
        'html .ProseMirror :is(td, th) .review-clear, html .ProseMirror :is(td, th) .review-restore { float: right; margin: calc((1lh - 22px) / 2) 0 0 4px; }',
        'html body.mode-edit .ProseMirror :is(td, th) .review-clear:has(~ .review-restore) { margin: calc((1lh - 22px) / 2) 0 0 4px; }',
        // A rule, an image or an audio block the assistant changed, which has
        // no words to wash: the block itself.
        'html .review-mark-block { background: rgba(232, 176, 44, 0.22); outline: 1px dotted rgba(178, 120, 0, 0.7); outline-offset: 4px; }',
        'html body.dark .review-mark-block { background: rgba(240, 190, 70, 0.2); outline-color: rgba(240, 190, 70, 0.75); }',
        'html body.mode-present .review-mark-block { background: none; outline: none; }',
        'html body.dark .review-mark { background: rgba(240, 190, 70, 0.2); border-bottom-color: rgba(240, 190, 70, 0.75); }',
        'html body.dark .review-point { border-left-color: rgba(240, 190, 70, 0.75); }',
        'html body.dark .ProseMirror .review-clear { color: rgba(240, 190, 70, 0.85); }',
        // Putting the assistant's wording back: a ↺ beside the ✓, the
        // passage it would change shown stronger while its offer is open,
        // and what it would do written out — for a passage the assistant
        // only took words out of, that is the one way to see it.
        // Its glyph; drawn as the tick's is, above.
        'html .ProseMirror .review-restore::before { -webkit-mask-image: url("data:image/svg+xml;base64,PHN2ZyB4bWxucz0naHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmcnIHZpZXdCb3g9JzAgMCAxNiAxNic+PHBhdGggZD0nTTQuMSA1LjJBNS4yIDUuMiAwIDEgMSAyLjkgOScgZmlsbD0nbm9uZScgc3Ryb2tlPSdibGFjaycgc3Ryb2tlLXdpZHRoPScxLjcnIHN0cm9rZS1saW5lY2FwPSdyb3VuZCcvPjxwYXRoIGQ9J00zLjQgMi42IDMuOSA1LjYgNi45IDUuMScgZmlsbD0nbm9uZScgc3Ryb2tlPSdibGFjaycgc3Ryb2tlLXdpZHRoPScxLjcnIHN0cm9rZS1saW5lY2FwPSdyb3VuZCcgc3Ryb2tlLWxpbmVqb2luPSdyb3VuZCcvPjwvc3ZnPg=="); }',
        'html .review-mark.review-current { background: rgba(232, 176, 44, 0.42); border-bottom-style: solid; }',
        'html .review-point.review-current { border-left-width: 3px; box-shadow: 0 0 0 2px rgba(232, 176, 44, 0.35); }',
        // Placed by the page, which measures it and sets left and top
        // against the document: absolute, and no transform or padding on
        // anything it hangs from, or it lands somewhere else.
        'html .review-popover { position: absolute; z-index: 20; max-width: 22em; padding: 10px 12px; border: 1px solid rgba(0, 0, 0, 0.14); border-radius: 10px; background: #FFFFFF; box-shadow: 0 6px 22px rgba(0, 0, 0, 0.18); font-size: 0.86em; line-height: 1.45; overflow-y: auto; }',
        'html .review-popover-item + .review-popover-item { margin-top: 10px; padding-top: 10px; border-top: 1px solid rgba(0, 0, 0, 0.09); }',
        'html .review-popover-label { font-size: 0.82em; letter-spacing: 0.04em; text-transform: uppercase; color: rgba(0, 0, 0, 0.5); }',
        // The two sides hold real blocks — the previewed paragraphs, list
        // items and quotations, serialised — so they are flattened to read
        // as lines of a panel rather than as a document inside one.
        'html .review-popover-text > * { margin: 0; font-size: inherit; line-height: inherit; padding-left: 0; border: none; }',
        'html .review-popover-text > * + * { margin-top: 0.4em; }',
        'html .review-popover-text.is-marked:not(.is-empty) > * { background: rgba(232, 176, 44, 0.22); }',
        'html .review-popover-text.is-empty, html .review-popover-reason { font-style: italic; color: rgba(0, 0, 0, 0.55); }',
        'html .review-popover-restore { margin-top: 8px; padding: 4px 12px; border: none; border-radius: 12px; background: rgba(232, 176, 44, 0.3); color: inherit; font: inherit; font-size: 0.95em; cursor: pointer; }',
        'html .review-popover-restore:hover { background: rgba(232, 176, 44, 0.45); }',
        'html body.dark .ProseMirror .review-restore { color: rgba(240, 190, 70, 0.85); }',
        'html body.dark .review-mark.review-current { background: rgba(240, 190, 70, 0.38); }',
        'html body.dark .review-popover { border-color: rgba(255, 255, 255, 0.16); background: #2A2A2C; box-shadow: 0 6px 22px rgba(0, 0, 0, 0.5); }',
        'html body.dark .review-popover-item + .review-popover-item { border-top-color: rgba(255, 255, 255, 0.12); }',
        'html body.dark .review-popover-label { color: rgba(255, 255, 255, 0.55); }',
        'html body.dark .review-popover-text.is-marked:not(.is-empty) > * { background: rgba(240, 190, 70, 0.2); }',
        'html body.dark .review-point.review-current { box-shadow: 0 0 0 2px rgba(240, 190, 70, 0.3); }',
        'html body.dark .review-popover-text.is-empty, html body.dark .review-popover-reason { color: rgba(255, 255, 255, 0.6); }',
        'html body.dark .review-popover-restore { background: rgba(240, 190, 70, 0.26); }',
        'html body.dark .review-popover-restore:hover { background: rgba(240, 190, 70, 0.4); }',
        'html body.mode-present .review-mark { background: none; border-bottom: none; }',
        'html body.mode-present .review-mark.review-current { background: none; }',
        'html body.mode-present .review-point, html body.mode-present .review-clear { display: none; }',
        // Read mode saves nothing, so nothing there may change the writing.
        'html body.mode-present .review-restore, html body:not(.mode-edit) .review-restore { display: none; }',
        'html body.mode-present .review-popover, html body:not(.mode-edit) .review-popover { display: none; }'
      ].join('\\n');
      (document.head || document.documentElement).appendChild(style);
    })();
    """

    /// Overrides the stylesheet's `--bg-color` from a `<style>` element the host
    /// owns, at document start, before the bundle's own `setBackgroundColor` can
    /// run. It writes the same element. `!important` is what lets one rule
    /// survive the theme class being toggled underneath it.
    static func backgroundStyleScript(cssColor: String) -> String {
        """
        (function () {
          var id = 'lamp-host-background';
          var style = document.getElementById(id);
          if (!style) {
            style = document.createElement('style');
            style.id = id;
            (document.head || document.documentElement).appendChild(style);
          }
          // Without a scheme WebKit draws a white scroll bar in dark mode, where
          // macOS always shows scroll bars. Set on the element, as the
          // bundle's own `setBackgroundColor` writes the style above again.
          document.documentElement.style.colorScheme = 'light dark';
          style.textContent =
            'body, body.dark { --bg-color: \(cssColor) !important; }';
        })();
        """
    }

    /// Whether the page draws its own caret. Off, WebKit's is shown, as it
    /// was before.
    static let drawsCaret = true

    /// The caret, drawn the height of its letters.
    ///
    /// WebKit draws its caret the height of the line box, the leading with
    /// it, so at the writing's 1.7 spacing it ran down into the gap below its
    /// line, where the review marks, a span's background, sit on the letters
    /// alone (owner, 2026-11-25). This caret is a bar placed from the
    /// collapsed selection's own rectangle, which WebKit gives at the
    /// letters' height, once a frame at most and by transform, blinking by
    /// animation. Measured in the writing page: 18 µs an update, at most once
    /// a frame, against about 700 µs a keystroke costs the page, and none
    /// while idle.
    ///
    /// WebKit's caret is kept wherever this one could be wrong: beside right
    /// to left letters, where which side of a boundary it stands is WebKit's
    /// to judge; where a line wraps, whose end and the next line's start are
    /// one place in the text, so that only WebKit knows which line the caret
    /// is on (the place's own rectangle is always the next line's, and a
    /// click past a line's end drew the caret at the start of the next line:
    /// owner, 2026-11-26); in an empty block, or anywhere the rectangle is
    /// not one; while an input method composes; and where it would leave a
    /// box that clips it. The selection is WebKit's: drawing it as the system does
    /// needed a box a line, and the edge cases (tables, empty paragraphs,
    /// the footnote popover) outweighed the gain (owner, 2026-11-25).
    static let drawnCaretScript = #"""
    (function () {
      if (window.__lampDrawnCaret) return;
      window.__lampDrawnCaret = true;
      var html = document.documentElement;
      var style = document.createElement('style');
      style.id = 'lamp-drawn-caret';
      style.textContent = [
        'html.lamp-drawn-caret .ProseMirror[contenteditable="true"] { caret-color: transparent !important; }',
        '#lamp-caret { position: fixed; left: 0; top: 0; width: 2px; height: 0; border-radius: 1px; background: var(--accent-color, #007aff); pointer-events: none; z-index: 2147483000; display: none; will-change: transform; }'
      ].join('\n');
      html.appendChild(style);

      var caret = null;
      var blink = null;
      var frame = 0;
      var composing = false;
      var shown = { x: NaN, y: NaN, h: NaN };
      var barVisible = false;
      // Text moved under a caret that did not: a picture loading above it, or
      // the writing changed from outside. Each editor is watched once it first
      // holds the selection.
      var resized = window.ResizeObserver ? new ResizeObserver(function () { soon(); }) : null;
      // Right to left letters, where a caret's side of a boundary is WebKit's to
      // judge: Hebrew, Arabic and the like.
      var rtl = /[֐-ࣿיִ-﷿ﹰ-﻿]/;

      // The nearest box that clips the editor, found once per editor: the
      // footnote popover's scrolling body, or none for the page itself.
      function clipperOf(root) {
        if (root.__lampClipper !== undefined) return root.__lampClipper;
        var clipper = null;
        for (var el = root; el && el !== document.body && el !== html; el = el.parentElement) {
          var overflow = getComputedStyle(el).overflowY;
          if (overflow !== 'visible') { clipper = el; break; }
        }
        root.__lampClipper = clipper;
        return clipper;
      }

      // The rectangle of the letter on one side of a place in a text node, or
      // of the nearest letter across the node's edge within the same block.
      function letterBeside(node, offset, before) {
        var text = node, at = offset;
        if (before ? at === 0 : at >= text.data.length) {
          var block = node.parentElement && node.parentElement.closest('p, li, h1, h2, h3, h4, h5, h6, blockquote, td, th, pre, .footnote-definition');
          if (!block) return null;
          var walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT);
          walker.currentNode = node;
          do { text = before ? walker.previousNode() : walker.nextNode(); } while (text && text.data.length === 0);
          if (!text) return null;
          at = before ? text.data.length : 0;
        }
        var letter = document.createRange();
        letter.setStart(text, before ? at - 1 : at);
        letter.setEnd(text, before ? at : at + 1);
        var rects = letter.getClientRects();
        return rects.length ? rects[before ? rects.length - 1 : 0] : null;
      }

      // Whether a place stands where a line wraps: the letters either side of
      // it on different lines.
      function atWrap(node, offset) {
        var before = letterBeside(node, offset, true);
        var after = before && letterBeside(node, offset, false);
        if (!before || !after || before.height === 0 || after.height === 0) return false;
        return (after.top + after.bottom) / 2 > before.bottom;
      }

      function rootOf(node) {
        var element = node && (node.nodeType === 1 ? node : node.parentElement);
        return element ? element.closest('.ProseMirror') : null;
      }

      function caretElement() {
        if (caret || !document.body) return caret;
        caret = document.createElement('div');
        caret.id = 'lamp-caret';
        caret.setAttribute('aria-hidden', 'true');
        document.body.appendChild(caret);
        blink = caret.animate(
          [{ opacity: 1 }, { opacity: 1, offset: 0.5 }, { opacity: 0, offset: 0.5 }, { opacity: 0 }],
          { duration: 1000, iterations: Infinity }
        );
        return caret;
      }

      function update() {
        frame = 0;
        var current = document.getSelection();
        var range = current && current.rangeCount ? current.getRangeAt(0) : null;
        var root = range ? rootOf(range.commonAncestorContainer) : null;
        var focused = !!root && document.hasFocus() && document.activeElement === root;
        if (root && resized && !root.__lampWatched) { root.__lampWatched = true; resized.observe(root); }

        // The caret, where it can be measured with certainty; elsewhere WebKit's.
        var rect = null;
        if (focused && range.collapsed && root.isContentEditable && !composing) {
          var node = range.startContainer;
          var near = node.nodeType === 3
            ? node.data.slice(Math.max(0, range.startOffset - 1), range.startOffset + 1)
            : '';
          if (node.nodeType === 3 && !rtl.test(near)) {
            var rects = range.getClientRects();
            if (rects.length === 1 && rects[0].height > 0 && !atWrap(node, range.startOffset)) rect = rects[0];
            // Scrolled out of a box that clips it, WebKit's caret is clipped
            // with the text; this one would float over whatever is there.
            var clipper = rect && clipperOf(root);
            if (clipper) {
              var box = clipper.getBoundingClientRect();
              if (rect.top < box.top || rect.bottom > box.bottom || rect.left < box.left - 1 || rect.right > box.right + 1) rect = null;
            }
          }
        }
        var bar = rect ? caretElement() : caret;
        if (rect && bar) {
          var x = rect.left - 1, y = rect.top, h = rect.height;
          if (x !== shown.x || y !== shown.y || h !== shown.h) {
            bar.style.height = h + 'px';
            bar.style.transform = 'translate(' + x + 'px,' + y + 'px)';
            shown = { x: x, y: y, h: h };
            // Solid while it moves, as the system's is while typing.
            if (blink) blink.currentTime = 0;
          }
          if (!barVisible) { bar.style.display = 'block'; barVisible = true; }
          html.classList.toggle('lamp-drawn-caret', true);
        } else {
          if (bar && barVisible) { bar.style.display = 'none'; barVisible = false; }
          shown = { x: NaN, y: NaN, h: NaN };
          html.classList.toggle('lamp-drawn-caret', false);
        }
      }

      function soon() {
        if (!frame) frame = requestAnimationFrame(update);
      }

      document.addEventListener('selectionchange', soon);
      document.addEventListener('input', soon, true);
      document.addEventListener('focusin', soon, true);
      document.addEventListener('focusout', soon, true);
      document.addEventListener('scroll', soon, true);
      document.addEventListener('compositionstart', function () { composing = true; soon(); }, true);
      document.addEventListener('compositionend', function () { composing = false; soon(); }, true);
      window.addEventListener('focus', soon);
      window.addEventListener('blur', soon);
      window.addEventListener('resize', soon);
      // The text size and the typeface are set on the root element, as a
      // property and a class, and move every line without resizing the
      // editor. Watched there alone, which typing never touches.
      // This script's own classes are set there too, so each is changed
      // only by toggle with a force, which writes nothing when nothing
      // changes: add and remove write the attribute every time, and every
      // update would have scheduled the next.
      new MutationObserver(soon).observe(html, { attributes: true, attributeFilter: ['style', 'class'] });
    })();
    """#

    /// Leaves ⇧⌘I to View, which shows and hides the study tools with it. The
    /// page's keymap has ⌘I make italic with Shift held too, and a key it
    /// takes never reaches the menus.
    static let studyToolsKeyScript = """
    window.addEventListener('keydown', function (event) {
      if (event.metaKey && event.shiftKey && !event.ctrlKey && !event.altKey && event.key.toLowerCase() === 'i') {
        event.stopImmediatePropagation();
      }
    }, true);
    """

    /// Reports the first frame the page actually produces.
    ///
    /// Two nested animation frames is the reliable "we have painted" signal: the
    /// first is scheduled before the upcoming paint, the second runs after it.
    /// Waiting for the document to parse first means that paint includes the
    /// styled background rather than an empty viewport.
    static let firstPaintScript = """
    (function () {
      function signalPainted() {
        requestAnimationFrame(function () {
          requestAnimationFrame(function () {
            try {
              window.webkit.messageHandlers.tiptapBridge.postMessage({
                type: 'painted'
              });
            } catch (error) {}
          });
        });
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', signalPainted);
      } else {
        signalPainted();
      }
    })();
    """

    private func editorMarkdown(from portableMarkdown: String) -> String {
        LampPortableDevotionalMedia.editorMarkdown(from: portableMarkdown)
    }

    /// Text the page sent, as a native Swift string.
    ///
    /// WebKit hands the page's strings over as UTF-16 `NSString`s, and a Swift
    /// string bridged from one compares by reading it a character at a time
    /// through Core Foundation, normalizing as it goes: half a millisecond
    /// for each comparison of a 45 KB writing, against a hundredth of one
    /// for two native strings. The writing's text is compared over and over
    /// in a view update — by SwiftUI for every view, binding, task and
    /// change handler that holds it, and by the editor's own dirty check —
    /// and with the bridged text those comparisons took most of the main
    /// thread as typing went on after a pause. One copy here, about a tenth
    /// of a millisecond for the same writing, makes each of them a byte
    /// comparison. The units are read whole and decoded as Swift decodes any
    /// UTF-16, so a lone surrogate reads as U+FFFD, as it did bridged.
    static func nativeText(_ text: String) -> String {
        if text.isContiguousUTF8 { return text }
        let units = text as NSString
        let length = units.length
        guard length > 0 else { return "" }
        return withUnsafeTemporaryAllocation(of: UInt16.self, capacity: length) { buffer in
            units.getCharacters(buffer.baseAddress!, range: NSRange(location: 0, length: length))
            return String(decoding: UnsafeBufferPointer(buffer), as: UTF16.self)
        }
    }

    private func portableMarkdown(from editorMarkdown: String) -> String {
        let markdown = LampPortableDevotionalMedia.portableMarkdown(
            from: Self.nativeText(editorMarkdown),
            devotionalID: relinked?.mediaScopeID ?? mediaScopeID,
            richMediaIDs: richMediaIDs.union(relinked?.richMediaIDs ?? [])
        )
        return relinked?.relink(markdown) ?? markdown
    }

    /// Runs `script` in the page. Without a page there is no result, and the
    /// completion is still called, with none: a caller waiting on an answer
    /// must always get one.
    private func evaluate(_ script: String, completion: ((Any?) -> Void)? = nil) {
        guard let webView else {
            completion?(nil)
            return
        }
        webView.evaluateJavaScript(script) { result, error in
            if let error {
                NSLog("TipTap JavaScript error: %@", error.localizedDescription)
            }
            completion?(result)
        }
    }

    nonisolated fileprivate static func javascriptString(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let result = String(data: data, encoding: .utf8) else { return "\"\"" }
        return result
    }

    /// The page's `{ count, current }`. Anything else, such as a script that
    /// failed, finds nothing.
    fileprivate static func findStatus(from result: Any?) -> WritingFindStatus {
        guard let result = result as? [String: Any] else { return .noMatches }
        return WritingFindStatus(
            count: (result["count"] as? Int) ?? 0,
            current: (result["current"] as? Int) ?? 0
        )
    }
}

/// The bundle searches the document as it is shown, a block at a time, so
/// what the find bar finds in the visual editor is the text a reader sees.
extension TipTapEditorCoordinator {
    /// Shows the writing as `mode` does.
    ///
    /// The page has had this all along — our bundle is the phone's build,
    /// and the phone has read a writing in the page since it had modes. The
    /// Mac simply never called it, and drew a reader of its own instead.
    func setViewMode(_ mode: TipTapViewMode) {
        guard viewMode != mode else { return }
        viewMode = mode
        tellCaretLater()
        guard isReady else { return }
        applyViewMode()
    }

    fileprivate func applyViewMode() {
        evaluate("window.editorAPI.setMode(\"\(viewMode.rawValue)\")")
        // The page leaves 200 points above a writing it is reading, for the
        // phone, where a floating header lies over the page. Here the
        // writing's own header is a band above it with a rule under it, so
        // that much space read as the page having failed to draw.
        let top = viewMode == .read ? 24 : 0
        evaluate(
            "document.documentElement.style.setProperty('--read-top-padding', '\(top)px')"
        )
        // Going into read takes the marks off, and coming out puts back
        // whatever this page was holding.
        applyReviewMarks()
    }
}

/// What the page shows a writing as.
enum TipTapViewMode: String {
    /// Read-only, as the writing reads.
    case read
    /// Written in.
    case edit
    /// Shown to a room.
    case present
}

extension TipTapEditorCoordinator: WritingReplaceTarget {
    /// The page refuses to replace unless it is editable, which it is only
    /// in `edit`. Said here so the find bar does not draw a Replace field
    /// that would do nothing.
    var canReplaceNow: Bool { viewMode == .edit }

    func setSearch(
        _ query: String,
        options: WritingFindOptions,
        completion: @escaping (WritingFindStatus) -> Void
    ) {
        guard isReady else { return completion(.noMatches) }
        let options = "{ caseSensitive: \(options.matchesCase), wholeWord: \(options.wholeWords) }"
        evaluate("window.editorAPI.setSearch(\(Self.javascriptString(query)), \(options))") {
            completion(Self.findStatus(from: $0))
        }
    }

    func findNext(completion: @escaping (WritingFindStatus) -> Void) {
        guard isReady else { return completion(.noMatches) }
        evaluate("window.editorAPI.findNext()") { completion(Self.findStatus(from: $0)) }
    }

    func findPrevious(completion: @escaping (WritingFindStatus) -> Void) {
        guard isReady else { return completion(.noMatches) }
        evaluate("window.editorAPI.findPrevious()") { completion(Self.findStatus(from: $0)) }
    }

    func replaceCurrent(with replacement: String, completion: @escaping (WritingFindStatus) -> Void) {
        guard isReady else { return completion(.noMatches) }
        evaluate("window.editorAPI.replaceCurrent(\(Self.javascriptString(replacement)))") {
            completion(Self.findStatus(from: $0))
        }
    }

    func replaceAll(with replacement: String, completion: @escaping (Int) -> Void) {
        guard isReady else { return completion(0) }
        evaluate("window.editorAPI.replaceAll(\(Self.javascriptString(replacement)))") {
            completion(($0 as? Int) ?? 0)
        }
    }

    func endSearch(selectingCurrent: Bool) {
        guard isReady else { return }
        if selectingCurrent, let webView {
            webView.window?.makeFirstResponder(webView)
            evaluate("window.editorAPI.selectCurrentMatch(); window.editorAPI.clearSearch()")
        } else {
            evaluate("window.editorAPI.clearSearch()")
        }
    }
}

/// One loaded editor page, kept apart from the view showing it, so a pool can
/// hand it from one note to the next instead of making a web view each time.
///
/// It receives the page's messages and navigation and passes them to whichever
/// coordinator holds it now, and remembers what the page has already said —
/// ready, painted, finished loading — for a coordinator that takes it later.
/// The editor's web view, whose context menu carries the review commands of
/// whichever editor holds its page now: pages are pooled and pass between
/// editors.
final class TipTapWebView: WKWebView {
    weak var page: TipTapEditorPage?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        // The page refuses it (`TipTapEditorPage`).
        menu.items.removeAll { $0.identifier?.rawValue == "WKMenuItemIdentifierReload" }
        page?.owner?.addReviewItems(to: menu)
    }
}

extension TipTapEditorCoordinator: FormattedEditor {
    /// None once it is covered, saving, only read, hidden or let go: it says
    /// that it has lost the caret some time after. Nor while other text goes
    /// in, which a style chosen for the text before it would change.
    var formatTarget: LampMenuContext.FormatTarget {
        hasCaret && isInUse && viewMode == .edit && page != nil && webView?.isHiddenOrHasHiddenAncestor == false
            && hasLoadedContent && !awaitingReadBack && !waitingForRelease ? .visual : .none
    }
    var window: NSWindow? { webView?.window }

    func format(_ row: String) {
        let style: TipTapTextStyle? = switch row {
        case "format.bold": .bold
        case "format.italic": .italic
        case "format.underline": .underline
        case "format.strikethrough": .strikethrough
        case "format.heading1": .heading1
        case "format.heading2": .heading2
        case "format.heading3": .heading3
        case "format.quote": .quote
        case "format.bulletedList": .bullet
        case "format.numberedList": .numberedList
        default: nil
        }
        if let style, formatTarget == .visual { applyStyle(style) }
    }
}

/// A link followed out of a writing's editor.
@MainActor
enum WritingLink {
    /// Asks this copy of Lamp for its own links, and the system for others.
    static var open: (URL) -> Void = { url in
        guard url.scheme?.lowercased() == "lampbible" else {
            NSWorkspace.shared.open(url)
            return
        }
        NSWorkspace.shared.open(
            [url], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil
        )
    }

    static func follow(_ url: URL) {
        // A writing open in a window is shown there, with no library window
        // raised over it on the way.
        if case .writing(let id)? = LampMacLink(url: url), OpenWritingEditors.bringForward(id) { return }
        // Not a file or a script a writing from elsewhere could name.
        guard ["lampbible", "http", "https", "mailto", "tel"].contains(url.scheme?.lowercased()) else { return }
        open(url)
    }
}

final class TipTapEditorPage: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let webView: WKWebView
    let key: TipTapEditorPool.Key
    /// The bundle's file, the only thing the page loads.
    fileprivate(set) var pageURL: URL?
    weak var owner: TipTapEditorCoordinator?
    private(set) var isReady = false
    private(set) var hasPainted = false
    private(set) var hasFinishedLoading = false
    /// Whether the bundle can replace its document with a fresh undo history,
    /// which giving the page to another document needs.
    private(set) var canLoad = false
    /// Set once a load in this page failed or its process died; such a page is
    /// never handed to another document.
    private(set) var isUnfitForReuse = false

    init(webView: WKWebView, key: TipTapEditorPool.Key) {
        self.webView = webView
        self.key = key
    }

    func markUnfitForReuse() { isUnfitForReuse = true }

    func prepareForReload() {
        isReady = false
        hasPainted = false
        hasFinishedLoading = false
    }

    /// Breaks the cycle the content controller's handler makes with this page.
    func tearDown() {
        owner = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "tiptapBridge")
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    func becameReady() {
        isReady = true
        webView.evaluateJavaScript("typeof window.editorAPI.load === 'function'") { [weak self] result, _ in
            self?.canLoad = (result as? Bool) == true
        }
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        if let body = message.body as? [String: Any], let type = body["type"] as? String {
            switch type {
            case "ready":
                becameReady()
            case "painted":
                hasPainted = true
            default:
                break
            }
        }
        owner?.userContentController(userContentController, didReceive: message)
    }

    /// The page only ever loads itself. A link opened from its menu goes
    /// where links go, and the writing stays.
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let url = action.request.url
        // Reload, which WebKit offers in the page's menu, would leave the page
        // empty under an editor whose text is on it, and the next read would
        // say the writing is empty. The editor's own reload of a page that
        // failed clears `isReady` first.
        if action.navigationType == .reload, isReady, action.targetFrame?.isMainFrame != false {
            return decisionHandler(.cancel)
        }
        // A video in the page loads in a frame of its own.
        if action.navigationType != .linkActivated,
           action.targetFrame?.isMainFrame == false || url.map(isOwnPage) ?? true {
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)
        if let url, action.navigationType == .linkActivated { WritingLink.follow(url) }
    }

    private func isOwnPage(_ url: URL) -> Bool {
        url.isFileURL && url.lastPathComponent == pageURL?.lastPathComponent
            && url.deletingLastPathComponent().standardizedFileURL
                == pageURL?.deletingLastPathComponent().standardizedFileURL
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        hasFinishedLoading = true
        owner?.webView(webView, didFinish: navigation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        navigationFailed(error)
    }

    private func navigationFailed(_ error: Error) {
        let error = error as NSError
        guard error.domain != NSURLErrorDomain || error.code != NSURLErrorCancelled else { return }
        // A loaded page keeps its document when a link opened from it fails.
        // A reload clears `isReady` first, so its own failure still counts.
        guard !isReady else { return }
        markUnfitForReuse()
        owner?.giveUpLoading()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isUnfitForReuse = true
        owner?.webViewWebContentProcessDidTerminate(webView)
    }
}

/// Editor pages kept loaded and ready, so opening a note or switching to the
/// next one does not wait for a web view.
///
/// Measured on a Mac: a new editor page is ready in 60–76 ms, 314 ms for the
/// first in a launch, and holds about 48 MB; giving a loaded page new text
/// takes about a millisecond. So one page is kept warm for each kind of editor
/// that has asked to be, and the page a closed editor gives back is kept in
/// its place when the bundle can start it on a fresh undo history.
/// The reads owed by pages being let go, by document
/// (`TipTapEditorView.documentKey`). A document's next page waits until its
/// last page's text is in, so it loads that text once, on a fresh history,
/// rather than loading the older copy and then taking the newer as an edit.
/// Main thread only.
final class PageReleaseReads {
    static let shared = PageReleaseReads()

    /// How long a read is owed at most. One from a web process that died
    /// may never answer; after this it is owed no more, and a page waiting on
    /// it loads what the host holds.
    var patience: TimeInterval = 2

    /// How a wait's end is scheduled: `patience` from now, on the main queue.
    /// A test replaces it to end a wait when it chooses, so the order of a
    /// give-up and an answer is the test's, not a race against a timer.
    var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
    }

    /// Runs `action` when a wait begun now gives up.
    func afterPatience(_ action: @escaping () -> Void) { schedule(patience, action) }
    private var owed: [String: Set<UUID>] = [:]
    private var waiting: [String: [() -> Void]] = [:]

    /// A read begun; pass what this returns to `end`.
    func begin(_ key: String) -> UUID {
        let token = UUID()
        owed[key, default: []].insert(token)
        afterPatience { [weak self] in self?.end(key, token) }
        return token
    }

    /// A read answered, or given up on. A late answer for a read already
    /// given up on settles nothing.
    func end(_ key: String, _ token: UUID) {
        guard owed[key]?.remove(token) != nil else { return }
        guard owed[key]?.isEmpty == true else { return }
        owed[key] = nil
        for action in waiting.removeValue(forKey: key) ?? [] { action() }
        let settled = scopeWaiting.filter { !isOwed(scope: $0.scope) }
        scopeWaiting.removeAll { !isOwed(scope: $0.scope) }
        for waiter in settled { waiter.action() }
    }

    func isOwed(_ key: String) -> Bool { owed[key] != nil }

    /// Whether this read is still owed: not answered, not given up on.
    func isOwed(_ key: String, _ token: UUID) -> Bool { owed[key]?.contains(token) == true }

    /// Whether any page keyed under `scope` — `scope/…`, one editor's — owes
    /// a read.
    func isOwed(scope: String) -> Bool {
        owed.keys.contains { $0.hasPrefix(scope + "/") }
    }

    private var scopeWaiting: [(scope: String, action: () -> Void)] = []

    /// Runs `action` once no page under `scope` owes a read, at once if none
    /// does.
    func whenSettled(scope: String, _ action: @escaping () -> Void) {
        guard isOwed(scope: scope) else { return action() }
        scopeWaiting.append((scope, action))
    }

    /// Runs `action` once nothing is owed for `key`, at once if nothing is.
    func whenSettled(_ key: String, _ action: @escaping () -> Void) {
        guard isOwed(key) else { return action() }
        waiting[key, default: []].append(action)
    }
}

@MainActor
final class TipTapEditorPool {
    static let shared = TipTapEditorPool()

    struct Key: Hashable {
        let libraryRootURL: URL
        let compact: Bool
        /// Whether Writing Tools are offered, which a web view takes at its
        /// making: a spare made under the other setting is never handed out.
        var writingTools = AIFeatures.isEnabledNow
    }

    private var spares: [Key: TipTapEditorPage] = [:]
    /// Kinds of editor someone asked to have warm, so the pool replaces the
    /// spare each time one is taken.
    private var warmKeys: Set<Key> = []

    /// Starts a page loading for this kind of editor, if none is waiting, so
    /// the next one opened is ready at once. Deferred to the next turn of the
    /// run loop: it is never worth delaying what is being drawn now.
    func prewarm(libraryRootURL: URL, compact: Bool) {
        let key = Key(libraryRootURL: libraryRootURL, compact: compact)
        warmKeys.insert(key)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.spares[key] == nil else { return }
            self.spares[key] = self.makePage(for: key)
        }
    }

    /// A page for one editor: the one waiting, or a new one loading.
    func page(libraryRootURL: URL, compact: Bool) -> TipTapEditorPage {
        let key = Key(libraryRootURL: libraryRootURL, compact: compact)
        if warmKeys.contains(key) { prewarm(libraryRootURL: libraryRootURL, compact: compact) }
        if let spare = spares.removeValue(forKey: key) {
            if !spare.isUnfitForReuse { return spare }
            spare.tearDown()
        }
        return makePage(for: key)
    }

    /// Takes back a page its editor no longer shows. Kept only when the bundle
    /// can give it the next document on a fresh undo history and nothing is
    /// waiting already; emptied first, so no note's text sits in a spare, and
    /// its search ended and its scroll at the top, since both last from one
    /// document to the next.
    func giveBack(_ page: TipTapEditorPage) {
        page.webView.isHidden = true
        page.owner = nil
        guard page.canLoad, page.isReady, !page.isUnfitForReuse, spares[page.key] == nil else {
            page.tearDown()
            return
        }
        page.webView.evaluateJavaScript("window.editorAPI.clearSearch?.(); window.editorAPI.load(''); window.scrollTo(0, 0)")
        spares[page.key] = page
    }

    private func makePage(for key: Key) -> TipTapEditorPage {
        let configuration = WKWebViewConfiguration()
        // The system's Writing Tools only while AI features are on.
        configuration.writingToolsBehavior = key.writingTools ? .default : .none
        // The page's own stylesheet paints pure black before any host message can
        // reach it, which reads as a flash of black as the editor opens. Injecting
        // the host colour at document start means the very first paint is already
        // the right one — waiting for `ready` is far too late.
        let initialBackground = TipTapEditorView.webViewCanBeTransparent
            ? "transparent"
            : TipTapEditorView.cssColor(
                for: .windowBackgroundColor,
                in: NSApp?.effectiveAppearance ?? .currentDrawing()
            )
        configuration.userContentController.addUserScript(WKUserScript(
            source: TipTapEditorCoordinator.backgroundStyleScript(cssColor: initialBackground),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        if !key.compact {
            // The writing editor is the only full-pane host; a note's compact
            // editor keeps the bundle's own layout.
            configuration.userContentController.addUserScript(WKUserScript(
                source: TipTapEditorCoordinator.writingPageStyleScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }
        if TipTapEditorCoordinator.drawsCaret {
            configuration.userContentController.addUserScript(WKUserScript(
                source: TipTapEditorCoordinator.drawnCaretScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }
        configuration.userContentController.addUserScript(WKUserScript(
            source: TipTapEditorCoordinator.studyToolsKeyScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        configuration.userContentController.addUserScript(WKUserScript(
            source: TipTapEditorCoordinator.firstPaintScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        #if DEBUG || LAMP_MEASURE
        WritingOpenTally.count(\.pagesMade)
        #endif
        let webView = TipTapWebView(frame: .zero, configuration: configuration)
        let page = TipTapEditorPage(webView: webView, key: key)
        webView.page = page
        configuration.userContentController.add(page, name: "tiptapBridge")
        webView.navigationDelegate = page
        webView.allowsBackForwardNavigationGestures = false
        // A web view is opaque white until its first paint, and no amount of page
        // styling reaches that frame — the page has not started drawing yet. Stay
        // hidden until there is something to show; the host's own background sits
        // behind and is already the right colour.
        webView.isHidden = true
        webView.underPageBackgroundColor = .windowBackgroundColor

        do {
            let editorURL = try TipTapEditorView.cachedEditorURL(in: key.libraryRootURL)
            page.pageURL = editorURL
            webView.loadFileURL(editorURL, allowingReadAccessTo: key.libraryRootURL)
        } catch {
            page.markUnfitForReuse()
        }
        return page
    }
}

/// A review clear from the visual editor's page: the writing's Markdown
/// with markers round what to clear, and the page's Markdown of the same
/// document without them, which is the text it was made in. Nil from a
/// page that does not send it.
/// What the page did with a restore: made it, and what it holds now;
/// would not, because what it is showing is not what the restore was
/// worked out in; or does not know how, being older than that API.
enum TipTapRestore: Sendable {
    case done(String)
    case refused
    case unsupported
}

/// What the page's selection stands in: the ids of the passages it
/// touches, whether it also touches one the page was told nothing about,
/// whether it is a caret rather than a selection, and its text.
struct TipTapReviewSelection: Sendable {
    let ids: [String]
    let unnamed: Bool
    let isCaret: Bool
    let marked: String?
    let pageText: String?
}

/// Passages the page asks to be put back, named by the id it was given
/// with the marks, and its own text to work them out in.
struct TipTapReviewRestore: Sendable {
    let id: String
    let pageText: String?
}

struct TipTapReviewClear: Sendable {
    let marked: String
    let pageText: String?
}
