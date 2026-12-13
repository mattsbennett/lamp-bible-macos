import AppKit
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// A 2.3 commentary unit's prose blocks drawn as the pane's own text (M2's
/// second half, step 5), in place of their copy for an older reader.
struct CommentaryBlockTextTests {
    private let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)

    private func unit(
        _ id: String = "v1", blocks: String, commentary: String? = "OLDER READER COPY",
        introduction: String? = nil, notes: String? = nil, order: Int = 1
    ) -> LampCommentaryUnit {
        LampCommentaryUnit(
            unitID: id, moduleID: "ESVSB", moduleName: "ESVSB", bookNumber: 1, chapterNumber: 2,
            startReference: 1_002_004, endReference: nil, unitType: "verse", level: 2,
            introduction: introduction, commentary: commentary, orderIndex: order,
            introductionJSON: introduction.map { #"{"text":"\#($0)"}"# },
            footnotesJSON: notes, blocksJSON: blocks
        )
    }

    private func build(_ units: [LampCommentaryUnit]) -> CommentaryDocument {
        CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: units)], style: style)
    }

    private func range(of text: String, in document: CommentaryDocument) throws -> NSRange {
        let range = (document.text.string as NSString).range(of: text)
        try #require(range.location != NSNotFound, "\(text) is drawn")
        return range
    }

    private static let prose = #"""
    [{"type":"heading","level":2,"content":{"text":"The Garden"}},
     {"type":"paragraph","content":{"text":"The LORD God planted a garden, as Gen 2:8 says.",
       "annotations":[{"type":"emphasis","start":23,"end":29,"data":{"style":"italic"}},
                      {"type":"scripture","start":34,"end":41,"data":{"sv":1002008}},
                      {"type":"smallcaps","start":5,"end":8}],
       "footnote_refs":[{"id":"n1","offset":47}]}}]
    """#

    /// The blocks draw, the older reader's copy does not; a heading as a
    /// heading, emphasis in italic, a citation linked as the pane links a
    /// reference, and a note's marker as its number, raised.
    @Test func proseBlocksAreDrawnAsText() throws {
        let document = build([unit(blocks: Self.prose, notes: #"[{"id":"n1","content":"A note."}]"#)])
        let string = document.text.string as NSString
        #expect(string.range(of: "OLDER READER COPY").location == NSNotFound)

        let heading = try range(of: "The Garden", in: document)
        let body = try range(of: "planted", in: document)
        let headingFont = try #require(document.text.attribute(.font, at: heading.location, effectiveRange: nil) as? NSFont)
        let bodyFont = try #require(document.text.attribute(.font, at: body.location, effectiveRange: nil) as? NSFont)
        #expect(headingFont.pointSize > bodyFont.pointSize)
        #expect(headingFont.fontDescriptor.symbolicTraits.contains(.bold))

        let garden = try range(of: "garden", in: document)
        let gardenFont = try #require(document.text.attribute(.font, at: garden.location, effectiveRange: nil) as? NSFont)
        #expect(gardenFont.fontDescriptor.symbolicTraits.contains(.italic))

        let citation = try range(of: "Gen 2:8", in: document)
        let link = try #require(document.text.attribute(.link, at: citation.location, effectiveRange: nil) as? URL)
        #expect(LampScriptureLink(previewURL: link)?.startReference == 1_002_008)

        // The marker: "1", after "says.", raised, carrying the note's id.
        let says = try range(of: "says.", in: document)
        let marker = NSMaxRange(says)
        #expect(string.substring(with: NSRange(location: marker, length: 1)) == "1")
        #expect((document.text.attribute(.lampCommentaryNote, at: marker, effectiveRange: nil) as? CommentaryNoteMark)?.footnote.id == "n1")
        #expect((document.text.attribute(.baselineOffset, at: marker, effectiveRange: nil) as? CGFloat ?? 0) > 0)
        #expect(string.range(of: "[1]").location == NSNotFound)
    }

    @Test func printedListLabelsSetTheHangForTheirLevel() throws {
        let document = build([unit(blocks: #"""
        [{"type":"list","items":[{"content":{"text":"First"},"children":[
            {"label":"1.2.","content":{"text":"Second"}}]},
            {"content":{"text":"Parent"},"children":[{"label":"1.23456.","content":{"text":"Third"}}]}]}]
        """#)])
        let position = try range(of: "1.2.\tSecond", in: document).location
        let font = try #require(document.text.attribute(.font, at: position, effectiveRange: nil) as? NSFont)
        let paragraph = try #require(document.text.attribute(.paragraphStyle, at: position, effectiveRange: nil) as? NSParagraphStyle)
        let width = ("1.23456." as NSString).size(withAttributes: [.font: font]).width
        #expect(paragraph.firstLineHeadIndent == 22)
        #expect(paragraph.headIndent - paragraph.firstLineHeadIndent >= width)
        #expect(paragraph.tabStops.first?.location == paragraph.headIndent)
    }

    @Test func superscriptsAreRaisedInTheProseFace() throws {
        let document = build([unit(blocks: #"""
        [{"type":"paragraph","content":{"text":"Area2","annotations":[{"type":"superscript","start":4,"end":5}]}}]
        """#)])
        let i = try range(of: "Area2", in: document).location
        let body = try #require(document.text.attribute(.font, at: i, effectiveRange: nil) as? NSFont)
        let exponent = try #require(document.text.attribute(.font, at: i + 4, effectiveRange: nil) as? NSFont)
        #expect(exponent.fontName == body.fontName)
        #expect(abs(exponent.pointSize - body.pointSize * 0.68) < 0.01)
        #expect(document.text.attribute(.baselineOffset, at: i + 4, effectiveRange: nil) as? CGFloat == 5)
    }

    /// A list's items with their markers, an item's items under it; a
    /// divider a rule over what follows; a quotation set in.
    @Test func listsDividersAndQuotationsAreDrawn() throws {
        let blocks = #"""
        [{"type":"list","listType":"numbered","items":[
           {"content":{"text":"Pishon"},"children":[{"content":{"text":"Havilah"}}]},
           {"content":{"text":"Gihon"}}]},
         {"type":"thematic-break"},
         {"type":"blockquote","content":{"text":"A river went out of Eden."}}]
        """#
        let document = build([unit(blocks: blocks)])
        let string = document.text.string as NSString
        #expect(string.range(of: "1.\tPishon").location != NSNotFound)
        #expect(string.range(of: "•\tHavilah").location != NSNotFound)
        #expect(string.range(of: "2.\tGihon").location != NSNotFound)
        let havilah = try range(of: "Havilah", in: document)
        let pishon = try range(of: "Pishon", in: document)
        let inner = try #require(document.text.attribute(.paragraphStyle, at: havilah.location, effectiveRange: nil) as? NSParagraphStyle)
        let outer = try #require(document.text.attribute(.paragraphStyle, at: pishon.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(outer.headIndent == 22)
        #expect(inner.firstLineHeadIndent == 22)
        #expect(inner.headIndent == 44)
        // An explicit bullet fits the old indent and draws exactly like the default.
        let unlabeled = #"[{"type":"list","items":[{"content":{"text":"Plain"}}]}]"#
        let labeled = #"[{"type":"list","items":[{"label":"•","content":{"text":"Plain"}}]}]"#
        let plain = build([unit(blocks: unlabeled)])
        let printed = build([unit(blocks: labeled)])
        let item = try range(of: "•\tPlain", in: plain)
        let explicit = try range(of: "•\tPlain", in: printed)
        #expect(plain.text.attributedSubstring(from: item).isEqual(to: printed.text.attributedSubstring(from: explicit)))
        let quotation = try range(of: "A river", in: document)
        // The divider before it is a paragraph of its own.
        let divider = (document.text.string as NSString).range(of: "\u{FFFC}")
        #expect(divider.location != NSNotFound && divider.location < quotation.location)
        #expect(document.text.attribute(.attachment, at: divider.location, effectiveRange: nil) is CommentaryRuleAttachment)
        let quoted = try #require(document.text.attribute(.paragraphStyle, at: quotation.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(quoted.headIndent > 0)
    }

    /// A figure, table or picture is not the pane's text: it is drawn by a
    /// view (`CommentaryBlockAttachmentTests`), one attachment character
    /// after the prose before it.
    @Test func otherBlocksAreNotText() throws {
        let blocks = #"""
        [{"type":"paragraph","content":{"text":"Before the chart."}},
         {"type":"figure","id":"c1","title":{"text":"Rivers of Eden"},"children":[
           {"type":"table","columnCount":2,"rows":[
             {"cells":[{"column":0,"content":{"text":"River"},"header":true},{"column":1,"content":{"text":"Land"},"header":true}]},
             {"cells":[{"column":0,"content":{"text":"Pishon"}},{"column":1,"content":{"text":"Havilah"}}]}]}]}]
        """#
        let document = build([unit(blocks: blocks)])
        let string = document.text.string as NSString
        for word in ["Rivers of Eden", "Pishon", "Havilah"] {
            #expect(string.range(of: word).location == NSNotFound, "\(word)")
        }
        let before = string.range(of: "Before the chart.")
        let attachment = string.range(of: "\u{FFFC}")
        #expect(before.location != NSNotFound && attachment.location > before.location)
    }

    /// The unit's other columns keep their place: a verse unit's
    /// introduction before its blocks, drawn as before.
    @Test func otherColumnsKeepTheirPlace() throws {
        let blocks = #"[{"type":"paragraph","content":{"text":"From the blocks."}}]"#
        let document = build([unit(blocks: blocks, introduction: "An introduction.")])
        let string = document.text.string as NSString
        #expect(string.range(of: "An introduction.").location < string.range(of: "From the blocks.").location)
    }

    /// Blocks that draw nothing leave the unit to its stored text, as core's
    /// parts say.
    @Test func blocksThatDrawNothingLeaveTheText() throws {
        let document = build([unit(blocks: #"[{"type":"paragraph","content":{"text":""}}]"#, commentary: "The stored words.")])
        #expect((document.text.string as NSString).range(of: "The stored words.").location != NSNotFound)
    }
}
