import AppKit
import Foundation
import LampCore
import Testing
@testable import LampBibleMacSupport

struct AgentProseTextTests {
    private let reply = """
    ## Gideon's call

    He is threshing **wheat** in a *winepress*, hiding from Midian.

    - The angel greets him
    - Gideon asks for a sign

    > Surely I will be with thee.

    | Verse | Theme |
    | --- | --- |
    | 6:12 | Greeting |
    | 6:16 | Presence |

    ```swift
    print("code")
    ```

    After the code.
    """

    @Test func codeBlocksSplitTheReplyIntoProseRuns() {
        let segments = AgentProseText.segments(of: reply)
        #expect(segments.count == 3)
        guard case .prose = segments[0], case .code(let language, let code) = segments[1], case .prose = segments[2] else {
            Issue.record("unexpected segments: \(segments)"); return
        }
        #expect(language == "swift")
        #expect(code.contains("print"))
    }

    @Test func everyWordIsKeptInOrderAsOneSelectableText() throws {
        guard case .prose(let blocks) = AgentProseText.segments(of: reply).first else {
            Issue.record("no prose"); return
        }
        let text = AgentProseText.attributedString(for: blocks).string
        let expected = ["Gideon's call", "threshing wheat in a winepress", "•\tThe angel greets him",
                        "•\tGideon asks for a sign", "Surely I will be with thee.", "Verse", "Theme",
                        "6:12", "Greeting", "6:16", "Presence"]
        var cursor = text.startIndex
        for piece in expected {
            let found = try #require(text.range(of: piece, range: cursor..<text.endIndex), "missing or out of order: \(piece)")
            cursor = found.upperBound
        }
        // The Markdown markers themselves are not shown.
        #expect(!text.contains("**") && !text.contains("##") && !text.contains("|"))
        #expect(!text.hasSuffix("\n"))
    }

    @Test func emphasisLinksAndCodeKeepTheirStyle() throws {
        let line = AgentProseText.inline(
            "Read **this**, *that*, `code` and [the reader](lamp://read/43003016).",
            font: .systemFont(ofSize: 13),
            color: .labelColor
        )
        let text = line.string as NSString
        func font(at word: String) -> NSFont? {
            line.attribute(.font, at: text.range(of: word).location, effectiveRange: nil) as? NSFont
        }
        #expect(font(at: "this")?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(font(at: "that")?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        #expect(font(at: "code")?.isFixedPitch == true)
        let link = line.attribute(.link, at: text.range(of: "the reader").location, effectiveRange: nil) as? URL
        #expect(link?.absoluteString == "lamp://read/43003016")
    }

    /// Struck and underlined words as a writing stores them, `~~` and
    /// `<u>`: drawn as strikethrough and underline, the tags left out.
    @Test func strikethroughAndUnderlineAreDrawnNotWritten() throws {
        let line = AgentProseText.attributedString(
            for: LampProse.blocks("One ~~two~~ <u>three</u> four.")
        )
        let text = line.string as NSString
        #expect(line.string == "One two three four.")
        func value(_ key: NSAttributedString.Key, at word: String) -> Int? {
            line.attribute(key, at: text.range(of: word).location, effectiveRange: nil) as? Int
        }
        #expect(value(.strikethroughStyle, at: "two") == NSUnderlineStyle.single.rawValue)
        #expect(value(.underlineStyle, at: "three") == NSUnderlineStyle.single.rawValue)
        #expect(value(.underlineStyle, at: "four") == nil)
        #expect(value(.underlineStyle, at: "two") == nil)
    }

    /// A reply is remembered by its text, because the panel asks for it on
    /// every redraw. The risk of that is a reply drawn as another one, so
    /// what is checked here is that the reading always matches the text —
    /// including past the point where the oldest readings are let go.
    @Test func arememberedReplyIsAlwaysTheRightOne() {
        let texts = (0..<40).map { "Reply **\($0)**\n\n- item \($0)\n\n```\ncode \($0)\n```" }
        // Read once in order, then again out of order: whatever is recalled
        // and whatever is read afresh must both be this reply's.
        for text in texts { _ = AgentProseText.segments(of: text) }
        for (index, text) in texts.enumerated().reversed() {
            let segments = AgentProseText.segments(of: text)
            guard case .prose(let blocks) = segments.first,
                  case .code(_, let code) = segments.last
            else { return #expect(Bool(false), "unexpected shape for \(index)") }
            #expect(code == "code \(index)")
            #expect(AgentProseText.attributedString(for: blocks).string.contains("Reply \(index)"))
        }
        // The same text twice reads the same.
        #expect(AgentProseText.segments(of: texts[0]) == AgentProseText.segments(of: texts[0]))
        // A reply that grows is not confused with the one it grew from.
        let growing = texts[0] + "\n\nAnd a last word."
        #expect(AgentProseText.segments(of: growing) != AgentProseText.segments(of: texts[0]))
    }

    /// A reply read as it arrives says exactly what it says when it is
    /// read whole — including that its prose is one run, so a selection
    /// still carries from a paragraph into the list under it.
    @Test func areplyReadAsItArrivesReadsAsItDoesWhole() {
        let whole = """
            # Gideon's call

            He was threshing wheat in a winepress.

            - The angel greets him
            - Gideon asks for a sign

            ```swift
            print("peace")
            ```

            > Surely I will be with thee.

            The last word.
            """
        // Every length the reply passes through on its way in.
        for end in stride(from: 1, through: whole.count, by: 7) {
            let sofar = String(whole.prefix(end))
            #expect(
                AgentProseText.segments(of: sofar) == AgentProseText.segments(of: sofar),
                "unstable at \(end)"
            )
        }
        let segments = AgentProseText.segments(of: whole)
        // One prose run before the code and one after, not a run per block.
        let prose = segments.filter { if case .prose = $0 { return true } else { return false } }
        #expect(prose.count == 2, "prose came in \(prose.count) runs")
        let text = AgentProseText.attributedString(
            for: segments.compactMap { if case .prose(let b) = $0 { return b } else { return nil } }
                .flatMap { $0 }
        ).string
        for piece in ["Gideon's call", "threshing wheat", "The angel greets him",
                      "Surely I will be with thee.", "The last word."] {
            #expect(text.contains(piece), "lost: \(piece)")
        }
    }

    @Test func tablesAreRealTableCells() throws {
        let cells: (String) -> LampProseText = { LampProseText(AttributedString($0)) }
        let text = AgentProseText.attributedString(for: [.table(
            headers: ["A", "B"].map(cells), rows: [["1", "2"].map(cells)]
        )])
        let style = try #require(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let cell = try #require(style.textBlocks.first as? NSTextTableBlock)
        #expect(cell.table.numberOfColumns == 2)
    }
}

extension AgentProseTextTests {
    private func prose(_ markdown: String) throws -> NSAttributedString {
        guard case .prose(let blocks) = AgentProseText.segments(of: markdown).first else {
            throw CancellationError()
        }
        return AgentProseText.attributedString(for: blocks)
    }

    @Test func copiedTablesAreTabSeparatedRows() throws {
        let text = try prose("> Quoted.\n\n| Verse | Theme |\n| --- | --- |\n| 6:12 | |\n| 6:16 | Presence |\n\nAfter.")
        let all = AgentProseText.plainText(of: text, in: NSRange(location: 0, length: text.length))
        // The spacing line between the quote and the table isn't copied.
        #expect(all == "Quoted.\nVerse\tTheme\n6:12\t\n6:16\tPresence\nAfter.")
    }

    @Test func copiedListMarkersAreFollowedByASpace() throws {
        let text = try prose("- One\n- Two\n  - Under two")
        let all = AgentProseText.plainText(of: text, in: NSRange(location: 0, length: text.length))
        #expect(all == "• One\n• Two\n  • Under two")
    }

    @Test func aPartialSelectionCopiesOnlyWhatIsSelected() throws {
        let text = try prose("First paragraph.\n\nSecond paragraph.")
        let string = text.string as NSString
        let start = string.range(of: "paragraph.").location
        let end = NSMaxRange(string.range(of: "Second"))
        let copied = AgentProseText.plainText(of: text, in: NSRange(location: start, length: end - start))
        #expect(copied == "paragraph.\nSecond")
    }
}

extension AgentProseTextTests {
    @Test func quoteBarsFollowLightAndDarkMode() throws {
        let text = try prose("> Quoted.")
        let style = try #require(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let bar = try #require(style.textBlocks.first?.borderColor(for: .minX))
        func brightness(in name: NSAppearance.Name) -> CGFloat {
            var value: CGFloat = -1
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                value = bar.usingColorSpace(.deviceRGB)!.brightnessComponent
            }
            return value
        }
        #expect(brightness(in: .aqua) < 0.5)
        #expect(brightness(in: .darkAqua) > 0.5)
    }
}
