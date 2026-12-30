import Foundation
import LampBibleMacSupport
import LampCore
@testable import LampMCPServer
import MCP
import Testing

struct OriginalLanguagesPromptTests {
    @Test func passageQuestionAndWritingAreAvailableWithoutRequiringAllThree() throws {
        let prompt = try #require(LampMCPPromptCatalog.prompt(named: "original-languages"))
        #expect(prompt.arguments?.map(\.name).sorted() == ["passage", "question", "writing"])
        #expect(prompt.arguments?.allSatisfy { !$0.isRequired } == true)
        let text = try studyPromptText("original-languages", arguments: [
            "passage": "Romans 8:3", "question": "Why do renderings differ?",
            "writing": "The aorist proves this happened once for all.",
        ])
        #expect(text.contains("## The passage\n\nRomans 8:3"))
        #expect(text.contains("## What is being asked\n\nWhy do renderings differ?"))
        #expect(text.contains("## The writing to audit\n\nThe aorist proves"))
    }

    /// The skills send an agent to the best lexicon the library holds, a reader's
    /// standard lexicon before the bundled ones, and never to Dodson's glosses.
    @Test func lexiconsAreRankedByQualityAndDodsonIsNotNamed() throws {
        let catalog = try #require(LampBundledSkills.catalogURL)
        let files = try #require(FileManager.default.enumerator(at: catalog, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "md" }
        #expect(!files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.lowercased().contains("dodson"), "\(file.lastPathComponent) names Dodson")
            #expect(!text.contains("cannot rank"), "\(file.lastPathComponent) still forbids ranking")
        }
        let originalLanguages = try LampBundledSkills.read(name: "original-languages")
        #expect(originalLanguages.contains("**For a lexicon, use the best one the library holds.**"))
        #expect(originalLanguages.contains("These are the best of the bundled set, not the best there is."))
        let solaScriptura = try LampBundledSkills.read(name: "sola-scriptura")
        #expect(solaScriptura.contains("a standard scholarly\nlexicon the reader has installed comes before the bundled ones"))
    }

    /// Every skill file as a run of words, so a phrase is found across its
    /// line breaks.
    private func words(_ text: String) -> String {
        text.replacingOccurrences(of: "*", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The owner's ranking of 2026-12-26 puts Louw–Nida first for a Greek
    /// word's meaning, so no skill file may still send an agent to Abbott-Smith
    /// as the Greek default.
    @Test func noSkillFileStillMakesAbbottSmithTheGreekDefault() throws {
        let catalog = try #require(LampBundledSkills.catalogURL)
        let files = try #require(FileManager.default.enumerator(at: catalog, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "md" }
        #expect(!files.isEmpty)
        for file in files {
            let text = words(try String(contentsOf: file, encoding: .utf8))
            for phrase in ["`tbesg` for Greek", "for Greek `tbesg`", #""module_ids": ["tbesg"]"#] {
                #expect(!text.contains(phrase), "\(file.lastPathComponent) still makes tbesg the Greek default: \(phrase)")
            }
        }
    }

    /// Louw–Nida first, Abbott-Smith beside it, both ahead of Strong's; a
    /// reader's standard lexicon above them all; the verses Louw–Nida files
    /// under a meaning are its editors' reading; and its wording is Lamp's
    /// adapted edition.
    @Test func louwNidaComesFirstAndItsFilingsAreTheEditorsReading() throws {
        let skill = words(try LampBundledSkills.read(name: "original-languages"))
        #expect(skill.contains("A lexicon's range is not a sense selected for a sentence"))
        #expect(skill.contains("outranks anything bundled"))
        #expect(skill.contains(
            "For Greek, `ubs_greek` (Louw–Nida, in Lamp's adapted edition, New Testament only) comes first for "
                + "meaning and range, with `tbesg` (Abbott-Smith, 1922) beside it for usage history and Septuagint "
                + "and classical background; both come ahead of `strongs_greek`."
        ))
        #expect(skill.contains("For Hebrew, `bdb` (1906) comes ahead of `strongs_hebrew`."))
        #expect(skill.contains("Name the lexicon you used."))
        #expect(skill.contains(
            "A verse Louw–Nida files under a meaning is the editors' reading, not the sense established for that sentence."
        ))
        #expect(skill.contains("[references/lexicons.md](references/lexicons.md)"))

        let lexicons = words(try LampBundledSkills.read(name: "original-languages", file: "references/lexicons.md"))
        #expect(lexicons.contains("outranks every lexicon below"))
        #expect(lexicons.contains("is the editors' reading of the verse, not the sense established for that sentence"))
        #expect(lexicons.contains("a capped list can't show that a verse is unfiled"))
        #expect(lexicons.contains("covers the New Testament only"))
        #expect(lexicons.contains(
            "Lamp reworded or removed the few places where the dictionary presented trinitarian doctrine or "
                + "eternal punishment as a word's meaning."
        ))
        #expect(lexicons.contains("quote it as Lamp's adapted edition"))
        #expect(lexicons.contains(#"πνεῦμα 12.18: "a title for the third person of the Trinity""#))

        let solaScriptura = words(try LampBundledSkills.read(name: "sola-scriptura"))
        #expect(solaScriptura.contains(
            "for Greek, `ubs_greek` (Louw–Nida, Lamp's adapted edition) for meaning and range, with `tbesg` "
                + "(Abbott-Smith, 1922) beside it"
        ))
    }

    /// The safeguards from the review of 2026-12-26: a key one lexicon lacks
    /// is searched by the word, a filing names a verse and not an occurrence,
    /// `tbesg` entries keep their own sources, and an agent that loads only
    /// `sola-scriptura` still gets Louw–Nida's limits.
    @Test func lexiconSafeguardsReachEveryAgentThatReadsALexicon() throws {
        let skill = words(try LampBundledSkills.read(name: "original-languages"))
        #expect(skill.contains(
            "Read [references/lexicons.md](references/lexicons.md) whenever a word's meaning or range bears on the answer."
        ))
        #expect(skill.contains(
            "Check each returned headword against the occurrence's dictionary form: a key can lead to another word. "
                + "Where a lexicon returns nothing or another word, use `search_dictionary` with the dictionary form "
                + "and that lexicon's `module_ids`, and reconcile the entries before quoting a range. Keep the "
                + "occurrence's own key for counts."
        ))
        #expect(skill.contains("In every job, a doctrinal claim cited, shared or suggested"))
        #expect(skill.contains("including one the reader brings to a parsing question"))
        #expect(skill.contains(
            "is read against Bible Teaching, whose conclusion stands until a better reading of the passages replaces it"
        ))
        #expect(skill.contains(
            "Where the dictionary form lists several, as `ἄρρην, ἄρσην` (G730) does, compare and search each separately."
        ))
        #expect(skill.contains("give the date, where known, when a claim leans on the entry"))

        let lexicons = words(try LampBundledSkills.read(name: "original-languages", file: "references/lexicons.md"))
        #expect(lexicons.contains("Check each headword that comes back against the occurrence's dictionary form"))
        #expect(lexicons.contains("both lexicons give G3700 as ὀπτάνομαι"))
        #expect(lexicons.contains("Reconcile the entries, and say which you quote, before giving a range."))
        #expect(lexicons.contains("Keep the occurrence's own key for `analyze_strongs`"))
        #expect(lexicons.contains("but any of them can be missing"))
        #expect(lexicons.contains("Ignore a placeholder such as \"NO DATA YET\""))
        #expect(lexicons.contains("Where an entry gives no usable range, use the next-ranked lexical evidence and say so."))
        #expect(lexicons.contains("Reconcile each lexicon you asked for separately."))
        #expect(lexicons.contains(
            "Split the forms, compare the headwords with each, and search each form separately."
        ))
        #expect(lexicons.contains("Their total is the key's, not the word's."))
        #expect(lexicons.contains(
            "give a word's total only once you have checked which keys and dictionary forms it covers"
        ))
        #expect(lexicons.contains("A filing names a verse, not an occurrence."))
        #expect(lexicons.contains("nor that the editors read one occurrence two ways"))
        #expect(lexicons.contains("`references` is absent for one of two reasons"))
        #expect(lexicons.contains("the output can't say whether they are filed"))
        #expect(lexicons.contains("Attribute each entry to the source it names"))
        #expect(lexicons.contains("so don't claim to have checked it"))

        let example = words(try LampBundledSkills.read(name: "original-languages", file: "references/worked-example.md"))
        #expect(example.contains("A filing names the verse, not the occurrence."))
        #expect(example.contains("Louw–Nida (`ubs_greek`, 2023, Lamp's adapted edition)"))
        let septuagint = words(try LampBundledSkills.read(name: "original-languages", file: "references/septuagint.md"))
        #expect(septuagint.contains(
            "Attribute each note to the source its entry names at its end, or to TBESG where it names none"
        ))

        let audit = words(try LampBundledSkills.read(name: "original-languages", file: "references/auditing-writing.md"))
        #expect(audit.contains(
            "A language audit may leave the other scriptural checks undone, but not the doctrine check the skill "
                + "requires in every job."
        ))
        #expect(audit.contains("as [doctrinal-claims.md](doctrinal-claims.md) says"))
        #expect(audit.contains("Report this as a scriptural assessment in its own section, apart from the language verdicts"))

        let solaScriptura = words(try LampBundledSkills.read(name: "sola-scriptura"))
        #expect(solaScriptura.contains(
            "Louw–Nida covers the New Testament only. A verse it files under a meaning is its editors' reading; a "
                + "filing names a verse, not an occurrence, and a missing or capped (`referencesOmitted`) list doesn't "
                + "show a verse is unfiled."
        ))
        #expect(solaScriptura.contains(
            "`tbesg` is mostly Abbott-Smith, partly Middle Liddell, for usage history and Septuagint and classical "
                + "background; attribute each entry to the source it names, or to TBESG. Name the lexicon you used."
        ))
        #expect(solaScriptura.contains(
            "Reconcile each lexicon you asked for separately: a combined lookup can answer from one alone"
        ))
        #expect(solaScriptura.contains(
            "Check each returned headword against the occurrence's dictionary form from `read_passage` with "
                + "`include_annotations: true`; where it differs or nothing comes back, `search_dictionary` by that "
                + "form with that lexicon's `module_ids`, each form separately where it lists several "
                + "(`ἄρρην, ἄρσην`). Keep the occurrence's key for counts, and call its total the key's, not the word's."
        ))
    }

    /// `sola-scriptura` can be turned off on its own, so `original-languages`
    /// carries its own steps for reading Bible Teaching and its own rule for
    /// quoting a handbook note Lamp reworded, and routes identification
    /// questions to the handbooks.
    @Test func originalLanguagesStandsAloneForDoctrineAndHandbooks() throws {
        let skill = words(try LampBundledSkills.read(name: "original-languages"))
        #expect(skill.contains("follow [references/doctrinal-claims.md](references/doctrinal-claims.md)"))
        #expect(skill.contains("or which animal, plant or made thing a word names, read [references/translator-choices.md]"))

        let doctrine = words(try LampBundledSkills.read(name: "original-languages", file: "references/doctrinal-claims.md"))
        #expect(doctrine.contains("whether or not `sola-scriptura` is on"))
        #expect(doctrine.contains("That includes one the reader brings, even to a parsing question"))
        #expect(doctrine.contains("doesn't start a fresh check of every claim it makes in passing"))
        #expect(doctrine.contains("\"eternal punishment\" is in the body of Hell, not a headword"))
        #expect(doctrine.contains("passing `next` as `from` until `next` is absent"))
        #expect(doctrine.contains("leave the comparison unverified where the missing text matters"))
        for clause in [
            "suggested is read against Bible Teaching",
            "Start from its conclusion",
            "Say where the claim differs from it",
            "discuss only differences that bear on the question",
            "weak or unsupported, give a reading",
            "accounts for every passage the article rests on",
            "stays consistent with the other Bible Teaching articles",
            "creates no contradiction with scripture or within itself",
            "and answers the article's own reasons and its treatment of the principal objections to its conclusion",
            "Otherwise the conclusion stands",
            "is a remark about that passage, not a verdict on the teaching",
            "and say what else the conclusion rests on",
            "a difference from it is not by itself a finding",
            "never \"Bible Teaching says\"",
            "Cite the article by its title, never as what Lamp teaches",
        ] {
            #expect(doctrine.contains(clause), "missing: \(clause)")
        }
        #expect(doctrine.contains("If `list_modules` doesn't show `bible_teaching`, skip this"))

        let choices = words(try LampBundledSkills.read(name: "original-languages", file: "references/translator-choices.md"))
        #expect(choices.contains("such as which animal a Hebrew word names"))
        #expect(choices.contains(
            "Open the matching `key` or `entryKey` with `read_dictionary_article`, passing `next` as `from` until it "
                + "is absent, and check each part for `wasTruncated`"
        ))
        #expect(choices.contains("Quote a note Lamp reworded as Lamp's edition."))
        #expect(!choices.contains("as `sola-scriptura`'s background-sources.md says"))
    }

    /// Without `sola-scriptura`, the Summary of Bible Teaching still serves
    /// only to find the articles that bear on a claim, by its fixed key and
    /// from its titles to each article's key, with the old search where it is
    /// absent or names no matching article; the articles are cited and weighed,
    /// a summary line is never support, and a difference is reported with the
    /// article followed. Each clause keeps its verb, its "only" and its "never".
    @Test func theSummaryIsAMapAndTheArticlesGovern() throws {
        let rule = [
            "Cite and weigh those articles, and never use a summary line as support for a claim",
            "Where a line and its article differ, follow the article and report the difference",
        ]
        let skill = words(try LampBundledSkills.read(name: "original-languages"))
        for clause in ["Where the module holds a Summary of Bible Teaching, use it only to find the articles that bear on a claim"] + rule {
            #expect(skill.contains(clause), "missing: \(clause)")
        }

        let doctrine = words(try LampBundledSkills.read(name: "original-languages", file: "references/doctrinal-claims.md"))
        for clause in [
            #"`read_dictionary_article` with `module_id: "bible_teaching"` and `key: "summary-of-bible-teaching"` opens Summary of Bible Teaching"#,
            ". Use it only to find the articles that bear on a claim",
            #"Its Articles lines and closing See also line give titles, not keys: search each relevant title with `search_dictionary`, using `module_ids: ["bible_teaching"]`, and pass the matching entry's `key` to `read_dictionary_article`"#,
            "If the summary is absent or doesn't identify a matching article, search headwords and article text",
            "Where no article matches the claim, say so and go on from the passages",
        ] + rule {
            #expect(doctrine.contains(clause), "missing: \(clause)")
        }
    }

    /// The bundled Greek `LXX` is tagged by Lamp's own program, unchecked,
    /// and English `Brenton` is not; no skill file may call the Greek untagged.
    @Test func theSeptuagintsTaggingIsCheckedNotAssumed() throws {
        let files = [
            ("original-languages", "SKILL.md"), ("original-languages", "references/septuagint.md"),
            ("sola-scriptura", "SKILL.md"), ("sola-scriptura", "references/septuagint.md"),
        ]
        for (name, file) in files {
            let text = words(try LampBundledSkills.read(name: name, file: file))
            for stale in ["no Strong's tagging", "Neither has Strong's tagging", "remains untagged",
                          "which stays untagged", "are untagged", "gives each word a Strong's key",
                          "carries Strong's keys, dictionary forms and parses"] {
                #expect(!text.contains(stale), "\(name) \(file): \(stale)")
            }
            #expect(text.contains("`tagsStrongs`"), "\(name) \(file) sends the agent to list_modules")
        }
        let septuagint = words(try LampBundledSkills.read(name: "original-languages", file: "references/septuagint.md"))
        #expect(septuagint.contains(
            "Lamp's own program assigned `LXX`'s keys, dictionary forms and parses, and no one has checked them by hand. "
                + "A claim that turns on a single `LXX` tag or parse rests on that assignment: say so"
        ))
        #expect(septuagint.contains("`analyze_strongs` and a `strongs_key` search reach it. `Brenton` is not marked"))
        #expect(septuagint.contains("gives most words a Strong's key and a dictionary form, and most of those a parse"))
        #expect(septuagint.contains("A proper name may carry a Hebrew number with no parse"))
        #expect(septuagint.contains("Check the word's own annotation before claiming its parse or counting it."))
        let solaSeptuagint = words(try LampBundledSkills.read(name: "sola-scriptura", file: "references/septuagint.md"))
        #expect(solaSeptuagint.contains("A point that turns on one `LXX` tag or parse rests on that assignment: say so"))
        #expect(solaSeptuagint.contains("a proper name may carry a Hebrew number"))
        #expect(solaSeptuagint.contains("check the word's own annotation before claiming a parse or counting"))
    }
}

/// Exact delivery parity, not phrase matching: changing any instruction or
/// reference must reach both MCP and workspace consumers without a second edit.
struct StudySkillDeliveryTests {
    @Test(arguments: WorkspaceSkillStore.bundledSkillNames(for: .readerChat).sorted())
    func promptAndBothToolSurfacesServeCanonicalFiles(name: String) async throws {
        let catalog = try #require(LampBundledSkills.catalogURL)
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-study-delivery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: workspace) }
        try WorkspaceSkillStore.installBundledSkills(
            named: [name], from: catalog, intoSkillDirectoriesOf: workspace
        )
        let external = LampMCPToolHandler(library: LampAgentLibrary(libraryRootURL: workspace), applicationSupportURL: nil)
        let installed = LampMCPToolHandler(
            library: LampAgentLibrary(libraryRootURL: workspace), applicationSupportURL: nil, skillsURL: workspace
        )
        // Resolved, because the enumerator below resolves whatever it is
        // given. With the checkout under /tmp — which every install build is,
        // being made in a worktree in the scratchpad — the catalog is /tmp/…
        // and the files come back /private/tmp/…, and a relative path taken
        // by character count is then short by exactly those eight characters.
        let skill = catalog.appendingPathComponent(name).resolvingSymlinksInPath()
        let files = try #require(FileManager.default.enumerator(
            at: skill, includingPropertiesForKeys: nil
        )).compactMap { ($0 as? URL) }.filter { $0.pathExtension == "md" }
        let entrypoint = try LampBundledSkills.read(name: name)
        let prompt = try studyPromptText(name)
        #expect(prompt.hasPrefix(entrypoint))
        for file in files {
            let relative = String(
                file.resolvingSymlinksInPath().path.dropFirst(skill.path.count + 1)
            )
            let canonical = try String(contentsOf: file, encoding: .utf8)
            for handler in [external, installed] {
                let result = try await handler.call(name: "read_skill", arguments: [
                    "name": .string(name), "file": .string(relative),
                ])
                #expect(result.structuredContent?.objectValue?["text"]?.stringValue == canonical)
            }
            if relative != "SKILL.md" {
                #expect(!prompt.contains(canonical), "references must remain on demand: \(relative)")
            }
        }
    }

    @Test func unavailableCanonicalInstructionsFailRatherThanReturningAnOlderSummary() throws {
        #expect(throws: (any Error).self) {
            try LampBundledSkills.read(name: "sola-scriptura", catalogURL: nil)
        }
        #expect(throws: (any Error).self) {
            try LampBundledSkills.read(name: "not-a-skill")
        }
    }
}

func studyPromptText(_ name: String, arguments: [String: String]? = nil) throws -> String {
    let messages = try #require(try LampMCPPromptCatalog.messages(for: name, arguments: arguments))
    let first = try #require(messages.first)
    guard case let .text(text, _, _) = first.content else {
        throw NSError(domain: "StudyPromptTests", code: 1)
    }
    return text
}
