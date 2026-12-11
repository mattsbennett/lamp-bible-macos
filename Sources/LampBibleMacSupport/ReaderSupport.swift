import AppKit
import Foundation
import LampCore
import LampModuleKit

/// Resolves attributed-string links at a point in supported AppKit selectable
/// text implementations. Callers can use either `NSTextField` or `NSTextView`.
public struct ReaderTextHit: Equatable, Sendable {
    public let link: URL?
    public let word: String?

    public init(link: URL?, word: String?) {
        self.link = link
        self.word = word
    }
}

@MainActor
public enum ReaderTextLinkHitTester {
    public static func link(at point: NSPoint, in textView: NSTextView) -> URL? {
        hit(at: point, in: textView)?.link
    }

    /// The character on a glyph under `point`, in the view's space, for a
    /// TextKit 2 view; nil for a TextKit 1 one, which this never switches.
    public static func characterIndex(at point: NSPoint, inTextKit2View textView: NSTextView) -> Int? {
        guard let textStorage = textView.textStorage, textStorage.length > 0,
              let textLayoutManager = textView.textLayoutManager else { return nil }
        let containerPoint = NSPoint(
            x: point.x - textView.textContainerOrigin.x,
            y: point.y - textView.textContainerOrigin.y
        )
        guard let index = characterIndex(at: containerPoint, in: textLayoutManager, string: textStorage.string as NSString),
              index < textStorage.length else { return nil }
        return index
    }

    public static func hit(at point: NSPoint, in textView: NSTextView) -> ReaderTextHit? {
        guard let textStorage = textView.textStorage,
              let index = characterIndex(at: point, in: textView) else { return nil }
        return hit(atCharacterIndex: index, attributedString: textStorage)
    }

    /// The character on a glyph under `point`, in the view's space, or nil
    /// where no glyph is: what a click there is on.
    public static func characterIndex(at point: NSPoint, in textView: NSTextView) -> Int? {
        guard let textStorage = textView.textStorage, textStorage.length > 0 else { return nil }
        // A TextKit 2 view, such as the study pane's commentary: asking it for
        // `layoutManager` would switch it to TextKit 1 for good, so its own
        // layout manager finds the character.
        if textView.textLayoutManager != nil {
            return characterIndex(at: point, inTextKit2View: textView)
        }
        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return nil }
        let containerPoint = NSPoint(
            x: point.x - textView.textContainerOrigin.x,
            y: point.y - textView.textContainerOrigin.y
        )
        return characterIndex(
            at: containerPoint, length: textStorage.length,
            layoutManager: layoutManager, textContainer: textContainer
        )
    }

    public static func link(at point: NSPoint, in textField: NSTextField) -> URL? {
        hit(at: point, in: textField)?.link
    }

    public static func hit(at point: NSPoint, in textField: NSTextField) -> ReaderTextHit? {
        let attributedString = textField.attributedStringValue
        guard attributedString.length > 0 else { return nil }

        let drawingRect = textField.cell?.drawingRect(forBounds: textField.bounds)
            ?? textField.bounds
        guard drawingRect.contains(point), drawingRect.width > 0, drawingRect.height > 0 else {
            return nil
        }

        let textStorage = NSTextStorage(attributedString: attributedString)
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(size: drawingRect.size)
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = textField.lineBreakMode
        textContainer.maximumNumberOfLines = textField.maximumNumberOfLines
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: textContainer)

        let containerPoint = NSPoint(
            x: point.x - drawingRect.minX,
            y: point.y - drawingRect.minY
        )
        guard let index = characterIndex(
            at: containerPoint, length: attributedString.length,
            layoutManager: layoutManager, textContainer: textContainer
        ) else { return nil }
        return hit(atCharacterIndex: index, attributedString: attributedString)
    }

    /// The character on a glyph under `point`, in a TextKit 1 container's
    /// space, or nil off every glyph.
    private static func characterIndex(
        at point: NSPoint,
        length: Int,
        layoutManager: NSLayoutManager,
        textContainer: NSTextContainer
    ) -> Int? {
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: point,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: textContainer
        )
        guard glyphRect.insetBy(dx: -2, dy: -2).contains(point) else { return nil }

        let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard characterIndex < length else { return nil }
        return characterIndex
    }

    /// The character under `point` in a TextKit 2 layout, in the container's
    /// space, or nil when the point is not on a glyph: past a line's end, or
    /// between paragraphs.
    private static func characterIndex(at point: NSPoint, in layoutManager: NSTextLayoutManager, string: NSString) -> Int? {
        guard let fragment = layoutManager.textLayoutFragment(for: point) else { return nil }
        let frame = fragment.layoutFragmentFrame
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        guard let line = fragment.textLineFragments.first(where: {
            $0.typographicBounds.insetBy(dx: -2, dy: -2).contains(local)
        }) else { return nil }
        let bounds = line.typographicBounds
        let inLine = CGPoint(x: local.x - bounds.minX, y: local.y - bounds.minY)
        let index = line.characterIndex(for: inLine)
        guard index >= line.characterRange.location, index < NSMaxRange(line.characterRange) else { return nil }
        let paragraphStart = layoutManager.offset(
            from: layoutManager.documentRange.location,
            to: fragment.rangeInElement.location
        )
        let documentIndex = paragraphStart + index
        guard documentIndex < string.length else { return nil }
        // On the glyph itself, as the TextKit 1 path checks its glyph's rect:
        // the whole composed character's own segments, which right-to-left
        // text and combining marks make more than two neighbouring edges.
        let composed = string.rangeOfComposedCharacterSequence(at: documentIndex)
        guard let start = layoutManager.location(layoutManager.documentRange.location, offsetBy: composed.location),
              let end = layoutManager.location(start, offsetBy: composed.length),
              let range = NSTextRange(location: start, end: end) else { return nil }
        var isOnGlyph = false
        layoutManager.enumerateTextSegments(in: range, type: .standard, options: []) { _, segment, _, _ in
            isOnGlyph = segment.insetBy(dx: -2, dy: -2).contains(point)
            return !isOnGlyph
        }
        return isOnGlyph ? documentIndex : nil
    }

    private static func hit(atCharacterIndex characterIndex: Int, attributedString: NSAttributedString) -> ReaderTextHit? {
        var effectiveLinkRange = NSRange(location: NSNotFound, length: 0)
        _ = attributedString.attribute(
            .link,
            at: characterIndex,
            effectiveRange: &effectiveLinkRange
        )
        // Through the reader's one resolver: a numeral among several at
        // one place opens its own note, not the group's shared link.
        var link = ReaderTextMarks.link(in: attributedString.attributes(at: characterIndex, effectiveRange: nil))
        if link == nil {
            var internalRange = NSRange(location: NSNotFound, length: 0)
            let internalValue = attributedString.attribute(
                ReaderLookupMarks.link,
                at: characterIndex,
                effectiveRange: &internalRange
            )
            if let url = linkURL(from: internalValue), LexiconLookupLink(url: url) != nil {
                link = url
                effectiveLinkRange = internalRange
            }
        }

        let linkedText: String? = if link != nil,
                                    effectiveLinkRange.location != NSNotFound,
                                    NSMaxRange(effectiveLinkRange) <= attributedString.length {
            attributedString.attributedSubstring(from: effectiveLinkRange).string
        } else {
            nil
        }
        let word = linkedText.flatMap(nonemptyTrimmed(_:))
            ?? word(atUTF16Offset: characterIndex, in: attributedString.string)
        return ReaderTextHit(link: link, word: word)
    }

    private static func linkURL(from value: Any?) -> URL? {
        if let url = value as? URL { return url }
        if let string = value as? String { return URL(string: string) }
        return nil
    }

    private static func nonemptyTrimmed(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The word at `offset`, looked for in its own paragraph. The text can
    /// be a whole chapter of commentary, and this runs on every pointer move:
    /// searching from the start cost a millisecond and more a move near a
    /// chapter's end, and twelve in Chinese. Words never run across a
    /// paragraph break, so in text of one script the paragraph gives the
    /// words the whole text would. Where scripts mix, the whole-text search
    /// carried the dictionary's state from one into the next and split words
    /// either way (`Ἐν` after Japanese, `聞き` after Chinese); the paragraph
    /// is read on its own, the same wherever it falls. A fixed window around
    /// the offset split Chinese mid-sentence.
    static func word(atUTF16Offset offset: Int, in text: String) -> String? {
        let string = text as NSString
        guard string.length > 0, offset >= 0, offset < string.length else { return nil }
        let window = string.paragraphRange(for: NSRange(location: offset, length: 0))
        var clickedWord: String?
        string.enumerateSubstrings(in: window, options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            guard NSLocationInRange(offset, range) else { return }
            clickedWord = string.substring(with: range)
            stop.pointee = true
        }
        return clickedWord.flatMap(nonemptyTrimmed(_:))
    }
}

public struct LexiconLookupLink: Equatable, Sendable {
    public let keys: [String]
    public let reference: Int
    /// The word as it appears in the verse. Carried along so the dictionary can say
    /// which word it is answering about — a lookup can resolve to several Strong's
    /// keys, and several entries per key, which is unreadable without it.
    public let word: String?
    /// The word's lettered numbers (`H1254A`), which say where in what the
    /// plain keys find to open (`LampSubMeaning`). Never upper-cased: the
    /// letter's case is part of the number (H2148z and H2148Z are two people).
    public let subKeys: [String]

    public init?(keys: [String], reference: Int, word: String? = nil, subKeys: [String] = []) {
        var seen: Set<String> = []
        let normalizedKeys = keys.compactMap { rawKey -> String? in
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !key.isEmpty, seen.insert(key).inserted else { return nil }
            return key
        }
        guard !normalizedKeys.isEmpty, reference > 0 else { return nil }
        self.keys = normalizedKeys
        self.reference = reference
        let trimmedWord = word?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.word = trimmedWord?.isEmpty == false ? trimmedWord : nil
        var seenSubKeys: Set<String> = []
        self.subKeys = subKeys.compactMap { rawKey -> String? in
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, seenSubKeys.insert(key).inserted else { return nil }
            return key
        }
    }

    /// The lettered numbers of the words in `annotations` for `keys`: each
    /// word's own, for each of its plain keys that is looked up.
    public static func subKeys(for keys: [String], in annotations: [LampVerseAnnotation]) -> [String] {
        annotations.flatMap { annotation in
            keys.compactMap {
                LampSubMeaning.key(for: $0, strongs: annotation.strongs, subKey: annotation.subKey)
            }
        }
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == "lamp-lexicon",
              url.host?.lowercased() == "lookup",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawReference = components.queryItems?.first(where: { $0.name == "reference" })?.value,
              let reference = Int(rawReference) else { return nil }
        let keys = components.queryItems?
            .filter { $0.name == "key" }
            .compactMap(\.value) ?? []
        let word = components.queryItems?.first { $0.name == "word" }?.value
        let subKeys = components.queryItems?
            .filter { $0.name == "sub" }
            .compactMap(\.value) ?? []
        self.init(keys: keys, reference: reference, word: word, subKeys: subKeys)
    }

    public var url: URL? {
        var components = URLComponents()
        components.scheme = "lamp-lexicon"
        components.host = "lookup"
        components.queryItems = keys.map { URLQueryItem(name: "key", value: $0) }
            + [URLQueryItem(name: "reference", value: String(reference))]
            + (word.map { [URLQueryItem(name: "word", value: $0)] } ?? [])
            + subKeys.map { URLQueryItem(name: "sub", value: $0) }
        return components.url
    }
}

/// The words a dictionary lookup was made from in the reader: the whole run
/// of one lookup's link, in the column it was clicked in.
///
/// Held as which words they are, not where they were drawn, so the same
/// words are found again in text built afresh: at another size, in another
/// layout, with a highlight added or a note's numeral shown.
public struct ReaderLookupMark: Equatable, Sendable {
    /// The lookup's link as the text carries it (`ReaderLookupMarks.link`):
    /// its keys, its verse and its word.
    public let link: String
    /// The companion translation the words are in; nil in the translation
    /// being read.
    public let translationID: String?
    /// Which of the column's runs of this link it is, from 0: a verse can
    /// hold the same word, looked up the same way, twice.
    public let occurrence: Int

    public init(link: String, translationID: String?, occurrence: Int) {
        self.link = link
        self.translationID = translationID
        self.occurrence = occurrence
    }

    /// By their bytes, as ids are: `String`'s own `==` takes canonically
    /// equivalent spellings for one.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        LampExactID.same(lhs.link, rhs.link)
            && LampExactID.same(lhs.translationID, rhs.translationID)
            && lhs.occurrence == rhs.occurrence
    }
}

/// Finding a lookup's words in the reader's text (`ReaderLookupMark`).
public enum ReaderLookupMarks {
    /// Where the reader's text carries a word's lookup link: Lamp's own
    /// hit-test metadata rather than `.link`, which would show the routing
    /// URL on hover and change what a right-click selects.
    public static let link = NSAttributedString.Key.languageIdentifier

    /// The lookup a character is part of, and the whole run of it there.
    /// Nil where the character carries no lookup.
    public static func mark(at index: Int, in text: NSAttributedString) -> (mark: ReaderLookupMark, range: NSRange)? {
        guard index >= 0, index < text.length,
              let link = linkString(text.attribute(Self.link, at: index, effectiveRange: nil)) else { return nil }
        let translationID = text.attribute(ReaderTextMarks.translation, at: index, effectiveRange: nil) as? String
        let spans = spans(of: link, translationID: translationID, in: text)
        guard let occurrence = spans.firstIndex(where: { NSLocationInRange(index, $0) }) else { return nil }
        return (ReaderLookupMark(link: link, translationID: translationID, occurrence: occurrence), spans[occurrence])
    }

    /// Whether `mark` is words of `lookup`: its link is the lookup's.
    public static func belongs(_ mark: ReaderLookupMark, to lookup: LexiconLookupLink) -> Bool {
        URL(string: mark.link).flatMap(LexiconLookupLink.init(url:)) == lookup
    }

    /// Where `mark`'s words are drawn in `text`, or nil where the text does
    /// not hold them.
    public static func range(of mark: ReaderLookupMark, in text: NSAttributedString) -> NSRange? {
        let spans = spans(of: mark.link, translationID: mark.translationID, in: text)
        return spans.indices.contains(mark.occurrence) ? spans[mark.occurrence] : nil
    }

    /// Each whole run of `link` in one column, in order. Every attribute
    /// change inside one — a highlight's edge, red letters, an italic word —
    /// leaves the link's value alone, so its longest run is the lookup's
    /// words; a note's numeral or letter set among them parts the run but not
    /// the words, so a run that resumes past apparatus alone is the same one.
    static func spans(of link: String, translationID: String?, in text: NSAttributedString) -> [NSRange] {
        var spans: [NSRange] = []
        text.enumerateAttribute(Self.link, in: NSRange(location: 0, length: text.length)) { value, run, _ in
            guard let value = linkString(value), LampExactID.same(value, link),
                  LampExactID.same(
                    text.attribute(ReaderTextMarks.translation, at: run.location, effectiveRange: nil) as? String,
                    translationID
                  ) else { return }
            if let last = spans.last,
               isApparatus(NSRange(location: NSMaxRange(last), length: run.location - NSMaxRange(last)), in: text) {
                spans[spans.count - 1] = NSUnionRange(last, run)
            } else {
                spans.append(run)
            }
        }
        return spans
    }

    private static func isApparatus(_ range: NSRange, in text: NSAttributedString) -> Bool {
        var all = true
        text.enumerateAttribute(ReaderTextMarks.apparatus, in: range) { value, _, stop in
            if value == nil {
                all = false
                stop.pointee = true
            }
        }
        return all
    }

    private static func linkString(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        return (value as? URL)?.absoluteString
    }
}

/// An internal link attached to scripture annotations in selectable prose such
/// as quiz questions and answers. Keeping both endpoints lets future previews
/// retain the annotated range even though today's reader opens at its first verse.
public struct ScriptureAnnotationLink: Equatable, Sendable {
    public let startReference: Int
    public let endReference: Int

    public init?(startReference: Int, endReference: Int? = nil) {
        let resolvedEnd = endReference ?? startReference
        guard startReference > 0, resolvedEnd >= startReference else { return nil }
        self.startReference = startReference
        self.endReference = resolvedEnd
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == "lamp-scripture",
              url.host?.lowercased() == "open",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawStart = components.queryItems?.first(where: { $0.name == "start" })?.value,
              let start = Int(rawStart) else { return nil }
        let end = components.queryItems?
            .first(where: { $0.name == "end" })?
            .value
            .flatMap(Int.init)
        self.init(startReference: start, endReference: end)
    }

    public var url: URL? {
        var components = URLComponents()
        components.scheme = "lamp-scripture"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "start", value: String(startReference)),
            URLQueryItem(name: "end", value: String(endReference)),
        ]
        return components.url
    }
}

/// A quiz question's or answer's words with each scripture annotation linked
/// to its passage.
///
/// A quiz annotation's `start` and `end` count code points into its text, as
/// `quiz_schema.json` says and the writer counts them (Python string
/// positions), not Characters. Each goes through one `LampVerseOffsets` for
/// the text, and a range that starts or ends inside a Character covers the
/// whole Character, as the reader's tags do, so a link never splits a letter
/// from its marks or half an emoji. One that reaches past the text, or names
/// no passage, links nothing — as the phone reads them (`QuizText`).
public enum QuizAnnotatedText {
    public static func attributed(
        _ content: String, annotations: [LampVerseAnnotation]
    ) -> AttributedString {
        var attributed = AttributedString(content)
        guard !annotations.isEmpty else { return attributed }
        let offsets = LampVerseOffsets(content)
        for annotation in annotations {
            guard let startReference = annotation.startReference,
                  annotation.startOffset >= 0,
                  annotation.endOffset > annotation.startOffset,
                  annotation.endOffset <= offsets.scalarCount,
                  let link = ScriptureAnnotationLink(
                    startReference: startReference,
                    endReference: annotation.endReference
                  )?.url,
                  let units = offsets.utf16Range(fromScalar: annotation.startOffset, to: annotation.endOffset),
                  let range = Range<AttributedString.Index>(units, in: attributed)
            else { continue }
            attributed[range].link = link
        }
        return attributed
    }
}

/// Coalesces the native AppKit link callback with the reader's click fallback.
/// Both may observe the same click, but opening the inspector twice can replace
/// an in-flight lookup request and make link activation appear intermittent.
public struct ReaderLinkActivationGate: Sendable {
    public let duplicateInterval: TimeInterval
    private var lastURL: URL?
    private var lastActivationTime: TimeInterval?

    public init(duplicateInterval: TimeInterval = 0.4) {
        self.duplicateInterval = duplicateInterval
    }

    public mutating func shouldActivate(_ url: URL, at time: TimeInterval) -> Bool {
        defer {
            lastURL = url
            lastActivationTime = time
        }
        guard lastURL == url, let lastActivationTime else { return true }
        return time - lastActivationTime > duplicateInterval
    }
}

/// Adds enough non-content space after a scroll-linked passage for its final
/// anchor to reach the viewport's top edge. Completion checks subtract this
/// artificial tail so reaching the real passage end keeps its original meaning.
public enum ReaderScrollTail {
    public static func height(for viewportHeight: CGFloat) -> CGFloat {
        max(viewportHeight - 1, 0)
    }

    public static func hasReachedContentBottom(
        visibleMaxY: CGFloat,
        totalContentHeight: CGFloat,
        viewportHeight: CGFloat,
        tolerance: CGFloat = 8
    ) -> Bool {
        visibleMaxY >= totalContentHeight - height(for: viewportHeight) - tolerance
    }
}

/// How much neighboring scripture a reference preview includes. The raw values
/// intentionally match iOS so the choices keep the same meaning across apps.
public enum ScripturePreviewContextAmount: Int, CaseIterable, Hashable, Sendable {
    case oneVerse = 1
    case threeVerses = 3
    case chapter = 0

    fileprivate var neighboringVerseCount: Int? {
        switch self {
        case .oneVerse: 1
        case .threeVerses: 3
        case .chapter: nil
        }
    }
}

public struct ScripturePreviewReference: Equatable, Sendable {
    public let reference: Int
    public let isContext: Bool

    public init(reference: Int, isContext: Bool) {
        self.reference = reference
        self.isContext = isContext
    }
}

public enum ScripturePreviewContextResolver {
    /// Selects the primary range and its neighboring verses from one chapter.
    /// Multi-chapter loading remains the caller's responsibility because context
    /// is deliberately only added around compact, single-chapter references.
    public static func references(
        in chapterReferences: [Int],
        from startReference: Int,
        to endReference: Int,
        contextAmount: ScripturePreviewContextAmount
    ) -> [ScripturePreviewReference] {
        guard startReference > 0, endReference >= startReference,
              let firstPrimaryIndex = chapterReferences.firstIndex(where: {
                  $0 >= startReference && $0 <= endReference
              }),
              let lastPrimaryIndex = chapterReferences.lastIndex(where: {
                  $0 >= startReference && $0 <= endReference
              }) else { return [] }

        let bounds: ClosedRange<Int>
        if let neighboringVerseCount = contextAmount.neighboringVerseCount {
            bounds = (
                max(0, firstPrimaryIndex - neighboringVerseCount)
                    ... min(chapterReferences.count - 1, lastPrimaryIndex + neighboringVerseCount)
            )
        } else {
            bounds = chapterReferences.indices.first!...chapterReferences.indices.last!
        }

        return bounds.map { index in
            let reference = chapterReferences[index]
            return ScripturePreviewReference(
                reference: reference,
                isContext: reference < startReference || reference > endReference
            )
        }
    }
}

public typealias StrongsKey = LampStrongsKey

public struct ReadAloudItem: Codable, Equatable, Identifiable, Sendable {
    public let reference: Int
    public let verseNumber: Int
    public let text: String

    public var id: Int { reference }

    public init(reference: Int, verseNumber: Int, text: String) {
        self.reference = reference
        self.verseNumber = verseNumber
        self.text = text
    }
}

public struct ReadAloudQueue: Codable, Equatable, Sendable {
    public private(set) var items: [ReadAloudItem]
    public private(set) var currentIndex: Int?

    public init(items: [ReadAloudItem] = [], startingAt reference: Int? = nil) {
        self.items = items
        guard !items.isEmpty else {
            currentIndex = nil
            return
        }
        currentIndex = reference.flatMap { reference in
            items.firstIndex { $0.reference == reference }
        } ?? items.startIndex
    }

    public var current: ReadAloudItem? {
        guard let currentIndex, items.indices.contains(currentIndex) else { return nil }
        return items[currentIndex]
    }

    public var remainingItems: ArraySlice<ReadAloudItem> {
        guard let currentIndex, items.indices.contains(currentIndex) else { return [] }
        return items[currentIndex...]
    }

    @discardableResult
    public mutating func advance() -> ReadAloudItem? {
        guard let currentIndex else { return nil }
        let nextIndex = items.index(after: currentIndex)
        guard items.indices.contains(nextIndex) else {
            self.currentIndex = nil
            return nil
        }
        self.currentIndex = nextIndex
        return items[nextIndex]
    }

    public mutating func stop() {
        currentIndex = nil
    }
}

/// What the reader marks in the margin beside a run of verse text: the verse
/// being studied, and the verses that carry notes.
///
/// In the margin rather than in the text, because the text's own marks are
/// taken: three of the four highlight styles are underlines, a translation's
/// variants are underlined too, and a fill would read as another highlight.
public struct ReaderMarginMarks: Equatable, Sendable {
    public struct NoteKinds: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        /// The reader's own note.
        public static let personal = NoteKinds(rawValue: 1 << 0)
        /// A note from an installed study module.
        public static let module = NoteKinds(rawValue: 1 << 1)
    }

    public struct Note: Equatable, Sendable {
        /// Where the verse's number is in the text, in UTF-16 units.
        public let location: Int
        public let reference: Int
        public let kinds: NoteKinds

        public init(location: Int, reference: Int, kinds: NoteKinds) {
            self.location = location
            self.reference = reference
            self.kinds = kinds
        }
    }

    /// One icon in the margin, beside the line where a verse with a note of
    /// its kind begins.
    public struct Icon: Equatable, Sendable {
        public let line: Int
        public let kind: NoteKinds
        public let reference: Int

        public init(line: Int, kind: NoteKinds, reference: Int) {
            self.line = line
            self.kind = kind
            self.reference = reference
        }
    }

    /// The selected verse's characters in the text, when any of them are here.
    public var selectedRange: NSRange?
    public var notes: [Note]

    public init(selectedRange: NSRange? = nil, notes: [Note] = []) {
        self.selectedRange = selectedRange
        self.notes = notes
    }

    public static let none = ReaderMarginMarks()

    public var isEmpty: Bool { selectedRange == nil && notes.isEmpty }

    /// The icons for notes, given the line each one's verse begins on.
    ///
    /// Two verses can begin on one line, and the line shows each kind once:
    /// a second icon of a kind would repeat the first, and the margin has
    /// room for two. Each icon stands for the first verse on the line with a
    /// note of its kind, so the two beside one line can belong to different
    /// verses. The reader's own note comes first, nearer the text.
    public static func icons(for notes: [(line: Int, note: Note)]) -> [Icon] {
        var shown = Set<[Int]>()
        var icons: [Icon] = []
        for (line, note) in notes {
            for kind in [NoteKinds.personal, .module] where note.kinds.contains(kind) {
                guard shown.insert([line, kind.rawValue]).inserted else { continue }
                icons.append(Icon(line: line, kind: kind, reference: note.reference))
            }
        }
        return icons.sorted { ($0.line, $0.kind.rawValue) < ($1.line, $1.kind.rawValue) }
    }
}

/// The reader's value types, moved to core (`LampReaderParallelRows`,
/// `LampReaderCitationFormatter`), under the names this app's code calls them.
public typealias ReaderParallelRow = LampReaderParallelRow
public typealias ReaderParallelCompanion = LampReaderParallelCompanion
public typealias ReaderParallelRows = LampReaderParallelRows
public typealias ReaderCitationVerse = LampReaderCitationVerse
public typealias ReaderCitationFormatter = LampReaderCitationFormatter

public struct ReaderParagraphSegment: Equatable, Sendable {
    public let reference: Int
    public let characterCount: Int

    public init(reference: Int, characterCount: Int) {
        self.reference = reference
        self.characterCount = max(characterCount, 1)
    }
}

public enum ReaderParagraphAnchorResolver {
    /// Approximates the verse crossing the viewport edge inside one continuously
    /// rendered paragraph. SwiftUI exposes the paragraph as a single scroll target,
    /// so character-weighted segments preserve verse-level linking without changing
    /// the reader's inline paragraph layout.
    public static func reference(
        at progress: Double,
        in segments: [ReaderParagraphSegment]
    ) -> Int? {
        guard !segments.isEmpty else { return nil }
        let progress = progress.isFinite ? min(max(progress, 0), 1) : 0
        let total = segments.reduce(0) { $0 + $1.characterCount }
        let target = progress * Double(total)
        var cumulative = 0

        for (index, segment) in segments.enumerated() {
            cumulative += segment.characterCount
            if target < Double(cumulative) || index == segments.indices.last {
                return segment.reference
            }
        }
        return segments.last?.reference
    }
}

public enum ReaderTextRangeMapper {
    public static func characterRange(in text: String, utf16Range: NSRange) -> ReaderTextRange? {
        guard utf16Range.location != NSNotFound,
              utf16Range.length > 0,
              let stringRange = Range(utf16Range, in: text) else { return nil }
        return ReaderTextRange(
            startOffset: text.distance(from: text.startIndex, to: stringRange.lowerBound),
            endOffset: text.distance(from: text.startIndex, to: stringRange.upperBound)
        )
    }

    public static func utf16Range(in text: String, characterRange: ReaderTextRange) -> NSRange? {
        guard characterRange.startOffset >= 0,
              characterRange.endOffset > characterRange.startOffset,
              characterRange.endOffset <= text.count else { return nil }
        let start = text.index(text.startIndex, offsetBy: characterRange.startOffset)
        let end = text.index(text.startIndex, offsetBy: characterRange.endOffset)
        return NSRange(start..<end, in: text)
    }
}

public struct ReaderBookStructure: Equatable, Sendable {
    public let bookNumber: Int
    public let chapterCount: Int

    public init(bookNumber: Int, chapterCount: Int) {
        self.bookNumber = bookNumber
        self.chapterCount = chapterCount
    }
}

public struct ReaderChapterLocation: Equatable, Hashable, Sendable {
    public let bookNumber: Int
    public let chapterNumber: Int

    public init(bookNumber: Int, chapterNumber: Int) {
        self.bookNumber = bookNumber
        self.chapterNumber = chapterNumber
    }
}

public enum ReaderPassageChapterPlanner {
    /// Expands an encoded scripture range into each chapter it crosses, including
    /// book boundaries. Verse clipping remains the renderer's responsibility.
    public static func locations(
        from startReference: Int,
        to endReference: Int,
        books: [ReaderBookStructure]
    ) -> [ReaderChapterLocation] {
        guard startReference > 0, endReference >= startReference else { return [] }
        let start = components(of: startReference)
        let end = components(of: endReference)
        guard start.book > 0, start.chapter > 0,
              end.book > 0, end.chapter > 0 else { return [] }

        let orderedBooks = books.sorted { $0.bookNumber < $1.bookNumber }
        guard let startBook = orderedBooks.first(where: { $0.bookNumber == start.book }),
              let endBook = orderedBooks.first(where: { $0.bookNumber == end.book }),
              start.chapter <= startBook.chapterCount,
              end.chapter <= endBook.chapterCount else { return [] }

        var result: [ReaderChapterLocation] = []
        for book in orderedBooks where book.bookNumber >= start.book && book.bookNumber <= end.book {
            let firstChapter = book.bookNumber == start.book ? start.chapter : 1
            let lastChapter = book.bookNumber == end.book ? end.chapter : book.chapterCount
            guard firstChapter <= lastChapter else { return [] }
            for chapter in firstChapter...lastChapter {
                result.append(ReaderChapterLocation(
                    bookNumber: book.bookNumber,
                    chapterNumber: chapter
                ))
            }
        }
        return result
    }

    private static func components(of reference: Int) -> (book: Int, chapter: Int) {
        (reference / 1_000_000, (reference / 1_000) % 1_000)
    }
}

public typealias ReadingTimeEstimator = LampReadingTimeEstimator

public struct ReadingReminderConfiguration: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var hour: Int
    public var minute: Int

    public init(isEnabled: Bool, hour: Int, minute: Int) {
        self.isEnabled = isEnabled
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
    }

    public var dateComponents: DateComponents {
        DateComponents(hour: hour, minute: minute)
    }
}

public typealias LampDeepLinkSection = LampApplicationSection

public enum LampDeepLink: Equatable, Sendable {
    case reader(reference: Int, translationID: String?)
    case reading(reference: Int, endReference: Int?, openExternal: Bool)
    case strongs(String)
    /// A book, or a section in it, or a block in that section by its `id`.
    case book(moduleID: String?, sectionID: String?, anchor: String?)
    /// A commentary's note or front matter, a block in either, opened by
    /// core's resolver: the reader at its passage, where the reader's
    /// translation has it (`readerOpens`), and the commentary pane at the
    /// place (`CommentaryLinkOpening`).
    case commentary(LampApplicationLink)
    case writing(id: String)
    case section(LampDeepLinkSection)
    case moduleFile(URL)
    case dataFile(URL)

    public init?(url: URL) {
        guard let link = LampApplicationLink(url: url) else { return nil }
        switch link {
        case .verse(let reference, _, let translationID):
            self = .reader(reference: reference, translationID: translationID)
        case .reading(let reference, let endReference, let openExternal):
            self = .reading(
                reference: reference, endReference: endReference,
                openExternal: openExternal
            )
        case .strongs(let key):
            self = .strongs(key)
        case .reader(let reference?, let translationID):
            self = .reader(reference: reference, translationID: translationID)
        case .reader:
            self = .section(.reader)
        case .book(let moduleID, let sectionID, let anchor):
            self = .book(moduleID: moduleID, sectionID: sectionID, anchor: anchor)
        case .commentaryPassage, .commentaryFrontMatter:
            self = .commentary(link)
        case .dictionaryEntry:
            // A dictionary article's link to another (core's lexicon 3.1,
            // `LexiconArticlesPlan.md`): opened once the Mac draws articles
            // (M2). Until then nothing opens, as on a build that predates it.
            return nil
        case .writing(let id):
            self = .writing(id: id)
        case .section(let section):
            self = .section(section)
        case .moduleFile(let url):
            self = .moduleFile(url)
        case .dataFile(let url):
            self = .dataFile(url)
        }
    }
}

public enum DevotionalMarkdownBlock: Equatable, Sendable {
    case text(String)
    case image(caption: String, url: URL)
    case audio(label: String, url: URL)
}

public enum DevotionalMarkdownParser {
    private static let imagePattern = try! NSRegularExpression(pattern: #"^!\[([^]]*)\]\(([^)]+)\)$"#)
    private static let linkPattern = try! NSRegularExpression(pattern: #"^\[([^]]+)\]\(([^)]+)\)$"#)

    public static func parse(_ markdown: String) -> [DevotionalMarkdownBlock] {
        var result: [DevotionalMarkdownBlock] = []
        var textLines: [String] = []
        func flushText() {
            let text = textLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { result.append(.text(text)) }
            textLines.removeAll()
        }

        // A fenced block is the author's literal text, whatever it holds.
        // Without this a `![map](media/M)` written *as an example* inside
        // one became a picture, and the flush that put the picture after
        // its line cut the fence in half as well.
        var fence: Fence?

        for line in markdown.components(separatedBy: .newlines) {
            if let open = fence {
                textLines.append(line)
                if isFenceClosing(line, fence: open) { fence = nil }
                continue
            }
            if let open = fenceOpening(line) {
                fence = open
                textLines.append(line)
                continue
            }
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            if let match = imagePattern.firstMatch(in: line, range: range),
               let captionRange = Range(match.range(at: 1), in: line),
               let urlRange = Range(match.range(at: 2), in: line),
               let url = URL(string: String(line[urlRange])) {
                flushText()
                result.append(.image(caption: String(line[captionRange]), url: url))
            } else if let match = linkPattern.firstMatch(in: line, range: range),
                      let labelRange = Range(match.range(at: 1), in: line),
                      let urlRange = Range(match.range(at: 2), in: line),
                      let url = URL(string: String(line[urlRange])),
                      isAudioURL(url) || line[labelRange].contains("▶") {
                flushText()
                result.append(.audio(
                    label: String(line[labelRange])
                        .replacingOccurrences(of: "▶︎", with: "")
                        .trimmingCharacters(in: .whitespaces),
                    url: url
                ))
            } else {
                // A picture or a recording inside a sentence, which is how a
                // note carries one: the annotation marks a run of words, so
                // its Markdown is `![those words](media/<id>)` with prose
                // either side of it. Whole-line patterns step straight over
                // that, and the picture was parsed into the paragraph and
                // never drawn — on the Mac only, since the phone already
                // shows it.
                //
                // The words stay in the sentence they were written in and the
                // picture follows the line, which is what the phone does.
                let (prose, media) = splittingInlineMedia(from: line)
                textLines.append(prose)
                if !media.isEmpty {
                    flushText()
                    result.append(contentsOf: media)
                }
            }
        }
        flushText()
        return result
    }

    private static let inlineMediaPattern = try! NSRegularExpression(
        pattern: #"(!?)\[([^\]]*)\]\(([^)\s]+)\)"#
    )

    /// A line with its inline pictures and recordings taken out: what is left
    /// to read, and what to draw after it.
    ///
    /// Only a picture or a recording is taken: an ordinary link is part of the
    /// sentence and stays one. What the annotation marked is left where it was
    /// written, so the sentence still reads, and the picture carries no caption
    /// because those same words are the line above it.
    private static func splittingInlineMedia(
        from line: String
    ) -> (prose: String, media: [DevotionalMarkdownBlock]) {
        guard line.contains("](") else { return (line, []) }
        // A code span is the author's literal text too, in the small.
        let code = codeSpans(in: line)
        let found: [(range: NSRange, label: String, block: DevotionalMarkdownBlock)] =
            inlineMediaPattern.matches(
                in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)
            ).compactMap { match in
                guard !code.contains(where: { NSIntersectionRange($0, match.range).length > 0 })
                else { return nil }
                guard let labelRange = Range(match.range(at: 2), in: line),
                      let urlRange = Range(match.range(at: 3), in: line),
                      let url = URL(string: String(line[urlRange])) else { return nil }
                let label = String(line[labelRange])
                if match.range(at: 1).length == 1 {
                    return (match.range, label, .image(caption: "", url: url))
                }
                guard isAudioURL(url) || label.contains("\u{25B6}") else { return nil }
                return (match.range, label, .audio(
                    label: label
                        .replacingOccurrences(of: "\u{25B6}\u{FE0E}", with: "")
                        .trimmingCharacters(in: .whitespaces),
                    url: url
                ))
            }
        guard !found.isEmpty else { return (line, []) }

        // Replaced right to left, so that one replacement cannot move the
        // next; drawn left to right, which is the order they were written in.
        let prose = NSMutableString(string: line)
        for item in found.reversed() {
            prose.replaceCharacters(in: item.range, with: item.label)
        }
        return (prose as String, found.map(\.block))
    }

    /// The parts of a line inside backticks, which are quoted rather than
    /// written: a run of N backticks opens a span that the next run of
    /// exactly N closes, as Markdown has it.
    private static func codeSpans(in line: String) -> [NSRange] {
        guard line.contains("`") else { return [] }
        let characters = Array(line.utf16)
        let tick = UInt16(UInt8(ascii: "`"))
        var spans: [NSRange] = []
        var index = 0
        while index < characters.count {
            guard characters[index] == tick else {
                index += 1
                continue
            }
            var length = 0
            while index + length < characters.count, characters[index + length] == tick {
                length += 1
            }
            let openStart = index
            var search = index + length
            var closed = false
            while search < characters.count {
                guard characters[search] == tick else {
                    search += 1
                    continue
                }
                var run = 0
                while search + run < characters.count, characters[search + run] == tick {
                    run += 1
                }
                if run == length {
                    spans.append(NSRange(location: openStart, length: search + run - openStart))
                    index = search + run
                    closed = true
                    break
                }
                search += run
            }
            // An unmatched run opens nothing; the rest of the line is prose.
            if !closed { index = openStart + length }
        }
        return spans
    }

    /// An opening fence: how it was drawn, and what it says the code is.
    private struct Fence {
        let marker: Character
        let length: Int
        let language: String?
    }

    private static func fenceOpening(_ line: String) -> Fence? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let marker = trimmed.first, marker == "`" || marker == "~" else { return nil }
        let length = trimmed.prefix { $0 == marker }.count
        guard length >= 3 else { return nil }
        let info = trimmed.dropFirst(length).trimmingCharacters(in: .whitespaces)
        // A backtick fence's info string cannot itself contain a backtick.
        if marker == "`", info.contains("`") { return nil }
        return Fence(
            marker: marker,
            length: length,
            language: info.isEmpty ? nil : info
        )
    }

    /// A closing fence is the same character, at least as long, and says nothing.
    private static func isFenceClosing(_ line: String, fence: Fence) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.allSatisfy({ $0 == fence.marker }) else { return false }
        return trimmed.count >= fence.length
    }

    private static func isAudioURL(_ url: URL) -> Bool {
        if url.scheme == nil, url.path.hasPrefix("media/") { return true }
        return ["mp3", "m4a", "wav", "aac", "aiff", "caf"]
            .contains(url.pathExtension.lowercased())
    }
}

/// Whether a document's opening heading merely restates the title shown above it.
///
/// Writing that is authored as a Markdown file usually carries its own title as
/// the first heading. A reader that also displays the title from metadata then
/// shows it twice, one line apart.
public enum DevotionalHeadingMatch {
    public static func restatesTitle(_ heading: String, title: String) -> Bool {
        let left = normalized(heading)
        let right = normalized(title)
        return !left.isEmpty && left == right
    }

    /// Compares what a reader would see rather than the characters: case, edge
    /// punctuation and runs of whitespace all fail to make two titles different.
    private static func normalized(_ value: String) -> String {
        let collapsed = value
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed
            .trimmingCharacters(in: CharacterSet(charactersIn: ".:;,!?-–— "))
            .lowercased()
    }
}

/// The reader's place and tabs, moved to core (`LampReaderTabs.swift`),
/// under the names this app's code calls them.
public typealias ReaderLocation = LampReaderLocation
public typealias ReaderTabSidebar = LampReaderTabSidebar
public typealias ReaderTab = LampReaderTab
public typealias ReaderTabCollection = LampReaderTabCollection
public typealias ReaderTabSessionStore = LampReaderTabSessionStore

public extension LampReaderTabSessionStore {
    /// Where this app's windows keep their tabs: a store of their own, apart
    /// from the app's settings. Written to those, every tab chosen woke each
    /// view in the window that reads a setting — about a tenth of a switch on
    /// the owner's Mac (2026-11-12). Tabs kept in the settings before are
    /// copied across the first time, so none are lost.
    static let store: UserDefaults = {
        let suiteName = (Bundle.main.bundleIdentifier ?? "Lamp") + ".reader-tabs"
        guard let suite = UserDefaults(suiteName: suiteName) else { return .standard }
        adoptEarlierSessions(from: .standard, into: suite)
        return suite
    }()
}

public typealias ReaderNavigationHistory = LampNavigationStack<ReaderLocation>


public typealias ExternalBibleApplication = LampExternalBibleApplication

public extension LampExternalBibleApplication {
    /// The Bible apps this Mac can actually open.
    ///
    /// Offering one nothing can open gives the reader a link and then an
    /// error naming a URL at them. YouVersion is the case that prompted this:
    /// its Mac listing is the iPhone app running under "Designed for iPad",
    /// and those do not register their URL schemes with macOS, so
    /// `youversion://` has no handler however the app is installed. The same
    /// would greet anyone offered Accordance or Olive Tree without owning
    /// them.
    ///
    /// Asked of the system rather than written down here, so an app installed
    /// later appears, and YouVersion returns of its own accord if it ever
    /// ships a Mac app that registers the scheme.
    ///
    /// Logos stays whatever is installed: its links are ordinary web
    /// addresses, which a browser answers for.
    static var openableOnThisMac: [LampExternalBibleApplication] {
        allCases.filter(\.canOpenOnThisMac)
    }

    /// Whether this Mac can open this app right now.
    var canOpenOnThisMac: Bool {
        guard let url = URL(string: urlRoot) else { return false }
        if url.scheme?.hasPrefix("http") == true { return true }
        return NSWorkspace.shared.urlForApplication(toOpen: url) != nil
    }

    /// Whether installing it would help.
    ///
    /// For every app here but one, "no handler" means "not installed", and
    /// saying so is worth doing: it tells the reader which apps Lamp works
    /// with. YouVersion is the exception — its Mac listing is the iPhone app
    /// under "Designed for iPad", which registers no URL scheme — so there is
    /// nothing to install that would make it work, and offering it greyed
    /// would be holding out a hope that cannot be met.
    ///
    /// Read through `canOpenOnThisMac` first, so a YouVersion that one day
    /// ships a real Mac app comes back without anyone editing this.
    var couldBeInstalledOnThisMac: Bool { self != .youVersion }

    /// The apps worth naming in settings: those that work, and those that
    /// would if they were installed.
    static var offeredOnThisMac: [LampExternalBibleApplication] {
        allCases.filter { $0.canOpenOnThisMac || $0.couldBeInstalledOnThisMac }
    }
}

/// Text selected in the reader, traced to the verses it came from.
public struct ReaderSelectedPassage: Equatable, Sendable {
    /// The words selected, without verse numbers or note numerals.
    public let text: String
    public let firstReference: Int
    public let lastReference: Int
    /// The companion translation it was selected in, or nil for the one
    /// being read.
    public let translationID: String?

    public init(text: String, firstReference: Int, lastReference: Int, translationID: String?) {
        self.text = text
        self.firstReference = firstReference
        self.lastReference = lastReference
        self.translationID = translationID
    }

    public var reference: String {
        LampBibleReferenceFormatter.describeRange(from: firstReference, to: lastReference)
    }
}

/// What the reader marks in the text it draws, so a selection can be traced
/// back to scripture: which verse each character belongs to, and which
/// characters are the reader's own marks rather than the translation's words.
public enum ReaderTextMarks {
    /// The verse a character belongs to, as an `NSNumber` reference.
    public static let verse = NSAttributedString.Key("LampReaderVerse")
    /// The companion translation a character is from, as a string. Absent
    /// from the translation being read.
    public static let translation = NSAttributedString.Key("LampReaderTranslation")
    /// A verse number or a translator's note numeral: drawn among the words,
    /// and not one of them.
    public static let apparatus = NSAttributedString.Key("LampReaderApparatus")
    /// The note one of several numerals at one place opens, as a URL, on
    /// each of its characters. The group shares one `.link`, its first
    /// note's: CoreText lays out a run of one link value apart from its
    /// neighbours' bidi, and numerals with links of their own in a
    /// left-to-right line came apart from their Hebrew word (record 0098's
    /// second edge). Read through `link(in:)`.
    public static let noteLink = NSAttributedString.Key("LampReaderNoteLink")
    /// A verse's joining space drawn as a line break (`ReaderVerseLayout`):
    /// one of the verse's own Characters. Its value is the separator stored
    /// there, as a `String`, which `passage(in:range:)` reads back.
    public static let lineBreak = NSAttributedString.Key("LampReaderLineBreak")
    /// The paragraph style of the verse line a character is set in, as an
    /// `NSParagraphStyle` (`ReaderVerseLayout.settleParagraphs(in:)`).
    public static let lineStyle = NSAttributedString.Key("LampReaderLineStyle")

    /// The one resolver of what a character of the reader's text opens: its
    /// own note's link where it is one of several numerals at one place,
    /// otherwise its `.link`. A click (`link(clicked:at:in:)`), a hover and
    /// the hit tester (`ReaderTextLinkHitTester`) all ask it.
    public static func link(in attributes: [NSAttributedString.Key: Any]) -> URL? {
        if let own = url(from: attributes[noteLink]) { return own }
        return url(from: attributes[.link])
    }

    /// The link a click on `charIndex` opens: AppKit hands the group's
    /// shared link, and the character says which of its notes was clicked.
    /// Activation with no character of its own (the keyboard, VoiceOver)
    /// hands the group's link and opens its first note.
    public static func link(clicked link: Any, at charIndex: Int, in text: NSAttributedString?) -> URL? {
        if let text, charIndex >= 0, charIndex < text.length,
           let own = url(from: text.attribute(noteLink, at: charIndex, effectiveRange: nil)) {
            return own
        }
        return url(from: link)
    }

    private static func url(from value: Any?) -> URL? {
        if let url = value as? URL { return url }
        if let string = value as? String { return URL(string: string) }
        return nil
    }

    /// The scripture in `range`, or nil when it holds none: a selection of
    /// only a verse number, or of a companion's name.
    ///
    /// Space drawn between verses carries no verse, and is kept; anything
    /// else that carries none is not scripture, and is left out. A verse's
    /// line break is read as the separator it was stored as, so the
    /// quotation is the stored words.
    public static func passage(in text: NSAttributedString, range: NSRange) -> ReaderSelectedPassage? {
        let range = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
        guard range.length > 0 else { return nil }
        let string = text.string as NSString
        var words = ""
        var first: Int?
        var last: Int?
        var translationID: String?
        text.enumerateAttributes(in: range) { attributes, run, _ in
            guard attributes[apparatus] == nil else { return }
            // A verse's line break is its joining space, as stored.
            let piece = (attributes[lineBreak] as? String).map { String(repeating: $0, count: run.length) }
                ?? string.substring(with: run)
            guard let reference = (attributes[verse] as? NSNumber)?.intValue else {
                if piece.allSatisfy(\.isWhitespace) { words += piece }
                return
            }
            words += piece
            first = min(first ?? reference, reference)
            last = max(last ?? reference, reference)
            if translationID == nil { translationID = attributes[translation] as? String }
        }
        // A verse number left out leaves the space either side of it.
        let collapsed = words
            .replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first, let last, !collapsed.isEmpty else { return nil }
        return ReaderSelectedPassage(
            text: collapsed, firstReference: first, lastReference: last, translationID: translationID
        )
    }
}

/// What a dictionary sense shows of its two definitions.
///
/// Many lexicon modules carry a `shortDefinition` that is only the long
/// definition's opening, cut off with an ellipsis, as a preview for lists.
/// Shown over the full definition it printed the same words twice, once
/// trailing off and once in full.
public enum LampDictionarySenseText {
    /// Whether `short` says something `definition` doesn't already open with.
    public static func showsShortDefinition(_ short: String?, beside definition: String?) -> Bool {
        guard let short = short.map(normalized), !short.isEmpty else { return false }
        guard let definition = definition.map(normalized), !definition.isEmpty else { return true }
        if short == definition { return false }
        let opening = trimmingEllipsis(short)
        guard !opening.isEmpty else { return false }
        return !definition.hasPrefix(opening)
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func trimmingEllipsis(_ text: String) -> String {
        var result = Substring(text)
        while let last = result.last, last == "…" || last == "." || last == " " {
            result = result.dropLast()
        }
        return String(result)
    }
}

/// A dictionary field's bold, italic and original-language stretches, set on
/// the text drawn for it.
public enum LampDictionaryStyling {
    /// Sets bold and italic on `value`, adding to emphasis already there, and
    /// returns the Greek and Hebrew stretches for the caller to colour.
    /// `prefix` is how many scalars the drawn text puts before the field's
    /// own, as "Derivation: " does; a style that would run past the text is
    /// left off rather than cut.
    @discardableResult
    public static func apply(
        _ styles: [LampDictionaryStyle],
        after prefix: Int = 0,
        to value: inout AttributedString
    ) -> [Range<AttributedString.Index>] {
        var originalLanguage: [Range<AttributedString.Index>] = []
        let length = value.unicodeScalars.count
        for style in styles {
            let start = style.start + prefix
            let end = style.end + prefix
            guard start >= 0, end > start, end <= length else { continue }
            let scalars = value.unicodeScalars
            let range = scalars.index(scalars.startIndex, offsetBy: start)
                ..< scalars.index(scalars.startIndex, offsetBy: end)
            switch style.kind {
            case .bold: add(.stronglyEmphasized, to: range, in: &value)
            case .italic: add(.emphasized, to: range, in: &value)
            case .greek, .hebrew: originalLanguage.append(range)
            }
        }
        return originalLanguage
    }

    /// Holds a paragraph left to right when its first letter is Hebrew or
    /// Arabic. A paragraph takes its direction from its first letter, so a
    /// sense that opens on its Hebrew headword was laid out right to left and
    /// its English came out in the wrong order. A left-to-right mark goes in
    /// front, after any styles and links were placed, so their counts stand.
    public static func holdLeftToRight(_ value: inout AttributedString) {
        guard let first = value.unicodeScalars.first(where: { $0.properties.isAlphabetic }),
              isRightToLeft(first) else { return }
        value.insert(AttributedString("\u{200E}"), at: value.startIndex)
    }

    static func isRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: true
        default: false
        }
    }

    private static func add(
        _ intent: InlinePresentationIntent,
        to range: Range<AttributedString.Index>,
        in value: inout AttributedString
    ) {
        let runs = value[range].runs.map { ($0.range, $0.inlinePresentationIntent ?? []) }
        for (run, existing) in runs {
            value[run].inlinePresentationIntent = existing.union(intent)
        }
    }
}

/// The reader's setting for cross-references' markers, the phone's key and
/// default: shown until turned off. Footnotes' markers always show.
public enum ReaderCrossReferenceMarkers {
    public static let key = "reader.showsCrossReferenceMarkers"
    public static let defaultValue = true
}

/// The apparatus the reader holds for the passage it draws, and the
/// translation it was read in. Drawn only over text in that translation: on
/// a switch the reader's selected translation changes before its chapter
/// does, and a read finishing between the two would put the new
/// translation's markers on the old text (found by Codex).
///
/// Held, too, with the revision of the translation's file it was read from
/// (`CommentaryModuleRevision`, nil for one with no file of its own): a
/// translation replaced under the same id is another edition, its markers
/// in other places and its cross-references naming other passages, and
/// the chapter on screen is redrawn from it while its key is unchanged
/// (found by Codex).
///
/// And held with the text of each verse it was read beside, in the same
/// read: drawn only over a verse whose drawn text is that text. A chapter
/// on screen can be an older edition's than the apparatus — a plan
/// reading's copy, or a reload not yet in — and its markers would stand by
/// the wrong words, or past the text (found by Codex).
public struct ReaderHeldApparatus: Equatable, Sendable {
    public var translationID: String?
    public var revision: CommentaryModuleRevision?
    public var verses: [Int: LampVerseApparatus]
    /// Each held verse's text, as read with its apparatus.
    public var texts: [Int: String]

    public init(
        translationID: String? = nil, revision: CommentaryModuleRevision? = nil,
        verses: [Int: LampVerseApparatus] = [:], texts: [Int: String] = [:]
    ) {
        self.translationID = translationID
        self.revision = revision
        self.verses = verses
        self.texts = texts
    }

    /// `verse`'s apparatus where the verse drawn is in `translationID` at
    /// `revision`, the edition it was read from, and reads `text`, the text
    /// it was read beside; nil otherwise.
    public func apparatus(
        for verse: LampVerse, in translationID: String?, revision: CommentaryModuleRevision?
    ) -> LampVerseApparatus? {
        guard let translationID, translationID == self.translationID, revision == self.revision,
              texts[verse.id] == verse.text else { return nil }
        return verses[verse.id]
    }

    /// What a read is for: the chapters drawn, in the translation they are
    /// drawn in, at its revision. Not the selected translation, which on a
    /// switch changes before the chapter does (found by Codex).
    public static func key(for chapters: [LampChapter], revision: CommentaryModuleRevision?) -> String {
        let edition = revision.map { "\($0.size).\($0.modified.timeIntervalSinceReferenceDate).\($0.fileNumber)" } ?? "-"
        return chapters.map { "\($0.translationID):\($0.book.id).\($0.number)" }.joined(separator: ",") + "@" + edition
    }
}

/// What a translation prints beside the verses on screen: each verse's
/// footnotes, where their markers stand, and its cross-references, read a
/// chapter at a time (`LampLibrary.chapterApparatus`).
///
/// One read a chapter, not one a verse: a chapter of Genesis asked the
/// library once per footnoted verse, and a verse with only
/// cross-references, which advertises no footnotes, was never asked at all.
/// Core gives a note no mark names a mark at the verse's end; that mark is
/// kept as given.
public enum ReaderApparatusLoader {
    /// A chapter by book and number.
    public struct Chapter: Hashable, Sendable {
        public let book: Int
        public let number: Int

        public init(book: Int, number: Int) {
            self.book = book
            self.number = number
        }
    }

    /// The apparatus of every verse in `chapters` that has any, by verse
    /// reference, each chapter read once by `read` however often it is
    /// named. A chapter that fails to read has none, as a verse that failed
    /// to read had none before; cancellation is thrown.
    public static func apparatus(
        in chapters: [Chapter],
        read: (Chapter) async throws -> [LampVerseApparatus]
    ) async throws -> [Int: LampVerseApparatus] {
        var seen: Set<Chapter> = []
        var result: [Int: LampVerseApparatus] = [:]
        for chapter in chapters where seen.insert(chapter).inserted {
            try Task.checkCancellation()
            let read = try? await read(chapter)
            try Task.checkCancellation()
            for verse in read ?? [] where !verse.isEmpty {
                result[verse.reference] = verse
            }
        }
        return result
    }

    /// What the passage `chapters` prints beside it, read in the translation
    /// its chapters are drawn in (they share one), for the reader to hold.
    public static func apparatus(
        of chapters: [LampChapter], revision: CommentaryModuleRevision?, library: LampLibrary
    ) async throws -> ReaderHeldApparatus {
        guard let translationID = chapters.first?.translationID else { return ReaderHeldApparatus() }
        let places = chapters.filter { $0.translationID == translationID }.map { Chapter(book: $0.book.id, number: $0.number) }
        let verses = try await apparatus(in: places, translationID: translationID, library: library)
        // The text each was read beside, read now from the same file.
        var texts: [Int: String] = [:]
        for place in Set(places) {
            try Task.checkCancellation()
            guard let chapter = try? await library.chapter(
                moduleID: translationID, bookNumber: place.book, chapterNumber: place.number
            ) else { continue }
            for verse in chapter.verses where verses[verse.id] != nil { texts[verse.id] = verse.text }
        }
        return ReaderHeldApparatus(translationID: translationID, revision: revision, verses: verses, texts: texts)
    }

    /// The same, from `library`, in `translationID`.
    public static func apparatus(
        in chapters: [Chapter], translationID: String, library: LampLibrary
    ) async throws -> [Int: LampVerseApparatus] {
        try await apparatus(in: chapters) { chapter in
            try await library.chapterApparatus(
                moduleID: translationID, bookNumber: chapter.book, chapterNumber: chapter.number
            )
        }
    }
}

/// The verse's layout and its markers, moved to core
/// (`LampReaderVerseLayout.swift`), under the names this app's code calls
/// them. What draws them into AppKit text stays here, below.
public typealias ReaderTextRange = LampReaderTextRange
public typealias ReaderPoetryLayout = LampReaderPoetryLayout
public typealias ReaderNoteLink = LampReaderNoteLink
public typealias ReaderOpenedNote = LampReaderOpenedNote
public typealias ReaderVerseLayout = LampReaderVerseLayout

/// The markers' labels as AppKit draws them.
public extension LampReaderFootnoteMarks {
    /// A note's numeral as drawn: `attributes` throughout and, where another
    /// numeral follows at its place, `separator` after it, `gap` wide.
    ///
    /// The space takes the numeral's attributes, its link and the
    /// reader's apparatus mark among them, so it is the numeral's: a click
    /// on it opens that note, and the reader's offsets, highlights and
    /// selections pass over it as they pass over the numeral. Only its font
    /// is changed, to the numeral's face at the size that makes it `gap`
    /// wide. After the whole numeral, so 10 11 reads as two numbers and
    /// never as 1 0 11.
    static func label(
        _ numeral: String, attributes: [NSAttributedString.Key: Any], gap: CGFloat?
    ) -> NSAttributedString {
        let label = NSMutableAttributedString(string: numeral, attributes: attributes)
        guard let gap, gap > 0, label.length > 0 else { return label }
        var spaced = attributes
        let font = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        spaced[.font] = separatorFont(like: font, advance: gap)
        label.append(NSAttributedString(string: separator, attributes: spaced))
        return label
    }

    /// `font`'s face at the size whose `separator` is `advance` wide,
    /// measured: the system face's advance does not grow in step with its
    /// size (its optical sizes), so the size is corrected by measuring
    /// until the space is within a hundredth of a point.
    internal static func separatorFont(like font: NSFont, advance: CGFloat) -> NSFont {
        func width(_ font: NSFont) -> CGFloat {
            NSAttributedString(string: separator, attributes: [.font: font]).size().width
        }
        var sized = font
        var measured = width(font)
        for _ in 0..<6 {
            guard measured > 0, abs(measured - advance) > 0.01,
                  let next = NSFont(descriptor: font.fontDescriptor, size: sized.pointSize * advance / measured)
            else { break }
            sized = next
            measured = width(next)
        }
        return sized
    }

    /// Puts each insertion's label into `text`, furthest first. A label
    /// with another at its place after it is told so (`followed`), for the
    /// reader to set the two apart (`label(_:attributes:gap:)`), so 1 2 3 4
    /// at one place never read as 1234. `insertions` furthest first, as
    /// `ReaderVerseLayout.insertions(base:)` gives them.
    static func insert(
        _ insertions: [Insertion],
        into text: NSMutableAttributedString,
        label: (_ insertion: Insertion, _ followed: Bool) -> NSAttributedString
    ) {
        var previous: Insertion?
        for insertion in insertions where insertion.location <= text.length {
            let followed = previous?.location == insertion.location
            text.insert(label(insertion, followed), at: insertion.location)
            previous = insertion
        }
    }
}

/// The verse's layout as AppKit draws it: its indents in points, its
/// paragraph styles, and the text it is drawn into.
public extension LampReaderVerseLayout {
    /// One indent's step, in points.
    static let indentStep: CGFloat = 22
    /// The space a stanza starting inside a verse leaves above its line.
    static let stanzaGap: CGFloat = 16

    /// A line's paragraph style: `base`'s, set in `indent` steps, a wrapped
    /// line a step further (none for a flush line), never past
    /// `deepestIndent`; a stanza's line with room above it.
    static func paragraphStyle(indent: Int, stanzaBreak: Bool, base: NSParagraphStyle) -> NSParagraphStyle {
        let style = (base.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        let drawn = drawnIndent(indent)
        style.firstLineHeadIndent = indentStep * CGFloat(drawn)
        style.headIndent = drawn > 0 ? indentStep * CGFloat(min(drawn + 1, deepestIndent)) : 0
        if stanzaBreak { style.paragraphSpacingBefore = stanzaGap }
        return style
    }

    /// Draws the layout into `body`, the verse's text as styled, UTF-16 unit
    /// for unit, before any marker goes in: a guessed quotation's break of
    /// the reader's own put in (`Line.insertsBreak`); each joining space as `"\n"`,
    /// marked `ReaderTextMarks.lineBreak` and with no highlight ground, so
    /// a highlight across it does not paint out to the line's end; each
    /// line its paragraph style, marked `ReaderTextMarks.lineStyle` for
    /// `settleParagraphs(in:)`. The first line takes one only where the
    /// verse begins a line, and its stanza break is left to the row.
    func draw(into body: NSMutableAttributedString, base: NSParagraphStyle) {
        guard setsLines, body.length > 0 else { return }
        var starts: [(start: Int, style: NSParagraphStyle)] = []
        if beginsLine {
            starts.append((0, Self.paragraphStyle(indent: indent, stanzaBreak: false, base: base)))
        }
        // The breaks the reader puts in, from the back, after a copy of the
        // attributes of the character before, less any highlight ground.
        for line in lines.reversed() where line.insertsBreak && line.start > 0 && line.start <= body.length {
            var attributes = body.attributes(at: line.start - 1, effectiveRange: nil)
            attributes[.backgroundColor] = nil
            attributes[.link] = nil
            attributes[ReaderTextMarks.apparatus] = true
            body.insert(NSAttributedString(string: "\n", attributes: attributes), at: line.start)
        }
        for line in lines where line.start <= body.length {
            let start = line.insertsBreak ? drawnLocation(of: line.start) + 1 : drawnLocation(of: line.start)
            if line.replacesJoiningSpace, line.start > 0 {
                let unit = NSRange(location: start - 1, length: 1)
                let separator = (body.string as NSString).substring(with: unit)
                body.replaceCharacters(in: unit, with: "\n")
                // The separator stored, a space, a no-break space or a tab,
                // which a quotation restores (found by Codex).
                body.addAttribute(ReaderTextMarks.lineBreak, value: separator, range: unit)
                body.removeAttribute(.backgroundColor, range: unit)
            }
            starts.append((start, Self.paragraphStyle(indent: line.indent, stanzaBreak: line.stanzaBreak, base: base)))
        }
        for (index, entry) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1].start : body.length
            guard end > entry.start else { continue }
            let range = NSRange(location: entry.start, length: end - entry.start)
            body.addAttribute(.paragraphStyle, value: entry.style, range: range)
            body.addAttribute(ReaderTextMarks.lineStyle, value: entry.style, range: range)
        }
    }

    /// Gives every paragraph of `text` that holds a line's style
    /// (`ReaderTextMarks.lineStyle`) the first such style in it, from its
    /// first character: the verse's number, a companion's name and the
    /// notes' markers put in after `draw(into:base:)` are set as the line
    /// they stand in, and a paragraph that carries a verse's flush line on
    /// into prose is set as that line. The text system gives a paragraph
    /// its first character's style, so without this the number's plain
    /// style would set the whole line flush. A paragraph with none is left
    /// as it is, so prose is drawn as it always was.
    static func settleParagraphs(in text: NSMutableAttributedString) {
        let whole = NSRange(location: 0, length: text.length)
        guard whole.length > 0 else { return }
        var holdsLines = false
        text.enumerateAttribute(ReaderTextMarks.lineStyle, in: whole) { value, _, stop in
            if value != nil { holdsLines = true; stop.pointee = true }
        }
        guard holdsLines else { return }
        let string = text.string as NSString
        var location = 0
        while location < string.length {
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            var style: NSParagraphStyle?
            text.enumerateAttribute(ReaderTextMarks.lineStyle, in: paragraph) { value, _, stop in
                if let found = value as? NSParagraphStyle { style = found; stop.pointee = true }
            }
            if let style {
                text.addAttribute(.paragraphStyle, value: style, range: paragraph)
            }
            location = max(NSMaxRange(paragraph), location + 1)
        }
    }
}
