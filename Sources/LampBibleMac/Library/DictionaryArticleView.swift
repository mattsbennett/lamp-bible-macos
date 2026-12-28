import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

struct DictionaryArticlePage: Sendable {
    let place: DictionaryArticlePlace
    let entry: LampDictionaryResult
    let title: String
    private let blocksJSON: String?
    let document: BookSectionReaderDocument
    let landing: BookAnchorLanding
    /// Tells one read from another, by which a block already drawn is known.
    let reading = UUID()

    var dictionaryPin: LampPinnedItem {
        LampPinnedItem(kind: .bibleDictionaryEntry, moduleID: entry.moduleID, key: entry.key, title: title)
    }

    static func read(
        _ place: DictionaryArticlePlace, library: LampLibrary, current: Self? = nil
    ) async throws -> Self? {
        guard let destination = try await library.resolveDictionaryLink(place.link) else { return nil }
        try Task.checkCancellation()
        let entry = destination.entry
        let stored = DictionaryArticlePlace(moduleID: entry.moduleID, key: entry.key, anchor: place.anchor?.string)
        let landing = DictionaryArticlePlace.landing(destination.anchor)
        let media = destination.article?.media ?? []
        let folders: LampBookMediaFiles.Folders?
        do {
            folders = media.isEmpty ? nil : try await library.articleMediaFolders(moduleID: entry.moduleID)
        } catch {
            // The article still names its pictures. A nil folder list would search a book's folders.
            folders = LampBookMediaFiles.Folders(
                read: [], install: library.rootURL.appendingPathComponent("Media/Dictionaries", isDirectory: true),
                anchor: library.rootURL, kind: .dictionary
            )
        }
        try Task.checkCancellation()
        let build = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let json = destination.article?.blocksJSON
            let title = destination.article?.summary.title ?? entry.lemma
            let mediaByID = mediaIndex(media)
            // A new file or a folder clash can change the pictures alone.
            if let current, stored.sameEntry(as: current.place), LampExactID.same(json, current.blocksJSON),
               current.document.mediaByID == mediaByID, current.document.mediaFolders == folders {
                return Self(place: stored, entry: entry, title: title, blocksJSON: json,
                            document: current.document, landing: landing)
            }
            let document = BookSectionReaderDocument(
                sectionID: entry.key, moduleID: entry.moduleID,
                decoded: BookReaderDecodedBlocks(blocks: destination.article?.blocks ?? [], discardedBlockCount: 0),
                footnotes: [], footnoteNumbers: [:], mediaByID: mediaByID, containingKind: "dictionary", mediaFolders: folders
            )
            return Self(place: stored, entry: entry, title: title, blocksJSON: json,
                        document: document, landing: landing)
        }
        return try await withTaskCancellationHandler { try await build.value } onCancel: { build.cancel() }
    }

    // A damaged row must not alias another name in the reader's String index or cache.
    static func mediaIndex(_ media: [LampBookMedia]) -> [String: LampBookMedia] {
        BookSectionReaderDocument.index(media.filter {
            LampBookMediaFiles.relativePath(forFilename: $0.id, kind: .dictionary) != nil &&
            LampBookMediaFiles.relativePath(forFilename: $0.filename, kind: .dictionary) != nil
        })
    }
}

private extension LampLibrary {
    func articleMediaFolders(moduleID: String) throws -> LampBookMediaFiles.Folders {
        // The merged list includes bundled dictionaries but can fold two local spellings into one.
        let all = try installedModules().filter { $0.kind == .dictionary }.map(\.id)
        try Task.checkCancellation()
        let local = try installedModuleFiles().filter { $0.module.kind == .dictionary }.map(\.module.id)
        return LampBookMediaFiles.libraryFolders(
            libraryRootURL: rootURL, moduleID: moduleID, kind: .dictionary, otherModulesOfKind: all + local
        )
    }
}

extension StudyPaneState {
    /// Only the open page is held here. Older bodies can age out of recents.
    @discardableResult
    func openArticle(
        _ place: DictionaryArticlePlace, library: LampLibrary, goingBack: Bool = false,
        show: @escaping @MainActor () -> Void = {},
        otherwise: @escaping @MainActor () -> Void = {}
    ) -> Task<Void, Never> {
        let lookup = beginLink()
        let current = article
        let task = Task { [weak self] in
            // Back may reuse the decoded body only after resolving the installed copy.
            let candidate = goingBack ? self?.recentArticles.value(for: place, as: DictionaryArticlePage.self) : current
            let page = try? await DictionaryArticlePage.read(place, library: library, current: candidate)
            guard !Task.isCancelled, let self, isLinkWanted(lookup) else { return }
            articleTask = nil
            if goingBack { articleTrail.removeLast() }
            guard let page else {
                if goingBack { articleState = .notFound } else { otherwise() }
                return
            }
            showArticle(page, goingBack: goingBack)
            show()
        }
        articleTask = task
        return task
    }

    func showArticle(_ page: DictionaryArticlePage, goingBack: Bool = false) {
        if !goingBack, let current = article, !page.place.sameEntry(as: current.place) {
            articleTrail.append(current.place)
        }
        scrollMemory.cancelRestore()
        recentArticles.keep(page, for: page.place)
        articleState = .page(page)
        articleSerial += 1
        analysisKeys = []
        dropLookupMark()
        apply(.showTool(.lexicon))
    }

    func backFromArticle(library: LampLibrary) {
        supersedeLinks()
        guard let last = articleTrail.last else { articleState = nil; return }
        openArticle(last, library: library, goingBack: true)
    }

    func clearArticles() {
        cancelArticleRead()
        articleState = nil
        articleTrail.removeAll()
    }

    /// Links out of an article, whether read in Search or in the study pane.
    func openArticleReference(
        _ link: LampApplicationLink, model: LibraryModel,
        openPlace: @escaping (LampApplicationLink) -> Void, otherwise: @escaping @MainActor () -> Void
    ) {
        let lookup = beginLink()
        switch link {
        case .book:
            let bookIDs = model.modules.filter { $0.kind == .book }.map(\.id)
            let library = model.library
            articleTask = Task { [weak self] in
                let opens = await CommentaryBookLink.opens(link, bookIDs: bookIDs) { try await library.bookSections(moduleID: $0) }
                guard !Task.isCancelled, let self, isLinkWanted(lookup) else { return }
                articleTask = nil
                opens ? openPlace(link) : otherwise()
            }
        case .commentaryPassage, .commentaryFrontMatter:
            openPlace(link)
        default:
            otherwise()
        }
    }
}

struct DictionaryArticleReader: View {
    let page: DictionaryArticlePage?
    @Environment(StudyPaneState.self) private var pane
    @EnvironmentObject private var model: LibraryModel
    @AppStorage("commentary.fontSize") private var fontSize = LampTextScale.commentaryText.defaultValue
    @AppStorage("commentary.lineSpacing") private var lineSpacing = LampTextScale.commentaryLineSpacing.defaultValue
    @AppStorage("commentary.typeface") private var typeface = ProseTypeface.commentaryDefault
    @AppStorage("commentary.previewContextAmount") private var context = ScripturePreviewContextAmount.oneVerse

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Back", systemImage: "chevron.left") { pane.backFromArticle(library: model.library) }
                Spacer()
                TextSizeMenu(
                    fontSize: $fontSize, lineSpacing: $lineSpacing, typeface: $typeface,
                    defaultTypeface: .commentaryDefault, previewContextAmount: $context,
                    fontScale: .commentaryText, lineSpacingScale: .commentaryLineSpacing,
                    help: "Choose shared text appearance and scripture preview context"
                )
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .labelStyle(.iconOnly)
                .frame(width: 24)
            }
            .padding(StudyPaneMetrics.contentInset)
            Divider()
            if let page {
                articleBody(page)
            } else {
                ContentUnavailableView("Article Not Found", systemImage: "character.book.closed")
                    .studyPaneState()
            }
        }
    }

    private func articleBody(_ page: DictionaryArticlePage) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                DictionaryArticleView(page: page, pane: pane)
                    .padding(StudyPaneMetrics.contentInset)
                    .background(ScrollMemoryLink(memory: pane.scrollMemory, passage: page.place.scrollPassage))
            }
            .task(id: pane.articleSerial) {
                guard !Task.isCancelled, !pane.scrollMemory.isRestoring(page.place.scrollPassage) else { return }
                proxy.scrollTo(page.landing.blockIndex, anchor: .top)
                if let child = page.landing.child { proxy.scrollTo(child, anchor: .top) }
            }
        }
    }
}

/// Keeps the block at the top of the view where it is while the article
/// changes above it, as when pictures are installed: the offer of them goes,
/// and they come in among the text. An article that only changes width, as
/// when a scroller comes or goes, stays as far down as it was; one taken down
/// and shown again comes back to its block at any width.
@MainActor
final class ArticleHold {
    nonisolated static let space = "DictionaryArticle"

    private var page: DictionaryArticlePage?
    /// Where each block now stands in the article, by its index, and the
    /// reading they are the blocks of.
    private var frames: [Int: CGRect] = [:]
    private var placed: UUID?
    private var haveMoved = false
    /// The same as the reader last saw it.
    private var seen: Seen?
    private weak var view: MarkerView?
    /// The article is taken down to be shown again, and how far down it the
    /// reader was as it went.
    private var isComingBack = false
    private var left: CGFloat?
    /// The pixel last scrolled to, and the place it stands for, so that many
    /// small moves add up to no more than one.
    private var rounded: (y: CGFloat, exact: CGFloat)?
    private var firstDrawn: (reading: UUID, block: Int)?

    private struct Seen {
        let page: DictionaryArticlePage
        let frames: [Int: CGRect]
        let width: CGFloat
    }

    func willComeBack() { isComingBack = true }

    /// The block `page` comes back at, for its first stage to reach; less
    /// than 0 for its top.
    func block(in page: DictionaryArticlePage) -> Int {
        if let firstDrawn, firstDrawn.reading == page.reading { return firstDrawn.block }
        var block = -1
        if isComingBack, let left, let seen, seen.page.place.sameEntry(as: page.place),
           let match = Self.match(at: left, in: seen, page) { block = match.now }
        firstDrawn = (page.reading, block)
        return block
    }

    /// A block's place in one reading of the article. Another reading's is
    /// another, even where nothing has moved, so that every page is seen.
    struct Place: Equatable, Sendable {
        let reading: UUID
        let frame: CGRect
    }

    fileprivate func set(_ place: Place, of block: Int) {
        if placed != place.reading { (placed, frames) = (place.reading, [:]) }
        frames[block] = place.frame
        haveMoved = true
        view?.needsLayout = true
    }

    fileprivate func show(_ page: DictionaryArticlePage, in view: MarkerView) {
        self.page = page
        if self.view !== view {
            self.view = view
            (placed, frames) = (nil, [:])
            if !isComingBack { (seen, left) = (nil, nil) }
            isComingBack = false
        }
        if let seen, !seen.page.place.sameEntry(as: page.place) { (self.seen, left) = (nil, nil) }
    }

    fileprivate func leave(_ view: MarkerView) {
        guard view === self.view, let scroll = view.enclosingScrollView else { return }
        left = scroll.contentView.bounds.minY - view.convert(.zero, to: scroll.documentView).y
    }

    /// In the layout that moved the blocks, before any of it is drawn.
    fileprivate func settle(_ view: MarkerView) {
        guard haveMoved, view === self.view, let page, placed == page.reading, let scroll = view.enclosingScrollView else { return }
        haveMoved = false
        let clip = scroll.contentView, top = view.convert(.zero, to: scroll.documentView).y
        let at = rounded.flatMap { $0.y == clip.bounds.minY ? $0.exact : nil } ?? clip.bounds.minY
        let offset = left ?? at - top, isBack = left != nil
        left = nil
        defer { seen = Seen(page: page, frames: frames, width: view.bounds.width) }
        guard let seen, isBack || seen.width == view.bounds.width, let match = Self.match(at: offset, in: seen, page),
              let before = seen.frames[match.before], let after = frames[match.now] else { return }
        // On a whole pixel, so that the words stay sharp.
        let scale = view.window?.backingScaleFactor ?? 1
        // As far into the block, or in a page of another width, as far through it.
        let into = (offset - before.minY) * (seen.width == view.bounds.width || before.height <= 0 ? 1 : after.height / before.height)
        let exact = max(0, top + after.minY + into), y = (exact * scale).rounded() / scale
        rounded = (y, exact)
        guard abs(y - clip.bounds.minY) >= 1 / scale else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    /// The first block in view `offset` down the article as it was seen, or
    /// where that has gone the next that `page` still has, or else the last
    /// before it, by its index in each. Nil where the article's head is in
    /// view, which stays there instead.
    private static func match(at offset: CGFloat, in seen: Seen, _ page: DictionaryArticlePage) -> (before: Int, now: Int)? {
        guard let first = seen.frames[0], offset > first.minY,
              let top = seen.frames.lazy.filter({ $0.value.maxY > offset }).map(\.key).min() else { return nil }
        if seen.page.reading == page.reading { return (top, top) }
        let old = seen.page.document.decoded.blocks, new = page.document.decoded.blocks
        let changes = new.difference(from: old)
        var gone = IndexSet(), added = IndexSet()
        for change in changes {
            switch change {
            case .remove(let index, _, _): gone.insert(index)
            case .insert(let index, _, _): added.insert(index)
            }
        }
        let kept = zip(old.indices.filter { !gone.contains($0) }, new.indices.filter { !added.contains($0) })
        var nearest: (before: Int, now: Int)?
        for (before, now) in kept where seen.frames[before] != nil {
            nearest = (before, now)
            if before >= top { break }
        }
        return nearest
    }

    /// Stands behind the article, to find its scroll view.
    fileprivate final class MarkerView: NSView {
        weak var hold: ArticleHold?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            hold?.settle(self)
        }

        override func viewWillMove(toWindow window: NSWindow?) {
            if window == nil { hold?.leave(self) }
            super.viewWillMove(toWindow: window)
        }
    }
}

private struct ArticleHoldLink: NSViewRepresentable {
    let hold: ArticleHold
    let page: DictionaryArticlePage

    func makeNSView(context: Context) -> ArticleHold.MarkerView { ArticleHold.MarkerView() }

    func updateNSView(_ view: ArticleHold.MarkerView, context: Context) {
        view.hold = hold
        hold.show(page, in: view)
    }
}

/// Shared with Search, which supplies its own title and scroll view.
struct DictionaryArticleView: View {
    let page: DictionaryArticlePage
    var pane: StudyPaneState?
    var isPreview = false
    /// Draws a long article a part at a time (`DictionaryArticleStages`), so
    /// that no turn of the main thread waits for the whole of it. Only where
    /// nothing scrolls the page but the landing and `hold`, whose places the
    /// first stage reaches: any other place further down would be gone back
    /// to before its part was drawn.
    var drawsInStages = false
    /// Given where the article is taken down and shown again.
    var hold: ArticleHold?
    @State private var ownHold = ArticleHold()
    /// How many blocks have been drawn, past the first stage.
    @State private var drawn = 0
    @State private var peek: StudyPeek?
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.readerReferenceActions) private var referenceActions
    @Environment(\.bookLinkActions) private var hostActions
    @State private var presentedImage: PresentedBookImage?
    @AppStorage("commentary.fontSize") private var fontSize = LampTextScale.commentaryText.defaultValue
    @AppStorage("commentary.lineSpacing") private var lineSpacing = LampTextScale.commentaryLineSpacing.defaultValue
    @AppStorage("commentary.typeface") private var typeface = ProseTypeface.commentaryDefault

    var body: some View {
        let size = LampTextScale.commentaryText.clamped(fontSize)
        let spacing = LampTextScale.commentaryLineSpacing.clamped(lineSpacing)
        let hold = hold ?? ownHold
        let stages = drawsInStages ? DictionaryArticleStages(page, atLeast: hold.block(in: page)) : nil
        // A figure's children must already exist when an anchor lands.
        VStack(alignment: .leading, spacing: 14) {
            if pane != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.title).font(.system(size: size + 7, weight: .bold, design: typeface.design))
                    Text(page.entry.moduleName).font(.caption).foregroundStyle(.secondary)
                }
                .id(-1)
            }
            if !isPreview, let edition = model.offeredPictureEdition(of: page.entry.moduleID) {
                PictureEditionOfferRow(edition: edition, download: model.pictureDownloads.download(for: edition)) {
                    model.pictureDownloads.start(edition, into: model)
                }
            }
            if !page.entry.senses.isEmpty {
                DictionaryResultView(result: page.entry, showsSummary: false, fontSize: size,
                                     lineSpacing: spacing, typeface: typeface)
            }
            let indices = page.document.decoded.blocks.indices
            let start = max(0, page.landing.blockIndex)
            let shown = isPreview ? indices.dropFirst(start).prefix(4) : indices.prefix(stages.map { max($0.first, drawn) } ?? indices.count)
            ForEach(shown, id: \.self) { index in
                DictionaryArticleBlock(
                    page: page, index: index, libraryRootURL: model.library.rootURL,
                    fontSize: size, lineSpacing: spacing, typeface: typeface, presentedImage: $presentedImage
                )
                .equatable()
                .onGeometryChange(for: ArticleHold.Place.self) { [reading = page.reading] in
                    ArticleHold.Place(reading: reading, frame: $0.frame(in: .named(ArticleHold.space)))
                } action: {
                    if !isPreview { hold.set($0, of: index) }
                }
                .id(index)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(.named(ArticleHold.space))
        .background { if !isPreview { ArticleHoldLink(hold: hold, page: page) } }
        .textSelection(.enabled)
        .placeTask(id: stages) {
            // Each part is on screen, and any click answered, before the next.
            while let next = stages?.after(drawn) {
                await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
                guard !Task.isCancelled else { return }
                drawn = next
            }
        }
        .sheet(item: $presentedImage) { $0 }
        .environment(\.bookLinkActions, pane == nil ? hostActions : BookLinkActions(opensDictionaryURLs: true, open: { link, otherwise in
            guard let pane else { otherwise(); return }
            if let place = DictionaryArticlePlace(link: link) {
                pane.openStudyEntry(place, model: model, command: BookLinkActions.commandClick,
                                    show: { peek = $0 }, otherwise: otherwise)
            } else {
                pane.openArticleReference(link, model: model, openPlace: referenceActions.openPlace, otherwise: otherwise)
            }
        }, followed: { pane?.supersedeLinks() }))
        .popover(item: $peek) { StudyPeekPopover(entry: $0) }
    }
}

/// One block of an article, drawn again only for another read of the article
/// or another text setting. The article itself is asked again at every write
/// to the app's settings, the chosen entry's among them, and for each part
/// that is added to it.
private struct DictionaryArticleBlock: View, Equatable {
    let page: DictionaryArticlePage
    let index: Int
    let libraryRootURL: URL
    let fontSize: Double
    let lineSpacing: Double
    let typeface: ProseTypeface
    @Binding var presentedImage: PresentedBookImage?

    nonisolated static func == (old: Self, new: Self) -> Bool {
        old.page.reading == new.page.reading && old.index == new.index && old.libraryRootURL == new.libraryRootURL
            && old.fontSize == new.fontSize && old.lineSpacing == new.lineSpacing && old.typeface == new.typeface
    }

    var body: some View {
        #if DEBUG
        let _ = DictionaryArticleStages.blocksDrawn[page.entry.moduleID, default: 0] += 1
        #endif
        BookContentBlockView(
            block: page.document.decoded.blocks[index], document: page.document,
            moduleID: page.entry.moduleID, libraryRootURL: libraryRootURL,
            fontSize: fontSize, lineSpacing: lineSpacing, typeface: typeface,
            selectFootnote: { _ in }, presentImage: { image, caption in
                presentedImage = PresentedBookImage(image: image, caption: caption)
            }
        )
        .environment(\.bookAnchorBlockIndex, index)
    }
}

/// Where a long article is cut to be drawn a part at a time: first as far as
/// a tall window shows from where the page lands, then on down the page, a
/// part to a turn. Parts are only ever added below, so nothing drawn moves.
struct DictionaryArticleStages: Equatable {
    /// How many blocks have been drawn after each stage. The last is all.
    let ends: [Int]

    /// What a stage draws, in characters: the most that a tall window shows.
    static let size = 6_000
    /// What a block costs besides its characters: a view, laid out.
    static let block = 300

    #if DEBUG
    /// How many blocks of each dictionary's articles have been drawn.
    @MainActor static var blocksDrawn: [String: Int] = [:]
    #endif

    var first: Int { ends[0] }

    /// The end of the stage after the one that `drawn` blocks reach; nil once
    /// all are drawn.
    func after(_ drawn: Int) -> Int? {
        let reached = max(first, drawn)
        return ends.first { $0 > reached }
    }

    /// `block` is one that the first stage is to reach besides the landing.
    init(_ page: DictionaryArticlePage, atLeast block: Int = -1) {
        self.init(costs: page.document.decoded.blocks.map(Self.cost), landing: max(page.landing.blockIndex, block))
    }

    /// `landing` is the block the page scrolls to, or less than 0 for its top.
    init(costs: [Int], landing: Int) {
        var ends: [Int] = []
        var cost = 0
        for index in costs.indices {
            // All above the landing is in the first stage, with a window's
            // worth below, or the landing couldn't reach the window's top.
            if ends.isEmpty, index <= landing { continue }
            // The block that makes a window's worth is in it too: cut before
            // a long one, there could be next to nothing below the landing.
            // Twice as much as at the top, where a short one is only seen
            // to grow: below a landing it leaves the page short of it.
            if ends.isEmpty, landing >= 0 {
                cost += costs[index]
                if cost > 2 * Self.size {
                    ends.append(index + 1)
                    cost = 0
                }
                continue
            }
            if cost > 0, cost + costs[index] > Self.size {
                ends.append(index)
                cost = 0
            }
            cost += costs[index]
        }
        self.ends = ends.last == costs.count ? ends : ends + [costs.count]
    }

    static func cost(of block: BookReaderContentBlock) -> Int {
        func cost(_ item: BookReaderListItem) -> Int {
            Self.block + item.content.text.utf8.count + item.children.reduce(0) { $0 + cost($1) }
        }
        return Self.block + (block.content?.text.utf8.count ?? 0)
            + block.items.reduce(0) { $0 + cost($1) }
            + block.rows.reduce(0) { $0 + $1.cells.reduce(0) { $0 + Self.block + $1.content.text.utf8.count } }
            + block.children.reduce(0) { $0 + Self.cost(of: $1) }
            + block.notes.reduce(0) { $0 + Self.block + $1.text.utf8.count }
    }
}
