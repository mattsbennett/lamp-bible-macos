import AppKit
import Foundation
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A figure in the book reader is drawn by its parts, in core's order, and its
/// stored `content` — the projection for readers that know no figures — is
/// drawn, indexed and styled only where no part draws.
struct BookFigureTests {
    // MARK: Fixtures

    /// A figure holding a child of every kind a figure may hold, with text in
    /// each part, and content that says what the parts no longer do.
    static let figureJSON = #"""
    {
      "type": "figure",
      "id": "fig-kings",
      "role": "chart",
      "title": "Kings of Judah",
      "subtitle": {"text": "The divided kingdom"},
      "caption": {"text": "After Thiele, with a note.", "footnote_refs": [{"id": "fn-caption", "offset": 12}]},
      "content": {"text": "STALEWORD from an older build", "footnote_refs": [{"id": "fn-stale", "offset": 9}]},
      "children": [
        {"type": "heading", "level": 3, "content": {"text": "The early kings"}},
        {"type": "paragraph", "id": "fig-kings-p", "content": {"text": "Rehoboam reigned first."}},
        {"type": "list", "listType": "bulleted", "items": [
          {"content": {"text": "Abijah"}, "children": [{"content": {"text": "son of Rehoboam"}}]},
          {"content": {"text": "Asa"}}
        ]},
        {"type": "table", "columnCount": 2, "rows": [
          {"cells": [
            {"content": {"text": "King"}, "column": 0, "header": true},
            {"content": {"text": "Years"}, "column": 1, "header": true}
          ]},
          {"label": "good-king", "cells": [
            {"content": {"text": "Asa"}, "column": 0},
            {"content": {"text": "41", "footnote_refs": [{"id": "fn-cell", "offset": 2}]}, "column": 1, "label": "long"}
          ]}
        ], "legend": [{"label": "long", "title": "A long reign"}, {"label": "blank", "title": ""}]},
        {"type": "image", "mediaId": "map-1", "caption": {"text": "Judah and Israel"}},
        {"type": "image", "mediaId": "map-2"},
        {"type": "figure", "title": "A figure in a figure", "children": []}
      ],
      "notes": [
        {"text": "Dates are approximate.", "footnote_refs": [{"id": "fn-note", "offset": 5}]},
        {"text": ""}
      ],
      "legend": [{"label": "good-king", "title": "Did right"}, {"label": "untitled", "title": ""}]
    }
    """#

    static let sectionJSON = #"""
    [
      {"type": "heading", "level": 2, "content": {"text": "Before"}},
    """# + figureJSON + #"""
    ,
      {"type": "heading", "level": 2, "content": {"text": "After"}},
      {"type": "image", "mediaId": "map-2"}
    ]
    """#

    static let footnotesJSON = #"""
    [
      {"id": "fn-caption", "content": "Thiele's dates."},
      {"id": "fn-stale", "content": "Only the stale content cites this."},
      {"id": "fn-cell", "content": "Counting a co-regency."},
      {"id": "fn-note", "content": "Within a year or two."}
    ]
    """#

    static let mediaJSON = #"""
    [
      {"id": "map-1", "type": "image", "filename": "map-1.png", "mimeType": "image/png", "alt": "A map of the two kingdoms"},
      {"id": "map-2", "type": "image", "filename": "map-2.png", "mimeType": "image/png", "alt": "ALTWORD outline map"}
    ]
    """#

    static func figure() throws -> LampBookContentBlock {
        try JSONDecoder().decode(LampBookContentBlock.self, from: Data(figureJSON.utf8))
    }

    static func document() -> BookSectionReaderDocument {
        BookSectionReaderDocument(
            sectionID: "section-1",
            moduleID: "kings-book",
            contentJSON: sectionJSON,
            footnotesJSON: footnotesJSON,
            mediaJSON: mediaJSON
        )
    }

    /// Core's walk of a figure by its parts, flattened to the texts it reads,
    /// kept to those core's projection keeps as it stores a book's figure
    /// (`LampBookStoredContent`, media at a point and all): core's own
    /// judgement of what draws something, not the reader's, so the two are
    /// held to each other.
    static func coreTexts(of block: LampBookContentBlock) -> [LampBookAnnotatedText] {
        LampBookDrawnText.lines(of: block, figures: .asParts)
            .flatMap { $0.map(\.text) }
            .filter {
                LampBookDrawnText.projection(
                    of: [LampBookContentBlock(type: "paragraph", content: $0)], figures: .asParts, mediaPoints: true
                ) != LampBookAnnotatedText(text: "")
            }
    }

    /// A figure whose caption holds only a picture, at a point, and whose
    /// notes hold a recording on words, a picture the book does not have,
    /// and a picture on no words of an empty note, which core leaves out.
    static let mediaFigureJSON = #"""
    {
      "type": "figure",
      "title": "Kings",
      "caption": {"text": "", "annotations": [{"type": "media", "start": 0, "end": 0, "data": {"mediaId": "map-1"}}]},
      "children": [{"type": "paragraph", "content": {"text": "Body."}}],
      "notes": [
        {"text": "Hear the reading.", "annotations": [
          {"type": "media", "start": 0, "end": 4, "data": {"mediaId": "reading"}},
          {"type": "media", "start": 5, "end": 8, "data": {"mediaId": "reading"}}
        ]},
        {"text": "", "annotations": [{"type": "media", "start": 0, "end": 0, "data": {"mediaId": "not-in-the-book"}}]},
        {"text": "", "annotations": [{"type": "media", "start": 0, "end": 3, "data": {"mediaId": "map-2"}}]}
      ]
    }
    """#

    static let mediaFigureMediaJSON = #"""
    [
      {"id": "map-1", "type": "image", "filename": "map-1.png", "mimeType": "image/png", "alt": "ALTWORD map"},
      {"id": "map-2", "type": "image", "filename": "map-2.png", "mimeType": "image/png"},
      {"id": "reading", "type": "audio", "filename": "reading.m4a", "mimeType": "audio/mp4"}
    ]
    """#

    static func mediaFigure() throws -> LampBookContentBlock {
        try JSONDecoder().decode(LampBookContentBlock.self, from: Data(mediaFigureJSON.utf8))
    }

    /// A figure whose title and a note hold only a page marker, beside a
    /// caption and notes whose marker draws nothing: a page named by none,
    /// one starting before the text, and a passage on no words.
    static let pageMarkerFigureJSON = #"""
    {
      "type": "figure",
      "title": {"text": "", "annotations": [{"type": "page", "start": 0, "end": 0, "data": {"pageNum": "12"}}]},
      "caption": {"text": "", "annotations": [{"type": "page", "start": 0, "end": 0, "data": {}}]},
      "children": [{"type": "paragraph", "content": {"text": "Body."}}],
      "notes": [
        {"text": "", "annotations": [{"type": "page", "start": 0, "end": 0, "data": {"pageNum": 13}}]},
        {"text": "", "annotations": [{"type": "page", "start": -1, "end": 0, "data": {"pageNum": "14"}}]},
        {"text": "", "annotations": [{"type": "scripture", "start": 0, "end": 0, "data": {"sv": 1001001, "ev": 1001001}}]}
      ]
    }
    """#

    static func pageMarkerFigure() throws -> LampBookContentBlock {
        try JSONDecoder().decode(LampBookContentBlock.self, from: Data(pageMarkerFigureJSON.utf8))
    }

    /// One figure per kind of child, each alone with every head part, and
    /// the whole figure: so a kind the reader draws otherwise than core's
    /// walk reads it is named by the case that fails.
    static func figuresOfEveryChildKind() throws -> [LampBookContentBlock] {
        let whole = try figure()
        var figures = [whole]
        for child in whole.children {
            figures.append(LampBookContentBlock(
                type: "figure",
                content: whole.content,
                caption: whole.caption,
                title: whole.title,
                subtitle: whole.subtitle,
                children: [child],
                notes: whole.notes,
                legend: whole.legend
            ))
        }
        return figures
    }

    // MARK: Parts against core's walk

    @Test func aFiguresDrawnTextsAreCoresWalkOfItsParts() throws {
        let figures = try Self.figuresOfEveryChildKind() + [Self.pageMarkerFigure(), Self.mediaFigure()]
        #expect(Set(figures.flatMap(\.children).map(\.type)) == LampBookContentBlock.figureChildTypes)
        for figure in figures {
            let drawn = BookFigureParts.drawnTexts(of: figure).map(\.text)
            let walked = Self.coreTexts(of: figure).map(\.text)
            #expect(drawn == walked, "children: \(figure.children.map(\.type))")
        }
        // Not two empty lists agreeing: every part is there.
        #expect(BookFigureParts.drawnTexts(of: try Self.figure()).map(\.text) == [
            "Kings of Judah", "The divided kingdom", "After Thiele, with a note.",
            "The early kings", "Rehoboam reigned first.",
            "Abijah", "son of Rehoboam", "Asa",
            "King", "Years", "Asa", "41", "A long reign",
            "Judah and Israel",
            "Dates are approximate.",
            "Did right",
        ])
    }

    @Test func partsComeInCoresOrderWithTheLegendLast() throws {
        let parts = BookFigureParts.parts(of: try Self.figure())
        let kinds = parts.map { part -> String in
            switch part {
            case .title: "title"
            case .subtitle: "subtitle"
            case .caption: "caption"
            case .child(let index, let block): "child\(index):\(block.type)"
            case .note: "note"
            case .legend(let entries): "legend:\(entries.map(\.label).joined(separator: ","))"
            }
        }
        #expect(kinds == [
            "title", "subtitle", "caption",
            "child0:heading", "child1:paragraph", "child2:list", "child3:table",
            "child4:image", "child5:image",
            "note",
            "legend:good-king",
        ])
    }

    /// A title or note holding only a page marker is drawn, as core's
    /// projection keeps it; a marker that draws nothing is no part.
    @Test @MainActor func aPartHoldingOnlyAPageMarkerIsDrawn() throws {
        let figure = try Self.pageMarkerFigure()
        let parts = BookFigureParts.parts(of: figure)
        #expect(parts.count == 3)
        guard parts.count == 3, case .title(let title) = parts[0], case .child = parts[1], case .note(let note) = parts[2]
        else {
            Issue.record("parts: \(parts)")
            return
        }
        #expect(note.annotations.first?.data?.pageNumber == "13")

        let document = BookSectionReaderDocument(
            sectionID: "section-1",
            moduleID: "kings-book",
            contentJSON: "[" + Self.pageMarkerFigureJSON + "]",
            footnotesJSON: nil,
            mediaJSON: nil
        )
        let figureView = BookFigureView(
            figure: try #require(document.decoded.blocks.first),
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        #expect(Reflected(figureView.partView(.title(title))).texts == ["[p. 12]"])
        #expect(Reflected(figureView.partView(.note(note))).texts == ["[p. 13]"])
        #expect(document.isPrestyled(title) && document.isPrestyled(note))
    }

    /// A caption or note holding a picture or recording draws it under its
    /// words, as prose does and as the figure's stored content kept it, and
    /// one holding only a picture is a part; a picture on no words of an
    /// empty note, which core's projection leaves out, is none. No alt text
    /// is a caption in a figure.
    @Test @MainActor func aPartsPicturesAndRecordingsAreDrawnUnderIt() throws {
        let figure = try Self.mediaFigure()
        let parts = BookFigureParts.parts(of: figure)
        guard parts.count == 5, case .title = parts[0], case .caption(let caption) = parts[1],
              case .child = parts[2], case .note(let reading) = parts[3], case .note(let missing) = parts[4]
        else {
            Issue.record("parts: \(parts)")
            return
        }
        #expect(BookFigureParts.mediaIDs(in: caption) == ["map-1"])
        #expect(BookFigureParts.mediaIDs(in: reading) == ["reading"], "each once")
        #expect(BookFigureParts.mediaIDs(in: missing) == ["not-in-the-book"])

        // Core's stored content holds the same pictures, in the same order.
        let stored = LampBookDrawnText.projection(of: [figure], figures: .asParts, mediaPoints: true)
        let storedIDs = stored.annotations.filter { $0.type == "media" }.compactMap { $0.data?.mediaID }
        #expect(storedIDs == ["map-1", "reading", "reading", "not-in-the-book"])

        let document = BookSectionReaderDocument(
            sectionID: "section-1",
            moduleID: "kings-book",
            contentJSON: "[" + Self.mediaFigureJSON + "]",
            footnotesJSON: nil,
            mediaJSON: Self.mediaFigureMediaJSON
        )
        let figureView = BookFigureView(
            figure: try #require(document.decoded.blocks.first),
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        let drawnCaption = Reflected(figureView.partView(.caption(caption)))
        #expect(drawnCaption.media == [["map-1"]])
        #expect(drawnCaption.altAsCaption == [false])
        #expect(Reflected(figureView.partView(.note(reading))).media == [["reading"]])
        // One the book lacks is drawn as prose draws it: nothing.
        #expect(Reflected(figureView.partView(.note(missing))).media == [[]])
        // The title holds none, and draws its words.
        let title = Reflected(figureView.partView(parts[0]))
        #expect(title.texts == ["Kings"] && title.media == [[]])
    }

    /// Core keeps a figure out of a figure, on decoding and in code, so a
    /// figure's child is never drawn as a figure and nothing recurses.
    @Test func aFigureInAFigureIsLeftOut() throws {
        let figure = try Self.figure()
        #expect(!figure.children.contains { $0.type == "figure" })
        let built = LampBookContentBlock(type: "figure", children: [figure, LampBookContentBlock(type: "paragraph")])
        #expect(built.children.map(\.type) == ["paragraph"])
    }

    // MARK: Content

    @Test func aFiguresStoredContentIsNeverAPart() throws {
        let figure = try Self.figure()
        #expect(figure.content?.text.contains("STALEWORD") == true)
        #expect(!BookFigureParts.drawnTexts(of: figure).contains { $0.text.contains("STALEWORD") })
        let document = Self.document()
        let decodedFigure = try #require(document.decoded.blocks.first { $0.type == "figure" })
        #expect(!document.index.annotatedTexts.contains { $0.text.contains("STALEWORD") })
        #expect(!document.isPrestyled(try #require(decodedFigure.content)))
    }

    /// The reader's block view hands a figure to the figure view, rather than
    /// drawing it as a block it does not know — its content as prose — and
    /// the figure view draws each part's own text. Read from the views' own
    /// values: hosted, a test process gets no accessibility tree to read
    /// the drawn words from.
    @Test @MainActor func aFigureBlockIsDrawnByItsPartsAndNotItsContent() throws {
        let document = Self.document()
        let index = try #require(document.decoded.blocks.firstIndex { $0.type == "figure" })
        let view = BookContentBlockView(
            block: document.decoded.blocks[index],
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        let drawn = Reflected(view.body)
        #expect(drawn.texts.isEmpty, "drawn as prose: \(drawn.texts)")
        let figureView = try #require(drawn.figureViews.first)
        #expect(drawn.figureViews.count == 1)
        #expect(figureView.figure == document.decoded.blocks[index])

        var shown: [String] = []
        var children = 0
        var keys: [[LampBookLegendEntry]] = []
        for part in BookFigureParts.parts(of: figureView.figure) {
            let partView = Reflected(figureView.partView(part))
            shown += partView.texts
            children += partView.blockViews.count
            keys += partView.legendKeys
        }
        // As the document styles them, footnote markers and all.
        let heads = BookFigureParts.parts(of: figureView.figure).compactMap { part -> String? in
            switch part {
            case .title(let text), .subtitle(let text), .caption(let text), .note(let text):
                String(document.attributedText(for: text).characters)
            default:
                nil
            }
        }
        #expect(shown == heads)
        #expect(heads.count == 4)
        #expect(heads.first == "Kings of Judah")
        #expect(heads.last?.hasPrefix("Dates") == true)
        #expect(children == figureView.figure.children.count)
        #expect(keys == [[LampBookLegendEntry(label: "good-king", title: "Did right")]])
        #expect(!shown.contains { $0.contains("STALEWORD") })
    }

    /// A figure with no part that draws — an empty title, no children, a
    /// legend entry with no title — and a stored content holding words, a
    /// footnote marker and a picture: as a book built before core 8e69210
    /// may store one.
    static let contentOnlySectionJSON = #"""
    [
      {"type": "figure", "role": "chart", "title": {"text": ""}, "children": [],
       "legend": [{"label": "blank", "title": ""}],
       "content": {"text": "Asa reigned forty-one years.",
         "footnote_refs": [{"id": "fn-asa", "offset": 28}],
         "annotations": [{"type": "media", "start": 0, "end": 3, "data": {"mediaId": "map-1"}}]}}
    ]
    """#

    static func figureView(_ figure: LampBookContentBlock, in document: BookSectionReaderDocument) -> BookFigureView {
        BookFigureView(
            figure: figure,
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
    }

    /// A figure no part of which draws is drawn by its stored content, as
    /// prose with the picture it names and no alt text as a caption, and
    /// indexed so: its footnote listed, its text styled with the section.
    /// By its parts alone it drew nothing.
    @Test @MainActor func aFigureWithNoPartsThatDrawIsDrawnByItsContent() throws {
        let document = BookSectionReaderDocument(
            sectionID: "section-1",
            moduleID: "kings-book",
            contentJSON: Self.contentOnlySectionJSON,
            footnotesJSON: #"[{"id": "fn-asa", "content": "Counting a co-regency."}]"#,
            mediaJSON: Self.mediaJSON
        )
        let figure = try #require(document.decoded.blocks.first)
        let content = try #require(figure.content)
        #expect(BookFigureParts.parts(of: figure).isEmpty, "nothing to draw by its parts")
        #expect(LampBookDrawnText.drawsContentInstead(figure))

        let figureView = Self.figureView(figure, in: document)
        #expect(figureView.drawnContent == content)
        let drawn = Reflected(figureView.body)
        let styled = String(document.attributedText(for: content).characters)
        #expect(styled.hasPrefix("Asa reigned forty-one years."))
        #expect(drawn.texts == [styled])
        #expect(drawn.media == [["map-1"]])
        #expect(drawn.altAsCaption == [false])
        #expect(document.referencedFootnotes.map(\.id) == ["fn-asa"])
        #expect(document.isPrestyled(content))
    }

    /// A figure whose parts draw never draws its stored content beside them,
    /// though it holds words and a footnote of its own.
    @Test @MainActor func aFigureWhosePartsDrawDoesNotDrawItsContent() throws {
        let document = Self.document()
        let figure = try #require(document.decoded.blocks.first { $0.type == "figure" })
        #expect(figure.content?.text.contains("STALEWORD") == true)
        #expect(!LampBookDrawnText.drawsContentInstead(figure))

        let figureView = Self.figureView(figure, in: document)
        #expect(figureView.drawnContent == nil)
        let drawn = Reflected(figureView.body)
        #expect(!drawn.texts.contains { $0.contains("STALEWORD") }, "drawn: \(drawn.texts)")
        #expect(drawn.media.isEmpty, "no prose view for the content")
    }

    /// The reader views found in a view's value, its modifiers and branches
    /// looked through.
    @MainActor
    struct Reflected {
        var texts: [String] = []
        var figureViews: [BookFigureView] = []
        var blockViews: [BookContentBlockView] = []
        var legendKeys: [[LampBookLegendEntry]] = []
        var tables: [BookTableBlockView] = []
        /// Each prose view's media ids, and whether it shows alt text as a
        /// caption.
        var media: [[String]] = []
        var altAsCaption: [Bool] = []

        init(_ value: Any) {
            walk(value, depth: 0)
        }

        private mutating func walk(_ value: Any, depth: Int) {
            guard depth < 40 else { return }
            switch value {
            case let text as BookInlineText:
                texts.append(String(text.attributedText.characters))
                return
            case let prose as BookProseView:
                texts.append(String(prose.document.attributedText(for: prose.content).characters))
                media.append(prose.media.map(\.id))
                altAsCaption.append(prose.showsAltAsCaption)
                return
            case let figure as BookFigureView:
                figureViews.append(figure)
                return
            case let block as BookContentBlockView:
                blockViews.append(block)
                return
            case let table as BookTableBlockView:
                tables.append(table)
                return
            case let key as BookLegendKeyView:
                legendKeys.append(key.entries)
                return
            default:
                break
            }
            for child in Mirror(reflecting: value).children {
                walk(child.value, depth: depth + 1)
            }
        }
    }

    // MARK: Footnotes and styling

    @Test func aFootnoteCitedOnlyInAFigurePartIsListedAndOneOnlyInStaleContentIsNot() {
        let listed = Self.document().referencedFootnotes.map(\.id)
        #expect(listed == ["fn-caption", "fn-cell", "fn-note"])
        #expect(!listed.contains("fn-stale"))
    }

    @Test func everyTextAFigureDrawsIsStyledWithTheSection() throws {
        let document = Self.document()
        for block in document.decoded.blocks where block.type == "figure" {
            let drawn = BookFigureParts.drawnTexts(of: block)
            #expect(drawn.count == 16)
            for text in drawn {
                #expect(document.isPrestyled(text), "\(text.text)")
            }
        }
    }

    /// Core's index reads a figure as one block, a heading among its children
    /// none of the section's, so every heading keeps its block index.
    @Test func headingsKeepTheirBlockIndexPastAFigure() {
        let headings = Self.document().index.headings
        #expect(headings.map(\.title) == ["Before", "After"])
        #expect(headings.map(\.blockIndex) == [0, 2])
    }

    // MARK: Children

    @Test func aFigurePictureFindsItsMediaByIDAndShowsNoAltCaption() throws {
        let document = Self.document()
        let index = try #require(document.decoded.blocks.firstIndex { $0.type == "figure" })
        let figureView = BookFigureView(
            figure: document.decoded.blocks[index],
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        let captioned = try #require(figureView.childView(at: 4).mediaBlockView())
        #expect(captioned.media.id == "map-1")
        #expect(captioned.captionText == "Judah and Israel")
        let uncaptioned = try #require(figureView.childView(at: 5).mediaBlockView())
        #expect(uncaptioned.media.id == "map-2")
        #expect(uncaptioned.media.alt == "ALTWORD outline map", "the alt text stays, for the accessibility label")
        #expect(uncaptioned.captionText == "")

        // The same picture outside a figure still shows its alt text.
        let outside = BookContentBlockView(
            block: try #require(document.decoded.blocks.last),
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        #expect(try #require(outside.mediaBlockView()).captionText == "ALTWORD outline map")
    }

    @Test func aLargePictureIsDecodedAtRetinaSheetSizeBeforeDrawing() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 3_120, pixelsHigh: 780, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
        let image = try #require(await BookImageView.readImage(at: url))
        let decoded = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(decoded.width == 1_560)
        #expect(decoded.height == 390)
    }

    /// A picture's caption holding a passage and a footnote marker, in a
    /// figure and outside one, then a picture with none.
    static let captionedSectionJSON = #"""
    [
      {"type": "figure", "title": "Kings", "children": [
        {"type": "image", "mediaId": "map-1", "caption": {"text": "See 1 Kings 15.",
          "annotations": [{"type": "scripture", "start": 4, "end": 14, "data": {"sv": 11015001, "ev": 11015024}}],
          "footnote_refs": [{"id": "fn-map", "offset": 15}]}},
        {"type": "image", "mediaId": "map-2"}
      ]},
      {"type": "image", "mediaId": "map-1", "caption": {"text": "See 1 Kings 15.",
        "annotations": [{"type": "scripture", "start": 4, "end": 14, "data": {"sv": 11015001, "ev": 11015024}}],
        "footnote_refs": [{"id": "fn-map", "offset": 15}]}}
    ]
    """#

    /// The caption the section lists a footnote for shows its marker, and
    /// its passage as a link, in a figure and out of one: drawn as plain
    /// words, both were lost.
    @Test @MainActor func aPicturesCaptionIsDrawnWithItsLinksAndMarkers() throws {
        let document = BookSectionReaderDocument(
            sectionID: "section-1",
            moduleID: "kings-book",
            contentJSON: Self.captionedSectionJSON,
            footnotesJSON: #"[{"id": "fn-map", "content": "After Thiele."}]"#,
            mediaJSON: Self.mediaJSON
        )
        #expect(document.referencedFootnotes.map(\.id) == ["fn-map"])
        func blockView(_ block: LampBookContentBlock) -> BookContentBlockView {
            BookContentBlockView(
                block: block,
                document: document,
                moduleID: "kings-book",
                libraryRootURL: FileManager.default.temporaryDirectory,
                fontSize: 16,
                lineSpacing: 5,
                typeface: .serif,
                selectFootnote: { _ in },
                presentImage: { _, _ in }
            )
        }
        let figure = try #require(document.decoded.blocks.first)
        let figureView = BookFigureView(
            figure: figure,
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("map-1.png")
        let picture = NSImage(size: NSSize(width: 4, height: 4))
        for view in [figureView.childView(at: 0), blockView(document.decoded.blocks[1])] {
            let media = try #require(view.mediaBlockView())
            let caption = try #require(media.caption)
            let styled = document.attributedText(for: caption)
            #expect(String(styled.characters) == "See 1 Kings 15.[1]")
            #expect(styled.runs.compactMap { $0.link }.count == 2, "the passage and the marker")
            #expect(document.isPrestyled(caption))
            let image = media.imageView(url: url)
            #expect(image.styledCaption?.attributedText == styled)
            #expect(Reflected(image.loaded(picture)).texts == [String(styled.characters)])
        }
        // None of its own: nothing styled, and in a figure no alt text drawn.
        let bare = try #require(figureView.childView(at: 1).mediaBlockView())
        #expect(bare.styledCaption == nil)
        #expect(bare.imageView(url: url).caption == "")
    }

    /// A picture that cannot be shown — its file not on this Mac, its file
    /// not a picture, or no such item in the book — still draws its caption
    /// with its passage link and footnote marker, under the box saying so:
    /// the box alone showed the caption's plain words.
    @Test @MainActor func aPictureThatCannotBeShownKeepsItsStyledCaption() throws {
        let document = BookSectionReaderDocument(
            sectionID: "section-1",
            moduleID: "kings-book",
            contentJSON: Self.captionedSectionJSON,
            footnotesJSON: #"[{"id": "fn-map", "content": "After Thiele."}]"#,
            mediaJSON: Self.mediaJSON
        )
        // An empty library: no picture's file is there.
        let library = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        func blockView(_ block: LampBookContentBlock) -> BookContentBlockView {
            BookContentBlockView(
                block: block,
                document: document,
                moduleID: "kings-book",
                libraryRootURL: library,
                fontSize: 16,
                lineSpacing: 5,
                typeface: .serif,
                selectFootnote: { _ in },
                presentImage: { _, _ in }
            )
        }
        let figureView = BookFigureView(
            figure: try #require(document.decoded.blocks.first),
            document: document,
            moduleID: "kings-book",
            libraryRootURL: library,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        let styled = "See 1 Kings 15.[1]"
        for view in [figureView.childView(at: 0), blockView(document.decoded.blocks[1])] {
            let media = try #require(view.mediaBlockView())
            // Not on this Mac.
            #expect(Reflected(media.body).texts == [styled])
            // On it, but no picture.
            let unreadable = media.imageView(url: library.appendingPathComponent("map-1.png")).unreadable()
            #expect(Reflected(unreadable).texts == [styled])
            #expect(unreadable.label == "Image", "the caption is under the box, not its plain words in it")
        }
        // None of its own: the box names the file, and nothing is drawn under it.
        let bare = try #require(figureView.childView(at: 1).mediaBlockView())
        #expect(Reflected(bare.body).texts.isEmpty)
        // No such item in the book.
        let missingJSON = #"""
        [{"type": "image", "mediaId": "gone", "caption": {"text": "See 1 Kings 15.",
          "annotations": [{"type": "scripture", "start": 4, "end": 14, "data": {"sv": 11015001, "ev": 11015024}}],
          "footnote_refs": [{"id": "fn-map", "offset": 15}]}}]
        """#
        let missing = BookSectionReaderDocument(
            sectionID: "section-2",
            moduleID: "kings-book",
            contentJSON: missingJSON,
            footnotesJSON: #"[{"id": "fn-map", "content": "After Thiele."}]"#,
            mediaJSON: Self.mediaJSON
        )
        let missingView = BookContentBlockView(
            block: try #require(missing.decoded.blocks.first),
            document: missing,
            moduleID: "kings-book",
            libraryRootURL: library,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        #expect(missingView.mediaBlockView() == nil)
        let placeholder = missingView.missingMedia()
        #expect(Reflected(placeholder).texts == [styled])
        #expect(placeholder.styledCaption.map { $0.attributedText.runs.compactMap { $0.link }.count } == 2)
    }

    @Test func aFigureGivesItsChildrenItsLegend() throws {
        let document = Self.document()
        let index = try #require(document.decoded.blocks.firstIndex { $0.type == "figure" })
        let figure = document.decoded.blocks[index]
        let figureView = BookFigureView(
            figure: figure,
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        let table = figureView.childView(at: 3)
        #expect(table.block.type == "table")
        #expect(table.inheritedLegend == figure.legend)
        #expect(!table.showsAltAsCaption)
    }

    // MARK: Media in a child's cells and captions

    /// A table whose cell names a picture, one the book lacks, and the
    /// picture again; and a picture whose caption names another picture and
    /// itself: each in a figure and out of one.
    static let childMediaSectionJSON = #"""
    [
      {"type": "figure", "title": "Kings", "children": [
        {"type": "table", "columnCount": 1, "rows": [{"cells": [{"column": 0, "content": {"text": "See the map.",
          "annotations": [
            {"type": "media", "start": 8, "end": 11, "data": {"mediaId": "map-1"}},
            {"type": "media", "start": 0, "end": 3, "data": {"mediaId": "not-in-the-book"}},
            {"type": "media", "start": 4, "end": 7, "data": {"mediaId": "map-1"}}
          ]}}]}]},
        {"type": "image", "mediaId": "map-2", "caption": {"text": "Beside the first map.", "annotations": [
          {"type": "media", "start": 0, "end": 6, "data": {"mediaId": "map-2"}},
          {"type": "media", "start": 11, "end": 20, "data": {"mediaId": "map-1"}}
        ]}}
      ]},
      {"type": "table", "columnCount": 1, "rows": [{"cells": [{"column": 0, "content": {"text": "See the map.",
        "annotations": [{"type": "media", "start": 8, "end": 11, "data": {"mediaId": "map-1"}}]}}]}]},
      {"type": "image", "mediaId": "map-2", "caption": {"text": "Beside the first map.", "annotations": [
        {"type": "media", "start": 0, "end": 6, "data": {"mediaId": "map-2"}},
        {"type": "media", "start": 11, "end": 20, "data": {"mediaId": "map-1"}}
      ]}}
    ]
    """#

    static func childMediaDocument() -> BookSectionReaderDocument {
        BookSectionReaderDocument(
            sectionID: "section-1",
            moduleID: "kings-book",
            contentJSON: childMediaSectionJSON,
            footnotesJSON: nil,
            mediaJSON: mediaJSON
        )
    }

    static func blockView(_ block: LampBookContentBlock, in document: BookSectionReaderDocument) -> BookContentBlockView {
        BookContentBlockView(
            block: block,
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
    }

    /// A figure's stored content kept the pictures a child table's cell
    /// names, so the cell draws them under its words, each once, and one the
    /// book lacks not at all; outside a figure by the same rule, with the alt
    /// text a caption there only.
    @Test @MainActor func aTableCellDrawsThePicturesItsMediaName() throws {
        let document = Self.childMediaDocument()
        let figure = try #require(document.decoded.blocks.first)
        let figureView = BookFigureView(
            figure: figure,
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        let inFigure = Reflected(figureView.childView(at: 0).body).tables
        let outside = Reflected(Self.blockView(document.decoded.blocks[1], in: document).body).tables
        for (tables, altAsCaption) in [(inFigure, false), (outside, true)] {
            let table = try #require(tables.first)
            #expect(tables.count == 1)
            let context = try #require(table.cellMedia, "the table is handed what its cells draw media with")
            #expect(context.showsAltAsCaption == altAsCaption)
            let cell = BookTableCellView(
                cell: try #require(table.rows.first?.cells.first),
                document: document,
                width: nil,
                rowIndex: 0,
                fontSize: 16,
                lineSpacing: 5,
                typeface: .serif,
                selectFootnote: { _ in },
                mediaContext: context
            )
            #expect(cell.mediaBlocks.map(\.media.id) == ["map-1"])
            #expect(cell.mediaBlocks.allSatisfy { $0.showsAltAsCaption == altAsCaption && !$0.drawsCaptionMedia })
        }
    }

    /// A picture's caption draws the pictures it names under it, in a figure
    /// and out of one, but never the picture itself, and theirs draw no
    /// media of their own, so nothing nests.
    @Test @MainActor func aPicturesCaptionDrawsTheMediaItNamesButNeverItself() throws {
        let document = Self.childMediaDocument()
        let figure = try #require(document.decoded.blocks.first)
        let figureView = BookFigureView(
            figure: figure,
            document: document,
            moduleID: "kings-book",
            libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 16,
            lineSpacing: 5,
            typeface: .serif,
            selectFootnote: { _ in },
            presentImage: { _, _ in }
        )
        let inFigure = try #require(figureView.childView(at: 1).mediaBlockView())
        let outside = try #require(Self.blockView(document.decoded.blocks[2], in: document).mediaBlockView())
        for (picture, altAsCaption) in [(inFigure, false), (outside, true)] {
            #expect(picture.media.id == "map-2")
            let named = picture.captionMediaBlocks
            #expect(named.map(\.media.id) == ["map-1"])
            #expect(named.allSatisfy { $0.showsAltAsCaption == altAsCaption && $0.caption == nil })
            #expect(named.allSatisfy { !$0.drawsCaptionMedia && $0.captionMediaBlocks.isEmpty })
        }
    }
}
