import Foundation
import LampCore
import LampPresentationUI

/// What Slide Studio offers a picture, judged by the slide each choice would
/// make (record 0084): a choice is offered only where the slide it makes
/// still draws every picture and chart it draws now. What a slide doesn't
/// draw is said from the slide as it is, in core's words where core has a
/// reason. The one place in Studio that reads what core says of pictures
/// beside the words; everything else asks here.
enum SlideStudioPictureChoices {
    /// Whether `block` is a background block naming the still of the
    /// design `slide` draws (core record 0127): the slide draws the still
    /// as the page drew it, reading none of the block's picture fields, so
    /// Studio offers it no picture controls, only its description.
    static func isDesignsStill(_ block: LampPresentationBlock, on slide: LampPresentationSlide) -> Bool {
        guard let still = slide.design?.drawnStill else { return false }
        return block.isBackground && block.assetPath == still
    }

    /// Whether `block` is the fallback a frameless design's writer put
    /// first for a Lamp that doesn't know designs (core record 0127): the
    /// design's still where the page drew no frames. Studio offers it no
    /// role, frame or removal, which would take an older phone's picture
    /// away while this Mac, drawing the design, showed nothing change
    /// (Codex, round 3 on item 8); drawing the design again replaces it.
    /// A framed design's still named by a block is no fallback, but a
    /// block the validators warn of, and can be removed; so is a second
    /// block naming it, which nothing draws (Codex, round 3 on the Mac's
    /// item 8): only the first is the fallback, as core's `plan` takes it.
    static func isDesignsFallback(_ block: LampPresentationBlock, on slide: LampPresentationSlide) -> Bool {
        guard isDesignsStill(block, on: slide), slide.design?.drewFrames == false else { return false }
        return slide.blocks.first { isDesignsStill($0, on: slide) }?.id == block.id
    }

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

    /// What Add Chart makes of `slide` in a deck of `aspectRatio` and
    /// `theme`, or why it is withheld: one search, each probe's plan read
    /// once, for both answers (Codex, on 0094: asked in turn, the two read
    /// every frame's plan twice, and an arranged slide of 250 frames took
    /// most of a second in Debug). A frame too small for the chart, or one
    /// its caption would crowd (`chartCrowded`, as the Frame menu asks), is
    /// passed over. What a frame big enough for a chart would hide or move
    /// is said first, since a larger frame would still hide or move it,
    /// even where the caption it would take crowds the chart; then a frame
    /// whose only fault is its room, then one too small for a chart that
    /// would also hide or move something, since for that one the size is
    /// said, not what naming a frame would fix (Codex, round 4 on item 8's
    /// step 4: pinning the words it would move left Add Chart withheld,
    /// where enlarging the empty frame beside it would not have).
    @MainActor
    private static func addChart(
        _ chart: LampPresentationBlock, to slide: LampPresentationSlide,
        aspectRatio: LampPresentationAspectRatio, theme: LampPresentationTheme
    ) -> (slide: LampPresentationSlide?, withheld: String?) {
        let before = Reading(slide)
        let doing = "Adding a chart here"
        // What the first way that draws the chart in room enough would hide
        // or move.
        var fault: String?
        // The first frame too small for it whose only fault that is, and
        // the first too small that would also hide or move something.
        var crowded: String?
        var crowdedAndFaulty: String?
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
            let short = chartCrowded(in: probe.chart.frame, on: after, aspectRatio: aspectRatio, theme: theme)
            // Too small for a chart by its size, whatever caption it takes.
            let small = short != nil && frameTooSmall(probe.chart.frame, on: after, aspectRatio: aspectRatio)
            if let hidden = lost(from: before, to: after).first?.block {
                if small, let short {
                    crowdedAndFaulty = crowdedAndFaulty ?? short
                } else if fault == nil {
                    let named = (hidden.kind == .chart ? hidden.text : hidden.altText ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    fault = "\(doing) would hide this slide's \(hidden.kind == .chart ? "chart" : "picture")"
                        + "\(named.isEmpty ? "" : " (“\(named)”)"); move or remove that one first."
                }
                continue
            }
            if let moved = displaced(from: before, to: after).first {
                if small, let short {
                    crowdedAndFaulty = crowdedAndFaulty ?? short
                } else if fault == nil {
                    fault = sentence(for: moved, doing: doing)
                }
                continue
            }
            if let short {
                crowded = crowded ?? short
                continue
            }
            return (probe.slide, nil)
        }
        if let fault { return (nil, fault) }
        if let crowded { return (nil, crowded) }
        if let crowdedAndFaulty { return (nil, crowdedAndFaulty) }
        // None draws it: what is said of the chart added naming no frame.
        return (nil, unframed.flatMap { reason(for: chart.id, in: $0) } ?? "This slide can't show a chart.")
    }

    /// What Add Chart makes of `slide`, in a deck of `aspectRatio` and
    /// `theme` (record 0094, applying 0084): the first of `chartProbes`
    /// whose slide draws the new chart, loses no picture or chart it drew,
    /// keeps every words block where it stands (`displaced`), and, in a
    /// frame, has the room a layout gives a chart there (`chartCrowded`);
    /// nil where none does, and Add Chart is withheld
    /// (`chartWithheld(on:aspectRatio:theme:)`).
    @MainActor
    static func addingChart(
        _ chart: LampPresentationBlock, to slide: LampPresentationSlide, aspectRatio: LampPresentationAspectRatio,
        theme: LampPresentationTheme
    ) -> LampPresentationSlide? {
        addChart(chart, to: slide, aspectRatio: aspectRatio, theme: theme).slide
    }

    /// Why Add Chart is withheld on `slide`, in a deck of `aspectRatio` and
    /// `theme`, where it is: what the first way that draws a chart in room enough
    /// would hide or move; where each way that draws one is a frame too
    /// small, that; where none draws one, what is said of a chart added
    /// naming no frame.
    @MainActor
    static func chartWithheld(
        on slide: LampPresentationSlide, aspectRatio: LampPresentationAspectRatio, theme: LampPresentationTheme
    ) -> String? {
        // Made as Add Chart makes its chart, so no block of the slide's can
        // share its id.
        addChart(LampPresentationBlock(kind: .chart), to: slide, aspectRatio: aspectRatio, theme: theme).withheld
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

// MARK: - The Frame menu of the picture or chart beside the words

extension SlideStudioPictureChoices {
    /// Where the Frame menu of the picture or chart an arranged slide's
    /// layout draws beside the words puts it (the composition plan's item 8,
    /// step 4).
    enum Holding: Hashable {
        /// In the drawn frame of this name.
        case frame(String)
        /// In none: no `frame` key, so no frame holds it.
        case unframed
    }

    /// What that Frame menu offers, and why each choice withheld is.
    struct FrameOffers: Equatable {
        /// The menu's choices in order: each frame the slide draws, then
        /// no frame.
        var choices: [Holding]
        /// The choice the block's file makes, always offered: the frame it
        /// names where the slide draws that frame, or none where it names
        /// none. Nil where it names a frame the slide doesn't draw, or gives
        /// one Lamp can't read (`$frame.isUnreadable`), so No Frame, which
        /// clears it, is a choice to make, not one shown as made (Codex,
        /// rounds 1 and 3 on step 4).
        var current: Holding?
        var withheld: [Holding: String] = [:]

        func offers(_ holding: Holding) -> Bool { withheld[holding] == nil }
        func reason(_ holding: Holding) -> String? { withheld[holding] }
    }

    /// `value` as an author reads it: 0.36, not 0.36000000000000004.
    private static func plain(_ value: Double) -> String {
        String(format: "%g", (value * 100).rounded() / 100)
    }

    /// Why a chart in the frame `name` of `edited`, a slide as an edit
    /// makes it, read once (`Reading`), in a deck of `aspectRatio` and
    /// `theme`, lacks the room a layout gives one; nil where it has it. First the frame's own size,
    /// core's `givesAChartItsRoom`, the validator's question, on the frame
    /// as it is drawn (its plate's over a picture behind the slide); then,
    /// where the chart's caption will stand under it in that frame, whether
    /// the frame leaves the chart that room past one line of the caption at
    /// its smallest, measured as the canvas measures words
    /// (`LampHeldChartCaption`; Codex, round 3 on step 4: a frame of the
    /// room exactly had been offered, and the caption crowded the chart). A
    /// longer caption is the fit report's to say. A chart naming no frame
    /// is the layout's to place, and is judged by whether it is drawn. The
    /// Frame menu and Add Chart both ask this.
    @MainActor
    static func chartCrowded(
        in name: String?, on edited: Reading, aspectRatio: LampPresentationAspectRatio, theme: LampPresentationTheme
    ) -> String? {
        // Its plan already read: no frame's slide is read twice (the Studio
        // fixes' one search).
        guard let name, let composed = edited.composed,
              edited.slide.composition?.drawnFrames.contains(where: { $0.trimmedName == name }) == true
        else { return nil }
        guard !frameTooSmall(name, on: edited, aspectRatio: aspectRatio) else { return roomSentence(frame: name) }
        guard let placed = composed.frames.first(where: { $0.id == name }),
              placed.picture?.kind == .chart, let caption = composed.pictureCaption,
              placed.blocks.contains(where: { $0.id == caption.id }),
              !LampHeldChartCaption.leavesTheChartItsRoom(
                  placed, caption: caption, theme: edited.slide.drawnTheme(over: theme), aspectRatio: aspectRatio
              )
        else { return nil }
        return roomSentence(frame: name, withCaption: true)
    }

    /// Whether the drawn frame `name` of `edited` is too small for a chart
    /// by its size alone, core's `givesAChartItsRoom`, on the frame as it is
    /// drawn (its plate's over a picture behind the slide).
    static func frameTooSmall(
        _ name: String?, on edited: Reading, aspectRatio: LampPresentationAspectRatio
    ) -> Bool {
        guard let name, let composed = edited.composed,
              let frame = edited.slide.composition?.drawnFrames.first(where: { $0.trimmedName == name })
        else { return false }
        return !frame.givesAChartItsRoom(overAPicture: composed.background != nil, aspectRatio: aspectRatio)
    }

    /// Why a chart isn't put in the frame `name`: it is too small for one,
    /// or, `withCaption`, for one and a line of its caption under it.
    static func roomSentence(frame name: String, withCaption: Bool = false) -> String {
        let least = LampPresentationFrame.leastChartSize
        return "Frame “\(name)” is smaller than the room a layout gives a chart, inside its padding "
            + "(\(plain(least.width)) of the slide across and \(plain(LampPresentationFrame.leastChartHeightSaid)) "
            + "down)\(withCaption ? ", once a line of its caption stands under it" : ""); make it larger to hold one."
    }

    /// Whether `blockID` on `slide` has the Frame menu of the picture or
    /// chart beside the words: on a slide with a composition, the block its
    /// layout draws there (`plan.image`). Asked without probing a frame, so
    /// the closed menu costs no more than its label (`frameOffers` asks it
    /// first, and is nil wherever it is false, or where no frame is drawn).
    static func holdsAFrameMenu(_ blockID: String, on slide: LampPresentationSlide) -> Bool {
        slide.composition != nil && slide.plan.image?.id == blockID
    }

    /// `block` placed by `holding`.
    static func holding(_ block: LampPresentationBlock, _ holding: Holding) -> LampPresentationBlock {
        var block = block
        switch holding {
        case .frame(let name): block.frame = name
        case .unframed: block.removeFrame()
        }
        return block
    }

    /// The Frame menu of `blockID` on `slide`, in a deck of `aspectRatio`
    /// and `theme`, or nil where it has none: everywhere but the picture or chart an
    /// arranged slide's layout draws beside the words (`plan.image`), the
    /// one block a frame can hold (records 0080 and 0094). Judged as every
    /// picture choice is (record 0084): a frame is offered only where the
    /// slide it makes draws the block, loses no picture or chart it draws
    /// and keeps every words block where it stands, and, for a chart, only
    /// where the frame gives it the room a layout gives one (core's
    /// `givesAChartItsRoom`, as the validator warns; Codex, round 1 on step
    /// 4: a frame a hundredth of the slide high was offered a chart). No
    /// frame, which leaves the block undrawn on any arranged slide, only
    /// where it loses nothing, so only where the block isn't drawn now.
    /// Withheld, each says why, in core's words where core has a reason.
    @MainActor
    static func frameOffers(
        for blockID: String, on slide: LampPresentationSlide, aspectRatio: LampPresentationAspectRatio,
        theme: LampPresentationTheme
    ) -> FrameOffers? {
        guard holdsAFrameMenu(blockID, on: slide),
              let index = slide.blocks.firstIndex(where: { $0.id == blockID }) else { return nil }
        let before = Reading(slide)
        guard let composed = before.composed else { return nil }
        let block = slide.blocks[index]
        let names = composed.frames.map(\.id)
        let named = block.frame?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Any name the slide doesn't draw, a blank one too, is still stored,
        // and so is a value that isn't a name at all, such as a number.
        let stored = block.frame != nil || block.$frame.isUnreadable
        let current: Holding? = !stored ? .unframed : named.flatMap { names.contains($0) ? .frame($0) : nil }
        var offers = FrameOffers(choices: names.map(Holding.frame) + [.unframed], current: current)
        let noun = block.kind == .chart ? "chart" : "picture"
        for choice in offers.choices where choice != current {
            var edited = slide
            edited.blocks[index] = holding(block, choice)
            let after = Reading(edited)
            let doing = switch choice {
            case .frame(let name): "Putting it in “\(name)”"
            case .unframed: "Taking it out of its frame"
            }
            if case .frame = choice, !after.draws(edited.blocks[index]) {
                offers.withheld[choice] = after.composed?.refusals[blockID].map {
                    "\(doing) would leave this \(noun) undrawn: \($0.reason)."
                } ?? "\(doing) would leave this \(noun) undrawn."
            } else if case .frame(let name) = choice, block.kind == .chart,
                      let short = chartCrowded(in: name, on: after, aspectRatio: aspectRatio, theme: theme) {
                // A picture has no least room: it scales whole into what
                // its caption leaves.
                offers.withheld[choice] = short
            } else if let loss = lost(from: before, to: after).first {
                if loss.block.id == blockID {
                    offers.withheld[choice] = "\(doing) would hide this \(noun)"
                        + (loss.refusal.map { ": \($0.reason)." } ?? ".")
                } else {
                    // No edit of this one block's frame is known to hide
                    // another; asked still, as every choice is.
                    let other = loss.block.kind == .chart ? "chart" : "picture"
                    offers.withheld[choice] = "\(doing) would hide this slide's \(other); move or remove that one first."
                }
            } else if let moved = displaced(from: before, to: after).first {
                offers.withheld[choice] = sentence(for: moved, doing: doing)
            }
        }
        return offers
    }
}
