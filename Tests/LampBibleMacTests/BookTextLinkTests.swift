import AppKit
import CoreText
import Foundation
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// What clicking a book's text does — the URL the styler puts on each run
/// and what the reader reads back from it — and the small capitals drawn on
/// the main thread in the reader's font.
struct BookTextLinkTests {
    @Test func printedMarkersOverrideNumbersAndBullets() {
        #expect(BookListMarker.text(label: "1.2.", numbered: true, index: 2) == "1.2.")
        #expect(BookListMarker.text(label: "(a)", numbered: false, index: 0) == "(a)")
        #expect(BookListMarker.text(label: nil, numbered: true, index: 2) == "3.")
        #expect(BookListMarker.text(label: nil, numbered: false, index: 0) == "•")
    }

    @MainActor @Test func superscriptsUseTheCaptionOrReaderNoteSize() {
        let paragraph = BookTextFont(size: 17, design: .serif)
        var exponent = AttributedString("2")
        exponent.bookSuperscript = true
        let styles: [(Font?, NSFont.TextStyle)] = [(.caption, .caption1), (.callout, .callout), (nil, .body)]
        for (font, style) in styles {
            let base = NSFont.preferredFont(forTextStyle: style).pointSize
            let inherited = font == nil ? EnvironmentValues().bookTextFont : paragraph
            let drawn = BookInlineText.drawingSuperscripts(exponent, in: inherited, font: font)
            #expect(drawn[BookInlineText.SwiftUIFont.self] == Font.system(size: base * 0.68, weight: .regular, design: .default))
            #expect(drawn.baselineOffset == (base * 0.36).rounded())
        }
        #expect(paragraph.resolved(for: paragraph.font()).font() == paragraph.font())
    }

    @MainActor @Test func superscriptsKeepTheReadersFontAndEmphasis() throws {
        let style = BookTextFont(size: 20, weight: .semibold, design: .serif)
        var text = AttributedString("x2")
        let exponent = try #require(text.range(of: "2"))
        text[exponent].inlinePresentationIntent = .emphasized
        #expect(BookInlineText.drawingSuperscripts(text, in: style) == text)
        text[exponent].bookSuperscript = true
        let drawn = BookInlineText.drawingSuperscripts(text, in: style)
        let expected = Font.system(size: 20 * 0.68, weight: .semibold, design: .serif).italic()
        #expect(drawn[exponent][BookInlineText.SwiftUIFont.self] == expected)
        #expect(drawn[exponent].baselineOffset == 7)
    }

    /// Characters a declared module ID may hold that a query would otherwise
    /// read as another parameter, a space or an escape.
    private static let awkwardModule = "My Book & Co 100% = +1"

    // MARK: - The URL round trip

    @Test func everyLinkKindReadsBackAsWritten() throws {
        let book = LampApplicationLink.book(moduleID: Self.awkwardModule, sectionID: "ch 2&3", anchor: "fig%2")
        let passage = try #require(ScriptureAnnotationLink(startReference: 1_001_003, endReference: 1_001_005))
        let web = try #require(URL(string: "https://example.com/a?b=1&c=%20d+e"))
        let links: [BookTextLink] = [
            .passage(passage),
            .footnote(id: "fn & 50% = +"),
            .place(book, web: nil),
            .place(book, web: web),
        ]
        for link in links {
            let url = try #require(link.url, "\(link) has no URL")
            #expect(BookTextLink(url: url) == link, "\(url)")
        }
    }

    @Test func passageAndFootnoteKeepTodaysAddresses() throws {
        let passage = try #require(ScriptureAnnotationLink(startReference: 1_001_003))
        #expect(BookTextLink.passage(passage).url == passage.url)
        #expect(BookTextLink.footnote(id: "f1").url?.absoluteString == "lamp-book://footnote?id=f1")
    }

    @Test func aPlaceLinkNamingNoPlaceIsNotRead() throws {
        // A book's own web link could spell a reader address; only a place
        // reads back as one.
        let verse = try #require(URL(string: "lampbible://verse/1001001"))
        let encoded = try #require(
            verse.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        )
        #expect(BookTextLink(url: try #require(URL(string: "lamp-book://place?to=\(encoded)"))) == nil)
    }

    /// The note link an earlier build wrote is no link now: a click on one
    /// left in a page falls to the system, which has nothing for it.
    @Test func aNoteLinkIsNotRead() throws {
        let note = try #require(LampApplicationLink.commentaryPassage(
            moduleID: "NIC", reference: 1_001_001, endReference: nil, suffix: nil, unit: nil, anchor: nil
        ).placeURL)
        let place = try #require(note.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let url = try #require(URL(string: "lamp-book://note?place=\(place)&sv=1001003&ev=1001005"))
        #expect(BookTextLink(url: url) == nil)
    }

    // MARK: - Following a link

    /// A place in another book is still being looked up when the reader
    /// clicks a citation, a footnote or a web link: that click overtakes the
    /// lookup, which then neither switches books nor opens its web address.
    @Test @MainActor func everyNewerLinkOvertakesAPlaceStillLookedUp() throws {
        let passage = try #require(ScriptureAnnotationLink(startReference: 1_001_003))
        let web = try #require(URL(string: "https://example.com/elsewhere"))
        let place = BookTextLink.place(
            .book(moduleID: "NAVE", sectionID: "ch-2", anchor: nil),
            web: web
        )
        let newer: [(String, URL)] = [
            ("a citation", try #require(BookTextLink.passage(passage).url)),
            ("a footnote", try #require(BookTextLink.footnote(id: "f1").url)),
            ("a missing footnote", try #require(BookTextLink.footnote(id: "gone").url)),
            ("a web link", web),
        ]
        for (kind, url) in newer {
            var lookups = BookPlaceLookups()
            var pending: (lookup: BookPlaceLookups.Lookup, otherwise: @MainActor () -> Void)?
            var opened: [URL] = []
            let actions = BookLinkActions(
                open: { _, otherwise in pending = (lookups.begin(), otherwise) },
                followed: { lookups.supersede() }
            )
            func follow(_ url: URL) {
                _ = BookInlineText.follow(
                    url,
                    footnotes: [BookReaderFootnote(id: "f1", content: .plain("A note."))],
                    actions: actions,
                    preview: { _ in },
                    selectFootnote: { _ in },
                    openWeb: { opened.append($0) }
                )
            }
            follow(try #require(place.url))
            let (lookup, otherwise) = try #require(pending, "the place link reached the lookup")
            follow(url)
            // The lookup comes back, having found nothing in NAVE.
            let outcome = lookups.outcome(of: lookup, found: nil)
            #expect(outcome == .superseded, "\(kind) overtakes the lookup")
            if outcome == .otherwise { otherwise() }
            #expect(opened.isEmpty, "\(kind): the older link's address is not opened")
        }
    }

    // MARK: - What the styler puts on a run

    private static func styled(_ content: LampBookAnnotatedText, moduleID: String = awkwardModule) -> AttributedString {
        BookReaderTextStyling.styled(
            LampBookTextResolver.resolve(content, footnoteNumbers: ["f1": 1], containingKind: "book"),
            moduleID: moduleID
        )
    }

    /// The link drawn on the first character of `word` in `text`.
    private static func link(on word: String, in text: AttributedString) throws -> BookTextLink? {
        let range = try #require(text.range(of: word))
        let url = text[range].runs.first?.link
        return url.flatMap(BookTextLink.init(url:))
    }

    @Test func anEntryTargetOpensOnlyInADictionary() throws {
        let target = LampLinkTarget(kind: "dictionary", anchor: "part", entry: "other")
        let content = LampBookAnnotatedText(text: "See", annotations: [
            LampBookAnnotation(type: "link", start: 0, end: 3, data: LampBookAnnotationData(target: target))
        ])
        let styled = BookReaderTextStyling.styled(
            LampBookTextResolver.resolve(content, footnoteNumbers: [:], containingKind: "dictionary"),
            moduleID: "D", containingKind: "dictionary"
        )
        #expect(try Self.link(on: "See", in: styled) == .place(.dictionaryEntry(moduleID: "D", key: "other", anchor: "part"), web: nil))
        #expect(try Self.link(on: "See", in: Self.styled(content)) == nil)
    }

    private static func noteTarget(start: Int = 1_001_001) -> LampLinkTarget {
        LampLinkTarget(kind: "commentary", module: "NIC Gen", startReference: start)
    }

    /// A citation whose annotation names a note links to the note, with its
    /// own preview as the fallback where core's resolver finds no note (the
    /// owner's call, M4, which flipped M3's plain citation). Whatever the
    /// target: with a unit and an anchor, on a psalm's title (verse 0), or
    /// in a commentary that is not installed, which the resolver reads when
    /// clicked; the styler knows none.
    @Test(arguments: [
        LampLinkTarget(kind: "commentary", module: "NIC Gen", startReference: 1_001_001, unit: "gen-1", anchor: "n2"),
        LampLinkTarget(kind: "commentary", module: "NIC Ps", startReference: 19_003_000),
        LampLinkTarget(kind: "commentary", module: "Not Installed", startReference: 1_001_003),
    ])
    func aCitationWithATargetLinksToItsNote(_ target: LampLinkTarget) throws {
        func citation(_ target: LampLinkTarget?) -> AttributedString {
            Self.styled(LampBookAnnotatedText(text: "See Gen 1:3.", annotations: [
                LampBookAnnotation(type: "scripture", start: 4, end: 11, data: LampBookAnnotationData(
                    startReference: 1_001_003, endReference: 1_001_005, target: target
                )),
            ]))
        }
        let with = citation(target), without = citation(nil)
        // The target reached the styler: core read it as a note's.
        let range = try #require(with.range(of: "Gen"))
        #expect(with[range].runs.first?.bookScriptureTarget == target)
        let passage = try #require(ScriptureAnnotationLink(startReference: 1_001_003, endReference: 1_001_005))
        #expect(try Self.link(on: "Gen", in: without) == .passage(passage))
        let note = try #require(LampApplicationLink(target: target, containingKind: "book", containingModuleID: "B"))
        #expect(try Self.link(on: "Gen", in: with) == .place(note, web: BookTextLink.passage(passage).url))
    }

    /// A link to a commentary's passage or front matter is a place, read by
    /// core's resolver when clicked, with its web address to fall back to
    /// (M4, which flipped M3's address alone).
    @Test(arguments: [
        LampLinkTarget(kind: "commentary", module: "NIC Gen", startReference: 1_001_001, unit: "gen-1"),
        LampLinkTarget(kind: "commentary", module: "NIC Gen", book: 1, section: "intro", anchor: "a1"),
    ])
    func aLinkToACommentaryIsAPlace(_ target: LampLinkTarget) throws {
        let place = try #require(LampApplicationLink(target: target, containingKind: "book", containingModuleID: "B"))
        #expect(place.placeURL != nil)
        func link(url: String?) throws -> URL? {
            let text = Self.styled(LampBookAnnotatedText(text: "See the note.", annotations: [
                LampBookAnnotation(type: "link", start: 8, end: 12, data: LampBookAnnotationData(
                    url: url, target: target
                )),
            ]))
            let range = try #require(text.range(of: "note"))
            #expect(text[range].runs.first?.bookLinkTarget == target)
            return text[range].runs.first?.link
        }
        let web = try #require(URL(string: "https://example.com/nic?x=1&y=2"))
        #expect(try link(url: web.absoluteString) == BookTextLink.place(place, web: web).url)
        #expect(try link(url: nil) == BookTextLink.place(place, web: nil).url)
    }

    /// A see-note citation in a book opens its note where the resolver finds
    /// it, and else its own preview; a link to a commentary falls back to
    /// its web address. Through the text's one follow, as a click reaches it.
    @Test @MainActor func aSeeNoteCitationFallsBackToItsPreview() throws {
        let passage = try #require(ScriptureAnnotationLink(startReference: 1_001_003))
        let note = LampApplicationLink.commentaryPassage(
            moduleID: "NIC Gen", reference: 1_001_003, endReference: nil, suffix: nil, unit: nil, anchor: nil
        )
        let web = try #require(URL(string: "https://example.com/n"))
        var opened: [LampApplicationLink] = []
        var previewed: [ScriptureAnnotationLink] = []
        var webs: [URL] = []
        var actions = BookLinkActions()
        actions.open = { link, otherwise in
            opened.append(link)
            otherwise()
        }
        for url in [BookTextLink.place(note, web: BookTextLink.passage(passage).url).url, BookTextLink.place(note, web: web).url] {
            _ = BookInlineText.follow(
                try #require(url), footnotes: [], actions: actions,
                preview: { previewed.append($0) }, selectFootnote: { _ in }, openWeb: { webs.append($0) }
            )
        }
        #expect(opened == [note, note])
        #expect(previewed == [passage])
        #expect(webs == [web])
    }

    @Test func aCitationWithoutANoteOpensItsPassageAsBefore() throws {
        let text = Self.styled(LampBookAnnotatedText(text: "See Gen 1:3.", annotations: [
            LampBookAnnotation(type: "scripture", start: 4, end: 11, data: LampBookAnnotationData(
                startReference: 1_001_003
            )),
        ]))
        let passage = try #require(ScriptureAnnotationLink(startReference: 1_001_003))
        #expect(try Self.link(on: "Gen", in: text) == .passage(passage))
    }

    @Test func aLinkWithOnlyATargetIsClickable() throws {
        let text = Self.styled(LampBookAnnotatedText(text: "See the map.", annotations: [
            LampBookAnnotation(type: "link", start: 8, end: 11, data: LampBookAnnotationData(
                target: LampLinkTarget(section: "maps", anchor: "fig-2")
            )),
        ]))
        #expect(try Self.link(on: "map", in: text) == .place(
            .book(moduleID: Self.awkwardModule, sectionID: "maps", anchor: "fig-2"), web: nil
        ))
    }

    @Test func aLinkWithAnAddressAndATargetCarriesBoth() throws {
        let text = Self.styled(LampBookAnnotatedText(text: "See the map.", annotations: [
            LampBookAnnotation(type: "link", start: 8, end: 11, data: LampBookAnnotationData(
                url: "https://example.com/map?x=1&y=2",
                target: LampLinkTarget(section: "maps")
            )),
        ]))
        #expect(try Self.link(on: "map", in: text) == .place(
            .book(moduleID: Self.awkwardModule, sectionID: "maps", anchor: nil),
            web: URL(string: "https://example.com/map?x=1&y=2")
        ))
    }

    /// A commentary's text follows the commentary's one link policy
    /// (`CommentaryLink`), wherever it is drawn: a link to a place is that
    /// place, as the pane writes it, carrying its web address to fall back
    /// to (M4); a note wins over a citation, and a citation is a passage.
    @Test func aCommentarysLinksFollowItsPolicy() throws {
        let content = LampBookAnnotatedText(text: "See the note and the map.", annotations: [
            LampBookAnnotation(type: "link", start: 8, end: 12, data: LampBookAnnotationData(
                url: "https://example.com/note", target: LampLinkTarget(startReference: 1_001_001)
            )),
            LampBookAnnotation(type: "link", start: 21, end: 24, data: LampBookAnnotationData(
                target: LampLinkTarget(kind: "book", module: "Atlas", section: "maps")
            )),
        ])
        let text = BookReaderTextStyling.styled(
            LampBookTextResolver.resolve(content, footnoteNumbers: [:], containingKind: "commentary"),
            moduleID: "ESVSB", containingKind: "commentary"
        )
        // A place, with its address to fall back to; one with none still
        // a place (M4, which flipped M3's plain words).
        let note = try #require(text.range(of: "note"))
        #expect(text[note].runs.first?.link == BookTextLink.place(
            .commentaryPassage(moduleID: "ESVSB", reference: 1_001_001, endReference: nil, suffix: nil, unit: nil, anchor: nil),
            web: URL(string: "https://example.com/note")
        ).url)
        let map = try #require(text.range(of: "map"))
        #expect(text[map].runs.first?.link == BookTextLink.place(.book(moduleID: "Atlas", sectionID: "maps", anchor: nil), web: nil).url)
        let passage = LampBookPassage(start: 1_002_008)
        #expect(BookTextLink.url(passage: passage, footnote: nil, linkTarget: nil, web: nil, moduleID: "ESVSB", containingKind: "commentary")
            == ScriptureAnnotationLink(startReference: 1_002_008, endReference: nil).flatMap { BookTextLink.passage($0).url })
        #expect(BookTextLink.url(
            passage: passage, footnote: LampBookFootnoteMark(id: "n1", number: 1, isMarker: false),
            linkTarget: nil, web: nil, moduleID: "ESVSB", containingKind: "commentary"
        ) == BookTextLink.footnote(id: "n1").url)
        // The same policy, as the pane's own text reads it: a target naming
        // no place there is no target.
        #expect(CommentaryLink(passage: nil, footnote: nil, linkTarget: LampLinkTarget(section: "maps"), web: nil) == nil)
        #expect(CommentaryLink(passage: nil, footnote: nil, linkTarget: LampLinkTarget(section: "maps"),
                               web: URL(string: "https://example.com")) == .web(URL(string: "https://example.com")!))
    }

    @Test func aTargetNamingNoModuleInABookWithNoIDFallsBackToTheAddress() throws {
        let text = Self.styled(LampBookAnnotatedText(text: "See the map.", annotations: [
            LampBookAnnotation(type: "link", start: 8, end: 11, data: LampBookAnnotationData(
                url: "https://example.com/map", target: LampLinkTarget(section: "maps")
            )),
        ]), moduleID: "")
        let range = try #require(text.range(of: "map"))
        #expect(text[range].runs.first?.link == URL(string: "https://example.com/map"))
    }

    @Test func aFootnoteWinsOverACitationAndACitationOverALink() throws {
        // "Gen 1:3 map": a link over all of it, a citation over "Gen 1:3 m",
        // and a footnote over "1:3".
        let text = Self.styled(LampBookAnnotatedText(text: "Gen 1:3 map", annotations: [
            LampBookAnnotation(type: "link", start: 0, end: 11, data: LampBookAnnotationData(
                url: "https://example.com", target: LampLinkTarget(section: "maps")
            )),
            LampBookAnnotation(type: "scripture", start: 0, end: 9, data: LampBookAnnotationData(
                startReference: 1_001_003, target: Self.noteTarget()
            )),
            LampBookAnnotation(type: "footnote", start: 4, end: 7, data: LampBookAnnotationData(footnoteID: "f1")),
        ]))
        // The citation names a note: its note, its preview the fallback (M4).
        let passage = try #require(ScriptureAnnotationLink(startReference: 1_001_003))
        let note = try #require(LampApplicationLink(target: Self.noteTarget(), containingKind: "book", containingModuleID: Self.awkwardModule))
        let citation = BookTextLink.place(note, web: BookTextLink.passage(passage).url)
        #expect(try Self.link(on: "Gen", in: text) == citation)
        #expect(try Self.link(on: "1:3", in: text) == .footnote(id: "f1"))
        #expect(try Self.link(on: " m", in: text) == citation)
        #expect(try Self.link(on: "ap", in: text).map { if case .place = $0 { true } else { false } } == true)
    }

    // MARK: - Small capitals

    @Test func smallCapitalsSurviveStylingAndTheNumbersHeldLeftToRight() throws {
        // Hebrew then a number makes the styler insert a mark; the small
        // capitals must still be on "ORD".
        let text = Self.styled(LampBookAnnotatedText(text: "The LORD said אמר 12 times.", annotations: [
            LampBookAnnotation(type: "smallcaps", start: 5, end: 8),
        ]))
        #expect(String(text.characters).contains("\u{200E}"))
        let smallCaps = text.runs[\.bookSmallCaps].compactMap { value, range in
            value == true ? String(text[range].characters) : nil
        }
        #expect(smallCaps == ["ORD"])
    }

    @Test func smallCapitalsAreDrawnInTheGivenFontAndAMarkerKeepsItsOwn() throws {
        // A footnote marker falls inside the small capitals.
        var text = Self.styled(LampBookAnnotatedText(
            text: "The LORD said",
            annotations: [
                LampBookAnnotation(type: "smallcaps", start: 5, end: 8),
                LampBookAnnotation(type: "emphasis", start: 7, end: 8),
            ],
            footnoteReferences: [LampBookFootnoteReference(id: "f1", offset: 6)]
        ))
        // Markers are put in after the annotations and so carry none; set
        // here, as on a run of small capitals with a font of its own.
        let marker = try #require(text.range(of: "[1]"))
        text[marker].bookSmallCaps = true
        let font = Font.system(size: 19, design: .serif)
        let drawn = BookInlineText.drawingSmallCaps(text, in: font)
        var fonts: [String: Font?] = [:]
        for run in drawn.runs {
            fonts[String(drawn[run.range].characters)] = .some(run[BookInlineText.SwiftUIFont.self])
        }
        let smallCaps: Font = font.smallCaps()
        let caption: Font = .caption
        #expect(fonts["O"] == .some(smallCaps))
        #expect(fonts["[1]"] == .some(caption))
        #expect(fonts["R"] == .some(smallCaps))
        #expect(fonts["D"] == .some(smallCaps.italic()))
        #expect(fonts["The L"] == .some(nil))
        let unset = BookInlineText.drawingSmallCaps(text, in: nil)
        let firstSmallCaps: Font? = unset.runs.first { $0.bookSmallCaps == true }?[BookInlineText.SwiftUIFont.self]
        #expect(firstSmallCaps == Font.body.smallCaps())
    }

    @Test func textWithoutSmallCapitalsIsDrawnAsStyled() {
        let text = Self.styled(LampBookAnnotatedText(text: "Plain words."))
        #expect(BookInlineText.drawingSmallCaps(text, in: .title) == text)
    }

    /// `smallCaps()` asks for the font's small-capital features; a font
    /// without them would draw the letters as written. Both typefaces the
    /// reader offers have them.
    @Test(arguments: [NSFontDescriptor.SystemDesign.default, .serif])
    func theReadersTypefacesHaveSmallCapitals(_ design: NSFontDescriptor.SystemDesign) throws {
        let base = NSFont.systemFont(ofSize: 17)
        let font = try #require(base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: 17) })
        let features = CTFontCopyFeatures(font as CTFont) as? [[String: Any]] ?? []
        func hasSmallCaps(_ type: Int) -> Bool {
            features.contains { feature in
                feature[kCTFontFeatureTypeIdentifierKey as String] as? Int == type
                    && (feature[kCTFontFeatureTypeSelectorsKey as String] as? [[String: Any]] ?? []).contains {
                        $0[kCTFontFeatureSelectorIdentifierKey as String] as? Int == 1
                    }
            }
        }
        #expect(hasSmallCaps(kUpperCaseType), "\(font.fontName) has no uppercase small capitals")
        #expect(hasSmallCaps(kLowerCaseType), "\(font.fontName) has no lowercase small capitals")
    }
}
