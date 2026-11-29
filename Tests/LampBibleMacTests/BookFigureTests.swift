import AppKit
import Foundation
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A figure in the book reader is drawn by its parts, in core's order, and its
/// stored `content` — the projection for readers that know no figures — is
/// never drawn, indexed or styled.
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
    /// kept to those that draw something.
    static func coreTexts(of block: LampBookContentBlock) -> [LampBookAnnotatedText] {
        LampBookDrawnText.lines(of: block, figures: .asParts)
            .flatMap { $0.map(\.text) }
            .compactMap(BookFigureParts.drawn)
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
        let figures = try Self.figuresOfEveryChildKind()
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

    /// The reader views found in a view's value, its modifiers and branches
    /// looked through.
    @MainActor
    struct Reflected {
        var texts: [String] = []
        var figureViews: [BookFigureView] = []
        var blockViews: [BookContentBlockView] = []
        var legendKeys: [[LampBookLegendEntry]] = []

        init(_ value: Any) {
            walk(value, depth: 0)
        }

        private mutating func walk(_ value: Any, depth: Int) {
            guard depth < 40 else { return }
            switch value {
            case let text as BookInlineText:
                texts.append(String(text.attributedText.characters))
                return
            case let figure as BookFigureView:
                figureViews.append(figure)
                return
            case let block as BookContentBlockView:
                blockViews.append(block)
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

    /// Standing a figure in as one block keeps every heading's block index.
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
}
