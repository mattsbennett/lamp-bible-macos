import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A translator's note drawn styled (`ReaderFootnoteStyling`), as the
/// reader's panel and the Verse inspector draw it: italic, bold, small
/// capitals, a passage and a link each carrying its role, as the book
/// reader's text does; a link to a place that cannot be opened drawn plain;
/// a passage previewed in the note's own translation.
///
/// These run the styling and the preview's choice of translation on a note
/// compiled into a temporary library. The SwiftUI views around them
/// (`ReaderFootnoteText`, the panel, the inspector), and the read of which
/// places can be opened, are not run.
struct TranslationNoteStylingTests {
    /// Core's own fixture (`LampTranslationNoteReaderTests`): verse 1's
    /// second note is "Gk. lógos; the LORD, as Gen. 1:1; see the
    /// introduction", its ó an o and a combining acute (a JSON escape, so no
    /// editor composes it), so each span after it counts one code point more
    /// than Characters: bold, italic, small capitals, a passage and a link
    /// to a book.
    private static let source = #"""
        {
          "meta": {
            "schemaVersion": "1.0", "id": "NOTE", "type": "translation",
            "name": "Notes", "abbreviation": "NTE", "language": "en"
          },
          "books": [{
            "id": "John", "name": "John", "number": 43, "testament": "NT",
            "chapters": [{
              "chapter": 1,
              "verses": [
                {"v": 1, "ref": 43001001,
                 "content": {"text": "In the beginning was the Word", "footnote_refs": [{"id": "f1", "offset": 29}, {"id": "f2", "offset": 29}]},
                 "footnotes": [
                   {"id": "f1", "content": "Or the Logos"},
                   {"id": "f2", "type": "explanation", "content": {
                     "text": "Gk. lo\u0301gos; the LORD, as Gen. 1:1; see the introduction",
                     "annotations": [
                       {"type": "bold", "start": 0, "end": 3},
                       {"type": "italic", "start": 4, "end": 10},
                       {"type": "smallcaps", "start": 17, "end": 20},
                       {"type": "scripture", "start": 25, "end": 33, "data": {"sv": 1001001}},
                       {"type": "link", "start": 43, "end": 55, "data": {"target": {"kind": "book", "module": "STUDY", "section": "intro"}}}
                     ]}}
                 ]}
              ]
            }]
          }]
        }
        """#

    private static func note() async throws -> LampVerseFootnote {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-note-styling-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let moduleURL = folder.appendingPathComponent("NOTE.lamp")
        _ = try LampModuleCompiler().compile(data: Data(source.utf8), sourceFilename: "NOTE.json", destinationURL: moduleURL)
        let library = LampLibrary(rootURL: folder.appendingPathComponent("Library"))
        _ = try await library.install(from: moduleURL)
        let apparatus = try await library.chapterApparatus(moduleID: "NOTE", bookNumber: 43, chapterNumber: 1)
        return try #require(apparatus.first?.footnotes.last)
    }

    /// The words each role covers, a stretch of runs in a row with one
    /// role read as one: the styler cuts runs where other attributes change.
    private func roles(_ text: AttributedString) -> [String: [String]] {
        var found: [String: [String]] = [:]
        var previous: Set<String> = []
        for run in text.runs {
            let words = String(text[run.range].characters)
            var here: Set<String> = []
            if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true { here.insert("bold") }
            if run.inlinePresentationIntent?.contains(.emphasized) == true { here.insert("italic") }
            if run.bookSmallCaps == true { here.insert("smallcaps") }
            if let url = run.link {
                switch BookTextLink(url: url) {
                case .passage?: here.insert("passage")
                case .place?: here.insert("place")
                default: here.insert("other")
                }
            }
            for role in here {
                if previous.contains(role), var pieces = found[role], let last = pieces.popLast() {
                    found[role] = pieces + [last + words]
                } else {
                    found[role, default: []].append(words)
                }
            }
            previous = here
        }
        return found
    }

    @Test func eachStyleCarriesItsRole() async throws {
        let note = try await Self.note()
        let styled = ReaderFootnoteStyling.styled(note, translationID: "NOTE") { _ in true }
        #expect(String(styled.characters) == note.content)
        #expect(roles(styled) == [
            "bold": ["Gk."],
            "italic": ["lo\u{301}gos"],
            "smallcaps": ["ORD"],
            "passage": ["Gen. 1:1"],
            "place": ["introduction"],
        ])
        #expect(ReaderFootnoteStyling.links(in: note, translationID: "NOTE")
            == [.book(moduleID: "STUDY", sectionID: "intro", anchor: nil)])
    }

    /// A link to a place that cannot be opened — a module not installed —
    /// is drawn as plain words; the rest of the note is styled as before.
    @Test func aLinkToAModuleNotInstalledIsDrawnPlain() async throws {
        let note = try await Self.note()
        let styled = ReaderFootnoteStyling.styled(note, translationID: "NOTE") { _ in false }
        #expect(String(styled.characters) == note.content)
        #expect(roles(styled)["place"] == nil)
        #expect(roles(styled)["passage"] == ["Gen. 1:1"])
        #expect(styled.runs.allSatisfy { $0.bookLinkTarget == nil })
    }

    /// A passage in a note is previewed in the translation whose note it
    /// is: a companion's in the companion's, unmapped.
    @Test func aCompanionNotesPassageNamesTheCompanion() throws {
        let scripture = try #require(ScriptureAnnotationLink(startReference: 1_001_001))
        let shown = ReaderFootnoteStyling.preview(scripture, translationID: "BSB")
        #expect(shown.translationID == "BSB")
        #expect(shown.link.startReference == 1_001_001)
    }
}
