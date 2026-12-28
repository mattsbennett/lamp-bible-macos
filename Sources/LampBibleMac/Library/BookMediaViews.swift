import AppKit
import AVFoundation
import ImageIO
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

struct BookMediaBlockView: View {
    let media: BookReaderMedia
    let caption: BookReaderAnnotatedText?
    let alignment: String?
    let showWaveform: Bool
    let autoplay: Bool
    let moduleID: String
    let libraryRootURL: URL
    let document: BookSectionReaderDocument
    let selectFootnote: (BookReaderFootnote) -> Void
    let presentImage: (NSImage, String) -> Void
    /// Whether a picture with no caption shows its alt text as one. When it
    /// does not, as in a figure, the alt text is the accessibility label only.
    var showsAltAsCaption: Bool = true
    /// Whether the pictures and recordings the caption's `media` annotations
    /// name are drawn under it. Off for those very media, and for a table
    /// cell's, so a caption naming media draws them one level deep only.
    var drawsCaptionMedia: Bool = true

    /// The file in the module's folders: the document's, or a book's in
    /// this library.
    var url: URL? {
        LampBookMediaFiles.url(
            for: media.filename,
            in: document.mediaFolders
                ?? LampBookMediaFiles.libraryFolders(libraryRootURL: libraryRootURL, moduleID: moduleID)
        )
    }

    /// The caption's words: the label of a recording or a missing file, and
    /// a picture's caption where it has none of its own to style.
    var captionText: String {
        caption?.text ?? (showsAltAsCaption ? media.alt : nil) ?? ""
    }

    /// A picture's own caption, styled as the section styles its texts: its
    /// passage links and footnote markers drawn and opened, as the section's
    /// footnote list already counts them. Nil where there is no caption to
    /// draw, or only the alt text, which is plain words.
    var styledCaption: AttributedString? {
        BookFigureParts.drawn(caption).map(document.attributedText(for:))
    }

    /// The pictures and recordings the caption's `media` annotations name,
    /// each once, drawn under the picture or recording: every picture's
    /// caption, in a figure or out of one, by the one rule. A figure's
    /// stored content kept a child's caption media, so a reader drawing
    /// that content showed them, and a caption drawn as words alone lost
    /// them. Core's rule for which a text places (`BookFigureParts.mediaIDs`),
    /// less the picture itself and any the book lacks; theirs draw no
    /// further media of their own captions, so nothing nests.
    var captionMediaBlocks: [BookMediaBlockView] {
        guard drawsCaptionMedia, let caption else { return [] }
        return document.placedMedia(BookFigureParts.mediaPlacements(in: caption).filter { $0.id != media.id })
            .map {
                BookMediaBlockView(
                    media: $0,
                    caption: nil,
                    alignment: alignment,
                    showWaveform: showWaveform,
                    autoplay: false,
                    moduleID: moduleID,
                    libraryRootURL: libraryRootURL,
                    document: document,
                    selectFootnote: selectFootnote,
                    presentImage: presentImage,
                    showsAltAsCaption: showsAltAsCaption,
                    drawsCaptionMedia: false
                )
            }
    }

    /// The styled caption as a view, its links and markers live.
    private var styledCaptionView: BookInlineText? {
        styledCaption.map {
            BookInlineText(attributedText: $0, footnotes: document.footnotes, selectFootnote: selectFootnote)
        }
    }

    /// A picture's view, its caption styled where it has one.
    func imageView(url: URL) -> BookImageView {
        BookImageView(
            url: url,
            alt: media.alt,
            caption: captionText,
            styledCaption: styledCaptionView,
            presentImage: presentImage,
            pixelSize: media.width.flatMap { width in
                media.height.map { CGSize(width: width, height: $0) }
            }
        )
    }

    /// What stands in for media that cannot be shown: its caption styled
    /// under it where it has one, as under a picture that was read, and
    /// the box labelled `fallback` then rather than with the caption's
    /// plain words, which lost its links and footnote markers.
    func unavailable(fallback: String, systemImage: String, detail: String) -> BookUnavailableMediaView {
        BookUnavailableMediaView(
            label: styledCaption == nil && !captionText.isEmpty ? captionText : fallback,
            systemImage: systemImage,
            detail: detail,
            styledCaption: styledCaptionView
        )
    }

    /// Drawn as it always was where the caption names no media; otherwise
    /// with those media under it, as prose draws its own.
    @ViewBuilder
    var body: some View {
        let captionMedia = captionMediaBlocks
        if captionMedia.isEmpty {
            mediaBody
        } else {
            VStack(alignment: frameAlignment.horizontal, spacing: 12) {
                mediaBody
                ForEach(captionMedia, id: \.media.id) { $0 }
            }
            .frame(maxWidth: .infinity, alignment: frameAlignment)
        }
    }

    @ViewBuilder
    private var mediaBody: some View {
        if let url {
            Group {
                if media.type == "image" {
                    imageView(url: url)
                } else if media.type == "audio" {
                    BookAudioView(
                        url: url,
                        media: media,
                        label: captionText,
                        showWaveform: showWaveform,
                        autoplay: autoplay
                    )
                } else {
                    unavailable(
                        fallback: "Media",
                        systemImage: "questionmark.square.dashed",
                        detail: "This version of Lamp does not recognize media type \(media.type)."
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: frameAlignment)

            if let caption, !caption.text.isEmpty, media.type == "audio" {
                BookInlineText(
                    attributedText: document.attributedText(for: caption),
                    footnotes: document.footnotes,
                    selectFootnote: selectFootnote
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: frameAlignment)
            }
        } else {
            unavailable(
                fallback: media.filename,
                systemImage: media.type == "image" ? "photo" : "waveform",
                detail: "The referenced file \(media.filename) is not available on this Mac."
            )
        }
    }

    private var frameAlignment: Alignment {
        switch alignment {
        case "right": .trailing
        case "center": .center
        default: .leading
        }
    }
}

struct BookImageView: View {
    let url: URL
    let alt: String?
    /// The caption's words: the enlarged picture's title, the label while it
    /// loads, and the caption drawn where `styledCaption` is nil.
    let caption: String
    /// The caption drawn under the picture, links and markers live. Outside
    /// the button that enlarges the picture, so a click on a link opens the
    /// link.
    var styledCaption: BookInlineText? = nil
    let presentImage: (NSImage, String) -> Void
    /// The picture's size as the module gives it, whose shape the room
    /// held for it while it loads takes.
    var pixelSize: CGSize? = nil

    @State private var image: NSImage?
    @State private var didFail = false

    /// The picture once read, with its caption.
    func loaded(_ image: NSImage) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                presentImage(image, caption)
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 720, maxHeight: 560)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel(alt ?? caption)
                    if styledCaption == nil, !caption.isEmpty {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            if let styledCaption {
                styledCaption
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// While the picture loads, the room it will take, in its shape, and its
    /// caption under that: so nothing after it moves when it arrives. A
    /// commentary pane measures a block once, before its pictures load,
    /// and the book reader's text jumped as each one came in.
    func reserved(_ size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 7) {
                Color.clear
                    .aspectRatio(size, contentMode: .fit)
                    .frame(maxWidth: 720, maxHeight: 560)
                    .overlay { ProgressView().controlSize(.small) }
                    .accessibilityLabel(caption.isEmpty ? "Loading image" : "Loading \(caption)")
                if styledCaption == nil, !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let styledCaption {
                styledCaption
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The module's size for the picture, where it gives a usable one.
    private var knownSize: CGSize? {
        guard let pixelSize, pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        return pixelSize
    }

    /// The picture that could not be read, its caption still drawn under it
    /// with its links and markers.
    func unreadable() -> BookUnavailableMediaView {
        BookUnavailableMediaView(
            label: styledCaption == nil && !caption.isEmpty ? caption : "Image",
            systemImage: "photo",
            detail: "The image could not be opened.",
            styledCaption: styledCaption
        )
    }

    var body: some View {
        Group {
            if let image {
                loaded(image)
            } else if didFail {
                unreadable()
            } else if let knownSize {
                reserved(knownSize)
            } else {
                ProgressView(caption.isEmpty ? "Loading image…" : "Loading \(caption)…")
                    .controlSize(.small)
            }
        }
        .task(id: url, priority: .utility) {
            guard !Task.isCancelled else { return }
            image = nil
            didFail = false
            let loaded = await Self.readImage(at: url)
            guard !Task.isCancelled else { return }
            image = loaded
            didFail = loaded == nil
        }
    }

    nonisolated static func readImage(at url: URL) async -> NSImage? {
        // Decode once for both the 720-point pane and the 780-point sheet at 2x.
        // Caching immediately keeps the decode off the main thread at first draw.
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              !Task.isCancelled,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2 * 780,
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary),
              !Task.isCancelled else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

struct BookAudioView: View {
    let url: URL
    let media: BookReaderMedia
    let label: String
    let showWaveform: Bool
    let autoplay: Bool
    @State private var autoplayed: URL?
    @StateObject private var player = BookAudioPlayer()
    @State private var showsTranscript = false

    private var duration: Double { max(player.duration, media.duration ?? 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                    player.toggle(url: url, expectedDuration: media.duration)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.lampProminent)
                .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label.isEmpty ? "Audio" : label).font(.headline)
                    Text(media.filename).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(formatTime(player.currentTime)) / \(formatTime(duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if showWaveform, !media.waveform.isEmpty {
                BookWaveformView(
                    samples: media.waveform,
                    progress: duration > 0 ? player.currentTime / duration : 0
                )
                .frame(height: 34)
            }

            Slider(
                value: Binding(
                    get: { player.currentTime },
                    set: { player.seek(to: $0) }
                ),
                in: 0...max(duration, 1)
            )
            .disabled(duration <= 0)

            if let transcription = media.transcription, !transcription.isEmpty {
                DisclosureGroup("Transcript", isExpanded: $showsTranscript) {
                    Text(transcription)
                        .font(.callout)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .padding(.top, 6)
                }
                .disclosureGroupStyle(LampDisclosureStyle())
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .placeTask(id: url) {
            player.prepare(url: url, expectedDuration: media.duration)
            // Once: coming back to its place doesn't start it again.
            if autoplay, autoplayed != url {
                autoplayed = url
                player.play()
            }
        }
        .onPlaceHidden { player.stop() }
    }

    private func formatTime(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "0:00" }
        let seconds = Int(value.rounded(.down))
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}

@MainActor
final class BookAudioPlayer: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime = 0.0
    @Published private(set) var duration = 0.0

    private var player: AVPlayer?
    private var loadedURL: URL?
    private var timeObserver: Any?

    func prepare(url: URL, expectedDuration: Double?) {
        guard loadedURL != url else { return }
        removeObserver()
        loadedURL = url
        currentTime = 0
        duration = expectedDuration ?? 0
        let player = AVPlayer(url: url)
        self.player = player
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self, weak player] time in
            Task { @MainActor in
                guard let self else { return }
                let seconds = time.seconds
                if seconds.isFinite { self.currentTime = max(seconds, 0) }
                if let itemDuration = player?.currentItem?.duration.seconds,
                   itemDuration.isFinite, itemDuration > 0 {
                    self.duration = itemDuration
                }
                if self.duration > 0, self.currentTime >= self.duration - 0.1 {
                    self.isPlaying = false
                }
            }
        }
    }

    func toggle(url: URL, expectedDuration: Double?) {
        prepare(url: url, expectedDuration: expectedDuration)
        isPlaying ? pause() : play()
    }

    func play() {
        if duration > 0, currentTime >= duration - 0.1 {
            seek(to: 0)
        }
        player?.play()
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func seek(to seconds: Double) {
        let target = min(max(seconds, 0), max(duration, seconds))
        player?.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        currentTime = target
    }

    func stop() {
        pause()
        player?.seek(to: .zero)
        currentTime = 0
    }

    private func removeObserver() {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
    }
}

struct BookWaveformView: View {
    let samples: [Double]
    let progress: Double

    var body: some View {
        Canvas { context, size in
            guard !samples.isEmpty, size.width > 0, size.height > 0 else { return }
            let barWidth = size.width / CGFloat(samples.count)
            let completed = min(max(progress, 0), 1) * Double(samples.count)
            for (index, sample) in samples.enumerated() {
                let height = max(2, size.height * CGFloat(min(max(sample, 0), 1)))
                let rect = CGRect(
                    x: CGFloat(index) * barWidth,
                    y: (size.height - height) / 2,
                    width: max(barWidth - 1, 1),
                    height: height
                )
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 1),
                    with: .color(Double(index) < completed ? .accentColor : .secondary.opacity(0.35))
                )
            }
        }
        .accessibilityHidden(true)
    }
}

struct BookUnavailableMediaView: View {
    let label: String
    let systemImage: String
    let detail: String?
    /// The media's caption, drawn under the box as under a picture that was
    /// read, so its passage links and footnote markers stay.
    var styledCaption: BookInlineText? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: systemImage).font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(label).font(.headline)
                    if let detail { Text(detail).font(.caption) }
                }
            }
            .foregroundStyle(.secondary)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 9))
            if let styledCaption {
                styledCaption
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
