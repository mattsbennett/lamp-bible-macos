import AppKit
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// The notes of a commentary unit drawn by its blocks (M2's second half,
/// step 7): numbered as core numbers them, each drawn after the blocks, and
/// opened from its marker.
@MainActor
struct CommentaryNoteTests {
    private let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)

    private static let blocks = #"""
    [{"type":"paragraph","content":{"text":"In the beginning God created.","footnote_refs":[{"id":"n2","offset":16},{"id":"n1","offset":29},{"id":"gone","offset":29}]}}]
    """#
    private static let notes = #"""
    [{"id":"n1","content":{"text":"Or when God began to create.","annotations":[{"type":"emphasis","start":3,"end":7,"data":{"style":"italic"}}]}},
     {"id":"n2","content":{"text":"Hebrew bereshith; see John 1:1.","annotations":[{"type":"scripture","start":22,"end":30,"data":{"sv":43001001}}]}}]
    """#

    private func unit(blocks: String? = Self.blocks, notes: String? = Self.notes, footnotes: String? = "PLAIN NOTES") -> LampCommentaryUnit {
        LampCommentaryUnit(
            unitID: "v1", moduleID: "ESVSB", moduleName: "ESVSB", bookNumber: 1, chapterNumber: 1,
            startReference: 1_001_001, endReference: nil, unitType: "verse", level: 2,
            commentary: "In the beginning God created.", footnotes: footnotes, orderIndex: 1,
            commentaryJSON: #"{"text":"In the beginning God created."}"#, footnotesJSON: notes, blocksJSON: blocks
        )
    }

    private func build(_ unit: LampCommentaryUnit) -> CommentaryDocument {
        CommentaryDocument.build(title: "Genesis 1", pages: [LampCommentaryPage(units: [unit])], style: style)
    }

    /// Each note after the blocks, by core's number for it, its words
    /// resolved as the blocks' are; the row's notes as one plain text are
    /// not drawn as well.
    @Test func notesAreNumberedAndDrawnAfterTheBlocks() throws {
        let document = build(unit())
        let string = document.text.string as NSString
        #expect(string.range(of: "PLAIN NOTES").location == NSNotFound)
        let first = string.range(of: "1\tOr when God began to create.")
        let second = string.range(of: "2\tHebrew bereshith; see John 1:1.")
        #expect(first.location != NSNotFound && second.location != NSNotFound)
        #expect(string.range(of: "God created.").location < first.location && first.location < second.location)
        let when = string.range(of: "when", range: NSRange(location: first.location, length: first.length))
        let font = try #require(document.text.attribute(.font, at: when.location, effectiveRange: nil) as? NSFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.italic))
        let john = string.range(of: "John 1:1", range: NSRange(location: second.location, length: second.length))
        let link = try #require(document.text.attribute(.link, at: john.location, effectiveRange: nil) as? URL)
        #expect(LampScriptureLink(previewURL: link)?.startReference == 43_001_001)
    }

    /// A marker is the note's number and carries the note; one naming a
    /// note the unit lacks is drawn but opens nothing.
    @Test func markersCarryTheirNotes() throws {
        let document = build(unit())
        let string = document.text.string as NSString
        // "2" after "beginning", offset 16.
        let beginning = string.range(of: "In the beginning")
        try #require(beginning.location != NSNotFound)
        let marker = NSMaxRange(beginning)
        #expect(string.substring(with: NSRange(location: marker, length: 1)) == "2")
        let mark = try #require(document.text.attribute(.lampCommentaryNote, at: marker, effectiveRange: nil) as? CommentaryNoteMark)
        #expect(mark.footnote.id == "n2" && mark.number == 2)
        #expect(mark.document.number(for: "n2") == 2)
        #expect(document.text.attribute(.link, at: marker, effectiveRange: nil) as? URL == CommentaryNoteMark.url)
        // After "created.": "1" for n1, then "•" for the note it lacks.
        let created = string.range(of: "God created.")
        try #require(created.location != NSNotFound)
        let afterCreated = NSMaxRange(created)
        #expect(string.substring(with: NSRange(location: afterCreated, length: 2)) == "1•")
        #expect(document.text.attribute(.lampCommentaryNote, at: afterCreated + 1, effectiveRange: nil) == nil)
        #expect(document.text.attribute(.link, at: afterCreated + 1, effectiveRange: nil) == nil)
    }

    /// A 2.2 unit keeps its notes as it drew them.
    @Test func aUnitWithoutBlocksKeepsItsNotes() {
        let document = build(unit(blocks: nil))
        #expect((document.text.string as NSString).range(of: "PLAIN NOTES").location != NSNotFound)
    }

    /// Clicking a marker in the pane, or one in a block's view, shows its
    /// note.
    @Test func clickingAMarkerShowsItsNote() throws {
        let document = build(unit())
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.layOut()
        var shown: [(String, Int?)] = []
        pane.coordinator.showNote = { footnote, notes, _ in shown.append((footnote.id, notes.number(for: footnote.id))) }
        let beginning = (document.text.string as NSString).range(of: "In the beginning")
        try #require(beginning.location != NSNotFound)
        let marker = NSMaxRange(beginning)
        #expect(pane.coordinator.textView(pane.textView, clickedOnLink: CommentaryNoteMark.url, at: marker))
        #expect(shown.map(\.0) == ["n2"] && shown.first?.1 == 2)
        // A block's marker reaches the pane through the coordinator.
        let mark = try #require(document.text.attribute(.lampCommentaryNote, at: marker, effectiveRange: nil) as? CommentaryNoteMark)
        let n1 = try #require(mark.document.footnotes.first { $0.id == "n1" })
        pane.coordinator.openNote(n1, in: mark.document)
        #expect(shown.map(\.0) == ["n2", "n1"])
        #expect(!pane.switchedToTextKit1)
    }

    /// A note's cross-reference is linked as a citation, in the pane and in
    /// the note's popover; the pane linked it before it drew blocks.
    @Test func aCrossReferenceInANoteIsLinked() throws {
        let notes = #"[{"id":"n1","content":{"text":"Compare Ps 104:2.","annotations":[{"type":"crossref","start":8,"end":16,"data":{"sv":19104002}}]}}]"#
        let blocks = #"[{"type":"paragraph","content":{"text":"Light.","footnote_refs":[{"id":"n1","offset":6}]}}]"#
        let document = build(unit(blocks: blocks, notes: notes))
        let string = document.text.string as NSString
        let psalm = string.range(of: "Ps 104:2")
        try #require(psalm.location != NSNotFound)
        let link = try #require(document.text.attribute(.link, at: psalm.location, effectiveRange: nil) as? URL)
        #expect(LampScriptureLink(previewURL: link)?.startReference == 19_104_002)
        // In the popover, styled by the unit's document.
        let marker = NSMaxRange(string.range(of: "Light."))
        let mark = try #require(document.text.attribute(.lampCommentaryNote, at: marker, effectiveRange: nil) as? CommentaryNoteMark)
        let styled = mark.document.attributedText(for: mark.footnote.content.annotatedText)
        let range = try #require(styled.range(of: "Ps 104:2"))
        let url = try #require(styled[range].runs.first?.link)
        #expect(BookTextLink(url: url) == .passage(try #require(ScriptureAnnotationLink(startReference: 19_104_002, endReference: nil))))
    }

    /// Words a note annotation covers open the note as its marker does,
    /// and are not raised as a marker is.
    @Test func wordsANoteCoversOpenIt() throws {
        let blocks = #"[{"type":"paragraph","content":{"text":"Over the deep.","annotations":[{"type":"footnote","start":5,"end":13,"id":"n1"}]}}]"#
        let document = build(unit(blocks: blocks))
        let string = document.text.string as NSString
        let deep = string.range(of: "the deep")
        try #require(deep.location != NSNotFound)
        #expect(document.text.attribute(.link, at: deep.location, effectiveRange: nil) as? URL == CommentaryNoteMark.url)
        #expect((document.text.attribute(.lampCommentaryNote, at: deep.location, effectiveRange: nil) as? CommentaryNoteMark)?.footnote.id == "n1")
        #expect(document.text.attribute(.baselineOffset, at: deep.location, effectiveRange: nil) == nil)
    }
}
