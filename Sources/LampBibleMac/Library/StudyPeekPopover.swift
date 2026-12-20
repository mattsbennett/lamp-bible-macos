import AppKit
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

enum StudyEntryRoute {
    case peek, pin, follow, lexicon

    static func decide(
        insidePin: Bool, insideLexiconArticle: Bool = false, command: Bool, kind: LampDictionarySource.Kind
    ) -> Self {
        if insidePin { return kind == .lexicon ? .lexicon : .follow }
        if insideLexiconArticle, !command, kind == .lexicon { return .lexicon }
        return command ? .pin : .peek
    }
}

extension LampDictionaryResult {
    var lexiconPin: LampPinnedItem {
        LampPinnedItem(kind: .lexiconEntry, moduleID: moduleID, key: key, title: lemma)
    }
}

struct StudyPeek: Identifiable {
    let page: DictionaryArticlePage
    let kind: LampDictionarySource.Kind
    var id: DictionaryArticlePlace { page.place }
    var pin: LampPinnedItem { kind == .lexicon ? page.entry.lexiconPin : page.dictionaryPin }
}

extension StudyPaneState {
    /// A Strong’s tag can have several answers. A direct pin takes the
    /// first entry Lexicon finds for the key.
    func pinStrongs(_ key: String, model: LibraryModel) {
        let lookup = beginLink()
        let inventory = model.dictionaryInventory
        articleTask = Task { [weak self] in
            let first = try? await model.firstLexiconEntry(for: key, inventory: inventory)
            guard !Task.isCancelled, let self, isLinkWanted(lookup),
                  study.showing == .tool(.verse), !study.isChatOpen else { return }
            articleTask = nil
            if inventory == model.dictionaryInventory, let first { pinBesideReader(first.lexiconPin) }
        }
    }

    /// Read the place before displacing a pin. The modifier belongs to the
    /// click, even if the key has been released by the time the read ends.
    func openStudyEntry(
        _ place: DictionaryArticlePlace, model: LibraryModel, command: Bool,
        show: @escaping @MainActor (StudyPeek) -> Void,
        otherwise: @escaping @MainActor () -> Void = {}
    ) {
        let lookup = beginLink()
        let inventory = model.dictionaryInventory
        let origin = study.showing
        articleTask = Task { [weak self] in
            let catalog = try? await model.dictionaryCatalog(for: inventory)
            guard !Task.isCancelled else { return }
            let page = try? await DictionaryArticlePage.read(place, library: model.library)
            guard !Task.isCancelled, let self, isLinkWanted(lookup),
                  study.showing == origin, !study.isChatOpen else { return }
            articleTask = nil
            guard inventory == model.dictionaryInventory, let catalog, let page,
                  catalog.files[page.place.moduleID] != nil else { otherwise(); return }
            let kind: LampDictionarySource.Kind = catalog.bibleDictionaryIDs.contains(page.place.moduleID)
                ? .dictionary : .lexicon
            let entry = StudyPeek(page: page, kind: kind)
            let insidePin: Bool
            switch origin {
            case .pinned: insidePin = true
            case .tool: insidePin = false
            }
            switch StudyEntryRoute.decide(
                insidePin: insidePin, insideLexiconArticle: origin == .tool(.lexicon) && article != nil,
                command: command, kind: kind
            ) {
            case .peek:
                show(entry)
            case .pin:
                pinBesideReader(entry.pin)
            case .follow:
                apply(.follow(entry.pin))
                show(entry)
            case .lexicon:
                // Keep the exact module, key and landing named by the link.
                if insidePin { clearArticles() }
                showArticle(page)
            }
        }
    }
}

struct StudyPeekActions: View {
    let item: LampPinnedItem
    var destination: DictionaryArticlePlace?
    @Environment(StudyPaneState.self) private var pane
    @Environment(\.readerReferenceActions) private var references
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Pin Beside Reader", systemImage: "pin") {
                    dismiss()
                    pane.pinBesideReader(item)
                }
                .buttonStyle(.lampProminent)
                Button("Open in Dictionaries", systemImage: "arrow.up.forward.square") {
                    dismiss()
                    if let place = destination ?? item.dictionaryPlace { references.openPlace(place.link) }
                }
                .buttonStyle(.lampSecondary)
            }
            .controlSize(.small)
            if let line = pane.replacementLine(for: item) {
                Text(line).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct StudyPeekPopover: View {
    let entry: StudyPeek
    @Environment(\.readerReferenceActions) private var references
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(entry.page.entry.moduleName, systemImage: "character.book.closed")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(entry.page.title).font(.system(size: 23, weight: .bold, design: .serif))
            ScrollView {
                DictionaryArticleView(page: entry.page, isPreview: true)
                    .environment(\.dictionaryLinkKind, entry.kind)
                    .environment(\.bookLinkActions, BookLinkActions(opensDictionaryURLs: true, open: { link, _ in
                        dismiss()
                        references.openPlace(link)
                    }))
            }
            .frame(minHeight: 100, maxHeight: 200)
            StudyPeekActions(item: entry.pin, destination: entry.page.place)
        }
        .padding(16)
        .frame(width: 390)
    }
}

extension DictionaryCatalog {
    func bridge(for word: String) async -> LampDictionaryIndex.Headword? {
        guard !shelf.dictionaries.isEmpty,
              case .dictionaries(let index) = try? await load(.allDictionaries),
              !Task.isCancelled else { return nil }
        return index.entry(forReaderWord: word)?.headwords.first
    }
}

struct LexiconBridge: View {
    let word: String
    let catalog: DictionaryCatalog
    @EnvironmentObject private var model: LibraryModel
    @Environment(StudyPaneState.self) private var pane
    @State private var match: LampDictionaryIndex.Headword?
    @State private var peek: StudyPeek?

    var body: some View {
        Group {
            if let match {
                Button("Also in Bible dictionaries: \(word) ›") {
                    pane.openStudyEntry(match.place, model: model, command: BookLinkActions.commandClick,
                                        show: { peek = $0 })
                }
                .buttonStyle(.lampText(.lampLink))
                .popover(item: $peek) { StudyPeekPopover(entry: $0) }
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task(id: word) {
            let headword = await catalog.bridge(for: word)
            guard !Task.isCancelled else { return }
            match = headword
        }
    }
}

/// Notes render Markdown links through SwiftUI's URL action.
struct StudyNoteLinks: ViewModifier {
    @EnvironmentObject private var model: LibraryModel
    @Environment(StudyPaneState.self) private var pane
    @Environment(\.openURL) private var openURL
    @StateObject private var pointer = BookInlineTextPointerTracker()
    @State private var anchor = CGRect.zero
    @State private var peek: StudyPeek?

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): pointer.location = point
                case .ended: pointer.location = nil
                }
            }
            .environment(\.openURL, OpenURLAction { url in
                guard let place = DictionaryArticlePlace(url: url) else {
                    pane.supersedeLinks()
                    openURL(url)
                    return .handled
                }
                let rect = pointer.location.map { CGRect(origin: $0, size: CGSize(width: 1, height: 1)) } ?? .zero
                pane.openStudyEntry(place, model: model, command: BookLinkActions.commandClick) {
                    anchor = rect
                    peek = $0
                }
                return .handled
            })
            .popover(item: $peek, attachmentAnchor: anchor == .zero ? .rect(.bounds) : .rect(.rect(anchor))) {
                StudyPeekPopover(entry: $0)
            }
    }
}
