import AppKit
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

/// The translation reader's verse text as it is drawn: a verse's number, its
/// words styled by its tags and the reader's highlights, laid out by its
/// lines (`ReaderVerseLayout`), its notes' numerals in among them. What
/// `TranslationReaderView` puts in each of its text views, built here from
/// what the reader is set to, so the measurement and tests build the same
/// text the reader does (`TranslationReaderMeasurementTests`).
@MainActor
struct ReaderVerseText {
    var fontSize: CGFloat
    var lineSpacing: CGFloat
    var typeface: ProseTypeface
    /// The verse the study tools are on: its number darkens.
    var selectedVerse: Int?
    /// A verse's highlights in the column it is drawn in: a companion's own,
    /// or nil's, the translation being read's.
    var highlights: (_ verse: Int, _ companionID: String?) -> [LampVerseHighlight]
    /// What a verse's translation prints beside it, by companion as above.
    var apparatus: (_ verse: LampVerse, _ companionID: String?) -> LampVerseApparatus?
    /// Whether cross-references' markers are drawn (the reader's
    /// Cross-Reference Markers setting). Footnotes' always are.
    var showsCrossReferences = true

    /// Verses run together, each its number and its words, a space between
    /// them, and where each verse's characters are: what one text view of
    /// the reader holds. Each verse's lines are its own paragraphs, settled
    /// once the run is whole.
    func verses(_ verses: [LampVerse], column: ReaderVerseColumn = .reading) -> (text: NSMutableAttributedString, ranges: [NSRange]) {
        let result = NSMutableAttributedString(string: "")
        var ranges: [NSRange] = []
        for (index, verse) in verses.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: " ", attributes: bodyTextAttributes()))
            }
            let start = result.length
            result.append(verseMarkerText(for: verse))
            result.append(verseBodyText(for: verse, column: column))
            ranges.append(NSRange(location: start, length: result.length - start))
        }
        ReaderVerseLayout.settleParagraphs(in: result)
        return (result, ranges)
    }

    /// A verse's number, raised, and the space after it.
    func verseMarkerText(for verse: LampVerse) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        let verseURL = Self.verseURL(reference: verse.id)
        let isSelected = selectedVerse == verse.id

        // The selected verse is marked by a bar in the margin; its number only
        // darkens, to show where in a shared line the verse begins. Nothing
        // inside scripture takes the accent, where a red numeral next to
        // red-letter text reads as part of the words of Christ. A verse's notes
        // are marked in the margin too.
        //
        // Set in the system's sans rather than the reader's serif: at a
        // numeral's size the serif's thin strokes broke up, and a sans figure
        // is what the eye picks out scanning down for a verse. Tabular figures,
        // so 18 and 19 take the same room.
        var numberAttributes = markerTextAttributes(
            size: max(fontSize * 0.7, 11.5),
            weight: .semibold,
            color: isSelected ? .labelColor : .lampVerseNumber,
            baselineOffset: max(fontSize * 0.3, 4),
            apparatus: true
        )
        numberAttributes[.link] = verseURL
        numberAttributes[ReaderTextMarks.verse] = NSNumber(value: verse.id)
        numberAttributes[ReaderTextMarks.apparatus] = true
        result.append(NSAttributedString(
            string: verse.number.formatted(),
            attributes: numberAttributes
        ))

        var spaceAttributes = bodyTextAttributes()
        spaceAttributes[ReaderTextMarks.verse] = NSNumber(value: verse.id)
        result.append(NSAttributedString(string: " ", attributes: spaceAttributes))
        return result
    }

    /// A verse's words, each character marked with the verse it belongs to,
    /// so text selected in the reader can say where it is from: drawn by its
    /// lines, its notes' numerals in among them.
    func verseBodyText(
        for verse: LampVerse,
        column: ReaderVerseColumn = .reading
    ) -> NSAttributedString {
        let body = NSMutableAttributedString(attributedString: styledText(for: verse, column: column))
        let offsets = LampVerseOffsets(verse.text)
        let layout = verseLayout(for: verse, companionID: column.companionID, offsets: offsets)
        if let base = bodyTextAttributes()[.paragraphStyle] as? NSParagraphStyle {
            layout.draw(into: body, base: base)
        }
        markingNotes(in: body, of: verse, layout: layout, companionID: column.companionID)
        let whole = NSRange(location: 0, length: body.length)
        body.addAttribute(ReaderTextMarks.verse, value: NSNumber(value: verse.id), range: whole)
        // Where these words begin in the verse, for highlighting them in place.
        body.addAttribute(ReaderHighlightMarks.offset, value: NSNumber(value: 0), range: whole)
        if let companionID = column.companionID {
            body.addAttribute(ReaderTextMarks.translation, value: companionID, range: whole)
        }
        return body
    }

    /// A verse laid out by its lines with its notes' marks, the reading's or
    /// a companion's (`ReaderVerseLayout`).
    func verseLayout(
        for verse: LampVerse, companionID: String?, offsets: LampVerseOffsets? = nil
    ) -> ReaderVerseLayout {
        ReaderVerseLayout(
            verse: verse, apparatus: apparatus(verse, companionID),
            showsCrossReferences: showsCrossReferences, offsets: offsets
        )
    }

    /// Puts each of the verse's markers in its text where its layout places
    /// it: a translator's note's numeral, a cross-reference's letter.
    ///
    /// Done to the drawn text rather than inside `styledText`: every offset
    /// the verse carries — its highlights, its red letter, its lines — counts
    /// into the text the translation wrote, and a marker put among them
    /// earlier would move the ones after it. Inserted from the back for the
    /// same reason.
    func markingNotes(
        in result: NSMutableAttributedString,
        of verse: LampVerse,
        layout: ReaderVerseLayout,
        companionID: String? = nil
    ) {
        let insertions = layout.insertions()
        guard !insertions.isEmpty else { return }
        let size = max(fontSize * 0.64, 11)
        // Markers at one place share their first one's link, each naming
        // its own (ReaderTextMarks.noteLink), so CoreText keeps them in
        // one bidi run with the word they follow (record 0107).
        let leads = LampReaderFootnoteMarks.groupLeads(insertions)
        LampReaderFootnoteMarks.insert(insertions, into: result) { insertion, followed in
            var attributes = markerAttributes(for: insertion.kind, size: size)
            let own = Self.noteURL(insertion, verse: verse.id, companionID: companionID)
            if let lead = leads[insertion.order] {
                attributes[.link] = Self.noteURL(lead, verse: verse.id, companionID: companionID)
                attributes[ReaderTextMarks.noteLink] = own
            } else {
                attributes[.link] = own
            }
            attributes[ReaderTextMarks.apparatus] = true
            // Another marker after it at this place: set apart by a figure
            // space after its last character, as wide as the phone's kern,
            // so 1 2 read as two numbers, not 12, 10 stays 10, and in a
            // Hebrew verse 1 stands right of 2 (LampReaderFootnoteMarks.separator).
            return LampReaderFootnoteMarks.label(
                insertion.label, attributes: attributes, gap: followed ? size * 0.35 : nil
            )
        }
    }

    /// A marker's look: a footnote's numeral raised in the link colour, as
    /// it opens the note; a cross-reference's label raised, italic, in the
    /// secondary colour, quieter than the words, as the phone sets it.
    func markerAttributes(for kind: LampVerseLayout.Mark.Kind, size: CGFloat) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .footnote:
            return markerTextAttributes(
                size: size, weight: .bold, color: .lampLink,
                baselineOffset: max(fontSize * 0.32, 5), apparatus: true
            )
        case .crossReference:
            var attributes = markerTextAttributes(
                size: size, weight: .regular, color: .secondaryLabelColor,
                baselineOffset: max(fontSize * 0.32, 5)
            )
            attributes[.font] = readerFont(size: size, traits: .italicFontMask)
            return attributes
        }
    }

    /// A marker's link, naming the companion its note belongs to.
    static func noteURL(_ insertion: LampReaderFootnoteMarks.Insertion, verse: Int, companionID: String?) -> URL? {
        ReaderNoteLink(verse: verse, kind: insertion.kind, index: insertion.index, companionID: companionID).url
    }

    static func verseURL(reference: Int) -> URL? {
        URL(string: "lamp-bible-verse://\(reference)")
    }

    /// A verse's words styled by its tags and its column's highlights.
    func styledText(for verse: LampVerse, column: ReaderVerseColumn = .reading) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: verse.text,
            attributes: bodyTextAttributes()
        )

        // `index(startIndex, offsetBy:)` walks the string from the front every
        // time it is asked, and a densely tagged verse asks once per annotation
        // per pass. Counted once up front, each of those is a lookup.
        //
        // Two kinds of offset arrive here and they are not the same unit. A
        // **tag** addresses its verse by code point, as every annotation in
        // Lamp does. A **highlight** is the reader's own, made by this app and
        // counted in `Character`s. Measuring either by the other's unit moves
        // it: a pointed Hebrew word is seven code points and four Characters,
        // so tagged ranges were being thrown away as out of bounds and the
        // words under them lost their lookup.
        let offsets = LampVerseOffsets(verse.text)
        // In code points, moved there from a Bible imported while core still
        // counted Characters, as its tags' own words show (0090).
        let annotations = LampVerseOffsetUnits.inCodePoints(verse.annotations, in: offsets)

        /// A tag's range: code points, which is what its offsets count,
        /// widened to the whole Characters it touches.
        func taggedRange(from startOffset: Int, to endOffset: Int) -> NSRange? {
            guard startOffset >= 0, endOffset > startOffset else { return nil }
            return offsets.utf16Range(fromScalar: startOffset, to: endOffset)
        }

        /// A highlight's range: `Character`s, which is what the reader's own
        /// marks were made in.
        func attributedRange(from startOffset: Int, to endOffset: Int) -> NSRange? {
            guard startOffset >= 0, endOffset > startOffset else { return nil }
            return offsets.utf16Range(fromCharacter: startOffset, to: endOffset)
        }

        for annotation in annotations {
            guard let range = taggedRange(
                from: annotation.startOffset,
                to: annotation.endOffset
            ) else { continue }

            switch annotation.kind {
            case "red-letter":
                result.addAttribute(
                    .foregroundColor,
                    value: NSColor.lampWordsOfChrist,
                    range: range
                )
            case "added", "selah":
                result.addAttribute(
                    .font,
                    value: readerFont(size: fontSize, traits: .italicFontMask),
                    range: range
                )
            case "divine-name":
                result.addAttribute(
                    .font,
                    value: readerFont(size: fontSize, weight: .semibold),
                    range: range
                )
            case "variant":
                result.addAttribute(
                    .underlineStyle,
                    value: NSUnderlineStyle.single.rawValue,
                    range: range
                )
            default:
                break
            }
        }

        // The words of Jesus as they are drawn: whole Characters.
        let redLetters = annotations
            .filter { $0.kind == "red-letter" && $0.endOffset > $0.startOffset }
            .compactMap { offsets.wholeCharacters(fromScalar: $0.startOffset, to: $0.endOffset) }
        // Cut at every edge of every widened Strong's tag, each piece looked
        // up by the keys of every tag covering it: one rule for tags that
        // widen onto one word and for tags that share only a Character.
        for (scalars, covering, wordScalars) in offsets.strongsSegments(annotations) {
            let keys = StrongsKey.readerLookupKeys(covering.compactMap(\.strongs))
            // The word cut from the text being styled, by the UTF-16 range
            // `offsets` looks up: never a walk of the verse from its start.
            guard !keys.isEmpty,
                  let wordRange = taggedRange(from: wordScalars.lowerBound, to: wordScalars.upperBound),
                  case let word = result.mutableString.substring(with: wordRange),
                  let lookup = LexiconLookupLink(
                      keys: keys, reference: verse.id, word: word,
                      subKeys: LexiconLookupLink.subKeys(for: keys, in: covering)
                  ),
                  let route = lookup.url?.absoluteString,
                  let range = taggedRange(
                      from: scalars.lowerBound,
                      to: scalars.upperBound
                  ) else { continue }
            // Lexicon mappings are Lamp-owned hit-test metadata, not native
            // links. A normal `.link` leaks the routing URL in hover UI and
            // changes AppKit's right-click selection behavior.
            result.addAttribute(ReaderLookupMarks.link, value: route, range: range)
            let overlapsRedLetter = redLetters.contains { $0.overlaps(scalars) }
            if !overlapsRedLetter {
                result.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range)
            }
        }

        // Each column its own translation's: offsets made in one translation
        // would colour the wrong words of another.
        let highlights = self.highlights(verse.id, column.companionID)
        for highlight in highlights {
            let startOffset = min(max(highlight.startOffset, 0), offsets.characterCount)
            let endOffset = min(max(highlight.endOffset, startOffset), offsets.characterCount)
            guard let range = attributedRange(from: startOffset, to: endOffset) else { continue }
            let color = readerColor(hex: highlight.color ?? "FFCC00") ?? .systemYellow
            switch highlight.style {
            case .highlight:
                result.addAttribute(
                    .backgroundColor,
                    value: ReaderHighlightGrounds.ground(for: color),
                    range: range
                )
            // Thick: at the reader's size a single line read as faint, and a
            // dotted one as a link.
            case .underlineSolid:
                result.addAttributes([
                    .underlineStyle: NSUnderlineStyle.thick.rawValue,
                    .underlineColor: color,
                ], range: range)
            case .underlineDashed:
                result.addAttributes([
                    .underlineStyle: NSUnderlineStyle.thick
                        .union(.patternDash).rawValue,
                    .underlineColor: color,
                ], range: range)
            case .underlineDotted:
                result.addAttributes([
                    .underlineStyle: NSUnderlineStyle.thick
                        .union(.patternDot).rawValue,
                    .underlineColor: color,
                ], range: range)
            }
        }

        return result
    }

    func bodyTextAttributes() -> [NSAttributedString.Key: Any] {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        return [
            .font: readerFont(size: fontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle,
        ]
    }

    /// `apparatus` sets the mark in the system sans with tabular figures, for
    /// the numbers and letters set in among scripture rather than the words.
    func markerTextAttributes(
        size: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        baselineOffset: CGFloat,
        apparatus: Bool = false
    ) -> [NSAttributedString.Key: Any] {
        var result = bodyTextAttributes()
        result[.font] = apparatus
            ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : readerFont(size: size, weight: weight)
        result[.foregroundColor] = color
        result[.baselineOffset] = baselineOffset
        return result
    }

    func readerFont(
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        traits: NSFontTraitMask = []
    ) -> NSFont {
        let key = ReaderFonts.Key(size: size, weight: weight.rawValue, traits: traits.rawValue, serif: typeface == .serif)
        if let font = ReaderFonts.made[key] { return font }
        let systemFont = NSFont.systemFont(ofSize: size, weight: weight)
        let designedFont: NSFont
        if typeface == .serif,
           let descriptor = systemFont.fontDescriptor.withDesign(.serif),
           let font = NSFont(descriptor: descriptor, size: size) {
            designedFont = font
        } else {
            designedFont = systemFont
        }
        let font = traits.isEmpty ? designedFont : NSFontManager.shared.convert(designedFont, toHaveTrait: traits)
        ReaderFonts.made[key] = font
        return font
    }

    func readerColor(hex value: String) -> NSColor? {
        let normalized = value
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count == 6 || normalized.count == 8,
              let raw = UInt64(normalized, radix: 16) else { return nil }
        let includesAlpha = normalized.count == 8
        let red = CGFloat((raw >> (includesAlpha ? 24 : 16)) & 0xFF) / 255
        let green = CGFloat((raw >> (includesAlpha ? 16 : 8)) & 0xFF) / 255
        let blue = CGFloat((raw >> (includesAlpha ? 8 : 0)) & 0xFF) / 255
        let alpha = includesAlpha ? CGFloat(raw & 0xFF) / 255 : 1
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

/// A translator's note as the reader draws it: its words resolved as core
/// resolves a book's (`LampVerseFootnote.resolvedContent`), italic, bold,
/// small capitals, its passages and its links, styled as the book reader
/// styles them, read as a translation's (`LampTranslationNoteText`).
enum ReaderFootnoteStyling {
    /// `footnote` styled, a link opening only where `opens` says its place
    /// can be opened: elsewhere its words are kept, plain, as the phone draws
    /// a link to a module not installed.
    static func styled(
        _ footnote: LampVerseFootnote, translationID: String, opens: (LampApplicationLink) -> Bool
    ) -> AttributedString {
        var resolved = footnote.resolvedContent
        var closed: [Range<AttributedString.Index>] = []
        for run in resolved.runs {
            guard let target = run.bookLinkTarget else { continue }
            guard let link = link(of: target, translationID: translationID), opens(link) else {
                closed.append(run.range)
                continue
            }
        }
        for range in closed {
            resolved[range].bookLinkTarget = nil
            resolved[range].link = nil
        }
        return BookReaderTextStyling.styled(
            resolved, moduleID: translationID, containingKind: LampTranslationNoteText.containingKind
        )
    }

    /// The place a link in a translation's note names; nil for none.
    static func link(of target: LampLinkTarget, translationID: String) -> LampApplicationLink? {
        LampApplicationLink(
            target: target, containingKind: LampTranslationNoteText.containingKind, containingModuleID: translationID
        )
    }

    /// Which of `links` open a place: a book's only where the book still has
    /// the section, by the book reader's own lookup, as a commentary's link
    /// to a book is opened (`CommentaryBookLink.opens`); a commentary's only
    /// where `commentary` finds its place. Any other is left plain.
    @MainActor
    static func opening(
        _ links: [LampApplicationLink], bookIDs: [String],
        sections: (_ moduleID: String) async throws -> [LampBookSection],
        commentary: (LampApplicationLink) async -> Bool
    ) async -> [LampApplicationLink] {
        var opens: [LampApplicationLink] = []
        for link in links {
            switch link {
            case .book:
                if await CommentaryBookLink.opens(link, bookIDs: bookIDs, sections: sections) { opens.append(link) }
            case .commentaryPassage, .commentaryFrontMatter:
                if await commentary(link) { opens.append(link) }
            default:
                break
            }
        }
        return opens
    }

    /// The places `footnote`'s links name.
    static func links(in footnote: LampVerseFootnote, translationID: String) -> [LampApplicationLink] {
        footnote.resolvedContent.runs.compactMap { run in
            run.bookLinkTarget.flatMap { link(of: $0, translationID: translationID) }
        }
    }

    /// A passage a note cites, previewed in the translation whose note it
    /// is, unmapped: a companion's note names its passages in the
    /// companion's numbering.
    static func preview(
        _ scripture: ScriptureAnnotationLink, translationID: String
    ) -> (link: LampScriptureLink, translationID: String) {
        (LampScriptureLink(startReference: scripture.startReference, endReference: scripture.endReference), translationID)
    }
}

/// How the reader sets a translation's heading, by its kind, as the phone
/// sets it (the owner's decision 5): every kind in the grey of the book's
/// name over each chapter, so none competes with the text.
///
/// - section: as the Mac set every heading, by `level`: the first level
///   bold and a touch larger than the text, the second semibold and a
///   touch smaller.
/// - division (a book of the Psalms): larger, centred, in small capitals,
///   with more room above and below.
/// - superscription (a psalm's title): italic at the text's size.
/// - acrostic (Psalm 119's letters): small capitals, semibold.
/// - speaker (the Song of Songs): small capitals, a little smaller.
/// - note (an editors' note): small.
///
/// A title, a speaker and a note belong to the verse below them, so they
/// sit closer to it than a section does. A kind this build does not know is
/// a section (core's `LampHeadingKind`).
struct ReaderHeadingStyle: Equatable {
    var size: CGFloat
    var weight: NSFont.Weight
    var italic = false
    var smallCaps = false
    var centred = false
    /// Above the heading, where it does not open the chapter.
    var spaceAbove: CGFloat
    /// Below it, before the text or the next heading.
    var spaceBelow: CGFloat = ReaderTextInset.belowHeading

    static func style(for heading: LampHeading, fontSize: CGFloat) -> ReaderHeadingStyle {
        let sectionAbove: CGFloat = heading.level == 1 ? 34 : 28
        switch heading.kind {
        case .section:
            return ReaderHeadingStyle(
                size: heading.level == 1 ? max(fontSize * 1.1, 17) : max(fontSize * 0.9, 15),
                weight: heading.level == 1 ? .bold : .semibold,
                spaceAbove: sectionAbove
            )
        case .division:
            return ReaderHeadingStyle(
                size: max(fontSize * 1.2, 18), weight: .semibold, smallCaps: true, centred: true,
                spaceAbove: 34 * 1.5, spaceBelow: ReaderTextInset.belowHeading + fontSize * 0.3
            )
        case .superscription:
            return ReaderHeadingStyle(size: fontSize, weight: .regular, italic: true, spaceAbove: 12)
        case .acrostic:
            return ReaderHeadingStyle(size: max(fontSize * 0.95, 14), weight: .semibold, smallCaps: true, spaceAbove: 28)
        case .speaker:
            return ReaderHeadingStyle(size: max(fontSize * 0.9, 13), weight: .regular, smallCaps: true, spaceAbove: 12)
        case .note:
            return ReaderHeadingStyle(size: max(fontSize * 0.85, 12), weight: .regular, spaceAbove: 12)
        }
    }

    /// A chapter's headings by the verse they stand before, each verse's in
    /// the order the chapter gives them: `level`, then as stored, which is
    /// what orders headings before one verse whatever their kinds.
    static func byVerse(_ headings: [LampHeading]) -> [Int: [LampHeading]] {
        Dictionary(grouping: headings, by: \.beforeVerse)
    }

    /// The SwiftUI font.
    var font: Font {
        var font = Font.system(size: size, weight: Font.Weight(weight))
        if italic { font = font.italic() }
        if smallCaps { font = font.lowercaseSmallCaps().uppercaseSmallCaps() }
        return font
    }
}

private extension Font.Weight {
    init(_ weight: NSFont.Weight) {
        switch weight {
        case .bold: self = .bold
        case .semibold: self = .semibold
        case .medium: self = .medium
        default: self = .regular
        }
    }
}
