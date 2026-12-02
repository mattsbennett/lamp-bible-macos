import Foundation
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// Slide Studio's wash (record 0111): one writer, cleared where the picture
/// leaves the slide's back, and one step of undo a drag.
struct StudioWashTests {
    private static func behind(wash: Double? = nil) -> LampPresentationBlock {
        .init(id: "bg", kind: .image, assetPath: "Assets/b.jpg", altText: "B", placement: .background, wash: wash)
    }

    @Test func theWriterKeepsHundredthsAndOnlyBehindTheSlide() {
        var block = Self.behind()
        LampStudioWash.write(0.456, to: &block)
        #expect(block.wash == 0.46)
        LampStudioWash.write(1.4, to: &block)
        #expect(block.wash == 1)
        for none in [0, -0.3, .nan, nil] as [Double?] {
            var washed = Self.behind(wash: 0.4)
            LampStudioWash.write(none, to: &washed)
            #expect(washed.wash == nil, "\(String(describing: none))")
        }
        var beside = Self.behind()
        beside.placement = nil
        LampStudioWash.write(0.4, to: &beside)
        #expect(beside.wash == nil)
    }

    /// The slider shows the wash drawn: one Lamp draws as none, however
    /// large, shows as none (Codex, round 1 on item 5). Only the picture
    /// the slide draws behind it is offered the wash, not a second.
    @Test func theControlShowsTheWashDrawnOnThePictureDrawn() {
        #expect(SlideStudioWash.shown(Self.behind(wash: 1e100)) == 0)
        #expect(SlideStudioWash.shown(Self.behind(wash: 0.4)) == 0.4)
        var second = Self.behind()
        second.id = "second"
        let slide = LampPresentationSlide(layout: .title, blocks: [Self.behind(), second, .init(kind: .title, text: "Grace")])
        #expect(SlideStudioWash.offered(slide.blocks[0], on: slide))
        #expect(!SlideStudioWash.offered(second, on: slide))
    }

    /// A picture moved from behind the slide, or made another kind of
    /// block, keeps no wash; one kept behind keeps its own.
    /// A background block naming the still of the design a slide draws is
    /// that design's (core record 0127): offered no wash or other picture
    /// control. Another slide's picture behind still is.
    @Test func aDesignsStillIsOfferedNoPictureControls() {
        var slide = LampPresentationSlide(layout: .title, blocks: [Self.behind(), .init(kind: .title, text: "Grace")])
        #expect(SlideStudioWash.offered(Self.behind(), on: slide))
        #expect(!SlideStudioPictureChoices.isDesignsStill(Self.behind(), on: slide))
        slide.design = .init(still: "Assets/b.jpg", drawn: .init(with: "w"))
        #expect(SlideStudioPictureChoices.isDesignsStill(Self.behind(), on: slide))
        #expect(!SlideStudioWash.offered(Self.behind(), on: slide))
        // A still that isn't drawn makes no block the design's.
        slide.design = .init(still: "../b.jpg")
        #expect(!SlideStudioPictureChoices.isDesignsStill(Self.behind(), on: slide))
    }

    /// A frameless design's fallback block is offered no role, frame or
    /// removal: removing it took an older phone's picture away while the
    /// Mac, drawing the design, showed nothing change (Codex, round 3 on
    /// item 8). A framed design's still named by a block is no fallback,
    /// and can be removed; another picture behind is no fallback either.
    @Test func aFramelessDesignsFallbackCantBeRemovedOrRecast() {
        var slide = LampPresentationSlide(layout: .title, blocks: [Self.behind(), .init(kind: .title, text: "Grace")])
        #expect(!SlideStudioPictureChoices.isDesignsFallback(Self.behind(), on: slide))
        slide.design = .init(still: "Assets/b.jpg", drawn: .init(with: "w"))
        #expect(SlideStudioPictureChoices.isDesignsFallback(Self.behind(), on: slide))
        slide.design = .init(still: "Assets/b.jpg", drawn: .init(with: "w", frames: [.init(name: "f", x: 0.1, y: 0.1, width: 0.5, height: 0.3)]))
        #expect(SlideStudioPictureChoices.isDesignsStill(Self.behind(), on: slide))
        #expect(!SlideStudioPictureChoices.isDesignsFallback(Self.behind(), on: slide))
        slide.design = .init(still: "Assets/other.jpg", drawn: .init(with: "w"))
        #expect(!SlideStudioPictureChoices.isDesignsFallback(Self.behind(), on: slide))
        // A second block naming the still is drawn nowhere, and stays
        // removable (Codex, round 3 on the Mac's item 8).
        slide.design = .init(still: "Assets/b.jpg", drawn: .init(with: "w"))
        var second = Self.behind()
        second.id = "bg2"
        slide.blocks.append(second)
        #expect(SlideStudioPictureChoices.isDesignsFallback(Self.behind(), on: slide))
        #expect(!SlideStudioPictureChoices.isDesignsFallback(second, on: slide))
    }

    @Test func placingAPictureBesideClearsItsWash() {
        var block = Self.behind(wash: 0.4)
        LampStudioWash.place(.background, on: &block)
        #expect(block.wash == 0.4)
        LampStudioWash.place(nil, on: &block)
        #expect(block.wash == nil && block.placement == nil)
    }

    /// Nothing in the app or its support writes a wash but the one writer:
    /// every assignment to a `wash` in their sources is its own.
    @Test func theWashHasOneWriter() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let assignment = try Regex(#"\.wash\s*=(?!=)"#)
        var writers: [String] = []
        for folder in ["LampBibleMac", "LampBibleMacSupport", "LampMCPServer"] {
            let enumerator = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                where line.contains(assignment) {
                    writers.append("\(url.lastPathComponent):\(number + 1)")
                }
            }
        }
        #expect(writers.count == 1 && writers.first?.hasPrefix("StudioWashSupport.swift:") == true, "\(writers)")
    }

    /// A drag of the slider is one step of undo however long it pauses, and
    /// the Least button's answer another (record 0111).
    @Test func aWashDragIsOneUndoStepAndLeastAnother() {
        let history = LampDeckEditHistory()
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var deck = LampPresentationDeck(title: "D", slides: [
            .init(layout: .title, blocks: [Self.behind(), .init(kind: .title, text: "Grace")]),
        ])
        let block = Binding<LampPresentationBlock>(
            get: { deck.slides[0].blocks[0] },
            set: { edited in
                let before = deck
                deck.slides[0].blocks[0] = edited
                history.record(before, at: now)
            }
        )
        let start = deck
        SlideStudioWash.set(0.1, on: block, as: .gesture("drag"), history: history)
        now += 5
        SlideStudioWash.set(0.3, on: block, as: .gesture("drag"), history: history)
        now += 0.1
        let dragged = deck
        SlideStudioWash.set(0.45, on: block, as: .choice, history: history)
        #expect(deck.slides[0].blocks[0].wash == 0.45)
        #expect(history.undo(from: deck) == dragged)
        #expect(dragged.slides[0].blocks[0].wash == 0.3)
        #expect(history.undo(from: dragged) == start)
    }
}

extension StudioWashTests {
    /// Least sets a wash only where one was found and confirmed: an
    /// unreadable picture, or none found, leaves the wash as it is (Codex,
    /// round 2 on item 5).
    @Test func leastSetsOnlyAWashFound() {
        func solve(_ result: LampWashSolve.Result, least: Double?) -> LampWashSolve {
            LampWashSolve(result: result, now: 0.4, least: least, windows: [], renders: 1, stillCovered: [], note: "")
        }
        #expect(SlideStudioWash.settable(solve(.found, least: 0.3)) == 0.3)
        #expect(SlideStudioWash.settable(solve(.none, least: nil)) == nil)
        #expect(SlideStudioWash.settable(solve(.unreadable, least: nil)) == nil)
        #expect(SlideStudioWash.settable(nil) == nil)
    }
}

extension StudioWashTests {
    /// Least's answer is set by IDs on the deck as it is once solved, and
    /// only where the slide is as it was: not where the slide or its
    /// picture was removed meanwhile, nor where the slider moved the wash
    /// (Codex, round 3 on item 5).
    @Test func leastIsSetOnlyOnTheSlideItWasSolvedFor() {
        let slide = LampPresentationSlide(layout: .title, blocks: [Self.behind(), .init(kind: .title, text: "Grace")])
        let deck = LampPresentationDeck(title: "D", slides: [slide])
        let solved = LampWashSolve(result: .found, now: 0, least: 0.3, windows: [], renders: 2, stillCovered: [], note: "")
        func apply(to now: LampPresentationDeck) -> LampPresentationDeck? {
            SlideStudioWash.applying(solved, toBlock: "bg", onSlide: slide.id, solvedFrom: slide, style: deck, in: now)
        }
        #expect(apply(to: deck)?.slides[0].blocks[0].wash == 0.3)
        var gone = deck
        gone.slides.removeAll()
        #expect(apply(to: gone) == nil)
        var unpictured = deck
        unpictured.slides[0].blocks.removeFirst()
        #expect(apply(to: unpictured) == nil)
        var slid = deck
        LampStudioWash.write(0.6, to: &slid.slides[0].blocks[0])
        #expect(apply(to: slid) == nil)
        var tinted = deck
        tinted.slides[0].blocks[0].tint = .duotone
        #expect(apply(to: tinted) == nil)
        var rethemed = deck
        rethemed.theme = .parchment
        #expect(apply(to: rethemed) == nil)
        // A copy of the deck, its slide and picture IDs the same.
        var copy = deck
        copy.id = UUID().uuidString
        #expect(apply(to: copy) == nil)
        let unread = LampWashSolve(result: .unreadable, now: 0, least: nil, windows: [], renders: 1, stillCovered: [], note: "")
        #expect(SlideStudioWash.applying(unread, toBlock: "bg", onSlide: slide.id, solvedFrom: slide, style: deck, in: deck) == nil)
    }
}

