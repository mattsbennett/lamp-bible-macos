import AppKit
import Foundation
import LampCore
import LampPresentationUI
import SwiftUI

/// Draws a deck's slides to PNG files and reports what the drawing revealed.
///
/// A deck format check cannot see a slide. Every layout problem found in Lamp's
/// own decks — a cover image that never drew, a verse that was dropped, a list
/// crushed to half the size of the prose beside it — was invisible to the
/// validator and obvious in a picture. This gives whoever wrote the deck the
/// same look before anyone stands up to present it.
@MainActor
enum LampDeckPreview {
    /// What the heavy-cover note points to: the tool that says, before a
    /// frame is placed, where on the picture words need no cover at all
    /// (record 0078), which the agents building the golden deck never called,
    /// and the least wash that lets them go uncovered (record 0111).
    static let surveyPointer = "survey_backdrop shows where on this picture words in each of the theme's two "
        + "inks need no cover at all: put them there, or give the picture the least wash it solves for "
        + "(its wash.least)."

    /// A frame's prose below this, in design units, is set as small as a
    /// layout's text is when `render_deck` calls it shrunk: under about 20 of
    /// the slide's 900 rows a line.
    static let smallestComfortableFrameSize = 22.0

    /// The smallest size a frame's words to be read are drawn at, its prose
    /// set at `size`: a title larger, by the frame's resolved type scale in
    /// `theme` (the slide's drawn theme), as the canvas sets it (Codex, on
    /// core record 0142's Mac half). A citation and a caption are small by
    /// design, and not counted; nil where only they are.
    static func readingSize(
        of placed: LampPresentationComposedPlan.Placed, at size: Double, theme: LampPresentationTheme
    ) -> Double? {
        let scale = LampPresentationResolvedType(theme.type, placed.frame.type).scale
        return placed.blocks.compactMap { block -> Double? in
            switch block.kind {
            case .title: size * scale
            case .subtitle, .body, .scripture, .quotation: size
            case .citation, .caption, .image, .chart: nil
            }
        }.min()
    }

    /// The frames sized together (core record 0142) that share a fit, by
    /// the frame whose words set their step, in the order they are said:
    /// two or more that fitted. One left fitting where the rest ran past
    /// their frames shares nothing, and is said as any frame is.
    static func sizedTogether(_ fits: [LampPresentationFrameFit]) -> [(decider: String, fits: [LampPresentationFrameFit])] {
        var order: [String] = []
        var members: [String: [LampPresentationFrameFit]] = [:]
        for fit in fits where !fit.overflows {
            guard let decider = fit.sizedBy else { continue }
            if members[decider] == nil { order.append(decider) }
            members[decider, default: []].append(fit)
        }
        return order.compactMap { decider in
            members[decider].flatMap { $0.count > 1 ? (decider, $0) : nil }
        }
    }

    /// One note for each group of frames sized together (core record 0142)
    /// that was stepped down to words small to read: the smallest any of
    /// its frames reads at, and the frame whose words set the step, where
    /// the remedy lies. A frame of the group still at its own size is said
    /// as any frame is.
    static func sizedTogetherNotes(
        _ fits: [LampPresentationFrameFit], composed: LampPresentationComposedPlan?, theme: LampPresentationTheme
    ) -> [String] {
        guard let composed else { return [] }
        return sizedTogether(fits).compactMap { decider, members in
            let reads = members.compactMap { fit -> Double? in
                guard let placed = composed.frames.first(where: { $0.id == fit.name }), fit.size < placed.frame.drawnSize,
                      let read = readingSize(of: placed, at: fit.size, theme: theme), read < smallestComfortableFrameSize
                else { return nil }
                return read
            }
            guard let read = reads.min() else { return nil }
            return "The words in frame '\(decider)' set the \(members.count) frames sized together down a step, the "
                + "smallest of their words to about \(Int(read.rounded())) of the slide's 900 units; give frame "
                + "'\(decider)' fewer words, or the frames more room."
        }
    }

    struct SlideReport: Codable {
        var index: Int
        var id: String
        var layout: String
        var title: String
        var file: String
        /// Median height, in pixels at the rendered size, of a line of text.
        /// Small values mean the canvas shrank the text to make it fit.
        var textHeight: Int
        /// Whether ink reaches the slide's edge, which means content is being
        /// cut off rather than merely tightened.
        var clipped: Bool
        /// How the words were set over the picture behind the slide, when it
        /// has one that could be read.
        var background: BackgroundReport?
        /// How each of a composed slide's frames set its words to be read,
        /// frame by frame (record 0071). Absent on a slide its layout draws.
        var frames: [FrameReport]?
        var notes: [String]
    }

    struct FrameReport: Codable {
        var name: String
        var text: String
        var accent: String
        /// What the picture is covered with, or the plate's colour; absent
        /// where nothing is laid behind the words.
        var scrim: String?
        /// How strongly the cover is drawn, from 0, none, to 1, solid.
        var cover: Double
        /// `auto`, `shade` or `plate`.
        var backing: String
        /// What the words reach over what lies behind them, at `cover`.
        var contrast: Double
        /// The ink the frame named, as written; absent where it named none.
        var askedInk: String?
        /// The slide theme's `foregroundColor`, taken in the frame's place
        /// where it names no ink (record 0065).
        var inheritedInk: String?
        /// Whether Lamp overruled the ink or backing colour the frame named.
        var overruled: Bool
        /// Which of them: the ink, the backing colour, or both.
        var inkOverruled: Bool
        var colorOverruled: Bool
    }

    /// What `render_deck` says of a frame whose named ink, or backing
    /// colour, Lamp didn't use because its words wouldn't read in it, or
    /// kept short: worded from the frame's `verdicts`, as Slide Studio's
    /// lines are (record 0071).
    static func overruledNotes(_ frames: [LampPresentationFrameTreatment]) -> [String] {
        frames.flatMap { frame in notes(frame.name, frame.verdicts) }
    }

    /// The notes on frame `name`'s ink and backing, from its verdicts: what
    /// was replaced, then an ink kept short; none where all stand and read.
    static func notes(_ name: String, _ verdicts: [LampPresentationFrameVerdict]) -> [String] {
        var ink: LampPresentationFrameVerdict?
        var backing: (asked: String, laid: LampPresentationFrameVerdict.Laid)?
        var short: LampPresentationFrameVerdict?
        var unknownInk: (asked: String, drawn: String, inherited: String?)?
        for verdict in verdicts {
            switch verdict {
            case let .inkUnknown(asked, drawn, inherited): unknownInk = (asked, drawn, inherited)
            case .inkReplaced, .inheritedInkReplaced: ink = verdict
            case let .backingReplaced(asked, laid): backing = (asked, laid)
            case .short, .inheritedShort, .replacedShort: short = verdict
            case .ruleShort: break
            }
        }
        // An ink the frame took from the slide's theme is named as that, not
        // as an ink the frame asked for: where it names none, and where it
        // names one Lamp can't read, which the settle passed over for the
        // slide's (record 0071).
        func unknown(_ asked: String?) -> String {
            asked.map { "asked for ink '\($0)', which isn't a colour Lamp knows, so it " } ?? ""
        }
        /// What Lamp drew the words in, on what it laid.
        func used(_ drawn: String, on laid: LampPresentationFrameVerdict.Laid) -> String {
            switch laid {
            case let .colour(colour): "\(drawn) on \(colour)"
            case .nothing: "\(drawn) with no backing"
            }
        }
        var notes: [String] = []
        // A name Lamp couldn't read, with a colour that reads in its place:
        // said so, never called unreadable.
        if let unknownInk {
            notes.append(unknownInk.inherited == nil
                ? "Frame '\(name)' asked for ink '\(unknownInk.asked)', which isn't a colour Lamp knows, so Lamp "
                    + "used \(unknownInk.drawn)."
                : "Frame '\(name)' \(unknown(unknownInk.asked))takes the slide theme's foregroundColor "
                    + "\(unknownInk.drawn).")
        }
        switch (ink, backing) {
        case let (.inheritedInkReplaced(inherited, drawn, asked)?, backing?):
            notes.append("Frame '\(name)' \(unknown(asked))takes the slide theme's foregroundColor \(inherited) and "
                + "asked for a backing in \(backing.asked), which don't read here, so Lamp used "
                + "\(used(drawn, on: backing.laid)).")
        case let (.inkReplaced(asked, drawn)?, backing?):
            notes.append("Frame '\(name)' asked for ink \(asked) on a backing in "
                + "\(backing.asked), which don't read here, so Lamp used \(used(drawn, on: backing.laid)).")
        case let (.inheritedInkReplaced(inherited, drawn, asked)?, nil):
            notes.append("Frame '\(name)' \(unknown(asked))takes the slide theme's foregroundColor \(inherited), "
                + "which doesn't read here, so Lamp used \(drawn).")
        case let (.inkReplaced(asked, drawn)?, nil):
            notes.append("Frame '\(name)' asked for ink \(asked), which doesn't read here, "
                + "so Lamp used \(drawn).")
        case let (nil, backing?):
            switch backing.laid {
            case let .colour(colour):
                notes.append("Frame '\(name)' asked for a backing in \(backing.asked), which its words "
                    + "don't read on here, so Lamp used \(colour).")
            case .nothing:
                notes.append("Frame '\(name)' asked for a backing in \(backing.asked), which its words "
                    + "don't read on here, so Lamp drew no backing.")
            }
        default:
            break
        }
        func reach(_ contrast: Double) -> String { LampContrastText.shortfall(contrast) }
        switch short {
        case let .short(asked, drawn, contrast, kept)?:
            // Kept only where the ink named is the colour drawn; a name Lamp
            // couldn't read left the colour to Lamp.
            notes.append(kept
                ? "Frame '\(name)' asked for ink \(asked), which reaches only "
                    + "\(reach(contrast)):1 here; nothing in the theme reads better, so Lamp "
                    + "kept it. Choose a ground or backing it reads on."
                : "Frame '\(name)' asked for ink '\(asked)', which isn't a colour Lamp knows; Lamp's "
                    + "own \(drawn) reaches only \(reach(contrast)):1 here, and nothing in the theme reads better. "
                    + "Choose a ground or backing its words read on.")
        case let .inheritedShort(inherited, contrast, asked)?:
            notes.append("Frame '\(name)' \(unknown(asked))takes the slide theme's foregroundColor \(inherited), "
                + "which reaches only \(reach(contrast)):1 here; nothing in the theme reads better, so Lamp "
                + "kept it. Choose a ground or backing it reads on.")
        case let .replacedShort(drawn, contrast)?:
            notes.append("Frame '\(name)''s words reach only \(reach(contrast)):1 in \(drawn) too, at the cover its "
                + "backing draws; nothing in the theme reads better. Choose a ground or backing its words read on.")
        default:
            break
        }
        return notes
    }

    /// A cover Lamp laid of itself, for a frame whose words needed one, over
    /// another drawn frame, where it can lie under that frame's words (core
    /// record 0106). The validator says so of a frame whose backing always
    /// lays a cover, a shade, a plate or an opacity, so it is said here only
    /// of the rest, and only where the drawing laid one under a frame the
    /// drawing reports drawing words in: an empty frame has none for it to
    /// lie under (Codex, round 1 on item 3).
    static func overlappingCoverNotes(
        _ frames: [LampPresentationFrameTreatment], composed: LampPresentationComposedPlan?
    ) -> [String] {
        guard let composed else { return [] }
        let drawn = Set(frames.map(\.name))
        return frames.compactMap { treatment in
            let percent = Int((treatment.cover * 100).rounded())
            guard percent > 0,
                  let placed = composed.frames.first(where: { $0.id == treatment.name }),
                  !placed.frame.asksForCover,
                  let other = composed.frames.first(where: {
                      $0.id != placed.id && drawn.contains($0.id) && placed.frame.overlaps($0.frame)
                  })
            else { return nil }
            return "Frame '\(placed.id)' needed a cover of \(percent)% for its words to read, and overlaps frame "
                + "'\(other.id)', so the cover can lie under that frame's words. Move the frames apart, or put "
                + "frame '\(placed.id)' where its words need no cover."
        }
    }

    /// What `render_deck` says of a frame whose rule reaches 3:1 in no
    /// colour Lamp has where it stands (core's record 0071), from its
    /// `verdicts`.
    static func shortRuleNotes(_ frames: [LampPresentationFrameTreatment]) -> [String] {
        frames.flatMap { frame in
            frame.verdicts.compactMap { verdict -> String? in
                guard case let .ruleShort(contrast) = verdict else { return nil }
                return "Frame '\(frame.name)''s rule reaches only \(LampContrastText.shortfall(contrast)):1 where it "
                    + "stands, in every colour Lamp has; move the frame, give it a backing, or take the rule away."
            }
        }
    }

    struct BackgroundReport: Codable {
        var text: String
        var accent: String
        /// Each theme highlight as drawn over the picture: its own colour, or
        /// the text colour where it would not read. Absent with none.
        var highlights: [String: String]?
        var scrim: String
        /// From 0, the picture left alone, to 1, the picture hidden.
        var scrimOpacity: Double
        /// What the words reach over 95% of the picture behind them.
        var contrast: Double
    }

    struct Report: Codable {
        var deckTitle: String
        var slideCount: Int
        var renderedCount: Int
        var width: Int
        var height: Int
        var outputDirectory: String
        /// Where every slide was tiled into one picture, when `--overview`
        /// asked for one.
        var overviewFile: String?
        /// The numbers of the slides whose own entry carries a problem, out of
        /// the slides this run drew.
        ///
        /// The top level used to say nothing at all, so a problem forty
        /// entries down in `slides` was easy to read past. With `--slides` this
        /// covers only the slides named there — `renderedCount` against
        /// `slideCount` says when that is the case.
        var slidesWithProblems: [Int]
        var slides: [SlideReport]
        var issues: [String]
    }

    /// Renders `deck`, writing one PNG per slide into `outputDirectory`.
    ///
    /// Images resolve against the deck's own folder first — an agent's `Assets`
    /// directory beside the deck, before Lamp has imported anything — and then
    /// against `libraryRoot` when one is given. A quotation that names its
    /// reference is checked against `scripture`, the agent's library, so only
    /// a translation its policy permits is read (record 0110).
    static func render(
        deckURL: URL,
        outputDirectory: URL,
        overviewURL: URL?,
        libraryRoot: URL?,
        scripture: LampAgentLibrary? = nil,
        manuscriptURL: URL?,
        slideNumbers: [Int]?,
        width: Double
    ) async throws -> Report {
        let data = try Data(contentsOf: deckURL)
        // Decode without the store's error-only gate so a deck can be looked at
        // while it is still being fixed.
        let deck = try LampPresentationDeckStore.decodeUnvalidated(data)
        let height = width / deck.aspectRatio.ratio
        try FileManager.default.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true
        )

        let deckDirectory = deckURL.deletingLastPathComponent()
        let libraryStore = libraryRoot.map { LampPresentationDeckStore(rootURL: $0) }
        let resolve: (LampPresentationBlock) -> URL? = { block in
            guard let assetPath = block.assetPath,
                  LampPresentationDeckValidator.isSafeAssetPath(assetPath)
            else { return nil }
            let beside = deckDirectory.appendingPathComponent(assetPath)
            if FileManager.default.fileExists(atPath: beside.path) { return beside }
            guard let inLibrary = libraryStore?.assetURL(forAssetPath: assetPath),
                  FileManager.default.fileExists(atPath: inLibrary.path)
            else { return nil }
            return inLibrary
        }

        // Read-only here: `--build-deck` writes notes, this only reports on
        // them, so looking at a deck never changes it.
        let manuscript = manuscriptURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        var notesProblems: [String: [String]] = [:]
        var deckProblems: [String] = []
        if deck.followsManuscript, let manuscript {
            let resolution = LampPresentationManuscriptNotes.resolve(
                deck: deck,
                manuscript: manuscript
            )
            for problem in resolution.problems {
                if let slideID = problem.slideID {
                    notesProblems[slideID, default: []].append(problem.message)
                } else {
                    deckProblems.append(problem.message)
                }
            }
            for stale in LampPresentationManuscriptNotes.staleQuotations(
                in: deck,
                manuscript: manuscript
            ) {
                notesProblems[stale.slideID, default: []].append(stale.message)
            }
        } else if deck.followsManuscript {
            deckProblems.append(
                "This deck's notes follow the manuscript; pass --manuscript to check them."
            )
        }

        let wanted = slideNumbers.map(Set.init)
        var reports: [SlideReport] = []
        /// Kept only when an overview was asked for: a long deck's slides are
        /// several megabytes of bitmap together.
        var rendered: [(number: Int, image: CGImage)] = []
        for (offset, slide) in deck.slides.enumerated() {
            let number = offset + 1
            if let wanted, !wanted.contains(number) { continue }
            var treatment: LampPresentationBackdrop.Treatment?
            var frameFits: [LampPresentationFrameFit] = []
            var frameTreatments: [LampPresentationFrameTreatment] = []
            let canvas = LampPresentationSlideCanvas(
                slide: slide,
                style: .init(deck: deck),
                assetURL: resolve,
                reportsBackdrop: { treatment = $0 },
                reportsFrames: { frameFits = $0 },
                reportsFrameTreatments: { frameTreatments = $0 }
            )
            .frame(width: width, height: height)
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = 1
            // Drawn from its files as the disk has them now: on the main
            // thread core takes each file as a slide last read it, until it
            // reads it again a second after the next look, and nothing draws
            // this picture again. In a lamp-mcp process, where nothing looks
            // between two calls, the next drew a replaced picture as it was.
            guard let image = LampPresentationSlideCanvas.drawingFilesAsTheyAreNow({ renderer.cgImage }) else { continue }

            let filename = String(format: "slide-%02d.png", number)
            let destination = outputDirectory.appendingPathComponent(filename)
            let representation = NSBitmapImageRep(cgImage: image)
            if let png = representation.representation(using: .png, properties: [:]) {
                try png.write(to: destination, options: [.atomic])
            }
            if overviewURL != nil { rendered.append((number, image)) }

            // A picture behind the slide inks every pixel, so the words are
            // measured on the same slide drawn without it.
            var measured = image
            if treatment != nil {
                let plain = ImageRenderer(
                    content: LampPresentationSlideCanvas(
                        slide: slide,
                        style: .init(deck: deck),
                        assetURL: { $0.isBackground ? nil : resolve($0) }
                    )
                    .frame(width: width, height: height)
                )
                plain.scale = 1
                measured = LampPresentationSlideCanvas.drawingFilesAsTheyAreNow { plain.cgImage } ?? image
            }
            // Measured against the ground the slide is drawn on: its own,
            // where it sets one, or every pixel of it would count as ink.
            let measurement = Measurement(
                image: measured,
                ground: slide.backgroundColor.flatMap { LampPresentationColor(hex: $0) != nil ? $0 : nil }
                    ?? deck.theme.backgroundColor
            )
            var notes: [String] = []
            if let background = slide.plan.background, resolve(background) != nil, treatment == nil {
                notes.append("The picture behind this slide could not be read, so it was drawn "
                    + "on the theme's background.")
            }
            if let treatment {
                if treatment.contrast < LampPresentationBackdrop.targetContrast {
                    notes.append(
                        "The words reach only \(LampContrastText.shortfall(treatment.contrast)):1 over "
                            + "the picture behind them, even with it covered; check the theme's colours."
                    )
                } else if treatment.scrimOpacity >= 0.7 {
                    notes.append(
                        "The words need the picture behind them covered at "
                            + "\(Int((treatment.scrimOpacity * 100).rounded()))% to be read, which "
                            + "hides most of it. A quieter picture, or one with open space where "
                            + "the words fall, would show more of it. "
                            + Self.surveyPointer
                    )
                }
            }
            // A colour a frame named that Lamp couldn't use (record 0071).
            notes.append(contentsOf: Self.overruledNotes(frameTreatments))
            notes.append(contentsOf: Self.shortRuleNotes(frameTreatments))
            notes.append(contentsOf: Self.overlappingCoverNotes(frameTreatments, composed: slide.composedPlan))
            // A composed slide's frames may stand at the slide's edge, so ink
            // there proves nothing; whether its words were cut is its
            // frames' to say (record 0058).
            let composed = slide.composedPlan
            let overflowing = frameFits.filter(\.overflows).map(\.name)
            let clipped = composed == nil ? measurement.clipped : !overflowing.isEmpty
            if composed == nil, measurement.clipped {
                notes.append("Content reaches the edge of the slide and is being cut off.")
            }
            // Below roughly 20px at 900 high, text is under ~28pt on a
            // 1,600-point slide: legible on a laptop, not from a back row.
            let floor = 20.0 * (height / 900)
            // A composed slide's frames each fit their own words, so each is
            // judged by the size it set them at; a slide-wide median would let
            // one roomy frame hide a cramped one.
            let drawnTheme = slide.drawnTheme(over: deck.theme)
            notes.append(contentsOf: Self.sizedTogetherNotes(frameFits, composed: composed, theme: drawnTheme))
            let grouped = Set(Self.sizedTogether(frameFits).flatMap { $0.fits.map(\.name) })
            for fit in frameFits where !fit.overflows {
                guard let placed = composed?.frames.first(where: { $0.id == fit.name }),
                      let read = Self.readingSize(of: placed, at: fit.size, theme: drawnTheme),
                      read < Self.smallestComfortableFrameSize
                else { continue }
                // Stepped down with its group, it is said once for the
                // group (record 0142).
                if grouped.contains(fit.name), fit.size < placed.frame.drawnSize { continue }
                notes.append(
                    fit.size < placed.frame.drawnSize
                        ? "The words in frame '\(fit.name)' were set at about \(Int(read.rounded())) of the "
                            + "slide's 900 units to fit it; make the frame larger or its words fewer."
                        : "The words in frame '\(fit.name)' are set at about \(Int(read.rounded())) of the "
                            + "slide's 900 units, small to read across a room; give the frame a larger size."
                )
            }
            if composed == nil, measurement.textHeight > 0 && Double(measurement.textHeight) < floor {
                notes.append(
                    "Text was shrunk to about \(measurement.textHeight)px a line to fit; "
                        + "move some of this to another slide."
                )
            }
            // What the drawing left out: a composed slide's own, else its
            // layout's (record 0058); a picture or chart with core's reason
            // why no frame holds it (record 0080).
            if let composed {
                for ignored in composed.ignored {
                    notes.append(composed.undrawnMessage(for: ignored))
                }
                for name in overflowing {
                    notes.append("The words in frame '\(name)' don't fit it even at the smallest size, "
                        + "and run past it. Make the frame larger or its words fewer.")
                }
                // A held chart with less than a layout's room for one (record
                // 0094): its caption's doing, said so, or the frame's own,
                // whatever its caption (Codex, round 6).
                for fit in frameFits {
                    switch fit.chartRoom {
                    case .enough: break
                    case .captionTakesIt:
                        notes.append("The caption in frame '\(fit.name)' leaves the chart it holds less room than a "
                            + "layout gives one, so its labels can crowd or be cut. Shorten the caption, or make the "
                            + "frame larger.")
                    case .frameTooSmall:
                        notes.append("Frame '\(fit.name)' is narrower or lower, inside its padding, than the room a "
                            + "layout gives a chart, so the chart it holds can crowd or be cut. Make the frame larger.")
                    }
                }
            } else {
                for ignored in slide.plan.ignored {
                    notes.append("A \(slide.layout.rawValue) slide does not draw this slide's "
                        + "\(ignored.kind.rawValue) content.")
                }
            }
            // A file the slide names that is not there: drawn as a
            // placeholder, or shown still, so a problem of this slide's, not
            // only a line in the deck's warnings.
            let present = { (path: String) in resolve(.init(kind: .image, assetPath: path)) != nil }
            // A composed slide draws the picture behind it and the one a
            // frame holds (record 0080); one it leaves out is said to be left
            // out, not drawn as a placeholder.
            // A design's still that isn't here: the slide draws its ground,
            // not a placeholder, whether or not a block names the still or
            // the slide is composed (Codex, round 6 on item 8).
            let still = slide.design?.drawnStill
            if let still, !present(still) {
                notes.append("No file at '\(still)', the design's still, so the slide draws its ground behind "
                    + "the words.")
            }
            let pictures = composed.map { [$0.background, $0.heldPicture].compactMap { $0 } } ?? slide.blocks
            for block in pictures where block.kind == .image && (still == nil || block.assetPath != still) {
                if let assetPath = block.assetPath, LampPresentationDeckValidator.isSafeAssetPath(assetPath),
                   !present(assetPath) {
                    // A held picture's placeholder takes only the room its
                    // caption leaves, which may be none (Codex).
                    notes.append(block.id == composed?.heldPicture?.id
                        ? "No file at '\(assetPath)', so the picture a frame holds can't be shown; Lamp draws a "
                            + "placeholder where the frame leaves it room."
                        : "No file at '\(assetPath)', so a placeholder was drawn in its place.")
                }
                for movie in [block.video, block.clip?.assetPath].compactMap({ $0 })
                where LampPresentationDeckValidator.isSafeAssetPath(movie) && !present(movie) {
                    notes.append("No file at '\(movie)', so the picture is shown still.")
                }
            }
            notes.append(contentsOf: await scriptureNotes(for: slide, library: scripture))
            notes.append(contentsOf: notesProblems[slide.id] ?? [])
            reports.append(SlideReport(
                index: number,
                id: slide.id,
                layout: slide.layout.rawValue,
                title: slide.displayTitle,
                file: destination.path,
                textHeight: measurement.textHeight,
                clipped: clipped,
                background: treatment.map {
                    BackgroundReport(
                        text: $0.text,
                        accent: $0.accent,
                        highlights: $0.highlights.isEmpty ? nil : $0.highlights,
                        scrim: $0.scrim,
                        scrimOpacity: $0.scrimOpacity,
                        contrast: LampContrastText.tenths($0.contrast)
                    )
                },
                frames: slide.composedPlan == nil || frameTreatments.isEmpty ? nil : frameTreatments.map {
                    FrameReport(
                        name: $0.name,
                        text: $0.text,
                        accent: $0.accent,
                        scrim: $0.scrim,
                        cover: ($0.cover * 100).rounded() / 100,
                        backing: $0.form.rawValue,
                        contrast: $0.contrast.isFinite ? LampContrastText.tenths($0.contrast) : 21,
                        askedInk: $0.askedInk,
                        inheritedInk: $0.inheritedInk,
                        overruled: $0.wasOverruled,
                        inkOverruled: $0.inkOverruled,
                        colorOverruled: $0.colorOverruled
                    )
                },
                notes: notes
            ))
        }

        let overview = try overviewURL.flatMap { url -> String? in
            try writeOverview(of: rendered, to: url)
        }

        return Report(
            deckTitle: deck.title,
            slideCount: deck.slides.count,
            renderedCount: reports.count,
            width: Int(width),
            height: Int(height),
            outputDirectory: outputDirectory.path,
            overviewFile: overview,
            slidesWithProblems: reports.filter { !$0.notes.isEmpty }.map(\.index),
            slides: reports,
            issues: LampPresentationDeckValidator.validate(deck) { assetPath in
                resolve(.init(kind: .image, assetPath: assetPath)) != nil
            }.map { "\($0.severity == .error ? "error" : "warning") \($0.path): \($0.message)" }
                + deckProblems.map { "warning speakerNotes: \($0)" }
        )
    }

    /// Tiles every slide rendered into one picture, numbered.
    ///
    /// Reviewing a run of slides together means looking at them together, and
    /// an agent was tiling the PNGs with a script of its own several times a
    /// session to do it.
    ///
    /// Returns where it was written, or nil when there was nothing to tile.
    private static func writeOverview(
        of slides: [(number: Int, image: CGImage)],
        to url: URL
    ) throws -> String? {
        guard let first = slides.first?.image else { return nil }

        // Near-square, so a 78-slide deck is a grid rather than a strip.
        let columns = max(Int(Double(slides.count).squareRoot().rounded(.up)), 1)
        let rows = Int((Double(slides.count) / Double(columns)).rounded(.up))
        // Each slide drawn small enough that the whole deck fits a screen, and
        // large enough to tell one slide from another.
        let cell = CGSize(width: 480, height: 480 * Double(first.height) / Double(first.width))
        let label = 26.0
        let gap = 10.0
        let size = CGSize(
            width: Double(columns) * cell.width + Double(columns + 1) * gap,
            height: Double(rows) * (cell.height + label) + Double(rows + 1) * gap
        )

        guard let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // A grey ground, so a slide's own dark background has an edge.
        context.setFillColor(CGColor(gray: 0.12, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))

        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        for (index, slide) in slides.enumerated() {
            let column = index % columns
            let row = index / columns
            let x = gap + Double(column) * (cell.width + gap)
            // Core Graphics counts up from the foot of the image; the deck
            // reads downwards, so the first row is the topmost.
            let y = size.height - Double(row + 1) * (cell.height + label + gap)
            context.draw(
                slide.image,
                in: CGRect(x: x, y: y, width: cell.width, height: cell.height)
            )
            let number = NSAttributedString(
                string: "\(slide.number)",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold),
                    .foregroundColor: NSColor.white,
                ]
            )
            // Above its slide, not below: a number under a picture reads as
            // belonging to whatever is drawn beneath it.
            number.draw(at: CGPoint(x: x + 2, y: y + cell.height + 5))
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let image = context.makeImage() else { return nil }
        let representation = NSBitmapImageRep(cgImage: image)
        // JPEG by choice: a tiled sheet of photographs and prose is for looking
        // at, and lossless would be many times the size for no more use.
        let type: NSBitmapImageRep.FileType = url.pathExtension.lowercased() == "png"
            ? .png
            : .jpeg
        guard let data = representation.representation(
            using: type,
            properties: type == .jpeg ? [.compressionFactor: 0.8] : [:]
        ) else { return nil }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: [.atomic])
        return url.path
    }

    /// Checks a slide's quoted scripture against the translation it names.
    ///
    /// A deck can quote a passage that is subtly not what the installed
    /// translation says — a paraphrase, a remembered wording, a verse off by
    /// one — and nothing else would ever notice. Only blocks that carry a
    /// `scriptureReference` can be checked; the rest are left alone.
    ///
    /// Read as `read_passage` reads it, through the agent's library: a
    /// translation Lamp ships is found as the app finds it, and one the
    /// policy withholds is not read, in words that do not say whether it is
    /// installed.
    private static func scriptureNotes(
        for slide: LampPresentationSlide,
        library: LampAgentLibrary?
    ) async -> [String] {
        guard let library else { return [] }
        var notes: [String] = []
        for block in slide.blocks {
            guard block.kind == .scripture, let reference = block.scriptureReference else {
                continue
            }
            // The deck is read unvalidated, so its numbers can be anything.
            // A verse identifier holds a book of the canon and three digits
            // each of chapter and verse; anything else would overflow, or
            // spill into the next field and check another passage.
            guard LampReferenceParser.chapterCount(ofBook: reference.bookNumber) != nil,
                  (1...999).contains(reference.chapterNumber),
                  (1...999).contains(reference.startVerse),
                  (reference.startVerse...999).contains(reference.endVerse)
            else {
                notes.append(
                    "Book \(reference.bookNumber), chapter \(reference.chapterNumber), verses "
                        + "\(reference.startVerse)-\(reference.endVerse) is not a passage Lamp can read, "
                        + "so this quotation was not checked."
                )
                continue
            }
            let chapter = reference.bookNumber * 1_000_000 + reference.chapterNumber * 1_000
            let passage: [LampAgentTranslationPassage]
            do {
                passage = try await library.readPassage(
                    reference: LampBibleReferenceFormatter.describeRange(
                        from: chapter + reference.startVerse,
                        to: chapter + reference.endVerse
                    ),
                    translationIDs: [reference.translationID],
                    includeHeadings: false
                )
            } catch LampAgentError.moduleNotAllowed, LampAgentError.disabled {
                notes.append(
                    "\(reference.translationID) is not available to agents, so this quotation was not checked."
                )
                continue
            } catch LampAgentError.itemNotFound {
                notes.append(
                    "\(reference.translationID) has no verses "
                        + "\(reference.startVerse)-\(reference.endVerse) in that chapter."
                )
                continue
            } catch {
                notes.append(
                    "Could not read \(reference.translationID) "
                        + "\(reference.bookNumber):\(reference.chapterNumber) to check this "
                        + "quotation. Is that translation installed?"
                )
                continue
            }
            // Past the verses an agent may read at once the passage comes
            // back cut short, and comparing that would call a faithful
            // quotation a misquotation.
            guard !passage.contains(where: \.wasTruncated) else {
                notes.append(
                    "This quotation is longer than an agent may read of \(reference.translationID) "
                        + "at once, so it was not checked whole."
                )
                continue
            }
            let installed = comparable(passage.flatMap(\.verses).map(\.text).joined(separator: " "))
            let quoted = comparable(block.text)
            if installed != quoted {
                notes.append(
                    "This quotation does not match \(reference.translationID) as installed. "
                        + "Label it a paraphrase, or copy the translation's wording."
                )
            }
        }
        return notes
    }

    /// Wording only: punctuation, case, and spacing differ harmlessly between
    /// a deck and a database, and flagging those would make the check useless.
    private static func comparable(_ value: String) -> String {
        value.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// What a rendered slide shows about its own fit: how tall a line of text
    /// came out, and whether anything is touching the edge.
    private struct Measurement {
        let textHeight: Int
        let clipped: Bool

        init(image: CGImage, ground: String) {
            let background = Measurement.channels(of: ground) ?? (0, 0, 0)
            let bytesPerPixel = 4
            let bytesPerRow = image.width * bytesPerPixel
            var pixels = [UInt8](repeating: 0, count: image.height * bytesPerRow)
            guard let context = CGContext(
                data: &pixels,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                self.textHeight = 0
                self.clipped = false
                return
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

            func inked(_ x: Int, _ y: Int) -> Bool {
                let offset = y * bytesPerRow + x * bytesPerPixel
                return abs(Int(pixels[offset]) - background.0)
                    + abs(Int(pixels[offset + 1]) - background.1)
                    + abs(Int(pixels[offset + 2]) - background.2) > 30
            }

            /// Heights of contiguous inked row-runs within one vertical strip.
            func bands(fromLeft: Double, toLeft: Double) -> [Int] {
                let first = Int(Double(image.width) * fromLeft)
                let last = min(Int(Double(image.width) * toLeft), image.width)
                var heights: [Int] = []
                var run = 0
                for y in 0..<image.height {
                    var rowInked = false
                    for x in stride(from: first, to: last, by: 2) where inked(x, y) {
                        rowInked = true
                        break
                    }
                    if rowInked {
                        run += 1
                    } else if run > 0 {
                        heights.append(run)
                        run = 0
                    }
                }
                if run > 0 { heights.append(run) }
                return heights
            }

            // Runs under 10px are rules and specks; runs taller than a sixth of
            // the slide are pictures and placeholders, not lines of text.
            let ceiling = max(20, image.height / 6)
            // A picture beside the prose shares its rows, so scanning the whole
            // width merges the two into one tall band and finds no text at all.
            // Each strip is measured on its own and the one that looks most like
            // a column of text decides.
            // Strips start past the leading edge: a quotation slide draws an
            // accent rule down the full height of its prose, which would
            // otherwise ink every row and merge the lines into one band.
            let strips = [(0.0, 1.0), (0.10, 0.50), (0.52, 0.95), (0.10, 0.95)]
            let candidates = strips
                .map { bands(fromLeft: $0.0, toLeft: $0.1).filter { $0 >= 10 && $0 <= ceiling } }
                .filter { !$0.isEmpty }
            let lines = candidates.max(by: { $0.count < $1.count })?.sorted() ?? []
            self.textHeight = lines.isEmpty ? 0 : lines[lines.count / 2]

            // The canvas pads by 72 of 900 vertically; ink inside the outermost
            // few pixels means something has run past the padding and been cut.
            let margin = max(2, image.height / 90)
            var touches = false
            for y in 0..<margin {
                for x in stride(from: 0, to: image.width, by: 2)
                where inked(x, y) || inked(x, image.height - 1 - y) {
                    touches = true
                    break
                }
                if touches { break }
            }
            self.clipped = touches
        }

        private static func channels(of hex: String) -> (Int, Int, Int)? {
            var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("#") { value.removeFirst() }
            guard value.count == 6, let rgb = UInt64(value, radix: 16) else { return nil }
            return (Int((rgb >> 16) & 0xff), Int((rgb >> 8) & 0xff), Int(rgb & 0xff))
        }
    }
}
