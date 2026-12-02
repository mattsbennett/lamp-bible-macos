import Foundation
import LampCore
import LampModuleKit

/// How the reader beside the commentary pane numbers its verses: its
/// translation's `LampVersification`, and the psalm titles it keeps as
/// verse rows (`LampLibrary.titleVerses(moduleID:)`). Read off the main
/// thread once for a translation; the pane maps by it in memory (core's
/// 0097, the Mac's half).
///
/// Every commentary is keyed to the English scheme, so the pane shows the
/// English chapters the reader's chapter covers (`chaptersShown`), and its
/// verse sync crosses between the two numberings (`verseMapping`).
public struct CommentaryReaderNumbering: Sendable {
    public let versification: LampVersification
    /// The verse-0 refs the translation keeps as rows: what core's
    /// `readerVerse` asks as `holds`.
    public let titleVerses: Set<Int>

    public init(versification: LampVersification, titleVerses: Set<Int>) {
        self.versification = versification
        self.titleVerses = titleVerses
    }

    /// The commentary chapters the pane shows beside `chapter` of `book` in
    /// the reader's numbering: core's `englishChapters(covering:of:in:)`,
    /// which is the reader's own chapter where the numbering is English's.
    /// The Septuagint's Psalm 50 is the English [51], the original's
    /// Malachi 3 is [3, 4], the Septuagint's Ezra 13 is Nehemiah [3, 4], and
    /// the Septuagint's Psalm 151 is none.
    ///
    /// A chapter the numbering lacks keeps its own number, as the pane always
    /// read it: there is nothing to map it by (the phone's rule).
    public func chaptersShown(book: Int, chapter: Int) -> [LampVersification.Chapter] {
        guard versification.lastVerse(ofChapterOf: book * 1_000_000 + chapter * 1_000) != nil else {
            return [LampVersification.Chapter(book: book, chapter: chapter)]
        }
        return LampVersification.englishChapters(covering: chapter, of: book, in: versification)
    }

    /// Where a reader in this numbering opens a passage Lamp names, English
    /// `start` through `end`: core's `readerOpens`, with the titles the
    /// translation keeps as `holds`; nil where it has no verse for `start`,
    /// so the reader stays where it is.
    public func opens(_ start: Int, through end: Int? = nil) -> LampVersification.ReaderPlace? {
        LampVersification.readerOpens(start, through: end, in: versification, holds: { titleVerses.contains($0) })
    }

    /// Where the reader moves for a passage Lamp names, English `start`
    /// through `end`: the one rule for whether Open in Reader is offered and
    /// whether a link moves the reader (Codex, round 2).
    ///
    /// - The translation's numbering must have a verse for it
    ///   (`opens(_:through:)`, core's `readerOpens`), and the translation
    ///   must hold that verse's book and chapter (`chapterCounts`, its
    ///   books' chapter counts as `LampLibrary.translationBooks` reads
    ///   them): an English-numbered New Testament has no Genesis. Else
    ///   `.stay`; the note still opens in the pane.
    /// - A plan reading on screen (`planReadings`, its readings' ranges in
    ///   the reader's numbering) that holds no reading with the verse cannot
    ///   show it: the reader leaves plan mode first (`.leavePlanAndOpen`),
    ///   as Exit Plan Mode does. A reading that holds it is moved to, as
    ///   any move within a plan is.
    public func readerMove(
        _ start: Int, through end: Int? = nil, chapterCounts: [Int: Int], planReadings: [ClosedRange<Int>]? = nil
    ) -> CommentaryReaderMove {
        guard let verse = opens(start, through: end)?.start,
              let chapters = chapterCounts[verse / 1_000_000], chapters >= 1,
              (1...chapters).contains(verse / 1_000 % 1_000)
        else { return .stay }
        return .opening(verse, planReadings: planReadings)
    }

    /// How the pane's verse sync crosses between the reader's numbering and
    /// the commentary's at `chapter` of `book`; nil where every verse there
    /// is its own English counterpart both ways, so the pane syncs by verse
    /// ids as it always has. Both ways: the Septuagint's Genesis 35 lacks
    /// 35:21, and an English note on it would move the reader to 35:20 by
    /// raw ids (the phone's Codex).
    public func verseMapping(book: Int, chapter: Int) -> CommentaryVerseMapping? {
        let english = LampVersification.standard(.english)
        let head = book * 1_000_000 + chapter * 1_000
        let mapping = CommentaryVerseMapping(reader: versification, titleVerses: titleVerses)
        for verse in versification.verses(from: head, through: head + 999)
        where versification.counterparts(of: verse, in: english) != [verse] {
            return mapping
        }
        for verse in english.verses(from: head, through: head + 999)
        where english.counterparts(of: verse, in: versification) != [verse] {
            return mapping
        }
        return nil
    }
}

/// What a commentary link does to the reader (`CommentaryReaderNumbering.readerMove`).
public enum CommentaryReaderMove: Equatable, Sendable {
    /// The reader stays where it is: its translation has no verse for the
    /// passage.
    case stay
    /// The reader opens at this verse, in its own numbering.
    case open(Int)
    /// A plan reading on screen cannot show the verse: the reader leaves
    /// plan mode, then opens at it.
    case leavePlanAndOpen(Int)

    /// How the reader opens `verse`, a verse in its own numbering, with a
    /// plan reading on screen whose readings are `planReadings` (nil for
    /// none): one that holds no reading with it cannot show it, so the
    /// reader leaves plan mode first, as Exit Plan Mode does. The one plan
    /// rule for every link that moves the reader: a commentary's
    /// (`readerMove`), and a translation's cross-reference or note passage
    /// opened from its preview.
    public static func opening(_ verse: Int, planReadings: [ClosedRange<Int>]?) -> CommentaryReaderMove {
        if let planReadings, !planReadings.contains(where: { $0.contains(verse) }) {
            return .leavePlanAndOpen(verse)
        }
        return .open(verse)
    }

    /// The verse the reader opens at, if it moves.
    public var verse: Int? {
        switch self {
        case .stay: nil
        case .open(let verse), .leavePlanAndOpen(let verse): verse
        }
    }
}

/// The verse sync between a reader in its own numbering and the commentary
/// pane's rows in the English scheme, by core's verse map (0097).
public struct CommentaryVerseMapping: Sendable {
    /// The reader's numbering.
    public let reader: LampVersification
    /// The titles the reader's translation keeps as verse rows.
    public let titleVerses: Set<Int>

    public init(reader: LampVersification, titleVerses: Set<Int>) {
        self.reader = reader
        self.titleVerses = titleVerses
    }

    /// The English verses the reader's `verse` is, in reading order: every
    /// one of its counterparts, as a title can be two; none where English
    /// has none.
    public func rowVerses(forReader verse: Int) -> [Int] {
        reader.counterparts(of: verse, in: .standard(.english)).sorted()
    }

    /// The reader's verse a row covering English `start` through `end` (or
    /// `start` alone) takes the reader to, among the verses `loaded` accepts:
    /// core's one rule for both apps (`LampVersification.readerVerse(forEnglish:…)`),
    /// with the titles the translation keeps as `holds`. Nil where none of
    /// the row's verses is loaded there: the reader stays where it is.
    public func readerVerse(forRow start: Int, through end: Int? = nil, loaded: (Int) -> Bool) -> Int? {
        LampVersification.readerVerse(
            forEnglish: start, through: end, in: reader, loaded: loaded, holds: { titleVerses.contains($0) }
        )
    }
}

/// The commentary pane's verse sync at the reader's chapter: the mapping
/// there (nil for the same verse ids both ways) and the verses the reader
/// shows (`ReaderWorkspace.displayedVerseIDs`: its chapter, or a plan
/// reading's range of it).
///
/// Two are one where they were worked out for the same `source` (the
/// translation, its file's revision and the chapter, as the pane names
/// them) and the same verses shown: a sync that changes, as a translation's
/// numbering read after its reader has reported its place, re-places the
/// pane (Codex, M4 item 1).
public struct CommentaryReaderSync: Equatable, Sendable {
    public let mapping: CommentaryVerseMapping?
    public let loaded: Set<Int>
    /// What it was worked out for.
    public let source: String

    public init(mapping: CommentaryVerseMapping?, loaded: Set<Int>, source: String = "") {
        self.mapping = mapping
        self.loaded = loaded
        self.source = source
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.loaded == rhs.loaded && (lhs.mapping == nil) == (rhs.mapping == nil)
    }

    /// The English verse the pane follows for the reader's `verse`: the
    /// first of its counterparts; nil, following nothing, where it has
    /// none. The verse itself where the numbering is English's.
    public func rowVerse(forReader verse: Int) -> Int? {
        rowVerses(forReader: verse).first
    }

    /// Every English verse the reader's `verse` is, in reading order: the
    /// pane takes the first a row covers, then falls back to the rows before
    /// (0097: the Vulgate's Isaiah 9:20 is the English 9:20 and 9:21, and a
    /// note on 9:21 is the one to show where none covers 9:20; Codex).
    public func rowVerses(forReader verse: Int) -> [Int] {
        guard let mapping else { return [verse] }
        return mapping.rowVerses(forReader: verse)
    }

    /// The reader's verse the pane reports for a row on `anchor`, an English
    /// passage; nil, reporting nothing, where none of its verses is loaded.
    /// The row's first verse where the numbering is English's, as the pane
    /// always reported it.
    public func readerVerse(for anchor: VerseAnchor) -> Int? {
        guard let mapping else { return anchor.reference }
        return mapping.readerVerse(forRow: anchor.reference, through: anchor.endReference, loaded: loaded.contains)
    }
}

/// What the commentary pane reads beside the reader: the commentary, and
/// the reader's chapter, or the English chapters it covers.
///
/// Keyed on the chapters shown, never on the reader's raw chapter number
/// while its numbering is still being read (`awaitsNumbering`), so a
/// Septuagint reader at Psalm 50 never flashes the English Psalm 50.
public struct CommentaryChapterRequest: Hashable, Sendable {
    /// The reader's book and chapter, in its own numbering.
    public let bookNumber: Int?
    public let chapterNumber: Int?
    public let moduleID: String?
    /// The English chapters shown where they are not the reader's own
    /// chapter; nil where they are, as for every English reader, whose
    /// request is what it always was.
    public let covering: [LampVersification.Chapter]?
    /// The reader has a chapter, but its numbering is not read yet: nothing
    /// is read until it is.
    public let awaitsNumbering: Bool

    public init(
        bookNumber: Int?, chapterNumber: Int?, moduleID: String?,
        covering: [LampVersification.Chapter]? = nil, awaitsNumbering: Bool = false
    ) {
        self.bookNumber = bookNumber
        self.chapterNumber = chapterNumber
        self.moduleID = moduleID
        self.covering = covering
        self.awaitsNumbering = awaitsNumbering
    }

    /// The request beside a reader at `chapter` of `book`, numbered by
    /// `numbering` (nil while it is read).
    public static func beside(
        book: Int?, chapter: Int?, moduleID: String?, numbering: CommentaryReaderNumbering?
    ) -> CommentaryChapterRequest {
        guard let book, let chapter else {
            return CommentaryChapterRequest(bookNumber: book, chapterNumber: chapter, moduleID: moduleID)
        }
        guard let numbering else {
            return CommentaryChapterRequest(bookNumber: book, chapterNumber: chapter, moduleID: moduleID, awaitsNumbering: true)
        }
        let shown = numbering.chaptersShown(book: book, chapter: chapter)
        let own = [LampVersification.Chapter(book: book, chapter: chapter)]
        return CommentaryChapterRequest(
            bookNumber: book, chapterNumber: chapter, moduleID: moduleID, covering: shown == own ? nil : shown
        )
    }

    /// The pages read, in order, each one `commentaryPages` call in its own
    /// book: the reader's chapter, or each chapter it covers. None while the
    /// numbering is read, or for a chapter no English chapter holds.
    public var pages: [LampVersification.Chapter] {
        guard !awaitsNumbering, let bookNumber, let chapterNumber else { return [] }
        return covering ?? [LampVersification.Chapter(book: bookNumber, chapter: chapterNumber)]
    }

    /// Whether each page is read with the passages an earlier chapter starts
    /// and runs into it: covered English chapters need not run on, so a note
    /// filed under the chapter between two of them is on the later one
    /// (Russian Romans 14 covers English 14 and 16). The reader's own
    /// chapter is read as it always was, without them (the phone's rule).
    public var includesEarlierPassages: Bool { covering != nil }

    /// The books the pages are in, in order, each once.
    public var books: [Int] {
        var books: [Int] = []
        for page in pages where !books.contains(page.book) { books.append(page.book) }
        return books
    }

    /// The commentary book whose front matter the pane offers: the one book
    /// the chapters shown are in, where another numbering maps the reader's
    /// chapter to it (the Septuagint's Ezra 13 is Nehemiah's); nil, the
    /// reader's own book, otherwise (Codex, M4 item 1).
    public var entryBook: Int? {
        guard covering != nil, books.count == 1 else { return nil }
        return books.first
    }

    /// The reader's chapter as a chapter, for a document drawn from other
    /// chapters than its own; nil where the pages are its own.
    public var readerChapter: LampVersification.Chapter? {
        guard covering != nil, let bookNumber, let chapterNumber else { return nil }
        return LampVersification.Chapter(book: bookNumber, chapter: chapterNumber)
    }
}

/// A passage to preview and the translation its verses are numbered in,
/// passed together to the preview (Codex, round 3).
public struct CommentaryPreviewTarget: Equatable, Sendable {
    public let start: Int
    public let end: Int?
    public let translationID: String?

    public init(start: Int, end: Int?, translationID: String?) {
        self.start = start
        self.end = end
        self.translationID = translationID
    }
}

/// A commentary's passage as a preview shows it: in the numbering of the
/// translation the preview reads, the reader's (Codex, round 2).
public enum CommentaryPreview {
    /// What a link previews where no note opens: a see-note citation's own
    /// passage (`cited`), else the passage the resolver gives (`resolved`),
    /// each mapped into the reader's numbering with its translation
    /// (`target`). A citation's passage is never the target's, and never
    /// raw English beside a reader numbered otherwise (Codex, round 4).
    public static func fallback(
        cited: (start: Int, end: Int?)?, resolved: (start: Int, end: Int?)?,
        in numbering: CommentaryReaderNumbering?, translationID: String?
    ) -> CommentaryPreviewTarget? {
        guard let passage = cited ?? resolved else { return nil }
        return target(passage.start, through: passage.end, in: numbering, translationID: translationID)
    }

    /// What a link does where no note opens (`fallback`): a preview; the
    /// link's own way (its web address) where the resolver's passage has no
    /// verse in the reader's numbering; nothing for a citation whose own
    /// passage has none, as the Septuagint's Genesis 35:21: a citation
    /// opens no raw English reference in another numbering (Codex,
    /// round 5).
    public enum FallbackAction: Equatable, Sendable {
        case preview(CommentaryPreviewTarget)
        case linkOwnWay
        case nothing
    }

    public static func fallbackAction(
        cited: (start: Int, end: Int?)?, resolved: (start: Int, end: Int?)?,
        in numbering: CommentaryReaderNumbering?, translationID: String?
    ) -> FallbackAction {
        if let shown = fallback(cited: cited, resolved: resolved, in: numbering, translationID: translationID) {
            return .preview(shown)
        }
        return cited == nil ? .linkOwnWay : .nothing
    }

    /// `passage(_:through:in:)` with the translation it is mapped into, the
    /// reader's, `translationID`.
    public static func target(
        _ start: Int, through end: Int?, in numbering: CommentaryReaderNumbering?, translationID: String?
    ) -> CommentaryPreviewTarget? {
        passage(start, through: end, in: numbering).map {
            CommentaryPreviewTarget(start: $0.start, end: $0.end, translationID: translationID)
        }
    }

    /// English `start` through `end` as `numbering` opens them
    /// (`readerOpens`): the Septuagint previews the English Psalm 51:1 as
    /// its 50:3. Nil where that translation has no verse for it. With no
    /// numbering read yet, the passage as Lamp names it.
    public static func passage(
        _ start: Int, through end: Int?, in numbering: CommentaryReaderNumbering?
    ) -> (start: Int, end: Int?)? {
        guard let numbering else { return (start, end) }
        return numbering.opens(start, through: end).map { ($0.start, $0.end) }
    }
}
