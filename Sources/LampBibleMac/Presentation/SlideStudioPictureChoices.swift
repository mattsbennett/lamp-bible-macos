import Foundation
import LampCore

/// What Slide Studio offers a picture, judged by the slide each choice would
/// make (record 0084): a choice is offered only where the slide it makes
/// still draws every picture and chart it draws now. What a slide doesn't
/// draw is said from the slide as it is, in core's words where core has a
/// reason. The one place in Studio that reads what core says of pictures
/// beside the words; everything else asks here.
enum SlideStudioPictureChoices {
    /// A picture or chart a slide drew and an edited slide carries but
    /// doesn't draw, with what core says of it there.
    struct Loss: Equatable {
        var block: LampPresentationBlock
        /// Why a frame doesn't hold it, where the edited slide is arranged
        /// and core gives a reason.
        var refusal: LampPresentationComposedPlan.Refusal?
        /// What is said of it there: core's sentence on an arranged slide,
        /// else nil.
        var message: String?
    }

    /// Counts the slides `Reading` reads the plans of, where a test asks,
    /// so it can hold a search to reading each probe once.
    final class PlanCount: @unchecked Sendable { var count = 0 }
    @TaskLocal static var plansRead: PlanCount?

    /// What one slide draws, read from its plan once, so a row's probes
    /// each work out one plan, their edited slide's, and share the slide's
    /// own (Codex: a plan a block, on the main thread, was over a second for
    /// thirty pictures).
    struct Reading {
        let slide: LampPresentationSlide
        let composed: LampPresentationComposedPlan?
        /// The ids of what the slide carries and doesn't draw.
        let undrawn: Set<String>
        /// Each caption drawn as the credit of a picture or chart the slide
        /// draws, by the caption's id, with that block: what `credit(of:)`
        /// answers, from the one plan.
        let credits: [String: LampPresentationBlock]
        /// Captions a laid-out slide's layout takes but nothing draws, there
        /// being no picture or chart to caption (the plan's
        /// `captionUndrawn`, a blank slide's); a new chart may take one as
        /// its own.
        let uncredited: Set<String>
        /// Where each block an arranged slide draws stands, by its id: what
        /// `home(of:)` answers, from one pass over the frames (Codex, round 3
        /// on 0094: asked block by block it scanned every frame each time).
        let homes: [String: LampPresentationComposedPlan.Home]

        init(_ slide: LampPresentationSlide) {
            SlideStudioPictureChoices.plansRead?.count += 1
            self.slide = slide
            let composed = slide.composedPlan
            self.composed = composed
            var credits: [String: LampPresentationBlock] = [:]
            var homes: [String: LampPresentationComposedPlan.Home] = [:]
            var uncredited: Set<String> = []
            if let composed {
                // In the order `home(of:)` asks: the first frame drawing a
                // block, then the credit, then the picture behind.
                for placed in composed.frames {
                    for block in placed.drawn where homes[block.id] == nil { homes[block.id] = .frame(placed.id) }
                }
                if let credit = composed.credit, homes[credit.id] == nil { homes[credit.id] = .credit }
                if let behind = composed.background, homes[behind.id] == nil { homes[behind.id] = .behind }
                undrawn = Set(composed.ignored.map(\.id))
                if let caption = composed.credit, let picture = composed.background { credits[caption.id] = picture }
                if let caption = composed.pictureCaption, let picture = composed.heldPicture { credits[caption.id] = picture }
            } else {
                let plan = slide.plan
                undrawn = Set(plan.ignored.map(\.id))
                // A caption with no picture or chart to credit, as on a blank
                // slide, is drawn by nothing.
                if let caption = plan.caption {
                    if let picture = plan.image ?? plan.background { credits[caption.id] = picture }
                    // As the plan says it: an image slide draws a caption
                    // under its placeholder (Codex, round 7 on 0094).
                    if plan.captionUndrawn { uncredited.insert(caption.id) }
                }
            }
            self.credits = credits
            self.uncredited = uncredited
            self.homes = homes
        }

        func draws(_ block: LampPresentationBlock) -> Bool { !undrawn.contains(block.id) }

        /// Where the block `blockID` stands on an arranged slide.
        func home(of blockID: String) -> LampPresentationComposedPlan.Home { homes[blockID] ?? .undrawn }
    }

    /// The pictures and charts `slide` draws that `edited` still carries and
    /// doesn't draw. A block `edited` no longer carries was removed, not
    /// lost.
    static func lost(from slide: LampPresentationSlide, to edited: LampPresentationSlide) -> [Loss] {
        lost(from: Reading(slide), to: Reading(edited))
    }

    /// As `lost(from:to:)`, from plans already read.
    static func lost(from before: Reading, to after: Reading) -> [Loss] {
        let carried = Dictionary(after.slide.blocks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return before.slide.blocks.compactMap { block -> Loss? in
            guard block.kind == .image || block.kind == .chart, before.draws(block),
                  let kept = carried[block.id], !after.draws(kept) else { return nil }
            return Loss(
                block: kept, refusal: after.composed?.refusals[kept.id], message: after.composed?.undrawnMessage(for: kept)
            )
        }
    }

    /// A words block an edit would draw elsewhere than it stands now
    /// (Codex, round 1 on 0094): in another frame, or a caption crediting
    /// another block, or none. A caption that follows the picture it
    /// credits to a new place stands where it did.
    struct Displacement: Equatable {
        var block: LampPresentationBlock
        /// The picture or chart a caption credited, and would credit after
        /// the edit; both nil for words moved to another frame.
        var credited: LampPresentationBlock?
        var willCredit: LampPresentationBlock?
        /// A caption drawn as words of its own, crediting nothing, that
        /// would become the new picture's or chart's (Codex, round 6 on
        /// 0094): arriving with it, not on its own step.
        var becomesCaption = false
        var isCaption: Bool { credited != nil || becomesCaption }
    }

    /// Every words block `slide` draws that `edited` still carries and
    /// draws elsewhere: on an arranged slide in another frame, and on any
    /// slide a caption crediting another picture or chart than it did.
    static func displaced(from slide: LampPresentationSlide, to edited: LampPresentationSlide) -> [Displacement] {
        displaced(from: Reading(slide), to: Reading(edited))
    }

    /// As `displaced(from:to:)`, from plans already read.
    static func displaced(from before: Reading, to after: Reading) -> [Displacement] {
        let carried = Dictionary(after.slide.blocks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return before.slide.blocks.compactMap { block -> Displacement? in
            // Words not drawn yet stand nowhere: a caption with no picture
            // may become the new one's.
            guard block.kind.isFramed, before.draws(block), !before.uncredited.contains(block.id),
                  let kept = carried[block.id] else { return nil }
            // A caption crediting a block the slide draws stays its credit,
            // wherever that block goes. One crediting nothing is words, and
            // only where they stand counts.
            if let was = before.credits[block.id] {
                let will = after.credits[kept.id]
                return was.id == will?.id ? nil : Displacement(block: kept, credited: was, willCredit: will)
            }
            // Drawn as words crediting nothing, it becomes a credit, the
            // drawn words of its frame no longer: a reveal brings it with
            // its picture, not on its own click.
            if block.kind == .caption, let will = after.credits[kept.id] {
                return Displacement(block: kept, credited: nil, willCredit: will, becomesCaption: true)
            }
            guard before.composed != nil, after.composed != nil else { return nil }
            let home = before.home(of: block.id)
            guard home != .undrawn, after.home(of: kept.id) != home else { return nil }
            return Displacement(block: kept, credited: nil, willCredit: nil)
        }
    }

    /// What `displacement` would do, said as `doing` doing it.
    static func sentence(for displacement: Displacement, doing: String) -> String {
        let text = displacement.block.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let quoted = text.isEmpty ? "" : " (“\(text.count > 40 ? String(text.prefix(40)) + "…" : text)”)"
        guard displacement.isCaption else {
            return "\(doing) would move this slide's words\(quoted) to another frame; name their frame first."
        }
        if displacement.credited == nil {
            let chart = displacement.willCredit?.kind == .chart
            return "\(doing) would make this slide's caption\(quoted) \(chart ? "the chart's" : "the picture's"), "
                + "arriving with it rather than as words of its own; "
                + (chart ? "give the chart a slide of its own." : "move one of them to another slide.")
        }
        let whose = displacement.credited?.kind == .chart ? "the chart's caption" : "the picture's credit"
        switch displacement.willCredit?.kind {
        case .chart?:
            return "\(doing) would put \(whose)\(quoted) under the chart; give the chart a slide of its own."
        case .image?:
            return "\(doing) would put \(whose)\(quoted) under another picture; move one of them to another slide."
        default:
            return "\(doing) would take \(whose)\(quoted) from its picture; move one of them to another slide."
        }
    }

    /// A choice on a picture's row.
    enum Choice: Hashable, CaseIterable {
        case beside, behind, video, clip
    }

    /// The choices a picture's row offers, and why each one withheld is.
    struct Offers: Equatable {
        var withheld: [Choice: String] = [:]

        func offers(_ choice: Choice) -> Bool { withheld[choice] == nil }
        func reason(_ choice: Choice) -> String? { withheld[choice] }
    }

    /// What the picture `blockID` on `slide` is offered: beside the words,
    /// behind the slide, a looping video and a clip, each where the slide
    /// it makes loses nothing it draws. Its current placement is always
    /// offered, so no picker goes blank.
    static func offers(for blockID: String, on slide: LampPresentationSlide) -> Offers {
        guard let index = slide.blocks.firstIndex(where: { $0.id == blockID }),
              slide.blocks[index].kind == .image else { return Offers() }
        let block = slide.blocks[index]
        let before = Reading(slide)
        // Whether the slide's layout, arranged or not, has a place beside
        // the words at all.
        let layoutHasRoomBeside = slide.composedPlan == nil
            ? slide.drawsPictureBeside : slide.removingArrangement().drawsPictureBeside
        var offers = Offers()
        func judge(_ choice: Choice, current: Bool, _ change: (inout LampPresentationBlock) -> Void) {
            guard !current else { return }
            var edited = slide
            change(&edited.blocks[index])
            let after = Reading(edited)
            if let loss = lost(from: before, to: after).first {
                offers.withheld[choice] = sentence(
                    for: loss, choosing: choice, on: blockID, layoutHasRoomBeside: layoutHasRoomBeside
                )
            } else if let moved = displaced(from: before, to: after).first {
                // Nor one that moves the slide's words or a credit (Codex,
                // round 1 on 0094).
                offers.withheld[choice] = sentence(for: moved, doing: doing(choice))
            }
        }
        judge(.beside, current: block.placement != .background) { $0.placement = nil }
        judge(.behind, current: block.placement == .background) { $0.placement = .background }
        // Probed with a file Lamp plays; what the slide draws doesn't
        // depend on which.
        judge(.video, current: block.video != nil) { $0.video = "Assets/studio-probe.mp4"; $0.clip = nil }
        judge(.clip, current: block.clip != nil) { $0.clip = .init(source: "Assets/studio-probe.mp4"); $0.video = nil }
        return offers
    }

    /// Why `loss` withholds `choice`, said as what the choice would do,
    /// not as the slide it would make (Codex): what would stop being shown,
    /// and what to move or remove first.
    static func sentence(
        for loss: Loss, choosing choice: Choice, on blockID: String, layoutHasRoomBeside: Bool = true
    ) -> String {
        let doing = doing(choice)
        guard loss.block.id == blockID else {
            // A chart a frame holds is lost as a picture is (record 0094),
            // and named by its heading.
            let chart = loss.block.kind == .chart
            let named = (chart ? loss.block.text : loss.block.altText)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return "\(doing) would hide this slide's \(chart ? "chart" : "other picture")"
                + "\(named.isEmpty ? "" : " (“\(named)”)"); move or remove that one first."
        }
        switch loss.refusal {
        case let refusal?:
            return "\(doing) would hide this picture: \(refusal.reason)."
        case nil:
            if choice == .beside, !layoutHasRoomBeside {
                return "\(doing) would hide this picture: this slide's layout shows no picture beside its words. "
                    + "Choose a layout with room for one."
            }
            return "\(doing) would hide this picture: this slide shows one picture there already. Move or remove "
                + "that one first."
        }
    }

    /// `choice` as the start of a sentence saying what it would do.
    static func doing(_ choice: Choice) -> String {
        switch choice {
        case .beside: "Putting it beside the text"
        case .behind: "Putting it behind the slide"
        case .video: "Adding a video here"
        case .clip: "Adding a clip here"
        }
    }

    /// The lines under a picture's Placement: why the slide doesn't draw it,
    /// where it doesn't; else why each place it isn't offered is withheld,
    /// so an option never goes missing unexplained (Codex).
    static func placementLines(offers: Offers, undrawnReason: String?) -> [String] {
        if let undrawnReason { return [undrawnReason] }
        return [Choice.beside, .behind].compactMap { offers.reason($0) }
    }

    /// What is said of the picture or chart `blockID` that `slide` carries
    /// and doesn't draw; nil where it draws it. On an arranged slide core's
    /// sentence (`undrawnMessage(for:)`); on a laid-out slide, a picture's
    /// two of Studio's own, since core has no reason for a layout.
    static func reason(for blockID: String, on slide: LampPresentationSlide) -> String? {
        // Asked of every block the inspector shows, words included: only a
        // picture or chart has a plan worth reading for it (Codex, round 1).
        guard let block = slide.blocks.first(where: { $0.id == blockID }),
              block.kind == .image || block.kind == .chart else { return nil }
        return reason(for: blockID, in: Reading(slide))
    }

    /// As `reason(for:on:)`, from the slide's plan already read.
    static func reason(for blockID: String, in reading: Reading) -> String? {
        let slide = reading.slide
        guard let block = slide.blocks.first(where: { $0.id == blockID }),
              block.kind == .image || block.kind == .chart, !reading.draws(block) else { return nil }
        if let composed = reading.composed { return composed.undrawnMessage(for: block) }
        // A chart stands only beside the words, in the place a picture
        // takes (record 0094).
        if block.kind == .chart {
            return slide.drawsPictureBeside
                ? "This slide already shows a picture or chart beside its words, so this chart is not shown."
                : "A \(slide.layout.displayName) slide shows no chart, so this one is not shown."
        }
        if block.placement != .background, !slide.drawsPictureBeside {
            return "A \(slide.layout.displayName) slide shows a picture only behind it, so this one is not shown yet."
        }
        return "This slide already shows another picture there, so this one is not shown."
    }

    /// The slides Add Chart tries, in order: `chart`, a new chart, added
    /// naming no frame, then naming each frame the slide draws. Made one at
    /// a time, as the search asks for them.
    private static func chartProbes(
        _ chart: LampPresentationBlock, on slide: LampPresentationSlide
    ) -> some Sequence<(slide: LampPresentationSlide, chart: LampPresentationBlock)> {
        ([nil] + (slide.composedPlan?.frames.map(\.id) ?? [])).lazy.map {
            frame -> (slide: LampPresentationSlide, chart: LampPresentationBlock) in
            var added = chart
            added.frame = frame
            var edited = slide
            edited.blocks.append(added)
            return (edited, added)
        }
    }

    /// What Add Chart makes of `slide`, or why it is withheld: one search,
    /// each probe's plan read once, for both answers (Codex, on 0094: asked
    /// in turn, the two read every frame's plan twice, and an arranged slide
    /// of 250 frames took most of a second in Debug).
    private static func addChart(
        _ chart: LampPresentationBlock, to slide: LampPresentationSlide
    ) -> (slide: LampPresentationSlide?, withheld: String?) {
        let before = Reading(slide)
        let doing = "Adding a chart here"
        // What the first way that draws the chart would hide or move.
        var fault: String?
        var unframed: Reading?
        search: for probe in chartProbes(chart, on: slide) {
            let after = Reading(probe.slide)
            if unframed == nil {
                unframed = after
                // Where the layout's place beside the words is taken, or it
                // has none, no frame holds the chart either: core refuses it
                // for its layout, whichever frame it names (record 0094).
                switch after.composed?.refusals[probe.chart.id] {
                case .notBeside?, .noSideSlot?: break search
                default: break
                }
            }
            guard after.draws(probe.chart) else { continue }
            if let hidden = lost(from: before, to: after).first?.block {
                if fault == nil {
                    let named = (hidden.kind == .chart ? hidden.text : hidden.altText ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    fault = "\(doing) would hide this slide's \(hidden.kind == .chart ? "chart" : "picture")"
                        + "\(named.isEmpty ? "" : " (“\(named)”)"); move or remove that one first."
                }
                continue
            }
            if let moved = displaced(from: before, to: after).first {
                if fault == nil { fault = sentence(for: moved, doing: doing) }
                continue
            }
            return (probe.slide, nil)
        }
        if let fault { return (nil, fault) }
        // None draws it: what is said of the chart added naming no frame.
        return (nil, unframed.flatMap { reason(for: chart.id, in: $0) } ?? "This slide can't show a chart.")
    }

    /// What Add Chart makes of `slide` (record 0094, applying 0084): the
    /// first of `chartProbes` whose slide draws the new chart, loses no
    /// picture or chart it drew, and keeps every words block where it
    /// stands (`displaced`); nil where none does, and Add Chart is withheld
    /// (`chartWithheld(on:)`).
    static func addingChart(_ chart: LampPresentationBlock, to slide: LampPresentationSlide) -> LampPresentationSlide? {
        addChart(chart, to: slide).slide
    }

    /// Why Add Chart is withheld on `slide`, where it is: what the first
    /// way that draws a chart would hide or move; where none draws one,
    /// what is said of a chart added naming no frame.
    static func chartWithheld(on slide: LampPresentationSlide) -> String? {
        // Made as Add Chart makes its chart, so no block of the slide's can
        // share its id.
        addChart(LampPresentationBlock(kind: .chart), to: slide).withheld
    }

    /// Whether a new picture goes behind `slide` rather than beside its
    /// words: where it draws none beside them.
    static func placesBehind(_ picture: LampPresentationBlock, on slide: LampPresentationSlide) -> Bool {
        !slide.drawsPictureBeside
    }

    /// What a finished video or clip does to the slide it was chosen on.
    enum Attachment: Equatable {
        /// Made the block's own, in its place, losing nothing drawn.
        case inPlace(LampPresentationSlide)
        /// A new picture, placed by the slide each way would make
        /// (`SlideStudioView.placing`).
        case added
        /// Dropped: the slide would lose a picture it draws, said why.
        case dropped(String)
    }

    /// Whether `block`, a picture given its new video or clip, can be put in
    /// its own place on `slide` as the import finishes: judged then, on the
    /// slide as it is by then, which may have changed while the video was
    /// prepared. Since a frame holds a moving picture as it holds a still
    /// one (core record 0069, amended), no slide is known to lose a picture
    /// this way; it is asked still, so a rule core adds reaches the import.
    static func attaching(_ block: LampPresentationBlock, to slide: LampPresentationSlide) -> Attachment {
        guard let index = slide.blocks.firstIndex(where: { $0.id == block.id }) else { return .added }
        var edited = slide
        edited.blocks[index] = block
        if let loss = lost(from: slide, to: edited).first {
            return .dropped(sentence(for: loss, choosing: block.clip != nil ? .clip : .video, on: block.id))
        }
        return .inPlace(edited)
    }
}
