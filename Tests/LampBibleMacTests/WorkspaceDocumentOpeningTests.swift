import Foundation
import Testing
@testable import LampBibleMacSupport

/// Tabs beside "Main Prose" used to read as raw filenames, and only the
/// writing's top-level Markdown companions could be opened at all.
struct WorkspaceDocumentTitleTests {
    @Test(arguments: [
        ("outline.md", "Outline"),
        ("deck-format.md", "Deck Format"),
        ("two-column-slides.json", "Two Column Slides"),
        ("validate_deck.py", "Validate Deck"),
        ("presentation.lampdeck", "Presentation"),
        ("deck/lamp-quotation-layout-spec.md", "Lamp Quotation Layout Spec"),
    ])
    func aFilenameReadsAsAName(file: String, title: String) {
        #expect(WorkspaceDocumentTitle.formatted(file) == title)
    }

    /// A word an author capitalised is theirs, not something to retitle.
    @Test(arguments: ["README.md", "AGENTS.md", "SKILL.md", "DEVOTIONAL_ID"])
    func capitalisedNamesAreLeftAsTyped(file: String) {
        let stem = (file as NSString).deletingPathExtension
        #expect(WorkspaceDocumentTitle.formatted(file) == stem.replacingOccurrences(of: "_", with: " "))
    }

    /// `.mcp.json` means something to the person who put it there; "Mcp"
    /// does not.
    @Test func aDotfileKeepsItsNameExactly() {
        #expect(WorkspaceDocumentTitle.formatted(".mcp.json") == ".mcp.json")
        #expect(WorkspaceDocumentTitle.formatted("deck/.gitignore") == ".gitignore")
    }

    @Test func namesThatWouldReadAlikeShowTheirPathsInstead() {
        let titles = WorkspaceDocumentTitle.titles(for: ["outline.md", "deck/outline.md", "notes.md"])
        #expect(titles["outline.md"] == "outline.md")
        #expect(titles["deck/outline.md"] == "deck/outline.md")
        // Untouched: nothing else formats to "Notes".
        #expect(titles["notes.md"] == "Notes")
    }

    @Test func oneFileKeepsItsPrettyTitle() {
        #expect(WorkspaceDocumentTitle.titles(for: ["outline.md"])["outline.md"] == "Outline")
    }
}
