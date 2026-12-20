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

/// Shared with Search, which supplies its own title and scroll view.
struct DictionaryArticleView: View {
    let page: DictionaryArticlePage
    var pane: StudyPaneState?
    var isPreview = false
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
        // A figure's children must already exist when an anchor lands.
        VStack(alignment: .leading, spacing: 14) {
            if pane != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.title).font(.system(size: size + 7, weight: .bold, design: typeface.design))
                    Text(page.entry.moduleName).font(.caption).foregroundStyle(.secondary)
                }
                .id(-1)
            }
            if !page.entry.senses.isEmpty {
                DictionaryResultView(result: page.entry, showsSummary: false, fontSize: size,
                                     lineSpacing: spacing, typeface: typeface)
            }
            let indices = page.document.decoded.blocks.indices
            let start = max(0, page.landing.blockIndex)
            let shown = isPreview ? indices.dropFirst(start).prefix(4) : indices
            ForEach(shown, id: \.self) { index in
                BookContentBlockView(
                    block: page.document.decoded.blocks[index], document: page.document,
                    moduleID: page.entry.moduleID, libraryRootURL: model.library.rootURL,
                    fontSize: size, lineSpacing: spacing, typeface: typeface,
                    selectFootnote: { _ in }, presentImage: { image, caption in
                        presentedImage = PresentedBookImage(image: image, caption: caption)
                    }
                )
                .environment(\.bookAnchorBlockIndex, index)
                .id(index)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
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
