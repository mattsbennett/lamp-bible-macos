import Foundation
import LampCore
import LampModuleKit

/// Everything a reader shows for one chapter of one translation.
///
/// Gathered as a value rather than left as separate properties, because these
/// belong together: they are all read for the same chapter, they are all
/// replaced when the reader moves, and holding half of one chapter beside half
/// of another is never right. A window reading Genesis and a window reading
/// John need one of these each.
///
/// The library's own data — which modules are installed, every highlight ever
/// made — stays in the library. This is what a place in scripture looks like
/// once that data has been read for it.
public struct ReaderChapterContents: Equatable, Sendable {
    public var chapter: LampChapter?
    /// The reader's own highlights, by verse.
    public var highlightsByReference: [Int: [LampVerseHighlight]]
    /// Highlights from installed modules, by verse.
    public var installedHighlightsByReference: [Int: [LampVerseHighlight]]
    /// Verses in My Notes, also used for reader chat.
    public private(set) var personalNoteModified: [Int: Date] = [:]
    public var noteReferences: Set<Int>
    public var editableNotesByReference: [Int: [LampVerseNote]]
    /// Notes from installed modules, by verse.
    public var installedNotesByReference: [Int: [LampVerseNote]]

    public static let empty = ReaderChapterContents()

    public init(
        chapter: LampChapter? = nil,
        highlightsByReference: [Int: [LampVerseHighlight]] = [:],
        installedHighlightsByReference: [Int: [LampVerseHighlight]] = [:],
        noteReferences: Set<Int> = [],
        editableNotesByReference: [Int: [LampVerseNote]] = [:],
        installedNotesByReference: [Int: [LampVerseNote]] = [:]
    ) {
        self.chapter = chapter
        self.highlightsByReference = highlightsByReference
        self.installedHighlightsByReference = installedHighlightsByReference
        self.noteReferences = noteReferences
        self.editableNotesByReference = editableNotesByReference
        self.installedNotesByReference = installedNotesByReference
    }

    /// Sorts what a chapter's reads returned into what the reader asks for.
    ///
    /// Two filters live here rather than at the call sites that fetch, so a
    /// second reader cannot acquire a different idea of them:
    ///
    /// - A module's highlights are kept only where they were made against the
    ///   translation being read. Offsets belong to a particular text, so a
    ///   highlight from another translation would mark the wrong words.
    /// - Keep My Notes separate from the reader's editable modules so
    ///   sharing a chapter with reader chat includes only My Notes.
    public init(
        chapter: LampChapter,
        translationID: String,
        highlights: [LampVerseHighlight],
        notes: [LampVerseNote],
        installedHighlights: [LampVerseHighlight],
        editableNotes: [LampVerseNote] = [],
        installedNotes: [LampVerseNote]
    ) {
        self.chapter = chapter
        self.highlightsByReference = Dictionary(grouping: highlights, by: \.reference)
        self.installedHighlightsByReference = Dictionary(
            // By translation, not by exact id: a highlight keeps the id its
            // translation had first, so an exact test hid every one of them
            // the moment the module was renamed.
            grouping: installedHighlights.filter {
                LampTranslationID.sameTranslation($0.translationID, translationID)
            },
            by: \.reference
        )
        for note in notes where note.moduleID == LampPersonalModule.notes.id {
            personalNoteModified[note.reference] = max(personalNoteModified[note.reference] ?? .distantPast, note.lastModified)
        }
        self.noteReferences = Set(personalNoteModified.keys)
        self.editableNotesByReference = Dictionary(grouping: editableNotes, by: \.reference)
        self.installedNotesByReference = Dictionary(grouping: installedNotes, by: \.reference)
    }
}
