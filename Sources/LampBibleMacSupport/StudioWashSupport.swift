import Foundation
import LampCore

/// The one writer of a picture's `wash` (record 0111). Slide Studio's slider,
/// its Least button and its placement control, and the survey's solve on its
/// scratch copy, all write through here; `StudioWashTests` holds that
/// nothing else does. A field with several writers took three review rounds
/// to settle in the design layer's item 3.
public enum LampStudioWash {
    /// Writes `amount` to `block`, in hundredths: none where it is 0 or less,
    /// or `block` isn't the picture behind the slide, which is the only
    /// picture washed; at most 1.
    public static func write(_ amount: Double?, to block: inout LampPresentationBlock) {
        let rounded = amount.flatMap { $0.isFinite ? min(($0 * 100).rounded() / 100, 1) : nil }
        block.wash = rounded.flatMap { $0 > 0 && block.isBackground ? $0 : nil }
    }

    /// Places `block` at `placement`, clearing its wash where it is then
    /// not the picture behind the slide.
    public static func place(_ placement: LampPresentationImagePlacement?, on block: inout LampPresentationBlock) {
        block.placement = placement
        if !block.isBackground { write(nil, to: &block) }
    }
}
