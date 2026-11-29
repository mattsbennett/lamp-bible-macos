import AppKit
import Foundation
import Testing
@testable import LampBibleMacSupport

/// A writing chat's links to the writing's own documents
/// (`lamp-bible-core/Documentation/WritingChatLinksPlan.md`).
struct WritingChatLinkSupportTests {
    /// A workspace that does not exist: the match is by path alone, and never
    /// looks at the disk.
    private let documents = WritingChatDocuments(
        workspace: URL(fileURLWithPath: "/nowhere/Library/AgentWorkspaces/Writing/w-1"),
        tabs: ["draft.md": "Main Prose", "notes/outline.md": "Outline"]
    )

    @Test func aLinkToOneOfTheTabsIsItsPlace() {
        let draft = URL(string: "file:///nowhere/Library/AgentWorkspaces/Writing/w-1/draft.md#L36")!
        #expect(documents.place(linkedBy: draft) == .init(relativePath: "draft.md", lines: 36...36))
        #expect(documents.place(linkedBy: "/nowhere/Library/AgentWorkspaces/Writing/w-1/notes/outline.md:4-9")
            == .init(relativePath: "notes/outline.md", lines: 4...9))
        #expect(documents.place(linkedBy: "draft.md:12") == .init(relativePath: "draft.md", lines: 12...12))
        #expect(documents.place(linkedBy: URL(string: "draft.md")!) == .init(relativePath: "draft.md", lines: nil))
    }

    /// Anything but a tab of this writing is left to the file route.
    @Test(arguments: [
        "/nowhere/Library/AgentWorkspaces/Writing/w-1/context/source.md",
        "/nowhere/Library/AgentWorkspaces/Writing/w-1/../w-2/draft.md",
        // Through a symbolic link, `alias/..` need not lead back here.
        "/nowhere/Library/AgentWorkspaces/Writing/w-1/alias/../draft.md",
        "/nowhere/Library/AgentWorkspaces/Writing/w-2/draft.md",
        "file://otherhost/nowhere/Library/AgentWorkspaces/Writing/w-1/draft.md",
        "../w-2/draft.md",
        "notes.md",
        "https://example.com/draft.md",
    ])
    func whatIsNoTabIsNoPlace(link: String) {
        #expect(documents.place(linkedBy: link) == nil)
    }

    /// An encoded `#` is part of the file's name, not a line: the link is to
    /// `draft.md#appendix.md`, which is no tab.
    @Test func anEncodedHashIsPartOfTheName() {
        for link in ["draft.md%23appendix.md", "/nowhere/Library/AgentWorkspaces/Writing/w-1/draft.md%23appendix.md"] {
            #expect(documents.place(linkedBy: URL(string: link)!) == nil, "\(link)")
        }
    }

    /// A label is read whole, whatever styles run through it.
    @Test func aLabelWithStylesInItIsReadWhole() {
        let link = URL(string: "draft.md#L36")!
        let text = NSMutableAttributedString(string: "See ")
        text.append(NSAttributedString(string: "L36 ", attributes: [.link: link, .font: NSFont.systemFont(ofSize: 14)]))
        text.append(NSAttributedString(string: "of the outline", attributes: [.link: link, .font: NSFont.boldSystemFont(ofSize: 14)]))
        text.append(NSAttributedString(string: "."))
        let drawn = documents.relabel(text, bodyFont: .systemFont(ofSize: 14))
        #expect(drawn.string == "See L36 of the outline.")
        let bold = (drawn.string as NSString).range(of: "outline")
        #expect((drawn.attribute(.font, at: bold.location, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
    }

    private func reply(_ markdown: String) -> NSAttributedString {
        AgentProseText.inline(markdown, font: .systemFont(ofSize: 14), color: .labelColor)
    }

    @Test func aFilesNameIsDrawnAsItsTabAndALineAsAMark() {
        let workspace = "file:///nowhere/Library/AgentWorkspaces/Writing/w-1"
        let drawn = documents.relabel(reply(
            "Applied in [draft.md](\(workspace)/draft.md). Trimmed ([L36](\(workspace)/draft.md#L36)) "
                + "and [the legend](\(workspace)/draft.md#L40); see [L3 of the source](\(workspace)/context/a.md#L3)."
        ), bodyFont: .systemFont(ofSize: 14))
        #expect(drawn.string == "Applied in Main Prose. Trimmed (¶) and the legend; see L3 of the source.")
        // Lamp's words are marked as Lamp's; the agent's are not.
        let text = drawn.string as NSString
        #expect(drawn.attribute(WritingChatDocuments.redrawnLabel, at: text.range(of: "Main Prose").location, effectiveRange: nil) != nil)
        #expect(drawn.attribute(WritingChatDocuments.redrawnLabel, at: text.range(of: "the legend").location, effectiveRange: nil) == nil)
        let mark = (drawn.string as NSString).range(of: "¶")
        #expect(drawn.attribute(.toolTip, at: mark.location, effectiveRange: nil) as? String == "Show in Main Prose")
        #expect(drawn.attribute(.link, at: mark.location, effectiveRange: nil) != nil)
    }

    @Test func aFilesNameInCodeIsDrawnAsItsTabAndLinked() throws {
        let drawn = documents.relabel(reply("Edited `outline.md` and `other.md`."), bodyFont: .systemFont(ofSize: 14))
        #expect(drawn.string == "Edited Outline and other.md.")
        let outline = (drawn.string as NSString).range(of: "Outline")
        let link = try #require(drawn.attribute(.link, at: outline.location, effectiveRange: nil) as? URL)
        #expect(documents.place(linkedBy: link) == .init(relativePath: "notes/outline.md", lines: nil))
    }
}
