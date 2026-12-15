import AppKit
import Combine
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// The commentary pane's text, as one string for a chapter. The scroll link
/// finds each passage by where its heading begins, so those places have to
/// be exact, and the links and order have to match what the pane drew when
/// it was a stack of views.
struct CommentaryDocumentTests {
    private let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)

    private func unit(
        _ id: String,
        start: Int,
        end: Int? = nil,
        order: Int,
        parent: String? = nil,
        hasChildren: Bool = false,
        title: String? = nil,
        commentary: String? = nil,
        footnotes: String? = nil,
        links: [LampScriptureLink] = [],
        type: String = "block",
        suffix: String? = nil
    ) -> LampCommentaryUnit {
        LampCommentaryUnit(
            unitID: id, moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: 8,
            startReference: start, endReference: end, unitType: type, level: 2,
            parentID: parent, title: title, commentary: commentary, footnotes: footnotes,
            scriptureLinks: links, orderIndex: order, hasChildren: hasChildren, suffix: suffix
        )
    }

    private func ancestor(_ id: String, parent: String? = nil, order: Int, title: String) -> LampCommentaryAncestor {
        LampCommentaryAncestor(unitID: id, moduleID: "NIC", bookNumber: 45, parentID: parent, title: title, level: 1, orderIndex: order)
    }

    /// One module's page of a chapter, drawn.
    private func build(
        _ title: String, _ units: [LampCommentaryUnit], ancestors: [LampCommentaryAncestor] = []
    ) -> CommentaryDocument {
        CommentaryDocument.build(title: title, pages: [LampCommentaryPage(units: units, ancestors: ancestors)], style: style)
    }

    /// The verse labels drawn, in order: paragraphs reading "v. N" or "vv. N–M".
    private func labels(in document: CommentaryDocument) -> [String] {
        let string = document.text.string as NSString
        var labels: [String] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byParagraphs) { paragraph, _, _, _ in
            guard let paragraph, paragraph.range(of: #"^vv?\. \d"#, options: .regularExpression) != nil else { return }
            labels.append(paragraph)
        }
        return labels
    }

    /// The paragraph that begins at `location`.
    private func paragraph(at location: Int, in document: CommentaryDocument) -> String {
        let string = document.text.string as NSString
        return string.substring(with: string.paragraphRange(for: NSRange(location: location, length: 0)))
            .trimmingCharacters(in: .newlines)
    }

    /// The outline paths drawn, in order, each as its text.
    private func outlinePaths(in document: CommentaryDocument) -> [String] {
        let string = document.text.string as NSString
        var paths: [String] = []
        document.text.enumerateAttribute(.lampCommentaryIcon, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            guard (value as? CommentaryIcon)?.symbolName == "list.bullet.indent" else { return }
            let text = String(string.substring(with: range).unicodeScalars.filter { $0 != LampBidiNumbers.leftToRightMark })
            paths.append(text.trimmingCharacters(in: .newlines))
        }
        return paths
    }

    /// Each row is found where it begins, and no verse heads a run of them:
    /// two rows at 8:1 are two places, each read as 8:1.
    @Test func eachRowIsFoundWhereItBegins() {
        let units = [
            // In the order a page lists them, its printed order.
            unit("a", start: 45_008_001, end: 45_008_004, order: 1, title: "Opening discussion"),
            unit("b", start: 45_008_001, end: 45_008_004, order: 2, commentary: "No condemnation."),
            unit("c", start: 45_008_005, order: 3, commentary: "Flesh and Spirit."),
        ]
        let document = build("Romans 8", units)
        let string = document.text.string as NSString

        #expect(document.anchors.map(\.reference) == [45_008_001, 45_008_001, 45_008_005])
        #expect(document.anchors.map(\.endReference) == [45_008_004, 45_008_004, 45_008_005])
        // Each row begins with its path or, untitled, its label.
        #expect(document.anchorLocations.map { paragraph(at: $0, in: document) }
            == ["Opening discussion", "vv. 1–4", "v. 5"])
        #expect(string.range(of: "ROMANS 8").location == NSNotFound)
        // Units in their order, a heading with nothing under it as the outline.
        #expect(string.range(of: "Opening discussion").location < string.range(of: "No condemnation.").location)
        #expect(string.range(of: "No condemnation.").location < string.range(of: "Flesh and Spirit.").location)
        #expect(document.text.attribute(.lampCommentaryIcon, at: string.range(of: "Opening discussion").location, effectiveRange: nil) is CommentaryIcon)

        // The top of the pane, inside a row, is that row.
        #expect(document.anchorIndex(containing: 0) == 0)
        #expect(document.anchorIndex(containing: string.range(of: "No condemnation.").location) == 1)
        #expect(document.anchorIndex(containing: string.range(of: "Flesh and Spirit.").location) == 2)
    }

    /// A reference is linked where its words appear and not where they are
    /// already a link; one whose words appear nowhere is set after the unit.
    @Test func referencesAreLinkedInTheTextOrAfterIt() throws {
        let inText = LampScriptureLink(text: "Rom 8:3", startReference: 45_008_003, endReference: nil)
        let again = LampScriptureLink(text: "gal 5:17", startReference: 48_005_017, endReference: nil)
        let nowhere = LampScriptureLink(text: "Gen 1:1", startReference: 1_001_001, endReference: nil)
        let document = build("Romans 8", [
            unit("a", start: 45_008_001, order: 1,
                 commentary: "See Rom 8:3, and Gal 5:17.", links: [inText, again, nowhere]),
        ])
        let string = document.text.string as NSString

        let first = string.range(of: "Rom 8:3")
        let link = try #require(document.text.attribute(.link, at: first.location, effectiveRange: nil) as? URL)
        #expect(LampScriptureLink(previewURL: link)?.startReference == 45_008_003)
        // Found again in any case, as the pane always matched.
        let second = string.range(of: "Gal 5:17")
        #expect(document.text.attribute(.link, at: second.location, effectiveRange: nil) != nil)
        // Not found in the text, so kept as a trailing link.
        let trailing = string.range(of: "(Gen 1:1)")
        #expect(trailing.location != NSNotFound)
        #expect(document.text.attribute(.link, at: trailing.location + 1, effectiveRange: nil) != nil)
    }

    /// Commentary quoting Hebrew at a paragraph's start would otherwise take
    /// a right-to-left base direction and turn its references round.
    @Test func everyParagraphIsLeftToRight() {
        let document = build("Psalms 22", [
            unit("a", start: 19_022_001, order: 1, commentary: "אֵלִי (Ps 22:1)\nMy God."),
        ])
        var directions = Set<NSWritingDirection>()
        document.text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: document.text.length)) { value, _, _ in
            if let paragraph = value as? NSParagraphStyle { directions.insert(paragraph.baseWritingDirection) }
        }
        #expect(directions == [.leftToRight])
    }

    /// Two headings side by side at one verse are two sections, so two
    /// paths: folded into one, as the pane did, the first read as the
    /// second's parent.
    @Test func siblingHeadingsAreTwoPaths() {
        let document = build("Romans 8", [
            unit("a", start: 45_008_001, order: 1, title: "Opening discussion"),
            unit("b", start: 45_008_001, order: 2, title: "Text, Exposition, and Notes"),
            unit("c", start: 45_008_001, order: 3, commentary: "No condemnation."),
        ])
        #expect(outlinePaths(in: document) == ["Opening discussion", "Text, Exposition, and Notes"])
    }

    /// A section with nothing of its own to say is its first sub-heading's
    /// path, not a line of its own.
    @Test func aSectionFoldsIntoItsSubheadingsPath() {
        let document = build("Romans 6", [
            unit("p", start: 45_006_001, end: 45_006_014, order: 1, hasChildren: true, title: "B. Freedom from sin"),
            unit("h", start: 45_006_001, order: 2, parent: "p", title: "Text, Exposition, and Notes"),
            unit("c", start: 45_006_001, order: 3, parent: "p", commentary: "What shall we say then?"),
        ])
        #expect(outlinePaths(in: document) == ["B. Freedom from sin  ›  Text, Exposition, and Notes"])
        let string = document.text.string as NSString
        #expect(string.range(of: "Text, Exposition, and Notes").location < string.range(of: "What shall we say then?").location)
    }

    /// A section at verse 1 whose first sub-heading is at verse 3 folds into
    /// that heading's path, drawn at verse 3, where its comment begins: read
    /// a verse at a time, the section was a path of its own at verse 1 with
    /// nothing under it.
    @Test func aSectionAtOneVerseFoldsIntoItsSubheadingAtALaterOne() {
        let document = build("Romans 6", [
            unit("p", start: 45_006_001, end: 45_006_014, order: 1, hasChildren: true, title: "B. Freedom from sin"),
            unit("h", start: 45_006_003, order: 2, parent: "p", title: "Text, Exposition, and Notes"),
            unit("c", start: 45_006_003, order: 3, parent: "p", commentary: "Shall we continue in sin?"),
        ])
        #expect(outlinePaths(in: document) == ["B. Freedom from sin  ›  Text, Exposition, and Notes"])
        #expect(document.anchors.map(\.reference) == [45_006_003, 45_006_003])
        let string = document.text.string as NSString
        #expect(string.range(of: "B. Freedom from sin").location == document.anchorLocations[0])
    }

    /// A section's notes are drawn in the order the commentary prints them,
    /// together under its title: printed 2:9 then 2:1, they come in that
    /// order, under one opening above the first, labelled v. 9 then v. 1.
    @Test func aSectionsNotesAreDrawnInPrintedOrderUnderOneOpening() {
        let document = build("John 2", [
            unit("m", start: 43_002_009, order: 21, parent: "S", commentary: "The steward did not know whence it was.", type: "verse"),
            unit("n", start: 43_002_001, order: 22, parent: "S", commentary: "On the third day there was a wedding.", type: "verse"),
        ], ancestors: [ancestor("S", order: 20, title: "The wedding at Cana")])
        #expect(outlinePaths(in: document) == ["The wedding at Cana"])
        #expect(labels(in: document) == ["v. 9", "v. 1"])
        #expect(document.anchors.map(\.reference) == [43_002_009, 43_002_001])
        let string = document.text.string as NSString
        #expect(string.range(of: "The wedding at Cana").location < string.range(of: "The steward did not know").location)
        #expect(string.range(of: "The steward did not know").location < string.range(of: "On the third day").location)
    }

    /// Verses printed 1, 2, 1, 3, as NIC prints a pericope's notes, are four
    /// labelled rows, "v. 1", "v. 2", "v. 1", "v. 3", under no repeated
    /// heading, and verse 1 goes to the first of its two.
    @Test func eachNoteIsLabelledByItsVerseInPrintedOrder() throws {
        let document = build("Mark 1", [
            unit("a", start: 41_001_001, order: 1, commentary: "The beginning of the gospel.", type: "verse"),
            unit("b", start: 41_001_002, order: 2, commentary: "As it is written in Isaiah.", type: "verse"),
            unit("c", start: 41_001_001, order: 3, commentary: "Mark's title for his book.", type: "verse"),
            unit("d", start: 41_001_003, order: 4, commentary: "The voice of one crying.", type: "verse"),
        ])
        let string = document.text.string as NSString
        #expect(labels(in: document) == ["v. 1", "v. 2", "v. 1", "v. 3"])
        #expect(string.range(of: "MARK 1").location == NSNotFound)
        #expect(document.anchors.map(\.reference) == [41_001_001, 41_001_002, 41_001_001, 41_001_003])
        #expect(document.anchorLocations.map { paragraph(at: $0, in: document) } == ["v. 1", "v. 2", "v. 1", "v. 3"])
        #expect(destination(of: 41_001_001, in: document) == document.anchorLocations[0])
        #expect(destination(of: 41_001_003, in: document) == document.anchorLocations[3])
        let third = try #require(document.anchorIndex(containing: string.range(of: "Mark's title").location))
        #expect(third == 2)
        #expect(document.anchors[third].reference == 41_001_001)
        // A label, not text: small and grey beside the note's own words.
        let label = document.anchorLocations[0]
        let words = string.range(of: "The beginning").location
        let labelFont = try #require(document.text.attribute(.font, at: label, effectiveRange: nil) as? NSFont)
        let wordsFont = try #require(document.text.attribute(.font, at: words, effectiveRange: nil) as? NSFont)
        #expect(labelFont.pointSize < wordsFont.pointSize)
        #expect(document.text.attribute(.foregroundColor, at: label, effectiveRange: nil) as? NSColor == .lampSecondaryText)
    }

    /// Each unit is labelled by core's rule (`LampCommentaryUnit.verseLabel`),
    /// in its title's place: a titled unit by its title, an untitled one by
    /// whatever label core gives it, and one core gives none, none. Read
    /// from core, not written out here, so a change to the rule there (an
    /// untitled section's range, as the owner has asked for) changes what
    /// this expects with it.
    @Test func eachNoteIsLabelledByCoresRule() throws {
        let units = [
            unit("r", start: 45_008_003, end: 45_008_005, order: 1, commentary: "Sent in the likeness.", type: "verse"),
            unit("s", start: 45_008_006, order: 2, commentary: "The mind of the flesh.", type: "verse", suffix: "a"),
            unit("x", start: 45_008_028, end: 45_009_002, order: 3, commentary: "All things work together.", type: "verse"),
            unit("t", start: 45_008_007, order: 4, title: "Hostile to God", commentary: "It does not submit.", type: "verse"),
            unit("u", start: 45_008_008, end: 45_008_011, order: 5, commentary: "Those in the flesh.", type: "section"),
            unit("p", start: 45_008_012, end: 45_008_017, order: 6, commentary: "Debtors, not to the flesh.", type: "pericope"),
            unit("w", start: 45_008_009, end: 45_008_009, order: 7, commentary: "You are in the Spirit.", type: "verse"),
        ]
        let document = build("Romans 8", units)
        // The labels core gives the untitled units, in order, and at least the
        // four verse notes'.
        let expected = units.filter { ($0.title ?? "").isEmpty }.compactMap(\.verseLabel)
        #expect(expected.count >= 4)
        #expect(labels(in: document) == expected)
        // Each row begins with its label, or its title, or, labelled by
        // nothing, its words.
        #expect(document.anchorLocations.map { paragraph(at: $0, in: document) }
            == units.map { $0.verseLabel ?? $0.commentary ?? "" })
    }

    /// A title of only blanks is no title: the note is labelled by its
    /// verses, and a unit with nothing else to draw is still no place to go.
    @Test func aBlankTitleIsNoTitle() {
        let blank = "  \n"
        let note = unit("n", start: 43_002_003, order: 1, title: blank, commentary: "They have no wine.", type: "verse")
        let empty = unit("e", start: 43_002_012, end: 43_002_025, order: 2, title: blank, type: "pericope")
        let document = build("John 2", [note, empty])
        #expect(labels(in: document) == ["v. 3"])
        #expect(document.anchors.map(\.reference) == [43_002_003])
        #expect(document.targetLocations.allSatisfy { $0 < document.text.length })
        #expect(destination(of: 43_002_012, in: document) == document.anchorLocations.first)
    }

    /// A label is not drawn again directly under itself: a pericope's
    /// exposition, several units each labelled with its range, reads its
    /// range once. The repeated row is still a row, reached at its words
    /// and read as its verse.
    @Test func aLabelIsNotRepeatedDirectlyUnderItself() throws {
        let a = unit("a", start: 41_001_001, end: 41_001_013, order: 1, commentary: "The reason for designating as prologue.", type: "pericope")
        let b = unit("b", start: 41_001_001, end: 41_001_013, order: 2, commentary: "The motif of the wilderness.", type: "pericope")
        let document = build("Mark 1", [a, b])
        let label = try #require(a.verseLabel)
        #expect(labels(in: document) == [label])
        try #require(document.anchors.count == 2)
        #expect(document.anchorLocations.map { paragraph(at: $0, in: document) } == [label, "The motif of the wilderness."])
        // Still a place, and read as its verse.
        #expect(document.targets.filter(\.isRow).count == 2)
        #expect(document.targetLocations.contains(document.anchorLocations[1]))
        let string = document.text.string as NSString
        let second = try #require(document.anchorIndex(containing: string.range(of: "The motif").location))
        #expect(second == 1)
        #expect(document.anchors[second].reference == 41_001_001)
        #expect(destination(of: 41_001_005, in: document) == document.anchorLocations[0])
    }

    /// The label comes back after anything between: another label, a path,
    /// or a title.
    @Test func aLabelComesBackAfterAnythingBetween() throws {
        let a = unit("a", start: 41_001_001, end: 41_001_013, order: 1, commentary: "The reason for designating as prologue.", type: "pericope")
        let label = try #require(a.verseLabel)
        func again(_ id: String, _ order: Int) -> LampCommentaryUnit {
            unit(id, start: 41_001_001, end: 41_001_013, order: order, commentary: "Again, note \(id).", type: "pericope")
        }
        let verse = unit("v", start: 41_001_002, order: 2, commentary: "As it is written.", type: "verse")
        let otherLabel = try #require(verse.verseLabel)
        #expect(labels(in: build("Mark 1", [a, verse, again("b", 3)])) == [label, otherLabel, label])
        let heading = unit("h", start: 41_001_001, order: 2, title: "Text, Exposition, and Notes")
        #expect(labels(in: build("Mark 1", [a, heading, again("b", 3)])) == [label, label])
        let titled = unit("t", start: 41_001_001, order: 2, title: "The prologue", commentary: "Mark's opening words.", type: "pericope")
        #expect(labels(in: build("Mark 1", [a, titled, again("b", 3)])) == [label, label])
    }

    /// A unit that draws nothing, such as a container whose notes are filed
    /// in the next chapter, is no place to go: its verse goes to the row
    /// before, as a verse between rows does, and the pane follows it there.
    /// Given a place at the text's end, it had the pane read past the text.
    @Test @MainActor func aRowThatDrawsNothingIsNoPlaceToGo() throws {
        let long = String(repeating: "Jesus and his disciples were invited to the marriage. ", count: 200)
        let document = build("John 2", [
            unit("n", start: 43_002_001, order: 1, commentary: long),
            unit("m", start: 43_002_005, order: 2, commentary: "Whatsoever he saith unto you, do it. " + long),
            unit("z", start: 43_002_012, end: 43_002_025, order: 3, hasChildren: true),
        ])
        try #require(document.targetLocations.allSatisfy { $0 < document.text.length })
        #expect(document.anchors.map(\.reference) == [43_002_001, 43_002_005])
        #expect(destination(of: 43_002_012, in: document) == document.anchorLocations[1])

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 410, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        let coordinator = CommentaryTextPane.Coordinator()
        let scrollView = CommentaryScrollView(frame: try #require(window.contentView).bounds)
        window.contentView?.addSubview(scrollView)
        coordinator.attach(to: scrollView)
        coordinator.show(document)
        scrollView.tile()
        window.contentView?.layoutSubtreeIfNeeded()
        coordinator.follow(43_002_001)
        coordinator.follow(43_002_012)
        let textView = try #require(scrollView.documentView as? NSTextView)
        let layoutManager = try #require(textView.textLayoutManager)
        let top = scrollView.contentView.bounds.minY - textView.textContainerOrigin.y + 10
        let fragment = try #require(layoutManager.textLayoutFragment(for: CGPoint(x: 1, y: top)))
        let offset = layoutManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        #expect(document.anchorIndex(containing: offset) == 1)
        coordinator.detach()
    }

    /// What a unit's label is made of is part of what is drawn, so the
    /// cache keys on it: a commentary reinstalled with a verse's suffix
    /// corrected is another document.
    @Test func aLabelsSuffixIsPartOfTheDocument() {
        let a = unit("s", start: 45_008_006, order: 1, commentary: "The mind of the flesh.", type: "verse", suffix: "a")
        let b = unit("s", start: 45_008_006, order: 1, commentary: "The mind of the flesh.", type: "verse", suffix: "b")
        let block = unit("s", start: 45_008_006, order: 1, commentary: "The mind of the flesh.", type: "block", suffix: "a")
        #expect(CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [a])])
            != CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [b])]))
        #expect(CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [a])])
            != CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [block])]))
        #expect(build("Romans 8", [a]).key != build("Romans 8", [b]).key)
    }

    /// The ids that place a unit in the outline are compared byte for byte,
    /// as core's outline compares them: a note whose parent is spelled
    /// decomposed where it was composed opens with another section, so it
    /// is another document.
    @Test func aParentSpelledAnotherWayIsAnotherDocument() {
        let ancestors = [
            ancestor("caf\u{E9}", order: 1, title: "The composed section"),
            ancestor("cafe\u{301}", order: 2, title: "The decomposed section"),
        ]
        let composed = LampCommentaryPage(units: [
            unit("n", start: 45_008_001, order: 10, parent: "caf\u{E9}", commentary: "No condemnation."),
        ], ancestors: ancestors)
        let decomposed = LampCommentaryPage(units: [
            unit("n", start: 45_008_001, order: 10, parent: "cafe\u{301}", commentary: "No condemnation."),
        ], ancestors: ancestors)
        #expect(outlinePaths(in: CommentaryDocument.build(title: "Romans 8", pages: [composed], style: style)) == ["The composed section"])
        #expect(outlinePaths(in: CommentaryDocument.build(title: "Romans 8", pages: [decomposed], style: style)) == ["The decomposed section"])
        #expect(CommentaryDocument.contentFingerprint(of: [composed]) != CommentaryDocument.contentFingerprint(of: [decomposed]))
    }

    /// The document's key is the pages as the pane is given them, which is
    /// how it fingerprints them when it reads them: pages out of order, or
    /// one empty, are sorted only to be drawn.
    @Test func theKeyIsThePagesAsGiven() {
        func page(_ module: String, _ id: String) -> LampCommentaryPage {
            LampCommentaryPage(units: [LampCommentaryUnit(
                unitID: id, moduleID: module, moduleName: module, bookNumber: 45, chapterNumber: 8,
                startReference: 45_008_001, endReference: nil, unitType: "verse", level: 2,
                commentary: "A note of \(module).", orderIndex: 1
            )])
        }
        let pages = [page("Zahn", "z"), LampCommentaryPage(units: []), page("Alford", "a")]
        let document = CommentaryDocument.build(title: "Romans 8", pages: pages, style: style)
        #expect(document.key.content == CommentaryDocument.contentFingerprint(of: pages))
        // Drawn by module name all the same.
        let string = document.text.string as NSString
        #expect(string.range(of: "A note of Alford.").location < string.range(of: "A note of Zahn.").location)
    }

    /// Each unit's references are its own, though two units' ids are one to
    /// Swift and two to SQLite, one spelled composed and one decomposed.
    @Test func twoUnitsWhoseIdsSwiftCallsEqualKeepTheirOwnReferences() {
        let genesis = LampScriptureLink(text: "Gen 1:1", startReference: 1_001_001, endReference: nil)
        let exodus = LampScriptureLink(text: "Exod 2:2", startReference: 2_002_002, endReference: nil)
        let composed = unit("caf\u{E9}", start: 45_008_001, order: 1, commentary: "The first note.", links: [genesis])
        let decomposed = unit("cafe\u{301}", start: 45_008_002, order: 2, commentary: "The second note.", links: [exodus])
        #expect(composed.id == decomposed.id)
        #expect(Array(composed.id.utf8) != Array(decomposed.id.utf8))
        let string = build("Romans 8", [composed, decomposed]).text.string
        #expect(string.components(separatedBy: "(Gen 1:1)").count == 2)
        #expect(string.components(separatedBy: "(Exod 2:2)").count == 2)
        #expect((string as NSString).range(of: "(Gen 1:1)").location < (string as NSString).range(of: "The second note.").location)
    }

    /// A chapter that opens inside a section the page does not hold names it
    /// once, over the first row under it and before that row's own trail,
    /// outermost first. A later row under the same section is not told it
    /// again.
    @Test func aSectionAboveThePageIsNamedOnceBeforeTheTrail() {
        let above = [
            ancestor("I", order: 1, title: "II. Life in the Spirit"),
            ancestor("A", parent: "I", order: 2, title: "A. Dead to sin"),
        ]
        let document = build("Romans 6", [
            unit("p", start: 45_006_001, end: 45_006_014, order: 10, parent: "A", hasChildren: true, title: "B. Freedom from sin"),
            unit("h", start: 45_006_001, order: 11, parent: "p", title: "Text, Exposition, and Notes"),
            unit("c", start: 45_006_001, order: 12, parent: "p", commentary: "What shall we say then?"),
            unit("d", start: 45_006_005, order: 13, parent: "p", commentary: "United with him."),
            unit("q", start: 45_006_015, end: 45_006_023, order: 20, parent: "A", hasChildren: true, title: "C. Slaves of righteousness"),
            unit("e", start: 45_006_015, order: 21, parent: "q", commentary: "What then?"),
        ], ancestors: above)
        #expect(outlinePaths(in: document) == [
            "II. Life in the Spirit  ›  A. Dead to sin  ›  B. Freedom from sin  ›  Text, Exposition, and Notes",
            "C. Slaves of righteousness",
        ])
        let string = document.text.string as NSString
        #expect(string.components(separatedBy: "A. Dead to sin").count == 2)
        #expect(string.range(of: "A. Dead to sin").location < string.range(of: "What shall we say then?").location)
        #expect(string.range(of: "A. Dead to sin").location > document.anchorLocations[0])
    }

    /// A first row whose sections are all the page's own opens with none,
    /// and a later row under a section the page lacks still opens with it:
    /// the sections are named where they first apply, not by the first row.
    @Test func aLaterRowOpensWithItsSectionThoughTheFirstRowHasNone() {
        let document = build("Romans 6", [
            unit("p", start: 45_006_001, end: 45_006_014, order: 10, hasChildren: true, title: "B. Freedom from sin"),
            unit("h", start: 45_006_001, order: 11, parent: "p", title: "Text, Exposition, and Notes"),
            unit("c", start: 45_006_001, order: 12, parent: "p", commentary: "What shall we say then?"),
            unit("q", start: 45_006_015, order: 20, parent: "A", hasChildren: true, title: "C. Slaves of righteousness"),
            unit("e", start: 45_006_015, order: 21, parent: "q", commentary: "What then?"),
        ], ancestors: [ancestor("A", order: 2, title: "A. Dead to sin")])
        #expect(outlinePaths(in: document) == [
            "B. Freedom from sin  ›  Text, Exposition, and Notes",
            "A. Dead to sin  ›  C. Slaves of righteousness",
        ])
    }

    /// A chapter with notes under two sections that both began a chapter
    /// earlier names each once, at the first row under it.
    @Test func twoSectionsCarriedOverAreEachNamedAtTheirFirstRow() {
        let document = build("Mark 5", [
            unit("a", start: 41_005_001, order: 10, parent: "S1", commentary: "To the other side of the sea."),
            unit("b", start: 41_005_002, order: 11, parent: "S1", commentary: "Out of the tombs."),
            unit("c", start: 41_005_021, order: 20, parent: "S2", commentary: "Jairus came."),
            unit("d", start: 41_005_022, order: 21, parent: "S2", commentary: "He fell at his feet."),
        ], ancestors: [
            ancestor("S1", order: 1, title: "The Gerasene demoniac"),
            ancestor("S2", order: 2, title: "Jairus's daughter"),
        ])
        #expect(outlinePaths(in: document) == ["The Gerasene demoniac", "Jairus's daughter"])
        let string = document.text.string as NSString
        #expect(string.range(of: "The Gerasene demoniac").location < string.range(of: "To the other side of the sea.").location)
        #expect(string.range(of: "Out of the tombs.").location < string.range(of: "Jairus's daughter").location)
        #expect(string.range(of: "Jairus's daughter").location < string.range(of: "Jairus came.").location)
    }

    /// A heading on the page never opens a row. Where a commentary's printed
    /// order is not its verse order, a heading filed at John 2:9 can come
    /// before the section a 2:1 note sits in, which an outline's headings
    /// read as standing above that section. Drawn in printed order, it is a
    /// row of its own, then the section's notes come together under its
    /// title, 2:1 then 2:9: two rows start at John 2:9. That verse goes to
    /// the first, and the second still reads as 2:9.
    @Test func aHeadingOutOfVerseOrderNeverOpensARow() throws {
        let document = build("John 2", [
            unit("h", start: 43_002_009, order: 5, title: "The steward tastes the water"),
            unit("n", start: 43_002_001, order: 21, parent: "S", commentary: "On the third day there was a wedding."),
            unit("m", start: 43_002_009, order: 22, parent: "S", commentary: "The steward did not know whence it was."),
        ], ancestors: [ancestor("S", order: 20, title: "The wedding at Cana")])
        #expect(outlinePaths(in: document) == ["The steward tastes the water", "The wedding at Cana"])
        #expect(document.anchors.map(\.reference) == [43_002_009, 43_002_001, 43_002_009])
        let string = document.text.string as NSString
        #expect(string.components(separatedBy: "The steward tastes the water").count == 2)
        #expect(string.components(separatedBy: "The wedding at Cana").count == 2)
        let section = string.range(of: "The wedding at Cana").location
        #expect(section == document.anchorLocations[1])
        #expect(section < string.range(of: "On the third day").location)
        #expect(string.range(of: "On the third day").location < string.range(of: "The steward did not know").location)
        #expect(string.range(of: "The steward tastes the water").location < document.anchorLocations[1])
        // Two rows at 2:9: followed, the first; read, the second is 2:9.
        #expect(destination(of: 43_002_009, in: document) == document.anchorLocations[0])
        let second = try #require(document.anchorIndex(containing: string.range(of: "The steward did not know").location))
        #expect(document.anchors[second].reference == 43_002_009)
        #expect(second == 2)
    }

    /// A row with text draws as the unit, under the sections the page opens
    /// inside: a path of their titles, then the unit's own title as before.
    @Test func aFirstRowWithTextHasTheSectionsAboveItAsAPath() {
        let document = build("Romans 6", [
            unit("c", start: 45_006_001, order: 12, parent: "A", title: "Grace abounding", commentary: "What shall we say then?"),
        ], ancestors: [ancestor("A", order: 2, title: "A. Dead to sin")])
        #expect(outlinePaths(in: document) == ["A. Dead to sin"])
        let string = document.text.string as NSString
        #expect(string.range(of: "A. Dead to sin").location < string.range(of: "Grace abounding").location)
        #expect(document.text.attribute(.lampCommentaryIcon, at: string.range(of: "Grace abounding").location, effectiveRange: nil) == nil)
    }

    /// An outline path is cut short to one line; its full path is its
    /// tooltip, which a TextKit 2 view does not show by itself.
    @Test @MainActor func anOutlinePathShowsItsFullPathOnHover() throws {
        let document = build("Matthew 1", [
            unit("a", start: 40_001_001, order: 1, hasChildren: true, title: "Opening discussion"),
            unit("b", start: 40_001_001, order: 2, parent: "a", title: "Text, Exposition, and Notes"),
            unit("c", start: 40_001_001, order: 3, commentary: "The prominent repetition of the title."),
        ])
        let textView = CommentaryTextView(usingTextLayoutManager: true)
        textView.frame = NSRect(x: 0, y: 0, width: 360, height: 600)
        textView.textContainerInset = NSSize(width: 16, height: 16)
        textView.textStorage?.setAttributedString(document.text)
        let layoutManager = try #require(textView.textLayoutManager)
        layoutManager.ensureLayout(for: layoutManager.documentRange)

        func point(over words: String) throws -> NSPoint {
            let range = (document.text.string as NSString).range(of: words)
            let start = try #require(layoutManager.location(layoutManager.documentRange.location, offsetBy: range.location))
            let end = try #require(layoutManager.location(start, offsetBy: range.length))
            var frame = CGRect.zero
            layoutManager.enumerateTextSegments(in: try #require(NSTextRange(location: start, end: end)), type: .standard, options: []) { _, segment, _, _ in
                frame = segment
                return false
            }
            return NSPoint(x: frame.midX + textView.textContainerOrigin.x, y: frame.midY + textView.textContainerOrigin.y)
        }
        #expect(textView.toolTip(at: try point(over: "Opening discussion")) == "Opening discussion › Text, Exposition, and Notes")
        #expect(textView.toolTip(at: try point(over: "prominent")) == nil)

        // Through the pointer's own path: a mouse move sets the view's tooltip.
        let window = NSWindow(contentRect: textView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = textView
        func move(over words: String) throws {
            let location = textView.convert(try point(over: words), to: nil)
            let event = try #require(NSEvent.mouseEvent(
                with: .mouseMoved, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ))
            textView.mouseMoved(with: event)
        }
        try move(over: "Opening discussion")
        #expect(textView.toolTip == "Opening discussion › Text, Exposition, and Notes")
        try move(over: "prominent")
        #expect(textView.toolTip == nil)
        #expect(textView.textLayoutManager != nil)
    }

    /// A click anywhere over the text reaches the text view, so links open
    /// their previews and text can be selected. A bottom content inset on the
    /// scroll view, once the room under the last passage, laid a view over
    /// it all that took every click.
    @Test @MainActor func clicksOverTheTextReachTheTextView() throws {
        let document = build("Romans 8", [
            unit("a", start: 45_008_001, order: 1, commentary: String(repeating: "No condemnation in Christ Jesus. ", count: 200)),
        ])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 410, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        let coordinator = CommentaryTextPane.Coordinator()
        let scrollView = CommentaryScrollView(frame: try #require(window.contentView).bounds)
        window.contentView?.addSubview(scrollView)
        coordinator.attach(to: scrollView)
        coordinator.show(document)
        scrollView.tile()
        window.contentView?.layoutSubtreeIfNeeded()
        for y in [40.0, 320, 600] {
            let hit = window.contentView?.hitTest(NSPoint(x: 200, y: y))
            #expect(hit is CommentaryTextView, "at \(y): \(hit.map { String(describing: type(of: $0)) } ?? "nil")")
        }
        // The room under the last passage is still there, as text.
        let storage = try #require((scrollView.documentView as? NSTextView)?.textStorage)
        #expect(storage.attribute(.lampCommentaryTail, at: storage.length - 1, effectiveRange: nil) != nil)
        #expect(scrollView.contentInsets.bottom == 0)
        // Select All copies the commentary, not the empty paragraph after it,
        // and a caret starts inside the commentary, not after that paragraph.
        let textView = try #require(scrollView.documentView as? CommentaryTextView)
        #expect(NSMaxRange(textView.selectedRange()) <= document.text.length)
        textView.selectAll(nil)
        #expect(textView.selectedRange() == NSRange(location: 0, length: document.text.length))
        // A heading's level is drawn, so it is part of what the cache keys on.
        let level1 = LampCommentaryUnit(unitID: "a", moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: 8,
                                        startReference: 45_008_001, endReference: nil, unitType: "block", level: 1, title: "T", orderIndex: 1)
        let level2 = LampCommentaryUnit(unitID: "a", moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: 8,
                                        startReference: 45_008_001, endReference: nil, unitType: "block", level: 2, title: "T", orderIndex: 1)
        #expect(CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [level1])])
            != CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [level2])]))
        // So are its stored blocks, compared as stored rather than decoded.
        let blocks = LampCommentaryUnit(unitID: "a", moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: 8,
                                        startReference: 45_008_001, endReference: nil, unitType: "block", level: 1, title: "T", orderIndex: 1,
                                        blocksJSON: #"[{"type":"paragraph","text":"Grace"}]"#)
        #expect(CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [level1])])
            != CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [blocks])]))
        // So are the sections above a page, which name the one it opens in.
        let above = [ancestor("P", order: 0, title: "A. Dead to sin")]
        let renamed = [ancestor("P", order: 0, title: "A. Alive to God")]
        #expect(CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [level1])])
            != CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [level1], ancestors: above)]))
        #expect(CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [level1], ancestors: above)])
            != CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [level1], ancestors: renamed)]))
        // The pane's own scroller keeps the system's style, so an overlay
        // scroller takes no width from the text.
        #expect(scrollView.verticalScroller is CommentaryScroller)
        #expect(scrollView.scrollerStyle == NSScroller.preferredScrollerStyle)
        #expect(scrollView.verticalScroller?.scrollerStyle == NSScroller.preferredScrollerStyle)
        coordinator.detach()
    }

    /// A section folded into a later verse's path is still reached from its
    /// own verse: a section over John 2:3–11 drawn at its 2:5 sub-heading,
    /// with nothing else at 2:3, is where selecting 2:3 or 2:4 goes, not the
    /// unrelated 2:1 note before it. The pane there still reads as 2:5, the
    /// passage whose heading is above the path.
    @Test @MainActor func aFoldedSectionIsReachedFromItsOwnVerse() throws {
        let long = String(repeating: "Jesus and his disciples were invited to the marriage. ", count: 200)
        let document = build("John 2", [
            unit("n", start: 43_002_001, order: 1, commentary: long),
            unit("s", start: 43_002_003, end: 43_002_011, order: 2, hasChildren: true, title: "The wedding at Cana"),
            unit("h", start: 43_002_005, order: 3, parent: "s", title: "Text, Exposition, and Notes"),
            unit("c", start: 43_002_005, order: 4, parent: "s", commentary: "Whatsoever he saith unto you, do it. " + long),
        ])
        let string = document.text.string as NSString
        let path = string.paragraphRange(for: string.range(of: "The wedding at Cana")).location
        #expect(outlinePaths(in: document) == ["The wedding at Cana  ›  Text, Exposition, and Notes"])
        // No passage of its own is drawn for 2:3.
        #expect(document.anchors.map(\.reference) == [43_002_001, 43_002_005, 43_002_005])
        for verse in [43_002_003, 43_002_004] {
            let target = try #require(document.target(for: verse))
            #expect(target == CommentaryDocument.Target(anchor: VerseAnchor(reference: 43_002_003, endReference: 43_002_011), isRow: false))
            #expect(document.location(of: target) == path)
        }
        // Read at the path, the pane is at 2:5.
        let index = try #require(document.anchorIndex(containing: path))
        #expect(document.anchors[index].reference == 43_002_005)

        // Through the pane: selecting 2:3 scrolls the path to the top.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 410, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        let coordinator = CommentaryTextPane.Coordinator()
        let scrollView = CommentaryScrollView(frame: try #require(window.contentView).bounds)
        window.contentView?.addSubview(scrollView)
        coordinator.attach(to: scrollView)
        coordinator.show(document)
        scrollView.tile()
        window.contentView?.layoutSubtreeIfNeeded()
        coordinator.follow(43_002_001)
        coordinator.follow(43_002_003)
        let textView = try #require(scrollView.documentView as? NSTextView)
        let layoutManager = try #require(textView.textLayoutManager)
        let top = scrollView.contentView.bounds.minY - textView.textContainerOrigin.y + 10
        let fragment = try #require(layoutManager.textLayoutFragment(for: CGPoint(x: 1, y: top)))
        let offset = layoutManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        #expect(string.paragraphRange(for: NSRange(location: offset, length: 0)).location == path)
        coordinator.detach()
    }

    /// Where the pane goes for verse `reference`, in UTF-16 offsets.
    private func destination(of reference: Int, in document: CommentaryDocument) -> Int? {
        document.target(for: reference).flatMap(document.location(of:))
    }

    /// A section folded into a later verse beside a note at its own verse:
    /// the note keeps its verse, and the verses only the section covers go
    /// to the path it is drawn as. A verse past every target falls back to
    /// the passage starting latest before it, and one before them all to the
    /// first passage.
    @Test func aFoldedSectionBesideANoteAtItsVerseTakesTheVersesAfterIt() throws {
        let document = build("John 2", [
            unit("n", start: 43_002_001, order: 1, commentary: "On the third day there was a wedding."),
            unit("s", start: 43_002_001, end: 43_002_011, order: 2, hasChildren: true, title: "The wedding at Cana"),
            unit("h", start: 43_002_003, order: 3, parent: "s", title: "Text, Exposition, and Notes"),
            unit("c", start: 43_002_003, order: 4, parent: "s", commentary: "They have no wine."),
        ])
        let string = document.text.string as NSString
        let path = string.paragraphRange(for: string.range(of: "The wedding at Cana")).location
        #expect(document.anchors.map(\.reference) == [43_002_001, 43_002_003, 43_002_003])
        #expect(destination(of: 43_002_001, in: document) == document.anchorLocations[0])
        for verse in [43_002_002, 43_002_004, 43_002_011] {
            #expect(destination(of: verse, in: document) == path, "\(verse)")
        }
        // 2:3 is a row's own verse: the first row there, the path's own.
        #expect(destination(of: 43_002_003, in: document) == document.anchorLocations[1])
        // Past every target, the row starting latest before; before them all,
        // the first row, not the folded section's path that starts with it.
        #expect(destination(of: 43_002_020, in: document) == document.anchorLocations[1])
        #expect(destination(of: 43_001_051, in: document) == document.anchorLocations[0])
    }

    /// Each section folded into a path is reached over its own verses, not
    /// over one range from the first to the last: headings at 2:2 and 2:5
    /// folded into a path at 2:8 leave 2:3 to a note over 2:1–4.
    @Test func eachFoldedSectionIsReachedOverItsOwnVerses() throws {
        let document = build("John 2", [
            unit("n", start: 43_002_001, end: 43_002_004, order: 1, commentary: "On the third day there was a wedding."),
            unit("a", start: 43_002_002, order: 2, hasChildren: true, title: "The wedding at Cana"),
            unit("b", start: 43_002_005, order: 3, parent: "a", hasChildren: true, title: "The mother of Jesus"),
            unit("h", start: 43_002_008, order: 4, parent: "b", title: "Text, Exposition, and Notes"),
            unit("c", start: 43_002_008, order: 5, parent: "b", commentary: "Draw out now."),
        ])
        let string = document.text.string as NSString
        #expect(outlinePaths(in: document) == ["The wedding at Cana  ›  The mother of Jesus  ›  Text, Exposition, and Notes"])
        let path = string.paragraphRange(for: string.range(of: "The wedding at Cana")).location
        #expect(destination(of: 43_002_003, in: document) == document.anchorLocations[0])
        #expect(destination(of: 43_002_001, in: document) == document.anchorLocations[0])
        #expect(destination(of: 43_002_002, in: document) == path)
        #expect(destination(of: 43_002_005, in: document) == path)
    }

    /// Followed from 2:3 to a section folded into a path under 2:5, the pane
    /// records 2:5, the passage it is read as there, both when it follows
    /// the reader and when it opens at the reader's verse: recorded as 2:3, a
    /// later layout's report of 2:5 went to the reader as a move of the pane.
    @Test @MainActor func aFollowedPathIsRecordedAsThePassageShownThere() throws {
        let long = String(repeating: "Jesus and his disciples were invited to the marriage. ", count: 200)
        let document = build("John 2", [
            unit("n", start: 43_002_001, order: 1, commentary: long),
            unit("s", start: 43_002_003, end: 43_002_011, order: 2, hasChildren: true, title: "The wedding at Cana"),
            unit("h", start: 43_002_005, order: 3, parent: "s", title: "Text, Exposition, and Notes"),
            unit("c", start: 43_002_005, order: 4, parent: "s", commentary: "Whatsoever he saith unto you, do it. " + long),
        ])
        let target = try #require(document.target(for: 43_002_003))
        #expect(document.passage(showing: target) == 43_002_005)

        func pane(_ scrollLink: ReaderScrollLink) throws -> (CommentaryTextPane.Coordinator, NSWindow) {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 410, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
            let coordinator = CommentaryTextPane.Coordinator()
            let scrollView = CommentaryScrollView(frame: try #require(window.contentView).bounds)
            window.contentView?.addSubview(scrollView)
            coordinator.attach(to: scrollView)
            coordinator.scrollLink = scrollLink
            coordinator.show(document)
            scrollView.tile()
            window.contentView?.layoutSubtreeIfNeeded()
            return (coordinator, window)
        }
        func link(_ defaults: UserDefaults) -> ReaderScrollLink {
            let link = ReaderScrollLink(defaults: defaults)
            link.isLinked = true
            return link
        }

        // Following the reader.
        let followingSuite = TemporaryDefaults("CommentaryPaneTests-")
        defer { followingSuite.remove() }
        let following = link(followingSuite.defaults)
        let (follower, followerWindow) = try pane(following)
        var sent: [Int] = []
        let watch = following.toolAnchors.sink { sent.append($0) }
        following.readerAnchors.send(43_002_003)
        following.toolDidScroll(to: 43_002_005)
        #expect(sent.isEmpty)
        watch.cancel()
        follower.detach()
        _ = followerWindow

        // Opening at the reader's verse.
        let openingSuite = TemporaryDefaults("CommentaryPaneTests-")
        defer { openingSuite.remove() }
        let opening = link(openingSuite.defaults)
        opening.readerDidScroll(to: 43_002_003)
        let (opener, openerWindow) = try pane(opening)
        var opened: [Int] = []
        let watchOpened = opening.toolAnchors.sink { opened.append($0) }
        Thread.sleep(forTimeInterval: 0.35)
        opening.toolDidScroll(to: 43_002_005)
        #expect(opened.isEmpty)
        watchOpened.cancel()
        opener.detach()
        _ = openerWindow
    }

    /// Scrolling the commentary leads the reader, so while a person scrolls
    /// it the reader's report of where it now is must not pull the pane back
    /// to a passage's start. Once the scroll is over, the reader leads again.
    @Test @MainActor func aPaneBeingScrolledIsNotPulledBackByTheReader() throws {
        let long = String(repeating: "Paul now contrasts the situation he has just described. ", count: 300)
        let document = build("Romans 8", [
            unit("a", start: 45_008_001, order: 1, commentary: long),
            unit("b", start: 45_008_010, order: 2, commentary: long),
        ])
        let temporary = TemporaryDefaults("CommentaryPaneTests-")
        defer { temporary.remove() }
        let defaults = temporary.defaults
        let scrollLink = ReaderScrollLink(defaults: defaults)
        scrollLink.isLinked = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 410, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        let coordinator = CommentaryTextPane.Coordinator()
        let scrollView = CommentaryScrollView(frame: try #require(window.contentView).bounds)
        window.contentView?.addSubview(scrollView)
        coordinator.attach(to: scrollView)
        coordinator.scrollLink = scrollLink
        coordinator.show(document)
        scrollView.tile()
        window.contentView?.layoutSubtreeIfNeeded()

        // A person scrolls the pane down into the first passage: the wheel
        // event marks it as theirs (a test has no event loop to animate it),
        // and the view moves as the scroll would move it.
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0))
        scrollView.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 1_000))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let scrolled = scrollView.contentView.bounds.minY
        #expect(scrolled > 100)

        // The reader, moved by the pane, reports the passage's first verse.
        scrollLink.readerAnchors.send(45_008_001)
        #expect(scrollView.contentView.bounds.minY == scrolled)

        // Once the scroll is over, the reader leads again.
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        Thread.sleep(forTimeInterval: 0.35)
        scrollLink.readerAnchors.send(45_008_010)
        #expect(scrollView.contentView.bounds.minY > scrolled)
        coordinator.detach()
    }
    /// What a chapter is keyed by is its words' bytes: a note, its stored
    /// blocks or a picture's file spelled composed or decomposed is another
    /// chapter, which Swift's hashing of a `String` took for the same one
    /// (found by Codex in M3's front matter).
    @Test func textsDifferingOnlyInUnicodeFormAreAnotherChapter() throws {
        let composed = "caf\u{E9}"
        let decomposed = "cafe\u{301}"
        #expect(composed == decomposed, "Swift takes them for one")
        func fingerprint(_ word: String) -> Int {
            CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [
                unit("a", start: 45_008_001, order: 1, commentary: "At the \(word)."),
            ])])
        }
        #expect(fingerprint(composed) != fingerprint(decomposed))
        func blocks(_ word: String) -> Int {
            CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [LampCommentaryUnit(
                unitID: "a", moduleID: "NIC", moduleName: "NIC", bookNumber: 45, chapterNumber: 8,
                startReference: 45_008_001, endReference: nil, unitType: "block", level: 1, orderIndex: 1,
                blocksJSON: #"[{"type":"paragraph","content":{"text":"See \#(word)","annotations":[{"type":"link","start":4,"end":8,"data":{"url":"https://example.org/\#(word)"}}]}}]"#
            )])])
        }
        #expect(blocks(composed) != blocks(decomposed))
        func media(_ word: String) throws -> Int {
            let item = try JSONDecoder().decode(LampBookMedia.self, from: Data(#"""
            {"id":"m","type":"image","filename":"\#(word).png","mimeType":"image/png"}
            """#.utf8))
            let root = URL(fileURLWithPath: "/nonexistent-library")
            return CommentaryDocument.contentFingerprint(of: [LampCommentaryPage(units: [
                unit("a", start: 45_008_001, order: 1, commentary: "A map."),
            ])], media: ["NIC": CommentaryModuleMedia(
                items: [item],
                folders: LampBookMediaFiles.libraryFolders(libraryRootURL: root, moduleID: "NIC", kind: .commentary, otherModulesOfKind: ["NIC"]),
                libraryRootURL: root
            )])
        }
        #expect(try media(composed) != media(decomposed))
    }
}
