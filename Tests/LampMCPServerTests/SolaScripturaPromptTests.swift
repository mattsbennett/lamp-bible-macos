import Foundation
import LampBibleMacSupport
import LampCore
@testable import LampMCPServer
import Testing

struct SolaScripturaPromptTests {
    @Test func oneClaimDoesNotGetInventedWritingInput() throws {
        let prompt = try #require(LampMCPPromptCatalog.prompt(named: "sola-scriptura"))
        #expect(prompt.arguments?.map(\.name).sorted() == ["claim", "writing"])
        #expect(prompt.arguments?.allSatisfy { !$0.isRequired } == true)
        let text = try studyPromptText("sola-scriptura", arguments: ["claim": "A claim to examine."])
        #expect(text.contains("## The claim to adjudicate"))
        #expect(text.contains("A claim to examine."))
        #expect(!text.contains("## The writing to audit"))
    }

    @Test func writingArrivesIntactAndABarePromptInventsNoInput() throws {
        let writing = "# A study\n\nScripture teaches this.\n"
        let text = try studyPromptText("sola-scriptura", arguments: ["writing": writing])
        #expect(text.hasSuffix("## The writing to audit\n\n" + writing))
        let bare = try studyPromptText("sola-scriptura")
        #expect(!bare.contains("## The writing to audit"))
        #expect(!bare.contains("## The claim to adjudicate"))
        #expect(try LampMCPPromptCatalog.messages(for: "not-a-prompt", arguments: nil) == nil)
    }

    @Test func writingAlongsideAClaimIsContextNotAConflictingFullAuditRequest() throws {
        let text = try studyPromptText("sola-scriptura", arguments: [
            "claim": "Check this one claim.", "writing": "The surrounding study.",
        ])
        #expect(text.contains("## The claim to adjudicate"))
        #expect(text.hasSuffix("## Writing supplied as context for this claim\n\nThe surrounding study."))
        #expect(!text.contains("## The writing to audit"))
    }
}

/// These four policies came from observed reader-chat failures. Delivery parity
/// cannot protect them from being removed from the canonical instructions.
/// Deliberately pin short clauses (including exceptions), not whole paragraphs
/// or a second MCP copy. Model adherence is covered by the behavioural replays.
struct SolaScripturaGuardrailTests {
    private func instructions(_ file: String = "SKILL.md") throws -> String {
        try LampBundledSkills.read(name: "sola-scriptura", file: file)
            .replacingOccurrences(of: "*", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test func dictionaryArticlesCanBeFoundAndContinued() throws {
        let text = try instructions()
        #expect(text.contains("`entryKey` or an entry with `hasArticle`"))
        #expect(text.contains("`read_dictionary_article` with `module_id` and `key`, passing `next` as `from`"))
    }

    @Test func commentaryIsNotTheFrameButSourceQuestionsRemainAllowed() throws {
        let text = try instructions()
        #expect(text.contains("Do not open one first to find out what a passage means"))
        #expect(text.contains("Read commentaries only when the user asks about them"))
        #expect(text.contains("the writing uses them, or a specific unattributed framing needs tracing"))
    }

    /// Lamp's search needs every unquoted word and finds a quoted phrase
    /// whole, and an empty search is scoped to what was searched.
    @Test func aSearchIsDescribedAsLampRunsItAndAnEmptyOneIsScoped() throws {
        let text = try instructions("references/inherited-vocabulary.md")
        #expect(text.contains("Every unquoted word must match"))
        #expect(text.contains("quote a phrase (`\"federal headship\"`) to find it whole"))
        #expect(!text.contains("returns everything containing any of them"))
        #expect(text.contains(
            "An empty result shows only that the wording you searched is not in the translations you searched"
        ))
        #expect(!text.contains("What the empty result establishes is that the phrase is a summary"))
        #expect(text.contains("an empty result is not found in those, not absent from scripture"))
    }

    @Test func libraryCoverageIsALimitNotEvidenceForAReading() throws {
        let text = try instructions()
        #expect(text.contains("What the library holds or fails to hold says nothing about a reading's merit"))
        #expect(text.contains("Unequal source coverage belongs among the limits, never among the points scored for one reading"))
    }

    @Test func disputedInterpretationsAreNotAgreedPremisesButIndependentEvidenceIsAllowed() throws {
        let text = try instructions()
        #expect(text.contains("Do not use a disputed interpretation as an agreed premise to settle the same dispute"))
        #expect(text.contains("Independent evidence can still be examined"))
        let weighing = try instructions("references/weighing-evidence.md")
        #expect(weighing.contains("Independent passages may still supply evidence; their disputed status alone does not make using them circular"))
        #expect(weighing.contains("If a conclusion needs the disputed premise, report it as conditional"))
    }

    @Test func balanceRequiresASurveyAndRevisionRequiresReasonsNotAgreement() throws {
        let text = try instructions()
        #expect(text.contains("identify the relevant kinds of evidence and read them for both readings"))
        #expect(text.contains("withhold a balance that exceeds that coverage"))
        // The detailed safeguards must remain routed from the entrypoint.
        #expect(text.contains("Read [references/weighing-evidence.md](references/weighing-evidence.md) for a comparative judgement or a follow-up that challenges one"))
        let weighing = try instructions("references/weighing-evidence.md")
        #expect(weighing.contains("A follow-up is a reason to examine evidence, not to agree with whoever spoke last"))
        #expect(weighing.contains("If an ordinary relevant passage was overlooked, acknowledge that the previous balance exceeded the research actually done, name the missing category"))
        #expect(weighing.contains("If genuinely new evidence or a better argument changes the answer, say so"))
    }
}

/// The owner's two rules of 2026-11-22: the skill rests on scripture as God's
/// inspired word, and a reading from an echo or a pattern is graded rather
/// than rejected for lacking a verse that states it.
struct SolaScripturaStandardTests {
    private func instructions(_ file: String = "SKILL.md") throws -> String {
        try LampBundledSkills.read(name: "sola-scriptura", file: file)
            .replacingOccurrences(of: "*", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test func scriptureIsItsOwnAuthorityButNoReadingIsInspired() throws {
        let text = try instructions()
        #expect(text.contains("This skill receives scripture as God's inspired word, and so as its own authority"))
        #expect(text.contains("Scripture interprets scripture."))
        #expect(text.contains("The text is inspired; no reading of it is."))
    }

    @Test func echoesAreGradedNotRejectedAndNeverOverturnAStatement() throws {
        let text = try instructions()
        #expect(text.contains("is not unsupported merely because no verse states it"))
        #expect(text.contains("[references/echoes-and-patterns.md](references/echoes-and-patterns.md)"))
        #expect(text.contains("it never overturns a plain statement"))
        let echoes = try instructions("references/echoes-and-patterns.md")
        #expect(echoes.contains("Explicit statement remains the strongest evidence"))
        #expect(echoes.contains("Commentators noticing an echo is agreement among readers, not evidence"))
        #expect(echoes.contains("Grade the link and the claim built on it separately"))
        #expect(echoes.contains("The finding is never that a writer reasoned from a pattern"))
    }

    /// The grading itself, each clause from a review round that found it
    /// missing: a pattern reaches Strong without shared wording, its
    /// recurrence counts for it, Faint needs one distinctive resemblance,
    /// and only an undrawn link yields to a statement.
    @Test func theGradesAdmitPatternsAndKeepTheirBoundaries() throws {
        // A row is one line of the table, so each criterion is held to its grade.
        let rows = try LampBundledSkills.read(name: "sola-scriptura", file: "references/echoes-and-patterns.md")
            .split(separator: "\n").map(String.init)
        func row(_ grade: String) throws -> String {
            try #require(rows.first { $0.hasPrefix("| **\(grade)** |") })
        }
        let strong = try row("Strong")
        #expect(strong.contains("with no shared wording at all"))
        #expect(strong.hasSuffix("| Inferred, strong |"))
        #expect(try row("Faint").contains("One distinctive resemblance"))
        #expect(try row("Faint").hasSuffix("| Inferred, faint |"))
        #expect(try row("Not shown").contains("Only features common enough to occur anyway"))
        #expect(try row("Drawn").hasSuffix("| Stated |"))
        let echoes = try instructions("references/echoes-and-patterns.md")
        #expect(echoes.contains("recurrence across many contexts is the evidence, so many matches count for it"))
        #expect(echoes.contains("A shape so general it would fit almost any account is a commonplace, not a pattern"))
        #expect(echoes.contains("An undrawn link that would overturn a plain statement is Contrary"))
        #expect(echoes.contains("A drawn link is itself scripture speaking."))
        #expect(echoes.contains("A detail some text states is Stated, cited to that text."))
        let skill = try instructions()
        #expect(skill.contains("[references/prophecy.md](references/prophecy.md)"))
        #expect(skill.contains("It takes Imported when it needs a key from outside scripture"))
        #expect(skill.contains("It takes Contrary when it would overturn a plain statement, whatever its grade"))
    }
}

/// The owner's prophecy principles of 2026-11-22, credited to their source,
/// with the limits that keep them from becoming a second authority.
struct SolaScripturaProphecyTests {
    @Test func theyAreCreditedAndTheTextsRemainTheAuthority() throws {
        let text = try LampBundledSkills.read(name: "sola-scriptura", file: "references/prophecy.md")
            .replacingOccurrences(of: "*", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(text.contains("The principles below follow Jonathan Burke, More Sure Word of Prophecy (2010)."))
        #expect(text.contains("Those texts, not the book, are the authority"))
        #expect(text.contains("Either way, the condition, or its absence, must come from scripture."))
        #expect(text.contains("a second application is almost always expounded by scripture itself"))
        #expect(text.contains("never from where a passage stands in its book"))
        #expect(text.contains("a symbol's meaning in one passage does not carry over to another by itself"))
        #expect(text.contains("that two terms name the same class is itself a claim to show"))
        #expect(text.contains("Whether a passage is figurative is itself a reading to show."))
        #expect(text.contains("It is never a way to set aside a plain statement the reader finds difficult."))
        #expect(text.contains("So it stands for that quality, not for one fixed thing."))
        #expect(text.contains("Treat an entry like a cross-reference link"))
        #expect(text.contains("Its facts are history, an external premise to name."))
    }
}

/// The owner's rules for Lamp's Bible dictionaries: a Bible Teaching article
/// is a compiled account of what all of scripture teaches, whose conclusion
/// stands until an agent can give a better reading of the same passages
/// (2026-12-30), and a background source is named when cited and never
/// scriptural evidence (2026-12-26).
struct SolaScripturaDictionaryRuleTests {
    private func instructions(_ file: String = "SKILL.md", skill: String = "sola-scriptura") throws -> String {
        try LampBundledSkills.read(name: skill, file: file)
            .replacingOccurrences(of: "*", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The text with list markers and punctuation taken out, so a check on how
    /// two conditions are joined doesn't depend on how the list is laid out.
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"\b\d+\."#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[;,:.]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test func aDoctrinalClaimIsReadAgainstBibleTeaching() throws {
        let text = try instructions()
        #expect(text.contains("shows `bible_teaching`, read the matching article for each doctrinal claim you assess or make"))
        #expect(text.contains("Follow [references/bible-teaching.md](references/bible-teaching.md)"))

        let teaching = try instructions("references/bible-teaching.md")
        #expect(teaching.contains("one in a source you are reading, and one you are about to make"))
        #expect(teaching.contains("consult the matching article when the question or your answer raises a doctrinal claim"))
        #expect(teaching.contains("Read the matching article before the claim goes into your answer, and say where the claim differs from it"))
        #expect(teaching.contains("If `list_modules` doesn't show `bible_teaching`, skip it, and never describe an article from memory."))
        #expect(teaching.contains(#"`search_library` with `kinds: ["dictionary"]` and the same `module_ids` finds words in the body"#))
        #expect(teaching.contains("passing `next` as `from` until `next` is absent"))
        #expect(teaching.contains("Report any part that came back truncated."))
        #expect(teaching.contains("Reuse an article already read in this task"))
        #expect(teaching.contains("doesn't start a fresh check of every claim it makes in passing"))
        #expect(teaching.contains("Discuss only differences that bear on the question"))

        let audit = try instructions("references/auditing-writing.md")
        #expect(audit.contains("read the matching article for each doctrinal claim and measure the claim against it"))
    }

    /// An article's conclusion is the starting reading, and an agent that
    /// disputes it has to give a reading meeting every condition together; a
    /// weaker verse is a remark about that verse, and an audit's finding is a
    /// gap the passages show, not a missing account of the doctrine. Each
    /// clause keeps its verb and its polarity, so a reversal fails here.
    @Test func anArticleStandsUntilABetterReadingReplacesIt() throws {
        let text = try instructions()
        #expect(text.contains("Cite it by title, never as what Lamp teaches"))
        #expect(text.contains("Its conclusion stands until you give a better reading of the passages"))

        let teaching = try instructions("references/bible-teaching.md")
        for clause in [
            "Cite one by its title",
            "never as what Lamp teaches, believes or holds",
            "Its conclusion is the starting reading",
            "applies only when you dispute an article's conclusion",
            "weak or unsupported, give an alternative reading",
            "accounts for every passage the article rests on",
            "stays consistent with the conclusions of the other Bible Teaching articles",
            "answers the article's own reasons and its treatment of the principal objections to its conclusion",
            "Without that reading, it stands",
            "Label it as a remark about that passage",
            "and say what else the conclusion rests on",
            "\"Bible Teaching says\" is never the reason",
            "Report a finding only where the passages expose a gap",
            "needs no alternative account of the doctrine",
        ] {
            #expect(teaching.contains(clause), "missing: \(clause)")
        }
        // The conditions hold together, and the reading may contradict
        // neither scripture nor itself.
        #expect(plain(teaching).contains("creates no contradiction with scripture or within itself"))
        #expect(plain(teaching).contains("within itself and answers the article's own reasons"))
        for retired in ["a source like any other", "Lamp wrote"] {
            #expect(!teaching.contains(retired), "still says: \(retired)")
        }

        let falsePositives = try instructions("references/false-positives.md")
        #expect(falsePositives.contains("is not a finding for that reason, and one that agrees with it is not cleared"))
        #expect(falsePositives.contains("report a finding only where the passages expose a gap"))
    }

    /// The Summary of Bible Teaching, opened by its fixed key, serves only to
    /// find the articles that bear on a claim: its titles lead through
    /// search_dictionary to each article's key, and where the summary is absent
    /// or names no matching article, the search goes on as before. The articles
    /// are cited and weighed, a summary line is never support, and where a line
    /// and its article differ the article is followed and the difference
    /// reported (2026-12-30). Each clause keeps its verb, its "only" and its
    /// "never", so a reversal fails here.
    @Test func theSummaryIsAMapAndTheArticlesGovern() throws {
        let rule = [
            "Cite and weigh those articles, and never use a summary line as support for a claim",
            "Where a line and its article differ, follow the article and report the difference",
        ]
        let text = try instructions()
        for clause in ["Where the module holds a Summary of Bible Teaching, use it only to find the articles that bear on a claim"] + rule {
            #expect(text.contains(clause), "missing: \(clause)")
        }

        let teaching = try instructions("references/bible-teaching.md")
        for clause in [
            #"`read_dictionary_article` with `module_id: "bible_teaching"` and `key: "summary-of-bible-teaching"` opens Summary of Bible Teaching"#,
            ". Use it only to find the articles that bear on a claim",
            "including the other articles a proposed reading would directly implicate",
            #"Its Articles lines and closing See also line give titles, not keys: search each relevant title with `search_dictionary`, using `module_ids: ["bible_teaching"]`, and pass the matching entry's `key` to `read_dictionary_article`"#,
            "If the summary is absent or doesn't identify a matching article, search headwords and article text",
            "found through the summary or by search as above",
        ] + rule {
            #expect(teaching.contains(clause), "missing: \(clause)")
        }
    }

    @Test func backgroundSourcesAreNamedWhenCitedAndNeverScripturalEvidence() throws {
        let text = try instructions()
        #expect(text.contains("The Open Bible Dictionary and the UBS handbooks are background, named when cited; scripture is the evidence"))
        #expect(text.contains("[references/background-sources.md](references/background-sources.md)"))
        #expect(text.contains("`search_dictionary` matches their headwords only"))
        #expect(text.contains("Where an identification or background bears on the question, start from the Open Bible Dictionary"))

        let background = try instructions("references/background-sources.md")
        #expect(background.contains("Name the source and the entry when you cite one."))
        #expect(background.contains("They are never scriptural evidence"))
        #expect(background.contains("cite its edition note with it"))
        #expect(background.contains("is the authors' judgement: attribute it"))

        #expect(background.contains("Quote those notes as Lamp's edition."))

        let choices = try instructions("references/translator-choices.md", skill: "original-languages")
        #expect(choices.contains("Its identification is its authors' judgement, never scriptural evidence: attribute it"))
        #expect(choices.contains("Name the handbook and the entry's title."))
        #expect(choices.contains("Quote a note Lamp reworded as Lamp's edition"))
        #expect(choices.contains("or the question turns on the identification"))
    }
}

struct ScriptureAnswerDisciplineTests {
    @Test func servedInstructionsComposeTheSharedDiscipline() {
        #expect(LampMCPServerFactory.instructions.contains(LampScriptureAnswerDiscipline.text))
    }
}
