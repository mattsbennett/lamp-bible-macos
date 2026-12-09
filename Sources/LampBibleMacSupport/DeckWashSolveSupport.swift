import CoreGraphics
import Foundation
import LampCore
import LampPresentationUI
import SwiftUI

/// The washes at which a slide's words need no cover (record 0111, and
/// record 0078 amended): what `survey_backdrop` reports as `wash`, and what
/// Slide Studio's Least button sets.
///
/// Whether a slide passes need not rise with the wash: light words over
/// grey beside dark words over white pass together only between two washes,
/// and that window can be two hundredths wide (Codex, rounds 1 and 2 on
/// item 5). So every hundredth is judged, not searched. The slide is drawn
/// once, which lays its words out (a wash never moves them) and reports
/// what each frame's words are judged with; core's judge
/// (`LampPresentationBackdrop.judge(_:theme:)`), the one the canvas draws
/// by, is then asked at each hundredth over the picture washed, off the
/// main actor; and the least that passes is drawn again to confirm it.
public struct LampWashSolve: Codable, Sendable, Equatable {
    /// A frame still drawing a cover at the wash found, or as stored where
    /// none is.
    public struct Covered: Codable, Sendable, Equatable {
        public var frame: String
        public var cover: Double
        /// Why: a form or floor that always lays a cover, which no wash
        /// lifts, or words that still need one.
        public var note: String
    }

    /// A run of washes, in hundredths, at each of which the slide passes.
    public struct Window: Codable, Sendable, Equatable {
        public var from: Double
        public var to: Double
        /// Narrower than `narrowWindow`: a phone, judging the words for
        /// itself, may land outside it.
        public var narrow: Bool
    }

    public enum Result: String, Codable, Sendable {
        /// `least` passes, as drawn.
        case found
        /// No wash from 0 to 1 does.
        case none
        /// The picture, or a frame's words over it, couldn't be read, so
        /// nothing was judged; a wash already set is left as it is.
        case unreadable
        /// The slide draws a design's still, which takes no wash: the
        /// page draws its own ground (core record 0127). Nothing was drawn.
        case design
    }

    public var result: Result
    /// The picture's wash now, 0 for none.
    public var now: Double
    /// The least wash, in hundredths, at which every `auto` frame without a
    /// floor draws no cover in its own ink (on a slide its layout draws, its
    /// words likewise), confirmed by drawing it. Nil where none is found.
    public var least: Double?
    public var windows: [Window]
    /// How many times the slide was drawn.
    public var renders: Int
    public var stillCovered: [Covered]
    public var note: String

    /// Windows narrower than this are flagged.
    public static let narrowWindow = 0.05
    /// Passes judged but not seen to pass when drawn are tried this many
    /// more times before none is reported.
    public static let furtherTries = 3

    private enum CodingKeys: String, CodingKey {
        case result, now, least, windows, renders, stillCovered, note
    }

    /// `least` written as null where none was found, not left out.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(result, forKey: .result)
        try container.encode(now, forKey: .now)
        try container.encode(least, forKey: .least)
        try container.encode(windows, forKey: .windows)
        try container.encode(renders, forKey: .renders)
        try container.encode(stillCovered, forKey: .stillCovered)
        try container.encode(note, forKey: .note)
    }

    /// One drawing of a slide: how its words were judged, and what the
    /// picture behind it is.
    struct Probe {
        /// How the canvas judged the slide's words; unreadable where it
        /// said nothing, so silence is never a pass.
        var judged: LampPresentationSlideJudgement = .unreadable
        var frames: [LampPresentationFrameTreatment] = []
        /// A slide its layout draws: its words' treatment.
        var layout: LampPresentationBackdrop.Treatment?
        var reading: LampPresentationWashReading?
        var theme: LampPresentationTheme
        /// How each composed frame fitted its words, as the canvas reports.
        var fits: [LampPresentationFrameFit] = []

        var asks: [LampPresentationJudgedAsk] {
            if case .judged(let asks) = judged { return asks }
            return []
        }
        /// The frames a wash should clear, still covered or in an ink not
        /// their own; "-" for a slide its layout draws. Nil where nothing
        /// was judged.
        var failing: [String]? {
            guard case .judged(let asks) = judged else { return nil }
            return asks.filter { $0.washable && !$0.uncovered }.map(\.name)
        }
        /// Judged, and nothing failing.
        var passes: Bool { failing?.isEmpty ?? false }
        /// Whether the words were judged over a picture that was read.
        var readable: Bool {
            guard reading != nil, case .judged(let asks) = judged else { return false }
            return !asks.contains { $0.washable && $0.ask == nil }
        }

        var covered: [Covered] {
            // A slide its layout draws reports its words' cover as a
            // treatment, not a frame (Codex, round 3 on item 5).
            let laidOut = layout.flatMap { treatment in
                treatment.drawnOpacity > 0
                    ? Covered(frame: "-", cover: treatment.drawnOpacity, note: "The slide's words still need a cover here.")
                    : nil
            }
            return [laidOut].compactMap { $0 } + frames.filter { $0.cover > 0 }.map { frame in
                let floor = asks.first { $0.name == frame.name }?.ask?.own?.floor
                let note = switch frame.form {
                case .shade: "A shade always lays a cover, whatever the wash."
                case .plate: "A plate always lays a cover, whatever the wash."
                case .auto: (floor ?? 0) > 0
                    ? "Its backing's opacity floor always lays a cover, whatever the wash."
                    : "Its words still need a cover here."
                }
                return Covered(frame: frame.name, cover: frame.cover, note: note)
            }
        }
    }

    /// Solves `slide`, drawn in `deck`'s style with its files found by
    /// `assetURL`.
    @MainActor
    public static func solve(
        slide: LampPresentationSlide, deck: LampPresentationDeck, assetURL: @escaping (LampPresentationBlock) -> URL?
    ) async -> LampWashSolve {
        let now = slide.plan.background?.drawnWash ?? 0
        // A design's still is drawn as the page drew it, never washed, and
        // read unsoftened with no wash to read again (core records 0127,
        // 0128): there is nothing to solve.
        if slide.design?.drawnStill != nil {
            return LampWashSolve(result: .design, now: 0, least: nil, windows: [], renders: 0, stillCovered: [], note: Self.note)
        }
        var renders = 0
        func unreadable(_ covered: [Covered]) -> LampWashSolve {
            LampWashSolve(
                result: .unreadable, now: now, least: nil, windows: [], renders: renders, stillCovered: covered, note: Self.note
            )
        }
        // A picture replaced while the solve ran is solved once more, from
        // the start; replaced again, it is unreadable (Codex, round 4).
        var covered: [Covered] = []
        for _ in 0..<2 {
            switch await attempt(slide: slide, deck: deck, assetURL: assetURL, now: now, renders: &renders) {
            case .solved(let solved): return solved
            case .unreadable(let seen): return unreadable(seen)
            case .replaced(let seen): covered = seen
            }
        }
        return unreadable(covered)
    }

    /// How one attempt at a solve ended.
    enum Attempt {
        case solved(LampWashSolve)
        case unreadable([Covered])
        /// The picture read was replaced before the answer was confirmed.
        case replaced([Covered])
    }

    /// One solve: drawn once, scanned, confirmed by drawing the slide
    /// again over the picture the scan read.
    @MainActor
    static func attempt(
        slide: LampPresentationSlide, deck: LampPresentationDeck, assetURL: @escaping (LampPresentationBlock) -> URL?,
        now: Double, renders: inout Int
    ) async -> Attempt {
        let first = probe(slide: slide, wash: nil, deck: deck, assetURL: assetURL)
        renders += 1
        guard first.readable, let reading = first.reading else { return .unreadable(first.covered) }
        let asks = first.asks.filter(\.washable).compactMap(\.ask)
        let theme = first.theme
        // Nothing a wash could clear: every wash, unjudged.
        let passing = asks.isEmpty ? Array(0...100) : await Task.detached(priority: .userInitiated) {
            Self.scan(asks, over: reading, theme: theme)
        }.value
        afterScanning?()
        var least: Int?
        var confirmed = first
        for candidate in passing.prefix(1 + furtherTries) {
            let drawn = probe(slide: slide, wash: Double(candidate) / 100, deck: deck, assetURL: assetURL)
            renders += 1
            // Only a judged drawing confirms: one that couldn't judge the
            // words says nothing of the wash (Codex, round 3 on item 5);
            // nor one of another picture than the scan read (round 4).
            guard drawn.readable, let drawnReading = drawn.reading else { return .unreadable(first.covered) }
            guard drawnReading.identity == reading.identity else { return .replaced(first.covered) }
            if drawn.passes {
                least = candidate
                confirmed = drawn
                break
            }
        }
        return .solved(LampWashSolve(
            result: least == nil ? .none : .found,
            now: now,
            least: least.map { Double($0) / 100 },
            windows: windows(passing),
            renders: renders,
            stillCovered: confirmed.covered,
            note: Self.note
        ))
    }

    /// The hundredths from 0 to 100 at which every one of `asks` is
    /// uncovered in its own ink over `reading` washed, judged by core.
    /// Never through the canvas's cache of treatments.
    nonisolated static func scan(
        _ asks: [LampPresentationFrameAsk], over reading: LampPresentationWashReading, theme: LampPresentationTheme
    ) -> [Int] {
        reading.passingWashes(asks, theme: theme)
    }

    /// Run between the scan and its confirmation, for a test to change the
    /// files under the solve.
    @TaskLocal static var afterScanning: (@Sendable () -> Void)?

    /// Runs of consecutive hundredths, as windows.
    static func windows(_ passing: [Int]) -> [Window] {
        var runs: [(Int, Int)] = []
        for value in passing {
            if let last = runs.last, last.1 + 1 == value { runs[runs.count - 1].1 = value } else { runs.append((value, value)) }
        }
        return runs.map { run in
            Window(
                from: Double(run.0) / 100, to: Double(run.1) / 100,
                narrow: Double(run.1 - run.0) / 100 < narrowWindow - 1e-9
            )
        }
    }

    static let note = """
    result is found, none, unreadable or design. A design's still takes no wash, so on a slide that draws one \
    nothing is solved: change the design instead. least is the least wash, from 0 to 1 in hundredths, at which every auto \
    frame without an opacity floor draws no cover in its own ink, judged at every hundredth and confirmed by \
    drawing the slide; set it as the picture's wash, or any wash inside one of windows, and confirm with \
    render_deck. A narrow window is one a phone, judging for itself, may fall outside: prefer a wide one. least \
    is null where none is found; where the picture couldn't be read nothing was judged and the wash is left as \
    it is. stillCovered lists the frames still drawing a cover there: a shade, a plate or a floor always lays \
    one, whatever the wash. renders says how many times the slide was drawn.
    """

    /// Draws `slide` once, its picture behind washed at `wash` where it is
    /// given and as stored where it isn't, and reads what the canvas
    /// reports: with `measuresFits`, how each composed frame fitted its
    /// words too, which lays out hidden copies of them at each size, so only
    /// where it is read (Codex, round 1 on item 6).
    @MainActor
    static func probe(
        slide: LampPresentationSlide, wash: Double?, deck: LampPresentationDeck, measuresFits: Bool = false,
        assetURL: @escaping (LampPresentationBlock) -> URL?
    ) -> Probe {
        var probed = slide
        // The picture the slide draws behind it, as its plan finds it: never
        // another block of the same ID in a draft (Codex, round 4).
        if let wash, let background = slide.plan.background,
           let index = probed.blocks.firstIndex(where: { $0.isBackground && $0 == background }) {
            LampStudioWash.write(wash, to: &probed.blocks[index])
        }
        var judged = LampPresentationSlideJudgement.unreadable
        var frames: [LampPresentationFrameTreatment] = []
        var layout: LampPresentationBackdrop.Treatment?
        var fits: [LampPresentationFrameFit] = []
        let canvas = LampPresentationSlideCanvas(
            slide: probed, style: .init(deck: deck), assetURL: assetURL,
            reportsBackdrop: { layout = $0 }, reportsFrames: measuresFits ? { fits = $0 } : nil,
            reportsFrameTreatments: { frames = $0 }
        )
        .reportingAsks { judged = $0 }
        let width: CGFloat = deck.aspectRatio == .widescreen ? 1_600 : 1_200
        let renderer = ImageRenderer(content: canvas.frame(width: width, height: 900))
        renderer.scale = 1
        // Drawn from its files as the disk has them now, as its reading
        // is: on the main thread core takes each file as a slide last read
        // it, until it reads it again a second after the next look, so the
        // words were judged over a replaced picture as it was, and over
        // another picture than the one read.
        _ = LampPresentationSlideCanvas.drawingFilesAsTheyAreNow { renderer.cgImage }
        return Probe(
            judged: judged, frames: frames, layout: probed.composedPlan == nil ? layout : nil,
            reading: canvas.washReading(), theme: canvas.judgingTheme, fits: fits
        )
    }
}
