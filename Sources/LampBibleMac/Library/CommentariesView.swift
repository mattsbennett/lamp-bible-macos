import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

enum CommentaryOpen {
    case passage, introduction

    @MainActor
    func open(
        _ row: LampCommentaryShelf.Row, in reader: ReaderWorkspace, pane: StudyPaneState,
        model: LibraryModel, leavePlan: () -> Void, select: (LibrarySection) -> Void
    ) {
        let current = reader.selectedBookNumber ?? model.selectedBookNumber
        let book = row.openingBook(current: current, introduction: self == .introduction)
        if let book, reader.currentLocation?.bookNumber != book {
            let translations = model.translations
            let preferred = reader.selectedTranslationID ?? model.selectedTranslationID
            let translation = translations.first { LampExactID.same($0.id, preferred) }
            // A partial translation may not hold the volume's book.
            let replacement = LampTranslationCoverage.alternative(
                having: book, near: translation?.language, among: translations,
                language: \.language, covers: { $0.coveredBooks[book] != nil }
            )
            let id = translation?.coveredBooks[book] != nil ? preferred : replacement?.id ?? preferred
            if let id {
                if book != current { leavePlan() }
                reader.openHistoryLocation(ReaderLocation(
                    translationID: id, bookNumber: book,
                    chapterNumber: book == current ? model.selectedChapterNumber : 1,
                    verseReference: book == current ? model.selectedVerseReference : nil
                ))
            }
        }
        pane.apply(.showTool(.commentary))
        pane.column = .study
        if self == .introduction, let book {
            pane.showCommentary(CommentaryFrontMatterPlace(moduleID: row.moduleID, bookNumber: book))
        } else {
            model.setDefaultCommentary(row.moduleID)
            pane.returnToReader(because: .commentaryPicked, installedCommentaryIDs: model.commentaries.map(\.id))
        }
        select(.reader)
    }
}

struct CommentariesView: View {
    let shelf: LampCommentaryShelf
    let open: (LampCommentaryShelf.Row, CommentaryOpen) -> Void

    var body: some View {
        ModuleShelf(place: .commentaries, isEmpty: shelf.sections.isEmpty, emptyTitle: "No Commentaries",
                    emptyMessage: "Add a commentary or show a hidden one in Modules.") {
            ForEach(shelf.sections) { section in
                ModuleShelfHeading(title: section.title)
                ForEach(section.rows) { row in
                    Divider()
                    Button { open(row, .passage) } label: {
                        ModuleShelfRow(abbreviation: row.abbreviation ?? row.moduleID,
                                       name: row.name, coverage: row.coverageLine)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { menu(for: row) }
                }
            }
        }
    }

    @ViewBuilder
    func menu(for row: LampCommentaryShelf.Row) -> some View {
        if row.hasFrontMatter {
            Button("Read Introduction", systemImage: "book") {
                open(row, .introduction)
            }
            Divider()
        }
        ModuleShelfInfo(moduleID: row.moduleID)
    }
}
