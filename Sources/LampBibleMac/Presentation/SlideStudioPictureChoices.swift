import Foundation
import LampCore

/// What Slide Studio offers a picture, judged by the slide each choice would
/// make (record 0082): a choice is offered only where the slide it makes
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

    /// The pictures and charts `slide` draws that `edited` still carries and
    /// doesn't draw. A block `edited` no longer carries was removed, not
    /// lost.
    static func lost(from slide: LampPresentationSlide, to edited: LampPresentationSlide) -> [Loss] {
        let composed = edited.composedPlan
        return slide.blocks.compactMap { block -> Loss? in
            guard block.kind == .image || block.kind == .chart, slide.draws(block),
                  let after = edited.blocks.first(where: { $0.id == block.id }), !edited.draws(after) else { return nil }
            return Loss(block: after, refusal: composed?.refusals[after.id], message: composed?.undrawnMessage(for: after))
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
        var offers = Offers()
        func judge(_ choice: Choice, current: Bool, _ change: (inout LampPresentationBlock) -> Void) {
            guard !current else { return }
            var edited = slide
            change(&edited.blocks[index])
            if let loss = lost(from: slide, to: edited).first {
                offers.withheld[choice] = sentence(for: loss, choosing: choice, on: blockID)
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

    /// Why `loss` withholds `choice`, said of the picture chosen on.
    private static func sentence(for loss: Loss, choosing choice: Choice, on blockID: String) -> String {
        let movie = choice == .video || choice == .clip
        if loss.block.id == blockID {
            if let message = loss.message { return message }
            return movie ? "This picture would no longer be shown with a video." : "This picture would no longer be shown there."
        }
        return movie
            ? "A video here would leave this slide's other picture unshown."
            : "That would leave this slide's other picture unshown."
    }

    /// What is said of the picture or chart `blockID` that `slide` carries
    /// and doesn't draw; nil where it draws it. On an arranged slide core's
    /// sentence (`undrawnMessage(for:)`); on a laid-out slide, a picture's
    /// two of Studio's own, since core has no reason for a layout.
    static func reason(for blockID: String, on slide: LampPresentationSlide) -> String? {
        guard let block = slide.blocks.first(where: { $0.id == blockID }),
              block.kind == .image || block.kind == .chart, !slide.draws(block) else { return nil }
        if let composed = slide.composedPlan { return composed.undrawnMessage(for: block) }
        guard block.kind == .image else { return nil }
        if block.placement != .background, !slide.drawsPictureBeside {
            return "A \(slide.layout.displayName) slide shows a picture only behind it, so this one is not shown yet."
        }
        return "This slide already shows another picture there, so this one is not shown."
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
    /// prepared (a block that became a held still, say).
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
