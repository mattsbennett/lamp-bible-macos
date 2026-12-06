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

public struct ReaderTextRange: Codable, Equatable, Sendable {
    public let startOffset: Int
    public let endOffset: Int

    public init(startOffset: Int, endOffset: Int) {
        self.startOffset = startOffset
        self.endOffset = endOffset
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

/// One row of the side-by-side reader: a verse, in the translation being read
/// and in each companion beside it, where each has it.
public struct ReaderParallelRow: Identifiable, Equatable, Sendable {
    public let number: Int
    /// The verse every column speaks to: what the row scrolls to, and what
    /// selecting it or opening its notes acts on.
    public let reference: Int
    public let main: LampVerse?
    /// One for each companion, in the order of their columns.
    public let companions: [LampVerse?]

    public var id: Int { reference }
    /// The first companion's verse.
    public var companion: LampVerse? { companions.first ?? nil }
}

/// One companion's verses for a chapter, and how its numbering and the
/// reading's convert into each other: nil where the other has no such verse.
public struct ReaderParallelCompanion {
    public let verses: [LampVerse]
    public let fromMain: (Int) -> Int?
    public let toMain: (Int) -> Int?

    public init(verses: [LampVerse], fromMain: @escaping (Int) -> Int?, toMain: @escaping (Int) -> Int?) {
        self.verses = verses
        self.fromMain = fromMain
        self.toMain = toMain
    }
}

public enum ReaderParallelRows {
    /// Pairs two translations' verses of a chapter by number, in reading
    /// order: for two translations that number their verses alike.
    public static func rows(main: [LampVerse], companion: [LampVerse]) -> [ReaderParallelRow] {
        rows(main: main, companion: companion, mainToCompanion: { $0 }, companionToMain: { $0 })
    }

    /// Pairs a chapter of the translation being read with one companion.
    public static func rows(
        main: [LampVerse],
        companion: [LampVerse],
        mainToCompanion: @escaping (Int) -> Int?,
        companionToMain: @escaping (Int) -> Int?
    ) -> [ReaderParallelRow] {
        rows(main: main, companions: [
            ReaderParallelCompanion(verses: companion, fromMain: mainToCompanion, toMain: companionToMain),
        ])
    }

    /// Pairs a chapter of the translation being read with each companion's
    /// verses that are the same verses, however each translation numbers them:
    /// a psalm whose title one of them counts as verse 1, a doxology one of
    /// them places in another chapter.
    ///
    /// Each verse of the chapter is a row, in its order, beside the verse each
    /// companion's numbering converts it to. A companion verse that converts
    /// into this chapter to a verse it leaves out gets a row of its own, the
    /// reading's side empty, shared with any other companion that has that
    /// verse: closing the gap would pull every row after it out of line, and
    /// the gap is itself a difference between them. Companion verses that
    /// convert to another chapter of the reading belong to that chapter's rows.
    public static func rows(main: [LampVerse], companions: [ReaderParallelCompanion]) -> [ReaderParallelRow] {
        guard let chapter = main.first.map({ $0.id / 1_000 })
            ?? companions.lazy.compactMap({ $0.verses.first }).first.map({ $0.id / 1_000 })
        else { return [] }
        let mainByID = Dictionary(main.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var columns: [Int: [LampVerse?]] = [:]
        for verse in main {
            columns[verse.id] = Array(repeating: nil, count: companions.count)
        }
        for (index, companion) in companions.enumerated() {
            let byID = Dictionary(companion.verses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var paired = Set<Int>()
            for verse in main {
                guard let partner = companion.fromMain(verse.id).flatMap({ byID[$0] }) else { continue }
                columns[verse.id]?[index] = partner
                paired.insert(partner.id)
            }
            for verse in companion.verses where !paired.contains(verse.id) {
                guard let reference = companion.toMain(verse.id),
                      reference / 1_000 == chapter,
                      mainByID[reference] == nil else { continue }
                columns[reference, default: Array(repeating: nil, count: companions.count)][index] = verse
            }
        }
        // Verses in reading order; a row standing for a verse the reading
        // leaves out takes the place its number gives it.
        return columns.keys.sorted().map { reference in
            ReaderParallelRow(
                number: reference % 1_000,
                reference: reference,
                main: mainByID[reference],
                companions: columns[reference] ?? []
            )
        }
    }

    /// One translation's highlights, by verse.
    ///
    /// Filtered rather than trusted: a highlight's offsets count the
    /// characters of the translation it was made in, and drawn on another's
    /// text they colour the wrong words without any error to show it.
    ///
    /// Matched by translation and not by exact ID. A highlight carries the ID
    /// its translation had first — "BSBs" — because that identity is synced
    /// and must read the same on every device, while the translation in hand
    /// may be the renamed "BSB". Compared exactly, every highlight in a
    /// renamed translation would quietly stop being drawn.
    public static func highlights(
        _ highlights: [LampVerseHighlight],
        of translationID: String
    ) -> [Int: [LampVerseHighlight]] {
        Dictionary(
            grouping: highlights.filter {
                LampTranslationID.sameTranslation($0.translationID, translationID)
            },
            by: \.reference
        )
    }
}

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

public struct ReaderCitationVerse: Equatable, Sendable {
    public let number: Int
    public let text: String
    public let displayPrefix: String

    public init(number: Int, text: String, displayPrefix: String? = nil) {
        self.number = number
        self.text = text
        self.displayPrefix = displayPrefix ?? String(number)
    }
}

public enum ReaderCitationFormatter {
    /// Formats reader text for pasting into notes and documents. If the system can
    /// provide a selection, its position is mapped back to verse text so display-only
    /// verse numbers and note markers never reach the citation.
    public static func citation(
        bookName: String,
        chapterNumber: Int,
        verses: [ReaderCitationVerse],
        translationName: String,
        selectedDisplayText: String? = nil
    ) -> String? {
        guard !verses.isEmpty else { return nil }
        let excerpts = selectedDisplayText
            .flatMap { selectedExcerpts(from: $0, in: verses) }
            ?? verses.compactMap { verse in
                let text = normalizedWhitespace(verse.text)
                return text.isEmpty ? nil : (verse.number, text)
            }
        guard let first = excerpts.first, let last = excerpts.last else { return nil }

        let verseDescription = first.0 == last.0
            ? String(first.0)
            : "\(first.0)-\(last.0)"
        let reference = "\(normalizedWhitespace(bookName)) \(chapterNumber):\(verseDescription)"
        let translation = citationTranslationName(translationName)
        let citationLabel = translation.isEmpty ? reference : "\(reference) \(translation)"
        let passage = excerpts.map(\.1).joined(separator: " ")
        return "(\(citationLabel))\n\"\(passage)\""
    }

    /// Strong's-enabled translation variants conventionally add a lowercase `s`
    /// to an otherwise uppercase abbreviation (`ESVs`, `KJVs`). Citations name the
    /// underlying translation instead of exposing that implementation suffix.
    public static func citationTranslationName(_ name: String) -> String {
        let name = normalizedWhitespace(name)
        guard name.last == "s" else { return name }
        let base = name.dropLast()
        guard !base.isEmpty,
              base.allSatisfy({ $0.isUppercase || $0.isNumber }) else { return name }
        return String(base)
    }

    private struct MappedCharacter {
        let character: Character
        let verseIndex: Int?
    }

    private static func selectedExcerpts(
        from selectedText: String,
        in verses: [ReaderCitationVerse]
    ) -> [(Int, String)]? {
        let selection = Array(normalizedWhitespace(selectedText))
        guard !selection.isEmpty else { return nil }

        var displayed: [MappedCharacter] = []
        for (index, verse) in verses.enumerated() {
            if !displayed.isEmpty {
                displayed.append(MappedCharacter(character: " ", verseIndex: nil))
            }
            displayed += verse.displayPrefix.map {
                MappedCharacter(character: $0, verseIndex: nil)
            }
            displayed.append(MappedCharacter(character: " ", verseIndex: nil))
            displayed += verse.text.map {
                MappedCharacter(character: $0, verseIndex: index)
            }
        }
        displayed = normalizedCharacters(displayed)

        guard selection.count <= displayed.count else { return nil }
        let finalStart = displayed.count - selection.count
        for start in 0...finalStart {
            let range = start..<(start + selection.count)
            guard zip(displayed[range], selection).allSatisfy({ $0.character == $1 }) else {
                continue
            }

            var excerpts: [(verseIndex: Int, text: String)] = []
            for character in displayed[range] {
                guard let verseIndex = character.verseIndex else { continue }
                if excerpts.last?.verseIndex == verseIndex {
                    excerpts[excerpts.count - 1].text.append(character.character)
                } else {
                    excerpts.append((verseIndex, String(character.character)))
                }
            }
            let cleaned = excerpts.compactMap { excerpt -> (Int, String)? in
                let text = normalizedWhitespace(excerpt.text)
                guard !text.isEmpty else { return nil }
                return (verses[excerpt.verseIndex].number, text)
            }
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    private static func normalizedCharacters(_ characters: [MappedCharacter]) -> [MappedCharacter] {
        var result: [MappedCharacter] = []
        for character in characters {
            if character.character.isWhitespace {
                if !result.isEmpty, result.last?.character != " " {
                    result.append(MappedCharacter(character: " ", verseIndex: character.verseIndex))
                }
            } else {
                result.append(character)
            }
        }
        if result.last?.character == " " { result.removeLast() }
        return result
    }

    private static func normalizedWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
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

public enum ReaderPoetryLayout {
    /// Some source modules can only mark poetry at verse granularity even when a
    /// prose introduction and a quoted poetic line share the same verse. Recover
    /// the quoted range when the punctuation clearly introduces speech so the
    /// reader does not indent the prose along with it.
    public static func partialRange(in text: String, isPoetry: Bool) -> ReaderTextRange? {
        guard isPoetry else { return nil }
        let characters = Array(text)
        guard characters.count > 2 else { return nil }

        let quotePairs: [(opening: Character, closing: Character)] = [
            ("\u{201C}", "\u{201D}"),
            ("\"", "\""),
        ]
        for pair in quotePairs {
            guard let start = characters.firstIndex(of: pair.opening), start > 0 else { continue }
            let prefix = String(characters[..<start]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard introducesQuotedPoetry(prefix) else { continue }

            let searchStart = characters.index(after: start)
            let closing = characters[searchStart...].lastIndex(of: pair.closing)
            let end = closing.map { characters.index(after: $0) } ?? characters.endIndex
            guard end > start else { continue }
            return ReaderTextRange(startOffset: start, endOffset: end)
        }
        return nil
    }

    private static func introducesQuotedPoetry(_ prefix: String) -> Bool {
        guard let finalCharacter = prefix.last else { return false }
        if finalCharacter == ":" { return true }

        let normalized = prefix.lowercased()
        let speechVerbs = [
            "answered", "called", "cried", "declared", "proclaimed",
            "replied", "said", "sang", "shouted", "spoke",
        ]
        return speechVerbs.contains { verb in
            normalized.hasSuffix("\(verb),") || normalized.hasSuffix("\(verb):")
        }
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

import LampModuleKit

public struct ReaderLocation: Codable, Equatable, Hashable, Sendable {
    public let translationID: String
    public let bookNumber: Int
    public let chapterNumber: Int
    public let verseReference: Int?

    public init(
        translationID: String,
        bookNumber: Int,
        chapterNumber: Int,
        verseReference: Int? = nil
    ) {
        self.translationID = translationID
        self.bookNumber = bookNumber
        self.chapterNumber = chapterNumber
        self.verseReference = verseReference
    }

    /// Where a typed reference goes.
    ///
    /// One that names a verse — "John 3:16", "Ps 23:1-4" — carries it, so the
    /// reader lands on the verse rather than at the top of the chapter; one
    /// that names a chapter — "John 3", "1 Cor 13" — opens at the top. The two
    /// are told apart by the end of the range: a chapter named without verses
    /// is parsed as running to verse 999, which nobody types.
    public static func typed(
        reference startReference: Int,
        through endReference: Int,
        in translationID: String
    ) -> ReaderLocation {
        let start = LampBibleReferenceFormatter.components(of: startReference)
        let namesAVerse = LampBibleReferenceFormatter.components(of: endReference).verse != 999
        return ReaderLocation(
            translationID: translationID,
            bookNumber: start.book,
            chapterNumber: max(1, start.chapter),
            verseReference: namesAVerse ? startReference : nil
        )
    }
}

/// The column beside a tab's reader: whether it is open, on what, and where
/// the study pane was left.
///
/// Kept with the tab, so one tab can be read plainly while another keeps its
/// commentary open, and moving between them does not drag the column along.
///
/// Every field is read leniently. These are saved with the tabs, and a column
/// that could not be read must cost the column, never the tabs: a pane this
/// build does not know reads as closed, and anything else missing or
/// malformed reads as unset.
public struct ReaderTabSidebar: Codable, Equatable, Sendable {
    public enum Pane: String, Codable, Sendable { case study, chat }

    /// The pane open beside the reader, or nil when the column is closed.
    public var pane: Pane?
    /// The study pane's tool, or nil for whatever a new tab starts on.
    public var studyTool: String?
    /// What was typed into the dictionary's search field.
    public var dictionaryQuery: String
    /// The dictionary entry being read: the Strong's keys it was looked up
    /// by, and the word that led there. Empty when nothing has been looked up.
    public var dictionaryKeys: [String]
    public var dictionaryWord: String?
    /// The Strong's analyses opened over the dictionary entry, the one shown
    /// last: each companion followed from an analysis goes on the end, and
    /// Back takes it off. Empty when the entry itself is showing.
    public var analysisKeys: [String]

    public init(
        pane: Pane? = nil,
        studyTool: String? = nil,
        dictionaryQuery: String = "",
        dictionaryKeys: [String] = [],
        dictionaryWord: String? = nil,
        analysisKeys: [String] = []
    ) {
        self.pane = pane
        self.studyTool = studyTool
        self.dictionaryQuery = dictionaryQuery
        self.dictionaryKeys = dictionaryKeys
        self.dictionaryWord = dictionaryWord
        self.analysisKeys = analysisKeys
    }

    private enum CodingKeys: String, CodingKey {
        case pane, studyTool, dictionaryQuery, dictionaryKeys, dictionaryWord, analysisKeys
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func lenient<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            (try? values.decodeIfPresent(type, forKey: key)) ?? nil
        }
        // By name, so a pane added later is unknown here rather than a
        // failure: a tab saved with it open opens here with the column shut.
        pane = lenient(String.self, .pane).flatMap(Pane.init(rawValue:))
        studyTool = lenient(String.self, .studyTool)
        dictionaryQuery = lenient(String.self, .dictionaryQuery) ?? ""
        dictionaryKeys = lenient([String].self, .dictionaryKeys) ?? []
        dictionaryWord = lenient(String.self, .dictionaryWord)
        analysisKeys = lenient([String].self, .analysisKeys) ?? []
    }
}

public struct ReaderTab: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var location: ReaderLocation?
    /// What the reader called this tab, or nil to be named after wherever it
    /// is. A named tab keeps its name as it is read on through the book,
    /// which is the point of naming one: it is the place you are keeping,
    /// not the chapter you are at.
    public var name: String?
    public var sidebar: ReaderTabSidebar
    /// The chat this tab is on, or nil until one is opened in it.
    ///
    /// Held rather than claimed on sight: a tab nobody chats in should leave
    /// nothing behind in the library, so the chat is taken up the first time
    /// its pane is opened and not when the tab is made. A copy of a tab does
    /// not copy this — a copy is a new tab, and the conversation stays with
    /// the tab it was had in.
    public var chatID: UUID?
    /// A new tab nothing has been chosen in yet: it shows the passage
    /// chooser, not a chapter, until a passage is chosen in it. Kept apart
    /// from having no place, which a tab still opening also has, and which a
    /// tab restored without one is dropped for.
    public var isBlank: Bool

    public init(
        id: UUID = UUID(),
        location: ReaderLocation? = nil,
        name: String? = nil,
        sidebar: ReaderTabSidebar = ReaderTabSidebar(),
        chatID: UUID? = nil,
        isBlank: Bool = false
    ) {
        self.id = id
        self.location = location
        self.name = name
        self.sidebar = sidebar
        self.chatID = chatID
        self.isBlank = isBlank
    }

    private enum CodingKeys: String, CodingKey { case id, location, name, sidebar, chatID, isBlank }

    /// Tabs saved before they kept a column decode with it closed. A column
    /// that cannot be read is closed too, rather than failing the tab, which
    /// would fail the whole session: the store falls back to a fresh one.
    /// A place that cannot be read is no place, for the same reason; the
    /// collection then drops that tab as it does one whose translation went.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        location = (try? values.decodeIfPresent(ReaderLocation.self, forKey: .location)) ?? nil
        name = try values.decodeIfPresent(String.self, forKey: .name)
        sidebar = ((try? values.decodeIfPresent(ReaderTabSidebar.self, forKey: .sidebar)) ?? nil)
            ?? ReaderTabSidebar()
        // A chat that cannot be read is no chat: the tab opens its pane on a
        // new conversation, and the old one is still in the list to go back to.
        chatID = (try? values.decodeIfPresent(UUID.self, forKey: .chatID)) ?? nil
        isBlank = (try? values.decodeIfPresent(Bool.self, forKey: .isBlank)) ?? false
    }

    /// A name worth keeping, or nil. Blank is not a name, and a tab given one
    /// by accident goes back to being named after its chapter.
    public static func trimmedName(_ name: String?) -> String? {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Lightweight tab state independent from the loaded chapter. The active reader
/// model can load one location at a time while each tab retains its own place.
public struct ReaderTabCollection: Codable, Equatable, Sendable {
    public private(set) var tabs: [ReaderTab]
    public private(set) var selectedID: UUID

    public init(initialLocation: ReaderLocation? = nil) {
        let tab = ReaderTab(location: initialLocation)
        tabs = [tab]
        selectedID = tab.id
    }

    private enum CodingKeys: String, CodingKey { case tabs, selectedID }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decodedTabs = try values.decode([ReaderTab].self, forKey: .tabs)
        let decodedSelection = try values.decodeIfPresent(UUID.self, forKey: .selectedID)
        var seenIDs = Set<UUID>()
        var restoredTabs = decodedTabs.filter { seenIDs.insert($0.id).inserted }
        if restoredTabs.isEmpty { restoredTabs = [ReaderTab()] }
        tabs = restoredTabs
        selectedID = decodedSelection.flatMap { id in restoredTabs.contains { $0.id == id } ? id : nil }
            ?? restoredTabs[0].id
    }

    /// Module removal must not prevent the remaining tabs from reopening.
    public mutating func restoreAvailableLocations(
        translationIDs: Set<String>,
        fallbackLocation: ReaderLocation?
    ) {
        // A renamed translation is resolved before a tab is judged by it.
        // Judged exactly, a window of tabs saved in "ESVs" was deleted on the
        // first launch after the rename — the tabs, their places, and what
        // was attached to them — because the id they named was no longer
        // installed under that spelling.
        for index in tabs.indices {
            guard let location = tabs[index].location,
                  let held = LampTranslationID.held(location.translationID, among: translationIDs),
                  held != location.translationID else { continue }
            tabs[index].location = ReaderLocation(
                translationID: held,
                bookNumber: location.bookNumber,
                chapterNumber: location.chapterNumber,
                verseReference: location.verseReference
            )
        }
        tabs.removeAll { tab in
            // A new tab has no place and is kept: it reopens as it was left.
            guard let location = tab.location else { return !tab.isBlank }
            return !translationIDs.contains(location.translationID)
                || location.bookNumber < 1 || location.chapterNumber < 1
        }
        if tabs.isEmpty { tabs = [ReaderTab(location: fallbackLocation)] }
        if !tabs.contains(where: { $0.id == selectedID }) { selectedID = tabs[0].id }
    }

    public var selectedTab: ReaderTab? {
        tabs.first { $0.id == selectedID }
    }

    /// Records where the open tab is.
    ///
    /// Nothing is not a place, and does not replace one. The reader has no
    /// place while it is still opening, or between a translation going and
    /// another being chosen, and every caller hands this whatever the reader
    /// has at that moment — so taking nil literally let a tab with a chapter
    /// in it be emptied by a passing moment, and the tab came back on
    /// whatever the app was last reading instead of its own chapter.
    public mutating func updateSelected(location: ReaderLocation?) {
        guard let location, let index = tabs.firstIndex(where: { $0.id == selectedID })
        else { return }
        tabs[index].location = location
        // A passage chosen in a new tab makes it an ordinary one.
        tabs[index].isBlank = false
    }

    /// Puts the open tab on a chat, or on none.
    public mutating func updateSelected(chatID: UUID?) {
        guard let index = tabs.firstIndex(where: { $0.id == selectedID }),
              tabs[index].chatID != chatID else { return }
        tabs[index].chatID = chatID
    }

    /// Every chat the tabs are on, for a window to hold and to release.
    public var chatIDs: [UUID] { tabs.compactMap(\.chatID) }

    /// Forgets a chat wherever the tabs are on it.
    ///
    /// For the chats a scrub took: the tab stays where it is and opens its
    /// pane on a new conversation rather than on a workspace that has gone.
    public mutating func forgetChats(_ gone: Set<UUID>) {
        guard !gone.isEmpty else { return }
        for index in tabs.indices where tabs[index].chatID.map(gone.contains) == true {
            tabs[index].chatID = nil
        }
    }

    /// Records the open tab's column. Unlike its place, which the reader
    /// holds until it is written back, the column is written as it changes.
    public mutating func updateSelected(sidebar: ReaderTabSidebar) {
        guard let index = tabs.firstIndex(where: { $0.id == selectedID }),
              tabs[index].sidebar != sidebar else { return }
        tabs[index].sidebar = sidebar
    }

    @discardableResult
    public mutating func add(location: ReaderLocation?) -> UUID {
        let tab = ReaderTab(location: location)
        tabs.append(tab)
        selectedID = tab.id
        return tab.id
    }

    /// Opens a new tab with nothing in it yet, at the end, and selects it:
    /// it shows the passage chooser until a passage is chosen in it.
    @discardableResult
    public mutating func addBlank() -> UUID {
        let tab = ReaderTab(isBlank: true)
        tabs.append(tab)
        selectedID = tab.id
        return tab.id
    }

    @discardableResult
    public mutating func select(_ id: UUID) -> ReaderLocation? {
        guard let tab = tabs.first(where: { $0.id == id }) else {
            return selectedTab?.location
        }
        selectedID = tab.id
        return tab.location
    }

    /// Names a tab, or takes its name away when `name` is blank.
    public mutating func rename(_ id: UUID, to name: String?) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].name = ReaderTab.trimmedName(name)
    }

    /// Opens a copy of `id` beside it, at the same place, under the same name
    /// and with the same column, and selects it.
    ///
    /// The copy goes next to the tab it came from rather than at the end,
    /// since "duplicate this one" means the one you right-clicked, and a copy
    /// that appears somewhere else has to be found again.
    @discardableResult
    public mutating func duplicate(_ id: UUID) -> ReaderLocation? {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        // Without the chat: a copy is a new tab, and the conversation stays
        // with the tab it was had in.
        let copy = ReaderTab(
            location: tabs[index].location, name: tabs[index].name, sidebar: tabs[index].sidebar,
            isBlank: tabs[index].isBlank
        )
        tabs.insert(copy, at: index + 1)
        selectedID = copy.id
        return copy.location
    }

    /// Moves a tab to `index` among the tabs, as a dragged tab lands where it
    /// is dropped. The open tab stays open: moving one is not choosing it.
    public mutating func move(_ id: UUID, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: min(max(index, 0), tabs.count))
    }

    /// A reader always keeps one tab. Closing the selected tab chooses the tab to
    /// its right, or the previous tab when the closed tab was last.
    @discardableResult
    public mutating func close(_ id: UUID) -> ReaderLocation? {
        guard tabs.count > 1,
              let index = tabs.firstIndex(where: { $0.id == id }) else {
            return selectedTab?.location
        }
        let wasSelected = selectedID == id
        tabs.remove(at: index)
        if wasSelected {
            selectedID = tabs[min(index, tabs.count - 1)].id
        }
        return selectedTab?.location
    }
}

/// Each reader window's tabs, kept under the session that window took up.
///
/// There was one snapshot for the whole app, written by whichever window
/// changed its tabs last. One window never noticed. Two did: they overwrote
/// each other as they were read in, and at the next launch both opened on the
/// same tabs, because the same snapshot was all there was to open on. Scene
/// storage was meant to keep them apart, and cannot: macOS throws it away on a
/// clean quit, which is the very moment it was there for.
public enum ReaderTabSessionStore {
    private static let lastSessionKey = "reader.tabs.lastSession"
    private static let sessionsKey = "reader.tabs.sessions"
    /// How many windows' tabs are kept, most recently saved first. Far more
    /// than are ever open at once; the cap is only so that sessions cannot
    /// pile up unread for as long as the app is installed.
    static let keptSessions = 24

    static func key(for session: UUID) -> String {
        "reader.tabs.session.\(session.uuidString)"
    }

    /// Where windows' tabs are kept: a store of their own, apart from the
    /// app's settings. Written to those, every tab chosen woke each view in
    /// the window that reads a setting — about a tenth of a switch on the
    /// owner's Mac (2026-11-12). Tabs kept in the settings before are copied
    /// across the first time, so none are lost.
    public static let store: UserDefaults = {
        let suiteName = (Bundle.main.bundleIdentifier ?? "Lamp") + ".reader-tabs"
        guard let suite = UserDefaults(suiteName: suiteName) else { return .standard }
        adoptEarlierSessions(from: .standard, into: suite)
        return suite
    }()

    /// Copies the tabs kept in `old` into `new` where `new` has none yet.
    static func adoptEarlierSessions(from old: UserDefaults, into new: UserDefaults) {
        guard new.stringArray(forKey: sessionsKey) == nil, new.data(forKey: lastSessionKey) == nil else { return }
        if let last = old.data(forKey: lastSessionKey) { new.set(last, forKey: lastSessionKey) }
        guard let sessions = old.stringArray(forKey: sessionsKey) else { return }
        for session in sessions {
            let key = "reader.tabs.session.\(session)"
            if let data = old.data(forKey: key) { new.set(data, forKey: key) }
        }
        new.set(sessions, forKey: sessionsKey)
    }

    /// The sessions tabs have been saved under, the most recently saved first.
    public static func sessions(defaults: UserDefaults = store) -> [UUID] {
        (defaults.stringArray(forKey: sessionsKey) ?? []).compactMap(UUID.init(uuidString:))
    }

    /// Which session a window opening now should take up, and nil for none —
    /// which means start one.
    ///
    /// With no other window holding a session, the most recent: a relaunch
    /// should hand a window back the tabs it was interrupted in, and so
    /// should closing a window and opening another. Beside a window that
    /// already holds one, a session of its own, because a second window was
    /// opened to read something else and not to mirror the first.
    ///
    /// The same shape as the rule the chats used to need. Chats no longer
    /// guess — a tab remembers the one it is on, and any other is chosen from
    /// the list — but a window's tabs have nowhere else to be remembered, so
    /// here the guess stands.
    public static func claimingSession(from sessions: [UUID], heldBy held: Set<UUID>) -> UUID? {
        guard held.isEmpty else { return nil }
        return sessions.first { !held.contains($0) }
    }

    /// The tabs for `session`.
    ///
    /// A session with none of its own falls back to the last tabs any window
    /// saved, but only when this window is picking up where the app left off.
    /// A second window opened beside one starts at the chapter being read
    /// instead: it was opened to read something else, and handing it a copy of
    /// the other window's tabs — which it would then save over — is how the
    /// two came to share one set in the first place.
    public static func load(
        session: UUID,
        resumingLastSession: Bool,
        defaults: UserDefaults = store,
        translationIDs: Set<String>,
        fallbackLocation: ReaderLocation?
    ) -> ReaderTabCollection {
        var collection = [
            defaults.data(forKey: key(for: session)),
            resumingLastSession ? defaults.data(forKey: lastSessionKey) : nil,
        ]
            .compactMap { $0 }
            .lazy
            .compactMap { try? JSONDecoder().decode(ReaderTabCollection.self, from: $0) }
            .first ?? ReaderTabCollection(initialLocation: fallbackLocation)
        collection.restoreAvailableLocations(
            translationIDs: translationIDs, fallbackLocation: fallbackLocation
        )
        return collection
    }

    public static func save(
        _ collection: ReaderTabCollection,
        session: UUID,
        defaults: UserDefaults = store
    ) {
        guard let data = try? JSONEncoder().encode(collection) else { return }
        defaults.set(data, forKey: key(for: session))
        // Kept as well, so that a session with no tabs of its own — the first
        // window after this app learned to keep them apart, or after a chat
        // was deleted — still opens on what was last being read.
        defaults.set(data, forKey: lastSessionKey)
        var sessions = [session.uuidString]
            + (defaults.stringArray(forKey: sessionsKey) ?? [])
                .filter { $0 != session.uuidString }
        for forgotten in sessions.dropFirst(keptSessions) {
            defaults.removeObject(forKey: "reader.tabs.session.\(forgotten)")
        }
        sessions = Array(sessions.prefix(keptSessions))
        defaults.set(sessions, forKey: sessionsKey)
    }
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

/// A translation verse's stored offsets, read so that no Character is split.
///
/// A tag's offsets and a note's marker count code points (see
/// `LampVerseOffsets`). Core's collector writes them only between
/// Characters, but a module from elsewhere — a Python converter, a file made
/// by hand — can put one between a letter and its vowel point, or inside a
/// joined emoji. Drawn as it stands, that cuts the Character in two: a mark
/// sits between ב and its dagesh, or a red letter colours half of one. So,
/// as core (record 0090) and the phone read them:
///
/// - a **marker** (a note's numeral) inside a Character goes after it, at
///   the end of the Character, never inside it: core's
///   `characterEnd(atOrAfterScalar:)`;
/// - a **range** (a tag, the words of Jesus, a Strong's word) covers every
///   Character it touches: its start goes back to the start of the
///   Character it begins in, its end on to the end of the one it ends in.
public extension LampVerseOffsets {
    /// A tag's code points widened to whole Characters. Nil where either end
    /// is outside the text or they are out of order.
    func wholeCharacters(fromScalar start: Int, to end: Int) -> Range<Int>? {
        guard start <= end,
              let first = characterOffset(ofScalar: start),
              let lower = scalarOffset(ofCharacter: first),
              let upper = characterEnd(atOrAfterScalar: end)
        else { return nil }
        return lower..<upper
    }

    /// The UTF-16 range a text view draws a tag over, widened to whole
    /// Characters, or nil where the tag does not fit the text.
    func utf16Range(fromScalar start: Int, to end: Int) -> NSRange? {
        guard let scalars = wholeCharacters(fromScalar: start, to: end),
              let lower = utf16Offset(ofScalar: scalars.lowerBound),
              let upper = utf16Offset(ofScalar: scalars.upperBound)
        else { return nil }
        return NSRange(location: lower, length: upper - lower)
    }

    /// The UTF-16 range of the Characters between two Character offsets:
    /// how a text view reaches the reader's own ranges — a highlight, a run
    /// of a poetry verse — which are counted in Characters.
    func utf16Range(fromCharacter start: Int, to end: Int) -> NSRange? {
        guard start <= end,
              let lower = scalarOffset(ofCharacter: start).flatMap(utf16Offset(ofScalar:)),
              let upper = scalarOffset(ofCharacter: end).flatMap(utf16Offset(ofScalar:))
        else { return nil }
        return NSRange(location: lower, length: upper - lower)
    }

    /// Tagged spans as a line marks them: each widened to whole Characters,
    /// in order, any that falls outside the text or is empty left out, and
    /// any that overlap joined. Code points in and out, so the line is cut
    /// from `text.unicodeScalars` at Character boundaries only.
    func wholeCharacterSpans(_ spans: [Range<Int>]) -> [Range<Int>] {
        let widened = spans
            .filter { !$0.isEmpty }
            .compactMap { wholeCharacters(fromScalar: $0.lowerBound, to: $0.upperBound) }
            .sorted { $0.lowerBound < $1.lowerBound }
        // Two that overlap once widened — as two meeting inside a letter
        // do — are marked as one, so every Character a tag covers is marked.
        var kept: [Range<Int>] = []
        for span in widened {
            if let last = kept.last, span.lowerBound < last.upperBound {
                kept[kept.count - 1] = last.lowerBound..<max(last.upperBound, span.upperBound)
            } else {
                kept.append(span)
            }
        }
        return kept
    }

    /// A verse's Strong's lookups: the verse cut at every edge of every
    /// Strong's tag, each widened to whole Characters, and each piece any
    /// tag covers looked up by the keys of every tag covering it. One rule
    /// for every way widened tags meet: two that widen onto one word are one
    /// lookup with both keys; two that share only a Character have both
    /// keys there, and each its own key on what it covers alone. A tag
    /// outside the text, empty, or with no key the reader looks up (H853 and
    /// the other markers `readerLookupKeys` suppresses) is left out, so it
    /// cannot widen another key's word.
    ///
    /// `word` is the whole of the words of the tags covering the piece,
    /// which is what a lookup names. Swept once over the tags' edges in
    /// order, each piece touching only the tags that cover it.
    func strongsSegments(
        _ annotations: [LampVerseAnnotation]
    ) -> [(scalars: Range<Int>, annotations: [LampVerseAnnotation], word: Range<Int>)] {
        let tagged: [(range: Range<Int>, annotation: LampVerseAnnotation)] = annotations.compactMap { annotation in
            guard let strongs = annotation.strongs,
                  !StrongsKey.readerLookupKeys([strongs]).isEmpty,
                  annotation.startOffset >= 0, annotation.endOffset > annotation.startOffset,
                  let range = wholeCharacters(fromScalar: annotation.startOffset, to: annotation.endOffset)
            else { return nil }
            return (range, annotation)
        }
        guard !tagged.isEmpty else { return [] }
        var starting: [Int: [Int]] = [:]
        var ending: [Int: [Int]] = [:]
        for (position, tag) in tagged.enumerated() {
            starting[tag.range.lowerBound, default: []].append(position)
            ending[tag.range.upperBound, default: []].append(position)
        }
        let edges = Set(starting.keys).union(ending.keys).sorted()
        var active = Set<Int>()
        var segments: [(scalars: Range<Int>, annotations: [LampVerseAnnotation], word: Range<Int>)] = []
        for (lower, upper) in zip(edges, edges.dropFirst()) {
            for position in ending[lower] ?? [] { active.remove(position) }
            for position in starting[lower] ?? [] { active.insert(position) }
            guard !active.isEmpty else { continue }
            // In the verse's order, as stored.
            let covering = active.sorted()
            var wordStart = Int.max
            var wordEnd = Int.min
            for position in covering {
                wordStart = min(wordStart, tagged[position].range.lowerBound)
                wordEnd = max(wordEnd, tagged[position].range.upperBound)
            }
            segments.append((lower..<upper, covering.map { tagged[$0].annotation }, wordStart..<wordEnd))
        }
        return segments
    }
}

/// The reader's setting for cross-references' markers, the phone's key and
/// default: shown until turned off. Footnotes' markers always show.
public enum ReaderCrossReferenceMarkers {
    public static let key = "reader.showsCrossReferenceMarkers"
    public static let defaultValue = true
}

/// A verse marker's link: the note it opens, by verse, kind and stored
/// index, and the companion translation whose note it is (nil for the
/// translation being read). A footnote's is `lamp-bible-footnote://`, a
/// cross-reference's `lamp-bible-cross-reference://`, each
/// `<verse>/<index>?in=<companion>`; `TranslationReaderView.handleReaderLink`
/// reads both.
public struct ReaderNoteLink: Equatable, Hashable, Sendable {
    public let verse: Int
    public let kind: LampVerseLayout.Mark.Kind
    /// Which of the verse's notes of its kind, as stored.
    public let index: Int
    public var companionID: String?

    public init(verse: Int, kind: LampVerseLayout.Mark.Kind, index: Int, companionID: String? = nil) {
        self.verse = verse
        self.kind = kind
        self.index = index
        self.companionID = companionID
    }

    public static let footnoteScheme = "lamp-bible-footnote"
    public static let crossReferenceScheme = "lamp-bible-cross-reference"

    public var url: URL? {
        var components = URLComponents()
        components.scheme = kind == .footnote ? Self.footnoteScheme : Self.crossReferenceScheme
        components.host = String(verse)
        components.path = "/\(index)"
        if let companionID {
            components.queryItems = [URLQueryItem(name: "in", value: companionID)]
        }
        return components.url
    }

    public init?(url: URL) {
        let kind: LampVerseLayout.Mark.Kind
        switch url.scheme {
        case Self.footnoteScheme?: kind = .footnote
        case Self.crossReferenceScheme?: kind = .crossReference
        default: return nil
        }
        guard let host = url.host, let verse = Int(host), let index = Int(url.lastPathComponent) else { return nil }
        self.init(
            verse: verse, kind: kind, index: index,
            companionID: URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "in" }?.value
        )
    }
}

/// The note a marker opens, as the panel under its verse shows it.
public enum ReaderOpenedNote: Equatable, Sendable {
    /// A translator's note, with the numeral its marker shows.
    case footnote(number: Int, LampVerseFootnote)
    /// A cross-reference, with the label its marker shows (its own, or a
    /// dagger).
    case crossReference(label: String, LampVerseCrossReference)

    /// What `link` opens in a verse drawn as `layout`, with `apparatus` its
    /// notes: nil for a marker not drawn — a cross-reference hidden, a mark
    /// naming no note — or an index past the verse's notes.
    public init?(_ link: ReaderNoteLink, apparatus: LampVerseApparatus, layout: ReaderVerseLayout) {
        guard layout.markers.contains(where: { $0.kind == link.kind && $0.index == link.index }) else { return nil }
        switch link.kind {
        case .footnote:
            guard let number = layout.number(ofFootnote: link.index),
                  apparatus.footnoteReferences.indices.contains(link.index),
                  case let id = apparatus.footnoteReferences[link.index].footnoteID,
                  let note = apparatus.footnotes.first(where: { $0.id == id }) else { return nil }
            self = .footnote(number: number, note)
        case .crossReference:
            guard apparatus.crossReferences.indices.contains(link.index) else { return nil }
            self = .crossReference(label: layout.label(ofCrossReference: link.index), apparatus.crossReferences[link.index])
        }
    }
}

/// How a verse's markers are put into its text: a translator's note's
/// numeral and a cross-reference's letter.
///
/// Where each goes is `ReaderVerseLayout`'s, by core's layout: a note counts
/// code points, a text view UTF-16 units, and the two part company at the
/// first pointed Hebrew word, the first decomposed accent, the first emoji.
/// All of it goes through `LampVerseOffsets`.
public enum LampReaderFootnoteMarks {
    /// One marker to put in: where it goes in the text, which of the verse's
    /// notes it opens, and what it shows.
    public struct Insertion: Equatable, Sendable {
        /// A UTF-16 offset into the text, which is what a text view counts in.
        public let location: Int
        /// A footnote's or a cross-reference's.
        public let kind: LampVerseLayout.Mark.Kind
        /// Which of the verse's notes of its kind, as stored: an index into
        /// its apparatus's `footnoteReferences` or `crossReferences`.
        public let index: Int
        /// Its place among the verse's markers in the order drawn.
        public let order: Int
        /// What it shows: a footnote's numeral, 1, 2, … in the order drawn;
        /// a cross-reference's printed label, or a dagger.
        public let label: String

        public init(location: Int, kind: LampVerseLayout.Mark.Kind = .footnote, index: Int, order: Int? = nil, label: String? = nil) {
            self.location = location
            self.kind = kind
            self.index = index
            self.order = order ?? index
            self.label = label ?? String(index + 1)
        }
    }

    /// What sets two numerals at one place apart: FIGURE SPACE (U+2007).
    ///
    /// Digits side by side are one number to the bidi algorithm, laid out
    /// left to right, so in a Hebrew verse notes 1 and 2 drew as "12", 2
    /// right of 1 and read first (record 0098's second edge, the bundled
    /// TAHOT's 1 Samuel 9:1). With whitespace between them each numeral is
    /// a number of its own, ordered by the words around it as the layout
    /// engine orders any words: right to left after Hebrew, left to right
    /// after English or a Latin word in a Hebrew verse, wherever the verse
    /// stands in its paragraph. The reader adds no direction mark and
    /// decides no direction. This space is whitespace to the bidi algorithm
    /// and no line-break opportunity, so the numerals never part at a line's
    /// end; a no-break space (U+00A0, U+202F) is a common separator, which
    /// joins the numbers again, and a thin space (U+2009) lets the line
    /// break between them.
    public static let separator = "\u{2007}"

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
    public static func label(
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
    static func separatorFont(like font: NSFont, advance: CGFloat) -> NSFont {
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

    /// For each marker one of several at its place, by its `order`, the
    /// first of them drawn: the group's markers, footnotes' and
    /// cross-references' alike, share that one's link
    /// (`ReaderTextMarks.noteLink`). A marker alone at its place is not
    /// listed and keeps its own link.
    public static func groupLeads(_ insertions: [Insertion]) -> [Int: Insertion] {
        var atPlace: [Int: [Insertion]] = [:]
        for insertion in insertions { atPlace[insertion.location, default: []].append(insertion) }
        var leads: [Int: Insertion] = [:]
        for group in atPlace.values where group.count > 1 {
            let lead = group.min { $0.order < $1.order }!
            for insertion in group { leads[insertion.order] = lead }
        }
        return leads
    }

    /// Puts each insertion's label into `text`, furthest first. A label
    /// with another at its place after it is told so (`followed`), for the
    /// reader to set the two apart (`label(_:attributes:gap:)`), so 1 2 3 4
    /// at one place never read as 1234. `insertions` furthest first, as
    /// `ReaderVerseLayout.insertions(base:)` gives them.
    public static func insert(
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

/// The unit a translation verse's stored offsets were written in.
///
/// A Bible imported before core's collector counted code points keeps its
/// offsets in Characters until it is imported again (core record 0090), and
/// its tags' own stored `text` says so: cut by Characters it reads as each
/// tag's words, cut by code points it doesn't. Such a verse is read by
/// Characters; every other verse as written, in code points — as the phone
/// reads it.
///
/// Only words the tag stores are evidence (`textIsStored`). Where a tag
/// stores none, core cuts its `text` from the verse by its offsets as code
/// points, so it always matches code points whatever the offsets meant, and
/// counted, it outvoted the stored words of the verse's other tags.
public enum LampVerseOffsetUnits {
    /// Whether `annotations` were written in Characters: the verse has a
    /// Character of several code points, at least one tag stores its words,
    /// every such tag's words are what its offsets cut by Characters, and
    /// not every one's are what they cut by code points.
    public static func countsCharacters(
        _ annotations: [LampVerseAnnotation], in offsets: LampVerseOffsets
    ) -> Bool {
        guard offsets.characterCount != offsets.scalarCount else { return false }
        let texted = annotations.filter { $0.textIsStored && !($0.text ?? "").isEmpty }
        guard !texted.isEmpty else { return false }
        // Cut through the UTF-16 offsets `offsets` holds, from one copy of
        // the verse: `substring(fromScalar:to:)` walks from the start for
        // each end of each tag.
        let words = NSString(string: offsets.text)
        func cut(fromScalar start: Int, to end: Int) -> String? {
            guard start <= end,
                  let lower = offsets.utf16Offset(ofScalar: start),
                  let upper = offsets.utf16Offset(ofScalar: end)
            else { return nil }
            return words.substring(with: NSRange(location: lower, length: upper - lower))
        }
        guard !texted.allSatisfy({ cut(fromScalar: $0.startOffset, to: $0.endOffset) == $0.text })
        else { return false }
        return texted.allSatisfy { annotation in
            guard let start = offsets.scalarOffset(ofCharacter: annotation.startOffset),
                  let end = offsets.scalarOffset(ofCharacter: annotation.endOffset)
            else { return false }
            return cut(fromScalar: start, to: end) == annotation.text
        }
    }

    /// A verse's note marks in code points, one for each mark, in order. A
    /// mark carries no words of its own to say which unit it was counted
    /// in; the verse's tags, written by the same import, do. A verse with no
    /// tag that stores its words is read as written.
    ///
    /// In a verse counted in Characters, a stored mark outside the text is
    /// not clamped onto it, where it would stand beside the wrong words, but
    /// left out as the old reader left it: it becomes -1, which no text
    /// holds, so `LampReaderFootnoteMarks` passes it over and numbers it
    /// last. A mark at the code-point length is core's, given
    /// a note no mark names (0090), already in code points, and stays.
    public static func footnoteOffsets(
        _ marks: [Int], taggedBy annotations: [LampVerseAnnotation], in offsets: LampVerseOffsets
    ) -> [Int] {
        guard countsCharacters(annotations, in: offsets) else { return marks }
        return marks.map { mark in
            if mark == offsets.scalarCount { return mark }
            return offsets.scalarOffset(ofCharacter: mark) ?? -1
        }
    }

    /// The verse's tags with offsets in code points: moved where the verse
    /// counts Characters, any outside its text then left out, and as they
    /// are otherwise.
    public static func inCodePoints(
        _ annotations: [LampVerseAnnotation], in offsets: LampVerseOffsets
    ) -> [LampVerseAnnotation] {
        guard countsCharacters(annotations, in: offsets) else { return annotations }
        // Both bounds checked in Characters first: a tag outside the text is
        // left out, as the old reader left it, never clamped onto it.
        return annotations.compactMap { annotation in
            guard annotation.startOffset <= annotation.endOffset,
                  let start = offsets.scalarOffset(ofCharacter: annotation.startOffset),
                  let end = offsets.scalarOffset(ofCharacter: annotation.endOffset)
            else { return nil }
            return LampVerseAnnotation(
                kind: annotation.kind,
                startOffset: start,
                endOffset: end,
                text: annotation.text,
                strongs: annotation.strongs,
                morphology: annotation.morphology,
                lemma: annotation.lemma,
                startReference: annotation.startReference,
                endReference: annotation.endReference,
                textIsStored: annotation.textIsStored
            )
        }
    }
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

/// A translation verse as the reader draws it in one text view: where its
/// lines break, how each is set, and where its notes' markers go, in UTF-16
/// into the verse's text, which a text view counts in.
///
/// Laid out by core (`LampVerseLayout.runs`), as the phone lays a verse out
/// (`TranslationVerseLineLayout`):
///
/// - **Breaks.** Each later line that starts a line of its own is a
///   paragraph: the last whitespace unit before it, the space that joins it
///   to the line before, is drawn as `"\n"`, one unit for one, so the drawn
///   verse is as long as its text and every Character count stays the same.
///   A line with no space before it carries on the line before. A unit that
///   is `"\n"` already, or follows `"\r"`, is left as it is.
/// - **Indent.** Each line is set by a paragraph style of its own
///   (`paragraphStyle(indent:stanzaBreak:base:)`): in by its indent, a
///   wrapped line a step further, never past `deepestIndent`.
/// - **Markers.** A footnote's marker goes where core places it: in the run
///   that ends at or after it, held inside the run's drawn words, so one at
///   a line's start is drawn at the end of the line before, ahead of the
///   break (record 0098's run-boundary clause, amended). Footnotes are
///   numbered 1, 2, … in the order drawn. A mark naming no note the verse
///   has, and one outside its text, is neither drawn nor numbered, as on the
///   phone; the others keep their stored indices.
///
/// A verse with no usable lines is one run, set by its `poetry.indent`. A
/// verse whose quoted poetry the reader guessed from its punctuation
/// (`ReaderPoetryLayout.partialRange`) is laid out by lines made from the
/// guess, so there is one way a verse is drawn: the words before the
/// quotation flush, the quotation at the verse's indent, any words after it
/// flush. Where the quotation's opening quote touches the words before it,
/// with no space to draw its break on, the reader puts a break of its own
/// in (`Line.insertsBreak`), marked as its apparatus.
public struct ReaderVerseLayout: Equatable, Sendable {
    /// A line inside the verse: a paragraph of its own.
    public struct Line: Equatable, Sendable {
        /// The UTF-16 offset of its first character in the verse's text.
        public let start: Int
        /// Whether the unit before `start`, the space joining it to the line
        /// before, is drawn as `"\n"`.
        public let replacesJoiningSpace: Bool
        /// Drawn: 0 to `ReaderVerseLayout.deepestIndent`.
        public let indent: Int
        public let stanzaBreak: Bool
        /// Whether a `"\n"` of the reader's own is put in before `start`: a
        /// guessed quotation whose opening quote touches the words before it
        /// (`said:“…`), with no space to draw the break on, as the reader
        /// drew it on a line of its own before lines (found by Codex). It is
        /// marked `ReaderTextMarks.apparatus`, as a marker is, so no count
        /// into the verse's words includes it.
        public let insertsBreak: Bool

        public init(start: Int, replacesJoiningSpace: Bool, indent: Int, stanzaBreak: Bool, insertsBreak: Bool = false) {
            self.start = start
            self.replacesJoiningSpace = replacesJoiningSpace
            self.indent = indent
            self.stanzaBreak = stanzaBreak
            self.insertsBreak = insertsBreak
        }
    }

    /// A footnote's or a cross-reference's marker as drawn.
    public struct Marker: Equatable, Sendable {
        public let kind: LampVerseLayout.Mark.Kind
        /// The UTF-16 offset in the verse's text it is put in at.
        public let location: Int
        /// Which of the verse's notes of its kind it is, as stored: an index
        /// into `footnoteReferences` or `crossReferences`.
        public let index: Int

        public init(kind: LampVerseLayout.Mark.Kind = .footnote, location: Int, index: Int) {
            self.kind = kind
            self.location = location
            self.index = index
        }
    }

    /// Whether the verse's first words start a line of their own; if not,
    /// they carry on the line or paragraph before.
    public let beginsLine: Bool
    /// The first line's indent, drawn; 0 where it does not begin a line.
    public let indent: Int
    public let stanzaBreak: Bool
    /// The lines after the first that start paragraphs of their own.
    public let lines: [Line]
    /// Whether the verse's last line is a poetry line (indent 1 and up); a
    /// flush line, or prose, carries on into prose after it.
    public let endsInPoetryLine: Bool
    /// Its markers in the order drawn: by place, and at one place its
    /// footnotes before its cross-references, each as stored. Footnotes are
    /// numbered in this order, the first 1.
    public let markers: [Marker]
    /// Each cross-reference's printed label, as stored; nil or empty draws a
    /// dagger.
    public let crossReferenceLabels: [String?]

    /// The dagger a cross-reference with no label of its own shows.
    public static let dagger = "\u{2020}"

    /// Its footnotes' markers in the order drawn.
    public var footnotes: [Marker] { markers.filter { $0.kind == .footnote } }

    /// A footnote's number, 1 and up, by its stored index; nil for one not
    /// drawn.
    public func number(ofFootnote index: Int) -> Int? {
        footnotes.firstIndex { $0.index == index }.map { $0 + 1 }
    }

    /// What a cross-reference's marker shows: its printed label, or a dagger.
    public func label(ofCrossReference index: Int) -> String {
        Self.label(crossReferenceLabels.indices.contains(index) ? crossReferenceLabels[index] : nil)
    }

    public static func label(_ printed: String?) -> String {
        printed.flatMap { $0.isEmpty ? nil : $0 } ?? dagger
    }

    /// The deepest indent drawn: a deeper one is drawn at this one, so a
    /// broken module never asks for a line off the page.
    public static let deepestIndent = 4
    /// One indent's step, in points.
    public static let indentStep: CGFloat = 22
    /// The space a stanza starting inside a verse leaves above its line.
    public static let stanzaGap: CGFloat = 16

    /// `indent` as drawn: from 0 to `deepestIndent`.
    public static func drawnIndent(_ indent: Int) -> Int { min(max(indent, 0), deepestIndent) }

    /// Whether a stanza starts with `verse`'s first words: its `poetry`'s
    /// stanza break, or one on a first line at offset 0, which core gives
    /// the verse's first run (`LampVerseLayout`). What a row's or a
    /// paragraph's room above it reads, without laying the verse out.
    public static func beginsStanza(_ verse: LampVerse) -> Bool {
        guard let poetry = verse.poetry else { return false }
        if poetry.stanzaBreak { return true }
        guard let first = poetry.lines?.first, first.offset == 0 else { return false }
        return first.stanzaBreak
    }

    /// Whether the verse is drawn with any paragraph style of its own.
    public var setsLines: Bool { beginsLine || !lines.isEmpty }

    /// `verse` laid out with what its translation prints beside it. Its
    /// footnote marks are read in code points, moved there from a Bible
    /// imported while core still counted Characters as the verse's tags
    /// show (`LampVerseOffsetUnits`, record 0098); its cross-references'
    /// were written in code points from the first. Cross-references are
    /// left out before anything is placed unless `showsCrossReferences`, so
    /// with them hidden the verse is drawn exactly as one with none; and a
    /// cross-reference with neither a passage nor printed words opens
    /// nothing, and is neither drawn nor counted.
    public init(
        verse: LampVerse, apparatus: LampVerseApparatus?, showsCrossReferences: Bool = true,
        offsets known: LampVerseOffsets? = nil
    ) {
        let offsets = known ?? LampVerseOffsets(verse.text)
        var crossReferenceOffsets: [Int] = []
        if let apparatus, showsCrossReferences {
            crossReferenceOffsets = apparatus.crossReferences.map { entry in
                entry.references.isEmpty && (entry.text ?? "").isEmpty ? -1 : entry.offset
            }
        }
        var footnoteOffsets: [Int] = []
        if let apparatus, !apparatus.footnoteReferences.isEmpty {
            let stored = apparatus.footnoteReferences
            let drawn = LampVerseOffsetUnits.footnoteOffsets(stored.map(\.offset), taggedBy: verse.annotations, in: offsets)
            let named = Set(apparatus.footnotes.map(\.id))
            // A mark naming no note: -1, which no text holds, so core
            // places it nowhere and the others keep their indices.
            footnoteOffsets = zip(stored, drawn).map { named.contains($0.footnoteID) ? $1 : -1 }
        }
        self.init(
            offsets: offsets, poetry: verse.poetry, footnoteOffsets: footnoteOffsets,
            crossReferenceOffsets: crossReferenceOffsets,
            crossReferenceLabels: apparatus?.crossReferences.map(\.label) ?? []
        )
    }

    /// A verse's text laid out by its `poetry`, its footnote marks at
    /// `footnoteOffsets` (code points, as stored; one outside the text is
    /// left out). With no usable lines, a quotation the reader guesses is
    /// poetry is laid out by lines made from the guess.
    public init(
        offsets: LampVerseOffsets, poetry: LampVersePoetry?, footnoteOffsets: [Int] = [],
        crossReferenceOffsets: [Int] = [], crossReferenceLabels: [String?] = []
    ) {
        let text = offsets.text
        var lines = poetry?.lines.flatMap { LampVerseLines.usable($0, in: offsets) ? $0 : nil }
        var indent = poetry?.indent ?? 0
        var stanzaBreak = poetry?.stanzaBreak ?? false
        var guessed = false
        if lines == nil, let range = ReaderPoetryLayout.partialRange(in: text, isPoetry: poetry != nil),
           let made = Self.lines(guessedFrom: range, in: offsets, indent: indent) {
            lines = made
            guessed = true
        }
        if guessed {
            // The words before the quotation are the verse's own first line,
            // flush; its stanza break stays with the verse.
            indent = 0
        }
        let runs = LampVerseLayout.runs(
            offsets, lines: lines, indent: indent, stanzaBreak: stanzaBreak,
            footnoteOffsets: footnoteOffsets, crossReferenceOffsets: crossReferenceOffsets
        )
        let scalars = Array(text.unicodeScalars)
        var drawnLines: [Line] = []
        for (previous, run) in zip(runs, runs.dropFirst()) {
            // What parts the line from the one before: whole whitespace
            // Characters. A line that meets the one before with no space
            // carries on it: there is no character to draw as the break.
            let gap = previous.drawnRange.upperBound..<previous.scalarRange.upperBound
            guard let start = offsets.utf16Offset(ofScalar: run.scalarRange.lowerBound) else { continue }
            guard !gap.isEmpty else {
                // A guessed quotation keeps its line, on a break of the
                // reader's own; a verse's own line carries on.
                if guessed {
                    drawnLines.append(Line(
                        start: start, replacesJoiningSpace: false, indent: Self.drawnIndent(run.indent),
                        stanzaBreak: run.stanzaBreak, insertsBreak: true
                    ))
                }
                continue
            }
            // Its last code point is a Character of its own and one UTF-16
            // unit, as whitespace is: drawn as "\n" it keeps every count.
            // Not where it is "\n" already, nor after a "\r", which would
            // join it into one Character "\r\n" and ends the paragraph
            // already; nor where it is more than one unit.
            let last = scalars[gap.upperBound - 1]
            let afterReturn = gap.count > 1 && scalars[gap.upperBound - 2] == "\r"
            drawnLines.append(Line(
                start: start,
                replacesJoiningSpace: last != "\n" && !afterReturn && last.utf16.count == 1,
                indent: Self.drawnIndent(run.indent),
                stanzaBreak: run.stanzaBreak
            ))
        }
        let first = runs.first
        // A guessed verse begins its own line, as it always has.
        beginsLine = guessed || (first?.beginsLine ?? false)
        self.indent = beginsLine ? Self.drawnIndent(first?.indent ?? 0) : 0
        // The first run's own: core gives it the stanza break of a first
        // line at offset 0 as well as the verse's (found by Codex).
        self.stanzaBreak = first?.stanzaBreak ?? stanzaBreak
        self.lines = drawnLines
        // A guessed verse ends as a poetry verse did: its own paragraph.
        endsInPoetryLine = guessed || ((drawnLines.last?.indent ?? (beginsLine ? self.indent : 0)) > 0)
        markers = runs.flatMap(\.marks).compactMap { mark in
            guard let location = offsets.utf16Offset(ofScalar: mark.offset) else { return nil }
            return Marker(kind: mark.kind, location: location, index: mark.index)
        }
        self.crossReferenceLabels = crossReferenceLabels
    }

    /// Where `verse`'s lines begin and end, for carrying a paragraph on
    /// through it (`ReaderParagraphPlanner`): nil where it has no lines of
    /// its own that break inside it, as the phone has none for it, when it
    /// is a verse of poetry or of prose as a whole. A guessed quotation is
    /// not lines of its own.
    public static func carryOn(of verse: LampVerse) -> (beginsLine: Bool, endsInPoetryLine: Bool)? {
        guard let poetry = verse.poetry, poetry.lines != nil else { return nil }
        let layout = ReaderVerseLayout(offsets: LampVerseOffsets(verse.text), poetry: poetry)
        guard !layout.lines.isEmpty else { return nil }
        return (layout.beginsLine, layout.endsInPoetryLine)
    }

    /// The lines a guessed quotation makes, in code points: the quotation
    /// at the verse's indent (at least 1), and the words after it, past the
    /// space after it, flush. Nil where it makes no line inside the verse.
    private static func lines(guessedFrom range: ReaderTextRange, in offsets: LampVerseOffsets, indent: Int) -> [LampVerseLine]? {
        guard let start = offsets.scalarOffset(ofCharacter: range.startOffset), start > 0 else { return nil }
        var lines = [LampVerseLine(offset: start, indent: max(indent, 1))]
        let characters = Array(offsets.text)
        var after = range.endOffset
        while after < characters.count, characters[after].isWhitespace { after += 1 }
        if after > range.endOffset, after < characters.count, let closing = offsets.scalarOffset(ofCharacter: after) {
            lines.append(LampVerseLine(offset: closing, indent: 0))
        }
        return lines
    }

    /// Where a UTF-16 offset into the verse's text stands once the breaks the
    /// reader puts in (`Line.insertsBreak`) are in: past each one before it.
    /// A marker at a line's start stays ahead of that line's break, on the
    /// line before.
    func drawnLocation(of location: Int) -> Int {
        location + lines.filter { $0.insertsBreak && $0.start < location }.count
    }

    /// The markers to put into the verse's text, furthest first
    /// (`LampReaderFootnoteMarks.insert`), each with its kind, its stored
    /// index, its place in the order drawn and what it shows. `base` is
    /// where the verse's text starts in the text they go into.
    public func insertions(base: Int = 0) -> [LampReaderFootnoteMarks.Insertion] {
        var footnoteNumber = 0
        return markers.enumerated()
            .map { order, marker in
                let label: String
                switch marker.kind {
                case .footnote:
                    footnoteNumber += 1
                    label = String(footnoteNumber)
                case .crossReference:
                    label = self.label(ofCrossReference: marker.index)
                }
                return LampReaderFootnoteMarks.Insertion(
                    location: base + drawnLocation(of: marker.location), kind: marker.kind, index: marker.index,
                    order: order, label: label
                )
            }
            // At one place, the later marker first, so the earlier, put in
            // after it at the same place, stands before it: 1 2 a.
            .sorted { ($0.location, $0.order) > ($1.location, $1.order) }
    }

    /// A line's paragraph style: `base`'s, set in `indent` steps, a wrapped
    /// line a step further (none for a flush line), never past
    /// `deepestIndent`; a stanza's line with room above it.
    public static func paragraphStyle(indent: Int, stanzaBreak: Bool, base: NSParagraphStyle) -> NSParagraphStyle {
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
    public func draw(into body: NSMutableAttributedString, base: NSParagraphStyle) {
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
    public static func settleParagraphs(in text: NSMutableAttributedString) {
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
