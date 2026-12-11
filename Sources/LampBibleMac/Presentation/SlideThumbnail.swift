import LampCore
import LampPresentationUI
import SwiftUI

/// One slide in the studio's strip, drawn only when that slide or the deck's
/// look changes.
///
/// Equatable so SwiftUI can skip it. Everything that changes while moving
/// between slides — which one is selected, where the strip is scrolled — is
/// deliberately not an input here, because drawing a slide costs real work:
/// a picture behind one has its page laid out three times, once hidden to
/// find where the words fall, once to scrim them and once to set them in the
/// colours read from underneath. Multiplied by every slide in the deck, on
/// every keystroke, that is what made moving between slides slow.
///
/// The style, rather than the whole deck, is the other input on purpose:
/// editing the text of one slide then redraws that slide, not all of them.
///
/// The strip shows each slide as a picture of it, drawn once by the canvas
/// and kept (core's `LampSlidePicture`). Laid out live, the rows' canvases
/// were laid out again as the strip scrolled: on a ninety-one slide deck
/// about 900M instructions and 50 ms of the main thread a frame, scrolled
/// once or a tenth time alike. Kept, a slide is drawn the first time it
/// scrolls into view and then costs a picture.
///
/// A slide being typed into is drawn again once the typing pauses, its last
/// picture shown until then; the canvas beside the inspector shows each
/// keystroke.
struct SlideThumbnail: View, Equatable {
    let slide: LampPresentationSlide
    let style: LampPresentationSlideStyle
    let store: LampPresentationDeckStore

    /// The store is left out because it addresses the library this window
    /// was opened on and does not change while it is open. If decks ever
    /// move between libraries without the window being rebuilt, it belongs
    /// in here.
    static func == (lhs: SlideThumbnail, rhs: SlideThumbnail) -> Bool {
        lhs.slide == rhs.slide && lhs.style == rhs.style
    }

    /// How long a changed slide on show waits before it is drawn again.
    static let typingPause: Duration = .milliseconds(250)

    var body: some View {
        LampSlidePicture(slide: slide, style: style, store: store)
            .environment(\.lampSlidePictureChangePause, {
                do {
                    try await Task.sleep(for: SlideThumbnail.typingPause)
                    return true
                } catch {
                    return false
                }
            })
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}
