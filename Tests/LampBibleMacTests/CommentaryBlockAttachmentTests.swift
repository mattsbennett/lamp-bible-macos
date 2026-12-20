import AppKit
import LampBibleMacSupport
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// A 2.3 commentary unit's figures, tables, pictures and recordings drawn in
/// the pane by the book reader's views, each an attachment (M2's second half,
/// step 6).
@MainActor
struct CommentaryBlockAttachmentTests {
    private let style = CommentaryTextStyle(fontSize: 15, lineSpacing: 4, typeface: .serif)

    private func unit(_ id: String, start: Int, order: Int, blocks: String, notes: String? = nil) -> LampCommentaryUnit {
        LampCommentaryUnit(
            unitID: id, moduleID: "ESVSB", moduleName: "ESVSB", bookNumber: 1, chapterNumber: 2,
            startReference: start, endReference: nil, unitType: "verse", level: 2,
            commentary: "OLDER READER COPY", orderIndex: order, footnotesJSON: notes, blocksJSON: blocks
        )
    }

    private static let long = String(repeating: "The LORD God formed man of the dust of the ground. ", count: 120)

    private static let table = #"""
    {"type":"table","columnCount":3,"rows":[
      {"cells":[{"column":0,"content":{"text":"River"},"header":true},{"column":1,"content":{"text":"Land"},"header":true},{"column":2,"content":{"text":"Note"},"header":true}]},
      {"cells":[{"column":0,"content":{"text":"Pishon"}},{"column":1,"content":{"text":"Havilah"}},{"column":2,"content":{"text":"gold","annotations":[{"type":"scripture","start":0,"end":4,"data":{"sv":1002011}}]},"label":"x"}]},
      {"cells":[{"column":0,"content":{"text":"Gihon"}},{"column":1,"content":{"text":"Cush"}},{"column":2,"content":{"text":"—"}}]}]}
    """#

    private static func media(_ id: String) throws -> LampBookMedia {
        try JSONDecoder().decode(LampBookMedia.self, from: Data(#"""
        {"id":"\#(id)","type":"image","filename":"\#(id).png","mimeType":"image/png","width":800,"height":500,"alt":"A map"}
        """#.utf8))
    }

    private func moduleMedia(_ items: [LampBookMedia], root: URL = URL(fileURLWithPath: "/nonexistent-library")) -> [String: CommentaryModuleMedia] {
        ["ESVSB": CommentaryModuleMedia(
            items: items,
            folders: LampBookMediaFiles.libraryFolders(libraryRootURL: root, moduleID: "ESVSB", kind: .commentary, otherModulesOfKind: ["ESVSB"]),
            libraryRootURL: root
        )]
    }

    /// Romans-length text before, a unit holding a figure with a table, and
    /// text after.
    private func chapter(media: [String: CommentaryModuleMedia] = [:]) -> CommentaryDocument {
        let figure = #"[{"type":"paragraph","content":{"text":"The rivers of Eden."}},{"type":"figure","id":"chart-1","title":{"text":"The Four Rivers"},"children":[\#(Self.table)]}]"#
        let prose = #"[{"type":"paragraph","content":{"text":"\#(Self.long)"}}]"#
        return CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [
            unit("a", start: 1_002_004, order: 1, blocks: prose),
            unit("b", start: 1_002_010, order: 2, blocks: figure),
            unit("c", start: 1_002_015, order: 3, blocks: prose),
        ])], style: style, media: media)
    }

    private func attachments(in document: CommentaryDocument) -> [(Int, CommentaryBlockAttachment)] {
        var found: [(Int, CommentaryBlockAttachment)] = []
        document.text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: document.text.length)) { value, range, _ in
            if let attachment = value as? CommentaryBlockAttachment { found.append((range.location, attachment)) }
        }
        return found
    }

    /// The figure is one attachment character, a paragraph of its own; its
    /// words are not the pane's text, but its spoken text is core's
    /// projection; the prose around it is text.
    @Test func aFigureIsOneAttachmentParagraph() throws {
        let document = chapter()
        let string = document.text.string as NSString
        let found = attachments(in: document)
        try #require(found.count == 1)
        let (location, attachment) = found[0]
        #expect(string.character(at: location) == 0xFFFC)
        #expect(string.character(at: location - 1) == 0x0A && string.character(at: location + 1) == 0x0A)
        guard case .block(let block) = attachment.content else { Issue.record("a block"); return }
        #expect(block.type == "figure")
        #expect(attachment.spokenText.contains("The Four Rivers") && attachment.spokenText.contains("Pishon"))
        #expect(string.range(of: "Pishon").location == NSNotFound)
        #expect(string.range(of: "The rivers of Eden.").location != NSNotFound)
        #expect(string.range(of: "OLDER READER COPY").location == NSNotFound)
        // Its document is the unit's, of a commentary, its notes numbered as
        // the unit numbers them.
        #expect(attachment.document.containingKind == "commentary")
        #expect(attachment.document.moduleID == "ESVSB")
        #expect(attachment.document.mediaFolders?.kind == .commentary)
        // A clear image of its own: with none, TextKit drew a document icon
        // under the view, which showed through its clear ground (seen in the
        // probe of ESVSB's Genesis 2).
        #expect(attachment.image?.size == NSSize(width: 1, height: 1))
    }

    /// A picture a paragraph's `media` annotation names is drawn under it,
    /// as the book reader draws one, when the commentary has it; the media
    /// are part of the chapter's fingerprint.
    @Test func aPicturePlacedInProseIsDrawnUnderIt() throws {
        let blocks = #"[{"type":"paragraph","content":{"text":"See the map.","annotations":[{"type":"media","start":8,"end":11,"data":{"mediaId":"map-1"}}]}}]"#
        let pages = [LampCommentaryPage(units: [unit("a", start: 1_002_008, order: 1, blocks: blocks)])]
        let withMap = CommentaryDocument.build(title: "Genesis 2", pages: pages, style: style, media: moduleMedia([try Self.media("map-1")]))
        let found = attachments(in: withMap)
        try #require(found.count == 1)
        guard case .media(let media) = found[0].1.content else { Issue.record("the map"); return }
        #expect(media.id == "map-1")
        #expect((withMap.text.string as NSString).range(of: "See the map.").location < found[0].0)
        // Not one the commentary lacks.
        let without = CommentaryDocument.build(title: "Genesis 2", pages: pages, style: style, media: moduleMedia([]))
        #expect(attachments(in: without).isEmpty)
        #expect(withMap.key.content != without.key.content)
        #expect(CommentaryDocument.contentFingerprint(of: pages, media: [:]) == CommentaryDocument.contentFingerprint(of: pages))
    }

    /// In the pane the figure's paragraph is as tall as the book reader's
    /// view of it at the line's width, the view is put there, the pane
    /// stays on TextKit 2, and an assistive app finds the view under the
    /// text view.
    @Test func theFigureIsDrawnByItsViewInThePane() throws {
        let document = chapter()
        let (offset, attachment) = try #require(attachments(in: document).first)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.follow(1_002_010)
        pane.layOut()
        let lineWidth = try #require(pane.textView.textContainer?.size.width)
        let fragment = try #require(pane.fragment(at: offset))
        let measured = NSHostingController(rootView: attachment.view(actions: CommentaryBlockActions()))
            .sizeThatFits(in: CGSize(width: lineWidth, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)
        #expect(measured > 60, "the figure has a height: \(measured)")
        // Its line is the view's height; its paragraph that and the space
        // above it.
        let line = try #require(fragment.textLineFragments.first)
        #expect(fragment.textLineFragments.count == 1)
        #expect(abs(line.typographicBounds.height - attachment.height(at: lineWidth)) < 0.01,
                "line \(line.typographicBounds), view \(attachment.height(at: lineWidth))")
        let spacing = (document.text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore ?? 0
        #expect(abs(fragment.layoutFragmentFrame.height - spacing - attachment.height(at: lineWidth)) < 0.01)
        #expect(abs(attachment.height(at: lineWidth) - measured) < 0.5)
        var view: NSView?
        for _ in 0..<20 where view == nil {
            view = pane.textView.attachmentViews().first
            if view == nil { pane.layOut() }
        }
        let hosted = try #require(view, "the figure's view is in the pane")
        #expect(hosted is NSHostingView<CommentaryBlockView>)
        #expect(abs(hosted.frame.height - measured) < 0.5 && abs(hosted.frame.width - lineWidth) < 0.5, "\(hosted.frame)")
        #expect(pane.textView.accessibilityChildren()?.contains { ($0 as AnyObject) === hosted } == true)
        #expect(!pane.switchedToTextKit1)
        // The text after it is where the pane puts it: 6pt under the top edge.
        let target = try #require(document.target(for: 1_002_015))
        let location = try #require(document.location(of: target))
        pane.follow(1_002_015)
        pane.layOut()
        let lineTop = try #require(pane.firstLineTop(at: location))
        #expect(abs(lineTop - pane.scrollView.contentView.bounds.minY - 6) < 0.5)
    }

    /// A block's height depends on the block, the type and the width alone:
    /// measured again it is the same, and a picture missing from this Mac
    /// takes the same room each time it is asked.
    @Test func aBlocksHeightIsTheSameEachTimeAsked() throws {
        let blocks = #"[{"type":"image","mediaId":"map-1"}]"#
        let document = CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [
            unit("a", start: 1_002_008, order: 1, blocks: blocks),
        ])], style: style, media: moduleMedia([try Self.media("map-1")]))
        let (_, attachment) = try #require(attachments(in: document).first)
        let first = attachment.height(at: 378)
        let fresh = NSHostingController(rootView: attachment.view(actions: CommentaryBlockActions()))
            .sizeThatFits(in: CGSize(width: 378, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)
        #expect(first > 0 && abs(first - fresh) < 0.5)
        #expect(attachment.height(at: 378) == first)
        #expect(attachment.height(at: 700) > 0)
    }

    // MARK: Review round 1

    /// A list item's picture is drawn under it, and a nested item's under
    /// that, set in, as the book reader draws them.
    @Test func picturesPlacedInListItemsAreDrawnUnderThem() throws {
        let blocks = #"""
        [{"type":"list","items":[
           {"content":{"text":"Eden","annotations":[{"type":"media","start":0,"end":4,"data":{"mediaId":"map-1"}}]},
            "children":[{"content":{"text":"Havilah","annotations":[{"type":"media","start":0,"end":7,"data":{"mediaId":"map-2"}}]}}]},
           {"content":{"text":"Nod"}}]}]
        """#
        let document = CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [
            unit("a", start: 1_002_008, order: 1, blocks: blocks),
        ])], style: style, media: moduleMedia([try Self.media("map-1"), try Self.media("map-2")]))
        let string = document.text.string as NSString
        let found = attachments(in: document)
        let ids = found.compactMap { if case .media(let media) = $0.1.content { media.id } else { nil } }
        #expect(ids == ["map-1", "map-2"])
        try #require(found.count == 2)
        let eden = string.range(of: "Eden").location
        let havilah = string.range(of: "Havilah").location
        let nod = string.range(of: "Nod").location
        #expect(eden < found[0].0 && found[0].0 < havilah && havilah < found[1].0 && found[1].0 < nod)
        let outer = try #require(document.text.attribute(.paragraphStyle, at: found[0].0, effectiveRange: nil) as? NSParagraphStyle)
        let inner = try #require(document.text.attribute(.paragraphStyle, at: found[1].0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(outer.headIndent > 0 && inner.headIndent > outer.headIndent)
    }

    /// An untitled unit whose only block is a picture keeps its verse label
    /// over it.
    @Test func aUnitOfOnlyAPictureKeepsItsLabel() {
        let only = LampCommentaryUnit(
            unitID: "p", moduleID: "ESVSB", moduleName: "ESVSB", bookNumber: 1, chapterNumber: 2,
            startReference: 1_002_008, endReference: nil, unitType: "verse", level: 2,
            orderIndex: 1, blocksJSON: #"[{"type":"image","mediaId":"map-1"}]"#
        )
        let document = CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [only])], style: style)
        #expect((document.text.string as NSString).range(of: "v. 8").location != NSNotFound)
        #expect(attachments(in: document).count == 1)
    }

    /// Dividers are paragraphs of their own: two together are two, and one
    /// ending the chapter is drawn, as a hairline with room above and below.
    @Test func dividersEachDraw() throws {
        let blocks = #"[{"type":"paragraph","content":{"text":"Before."}},{"type":"thematic-break"},{"type":"thematic-break"},{"type":"paragraph","content":{"text":"After."}},{"type":"thematic-break"}]"#
        let document = CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [
            unit("a", start: 1_002_008, order: 1, blocks: blocks),
        ])], style: style)
        var rules: [Int] = []
        document.text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: document.text.length)) { value, range, _ in
            if value is CommentaryRuleAttachment { rules.append(range.location) }
        }
        let string = document.text.string as NSString
        #expect(rules.count == 3)
        try #require(rules.count == 3)
        #expect(rules[2] > string.range(of: "After.").location)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.layOut()
        for location in rules {
            let line = try #require(pane.fragment(at: location)?.textLineFragments.first)
            #expect(abs(line.typographicBounds.height - (2 * CommentaryRuleAttachment.gap + 1)) < 0.01)
        }
        let rule = CommentaryRuleAttachment()
        let location = try #require(pane.layoutManager.location(pane.layoutManager.documentRange.location, offsetBy: rules[0]))
        #expect(rule.image(for: CGRect(x: 0, y: 0, width: 378, height: 21), attributes: [:], location: location, textContainer: nil) != nil)
        #expect(!pane.switchedToTextKit1)
    }

    /// A recording's waveform is part of what the chapter is keyed on, its
    /// samples and not only how many there are.
    @Test func aWaveformsSamplesAreFingerprinted() throws {
        func recording(_ samples: String) throws -> LampBookMedia {
            try JSONDecoder().decode(LampBookMedia.self, from: Data(#"""
            {"id":"a-1","type":"audio","filename":"a-1.m4a","mimeType":"audio/mp4","waveform":[\#(samples)]}
            """#.utf8))
        }
        let pages = [LampCommentaryPage(units: [unit("a", start: 1_002_008, order: 1, blocks: #"[{"type":"audio","mediaId":"a-1"}]"#)])]
        #expect(CommentaryDocument.contentFingerprint(of: pages, media: moduleMedia([try recording("0.1,0.5,0.9")]))
            != CommentaryDocument.contentFingerprint(of: pages, media: moduleMedia([try recording("0.9,0.5,0.1")])))
    }

    /// A picture the module gives no size for takes the room of its loading
    /// state first; once read, its paragraph takes the picture's height and
    /// what follows moves down.
    @Test func aPictureThatGrowsOnceReadMovesWhatFollows() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-commentary-grow-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Media/Commentaries/ESVSB", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("map-1.png"))
        let sizeless = try JSONDecoder().decode(LampBookMedia.self, from: Data(#"""
        {"id":"map-1","type":"image","filename":"map-1.png","mimeType":"image/png"}
        """#.utf8))
        let blocks = #"[{"type":"paragraph","content":{"text":"Before the map."}},{"type":"image","mediaId":"map-1"},{"type":"paragraph","content":{"text":"After the map."}}]"#
        let document = CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [
            unit("a", start: 1_002_008, order: 1, blocks: blocks),
        ])], style: style, media: moduleMedia([sizeless], root: root))
        let (offset, attachment) = try #require(attachments(in: document).first)
        let after = (document.text.string as NSString).range(of: "After the map.").location
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.layOut()
        let lineWidth = try #require(pane.textView.textContainer?.size.width)
        let loading = attachment.height(at: lineWidth)
        let afterBefore = try #require(pane.fragment(at: after)).layoutFragmentFrame.minY
        // Frames until the picture is read and the view has grown. Awaited,
        // so the main actor is free between them: the picture is read on
        // another thread and set on the main actor, which a run loop spun
        // inside the test never let happen.
        for _ in 0..<300 where attachment.height(at: lineWidth, in: pane.layoutManager) <= loading + 0.5 {
            pane.layOut()
            try await Task.sleep(for: .milliseconds(10))
        }
        pane.layOut()
        // The pane's own height; the one measured, which other panes start
        // from, is left as it was.
        let grown = attachment.height(at: lineWidth, in: pane.layoutManager)
        #expect(attachment.height(at: lineWidth) == loading)
        #expect(grown > loading + 50, "loading \(loading), grown \(grown)")
        let line = try #require(pane.fragment(at: offset)?.textLineFragments.first)
        #expect(abs(line.typographicBounds.height - grown) < 0.01)
        let afterNow = try #require(pane.fragment(at: after)).layoutFragmentFrame.minY
        #expect(abs((afterNow - afterBefore) - (grown - loading)) < 0.5, "moved \(afterNow - afterBefore) for \(grown - loading)")
        #expect(!pane.switchedToTextKit1)
    }

    // MARK: Review round 2

    private static func recording(_ id: String) throws -> LampBookMedia {
        try JSONDecoder().decode(LampBookMedia.self, from: Data(#"""
        {"id":"\#(id)","type":"audio","filename":"\#(id).m4a","mimeType":"audio/mp4"}
        """#.utf8))
    }

    /// A picture set in under a nested list item is measured, and drawn, at
    /// the width its line leaves it: the line's less the 44pt indent.
    @Test func setInMediaIsMeasuredAtTheWidthLeft() throws {
        let blocks = #"""
        [{"type":"list","items":[{"content":{"text":"Eden"},"children":[
          {"content":{"text":"Havilah","annotations":[{"type":"media","start":0,"end":7,"data":{"mediaId":"map-1"}}]}}]}]}]
        """#
        let document = CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [
            unit("a", start: 1_002_008, order: 1, blocks: blocks),
        ])], style: style, media: moduleMedia([try Self.media("map-1")]))
        let (offset, attachment) = try #require(attachments(in: document).first)
        let indent = try #require(document.text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle).firstLineHeadIndent
        #expect(indent == 44)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.layOut()
        let lineWidth = try #require(pane.textView.textContainer?.size.width)
        let left = lineWidth - indent
        let line = try #require(pane.fragment(at: offset)?.textLineFragments.first)
        #expect(abs(line.typographicBounds.height - attachment.height(at: left)) < 0.01)
        var view: NSView?
        for _ in 0..<20 where view == nil {
            view = pane.textView.attachmentViews().first
            if view == nil { pane.layOut() }
        }
        let hosted = try #require(view)
        let inText = hosted.convert(hosted.bounds, to: pane.textView)
        #expect(abs(hosted.frame.width - left) < 0.5, "\(hosted.frame), \(left) left")
        #expect(inText.maxX <= pane.textView.textContainerOrigin.x + lineWidth + 0.5, "inside the column: \(inText)")
    }

    /// One pane's view growing changes that pane's paragraph alone: a
    /// chapter from the cache is shown by every pane open on it, with the
    /// same attachments.
    @Test func aViewGrowingInOnePaneLeavesAnother() throws {
        let document = chapter()
        let (offset, attachment) = try #require(attachments(in: document).first)
        let first = try GatePane(width: 410)
        let second = try GatePane(width: 410)
        defer { first.close(); second.close() }
        for pane in [first, second] {
            pane.show(document)
            pane.layOut()
        }
        let lineWidth = try #require(first.textView.textContainer?.size.width)
        let measured = attachment.height(at: lineWidth)
        attachment.setLiveHeight(measured + 200, at: lineWidth, in: first.layoutManager)
        for pane in [first, second] {
            pane.layoutManager.invalidateLayout(for: pane.layoutManager.documentRange)
            pane.layOut()
        }
        let grown = try #require(first.fragment(at: offset)?.textLineFragments.first)
        let kept = try #require(second.fragment(at: offset)?.textLineFragments.first)
        #expect(abs(grown.typographicBounds.height - (measured + 200)) < 0.01)
        #expect(abs(kept.typographicBounds.height - measured) < 0.01)
        #expect(attachment.height(at: lineWidth) == measured)
    }

    /// A prose `media` annotation that names its kind draws only an item of
    /// that kind; one that names none draws either.
    @Test func aDeclaredMediaKindIsHonoured() throws {
        func build(_ data: String) throws -> CommentaryDocument {
            let blocks = #"[{"type":"paragraph","content":{"text":"Hear it.","annotations":[{"type":"media","start":0,"end":4,"data":\#(data)}]}}]"#
            return CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [
                unit("a", start: 1_002_008, order: 1, blocks: blocks),
            ])], style: style, media: moduleMedia([try Self.recording("a-1")]))
        }
        #expect(attachments(in: try build(#"{"mediaId":"a-1","mediaType":"image"}"#)).isEmpty)
        #expect(attachments(in: try build(#"{"mediaId":"a-1","mediaType":"audio"}"#)).count == 1)
        #expect(attachments(in: try build(#"{"mediaId":"a-1"}"#)).count == 1)
    }

    // MARK: Review round 3

    /// A citation clicked in a hosted block is previewed by the pane, as one
    /// in its own text is, and never by the text's own popover: that one
    /// needs the app's library in its environment, which a hosted block
    /// has not, and trapped.
    @Test func aCitationInABlockIsPreviewedByThePane() throws {
        let passage = try #require(ScriptureAnnotationLink(startReference: 1_002_011, endReference: nil))
        let url = try #require(BookTextLink.passage(passage).url)
        var previewed: [Int] = []
        var popovers = 0
        let actions = CommentaryBlockActions(previewPassage: { previewed.append($0.startReference) })
        _ = BookInlineText.follow(
            url, footnotes: [], actions: actions.linkActions,
            preview: { _ in popovers += 1 }, selectFootnote: { _ in }, openWeb: { _ in }
        )
        #expect(previewed == [1_002_011])
        #expect(popovers == 0, "the text's own popover was asked for")
        // The provider's actions reach the pane's preview, the one its own
        // citations use.
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        var opened: [URL] = []
        pane.coordinator.openLink = { url, _ in opened.append(url) }
        pane.coordinator.previewPassage(passage)
        #expect(opened.compactMap { LampScriptureLink(previewURL: $0)?.startReference } == [1_002_011])
    }

    /// A pane made wider re-keys a grown view's height even when the view
    /// is as tall as before: a tall picture held to its greatest height is
    /// that height at both widths, where the paragraph at the new width
    /// would otherwise hold the loading height.
    @Test func aWiderPaneKeepsAGrownViewsHeight() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-commentary-wide-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Media/Commentaries/ESVSB", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 1_000, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("tall.png"))
        let sizeless = try JSONDecoder().decode(LampBookMedia.self, from: Data(#"""
        {"id":"tall","type":"image","filename":"tall.png","mimeType":"image/png"}
        """#.utf8))
        let blocks = #"[{"type":"image","mediaId":"tall"},{"type":"paragraph","content":{"text":"After."}}]"#
        let document = CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [
            unit("a", start: 1_002_008, order: 1, blocks: blocks),
        ])], style: style, media: moduleMedia([sizeless], root: root))
        let (offset, attachment) = try #require(attachments(in: document).first)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        func settle(at width: CGFloat) async throws -> CGFloat {
            for _ in 0..<300 where attachment.height(at: width, in: pane.layoutManager) <= attachment.height(at: width) + 0.5 {
                pane.layOut()
                try await Task.sleep(for: .milliseconds(10))
            }
            for _ in 0..<10 {
                pane.layOut()
                try await Task.sleep(for: .milliseconds(10))
            }
            return attachment.height(at: width, in: pane.layoutManager)
        }
        let narrow = try #require(pane.textView.textContainer?.size.width)
        let atNarrow = try await settle(at: narrow)
        pane.resize(width: 760)
        let wide = try #require(pane.textView.textContainer?.size.width)
        let atWide = try await settle(at: wide)
        #expect(atNarrow > attachment.height(at: narrow) + 100, "grown at \(narrow): \(atNarrow)")
        #expect(abs(atWide - atNarrow) < 0.5, "the same height at both widths: \(atNarrow), \(atWide)")
        let line = try #require(pane.fragment(at: offset)?.textLineFragments.first)
        #expect(abs(line.typographicBounds.height - atWide) < 0.01)
    }

    /// A media id named first with the wrong kind and then with the right
    /// one is drawn: the wrong one does not count as placing it.
    @Test func aWrongKindFirstDoesNotHideARightOneLater() throws {
        let blocks = #"""
        [{"type":"paragraph","content":{"text":"Hear it, see it.","annotations":[
          {"type":"media","start":0,"end":4,"data":{"mediaId":"map-1","mediaType":"audio"}},
          {"type":"media","start":9,"end":12,"data":{"mediaId":"map-1","mediaType":"image"}}]}}]
        """#
        let document = CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [
            unit("a", start: 1_002_008, order: 1, blocks: blocks),
        ])], style: style, media: moduleMedia([try Self.media("map-1")]))
        #expect(attachments(in: document).count == 1)
    }

    /// A commentary's picture block naming a recording, or the reverse,
    /// draws as missing, in a figure too; a book's draws the item as before.
    @Test func aBlockOfTheWrongKindDrawsAsMissing() throws {
        let block = try JSONDecoder().decode(LampBookContentBlock.self, from: Data(#"{"type":"image","mediaId":"a-1"}"#.utf8))
        let recording = try Self.recording("a-1")
        func view(kind: String) -> BookContentBlockView {
            let document = BookSectionReaderDocument(
                sectionID: "s", moduleID: "ESVSB", decoded: BookReaderDecodedBlocks(blocks: [block], discardedBlockCount: 0),
                footnotes: [], footnoteNumbers: [:], mediaByID: ["a-1": recording],
                containingKind: kind, mediaFolders: nil
            )
            return BookContentBlockView(
                block: block, document: document, moduleID: "ESVSB", libraryRootURL: URL(fileURLWithPath: "/tmp"),
                fontSize: 15, lineSpacing: 4, typeface: .serif, selectFootnote: { _ in }, presentImage: { _, _ in }
            )
        }
        #expect(view(kind: "commentary").mediaBlockView() == nil)
        #expect(view(kind: "commentary").missingMedia().detail == "Media item a-1 is not a picture.")
        #expect(view(kind: "book").mediaBlockView() != nil)
    }

    @Test func aCommentaryCaptionCannotReplayTheRecordingItsPictureBlockRefused() throws {
        let block = try JSONDecoder().decode(LampBookContentBlock.self, from: Data(#"""
        {"type":"image","mediaId":"café","caption":{"text":"Listen","annotations":[
          {"type":"media","start":0,"end":6,"data":{"mediaId":"cafe\u0301","mediaType":"audio"}}]}}
        """#.utf8))
        let document = BookSectionReaderDocument(
            sectionID: "s", moduleID: "ESVSB", decoded: BookReaderDecodedBlocks(blocks: [block], discardedBlockCount: 0),
            footnotes: [], footnoteNumbers: [:], mediaByID: ["café": try Self.recording("café")],
            containingKind: "commentary", mediaFolders: nil
        )
        let view = BookContentBlockView(
            block: block, document: document, moduleID: "ESVSB", libraryRootURL: FileManager.default.temporaryDirectory,
            fontSize: 15, lineSpacing: 4, typeface: .serif, selectFootnote: { _ in }, presentImage: { _, _ in }
        )
        #expect(view.mediaBlockView() == nil)
        let caption = try #require(block.caption?.annotatedText)
        #expect(document.placedMedia(BookFigureParts.mediaPlacements(in: caption)).map(\.id) == ["café"])
        #expect(view.unavailableCaptionMedia.isEmpty)
    }

    // MARK: Review round 4

    /// One lookup for every place a commentary names media: a table cell's
    /// annotation declaring `image` over a recording draws nothing in a
    /// commentary and draws in a book; a book's duplicate id is its last
    /// entry, as the book reader always read it.
    @Test func everyMediaLookupIsTheDocumentsOne() throws {
        let cell = LampBookAnnotatedText(text: "Listen", annotations: [
            LampBookAnnotation(type: "media", start: 0, end: 6, data: LampBookAnnotationData(mediaID: "a-1", mediaType: "image")),
        ])
        func document(_ kind: String) throws -> BookSectionReaderDocument {
            BookSectionReaderDocument(
                sectionID: "s", moduleID: "ESVSB", decoded: BookReaderDecodedBlocks(blocks: [], discardedBlockCount: 0),
                footnotes: [], footnoteNumbers: [:], mediaByID: ["a-1": try Self.recording("a-1")],
                containingKind: kind, mediaFolders: nil
            )
        }
        let placements = BookFigureParts.mediaPlacements(in: cell)
        #expect(try document("commentary").placedMedia(placements).isEmpty)
        #expect(try document("book").placedMedia(placements).map(\.id) == ["a-1"])
        #expect(try BookProseView.media(in: cell, document: document("commentary")).isEmpty)
        let book = BookSectionReaderDocument(
            sectionID: "s", moduleID: "kings", contentJSON: "[]", footnotesJSON: nil,
            mediaJSON: #"[{"id":"m","type":"image","filename":"old.png","mimeType":"image/png"},{"id":"m","type":"image","filename":"new.png","mimeType":"image/png"}]"#
        )
        #expect(book.media(id: "m", declaredKind: nil)?.filename == "new.png")
    }

    /// A note over a citation's words takes them, and the citation is then
    /// added after the unit, as one the unit's text did not link; a
    /// citation linked in the text is not.
    @Test func aCitationANoteTakesIsAppended() throws {
        let blocks = #"""
        [{"type":"paragraph","content":{"text":"See Gen 2:8 and Ps 104:2.","annotations":[
          {"type":"scripture","start":4,"end":11,"data":{"sv":1002008}},
          {"type":"footnote","start":4,"end":11,"id":"n1"},
          {"type":"scripture","start":16,"end":24,"data":{"sv":19104002}}]}}]
        """#
        let unit = LampCommentaryUnit(
            unitID: "a", moduleID: "ESVSB", moduleName: "ESVSB", bookNumber: 1, chapterNumber: 2,
            startReference: 1_002_008, endReference: nil, unitType: "verse", level: 2,
            commentary: "See Gen 2:8 and Ps 104:2.", orderIndex: 1,
            commentaryJSON: #"{"text":"See Gen 2:8 and Ps 104:2.","annotations":[{"type":"scripture","start":4,"end":11,"data":{"sv":1002008}},{"type":"scripture","start":16,"end":24,"data":{"sv":19104002}}]}"#,
            footnotesJSON: #"[{"id":"n1","content":"A note."}]"#, blocksJSON: blocks
        )
        let document = CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [unit])], style: style)
        var linked: [Int] = []
        document.text.enumerateAttribute(.link, in: NSRange(location: 0, length: document.text.length)) { value, _, _ in
            if let url = value as? URL, let link = LampScriptureLink(previewURL: url) { linked.append(link.startReference) }
        }
        #expect(linked.filter { $0 == 1_002_008 }.count == 1, "Gen 2:8 is appended once: \(linked)")
        #expect(linked.filter { $0 == 19_104_002 }.count == 1, "Ps 104:2 is linked in the text, not appended: \(linked)")
        let gen = (document.text.string as NSString).range(of: "Gen 2:8")
        #expect((document.text.attribute(.lampCommentaryNote, at: gen.location, effectiveRange: nil) as? CommentaryNoteMark)?.footnote.id == "n1")
    }

    /// Copying a selection across a figure copies its title, caption and
    /// cells, as plain and as rich text, in place of its attachment.
    @Test func copyingAcrossAFigureCopiesItsWords() throws {
        let document = chapter()
        let (offset, _) = try #require(attachments(in: document).first)
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        pane.show(document)
        pane.layOut()
        let string = document.text.string as NSString
        let from = string.range(of: "The rivers of Eden.").location
        pane.textView.setSelectedRange(NSRange(location: from, length: offset + 2 - from))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(pane.textView.writeSelection(to: board, types: [.string, .rtf]))
        let plain = try #require(board.string(forType: .string))
        for words in ["The rivers of Eden.", "The Four Rivers", "Pishon", "Havilah"] {
            #expect(plain.contains(words), "\(words) in \(plain)")
        }
        #expect(!plain.contains("\u{FFFC}"))
        let rtf = try #require(board.data(forType: .rtf))
        let rich = try #require(NSAttributedString(rtf: rtf, documentAttributes: nil))
        #expect(rich.string.contains("The Four Rivers") && rich.string.contains("Pishon"))
    }

    /// A note whose only content is a picture draws that picture, in the
    /// pane under its number and in its popover.
    @Test func aNoteOfOnlyAPictureDrawsIt() throws {
        let unit = LampCommentaryUnit(
            unitID: "a", moduleID: "ESVSB", moduleName: "ESVSB", bookNumber: 1, chapterNumber: 2,
            startReference: 1_002_008, endReference: nil, unitType: "verse", level: 2,
            orderIndex: 1,
            footnotesJSON: #"[{"id":"n1","content":{"text":"","annotations":[{"type":"media","start":0,"end":0,"data":{"mediaId":"map-1"}}]}}]"#,
            blocksJSON: #"[{"type":"paragraph","content":{"text":"Eden.","footnote_refs":[{"id":"n1","offset":5}]}}]"#
        )
        let document = CommentaryDocument.build(
            title: "Genesis 2", pages: [LampCommentaryPage(units: [unit])], style: style, media: moduleMedia([try Self.media("map-1")])
        )
        let found = attachments(in: document)
        #expect(found.compactMap { if case .media(let media) = $0.1.content { media.id } else { nil } } == ["map-1"])
        let marker = NSMaxRange((document.text.string as NSString).range(of: "Eden."))
        let mark = try #require(document.text.attribute(.lampCommentaryNote, at: marker, effectiveRange: nil) as? CommentaryNoteMark)
        #expect(BookProseView.media(in: mark.footnote.content.annotatedText, document: mark.document).map(\.id) == ["map-1"])
    }

    // MARK: Review round 5

    /// What a unit links is read from its own first character: the break
    /// before it carries the unit before's attributes, and a link ending
    /// that unit is not this one's.
    @Test func aLinkEndingTheUnitBeforeIsNotThisOnes() throws {
        func unit(_ id: String, order: Int, blocks: String, json: String, notes: String? = nil) -> LampCommentaryUnit {
            LampCommentaryUnit(
                unitID: id, moduleID: "ESVSB", moduleName: "ESVSB", bookNumber: 1, chapterNumber: 2,
                startReference: 1_002_004 + order, endReference: nil, unitType: "verse", level: 2,
                commentary: "x", orderIndex: order, commentaryJSON: json, footnotesJSON: notes, blocksJSON: blocks
            )
        }
        let a = unit("a", order: 1,
                     blocks: #"[{"type":"paragraph","content":{"text":"As in Gen 2:8","annotations":[{"type":"scripture","start":6,"end":13,"data":{"sv":1002008}}]}}]"#,
                     json: #"{"text":"As in Gen 2:8","annotations":[{"type":"scripture","start":6,"end":13,"data":{"sv":1002008}}]}"#)
        let b = unit("b", order: 2,
                     blocks: #"[{"type":"paragraph","content":{"text":"Gen 2:8 again.","annotations":[{"type":"scripture","start":0,"end":7,"data":{"sv":1002008}},{"type":"footnote","start":0,"end":7,"id":"n1"}]}}]"#,
                     json: #"{"text":"Gen 2:8 again.","annotations":[{"type":"scripture","start":0,"end":7,"data":{"sv":1002008}}]}"#,
                     notes: #"[{"id":"n1","content":"A note."}]"#)
        let document = CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [a, b])], style: style)
        var linked = 0
        document.text.enumerateAttribute(.link, in: NSRange(location: 0, length: document.text.length)) { value, _, _ in
            if let url = value as? URL, LampScriptureLink(previewURL: url)?.startReference == 1_002_008 { linked += 1 }
        }
        #expect(linked == 2, "A's link in its text, and B's appended: \(linked)")
    }

    /// A commentary or dictionary block whose own item does not draw still draws
    /// the pictures its caption places; a book's draws only the box.
    @Test func aCaptionsPicturesDrawWhenItsBlocksItemDoesNot() throws {
        let block = try JSONDecoder().decode(LampBookContentBlock.self, from: Data(#"""
        {"type":"image","mediaId":"a-1","caption":{"text":"See the map.","annotations":[{"type":"media","start":8,"end":11,"data":{"mediaId":"map-1"}}]}}
        """#.utf8))
        func view(_ kind: String) throws -> BookContentBlockView {
            let document = BookSectionReaderDocument(
                sectionID: "s", moduleID: "ESVSB", decoded: BookReaderDecodedBlocks(blocks: [block], discardedBlockCount: 0),
                footnotes: [], footnoteNumbers: [:],
                mediaByID: ["a-1": try Self.recording("a-1"), "map-1": try Self.media("map-1")],
                containingKind: kind, mediaFolders: nil
            )
            return BookContentBlockView(
                block: block, document: document, moduleID: "ESVSB", libraryRootURL: URL(fileURLWithPath: "/tmp"),
                fontSize: 15, lineSpacing: 4, typeface: .serif, selectFootnote: { _ in }, presentImage: { _, _ in }
            )
        }
        for kind in ["commentary", "dictionary"] {
            #expect(try view(kind).mediaBlockView() == nil)
            #expect(try view(kind).unavailableCaptionMedia.map(\.id) == ["map-1"])
        }
        #expect(try view("book").unavailableCaptionMedia.isEmpty)
    }

    /// Prose places a picture as core's projection keeps it: a point at the
    /// text's end draws, one past it does not.
    @Test func aMediaPointPastTheTextsEndDoesNotDraw() throws {
        func build(at offset: Int) throws -> CommentaryDocument {
            let blocks = #"[{"type":"paragraph","content":{"text":"See.","annotations":[{"type":"media","start":\#(offset),"end":\#(offset),"data":{"mediaId":"map-1"}}]}}]"#
            return CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: [
                unit("a", start: 1_002_008, order: 1, blocks: blocks),
            ])], style: style, media: moduleMedia([try Self.media("map-1")]))
        }
        #expect(attachments(in: try build(at: 4)).count == 1)
        #expect(attachments(in: try build(at: 9)).isEmpty)
    }

    // MARK: Drawn without a scroll

    /// A chapter of twenty verse units, the one at `figureAt` a short
    /// paragraph and then a figure that fills most of the pane, as the first
    /// unit of a chapter in a study Bible can be.
    private func chapter(figureAt: Int) -> CommentaryDocument {
        let words = String(repeating: "Words of the figure, wrapping over lines. ", count: 9)
        let figure = #"[{"type":"paragraph","content":{"text":"A short paragraph before the figure."}},{"type":"figure","id":"chart-1","title":{"text":"The Figure"},"children":[{"type":"paragraph","content":{"text":"\#(words)"}},\#(Self.table),{"type":"paragraph","content":{"text":"\#(words)"}}]}]"#
        let prose = #"[{"type":"paragraph","content":{"text":"\#(String(repeating: "A note on the verse, wrapping over lines. ", count: 12))"}}]"#
        return CommentaryDocument.build(title: "Genesis 2", pages: [LampCommentaryPage(units: (1...20).map {
            unit("v\($0)", start: 1_002_000 + $0, order: $0, blocks: $0 == figureAt ? figure : prose)
        })], style: style)
    }

    /// What a frame does by itself, with no pass over the viewport asked
    /// for (`GatePane.layOut` asks for two): the views laid out, the window
    /// drawn, and a moment of the run loop and the main actor.
    private func frame(_ pane: GatePane) async throws {
        pane.scrollView.tile()
        pane.window.contentView?.layoutSubtreeIfNeeded()
        pane.window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        try await Task.sleep(for: .milliseconds(10))
    }

    /// Whether the figure's view is in the pane's text view, in its window.
    private func figureIsIn(_ pane: GatePane) -> Bool {
        pane.textView.attachmentViews().contains { $0 is NSHostingView<CommentaryBlockView> && $0.window === pane.window }
    }

    /// A figure on screen when a chapter opens is drawn without a scroll.
    /// TextKit makes a block's view provider a turn after the pass over the
    /// viewport that lays it out, and puts the view in only at a later
    /// pass, which nothing but a scroll ran: the pane was blank from the
    /// figure down until the owner scrolled it (ESVSB, Revelation 21).
    @Test func aFigureOnScreenWhenTheChapterOpensIsDrawn() async throws {
        let document = chapter(figureAt: 1)
        let pane = try GatePane(width: 410, height: 700)
        defer { pane.close() }
        pane.coordinator.show(document)
        for _ in 0..<30 where !figureIsIn(pane) { try await frame(pane) }
        #expect(figureIsIn(pane), "the figure's view is in the pane, with no scroll")
        #expect(!pane.switchedToTextKit1)
    }

    /// So is a figure a jump to its verse brings on screen.
    @Test func aFigureAJumpBringsOnScreenIsDrawn() async throws {
        let document = chapter(figureAt: 12)
        let pane = try GatePane(width: 410, height: 700)
        defer { pane.close() }
        pane.coordinator.show(document)
        for _ in 0..<5 { try await frame(pane) }
        #expect(!figureIsIn(pane), "the figure is far below the top")
        pane.follow(1_002_012)
        for _ in 0..<30 where !figureIsIn(pane) { try await frame(pane) }
        #expect(figureIsIn(pane), "the figure's view is in the pane after the jump")
        let target = try #require(document.target(for: 1_002_012))
        let location = try #require(document.location(of: target))
        let lineTop = try #require(pane.firstLineTop(at: location))
        #expect(abs(lineTop - pane.scrollView.contentView.bounds.minY - 6) < 0.5, "the jump's passage stays 6pt under the top edge")
        #expect(!pane.switchedToTextKit1)
    }
}

extension CommentaryBlockAttachmentTests {
    @Test func dictionaryLinksInCommentaryReachThePane() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/PEEK_John.json")
        let archive = try LampModuleCompiler().compile(
            data: Data(contentsOf: source), sourceFilename: source.lastPathComponent,
            destinationURL: root.appendingPathComponent("PEEK_John.lamp")
        )
        let library = LampLibrary(rootURL: root.appendingPathComponent("Library"))
        _ = try await library.install(from: archive.outputURL)
        let pages = try await library.commentaryPages(bookNumber: 43, chapterNumber: 11)
        let document = CommentaryDocument.build(title: "John 11", pages: pages, style: style)
        let range = (document.text.string as NSString).range(of: "Bethany")
        try #require(range.location != NSNotFound)
        let written = try #require(document.text.attribute(.link, at: range.location, effectiveRange: nil) as? URL)
        let place = DictionaryArticlePlace(moduleID: "djg", key: "bethany")
        #expect(BookTextLink(url: written) == .place(place.link, web: nil))
        let pane = try GatePane(width: 410)
        defer { pane.close() }
        var opened: [LampApplicationLink] = []
        pane.coordinator.openPlace = { link, _, _, _ in opened.append(link) }
        let url = try #require(place.link.placeURL)
        for link in [written, url] {
            #expect(pane.coordinator.textView(pane.textView, clickedOnLink: link, at: 0))
            let actions = CommentaryBlockActions(openPlace: { pane.coordinator.openPlace($0, otherwise: $1) })
            _ = BookInlineText.follow(link, footnotes: [], actions: actions.linkActions,
                                      preview: { _ in }, selectFootnote: { _ in }, openWeb: { _ in })
        }
        #expect(opened == Array(repeating: place.link, count: 4))
    }
}
