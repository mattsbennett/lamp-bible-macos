import AppKit
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A key and a table are each read out as a named group whose parts stay
/// their own elements. Combined into one element and given a label, the
/// label replaced every part's words: VoiceOver heard "Key" and none of
/// the titles, "Table" and none of the cells.
///
/// Hosted, a test process gets no accessibility tree (a key's hosting view
/// reports one group with no children whichever way it is built), so this
/// reads SwiftUI's own description of the view: the modifiers it is built
/// from, with the child behaviour named in their types.
@MainActor
struct BookLegendKeyAccessibilityTests {
    private static func described<Content: View>(_ view: Content) -> String {
        var text = ""
        dump(view, to: &text, maxDepth: 60)
        return text
    }

    private static let entries = [
        LampBookLegendEntry(label: "good-king", title: "Did right"),
        LampBookLegendEntry(label: "bad-king", title: "Did evil"),
    ]

    @Test func theKeyIsAGroupNamedKeyWhoseTitlesStayReadable() {
        let body = Self.described(BookLegendKeyView(entries: Self.entries).body)
        #expect(body.contains("AccessibilityChildBehavior.Contain"))
        #expect(!body.contains("AccessibilityChildBehavior.Combine"))
        #expect(!body.contains("AccessibilityChildBehavior.Ignore"))
        #expect(body.contains("\"Key\""))
        // Each title is its own text in the group.
        for entry in Self.entries {
            #expect(body.contains("title: \"\(entry.title)\""))
        }
    }

    @Test func aTableIsAGroupNamedTableWhoseCellsStayReadable() {
        let document = BookSectionReaderDocument(
            sectionID: "section", moduleID: "book",
            contentJSON: #"[{"type":"table","rows":[{"cells":[{"content":{"text":"Asa"},"column":0}],"label":"good-king"}]}]"#,
            footnotesJSON: nil, mediaJSON: nil
        )
        let block = document.decoded.blocks[0]
        let table = BookTableBlockView(
            rows: block.rows, columnCount: block.columnCount, document: document,
            fontSize: 16, lineSpacing: 5, typeface: .serif, selectFootnote: { _ in },
            legend: Self.entries
        )
        let body = Self.described(table.body)
        #expect(body.contains("AccessibilityChildBehavior.Contain"))
        #expect(!body.contains("AccessibilityChildBehavior.Combine"))
        #expect(body.contains("\"Table\""))
    }
}
