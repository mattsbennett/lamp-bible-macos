import Foundation
import Testing
@testable import LampBibleMacSupport

struct WritingStatisticsTests {
    @Test func countsPlainProse() {
        let statistics = WritingStatistics.measuring(markdown: "The Lord is my shepherd")

        #expect(statistics.wordCount == 5)
    }

    @Test func emphasisDoesNotChangeTheWordCount() {
        let plain = WritingStatistics.measuring(markdown: "grace and peace to you")
        let emphasised = WritingStatistics.measuring(markdown: "**grace** and _peace_ to you")

        #expect(emphasised.wordCount == plain.wordCount)
    }

    @Test func headingAndQuoteMarkersAreNotWords() {
        let statistics = WritingStatistics.measuring(markdown: """
        ## A Call to Endurance

        > Consider it pure joy
        """)

        #expect(statistics.wordCount == 8)
    }

    /// A footnote's marker is no word, wherever it stands, and an empty
    /// or broken one is text, not a crash.
    @Test func footnoteMarkersAreNotWords() {
        #expect(WritingStatistics.measuring(markdown: "grace upon grace[^1] and truth").wordCount == 5)
        #expect(WritingStatistics.measuring(markdown: "grace upon grace [^note] and truth").wordCount == 5)
        #expect(WritingStatistics.measuring(markdown: "a [^] b [^ c").wordCount == 3)
    }

    /// The body alone leaves out headings and the footnotes under the prose,
    /// a definition's continued lines with it; the whole count keeps both.
    @Test func theBodyLeavesOutHeadingsAndFootnotes() {
        let statistics = WritingStatistics.measuring(markdown: """
        # The Weight of Glory

        Grace upon grace[^1] and truth.

        ## Second Part

        Four words stand here.
        #hashtag is prose, not a heading.

        [^1]: John one sixteen,
            continued on this line.
        """)

        #expect(statistics.bodyWordCount == 5 + 4 + 6)
        #expect(statistics.wordCount == 4 + 5 + 2 + 4 + 6 + 3 + 4)
    }

    /// The count chosen is the count the reading time is made from.
    @Test func theReadingTimeFollowsTheCountChosen() {
        let heading = String(repeating: "word ", count: 200)
        let statistics = WritingStatistics.measuring(markdown: "# \(heading)\n\n" + String(repeating: "body ", count: 200))
        #expect(statistics.counted(everything: true).wordCount == 400)
        #expect(statistics.counted(everything: false).wordCount == 200)
        #expect(statistics.counted(everything: true).readingMinutes(wordsPerMinute: 200) == 2)
        #expect(statistics.counted(everything: false).readingMinutes(wordsPerMinute: 200) == 1)
    }

    /// A selection is plain text: split on white space, a line break a
    /// break, with nothing in it read as Markdown.
    @Test func plainTextIsCountedAsItStands() {
        #expect(WritingStatistics.words(inPlainText: "So loved the world, that he gave") == 7)
        #expect(WritingStatistics.words(inPlainText: "first\nsecond") == 2)
        #expect(WritingStatistics.words(inPlainText: "**not** markdown") == 2)
        #expect(WritingStatistics.words(inPlainText: "  \n ") == 0)
    }

    /// Read as the page reads Markdown: Windows line endings, an underlined
    /// heading, a heading in a quote, and a code block's `#` and `[^1]:`.
    @Test func theBodyIsReadAsThePageReadsIt() {
        let crlf = WritingStatistics.measuring(markdown: "# Title\r\n\r\nThree body words.\r\n")
        #expect(crlf.bodyWordCount == 3)
        let setext = WritingStatistics.measuring(markdown: "Two words\n=========\n\nOne.")
        #expect(setext.bodyWordCount == 1)
        let quoted = WritingStatistics.measuring(markdown: "> # Quoted heading\n> Quoted prose here.")
        #expect(quoted.bodyWordCount == 3)
        let code = WritingStatistics.measuring(markdown: "```\n# not a heading\n[^1]: not a note\n```")
        #expect(code.bodyWordCount == 6, "its words, not a marker")
        let marker = WritingStatistics.measuring(markdown: "# Title\n\none [^1] two\n\n[^1]: note")
        #expect(marker.bodyWordCount == 2, "a marker standing alone is no word")
    }

    @Test func listBulletsAreNotWords() {
        let statistics = WritingStatistics.measuring(markdown: """
        - first point
        - second point
        """)

        #expect(statistics.wordCount == 4)
    }

    @Test func linkLabelsCountButTheirTargetsDoNot() {
        let statistics = WritingStatistics.measuring(
            markdown: "See [Romans 15:4](lampbible://read?reference=45015004) today"
        )

        // "See", "Romans", "15:4", "today"
        #expect(statistics.wordCount == 4)
    }

    @Test func imagesContributeNoWords() {
        let statistics = WritingStatistics.measuring(
            markdown: "![a photograph of the hills](lamp-media://abc/hills.png)"
        )

        #expect(statistics.wordCount == 0)
    }

    @Test func horizontalRulesContributeNoWords() {
        let statistics = WritingStatistics.measuring(markdown: """
        one

        ---

        two
        """)

        #expect(statistics.wordCount == 2)
    }

    @Test func anEmptyDraftReportsNothingToRead() {
        let statistics = WritingStatistics.measuring(markdown: "   \n\n  ")

        #expect(statistics.wordCount == 0)
        #expect(statistics.readingMinutes == 0)
        #expect(statistics.readingTimeDescription == "—")
    }

    @Test func shortWritingStillRoundsUpToAMinute() {
        let statistics = WritingStatistics(wordCount: 12, characterCount: 60)

        #expect(statistics.readingMinutes == 1)
        #expect(statistics.readingTimeDescription == "1 min read")
    }

    @Test func readingTimeFollowsTheWordCount() {
        let statistics = WritingStatistics(wordCount: 2_000, characterCount: 10_000)

        #expect(statistics.readingMinutes == 10)
        #expect(statistics.readingTimeDescription == "10 min read")
    }

    /// A talk is written to be spoken: the same words take half as long again
    /// out loud, so one figure cannot answer both questions.
    @Test func readingAloudTakesLongerThanReadingSilently() {
        let statistics = WritingStatistics(wordCount: 2_000, characterCount: 10_000)

        #expect(statistics.readingMinutes(mode: .silent) == 10)
        #expect(statistics.readingTimeDescription(mode: .silent) == "10 min read")
        #expect(statistics.readingMinutes(mode: .aloud) == 15)
        #expect(statistics.readingTimeDescription(mode: .aloud) == "15 min aloud")
    }

    @Test func followsTheRateSetForThatPace() {
        let statistics = WritingStatistics(wordCount: 1_200, characterCount: 6_000)

        #expect(statistics.readingTimeDescription(mode: .aloud, wordsPerMinute: 120) == "10 min aloud")
        #expect(statistics.readingTimeDescription(mode: .aloud, wordsPerMinute: 60) == "20 min aloud")
        // A rate from an older version or another device must not divide by
        // zero or turn the estimate negative.
        #expect(statistics.readingTimeDescription(mode: .silent, wordsPerMinute: 0) == "1200 min read")
    }

    @Test func eachPaceKeepsItsOwnRateAndFallsBackToSilent() {
        #expect(LampReadingMode.silent.wordsPerMinuteKey == "writing.wordsPerMinute.silent")
        #expect(LampReadingMode.aloud.wordsPerMinuteKey == "writing.wordsPerMinute.aloud")
        #expect(LampReadingMode.silent.wordsPerMinuteKey != LampReadingMode.aloud.wordsPerMinuteKey)

        #expect(LampReadingMode(storedValue: "aloud") == .aloud)
        #expect(LampReadingMode(storedValue: nil) == .silent)
        #expect(LampReadingMode(storedValue: "shouted") == .silent)
    }

    @Test func anEmptyDraftReportsNothingAtEitherPace() {
        let statistics = WritingStatistics(wordCount: 0, characterCount: 0)

        #expect(statistics.readingTimeDescription(mode: .aloud) == "—")
        #expect(statistics.readingMinutes(mode: .aloud) == 0)
    }

    @Test func snippetsStripMarkdownSyntax() {
        let snippet = WritingStatistics.snippet(from: """
        ## The Weight of Small Obedience

        Faithfulness is rarely **dramatic**.
        """)

        // The heading has no closing punctuation, so a dot parts it from the
        // sentence after it.
        #expect(snippet == "The Weight of Small Obedience · Faithfulness is rarely dramatic.")
    }

    /// Strikethrough and underline as a writing stores them, `~~` and
    /// `<u>`, which a row showed as written. A lone tilde is a tilde.
    @Test func snippetsStripStrikethroughAndUnderline() {
        let snippet = WritingStatistics.snippet(from: "One ~~two~~ <u>three</u>, <U>four</U>, about ~5 <x>.")
        #expect(snippet == "One two three, four, about ~5 <x>.")
        // The tags the editor writes where Markdown's marks would not read back.
        let fallback = WritingStatistics.snippet(from: "See <u>note<s>(old)</s></u><s>copy</s>, <em><s>word</s></em>s and <strong>(x)</strong>y.")
        #expect(fallback == "See note(old)copy, words and (x)y.")
        // A link's label as it reads, with no marks or tags.
        let link = WritingStatistics.snippet(from: "Read [the <u>**new**</u> ~~old~~ page](https://example.com) now.")
        #expect(link == "Read the new old page now.")
        let statistics = WritingStatistics.measuring(markdown: "<u>One</u> ~~two~~ three")
        #expect(statistics.wordCount == 3)
        #expect(statistics.characterCount == "One two three".count)
    }

    /// A tag is looked for a tag's length on, so a line of many `<` and
    /// no `>` is kept as written, and a tag closed beyond that is left.
    @Test func anUnderlineTagIsLookedForOnlyATagsLengthOn() {
        let open = "<u " + String(repeating: "x", count: WritingStatistics.longestTag) + ">"
        #expect(WritingStatistics.snippet(from: "\(open)a</u>", limit: 1000) == "\(open)a")
        let many = String(repeating: "< ", count: 2000)
        #expect(WritingStatistics.snippet(from: many, limit: 10_000) == many.trimmingCharacters(in: .whitespaces))
    }

    @Test func snippetsCollapseBlankLinesRatherThanShowingGaps() {
        let snippet = WritingStatistics.snippet(from: "one.\n\n\ntwo")

        #expect(snippet == "one. two")
    }

    @Test func snippetsClipOnAWordBoundary() {
        let snippet = WritingStatistics.snippet(
            from: "alpha bravo charlie delta echo",
            limit: 14
        )

        // 14 characters lands mid-"charlie"; the break moves back to the space.
        #expect(snippet == "alpha bravo…")
    }

    @Test func shortSnippetsAreNotClipped() {
        let snippet = WritingStatistics.snippet(from: "a short line", limit: 160)

        #expect(snippet == "a short line")
        #expect(!snippet.hasSuffix("…"))
    }

    @Test func snippetsPartLabelsButJoinSentences() {
        let snippet = WritingStatistics.snippet(from: """
        # Class 1
        Judges 6:1-24
        The first sentence ends here.
        And the next follows on.
        """)

        #expect(snippet == "Class 1 · Judges 6:1-24 · The first sentence ends here. And the next follows on.")
    }

    @Test func anEmptyDraftHasNoSnippet() {
        #expect(WritingStatistics.snippet(from: "   \n\n").isEmpty)
    }

    @Test func plainTextDropsLinkTargetsButKeepsLabels() {
        let text = WritingStatistics.plainText(
            from: "See [Romans 15](lampbible://read?reference=45015001) now"
        )

        #expect(text == "See Romans 15 now")
    }

    @Test func wordCountDescriptionIsSingularForOneWord() {
        #expect(WritingStatistics(wordCount: 1, characterCount: 4).wordCountDescription == "1 word")
        #expect(WritingStatistics(wordCount: 2, characterCount: 8).wordCountDescription == "2 words")
    }
}
