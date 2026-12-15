import AppKit
import Combine
import Foundation
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// The reader marks the words a dictionary lookup was made from while the
/// study pane shows their entry: the whole of a lookup that runs over
/// several words and across a highlight's edge or red letters, drawn over
/// the text and never written into it, and gone again by the rules the
/// study pane keeps (`StudyPaneState.lookupMark`).
@MainActor
struct ReaderLookupMarkTests {
    // MARK: The verse

    /// Genesis 1:1 with "In the beginning" one lookup (H7225) over three
    /// words, red letters from "the" on and a highlight from "beginning", so
    /// the lookup's words carry three sets of attributes. "God" and
    /// "created" are lookups of their own.
    static let verseText = "In the beginning God created the heavens and the earth."
    static let reference = 1_001_001

    static func verse(_ text: String = verseText, annotations: [LampVerseAnnotation]? = nil) -> LampVerse {
        LampVerse(
            id: reference, number: 1, text: text, beginsParagraph: true,
            annotations: annotations ?? [
                LampVerseAnnotation(kind: "strongs", startOffset: 0, endOffset: 16, strongs: "H7225"),
                LampVerseAnnotation(kind: "strongs", startOffset: 17, endOffset: 20, strongs: "H430"),
                LampVerseAnnotation(kind: "strongs", startOffset: 21, endOffset: 28, strongs: "H1254"),
                LampVerseAnnotation(kind: "red-letter", startOffset: 3, endOffset: 28),
            ]
        )
    }

    /// "beginning God", in Characters.
    static func highlight(start: Int = 7, end: Int = 20, style: LampHighlightStyle = .highlight) -> LampVerseHighlight {
        LampVerseHighlight(
            id: 1, setID: "personal-highlights:TEST", translationID: "TEST",
            reference: reference, startOffset: start, endOffset: end, style: style, color: "FFCC00"
        )
    }

    /// The verse as the reader builds it.
    static func text(
        _ verse: LampVerse? = nil, fontSize: CGFloat = 18, highlights: [LampVerseHighlight]? = nil,
        column: ReaderVerseColumn = .reading
    ) -> NSAttributedString {
        let verse = verse ?? Self.verse()
        let highlights = highlights ?? [highlight()]
        return ReaderVerseText(
            fontSize: fontSize,
            lineSpacing: LampTextScale.readerLineSpacing.defaultValue,
            typeface: ProseTypeface.readerDefault,
            selectedVerse: nil,
            highlights: { _, _ in highlights },
            apparatus: { _, _ in nil }
        ).verses([verse], column: column).text
    }

    static func range(of words: String, in text: NSAttributedString) -> NSRange {
        (text.string as NSString).range(of: words)
    }

    // MARK: Finding the words

    /// From any of its words, the lookup is the whole of them, though its
    /// attributes change twice inside it.
    @Test func theWholeLookupIsFoundFromAnyOfItsWords() throws {
        let text = Self.text()
        let span = Self.range(of: "In the beginning", in: text)
        var first = NSRange()
        _ = text.attributes(at: span.location, effectiveRange: &first)
        #expect(NSMaxRange(first) < NSMaxRange(span), "a fixture whose lookup's attributes change inside it")
        for words in ["In", "the", "beginning"] {
            let found = try #require(ReaderLookupMarks.mark(at: Self.range(of: words, in: text).location + 1, in: text))
            #expect(found.range == span, "from \(words)")
            #expect(found.mark.occurrence == 0)
            #expect(found.mark.translationID == nil)
            #expect(ReaderLookupMarks.range(of: found.mark, in: text) == span)
        }
        // The next lookup is its own, and the space between them is none.
        let god = try #require(ReaderLookupMarks.mark(at: Self.range(of: "God", in: text).location, in: text))
        #expect(god.range == Self.range(of: "God", in: text))
        #expect(ReaderLookupMarks.mark(at: NSMaxRange(span), in: text) == nil)
        // The link is the one a click follows.
        let godURL = try #require(URL(string: god.mark.link))
        let lookup = try #require(LexiconLookupLink(url: godURL))
        #expect(lookup.keys == ["H430"] && lookup.reference == Self.reference && lookup.word == "God")
        #expect(ReaderLookupMarks.belongs(god.mark, to: lookup))
        let wordless = try #require(LexiconLookupLink(keys: ["H430"], reference: Self.reference))
        #expect(!ReaderLookupMarks.belongs(god.mark, to: wordless))
    }

    /// A note's numeral set among a lookup's words parts its run but not the
    /// lookup; words between two runs of one link do.
    @Test func aNotesNumeralAmongTheWordsIsPartOfTheirRun() {
        let link = "lamp-lexicon://lookup?key=H7225&reference=1001001&word=In%20the%20beginning"
        let text = NSMutableAttributedString()
        func run(_ string: String, link: String? = nil, apparatus: Bool = false) {
            var attributes: [NSAttributedString.Key: Any] = [:]
            if let link { attributes[ReaderLookupMarks.link] = link }
            if apparatus { attributes[ReaderTextMarks.apparatus] = true }
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        run("In the", link: link)
        run("12", apparatus: true)
        run(" beginning", link: link)
        run(" and ")
        run("In the beginning", link: link)
        let first = NSRange(location: 0, length: 18)
        #expect((text.string as NSString).substring(with: first) == "In the12 beginning")
        let found = ReaderLookupMarks.mark(at: 10, in: text)
        #expect(found?.range == first)
        #expect(found?.mark.occurrence == 0)
        let second = ReaderLookupMarks.mark(at: 25, in: text)
        #expect(second?.range == NSRange(location: 23, length: 16))
        #expect(second?.mark.occurrence == 1, "the words between part it")
    }

    /// The same word, looked up the same way, twice in a verse: each is its
    /// own mark, and marks only itself.
    @Test func theSameWordTwiceInAVerseIsTwoMarks() throws {
        let words = "the LORD is good; the LORD is near"
        let text = Self.text(Self.verse(words, annotations: [
            LampVerseAnnotation(kind: "strongs", startOffset: 0, endOffset: 8, strongs: "H3068"),
            LampVerseAnnotation(kind: "strongs", startOffset: 18, endOffset: 26, strongs: "H3068"),
        ]), highlights: [])
        let string = text.string as NSString
        let first = string.range(of: "the LORD")
        let rest = NSRange(location: NSMaxRange(first), length: string.length - NSMaxRange(first))
        let second = string.range(of: "the LORD", range: rest)
        let a = try #require(ReaderLookupMarks.mark(at: first.location + 4, in: text))
        let b = try #require(ReaderLookupMarks.mark(at: second.location + 4, in: text))
        #expect(LampExactID.same(a.mark.link, b.mark.link))
        #expect(a.mark != b.mark)
        #expect(ReaderLookupMarks.range(of: a.mark, in: text) == first)
        #expect(ReaderLookupMarks.range(of: b.mark, in: text) == second)
    }

    /// A companion's words are the companion's: the translation being read's
    /// same link is not them, and theirs is not it.
    @Test func aCompanionsWordsAreItsOwn() throws {
        let reading = Self.text()
        let companion = Self.text(column: .companion("KJV"))
        let read = try #require(ReaderLookupMarks.mark(at: Self.range(of: "the", in: reading).location, in: reading))
        let theirs = try #require(ReaderLookupMarks.mark(at: Self.range(of: "the", in: companion).location, in: companion))
        #expect(LampExactID.same(read.mark.link, theirs.mark.link))
        #expect(theirs.mark.translationID == "KJV")
        #expect(ReaderLookupMarks.range(of: theirs.mark, in: reading) == nil)
        #expect(ReaderLookupMarks.range(of: read.mark, in: companion) == nil)
    }

    /// Links and translations by their bytes: a word spelled with a
    /// combining accent is another lookup from the same word precomposed.
    @Test func marksCompareByTheirBytes() {
        let composed = ReaderLookupMark(link: "w=Caf\u{E9}", translationID: "Caf\u{E9}", occurrence: 0)
        #expect(composed != ReaderLookupMark(link: "w=Cafe\u{301}", translationID: "Caf\u{E9}", occurrence: 0))
        #expect(composed != ReaderLookupMark(link: "w=Caf\u{E9}", translationID: "Cafe\u{301}", occurrence: 0))
        #expect(composed == ReaderLookupMark(link: "w=Caf\u{E9}", translationID: "Caf\u{E9}", occurrence: 0))
    }

    // MARK: Hosted

    /// The reader's rows in a window never put on screen: its text views,
    /// each with the overlay that answers the pointer, as the reader sets
    /// them up, under the reader's lookup marker.
    @MainActor
    final class Host {
        let window: NSWindow
        let store: ReaderLexicalHoverStore
        let marker: ReaderLookupMarker
        let hosting: NSHostingView<AnyView>
        let width: CGFloat

        init(texts: [NSAttributedString], appearance: NSAppearance.Name = .aqua, width: CGFloat = 640) {
            self.width = width
            window = NSWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: 400),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            store = ReaderLexicalHoverStore()
            marker = ReaderLookupMarker()
            hosting = NSHostingView(rootView: AnyView(EmptyView()))
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: 400)
            window.contentView = hosting
            show(texts)
            store.attach(to: window)
            store.configure(isDetailsEnabled: true)
        }

        /// The rows' text, drawn again as the reader draws it again.
        func show(_ texts: [NSAttributedString]) {
            hosting.rootView = AnyView(
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(texts.indices, id: \.self) { index in
                        ReaderSelectableText(attributedText: texts[index], openLink: { _ in })
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, ReaderTextInset.horizontal)
                            .padding(.vertical, 3)
                            .overlay {
                                ReaderNativeContextMenuAugmenter(
                                    entries: [], openLink: { _ in }, participatesInLexicalHover: true
                                )
                            }
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: width, height: 400, alignment: .topLeading)
                .environment(\.readerLookupMarker, marker)
            )
            hosting.layoutSubtreeIfNeeded()
        }

        /// The rows' text views, top first.
        var textViews: [ReaderTextView] {
            func all(in view: NSView) -> [ReaderTextView] {
                ((view as? ReaderTextView).map { [$0] } ?? []) + view.subviews.flatMap(all)
            }
            return all(in: hosting).sorted {
                $0.convert(NSPoint.zero, to: nil).y > $1.convert(NSPoint.zero, to: nil).y
            }
        }

        /// The middle of a character's glyph, in the view's space: of the
        /// room a selection of it fills. `boundingRect` of one glyph is the
        /// font's whole box, several glyphs wide in some faces.
        func point(ofCharacter index: Int, in textView: ReaderTextView) throws -> NSPoint {
            let layoutManager = try #require(textView.layoutManager)
            let container = try #require(textView.textContainer)
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            var box: NSRect?
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: NSRange(location: glyph, length: 1),
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
            ) { rect, stop in
                box = rect
                stop.pointee = true
            }
            let found = try #require(box)
            return NSPoint(x: found.midX + textView.textContainerOrigin.x, y: found.midY + textView.textContainerOrigin.y)
        }

        /// A plain click on a character, pressed and let go where it was
        /// pressed, as a person clicks a word.
        ///
        /// Handed to the store as its event monitor hands it every press in
        /// the app. Sent through the window instead, the text view's own
        /// tracking of a click with no pointer behind it ends the test
        /// process once the test returns, with no result reported.
        func click(onCharacter index: Int, in textView: ReaderTextView) throws -> ReaderLinkActivation? {
            let point = textView.convert(try self.point(ofCharacter: index, in: textView), to: nil)
            let down = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            ))
            // No pointer is under a made click: it stays where it pressed.
            store.pointerLocation = { down.cgEvent?.location }
            var activation: ReaderLinkActivation?
            let subscription = store.linkActivations.sink { activation = $0 }
            defer { subscription.cancel() }
            store.observe(down)
            // A click is followed once it is let go: a turn of the run loop
            // later.
            for _ in 0..<50 where activation == nil {
                RunLoop.main.run(mode: .default, before: .distantPast)
            }
            return activation
        }

        func close() {
            window.close()
        }
    }

    /// The view drawn into a bitmap, as it draws itself on screen.
    static func render(_ view: NSView) throws -> NSBitmapImageRep {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    /// The colour drawn at a point in the view's space.
    static func color(at point: NSPoint, in bitmap: NSBitmapImageRep, of view: NSView) -> NSColor? {
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let y = view.isFlipped ? point.y : view.bounds.height - point.y
        return bitmap.colorAt(x: Int(point.x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
    }

    /// A click on "the", red and not highlighted, marks "In the beginning"
    /// whole and no more, by drawing alone: the text is the one the reader
    /// built, attribute for attribute.
    @Test func aClickOnALookupMarksItsWholeRunAndLeavesTheTextAlone() throws {
        _ = NSApplication.shared
        let text = Self.text()
        let host = Host(texts: [text])
        defer { host.close() }
        let textView = try #require(host.textViews.first)
        let span = Self.range(of: "In the beginning", in: text)
        let unmarked = try Self.render(textView)

        let activation = try #require(try host.click(onCharacter: span.location + 4, in: textView))
        let lookup = try #require(LexiconLookupLink(url: activation.url))
        #expect(lookup.keys == ["H7225"] && lookup.word == "In the beginning")
        let clicked = try #require(activation.mark)
        #expect(ReaderLookupMarks.belongs(clicked, to: lookup))

        // As the reader hands it on: with the lookup, through the library's
        // request, to its tab's study pane, which hands it back to be drawn
        // while it shows the entry.
        let (model, root, temporary) = try Self.model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = ReaderWorkspace()
        model.requestDictionaryLookup(keys: lookup.keys, word: lookup.word, lookupMark: clicked, in: reader)
        let pane = StudyPaneState()
        pane.lookUp(try #require(model.dictionaryLookupRequest), in: reader)
        host.marker.show(pane.shownLookupMark(isStudyShown: true))
        #expect(textView.lookupMarkRange == span)
        let pieces = textView.lookupMarkPieces()
        #expect(pieces.count == 1, "one line")

        // Nothing written into the text.
        let storage = try #require(textView.textStorage)
        #expect(storage.isEqual(to: text))
        #expect(textView.attributedString().isEqual(to: text))

        // Drawn: the space inside the words is tinted; the space after them,
        // in the highlight, is as it was.
        let marked = try Self.render(textView)
        func at(_ index: Int, _ bitmap: NSBitmapImageRep) throws -> NSColor {
            var point = try host.point(ofCharacter: index, in: textView)
            point.y = try #require(pieces.first).ground.midY
            return try #require(Self.color(at: point, in: bitmap, of: textView))
        }
        let inside = span.location + 2
        #expect((text.string as NSString).substring(with: NSRange(location: inside, length: 1)) == " ")
        let before = try at(inside, unmarked), now = try at(inside, marked)
        #expect(now.alphaComponent > before.alphaComponent + 0.05, "tinted: \(before) then \(now)")
        #expect(now.blueComponent > now.greenComponent + 0.3 && now.redComponent > now.greenComponent + 0.2,
                "in the original-language purple: \(now)")
        // Just past its end, in the highlight: as it was.
        let ground = try #require(pieces.first).ground
        let past = NSPoint(x: ground.maxX + 1, y: ground.midY)
        #expect(Self.color(at: past, in: marked, of: textView) == Self.color(at: past, in: unmarked, of: textView))
        #expect(try at(NSMaxRange(span), marked).alphaComponent > 0.1, "a highlight's ground is there")
        // Where it lies under the highlight, below "beginning": its line,
        // between the letters' feet, seen through the highlight's ground.
        let overlap = try host.point(ofCharacter: span.location + 11, in: textView)
        let foot = NSPoint(x: overlap.x, y: try #require(pieces.first).line.midY)
        let lined = try #require(Self.color(at: foot, in: marked, of: textView))
        let highlighted = try #require(Self.color(at: foot, in: unmarked, of: textView))
        #expect(highlighted.alphaComponent > 0.1, "the highlight is under it")
        // The purple line itself, not the tint alone: far more blue than the
        // yellow highlight has, and less green.
        #expect(lined.blueComponent > highlighted.blueComponent + 0.3, "the line under the highlight: \(lined)")
        #expect(highlighted.greenComponent > lined.greenComponent + 0.2, "\(highlighted) then \(lined)")

        // Gone with the entry.
        host.marker.show(nil)
        #expect(textView.lookupMarkRange == nil)
        #expect(textView.lookupMarkPieces().isEmpty)
        #expect(try at(inside, Self.render(textView)) == before)
    }

    /// The reader draws its text again — another size, the verse lower on
    /// the page — and the same words are marked in it; a text without them
    /// marks nothing.
    @Test func textDrawnAgainIsMarkedAgain() throws {
        _ = NSApplication.shared
        let text = Self.text()
        let other = Self.text(LampVerse(id: 1_001_002, number: 2, text: "And the earth was without form.", beginsParagraph: false))
        let host = Host(texts: [text])
        defer { host.close() }
        let mark = try #require(ReaderLookupMarks.mark(at: Self.range(of: "the", in: text).location, in: text)?.mark)
        host.marker.show(mark)
        #expect(host.textViews.first?.lookupMarkRange == Self.range(of: "In the beginning", in: text))

        let larger = Self.text(fontSize: 24, highlights: [Self.highlight(start: 0, end: 30, style: .underlineSolid)])
        host.show([other, larger])
        let views = host.textViews
        #expect(views.count == 2)
        #expect(views.first?.attributedString().isEqual(to: other) == true)
        #expect(views.first?.lookupMarkRange == nil, "the verse is not in it")
        #expect(views.last?.attributedString().isEqual(to: larger) == true)
        #expect(views.last?.lookupMarkRange == Self.range(of: "In the beginning", in: larger))
    }

    // MARK: When it goes

    static func model() throws -> (model: LibraryModel, root: URL, temporary: TemporaryDefaults) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-lookup-mark-\(UUID().uuidString)")
        let temporary = TemporaryDefaults("lamp.lookup-mark.")
        let defaults = temporary.defaults
        let model = LibraryModel(
            library: LampLibrary(rootURL: root.appendingPathComponent("Library")), defaults: defaults,
            agentApplicationSupportURL: nil
        )
        return (model, root, temporary)
    }

    private func mark(_ words: String = "the") throws -> ReaderLookupMark {
        let text = Self.text()
        return try #require(ReaderLookupMarks.mark(at: Self.range(of: words, in: text).location, in: text)?.mark)
    }

    /// Another lookup, from anywhere: one from the reader's words moves the
    /// mark to them, any other takes it away.
    @Test func anotherLookupMovesTheMarkOrTakesItAway() throws {
        let pane = StudyPaneState()
        let first = try mark("the"), second = try mark("God")
        pane.lookUp(DictionaryLookup(keys: ["H7225"], word: "In the beginning"), mark: first)
        #expect(pane.shownLookupMark(isStudyShown: true) == first)
        pane.lookUp(DictionaryLookup(keys: ["H430"], word: "God"), mark: second)
        #expect(pane.shownLookupMark(isStudyShown: true) == second)
        // The verse pane's, Search's or an entry's own link: no words.
        pane.lookUp(DictionaryLookup(keys: ["H430"], word: "God"))
        #expect(pane.shownLookupMark(isStudyShown: true) == nil)
    }

    /// The reader's lookup reaches the pane with its words: the library's
    /// request carries them, and a request from anywhere else carries none.
    @Test func theLibrarysRequestCarriesTheWords() throws {
        let (model, root, temporary) = try Self.model()
        defer { temporary.remove() }
        defer { try? FileManager.default.removeItem(at: root) }
        let words = try mark()
        let reader = ReaderWorkspace(), otherTab = ReaderWorkspace()
        model.requestDictionaryLookup(keys: [" h7225 "], word: "In the beginning", lookupMark: words, in: reader)
        let request = try #require(model.dictionaryLookupRequest)
        #expect(request.keys == ["H7225"])
        #expect(request.lookupMark == words)

        // Taken up beside the reader it came from: marked.
        let pane = StudyPaneState()
        pane.lookUp(request, in: reader)
        #expect(pane.dictionaryLookup?.keys == ["H7225"])
        #expect(pane.shownLookupMark(isStudyShown: true) == words)
        // Taken up by another tab's pane: the entry, and no words of
        // another reader's marked.
        let otherPane = StudyPaneState()
        otherPane.lookUp(request, in: otherTab)
        #expect(otherPane.dictionaryLookup?.keys == ["H7225"])
        #expect(otherPane.shownLookupMark(isStudyShown: true) == nil)

        // From anywhere else: no words.
        model.requestDictionaryLookup(keys: ["H430"])
        #expect(model.dictionaryLookupRequest?.lookupMark == nil)
        model.requestDictionaryLookup(keys: ["H430"], lookupMark: words)
        #expect(model.dictionaryLookupRequest?.lookupMark == nil, "words of no reader")
    }

    /// The reader's own watch on its pane hands the mark to its text views,
    /// takes it back as the pane moves on, and drops it when the column
    /// closes.
    @Test func theReadersWatchHandsTheMarkOnAndDropsIt() throws {
        _ = NSApplication.shared
        let words = try mark()
        let pane = StudyPaneState()
        let marker = ReaderLookupMarker()
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 40, height: 40),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingView(rootView: ReaderLookupMarkSync(pane: pane, isStudyShown: true, marker: marker))
        hosting.frame = NSRect(x: 0, y: 0, width: 40, height: 40)
        window.contentView = hosting
        /// Until the watch has seen it: a few turns of the run loop.
        func settle(until done: () -> Bool) {
            for _ in 0..<50 where !done() {
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(mode: .default, before: .distantPast)
            }
        }
        pane.lookUp(DictionaryLookup(keys: ["H7225"], word: "In the beginning"), mark: words)
        settle { marker.mark == words }
        #expect(marker.mark == words)
        pane.tool = "notes"
        settle { marker.mark == nil }
        #expect(marker.mark == nil)

        pane.lookUp(DictionaryLookup(keys: ["H7225"], word: "In the beginning"), mark: words)
        settle { marker.mark == words }
        #expect(marker.mark == words)
        hosting.rootView = ReaderLookupMarkSync(pane: pane, isStudyShown: false, marker: marker)
        settle { marker.mark == nil && pane.lookupMark == nil }
        #expect(marker.mark == nil)
        #expect(pane.lookupMark == nil, "dropped, not hidden")
    }

    /// In a left-to-right line, a lookup of a Latin word and a Hebrew one
    /// marks the two, and not the untagged Hebrew word drawn between them.
    @Test func aLookupAcrossADirectionChangeMarksOnlyItsWords() throws {
        _ = NSApplication.shared
        let font = NSFont(name: "Times New Roman", size: 18) ?? .systemFont(ofSize: 18)
        let text = NSMutableAttributedString(string: "Alpha \u{05D0}\u{05D1}\u{05D2} \u{05D3}\u{05D4}\u{05D5} Zeta", attributes: [.font: font])
        let tagged = NSRange(location: 0, length: 9)
        text.addAttribute(ReaderLookupMarks.link, value: "lamp-lexicon://lookup?key=H1&reference=1001001", range: tagged)
        let host = Host(texts: [text])
        defer { host.close() }
        let textView = try #require(host.textViews.first)
        host.marker.show(try #require(ReaderLookupMarks.mark(at: 0, in: text)?.mark))
        #expect(textView.lookupMarkRange == tagged)
        let pieces = textView.lookupMarkPieces()
        func covered(_ index: Int) throws -> Bool {
            let point = try host.point(ofCharacter: index, in: textView)
            return pieces.contains { $0.ground.contains(point) }
        }
        for index in [0, 2, 6, 7, 8] {
            #expect(try covered(index), "tagged \(index)")
        }
        let between = (text.string as NSString).range(of: "\u{05D3}\u{05D4}\u{05D5}")
        for index in between.location..<NSMaxRange(between) {
            #expect(try !covered(index), "untagged \(index)")
        }
    }

    /// Shown only while the pane is open beside the reader on the
    /// dictionary, with the entry it was made with up: closed, turned to
    /// another tool or typed into, it shows none, and coming back to the
    /// dictionary does not bring it back.
    @Test func theMarkShowsOnlyWhileTheDictionaryShowsItsEntry() throws {
        let words = try mark()
        let pane = StudyPaneState()
        pane.lookUp(DictionaryLookup(keys: ["H7225"], word: "In the beginning"), mark: words)
        #expect(pane.shownLookupMark(isStudyShown: false) == nil, "the column closed")
        #expect(pane.shownLookupMark(isStudyShown: true) == words)

        // Another tool, then the dictionary again.
        pane.tool = "notes"
        #expect(pane.shownLookupMark(isStudyShown: true) == nil)
        pane.tool = "dictionary"
        #expect(pane.shownLookupMark(isStudyShown: true) == nil, "not marked again")

        // A query typed in the entry's place.
        pane.lookUp(DictionaryLookup(keys: ["H7225"], word: "In the beginning"), mark: words)
        pane.dictionaryLookup = nil
        #expect(pane.shownLookupMark(isStudyShown: true) == nil)

        // An analysis opened over the entry is still the word's.
        pane.lookUp(DictionaryLookup(keys: ["H7225"], word: "In the beginning"), mark: words)
        pane.analysisKeys = ["H7225"]
        #expect(pane.shownLookupMark(isStudyShown: true) == words)
    }

    /// The reader moving on — the column closed, another chapter, book or
    /// translation, the companions changed — drops the mark and keeps the
    /// entry; a tab's pane taken up afresh has none.
    @Test func theReaderMovingOnDropsTheMark() throws {
        let words = try mark()
        let pane = StudyPaneState()
        pane.lookUp(DictionaryLookup(keys: ["H7225"], word: "In the beginning"), mark: words)
        pane.dropLookupMark()
        #expect(pane.lookupMark == nil)
        #expect(pane.shownLookupMark(isStudyShown: true) == nil)
        #expect(pane.dictionaryLookup != nil, "the entry stays")

        pane.lookUp(DictionaryLookup(keys: ["H7225"], word: "In the beginning"), mark: words)
        pane.adopt(
            ReaderTabSidebar(studyTool: "dictionary", dictionaryKeys: ["H7225"], dictionaryWord: "In the beginning"),
            defaultTool: "commentary"
        )
        #expect(pane.dictionaryLookup != nil)
        #expect(pane.shownLookupMark(isStudyShown: true) == nil)
    }
}
