import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

extension LampBookSection {
    // Links and pins name a section by its declared ID. The row ID belongs to Books.
    var bookPin: LampPinnedItem {
        LampPinnedItem(kind: .bookSection, moduleID: moduleID, key: sectionID, title: title)
    }
}

struct PinnedBookPage: Sendable {
    struct Request: Equatable, Sendable {
        let module: LampExactID
        let section: LampExactID
        let revision: LampModuleRevision?

        @MainActor
        init?(moduleID: String, sectionID: String, model: LibraryModel) {
            guard model.modules.contains(where: { $0.kind == .book && LampExactID.same($0.id, moduleID) }) else {
                return nil
            }
            module = LampExactID(moduleID)
            section = LampExactID(sectionID)
            revision = model.bookRevisions[module]
        }
    }

    let request: Request
    let book: LampBook
    let section: LampBookSection
    let document: BookSectionReaderDocument

    static func read(_ request: Request, library: LampLibrary) async throws -> Self? {
        let id = request.module.string
        guard let book = try await library.bookModules(moduleIDs: [id]).first(where: {
            LampExactID($0.id) == request.module
        }) else { return nil }
        try Task.checkCancellation()
        guard let section = try await library.bookSections(moduleID: id).first(where: {
            LampExactID($0.sectionID) == request.section && LampExactID($0.moduleID) == request.module
        }) else { return nil }
        try Task.checkCancellation()
        return Self(request: request, book: book, section: section, document: BookSectionReaderDocument(
            sectionID: section.id, moduleID: id, contentJSON: section.contentJSON,
            footnotesJSON: book.footnotesJSON, mediaJSON: book.mediaJSON
        ))
    }
}

extension StudyPaneState {
    func followBookSection(
        moduleID: String, sectionID: String, anchor: String?, model: LibraryModel,
        show: @escaping @MainActor (PinnedBookPage, BookAnchorLanding) -> Void,
        otherwise: @escaping @MainActor () -> Void
    ) {
        let lookup = beginLink()
        guard let request = PinnedBookPage.Request(moduleID: moduleID, sectionID: sectionID, model: model)
        else { otherwise(); return }
        articleTask = Task { [weak self] in
            let page = try? await PinnedBookPage.read(request, library: model.library)
            guard !Task.isCancelled, let self, isLinkWanted(lookup),
                  case .pinned = study.showing, !study.isChatOpen else { return }
            articleTask = nil
            guard let page, request == PinnedBookPage.Request(moduleID: moduleID, sectionID: sectionID, model: model)
            else { otherwise(); return }
            apply(.follow(page.section.bookPin))
            scrollMemory.cancelRestore()
            let place = anchor.flatMap { LampBlockAnchor.find($0, in: page.document.decoded.blocks) }
            show(page, DictionaryArticlePlace.landing(place))
        }
    }
}

struct PinnedBookSectionView: View {
    let page: PinnedBookPage
    @Binding var landing: BookAnchorLanding?
    @Environment(StudyPaneState.self) private var pane
    @EnvironmentObject private var model: LibraryModel
    @AppStorage("books.fontSize") private var fontSize = LampTextScale.bookText.defaultValue
    @AppStorage("books.lineSpacing") private var lineSpacing = LampTextScale.bookLineSpacing.defaultValue
    @AppStorage("books.typeface") private var typeface = ProseTypeface.readerDefault

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                BookSectionContent(
                    section: page.section, document: page.document, libraryRootURL: model.library.rootURL,
                    fontSize: fontSize, lineSpacing: lineSpacing, typeface: typeface
                ) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(page.book.title, systemImage: LampLibraryPlace.books.systemImage)
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(page.section.title).font(.system(size: 26, weight: .bold, design: typeface.design))
                        if let subtitle = page.section.subtitle, !subtitle.isEmpty {
                            Text(subtitle).foregroundStyle(.secondary)
                        }
                    }
                } footer: { EmptyView() }
                .foregroundStyle(Color.lampProse)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(StudyPaneMetrics.contentInset)
                .background(ScrollMemoryLink(memory: pane.scrollMemory, passage: page.section.bookPin.bookPassage))
            }
            .task(id: landing) {
                guard let landing, !Task.isCancelled else { return }
                proxy.scrollTo(landing.blockIndex, anchor: .top)
                if let child = landing.child { proxy.scrollTo(child, anchor: .top) }
                self.landing = nil
            }
        }
        .environment(\.layoutDirection, page.book.textDirection == "rtl" ? .rightToLeft : .leftToRight)
    }
}
