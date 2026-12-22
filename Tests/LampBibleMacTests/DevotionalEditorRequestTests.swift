import Foundation
import Testing
@testable import LampBibleMac

/// What a writing editor is asked to open, as a window's value and as the
/// main window's editing.
struct DevotionalEditorRequestTests {
    /// Two new writings asked for in turn were the same request, so the
    /// second kept the first's editor and typed into the draft it had saved.
    @Test func eachNewWritingIsItsOwnDraft() {
        let first = DevotionalEditorRequest()
        let second = DevotionalEditorRequest()
        #expect(first != second)
        #expect(first.editorIdentity != second.editorIdentity)
        let writing = DevotionalEditorRequest(devotionalID: "gideon")
        #expect(writing.draftID == nil)
        #expect(writing.editorIdentity == "gideon")
        #expect(writing == DevotionalEditorRequest(devotionalID: "gideon"), "a writing asked for again is the same request")
    }

    /// A window with the same value is brought forward rather than opened, so
    /// each blank book reader has a value of its own.
    @Test func eachBlankBookReaderIsAWindowOfItsOwn() throws {
        let blank = BookReaderRequest()
        #expect(blank != BookReaderRequest())
        #expect(try JSONDecoder().decode(BookReaderRequest.self, from: JSONEncoder().encode(blank)) == blank)
        let section = BookReaderRequest(bookID: "atlas", sectionID: "judea")
        #expect(section == BookReaderRequest(bookID: "atlas", sectionID: "judea"), "a book asked for again is the same request")
        let old = #"{"bookID":"atlas","sectionID":"judea"}"#
        #expect(try JSONDecoder().decode(BookReaderRequest.self, from: Data(old.utf8)) == section)
    }

    @Test func aWindowKeptBeforeDraftsComesBack() throws {
        let old = #"{"devotionalID":"gideon","opensAgentPane":true}"#
        let request = try JSONDecoder().decode(DevotionalEditorRequest.self, from: Data(old.utf8))
        #expect(request.devotionalID == "gideon" && request.opensAgentPane && request.draftID == nil)
        let draft = DevotionalEditorRequest()
        #expect(try JSONDecoder().decode(DevotionalEditorRequest.self, from: JSONEncoder().encode(draft)) == draft)
    }
}
