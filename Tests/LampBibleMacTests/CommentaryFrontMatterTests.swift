import AppKit
import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac

/// A 2.3 commentary's front matter read through the library and built as
/// the commentary pane's document (M3, item 1), on a volume compiled here
/// into a library of its own.
@MainActor
struct CommentaryFrontMatterTests {
    private let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)

    /// A library in a folder of its own, removed with it.
    final class Fixture {
        let root: URL
        let library: LampLibrary

        init(_ volumes: [String] = [CommentaryFrontMatterTests.volume]) async throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lamp-commentary-front-matter-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            library = LampLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
            for json in volumes {
                let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
                let id = try #require((object["meta"] as? [String: Any])?["id"] as? String)
                let archive = root.appendingPathComponent("\(id).lamp")
                _ = try LampModuleCompiler().compile(data: Data(json.utf8), sourceFilename: "\(id).json", destinationURL: archive)
                _ = try await library.install(from: archive)
            }
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func load(_ sectionID: String?, module: String = "FMX_John") async throws -> CommentaryFrontMatterLoad {
            try await CommentaryFrontMatterReader.load(
                CommentaryFrontMatterPlace(moduleID: module, bookNumber: 43, sectionID: sectionID),
                library: library, commentaryIDs: [module]
            )
        }
    }

    /// A volume on John whose front matter is an introduction holding a
    /// heading, a paragraph citing John 3:16 and naming a section, a table
    /// and a picture; under it an outline with nothing of its own over two
    /// sections, and key themes holding a picture block that names a
    /// recording. Beside the introduction, two sections whose ids differ
    /// only in their Unicode form.
    nonisolated static let volume = #"""
    {"meta":{"schemaVersion":"2.3","id":"FMX_John","type":"commentary","seriesAbbrev":"FMX",
             "seriesFull":"Front Matter Example","title":"Front Matter Example on John"},
     "book":"John","bookNumber":43,
     "media":[{"id":"map","type":"image","filename":"map.png","mimeType":"image/png","width":800,"height":500,"alt":"A map"},
              {"id":"talk","type":"audio","filename":"talk.m4a","mimeType":"audio/mp4","duration":4.5}],
     "frontMatter":{"sections":[
       {"id":"intro","title":"Introduction to John","blocks":[
          {"type":"heading","level":2,"content":{"text":"Author"}},
          {"type":"paragraph","content":{"text":"The beloved disciple wrote it, as John 3:16 shows; see the outline.",
            "annotations":[{"type":"scripture","start":34,"end":43,"data":{"sv":43003016}},
                           {"type":"link","start":59,"end":66,"data":{"target":{"book":43,"section":"outline"}}}]}},
          {"type":"table","columnCount":2,"rows":[
            {"cells":[{"column":0,"header":true,"content":{"text":"Sign"}},{"column":1,"header":true,"content":{"text":"Place"}}]},
            {"cells":[{"column":0,"content":{"text":"Water to wine"}},{"column":1,"content":{"text":"Cana"}}]}]},
          {"type":"image","mediaId":"map"}],
        "sections":[
          {"id":"outline","title":"Outline","sections":[
             {"id":"outline-1","title":"The Prologue","blocks":[{"type":"paragraph","content":{"text":"The Word made flesh."}}]},
             {"id":"outline-2","title":"The Signs","blocks":[{"type":"paragraph","content":{"text":"Seven signs."}}]}]},
          {"id":"themes","title":"Key Themes","blocks":[
             {"type":"paragraph","content":{"text":"Belief and life."}},
             {"type":"image","mediaId":"talk"}]}]},
       {"id":"café","title":"Composed","blocks":[{"type":"paragraph","content":{"text":"Spelled composed."}}]},
       {"id":"café","title":"Decomposed","blocks":[{"type":"paragraph","content":{"text":"Spelled decomposed."}}]}]},
     "chapters":[{"chapter":1,"verses":[{"sv":43001001,"commentary":{"text":"In the beginning was the Word."}}]}]}
    """#

    /// A 2.2 volume, which has no front-matter sections.
    nonisolated static let olderVolume = #"""
    {"meta":{"schemaVersion":"2.2","id":"OLD_John","type":"commentary","seriesAbbrev":"OLD",
             "seriesFull":"Older Notes","title":"Older Notes on John"},
     "book":"John","bookNumber":43,
     "chapters":[{"chapter":1,"verses":[{"sv":43001001,"commentary":{"text":"In the beginning."}}]}]}
    """#

    private func page(_ load: CommentaryFrontMatterLoad) throws -> CommentaryFrontMatterPage {
        guard case .page(let page) = load else {
            Issue.record("a page, not \(load)")
            throw CancellationError()
        }
        return page
    }

    private func document(_ load: CommentaryFrontMatterLoad) throws -> CommentaryDocument {
        try #require(CommentaryDocument.build(frontMatter: load, style: style))
    }

    private func attachments(in document: CommentaryDocument) -> [(Int, CommentaryBlockAttachment)] {
        var found: [(Int, CommentaryBlockAttachment)] = []
        document.text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: document.text.length)) { value, range, _ in
            if let attachment = value as? CommentaryBlockAttachment { found.append((range.location, attachment)) }
        }
        return found
    }

    /// The section each link opens, in drawn order, with where it is.
    private func sectionLinks(in document: CommentaryDocument) -> [(Int, CommentaryFrontMatterPlace)] {
        var found: [(Int, CommentaryFrontMatterPlace)] = []
        document.text.enumerateAttribute(.lampCommentarySection, in: NSRange(location: 0, length: document.text.length)) { value, range, _ in
            guard let mark = value as? CommentarySectionMark else { return }
            // The break after a paragraph takes its attributes: one link a
            // paragraph.
            if found.last?.1 == mark.place, (document.text.string as NSString).substring(with: range) == "\n" { return }
            found.append((range.location, mark.place))
        }
        return found
    }

    // MARK: Drawing

    /// Prose is the pane's text, the table and the picture each exactly one
    /// attachment character, after the prose before them; the title heads
    /// the page.
    @Test func proseIsTextAndEachTableAndPictureOneAttachment() async throws {
        let fixture = try await Fixture()
        let document = try document(try await fixture.load("intro"))
        let string = document.text.string as NSString
        #expect(string.hasPrefix("Introduction to John"))
        #expect(string.range(of: "Author").location != NSNotFound)
        let prose = string.range(of: "The beloved disciple wrote it")
        #expect(prose.location != NSNotFound)
        for word in ["Water to wine", "Cana"] {
            #expect(string.range(of: word).location == NSNotFound, "\(word) is the table's, not the text's")
        }
        let found = attachments(in: document)
        try #require(found.count == 2)
        guard case .block(let table) = found[0].1.content else { Issue.record("the table"); return }
        #expect(table.type == "table")
        guard case .block(let picture) = found[1].1.content else { Issue.record("the picture"); return }
        #expect(picture.type == "image")
        #expect(found.allSatisfy { string.character(at: $0.0) == 0xFFFC })
        #expect(found[0].0 > prose.location)
        // Its document is a commentary's, of this module, its media the
        // volume's.
        #expect(found[1].1.document.containingKind == "commentary")
        #expect(found[1].1.document.moduleID == "FMX_John")
        #expect(found[1].1.document.media(id: "map", declaredKind: "image")?.filename == "map.png")
        #expect(found[1].1.document.mediaFolders?.kind == .commentary)
    }

    /// A citation opens its preview, as a unit's does; a link naming a
    /// place links to it as the pane writes a place (M4, which flipped M3's
    /// plain words).
    @Test func aCitationLinksAndSoDoesAPlace() async throws {
        let fixture = try await Fixture()
        let document = try document(try await fixture.load("intro"))
        let string = document.text.string as NSString
        let citation = string.range(of: "John 3:16")
        let link = try #require(document.text.attribute(.link, at: citation.location, effectiveRange: nil) as? URL)
        #expect(LampScriptureLink(previewURL: link)?.startReference == 43_003_016)
        let place = string.range(of: "outline.")
        let placeLink = try #require(document.text.attribute(.link, at: place.location, effectiveRange: nil) as? URL)
        guard case .place(.commentaryFrontMatter(let module, let book, let section, _), nil)? = BookTextLink(url: placeLink) else {
            Issue.record("not a front-matter place: \(placeLink)")
            return
        }
        #expect(module == "FMX_John" && book == 43 && section == "outline")
    }

    /// A parent with nothing of its own lists its sections; one with text
    /// lists them after it, each set in by how far below it is; the trail
    /// above a section links each section in it.
    @Test func sectionsBelowAndAboveAreLinks() async throws {
        let fixture = try await Fixture()
        let place = CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43)

        let outline = try document(try await fixture.load("outline"))
        #expect(outline.text.string.hasPrefix("Introduction to John"), "the trail above it")
        let outlineLinks = sectionLinks(in: outline)
        #expect(outlineLinks.map(\.1) == [place.at("intro"), place.at("outline-1"), place.at("outline-2")])

        let intro = try document(try await fixture.load("intro"))
        let links = sectionLinks(in: intro)
        #expect(links.map(\.1) == ["outline", "outline-1", "outline-2", "themes"].map { place.at($0) })
        let lastAttachment = try #require(attachments(in: intro).last)
        #expect(links.allSatisfy { $0.0 > lastAttachment.0 }, "after its blocks")
        func indent(_ location: Int) -> CGFloat {
            (intro.text.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? -1
        }
        #expect(indent(links[0].0) == 0)
        #expect(indent(links[1].0) > indent(links[0].0))
        #expect(indent(links[3].0) == 0)
        #expect((intro.text.attribute(.link, at: links[0].0, effectiveRange: nil) as? URL) == CommentarySectionMark.url)

        let prologue = try document(try await fixture.load("outline-1"))
        let trail = sectionLinks(in: prologue)
        #expect(trail.map(\.1) == [place.at("intro"), place.at("outline")])
        #expect((prologue.text.string as NSString).range(of: "The Word made flesh.").location != NSNotFound)
    }

    /// Several top-level sections, no section asked for: a list of every
    /// section, each set in by its place in the outline.
    @Test func severalTopSectionsListThemAll() async throws {
        let fixture = try await Fixture()
        let load = try await fixture.load(nil)
        guard case .top = load else { Issue.record("the list, not \(load)"); return }
        let document = try document(load)
        #expect(document.text.string.hasPrefix("Front Matter"))
        #expect(sectionLinks(in: document).count == 7)
        #expect(document.key.frontMatter == CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43))
    }

    /// The document follows no verse and reports none: no anchors and no
    /// targets.
    @Test func theDocumentHasNoAnchorsOrTargets() async throws {
        let fixture = try await Fixture()
        let document = try document(try await fixture.load("intro"))
        #expect(document.anchors.isEmpty && document.anchorLocations.isEmpty)
        #expect(document.targets.isEmpty && document.targetLocations.isEmpty)
        #expect(document.target(for: 43_001_001) == nil)
        #expect(document.anchorIndex(containing: 0) == nil)
    }

    /// The key is the section's and what is drawn: equal on a reread, and
    /// another when a block's words change.
    @Test func theKeyChangesWithTheWordsAndNotOnAReread() async throws {
        let fixture = try await Fixture()
        let first = try document(try await fixture.load("themes"))
        let again = try document(try await fixture.load("themes"))
        #expect(first.key == again.key)
        #expect(first.key.frontMatter == CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43, sectionID: "themes"))

        let read = try page(try await fixture.load("themes"))
        let json = try #require(read.page.blocksJSON).replacingOccurrences(of: "Belief and life.", with: "Belief and death.")
        let changed = CommentaryFrontMatterPage(
            place: read.place, contents: read.contents,
            page: LampCommentaryFrontMatterPage(
                section: read.page.section,
                blocks: LampPortableBookJSON.decodeArray(json, as: LampBookContentBlock.self).items,
                blocksJSON: json
            ),
            media: read.media
        )
        let other = try document(.page(changed))
        #expect((other.text.string as NSString).range(of: "Belief and death.").location != NSNotFound)
        #expect(other.key != first.key)
        // Another section's key is another, though it is a reread.
        #expect(try document(try await fixture.load("outline-1")).key != first.key)
    }

    /// A picture block naming a recording draws as missing, by the one
    /// media lookup a chapter's blocks use.
    @Test func aPictureNamingARecordingIsNotAPicture() async throws {
        let fixture = try await Fixture()
        let document = try document(try await fixture.load("themes"))
        let found = attachments(in: document)
        try #require(found.count == 1)
        let attachment = found[0].1
        guard case .block(let block) = attachment.content else { Issue.record("a block"); return }
        let view = BookContentBlockView(
            block: block, document: attachment.document, moduleID: "FMX_John",
            libraryRootURL: fixture.library.rootURL,
            fontSize: 15, lineSpacing: 4, typeface: .serif, selectFootnote: { _ in }, presentImage: { _, _ in }
        )
        #expect(view.mediaBlockView() == nil)
        #expect(view.missingMedia().detail == "Media item talk is not a picture.")
    }

    // MARK: Places

    /// Two ids differing only in their Unicode form are two sections, and
    /// two places.
    @Test func composedAndDecomposedIDsAreTwoSections() async throws {
        let composed = CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43, sectionID: "caf\u{E9}")
        let decomposed = CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43, sectionID: "cafe\u{301}")
        #expect("caf\u{E9}" == "cafe\u{301}", "Swift takes them for one")
        #expect(composed != decomposed)
        #expect(Set([composed, decomposed]).count == 2)

        let fixture = try await Fixture()
        let first = try page(try await fixture.load("caf\u{E9}"))
        let second = try page(try await fixture.load("cafe\u{301}"))
        #expect(first.page.section.title == "Composed")
        #expect(second.page.section.title == "Decomposed")
        #expect(first.place == composed && second.place == decomposed)
        #expect(try document(.page(first)).key != document(.page(second)).key)
    }

    /// A section the book does not hold is missing, and draws no document;
    /// a 2.2 volume has no front matter, so no entry.
    @Test func aMissingSectionAndAnOlderVolume() async throws {
        let fixture = try await Fixture([Self.volume, Self.olderVolume])
        let missing = try await fixture.load("nowhere")
        guard case .missing(_, let contents) = missing else { Issue.record("missing, not \(missing)"); return }
        #expect(contents.sections.count == 7)
        #expect(CommentaryDocument.build(frontMatter: missing, style: style) == nil)

        let older = try await fixture.load(nil, module: "OLD_John")
        guard case .missing(_, let none) = older else { Issue.record("missing, not \(older)"); return }
        #expect(none.sections.isEmpty)
        #expect(none.entryTitle == nil)
        #expect(try await fixture.library.commentaryFrontMatterBooks(moduleID: "OLD_John").isEmpty)
        #expect(try await fixture.library.commentaryFrontMatterBooks(moduleID: "FMX_John") == [43])
    }
    // MARK: Review round 1

    /// A page made of `sections`, the first shown, its blocks `json`.
    private func load(_ sections: [LampCommentaryFrontMatterSection], json: String) -> CommentaryFrontMatterLoad {
        let root = URL(fileURLWithPath: "/nonexistent-library")
        return .page(CommentaryFrontMatterPage(
            place: CommentaryFrontMatterPlace(moduleID: "FMX_John", bookNumber: 43, sectionID: sections[0].sectionID),
            contents: LampCommentaryFrontMatterContents(sections: sections),
            page: LampCommentaryFrontMatterPage(
                section: sections[0],
                blocks: LampPortableBookJSON.decodeArray(json, as: LampBookContentBlock.self).items,
                blocksJSON: json
            ),
            media: CommentaryModuleMedia(
                items: [],
                folders: LampBookMediaFiles.libraryFolders(libraryRootURL: root, moduleID: "FMX_John", kind: .commentary, otherModulesOfKind: ["FMX_John"]),
                libraryRootURL: root
            )
        ))
    }

    private func section(_ id: String, parent: String?, depth: Int) -> LampCommentaryFrontMatterSection {
        LampCommentaryFrontMatterSection(moduleID: "FMX_John", bookNumber: 43, sectionID: id, parentSectionID: parent,
                                         title: "Section \(id)", depth: depth, orderIndex: depth)
    }

    /// Blocks whose stored text differs only in its Unicode form, as a web
    /// link's address composed or decomposed, are another document.
    @Test func blocksDifferingOnlyInUnicodeFormAreAnotherDocument() throws {
        func json(_ path: String) -> String {
            #"[{"type":"paragraph","content":{"text":"See the caf\#(path).","annotations":[{"type":"link","start":8,"end":12,"data":{"url":"https://example.org/caf\#(path)"}}]}}]"#
        }
        let composed = json("\u{E9}")
        let decomposed = json("e\u{301}")
        #expect(composed == decomposed, "Swift takes them for one")
        let sections = [section("intro", parent: nil, depth: 0)]
        #expect(CommentaryDocument.contentFingerprint(of: load(sections, json: composed))
            != CommentaryDocument.contentFingerprint(of: load(sections, json: decomposed)))
        #expect(try document(load(sections, json: composed)).key != document(load(sections, json: decomposed)).key)
    }

    /// A section sixteen deep is still set in no further than six steps, so
    /// it has room to draw in the inspector at its narrowest.
    @Test func aDeepSectionsLinkKeepsRoomToDraw() throws {
        var sections = [section("s0", parent: nil, depth: 0)]
        for depth in 1...16 { sections.append(section("s\(depth)", parent: "s\(depth - 1)", depth: depth)) }
        let document = try document(load(sections, json: #"[{"type":"paragraph","content":{"text":"Top."}}]"#))
        let links = sectionLinks(in: document)
        try #require(links.count == 16)
        func indent(_ location: Int) -> CGFloat {
            (document.text.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? -1
        }
        // s1 is one below the page; s16 is fifteen.
        #expect(indent(links[5].0) > indent(links[4].0))
        let deepest = indent(links[15].0)
        #expect(deepest == indent(links[6].0))
        #expect(deepest <= 364 - 2 * StudyPaneMetrics.contentInset - 150, "room for a title at the inspector's narrowest")
    }
}
