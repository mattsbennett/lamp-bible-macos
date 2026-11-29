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
    /// Characters a declared module ID may hold that a query would otherwise
    /// read as another parameter, a space or an escape.
    private static let awkwardModule = "My Book & Co 100% = +1"

    // MARK: - The URL round trip

    @Test func everyLinkKindReadsBackAsWritten() throws {
        let book = LampApplicationLink.book(moduleID: Self.awkwardModule, sectionID: "ch 2&3", anchor: "fig%2")
        let note = LampApplicationLink.commentaryPassage(
            moduleID: Self.awkwardModule, reference: 1_001_001, endReference: 1_001_004,
            suffix: nil, unit: "u&1", anchor: nil
        )
        let passage = try #require(ScriptureAnnotationLink(startReference: 1_001_003, endReference: 1_001_005))
        let web = try #require(URL(string: "https://example.com/a?b=1&c=%20d+e"))
        let links: [BookTextLink] = [
            .passage(passage),
            .footnote(id: "fn & 50% = +"),
            .note(note, passage: passage),
            .place(book, web: nil),
            .place(book, web: web),
            .place(note, web: web),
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

    private static func noteTarget(start: Int = 1_001_001) -> LampLinkTarget {
        LampLinkTarget(kind: "commentary", module: "NIC Gen", startReference: start)
    }

    @Test func aCitationWithANoteOpensTheNoteAndFallsBackToItsOwnPassage() throws {
        // The note is on 1:1, the citation's own passage 1:3-5: the
        // fallback is the citation's, not the note's.
        let text = Self.styled(LampBookAnnotatedText(text: "See Gen 1:3.", annotations: [
            LampBookAnnotation(type: "scripture", start: 4, end: 11, data: LampBookAnnotationData(
                startReference: 1_001_003, endReference: 1_001_005, target: Self.noteTarget()
            )),
        ]))
        let passage = try #require(ScriptureAnnotationLink(startReference: 1_001_003, endReference: 1_001_005))
        #expect(try Self.link(on: "Gen", in: text) == .note(
            .commentaryPassage(
                moduleID: "NIC Gen", reference: 1_001_001, endReference: nil, suffix: nil, unit: nil, anchor: nil
            ),
            passage: passage
        ))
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
        #expect(try Self.link(on: "Gen", in: text).map { if case .note = $0 { true } else { false } } == true)
        #expect(try Self.link(on: "1:3", in: text) == .footnote(id: "f1"))
        #expect(try Self.link(on: " m", in: text).map { if case .note = $0 { true } else { false } } == true)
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
