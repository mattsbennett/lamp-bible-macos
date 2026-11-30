import Foundation
import LampModuleKit
import Testing
@testable import LampBibleMacSupport
import LampCore

/// A quiz annotation's `start` and `end` count code points into its text
/// (`quiz_schema.json`; the writer takes Python string positions). Read by
/// Character, as the quiz page used to, a reference after a combining mark
/// or an emoji is linked a letter or more late.
struct QuizAnnotatedTextTests {
    /// The words each link covers, in order, and the passage it opens.
    private func links(_ text: AttributedString) -> [(words: String, start: Int)] {
        text.runs.compactMap { run in
            guard let url = run.link, let link = ScriptureAnnotationLink(url: url) else { return nil }
            return (String(text[run.range].characters), link.startReference)
        }
    }

    /// A reference to `reference` over the code points of `words` in `text`.
    private func annotation(_ words: String, in text: String, reference: Int = 28_003_001) -> LampVerseAnnotation {
        let start = LampVerseOffsets(text).scalarOffset(ofUTF16: (text as NSString).range(of: words).location)!
        return LampVerseAnnotation(
            kind: "scripture", startOffset: start, endOffset: start + words.unicodeScalars.count,
            startReference: reference
        )
    }

    @Test func aReferenceAfterACombiningMarkIsLinkedOnItsWords() {
        // "café" with its accent a mark of its own: one Character, two code points.
        let text = "Cafe\u{301} and wine: see Hosea 3:1 and Hosea 3:2."
        let first = annotation("Hosea 3:1", in: text)
        let characters = text.distance(from: text.startIndex, to: text.range(of: "Hosea 3:1")!.lowerBound)
        #expect(first.startOffset == characters + 1, "counted in code points, one past the Characters")
        let found = links(QuizAnnotatedText.attributed(text, annotations: [
            first, annotation("Hosea 3:2", in: text, reference: 28_003_002),
        ]))
        #expect(found.map(\.words) == ["Hosea 3:1", "Hosea 3:2"])
        #expect(found.map(\.start) == [28_003_001, 28_003_002])
    }

    @Test func aReferenceAfterAnEmojiIsLinkedOnItsWords() {
        // A family: five code points joined into one Character.
        let text = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} John 3:16"
        let found = links(QuizAnnotatedText.attributed(text, annotations: [annotation("John 3:16", in: text)]))
        #expect(found.map(\.words) == ["John 3:16"])
    }

    /// A range that starts or ends inside a Character covers it whole: never
    /// half an emoji, never a letter without its mark.
    @Test func aRangeInsideACharacterCoversItWhole() {
        let accented = "Se\u{301}e Psalm 1"
        // From the accent alone to the end.
        let fromMark = LampVerseAnnotation(
            kind: "scripture", startOffset: 2, endOffset: accented.unicodeScalars.count, startReference: 19_001_001
        )
        #expect(links(QuizAnnotatedText.attributed(accented, annotations: [fromMark])).map(\.words)
            == ["e\u{301}e Psalm 1"])

        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} x"
        // From inside the family to inside it.
        let inside = LampVerseAnnotation(kind: "scripture", startOffset: 2, endOffset: 3, startReference: 19_001_001)
        #expect(links(QuizAnnotatedText.attributed(family, annotations: [inside])).map(\.words)
            == ["\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"])
    }

    /// A reference ending at the text's end is linked though the text holds
    /// fewer Characters than code points; one reaching past the text, empty,
    /// or naming no passage links nothing.
    @Test func onlyAReferenceInsideTheTextIsLinked() {
        let text = "Pse\u{301}\u{302} 1"
        let end = text.unicodeScalars.count
        #expect(end > text.count)
        let atEnd = LampVerseAnnotation(kind: "scripture", startOffset: 0, endOffset: end, startReference: 19_001_001)
        #expect(links(QuizAnnotatedText.attributed(text, annotations: [atEnd])).map(\.words) == [text])

        let past = LampVerseAnnotation(kind: "scripture", startOffset: 0, endOffset: end + 1, startReference: 19_001_001)
        let empty = LampVerseAnnotation(kind: "scripture", startOffset: 2, endOffset: 2, startReference: 19_001_001)
        let noPassage = LampVerseAnnotation(kind: "scripture", startOffset: 0, endOffset: 2)
        let attributed = QuizAnnotatedText.attributed(text, annotations: [past, empty, noPassage])
        #expect(links(attributed).isEmpty)
        #expect(String(attributed.characters) == text, "the words as given")
    }
}
