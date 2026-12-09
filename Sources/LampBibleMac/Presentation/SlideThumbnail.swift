import AppKit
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
/// and kept (`SlideThumbnailPictures`). Laid out live, the rows' canvases
/// were laid out again as the strip scrolled: on a ninety-one slide deck
/// about 900M instructions and 50 ms of the main thread a frame, scrolled
/// once or a tenth time alike. Kept, a slide is drawn the first time it
/// scrolls into view and then costs a picture, some 17M a frame.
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

    var body: some View {
        // Sized as the canvas sizes itself, so a row is the same height
        // before its picture is drawn as after.
        Color.clear
            .aspectRatio(style.aspectRatio.ratio, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    SlideThumbnailPicture(slide: slide, style: style, store: store, size: proxy.size)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

/// A slide drawn at `size` as a picture, from the window's pictures where
/// it is kept there, else drawn and kept as soon as the strip has laid out.
private struct SlideThumbnailPicture: View {
    let slide: LampPresentationSlide
    let style: LampPresentationSlideStyle
    let store: LampPresentationDeckStore
    let size: CGSize
    @Environment(\.displayScale) private var scale
    @Environment(\.layoutDirection) private var direction
    /// The picture last drawn here, shown until the next is drawn, so a slide
    /// being typed into never blinks out while its new picture is made.
    @State private var shown: CGImage?

    private var request: SlideThumbnailPictures.Request {
        .init(slide: slide, style: style, size: size, scale: scale, direction: direction)
    }

    var body: some View {
        // Kept by the strip: drawn straight from it, with no frame of
        // waiting. Otherwise the last one drawn here, until this is.
        let kept = SlideThumbnailPictures.kept(request, store: store)
        ZStack {
            if let image = kept ?? shown {
                Image(decorative: image, scale: scale)
                    .resizable()
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .task(id: request) {
            guard size.width >= 1, size.height >= 1 else { return }
            if shown == nil {
                // Drawn after this layout pass, not inside it: the canvas is
                // laid out in a graph of its own, which can't be done while
                // the strip's is being laid out.
                await Task.yield()
            } else {
                // A slide on show that changed, as one being typed into
                // does at every keystroke: drawn again once the typing
                // pauses, its last picture shown until then. The canvas
                // beside the inspector shows each keystroke.
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled else { return }
            let files = SlideThumbnailPictures.Files(of: slide, store: store)
            if let image = SlideThumbnailPictures.picture(request, store: store), image !== shown {
                shown = image
            }
            // Drawn again when a file it draws from arrives, goes or is
            // replaced, as sync may do while the slide is in view (Codex,
            // rounds 1 and 2).
            await SlideThumbnailPictures.watch(request, store: store, drawnFrom: files) { shown = $0 }
        }
    }
}

/// The strip's slides as pictures, by slide, size and scale, for every
/// Studio window: a slide is drawn once for as long as it is unchanged,
/// however often it scrolls into view, rather than laid out again each time.
///
/// Drawn by the same canvas the strip showed live, in the same reading
/// direction, at the strip's size and the screen's scale; a picture of a
/// slide is the slide as Studio shows it, since a slide is only drawn moving
/// in front of the room. Each picture is kept with the state of every file
/// its slide names as it was drawn (`Files`), and drawn again once any of
/// them arrives, goes or changes.
@MainActor
enum SlideThumbnailPictures {
    struct Request: Equatable {
        let slide: LampPresentationSlide
        let style: LampPresentationSlideStyle
        let size: CGSize
        let scale: CGFloat
        let direction: LayoutDirection
    }

    /// Every file a slide names, as it stands: each one's presence, date
    /// and size, by its path. One picture behind still missing doesn't
    /// hide a change to another file (Codex, round 2), and the size of the
    /// file the picture behind plays is here, which the canvas reads to
    /// decide whether the tones measured from it still hold (core 85a0e44).
    /// The paths are core's (`LampPresentationSlide.assetPaths`, record
    /// 0125: each block's picture, video and clip's file, and a design's
    /// still), so a file the canvas reads is never left out; one Lamp won't
    /// play is watched for nothing.
    struct Files: Equatable {
        struct State: Equatable {
            /// Nil where the file isn't there.
            var modified: Date?
            var size: Int?
        }

        var states: [String: State] = [:]

        init(of slide: LampPresentationSlide, store: LampPresentationDeckStore) {
            for path in slide.assetPaths where states[path] == nil {
                guard let url = store.assetURL(forAssetPath: path) else {
                    // A path out of the library is drawn as missing.
                    states[path] = State()
                    continue
                }
                // A URL made afresh, so it is read from the disk now.
                let values = try? URL(fileURLWithPath: url.path)
                    .resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                states[path] = State(modified: values?.contentModificationDate, size: values?.fileSize)
            }
        }
    }

    fileprivate final class Entry {
        let request: Request
        let image: CGImage
        /// The files the slide names, as drawn.
        let files: Files

        init(request: Request, image: CGImage, files: Files) {
            self.request = request
            self.image = image
            self.files = files
        }
    }

    /// Where pictures are kept, and how many have been drawn into it. The
    /// strip's is an NSCache shared by every Studio window, which may let a
    /// picture go whenever the system wants memory back. A test makes its
    /// own, which keeps every picture: what it checks is then this rule,
    /// not the machine's memory or another test's drawing.
    @MainActor
    final class Shelf {
        static let strip: Shelf = {
            let cache = NSCache<NSString, Entry>()
            // About five decks of ninety slides at the strip's size, at two
            // pixels a point: some 30 MB for each.
            cache.totalCostLimit = 160 * 1_024 * 1_024
            return Shelf(cache: cache)
        }()

        private let cache: NSCache<NSString, Entry>?
        private var all: [NSString: Entry] = [:]
        /// How many slides have been drawn here, for a test to tell a kept
        /// picture from one drawn again.
        fileprivate(set) var drawn = 0

        /// A shelf that keeps every picture, for a test.
        init() { cache = nil }

        private init(cache: NSCache<NSString, Entry>) { self.cache = cache }

        fileprivate func entry(_ key: NSString) -> Entry? {
            if let cache { return cache.object(forKey: key) }
            return all[key]
        }

        fileprivate func keep(_ entry: Entry, _ key: NSString, cost: Int) {
            if let cache { cache.setObject(entry, forKey: key, cost: cost) } else { all[key] = entry }
        }
    }

    private static func key(_ request: Request) -> NSString {
        "\(request.slide.id)|\(Int(request.size.width * request.scale))x\(Int(request.size.height * request.scale))|\(request.direction)" as NSString
    }

    /// The picture kept for `request`, if it is kept and still what the slide
    /// and its files would draw.
    static func kept(_ request: Request, store: LampPresentationDeckStore, on shelf: Shelf = .strip) -> CGImage? {
        guard let entry = shelf.entry(key(request)), entry.request == request,
              Files(of: request.slide, store: store) == entry.files else { return nil }
        return entry.image
    }

    /// Draws `request` again whenever the files its slide draws from differ
    /// from `drawn`, as they were when it was last drawn, handing each new
    /// picture to `redrawn`, until cancelled. Looks every second (`look`):
    /// a stat of each file the slide draws from.
    static func watch(
        _ request: Request,
        store: LampPresentationDeckStore,
        drawnFrom drawn: Files,
        redrawn: (CGImage) -> Void
    ) async {
        var drawn = drawn
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            if let image = look(request, store: store, since: &drawn) { redrawn(image) }
        }
    }

    /// One look of `watch`: where the files the slide draws from differ from
    /// `drawn`, it becomes what they are now and the slide's picture is
    /// returned, drawn again; otherwise nil, and nothing is drawn.
    static func look(
        _ request: Request, store: LampPresentationDeckStore, since drawn: inout Files, on shelf: Shelf = .strip
    ) -> CGImage? {
        let now = Files(of: request.slide, store: store)
        guard now != drawn else { return nil }
        drawn = now
        return picture(request, store: store, on: shelf)
    }

    /// The picture for `request`: the one kept, else drawn now and kept.
    static func picture(_ request: Request, store: LampPresentationDeckStore, on shelf: Shelf = .strip) -> CGImage? {
        if let kept = kept(request, store: store, on: shelf) { return kept }
        // Read before drawing: a file that changes while the slide is drawn
        // leaves this picture kept under what it was, and drawn again.
        let files = Files(of: request.slide, store: store)
        // Drawn from its files as the disk has them now. On the main thread
        // core takes each file as a slide last read it, reads it again a
        // second later and draws the canvases on screen again where it
        // changed; this picture is drawn once and kept, so drawn from what
        // core kept it showed a picture replaced a moment ago as it was,
        // under the new file's state, until the slide was edited.
        let drawn = LampPresentationSlideCanvas.drawingFilesAsTheyAreNow { () -> CGImage? in
            let canvas = LampPresentationSlideCanvas(
                slide: request.slide,
                style: request.style,
                compact: true,
                assetURL: { store.assetURL(for: $0) }
            )
            .frame(width: request.size.width, height: request.size.height)
            .environment(\.layoutDirection, request.direction)
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = request.scale
            return renderer.cgImage
        }
        guard let image = drawn else { return nil }
        shelf.drawn += 1
        // Kept whatever its files' state, missing ones included: the state
        // is what it is kept under, so a file arriving draws it again.
        shelf.keep(Entry(request: request, image: image, files: files), key(request), cost: image.bytesPerRow * image.height)
        return image
    }
}
