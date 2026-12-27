import Foundation
import LampBibleMacSupport
import LampCore
import Testing

/// The import skill's format reference, run through the importer it describes.
///
/// The skill tells an agent to fill every field a source answers, and the
/// reference tells it how to write each one. Both are prose, and prose about a
/// parser rots the moment the parser moves — silently, because a field written
/// in a form Lamp no longer reads is not an error: the writing imports without
/// it, and the person sees a gap they cannot account for.
///
/// Writing the reference for this change, two of its claims were wrong until
/// they were run: a flat `series: "Name"` is discarded by the front matter
/// parser rather than read as the name, and `keyScriptures` takes `sv`/`ev`
/// verse numbers, which the reference had never mentioned. Neither would have
/// been found by reading.
struct ImportSkillFormatTests {
    private func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-skill-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func reference() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(
                "Sources/LampBibleMacSupport/Resources/AgentSkills/import-lamp-writing"
            )
        return try String(contentsOf: url.appendingPathComponent("references/format.md"), encoding: .utf8)
    }

    /// A file using every field the reference documents, in the forms it
    /// documents, arrives with every one of them filled and nothing warned
    /// about.
    @Test func afileWritingEveryDocumentedFieldImportsWithEveryFieldFilled() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
            ---
            id: "exhortation-2026-01-18-days-of-noah"
            title: "The Days of Noah"
            subtitle: "Two lessons on readiness"
            author: "Matthew Bennett"
            date: "2026-01-18"
            category: "Bible class"
            tags: ["Matthew", "readiness"]
            series:
              name: "Parables of the Kingdom"
              order: 3
            keyScriptures:
              - ref: "Matthew 24:36-44"
              - ref: "Psalm 23"
              - ref: "The flood narrative"
                sv: 1006001
                ev: 1009017
            summary: "Jesus draws two lessons from the days of Noah."
            created: "2026-01-10T09:00:00Z"
            lastModified: "2026-01-18T11:30:00Z"
            source: "pages-export"
            ---

            For this morning's exhortation, some thoughts from
            [Matthew 24](lampbible://verse/40024001/40024051).
            """.write(
                to: folder.appendingPathComponent("days-of-noah.md"),
                atomically: true, encoding: .utf8
            )

        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let plan = try await library.planWritingImport(LampWritingImport.files(at: folder))
        let item = try #require(plan.items.first)
        #expect(item.action == .create)
        #expect(item.errors.isEmpty)
        #expect(
            item.warnings.isEmpty,
            """
            The reference documents a form the importer does not take: \
            \(item.warnings.joined(separator: " / "))
            """
        )
        try await library.applyWritingImport(plan, selecting: [item.id])

        let writing = try #require(
            await library.personalDevotional(id: "exhortation-2026-01-18-days-of-noah")
        )
        #expect(writing.title == "The Days of Noah")
        #expect(writing.subtitle == "Two lessons on readiness")
        #expect(writing.author == "Matthew Bennett")
        #expect(writing.date == "2026-01-18")
        #expect(writing.tags == ["Matthew", "readiness"])
        // An open vocabulary: the person's own word, with their capitals.
        #expect(writing.category == "Bible class")
        #expect(writing.seriesName == "Parables of the Kingdom")
        #expect(writing.seriesOrder == 3)
        #expect(writing.summary == "Jesus draws two lessons from the days of Noah.")
        let iso = ISO8601DateFormatter()
        #expect(writing.created == iso.date(from: "2026-01-10T09:00:00Z"))
        #expect(writing.lastModified == iso.date(from: "2026-01-18T11:30:00Z"))

        let references = writing.keyScriptures.map { ($0.text, $0.startReference, $0.endReference) }
        #expect(references.count == 3)
        #expect(references[0].1 == 40_024_036)
        #expect(references[0].2 == 40_024_044)
        // A whole chapter runs from its first verse to its last.
        #expect(references[1].1 == 19_023_001)
        #expect(references[1].2 == 19_023_006)
        // Verses given as numbers: the reference Lamp cannot parse is the label.
        #expect(references[2].0 == "The flood narrative")
        #expect(references[2].1 == 1_006_001)
        #expect(references[2].2 == 1_009_017)
    }

    /// `sermon` is filed as `exhortation`, as the reference says, and the
    /// report says it happened.
    @Test func asermonIsFiledAsTheExhortationTheReferenceSaysItBecomes() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("talk.md")
        try "---\ntitle: \"Talk\"\ncategory: \"Sermon\"\n---\n\nText.".write(
            to: file, atomically: true, encoding: .utf8
        )

        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let plan = try await library.planWritingImport(LampWritingImport.files(at: file))
        let item = try #require(plan.items.first)
        #expect(item.normalized.contains { $0.contains("exhortation") })
        try await library.applyWritingImport(plan, selecting: [item.id])
        let writing = try #require(try await library.personalDevotional(id: item.writingID))
        #expect(writing.category == "exhortation")

        #expect(try reference().contains("`sermon` is filed as `exhortation`"))
    }

    /// Tags written as one comma-separated line, which the reference offers as
    /// an alternative to the list.
    @Test func tagsOnOneLineAreReadAsTheReferenceSaysTheyAre() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("talk.md")
        try "---\ntitle: \"Talk\"\ntags: Matthew, readiness\n---\n\nText.".write(
            to: file, atomically: true, encoding: .utf8
        )

        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let plan = try await library.planWritingImport(LampWritingImport.files(at: file))
        let item = try #require(plan.items.first)
        #expect(item.warnings.isEmpty)
        try await library.applyWritingImport(plan, selecting: [item.id])
        let writing = try #require(try await library.personalDevotional(id: item.writingID))
        #expect(writing.tags == ["Matthew", "readiness"])
    }

    /// A dictionary link in the reference's form imports whether or not its
    /// entry exists, as the reference warns, so the agent has to copy the ids
    /// from a tool's result; one naming no module is no link Lamp can open.
    @Test func adictionaryLinkIsCheckedForItsShapeOnlyAsTheReferenceWarns() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        for (name, link, rejected) in [
            ("documented", "lampbible://dictionary?module=bible_teaching&entry=trinity", false),
            ("missing", "lampbible://dictionary?module=no_such_dictionary&entry=no-such-entry", false),
            ("moduleless", "lampbible://dictionary?entry=trinity", true),
        ] {
            let file = root.appendingPathComponent("\(name).md")
            try "---\ntitle: \"\(name)\"\n---\n\nSee [the article](\(link)).".write(
                to: file, atomically: true, encoding: .utf8
            )
            let plan = try await library.planWritingImport(LampWritingImport.files(at: file))
            let item = try #require(plan.items.first)
            #expect((item.action == .rejected) == rejected, "\(name): \(item.errors)")
            #expect(item.errors.isEmpty != rejected, "\(name): \(item.errors)")
            if !rejected { #expect(item.warnings.isEmpty, "\(name): \(item.warnings)") }
        }
        let format = try reference()
        #expect(format.contains("`[Trinity](lampbible://dictionary?module=bible_teaching&entry=trinity)`"))
        #expect(format.contains("Lamp checks only the link's shape"))
        #expect(format.contains("a `lampbible://` link has a malformed or unrecognized route"))
        #expect(!format.contains("is not a link Lamp can open"))
    }

    /// A series written on the `series:` line itself is dropped, which is the
    /// trap the reference now warns about: `series` is a known key, so nothing
    /// is reported, and the writing simply arrives with no series at all.
    @Test func aseriesWrittenFlatIsDroppedAsTheReferenceWarns() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("talk.md")
        try "---\ntitle: \"Talk\"\nseries: \"Parables of the Kingdom\"\n---\n\nText.".write(
            to: file, atomically: true, encoding: .utf8
        )

        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let plan = try await library.planWritingImport(LampWritingImport.files(at: file))
        let item = try #require(plan.items.first)
        #expect(item.warnings.isEmpty, "the drop is silent, which is why it is written down")
        try await library.applyWritingImport(plan, selecting: [item.id])
        let writing = try #require(try await library.personalDevotional(id: item.writingID))
        #expect(writing.seriesName == nil)

        #expect(try reference().contains("a value written on the `series:` line itself is dropped"))
    }

    /// The skill's field table names every field the reference documents, so
    /// an agent told to "fill every field" is told about all of them.
    @Test func theskillsFieldTableNamesEveryFieldTheReferenceDocuments() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(
                "Sources/LampBibleMacSupport/Resources/AgentSkills/import-lamp-writing/SKILL.md"
            )
        let skill = try String(contentsOf: url, encoding: .utf8)
        // `source` is accepted and ignored, so it is nothing for an agent to
        // fill; every other documented field is one.
        for field in [
            "id", "title", "subtitle", "author", "date", "category", "tags",
            "series", "keyScriptures", "summary", "created", "lastModified",
        ] {
            #expect(
                skill.contains("`\(field)`"),
                "\(field) is documented in the format reference and never named in the skill"
            )
        }
    }

    // MARK: - The skill's claims about importing again, spellings, decks and the status

    private func skillFile(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(
                "Sources/LampBibleMacSupport/Resources/AgentSkills/import-lamp-writing/\(name)"
            )
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static let saved = "2026-01-18T11:30:00Z"

    private func talk(
        date: String = "2026-01-18", category: String = "Bible class", series: String = "Parables",
        lastModified: String = saved, text: String = "The days of Noah."
    ) -> String {
        """
        ---
        id: "days-of-noah"
        title: "The Days of Noah"
        date: "\(date)"
        category: "\(category)"
        series:
          name: "\(series)"
        lastModified: "\(lastModified)"
        ---

        \(text)
        """
    }

    private func plan(_ library: LampLibrary, _ markdown: String) async throws -> LampWritingImportPlan {
        try await library.planWritingImport([LampWritingImportFile(path: "talks/noah.md", markdown: markdown)])
    }

    /// Importing again to correct details: with the `lastModified` it was
    /// imported with, every row ties and is a conflict, which differs in
    /// details only; at least a second later than the row's
    /// `libraryModified`, it is an update. A conflict ticked in a review is
    /// dated then, so a later import has to be later than that.
    @Test func changingDetailsByImportingAgainNeedsAlaterLastModified() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let first = try await plan(library, talk())
        try await library.applyWritingImport(first, selecting: Set(first.items.map(\.id)))
        let imported = try #require(ISO8601DateFormatter().date(from: Self.saved))

        let tie = try #require(try await plan(library, talk(date: "2026-01-19")).items.first)
        #expect(tie.action == .conflict)
        #expect(tie.differsInDetailsOnly)
        #expect(tie.libraryModified == imported)

        let later = try #require(try await plan(
            library, talk(date: "2026-01-19", lastModified: "2026-01-18T11:30:01Z")
        ).items.first)
        #expect(later.action == .update)
        #expect(later.changes == ["date"])

        // Ticked as a conflict, Lamp's copy is dated after both copies.
        let conflict = try await plan(library, talk(date: "2026-01-20"))
        try await library.applyWritingImport(conflict, selecting: Set(conflict.items.map(\.id)))
        let ticked = try #require(try await plan(library, talk(date: "2026-01-21")).items.first)
        #expect(try #require(ticked.libraryModified) > imported)
        #expect(ticked.action == .conflict)

        // Not compared with the library, a plan has nothing to date.
        let blind = try await library.planWritingImport(
            [LampWritingImportFile(path: "talks/noah.md", markdown: talk(date: "2026-01-22"))],
            comparingWithLibrary: false
        )
        #expect(blind.items.first?.action == .create)
        #expect(blind.items.first?.libraryModified == nil)

        let skill = try skillFile("SKILL.md")
        #expect(skill.contains("A plan not compared with the library (Lamp not sharing personal writing with agents) has no `libraryModified`"))
        #expect(skill.contains("each file's `lastModified` must be later than Lamp's copy's, by at least a second"))
        #expect(skill.contains("With the same `lastModified` as before, every row ties and reads as a `conflict`"))
        #expect(skill.contains("unless the person has since edited it in Lamp or imported the file's copy over a conflict, which dates it then"))
        #expect(try skillFile("references/report.md").contains("`libraryModified`"))
    }

    /// Why the skill says to raise `lastModified` only on a row whose text is
    /// Lamp's: an update replaces Lamp's copy, edit and all.
    @Test func alaterLastModifiedPutsTheFilesTextOverAnEditMadeInLamp() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let first = try await plan(library, talk())
        try await library.applyWritingImport(first, selecting: Set(first.items.map(\.id)))
        let local = try #require(try await library.personalDevotional(id: "days-of-noah"))
        try await library.savePersonalDevotional(LampDevotional(
            id: local.id, moduleID: local.moduleID, moduleName: local.moduleName, title: local.title,
            date: local.date, category: local.category, seriesName: local.seriesName,
            content: "Edited in Lamp.", created: local.created,
            lastModified: try #require(ISO8601DateFormatter().date(from: "2026-02-01T09:00:00Z"))
        ))

        let raised = try await plan(library, talk(date: "2026-01-19", lastModified: "2099-01-01T00:00:00Z"))
        let row = try #require(raised.items.first)
        #expect(row.action == .update)
        #expect(row.changes.contains("text"))
        #expect(!row.differsInDetailsOnly)
        try await library.applyWritingImport(raised, selecting: Set(raised.items.map(\.id)))
        #expect(try await library.personalDevotional(id: "days-of-noah")?.content == "The days of Noah.")

        // A detail edited in Lamp goes the same way: the title the person
        // gave it is put back to the file's.
        let current = try #require(try await library.personalDevotional(id: "days-of-noah"))
        try await library.savePersonalDevotional(LampDevotional(
            id: current.id, moduleID: current.moduleID, moduleName: current.moduleName,
            title: "Noah, retitled in Lamp", date: current.date, category: current.category,
            seriesName: current.seriesName, content: current.content, created: current.created,
            lastModified: try #require(ISO8601DateFormatter().date(from: "2099-02-01T09:00:00Z"))
        ))
        let detail = try await plan(library, talk(date: "2026-01-20", lastModified: "2099-03-01T00:00:00Z"))
        #expect(detail.items.first?.action == .update)
        #expect(detail.items.first?.changes == ["title", "date"])
        try await library.applyWritingImport(detail, selecting: Set(detail.items.map(\.id)))
        #expect(try await library.personalDevotional(id: "days-of-noah")?.title == "The Days of Noah")

        let skill = try skillFile("SKILL.md")
        #expect(skill.contains("Raise `lastModified` only on a row whose `changes` name nothing but the details you were asked to change"))
        #expect(skill.contains("on a row whose `changes` also name `text`, `footnotes` or another field, a later time would put the file's version over an edit the person made in Lamp"))
    }

    /// A tie whose text is Lamp's is a details-only conflict: still a
    /// conflict, worded as one that differs only in details, offered with
    /// the others like it to tick at once, and, ticked, taking the file's
    /// details and keeping Lamp's text.
    @Test func adetailsOnlyConflictIsOfferedToTickAndKeepsLampsText() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let first = try await plan(library, talk())
        try await library.applyWritingImport(first, selecting: Set(first.items.map(\.id)))

        let again = try await plan(library, talk(date: "2026-01-19", category: "Study notes"))
        let row = try #require(again.items.first)
        #expect(row.action == .conflict)
        #expect(!row.importsByDefault)
        #expect(row.differsInDetailsOnly)
        #expect(again.detailsOnlyItemIDs == [row.id])
        #expect(try #require(row.conflictNote).contains("only its details differ"))
        #expect(again.reviewSummary == "1 differing only in details")
        try await library.applyWritingImport(again, selecting: again.detailsOnlyItemIDs)
        let writing = try #require(try await library.personalDevotional(id: "days-of-noah"))
        #expect(writing.date == "2026-01-19")
        #expect(writing.category == "Study notes")
        #expect(writing.content == "The days of Noah.")

        let skill = try skillFile("SKILL.md")
        #expect(skill.contains("A `conflict` whose `changes` name neither `text` nor `footnotes` is a details-only change"))
        #expect(skill.contains("offers **Tick Details-Only Changes** to tick them all; ticked, one takes the file's details and keeps Lamp's text"))
    }

    /// A spelling that differs from Lamp's copy in case alone is a change the
    /// plan names; two spellings are stored as written and listed as one kind,
    /// under the one more writings use.
    @Test func acategoryOrSeriesSpeltInAnotherCaseIsAchange() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let first = try await plan(library, talk())
        try await library.applyWritingImport(first, selecting: Set(first.items.map(\.id)))

        let respelt = try #require(try await plan(library, talk(category: "Bible Class", series: "parables")).items.first)
        #expect(respelt.changes == ["category", "series"])
        #expect(respelt.differsInDetailsOnly)

        let other = try await library.planWritingImport([LampWritingImportFile(
            path: "talks/lot.md",
            markdown: "---\ntitle: \"The Days of Lot\"\ncategory: \"Bible Class\"\nlastModified: \"\(Self.saved)\"\n---\n\nLot."
        )])
        try await library.applyWritingImport(other, selecting: Set(other.items.map(\.id)))
        #expect(try #require(other.items.first).warnings.contains(
            "Your writing in Lamp spells this kind \u{201C}Bible class\u{201D}; this file\u{2019}s \u{201C}Bible Class\u{201D} is kept as written."
        ))
        let categories = try await library.personalDevotionals().map(\.category)
        #expect(Set(categories.compactMap { $0 }) == ["Bible class", "Bible Class"])
        #expect(Set(categories.map(LampWritingCategory.foldedKey)).count == 1)
        #expect(LampWritingCategory.kindsHeld(categories + ["Bible class"]) == ["Bible class"])
        #expect(LampWritingSeries.spellingsHeld(["Parables", "Parables", "parables"]).values.sorted() == ["Parables"])

        let skill = try skillFile("SKILL.md")
        #expect(skill.contains("the plan also names `category` or `series` among its `changes` when your spelling differs from Lamp's copy, case alone included"))
        #expect(skill.contains("Lamp lists, filters and groups two spellings of one kind or one series as one, named by the spelling more of its writings use, but stores each as written"))
        #expect(skill.contains("a file spelling a kind or a series another way than Lamp does is warned, with Lamp's spelling: `Your writing in Lamp spells this kind “Bible class”; …`"))
    }

    /// A deck rebuilt as editable slides imports beside its writing as a part
    /// of its own: hidden slides stay hidden, its emphasis and highlights are
    /// the format's, Lamp sets which writing it belongs to whatever the file
    /// says, and its path is listed apart from its writing's in what an
    /// import reports. A picture missing from its `Assets` rejects it.
    @Test func adeckIsAnEditablePartOfItsOwn() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Assets", isDirectory: true), withIntermediateDirectories: true
        )
        try talk().write(to: folder.appendingPathComponent("noah.md"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: folder.appendingPathComponent("Assets/chart.png"))
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: folder.appendingPathComponent("Assets/dawn.jpg"))
        let deck = """
            {"schemaVersion": 1, "id": "noah-deck", "title": "The Days of Noah",
             "source": {"kind": "writing", "id": "not-this-writing"}, "aspectRatio": "widescreen",
             "theme": {"id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB",
                       "accentColor": "#F59E0B", "highlights": {"grace": "#60A5FA", "law": "#F87171"}},
             "slides": [
               {"id": "s1", "layout": "title-and-body", "speakerNotes": "", "isHidden": false,
                "blocks": [{"id": "b1", "kind": "title", "text": "Law and grace"},
                           {"id": "b2", "kind": "body",
                            "text": "For the law was given through Moses; grace and truth came through Jesus Christ.",
                            "emphasis": [{"text": "law", "highlight": "law"},
                                         {"text": "grace and truth", "highlight": "grace"},
                                         {"text": "Jesus Christ"}]}]},
               {"id": "s2", "layout": "image", "speakerNotes": "", "isHidden": true,
                "blocks": [{"id": "b3", "kind": "title", "text": "The ages of the patriarchs"},
                           {"id": "b4", "kind": "image", "text": "", "assetPath": "Assets/chart.png",
                            "altText": "A chart of the patriarchs' ages, from Adam at 930 to Noah at 950"}]},
               {"id": "s3", "layout": "title-and-body", "speakerNotes": "Three things remain.", "isHidden": false,
                "blocks": [{"id": "b5", "kind": "title", "text": "What remains"},
                           {"id": "b6", "kind": "body", "text": "Faith\\nHope\\nLove", "listStyle": "unordered"}]},
               {"id": "s4", "layout": "quotation", "speakerNotes": "", "isHidden": false,
                "blocks": [{"id": "b7", "kind": "quotation", "text": "Noah was a just man and perfect in his generations."},
                           {"id": "b8", "kind": "citation", "text": "Genesis 6:9"}]},
               {"id": "s5", "layout": "title", "speakerNotes": "", "isHidden": false,
                "blocks": [{"id": "b9", "kind": "title", "text": "After the flood"},
                           {"id": "b10", "kind": "image", "text": "", "assetPath": "Assets/dawn.jpg",
                            "altText": "Dawn over the hills of Ararat", "placement": "background"}]}]}
            """
        try deck.write(to: folder.appendingPathComponent("noah.lampdeck"), atomically: true, encoding: .utf8)

        let validated = LampDeckTools.validate(deckJSON: Data(deck.utf8))
        #expect(validated.errorCount == 0, "\(validated.issues)")

        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let plan = try await library.planWritingImport(LampWritingImport.files(at: folder))
        #expect(plan.items.map(\.kind) == [.writing, .deck])
        #expect(plan.items.map(\.action) == [.create, .create], "\(plan.items.map(\.errors))")
        let result = try await library.applyWritingImport(plan, selecting: Set(plan.items.map(\.id)))
        #expect(result.imported.map(\.path) == ["bundle/noah.md", "bundle/noah.lampdeck"])
        #expect(result.failed.isEmpty)

        let stored = try #require(try await library.importableDecks().first { $0.id == "noah-deck" })
        #expect(stored.source?.id == "days-of-noah")
        #expect(stored.slides.map(\.isHidden) == [false, true, false, false, false])
        #expect(stored.slides[0].blocks[1].emphasis?.map(\.highlight) == ["law", "grace", nil])
        #expect(stored.slides[2].blocks[1].listStyle != nil)
        #expect(stored.slides[3].blocks.map(\.kind.rawValue) == ["quotation", "citation"])
        #expect(stored.slides[4].blocks[1].placement?.rawValue == "background")
        #expect(stored.slides[2].speakerNotes == "Three things remain.")

        // A deck in Lamp that differs from the file is a conflict.
        try deck.replacingOccurrences(of: "What remains", with: "What abides")
            .write(to: folder.appendingPathComponent("noah.lampdeck"), atomically: true, encoding: .utf8)
        let changed = try await library.planWritingImport(LampWritingImport.files(at: folder))
        #expect(changed.items.first { $0.kind == .deck }?.action == .conflict)

        // One that is not a valid Lamp deck is rejected.
        try deck.replacingOccurrences(of: "\"text\": \"What remains\"", with: "\"text\": \"\"")
            .write(to: folder.appendingPathComponent("noah.lampdeck"), atomically: true, encoding: .utf8)
        let invalid = try await library.planWritingImport(LampWritingImport.files(at: folder))
        let invalidRow = try #require(invalid.items.first { $0.kind == .deck })
        #expect(invalidRow.action == .rejected)
        #expect(!invalidRow.errors.isEmpty)
        try deck.write(to: folder.appendingPathComponent("noah.lampdeck"), atomically: true, encoding: .utf8)

        try FileManager.default.removeItem(at: folder.appendingPathComponent("Assets/chart.png"))
        let missing = try await library.planWritingImport(LampWritingImport.files(at: folder))
        let row = try #require(missing.items.first { $0.kind == .deck })
        #expect(row.action == .rejected)
        #expect(row.errors.contains { $0.contains("Assets/chart.png") })

        let decks = try skillFile("references/decks.md")
        #expect(decks.contains("A deck already in Lamp that differs from your file is a conflict"))
        #expect(decks.contains("The import rejects a deck that is not a valid Lamp deck."))
        #expect(decks.contains("a bulleted or numbered list a `body` block with `listStyle`"))
        #expect(decks.contains("a `quotation` or `scripture` block with its `citation` block after it"))
        #expect(decks.contains("behind the slide (`\"placement\": \"background\"`)"))
        #expect(decks.contains("One key detail takes the theme's accent."))
        #expect(decks.contains("A slide hidden in the source is `\"isHidden\": true`"))
        #expect(decks.contains("rejects a deck that names a picture missing from its `Assets`"))
        #expect(decks.contains("Lamp sets which writing the deck belongs to"))
        let skill = try skillFile("SKILL.md")
        #expect(skill.contains("its deck, which is a part of its own with its own path"))
        #expect(try skillFile("references/report.md").contains("A deck's path is listed on its own, apart from its writing's."))
    }

    /// A deck row counts its slides and names those that show a picture and
    /// no words, and carries the deck validator's warnings with where each
    /// is, as the report reference says; the decks reference says the plan
    /// warns of such slides, more strongly when they are most of the deck.
    @Test func adeckRowCountsItsSlidesAndWarnsOfPictureOnlySlides() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Assets", isDirectory: true), withIntermediateDirectories: true
        )
        try talk().write(to: folder.appendingPathComponent("noah.md"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: folder.appendingPathComponent("Assets/one.png"))
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D]).write(to: folder.appendingPathComponent("Assets/two.png"))
        try """
            {"schemaVersion": 1, "id": "noah-deck", "title": "The Days of Noah", "aspectRatio": "widescreen",
             "theme": {"id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"},
             "slides": [
               {"id": "s1", "layout": "title", "speakerNotes": "", "isHidden": false,
                "blocks": [{"id": "b1", "kind": "title", "text": "The Days of Noah"}]},
               {"id": "s2", "layout": "image", "speakerNotes": "", "isHidden": false,
                "blocks": [{"id": "b2", "kind": "image", "text": "", "assetPath": "Assets/one.png"}]},
               {"id": "s3", "layout": "image", "speakerNotes": "", "isHidden": true,
                "blocks": [{"id": "b3", "kind": "image", "text": "", "assetPath": "Assets/two.png",
                            "altText": "The ark"}]}]}
            """.write(to: folder.appendingPathComponent("noah.lampdeck"), atomically: true, encoding: .utf8)

        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let plan = try await library.planWritingImport(LampWritingImport.files(at: folder))
        let row = try #require(plan.report.items.first { $0.kind == .deck })
        #expect(row.action == .create, "\(row.errors)")
        #expect(row.deck == LampWritingImportDeckSummary(
            id: "noah-deck", slides: 3, hiddenSlides: 1, pictures: 2, pictureOnlySlides: [2, 3]
        ))
        #expect(row.warnings.contains { $0.hasPrefix("2 of 3 slides show a picture and no words, so this deck may be pictures of its slides") }, "\(row.warnings)")
        #expect(row.warnings.contains { $0.hasPrefix("slides[1].blocks[0].altText: ") }, "\(row.warnings)")

        let report = try skillFile("references/report.md")
        #expect(report.contains("its `id`, its `slides`, its `hiddenSlides`, the picture and video files its slides name (`pictures`), and `pictureOnlySlides`, the slides, numbered from 1, that show a picture and no words."))
        #expect(report.contains("each with where it is (`slides[1].blocks[0].altText: …`)"))
        #expect(try skillFile("references/decks.md").contains("`plan_writing_import` warns of every slide that shows a picture and no words, and says so more strongly when they are most of the deck."))
    }

    /// A deck the manifest names, rather than one named after its writing,
    /// comes with that writing, its pictures from an `Assets` folder beside
    /// it.
    @Test func adeckTheManifestNamesComesWithItsWriting() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("slides/Assets", isDirectory: true), withIntermediateDirectories: true
        )
        try talk().write(to: folder.appendingPathComponent("noah.md"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: folder.appendingPathComponent("slides/Assets/ark.png"))
        try """
            {"schemaVersion": 1, "id": "talk-deck", "title": "Talk",
             "source": {"kind": "writing", "id": "talk"}, "aspectRatio": "widescreen",
             "theme": {"id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"},
             "slides": [{"id": "s1", "layout": "image", "speakerNotes": "", "isHidden": false,
               "blocks": [{"id": "b1", "kind": "image", "text": "", "assetPath": "Assets/ark.png", "altText": "The ark"}]}]}
            """.write(to: folder.appendingPathComponent("slides/given.lampdeck"), atomically: true, encoding: .utf8)
        try #"{"writings": [{"file": "noah.md", "deck": "slides/given.lampdeck"}]}"#
            .write(to: folder.appendingPathComponent("lamp-import.json"), atomically: true, encoding: .utf8)

        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let plan = try await library.planWritingImport(LampWritingImport.files(at: folder))
        #expect(plan.items.map(\.kind) == [.writing, .deck])
        #expect(plan.items.map(\.action) == [.create, .create], "\(plan.items.map(\.errors))")
        // Its path is where it is, so the status lists it as itself.
        #expect(plan.items.map(\.path) == ["bundle/noah.md", "bundle/slides/given.lampdeck"])
        #expect(try skillFile("references/decks.md").contains("or a deck the manifest names in `deck`"))
    }

    /// Workspace files left beside a writing, and not named under it in the
    /// manifest, are no row of the plan.
    @Test func filesLeftBesideAWritingAndNotNamedAreNoRow() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("sources", isDirectory: true), withIntermediateDirectories: true
        )
        try talk().write(to: folder.appendingPathComponent("noah.md"), atomically: true, encoding: .utf8)
        try "# Outline\n\n1. Noah".write(to: folder.appendingPathComponent("outline.md"), atomically: true, encoding: .utf8)
        try Data("%PDF-1.4".utf8).write(to: folder.appendingPathComponent("sources/commentary.pdf"))
        try """
            {"writings": [{"file": "noah.md"}]}
            """.write(to: folder.appendingPathComponent("lamp-import.json"), atomically: true, encoding: .utf8)

        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let plan = try await library.planWritingImport(LampWritingImport.files(at: folder))
        #expect(plan.items.map(\.path) == ["bundle/noah.md"])

    }

    /// The skill's documents and sources, as Lamp does them: named under
    /// the writing, a row of their own beside it with this Mac's workspace;
    /// at the top level, refused with the fix.
    @Test func documentsAndSourcesNamedUnderAWritingAreItsOwnRowAndAtTheTopLevelAreRefused() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("research", isDirectory: true), withIntermediateDirectories: true)
        try talk().write(to: folder.appendingPathComponent("noah.md"), atomically: true, encoding: .utf8)
        try "# Outline\n\n1. Noah".write(to: folder.appendingPathComponent("outline.md"), atomically: true, encoding: .utf8)
        try Data("%PDF-1.4".utf8).write(to: folder.appendingPathComponent("research/commentary.pdf"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("research/AGENTS.md"))
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        let library = LampLibrary(rootURL: libraryRoot)
        let workspace = LampMacWritingImportWorkspace(libraryRootURL: libraryRoot, trash: { _ in })
        let skill = try skillFile("SKILL.md")

        try """
            {"writings": [{"file": "noah.md"}],
             "documents": [{"file": "outline.md"}],
             "sources": [{"folder": "research"}]}
            """.write(to: folder.appendingPathComponent("lamp-import.json"), atomically: true, encoding: .utf8)
        #expect(throws: LampLibraryError.self) { try LampWritingImport.files(at: folder) }
        #expect(skill.contains("Name them in `lamp-import.json` under the writing they belong to, never at the top level, where Lamp refuses the manifest"))

        try """
            {"writings": [{"file": "noah.md",
              "documents": [{"file": "outline.md"}],
              "sources": [{"folder": "research"}]}]}
            """.write(to: folder.appendingPathComponent("lamp-import.json"), atomically: true, encoding: .utf8)
        let plan = try await LampWritingImport.plan(LampWritingImport.files(at: folder), in: library, workspace: workspace)
        #expect(plan.items.map(\.kind) == [.writing, .workspace])
        let row = try #require(plan.items.last)
        #expect(row.action == .create)
        #expect(row.workspace?.files.map(\.plan) == [.add, .add, .skipped])
        #expect(row.workspace?.files.map(\.name) == ["outline.md", "research/commentary.pdf", nil])
        #expect(skill.contains("A document lands at the top of the writing's workspace under its own name"))
        #expect(skill.contains("a folder's files beneath the folder's name"))
        #expect(skill.contains("an agent's instruction or configuration files (`AGENTS.md`, `CLAUDE.md`, `GEMINI.md`, `opencode.json`) anywhere"))
        #expect(skill.contains("They are a row of their own in the report, after the writing and its deck (`kind` `workspace`)"))

        // A name the workspace holds already is left alone, and said.
        let held = LampWritingWorkspace.url(libraryRootURL: libraryRoot, writingID: plan.items[0].writingID)
        try FileManager.default.createDirectory(at: held, withIntermediateDirectories: true)
        try "The writer's own outline.".write(to: held.appendingPathComponent("outline.md"), atomically: true, encoding: .utf8)
        let again = try await LampWritingImport.plan(LampWritingImport.files(at: folder), in: library, workspace: workspace)
        #expect(again.items.last?.workspace?.files.first?.plan == .nameTaken)
        #expect(skill.contains("A file whose name the writing's workspace already holds is left alone and said, whatever its date, and never renamed"))
        #expect(skill.contains("Do not copy documents or sources (outlines, notes for a leader, folders of references) into the library or a writing's folders by hand."))
    }

    /// The limits the skill states are the ones Lamp holds an import to.
    @Test func theSkillsLimitsAreLamps() throws {
        let standard = LampWritingImportWorkspaceLimits.standard
        #expect(standard.documents == 50 && standard.documentBytes == 1_000_000)
        #expect(standard.sources == 500 && standard.sourceBytes == 200_000_000 && standard.totalSourceBytes == 1_000_000_000)
        let skill = try skillFile("SKILL.md")
        #expect(skill.contains("50 documents of at most 1 MB each; 500 source files of at most 200 MB each and 1 GB in all"))
        #expect(skill.contains("Lamp adds none of that writing's documents and sources rather than choose"))
        #expect(try skillFile("references/format.md").contains("more than 50 documents, 500 source files or 1 GB of sources"))
        // The tool's `documents` is not the manifest's.
        #expect(skill.contains("That argument passes writings inline; it is not the manifest's `documents`, which names a writing's documents."))
    }

    /// The rules the owner set for an import agent, there in the skill's own
    /// words: the library is never read or written directly, and Lamp's
    /// windows are never driven to answer the review unless the person asks
    /// in that conversation.
    @Test func theskillKeepsTheAgentOutOfTheLibraryAndTheReview() throws {
        let skill = try skillFile("SKILL.md")
        #expect(skill.contains("Do not read or write Lamp's library folder or its database"))
        #expect(skill.contains("Do not drive Lamp's windows — clicking, scripting or keystrokes — to press Import, tick rows or answer the review, unless the person explicitly asks you to in this conversation."))
    }

    /// A deck goes in only beside its writing: ticked with its new writing
    /// left unticked, it is refused. Rebuilt with a new `id`, a deck is a
    /// second deck, not a conflict with the first. A writing already in Lamp
    /// as the file has it cannot be ticked at all.
    @Test func adeckIsKnownByItsIDAndComesOnlyWithItsWriting() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try talk().write(to: folder.appendingPathComponent("noah.md"), atomically: true, encoding: .utf8)
        func deck(_ id: String) -> String {
            """
            {"schemaVersion": 1, "id": "\(id)", "title": "The Days of Noah",
             "source": {"kind": "writing", "id": "days-of-noah"}, "aspectRatio": "widescreen",
             "theme": {"id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"},
             "slides": [{"id": "s1", "layout": "title", "speakerNotes": "", "isHidden": false,
               "blocks": [{"id": "b1", "kind": "title", "text": "The Days of Noah"}]}]}
            """
        }
        try deck("noah-deck").write(to: folder.appendingPathComponent("noah.lampdeck"), atomically: true, encoding: .utf8)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))

        let alone = try await library.planWritingImport(LampWritingImport.files(at: folder))
        let deckRow = try #require(alone.items.first { $0.kind == .deck })
        let lonely = try await library.applyWritingImport(alone, selecting: [deckRow.id])
        #expect(lonely.refused.map(\.path) == ["bundle/noah.lampdeck"])
        #expect(lonely.imported.isEmpty)
        // Refused for its writing, and said so, not as a change in Lamp.
        let refusal = try #require(lonely.outcomes.first { $0.item.kind == .deck })
        #expect(refusal.state == .refused)
        #expect(refusal.reason.hasPrefix("Its writing was left unticked and is not in Lamp"))

        let both = try await library.planWritingImport(LampWritingImport.files(at: folder))
        try await library.applyWritingImport(both, selecting: Set(both.items.map(\.id)))
        try deck("noah-deck-rebuilt").write(to: folder.appendingPathComponent("noah.lampdeck"), atomically: true, encoding: .utf8)
        let rebuilt = try await library.planWritingImport(LampWritingImport.files(at: folder))
        let writingRow = try #require(rebuilt.items.first { $0.kind == .writing })
        #expect(writingRow.action == .unchanged)
        #expect(!writingRow.canImport)
        #expect(rebuilt.items.first { $0.kind == .deck }?.action == .create)
        try await library.applyWritingImport(rebuilt, selecting: Set(rebuilt.items.filter(\.canImport).map(\.id)))
        let decks = try await library.importableDecks().filter { $0.source?.id == "days-of-noah" }
        #expect(Set(decks.map(\.id)) == ["noah-deck", "noah-deck-rebuilt"])

        let skill = try skillFile("SKILL.md")
        #expect(skill.contains("or, for a deck, its writing was not imported with it."))
        #expect(try skillFile("references/decks.md").contains("a deck rebuilt with a new one arrives as a second deck beside the writing, not as a conflict with the first"))
    }

    /// Slides with no notes give a writing no text, which Lamp rejects with
    /// its deck; and a row found only by an earlier path stays a conflict
    /// whatever its time.
    @Test func awritingWithNoTextIsRejectedWithItsDeck() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try talk(text: "").write(to: folder.appendingPathComponent("noah.md"), atomically: true, encoding: .utf8)
        try """
            {"schemaVersion": 1, "id": "noah-deck", "title": "Noah", "source": {"kind": "writing", "id": "x"},
             "aspectRatio": "widescreen",
             "theme": {"id": "lamp-dark", "backgroundColor": "#111827", "foregroundColor": "#F9FAFB", "accentColor": "#F59E0B"},
             "slides": [{"id": "s1", "layout": "title", "speakerNotes": "", "isHidden": false,
               "blocks": [{"id": "b1", "kind": "title", "text": "Noah"}]}]}
            """.write(to: folder.appendingPathComponent("noah.lampdeck"), atomically: true, encoding: .utf8)
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        let plan = try await library.planWritingImport(LampWritingImport.files(at: folder))
        // Nothing of it can be imported: the writing is rejected, and its
        // deck with it.
        #expect(!plan.items.isEmpty && plan.items.allSatisfy { $0.action == .rejected })
        #expect(plan.items.first?.errors.contains("The writing has no text.") == true)

        let skill = try skillFile("SKILL.md")
        #expect(skill.contains("Where the slides have no notes either, there is no text for a writing: ask the person what to do, since Lamp rejects a writing with no text, and its deck with it."))
        #expect(skill.contains("a row Lamp found only by a path from an earlier import stays a `conflict` whatever its time"))
    }
}
