import AppKit
import AVFoundation
import CoreImage
import Foundation
import LampCore
import LampPresentationUI

/// Makes a video an agent made, by whatever means, into one a deck can carry:
/// HEVC that looks the same as what it was given, inside the deck's size
/// limit, with its first frame as its still, under names that change whenever
/// the video does (`decisions/0026`).
///
/// An agent can already name any video in a deck, but nothing then checks it:
/// a file too large to sync, or in a codec a phone cannot play, or with no
/// still, or re-made under the same name and so never brought in again.
/// Blender, Manim, a Metal program or a browser can each make the video; this
/// is what Lamp takes back from any of them.
///
/// What it reads is reached from the workspace one folder at a time, never
/// through a link, and copied before anything reads it; a video keeping its
/// pictures or sound in another file is refused on AVFoundation's own word;
/// and what it writes goes into the `Assets` it opened inside the workspace,
/// never through a link. An agent that can write only inside its workspace
/// sees nothing of the rest of the disk through what this returns.
@MainActor
public enum LampVideoPreparation {
    /// What the video is for on a slide, which decides its limit and sound.
    public enum Purpose: String, Sendable {
        /// A picture's moving background: silent, looping.
        case loop
        /// A clip the talk stops to watch, with its sound.
        case clip

        public var largestFileBytes: Int64 {
            switch self {
            case .loop: LampPresentationVideo.largestFileBytes
            case .clip: LampPresentationClip.largestFileBytes
            }
        }
    }

    public struct Result: Sendable {
        public var videoURL: URL
        public var stillURL: URL
        public var bytes: Int64
        public var width: Int
        public var height: Int
        public var seconds: Double
        /// Whether it was made at 1080p to come in under the limit.
        public var reduced: Bool
        /// Whether what it was made from was see-through, which a slide's
        /// video cannot be: it was laid on black.
        public var flattenedTransparency: Bool
        /// Whether what it was made from had sound, and whether the video
        /// made keeps it: a clip keeps its sound, a loop is silent.
        public var sourceHasSound: Bool
        public var keptSound: Bool
        /// When the still was taken, in seconds.
        public var stillAt: Double
        /// Earlier videos and stills made from the same source, by an
        /// earlier prepare, still in `Assets`: names only, for whoever made
        /// them to remove those no deck names.
        public var earlierCopies: [String]
        /// A few frames across the video, as JPEG, for whoever made it to
        /// look at.
        public var samples: [(seconds: Double, jpeg: Data)]
        /// For a loop: where it closes.
        public var seam: Seam?
        /// The greys the video shows, measured from its frames, for its
        /// block's `videoRange` (record 0072).
        public var videoRange: LampPresentationVideoRange? = nil
    }

    /// Where a loop closes: its last frame, and how far that is from its
    /// first.
    public struct Seam: Sendable {
        public var lastFrame: Data
        /// When the last frame is shown, in seconds.
        public var lastAt: Double
        /// How far the last frame is from the first: the mean difference of
        /// their colours, 0 for the same picture to 1 for opposite ones.
        public var difference: Double
        /// Whether the last frame is the first again: the loop then shows
        /// that picture twice running, a stutter. Judged against the step
        /// from the frame before it, so a slow or still loop, whose every
        /// step is small, is not taken for one.
        public var repeatsFirst: Bool
    }

    /// What a video is made from: a video file, or a folder of numbered
    /// frames, which is what every program can write.
    public enum Source: Sendable, Equatable {
        case video(String)
        case frames(folder: String, framesPerSecond: Double)

        var path: String {
            switch self {
            case .video(let path), .frames(let path, _): path
            }
        }
    }

    /// The frame rates a frames folder may be made at.
    nonisolated public static let framesPerSecondRange: ClosedRange<Double> = 1...120
    /// The most frames a folder may hold: ten minutes at 60 a second.
    nonisolated public static let largestFrameCount = 36_000
    /// The pictures a frame may be, by extension.
    nonisolated public static let frameExtensions: Set<String> = ["png", "jpg", "jpeg", "tif", "tiff"]

    public enum PreparationError: LocalizedError, Equatable {
        case notInWorkspace(String)
        /// A frames folder Lamp won't make a video from, and why.
        case frames(String)
        case notAVideo(String)
        case couldNotSave(String)
        case tooLarge(bytes: Int64, limit: Int64, purpose: String, triedSmaller: Bool)
        case outputMoved
        /// Written, but into a folder the session's workspace no longer is.
        case workspaceMoved(folder: String, files: [String])

        public var errorDescription: String? {
            switch self {
            case .notInWorkspace(let path):
                "\(path) is not a file Lamp can reach inside this writing's workspace: name a file there, by a path with no links on the way."
            case .frames(let reason):
                reason
            case .notAVideo(let name):
                "\(name) is not a video Lamp can read on its own: it must be a movie file that holds its own pictures and sound."
            case .couldNotSave(let reason):
                "The video could not be saved: \(reason)"
            case .tooLarge(let bytes, let limit, let purpose, let triedSmaller):
                "\(triedSmaller ? "Even in HEVC at 1080p" : "In HEVC"), this video is "
                    + "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)), over Lamp's "
                    + "\(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)) for a \(purpose). "
                    + "Make it shorter or simpler."
            case .outputMoved:
                "The workspace's Assets folder moved, or is a link, so nothing was written."
            case .workspaceMoved(let folder, let files):
                "The workspace moved while the video was made. \(files.joined(separator: " and ")) were written into "
                    + "\(folder), the Assets folder it had when the call began; nothing else was changed."
            }
        }
    }

    /// A loop whose last frame is further than this from its first jumps
    /// where it closes.
    nonisolated public static let seamThreshold = 0.08

    /// The folder in a workspace the video and still are written to, beside
    /// the deck.
    nonisolated public static let assetsFolder = "Assets"

    /// A name for the files made from `source`: its own, in letters, digits,
    /// hyphens and underscores.
    nonisolated static func stem(of source: String) -> String {
        let base = ((source as NSString).lastPathComponent as NSString).deletingPathExtension
        var stem = ""
        for scalar in base.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
                stem.unicodeScalars.append(scalar)
            } else if stem.last != "-" {
                stem.append("-")
            }
        }
        stem = String(stem.trimmingCharacters(in: CharacterSet(charactersIn: "-_")).prefix(60))
        return stem.isEmpty ? "video" : stem
    }

    /// Prepares the video at `relativePath` in `workspace` as a `purpose`,
    /// into the workspace's `Assets` as `<name>-<fingerprint>.mp4` and `.jpg`.
    ///
    /// `stillAt` is the time the still is taken at, the first frame where
    /// nil, kept within the video.
    ///
    /// For tests: `largestFileBytes` stands in for the purpose's limit,
    /// `reducedShorterSide` for 1080, and `beforePublish` runs just before
    /// the files are written.
    public static func prepare(
        _ relativePath: String,
        in workspace: URL,
        as purpose: Purpose,
        stillAt: Double? = nil,
        largestFileBytes: Int64? = nil,
        reducedShorterSide: Int = 1_080,
        beforePublish: (() -> Void)? = nil
    ) async throws -> Result {
        try await prepare(
            from: .video(relativePath), in: workspace, as: purpose, stillAt: stillAt,
            largestFileBytes: largestFileBytes, reducedShorterSide: reducedShorterSide, beforePublish: beforePublish
        )
    }

    /// `prepare`, from a video or from a folder of numbered frames. Frames
    /// are copied as a video is, then encoded at the rate given, silent;
    /// everything after the encode is the same.
    public static func prepare(
        from source: Source,
        in workspace: URL,
        as purpose: Purpose,
        stillAt: Double? = nil,
        largestFileBytes: Int64? = nil,
        reducedShorterSide: Int = 1_080,
        beforePublish: (() -> Void)? = nil
    ) async throws -> Result {
        let relativePath = source.path
        let limit = largestFileBytes ?? purpose.largestFileBytes
        let name = (relativePath as NSString).lastPathComponent
        // The workspace as the session names it, held for the whole call.
        let workspaceHandle = open(workspace.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard workspaceHandle >= 0 else { throw PreparationError.outputMoved }
        defer { close(workspaceHandle) }

        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-video-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Off this actor, a large copy holding up no other call, and in this
        // task, so a call given up on stops it.
        let video = scratch.appendingPathComponent("video.mp4")
        let still = scratch.appendingPathComponent("still.jpg")
        let copied: URL
        var frames: (urls: [URL], names: [String], framesPerSecond: Double)?
        switch source {
        case .video:
            copied = try await snapshotAway(relativePath, from: workspaceHandle, into: scratch)
        case .frames(_, let framesPerSecond):
            guard framesPerSecondRange.contains(framesPerSecond) else {
                throw PreparationError.frames("A frame rate must be from 1 to 120 frames a second; \(framesPerSecond) was given.")
            }
            let taken = try await snapshotFramesAway(relativePath, from: workspaceHandle, into: scratch)
            frames = (taken.urls, taken.names, framesPerSecond)
            copied = scratch
        }
        func encode(largestSide: Int) async throws -> LampVisuallyLosslessVideo.Result {
            if let frames {
                return try await LampVisuallyLosslessVideo.encodeFrames(
                    frames.urls, framesPerSecond: frames.framesPerSecond, to: video, largestSide: largestSide,
                    frameName: { "\(relativePath)/\(frames.names[$0])" }
                )
            }
            return try await LampVisuallyLosslessVideo.encode(
                copied, to: video, keepingSound: purpose == .clip, largestSide: largestSide, requiringSelfContained: true
            )
        }

        let assetsHandle = try openAssets(in: workspaceHandle)
        defer { close(assetsHandle) }

        var made: LampVisuallyLosslessVideo.Result
        do {
            made = try await encode(largestSide: LampVisuallyLosslessVideo.largestPixels)
        } catch {
            throw preparationError(for: error, name: name)
        }
        // Too large at up to 4K: made at 1080p, which still looks the same at
        // the size most rooms see it, as Slide Studio offers.
        var reduced = false
        if made.bytes > limit,
           let at1080p = LampVisuallyLosslessVideo.longestSideAt1080p(
               width: made.width, height: made.height, shorterSide: reducedShorterSide
           ) {
            try Task.checkCancellation()
            do {
                made = try await encode(largestSide: at1080p)
            } catch {
                throw preparationError(for: error, name: name)
            }
            reduced = true
        }
        guard made.bytes <= limit else {
            throw PreparationError.tooLarge(
                bytes: made.bytes, limit: limit, purpose: purpose == .loop ? "looping video" : "clip", triedSmaller: reduced
            )
        }

        // Everything shown from here on is read from what was made.
        let asset = AVURLAsset(url: video)
        let seconds = try await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        func frame(at time: CMTime) async throws -> CGImage {
            try await generator.image(at: time).image
        }
        func frame(at seconds: Double) async throws -> CGImage {
            try await frame(at: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
        }
        let first = try await frame(at: 0)
        // The still: the first frame, or the one asked for, within the
        // pictures, which can end before the sound does.
        let lastPicture = try await finalFrameTimes(of: asset)?.last.seconds ?? max(0, seconds - 0.001)
        let stillTime = min(max(stillAt ?? 0, 0), lastPicture)
        let stillFrame = stillTime == 0 ? first : try await frame(at: stillTime)
        try jpeg(stillFrame, largestSide: max(stillFrame.width, stillFrame.height), quality: 0.9).write(to: still, options: .atomic)

        var samples: [(seconds: Double, jpeg: Data)] = [(0, try jpeg(first, largestSide: 640, quality: 0.8))]
        for fraction in [0.25, 0.5, 0.75] {
            let time = seconds * fraction
            samples.append((time, try jpeg(try await frame(at: time), largestSide: 640, quality: 0.8)))
        }
        // A clip holds its last frame when it ends: what the room looks at
        // while the talk goes on, so it is shown too.
        if purpose == .clip, let times = try await finalFrameTimes(of: asset) {
            samples.append((times.last.seconds, try jpeg(try await frame(at: times.last), largestSide: 640, quality: 0.8)))
        }
        let sourceHasSound = frames == nil ? await hasSound(copied) : false
        let keptSound = await hasSound(video)
        var seam: Seam?
        if purpose == .loop, let times = try await finalFrameTimes(of: asset) {
            // The frame shown last, found by its own time rather than worked
            // out from the frame rate, so nothing rests on how frames are
            // spaced.
            let last = try await frame(at: times.last)
            let toFirst = difference(between: first, and: last)
            var repeatsFirst = false
            if let beforeLast = times.beforeLast {
                let step = difference(between: try await frame(at: beforeLast), and: last)
                repeatsFirst = repeatsFirstFrame(seam: toFirst, lastStep: step)
            }
            seam = Seam(
                lastFrame: try jpeg(last, largestSide: 640, quality: 0.8), lastAt: times.last.seconds,
                difference: toFirst, repeatsFirst: repeatsFirst
            )
        }

        // Its tones, read from what was made, as a deck's slide will play it.
        let videoRange = try await Self.videoRange(of: video, bytes: made.bytes)

        try Task.checkCancellation()
        let mark = try LampAnimationRenderer.fingerprint(of: video)
        let stemmed = "\(stem(of: relativePath))-\(mark)"
        let files = ["\(stemmed).mp4", "\(stemmed).jpg"]
        try confirmAssets(assetsHandle, in: workspaceHandle)
        beforePublish?()
        try LampAnimationRenderer.publish([(video, files[0]), (still, files[1])], in: assetsHandle)

        // Where the files went, said as the file system says it.
        let written = path(of: assetsHandle) ?? workspace.appendingPathComponent(assetsFolder).path
        // Still the session's workspace, and its Assets, or the names this
        // returns would lead somewhere else; the files stay, since a deck
        // may already name a fingerprinted name.
        var held = stat(), named = stat()
        guard fstat(workspaceHandle, &held) == 0, stat(workspace.path, &named) == 0,
              held.st_dev == named.st_dev, held.st_ino == named.st_ino,
              (try? confirmAssets(assetsHandle, in: workspaceHandle)) != nil
        else { throw PreparationError.workspaceMoved(folder: written, files: files) }
        let destination = URL(fileURLWithPath: written, isDirectory: true)
        let earlierCopies = Self.earlierCopies(of: stemmed, in: assetsHandle)
        return Result(
            videoURL: destination.appendingPathComponent(files[0]),
            stillURL: destination.appendingPathComponent(files[1]),
            bytes: made.bytes, width: made.width, height: made.height, seconds: seconds,
            reduced: reduced, flattenedTransparency: made.seeThrough,
            sourceHasSound: sourceHasSound, keptSound: keptSound, stillAt: stillTime,
            earlierCopies: earlierCopies, samples: samples, seam: seam, videoRange: videoRange
        )
    }

    /// Frames a second a video file is sampled at for its range: enough
    /// that a scene held under half a second is the most that can be
    /// missed, and a twenty-second loop is forty frames.
    public static let rangeSamplesPerSecond = 2.0

    /// The greys the video at `url` shows (record 0072): frames sampled at
    /// a fixed rate from its first to its last, or every sample its track
    /// holds where `everyFrame`, each read back from the file as it
    /// decodes, at its own size, every pixel (`LampPresentationToneMeter`),
    /// and the range widened a grey step. `bytes` is the file's size, said
    /// with it; read from the file where not given. Nil where no frame can
    /// be read, and for a video whose pictures carry alpha.
    ///
    /// Read from the file, never from what was drawn into it: an encoded
    /// video decodes lighter or darker than the pictures it was made from
    /// (a page's greys of 0.2 to 0.4 came back 0.26 to 0.46).
    public static func videoRange(
        of url: URL, bytes: Int64? = nil, everyFrame: Bool = false
    ) async throws -> LampPresentationVideoRange? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // At the size it was made: a smaller copy averages away a small
        // patch lighter or darker than the rest, which a slide showing a
        // part of the picture, or a projector, shows whole.
        let seconds = try await asset.load(.duration).seconds
        let track = try await shownPictures(of: asset)
        // A see-through video is drawn over the slide's ground, which its
        // frames read on black don't show: none is measured (record 0072).
        if let track, try await carriesAlpha(track) { return nil }
        let size = bytes ?? ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize).map(Int64.init) ?? 0
        // Where the pictures start on the video's own line: a track can
        // begin after an empty stretch, and the frames' own times count
        // from the first.
        var first = 0.0
        if let track, let shown = try await track.load(.segments).first(where: { !$0.isEmpty }) {
            let start = shown.timeMapping.target.start.seconds
            if start.isFinite, start > 0 { first = start }
        }
        // Every frame the track holds, at whatever times it holds them: a
        // grid at its nominal rate steps over a brief frame of a track whose
        // frames come unevenly.
        if everyFrame, let track, let range = try everySample(of: track, in: asset, from: first, bytes: size) {
            return range
        }
        let last = try await finalFrameTimes(of: asset).map { first + $0.last.seconds } ?? max(0, seconds - 0.001)
        var times = stride(from: first, to: last, by: 1 / rangeSamplesPerSecond).map { $0 }
        times.append(last)
        var meter = LampPresentationToneMeter()
        for time in times {
            try Task.checkCancellation()
            guard let frame = try? await generator.image(at: CMTime(seconds: max(0, time), preferredTimescale: 600)).image
            else { continue }
            meter.add(frame)
        }
        return meter.range(bytes: size)
    }

    /// Whether `track`'s pictures carry alpha: an alpha channel said
    /// outright, or ProRes 4444's 32 bits a pixel, as the encoder judges a
    /// source see-through.
    static func carriesAlpha(_ track: AVAssetTrack) async throws -> Bool {
        for format in try await track.load(.formatDescriptions) {
            if let alpha = CMFormatDescriptionGetExtension(format, extensionKey: "ContainsAlphaChannel" as CFString) as? Bool,
               alpha { return true }
            if let depth = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_Depth) as? Int,
               depth == 32 { return true }
        }
        return false
    }

    /// Converts a decoded frame to sRGB, as the image generator shows it.
    private static let frameContext = CIContext(options: [
        .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
    ])

    /// The range of every sample `track` holds from `start` seconds, where
    /// its pictures begin, each decoded and read whole; nil where none could
    /// be read. Before `start` the reader gives a black frame for the empty
    /// stretch, which no one sees as a picture.
    private static func everySample(
        of track: AVAssetTrack, in asset: AVURLAsset, from start: Double, bytes: Int64
    ) throws -> LampPresentationVideoRange? {
        let reader = try AVAssetReader(asset: asset)
        if start > 0 {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: .positiveInfinity)
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { return nil }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        var meter = LampPresentationToneMeter()
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            let picture = CIImage(cvPixelBuffer: pixels)
            guard let frame = frameContext.createCGImage(picture, from: picture.extent, format: .RGBA8, colorSpace: sRGB)
            else { continue }
            meter.add(frame)
        }
        guard reader.status == .completed else { return nil }
        return meter.range(bytes: bytes)
    }

    /// Whether `url` has a sound track that plays and holds its own sound,
    /// read as the encoder reads a source: following no reference.
    private static func hasSound(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ])
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return false }
        for track in tracks where (try? await track.load(.isEnabled)) == true {
            if (try? await track.load(.isSelfContained)) == true { return true }
        }
        return false
    }

    /// The other videos and stills in the open folder `assets` named as this
    /// tool names what it makes from the same source, `<stem>-<16 hex>`, or
    /// `<stem>-<8 hex>` as it named them before, less `current` itself: plain
    /// files only, and only ASCII hex, as the tool writes.
    nonisolated static func earlierCopies(of current: String, in assets: Int32) -> [String] {
        guard let dash = current.lastIndex(of: "-") else { return [] }
        let stem = String(current[..<dash])
        let duplicate = dup(assets)
        guard duplicate >= 0, let listing = fdopendir(duplicate) else { return [] }
        defer { closedir(listing) }
        var names: [String] = []
        while let entry = readdir(listing) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            let base = (name as NSString).deletingPathExtension
            let kind = (name as NSString).pathExtension
            guard ["mp4", "jpg"].contains(kind), base != current, base.hasPrefix(stem + "-") else { continue }
            let mark = base.dropFirst(stem.count + 1)
            guard mark.count == 16 || mark.count == 8,
                  mark.allSatisfy({ $0.isASCII && $0.isHexDigit && !$0.isUppercase }) else { continue }
            var status = stat()
            guard fstatat(dirfd(listing), name, &status, AT_SYMLINK_NOFOLLOW) == 0,
                  (status.st_mode & S_IFMT) == S_IFREG else { continue }
            names.append(name)
        }
        return names.sorted()
    }

    /// What a failed encode means for whoever asked: a file that is not a
    /// video it can read on its own, or one that could not be saved.
    nonisolated static func preparationError(for error: Error, name: String) -> Error {
        switch error {
        case LampVisuallyLosslessVideo.EncodingError.noPictures, LampVisuallyLosslessVideo.EncodingError.notSelfContained:
            return PreparationError.notAVideo(name)
        case LampVisuallyLosslessVideo.EncodingError.failed(let reason):
            return PreparationError.couldNotSave(reason)
        case LampVisuallyLosslessVideo.EncodingError.badFrame(let reason):
            return PreparationError.frames(reason)
        case let error as NSError where error.domain == AVFoundationErrorDomain || error.domain == NSOSStatusErrorDomain:
            // Raised opening the file: it is not one AVFoundation reads.
            return PreparationError.notAVideo(name)
        default:
            return error
        }
    }

    /// A private copy of the file at `relativePath`, reached from the
    /// workspace as `LampWorkspaceFiles` reaches a file. Cloned where the
    /// file system can; otherwise copied, if there is room, a piece at a
    /// time.
    nonisolated static func snapshot(_ relativePath: String, from workspace: Int32, into scratch: URL) throws -> URL {
        let file: Int32
        do {
            file = try LampWorkspaceFiles.openPlainFile(relativePath, in: workspace)
        } catch LampWorkspaceFiles.Refusal.workspaceUnreadable {
            throw PreparationError.outputMoved
        } catch {
            throw PreparationError.notInWorkspace(relativePath)
        }
        defer { close(file) }
        let pathExtension = (relativePath as NSString).pathExtension
        let copyName = pathExtension.isEmpty ? "source" : "source.\(pathExtension)"
        let scratchHandle = open(scratch.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard scratchHandle >= 0 else { throw PreparationError.couldNotSave("Lamp's working folder could not be opened.") }
        defer { close(scratchHandle) }
        do {
            try LampWorkspaceFiles.copy(file, to: copyName, in: scratchHandle)
        } catch LampWorkspaceFiles.Refusal.noRoom {
            throw PreparationError.couldNotSave("there is not room on this Mac for a working copy of it.")
        } catch let LampWorkspaceFiles.Refusal.writeFailed(reason) {
            throw PreparationError.couldNotSave(reason)
        }
        return scratch.appendingPathComponent(copyName)
    }

    /// The frames in the folder at `relativePath`, reached from the
    /// workspace as a file is, each cloned or copied into `scratch` in
    /// order, with their names as written. The folder must hold one run of
    /// numbered pictures and nothing else but hidden files: `name0001.png`
    /// to `name0240.png`, the digits counting up by one from wherever they
    /// start, so a frame left out or written twice is said, not skipped.
    nonisolated static func snapshotFrames(_ relativePath: String, from workspace: Int32, into scratch: URL) throws -> (urls: [URL], names: [String]) {
        let folder: Int32
        do {
            folder = try LampWorkspaceFiles.openPlainFolder(relativePath, in: workspace)
        } catch LampWorkspaceFiles.Refusal.workspaceUnreadable {
            throw PreparationError.outputMoved
        } catch {
            throw PreparationError.notInWorkspace(relativePath)
        }
        defer { close(folder) }
        let names = try LampWorkspaceFiles.names(in: folder)
        // name, number, extension
        var found: [(prefix: String, number: Int, digits: Int, ext: String, name: String)] = []
        var strays: [String] = []
        for name in names where !name.hasPrefix(".") {
            let ext = (name as NSString).pathExtension
            let base = (name as NSString).deletingPathExtension
            let digits = base.reversed().prefix { $0.isASCII && $0.isNumber }.count
            guard frameExtensions.contains(ext.lowercased()), digits > 0, digits <= 9,
                  let number = Int(base.suffix(digits))
            else {
                strays.append(name)
                continue
            }
            found.append((String(base.dropLast(digits)), number, digits, ext.lowercased(), name))
        }
        let runs = Set(found.map { "\($0.prefix)\u{0}\($0.ext)" })
        guard strays.isEmpty, runs.count <= 1 else {
            let shown = (strays + (runs.count > 1 ? found.map(\.name) : [])).sorted().prefix(3).joined(separator: ", ")
            throw PreparationError.frames(
                "\(relativePath) must hold one run of numbered frames (such as frame0001.png, frame0002.png, …) and nothing else; it also holds \(shown)."
            )
        }
        guard found.count >= 2 else {
            throw PreparationError.frames("\(relativePath) holds \(found.count) numbered frame\(found.count == 1 ? "" : "s"); a video needs at least two.")
        }
        guard found.count <= largestFrameCount else {
            throw PreparationError.frames("\(relativePath) holds \(found.count) frames, more than Lamp's \(largestFrameCount).")
        }
        found.sort { $0.number < $1.number }
        for (step, frame) in found.enumerated() {
            let expected = found[0].number + step
            guard frame.number == expected else {
                if frame.number < expected {
                    throw PreparationError.frames("Frame \(frame.number) is in \(relativePath) twice (\(found[step - 1].name) and \(frame.name)).")
                }
                throw PreparationError.frames("Frame \(expected) is missing from \(relativePath): the frames go from \(found[0].number) to \(found[found.count - 1].number) with no gaps.")
            }
        }
        let into = scratch.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        let intoHandle = open(into.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard intoHandle >= 0 else { throw PreparationError.couldNotSave("Lamp's working folder could not be opened.") }
        defer { close(intoHandle) }
        var urls: [URL] = []
        for (index, frame) in found.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            let file = openat(folder, frame.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            var status = stat()
            guard file >= 0 else { throw PreparationError.notInWorkspace("\(relativePath)/\(frame.name)") }
            defer { close(file) }
            guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
                throw PreparationError.notInWorkspace("\(relativePath)/\(frame.name)")
            }
            let copyName = String(format: "%06d.%@", index, frame.ext)
            do {
                try LampWorkspaceFiles.copy(file, to: copyName, in: intoHandle)
            } catch LampWorkspaceFiles.Refusal.noRoom {
                throw PreparationError.couldNotSave("there is not room on this Mac for a working copy of the frames.")
            } catch let LampWorkspaceFiles.Refusal.writeFailed(reason) {
                throw PreparationError.couldNotSave(reason)
            }
            urls.append(into.appendingPathComponent(copyName))
        }
        return (urls, found.map(\.name))
    }

    nonisolated private static func snapshotFramesAway(_ relativePath: String, from workspace: Int32, into scratch: URL) async throws -> (urls: [URL], names: [String]) {
        try snapshotFrames(relativePath, from: workspace, into: scratch)
    }

    /// `snapshot`, run off the main actor in the caller's task.
    nonisolated private static func snapshotAway(_ relativePath: String, from workspace: Int32, into scratch: URL) async throws -> URL {
        try snapshot(relativePath, from: workspace, into: scratch)
    }

    /// The workspace's `Assets`, made if missing, and opened as a folder
    /// that is not a link.
    nonisolated private static func openAssets(in workspace: Int32) throws -> Int32 {
        if mkdirat(workspace, assetsFolder, 0o755) != 0, errno != EEXIST { throw PreparationError.outputMoved }
        let handle = openat(workspace, assetsFolder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard handle >= 0 else { throw PreparationError.outputMoved }
        return handle
    }

    /// That `assets` is still the workspace's `Assets`, and not a link.
    nonisolated private static func confirmAssets(_ assets: Int32, in workspace: Int32) throws {
        var held = stat(), named = stat()
        guard fstat(assets, &held) == 0, fstatat(workspace, assetsFolder, &named, AT_SYMLINK_NOFOLLOW) == 0,
              held.st_dev == named.st_dev, held.st_ino == named.st_ino
        else { throw PreparationError.outputMoved }
    }

    /// The path the file system gives an open folder, for saying where
    /// things were written.
    nonisolated private static func path(of handle: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(handle, F_GETPATH, &buffer) == 0 else { return nil }
        return String(cString: buffer)
    }

    /// Whether a loop's last frame is its first again: nearly the same
    /// picture, and much nearer than the step before it, so a slow or still
    /// loop is not taken for one, nor a real jump after a sharp last step.
    /// A loop holding its first picture over several last frames is not
    /// caught: its last step is nothing.
    nonisolated static func repeatsFirstFrame(seam: Double, lastStep: Double) -> Bool {
        lastStep > 0.001 && seam < 0.01 && seam < lastStep * 0.2
    }

    /// When the last frame of `asset` is shown, from its own samples: the
    /// latest sample time less the earliest, since the samples are timed on
    /// the track's own line, which starts later than the video does where
    /// frames are reordered (by two frames, for H.264 with B-frames).
    static func lastFrameTime(of asset: AVURLAsset) async throws -> CMTime? {
        try await finalFrameTimes(of: asset)?.last
    }

    /// The picture track `asset` shows: its first that is switched on and
    /// plays, as AVFoundation draws a movie and the encoder reads one. A
    /// track switched off is never seen, so its frames and times count for
    /// nothing.
    static func shownPictures(of asset: AVURLAsset) async throws -> AVAssetTrack? {
        for track in try await asset.loadTracks(withMediaType: .video) {
            if try await track.load(.isEnabled), try await track.load(.isPlayable) { return track }
        }
        return nil
    }

    /// When the last two frames of `asset` are shown, from its own samples,
    /// as `lastFrameTime` finds the last.
    static func finalFrameTimes(of asset: AVURLAsset) async throws -> (beforeLast: CMTime?, last: CMTime)? {
        guard let track = try await shownPictures(of: asset) else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { return nil }
        var first: CMTime?
        var last: CMTime?
        var beforeLast: CMTime?
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            guard time.isValid else { continue }
            if first.map({ time < $0 }) ?? true { first = time }
            if last.map({ time > $0 }) ?? true {
                beforeLast = last
                last = time
            } else if time != last, beforeLast.map({ time > $0 }) ?? true {
                beforeLast = time
            }
        }
        guard let first, let last else { return nil }
        return (beforeLast.map { CMTimeSubtract($0, first) }, CMTimeSubtract(last, first))
    }

    /// `image` as a JPEG, its longer side at most `largestSide` and never
    /// made larger than it is.
    private static func jpeg(_ image: CGImage, largestSide: Int, quality: Double) throws -> Data {
        let scale = min(1, Double(largestSide) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw CocoaError(.fileWriteUnknown) }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: quality])
        else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    /// How far apart two pictures are, 0 to 1: the mean difference of their
    /// colours, each drawn 32 pixels across.
    nonisolated static func difference(between a: CGImage, and b: CGImage) -> Double {
        let width = 32, height = 18
        func pixels(_ image: CGImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                )
                context?.interpolationQuality = .medium
                context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return bytes
        }
        let left = pixels(a), right = pixels(b)
        var total = 0
        var count = 0
        for index in stride(from: 0, to: left.count, by: 4) {
            for channel in 0..<3 {
                total += abs(Int(left[index + channel]) - Int(right[index + channel]))
                count += 1
            }
        }
        return Double(total) / Double(count * 255)
    }
}

/// Files in a writing's workspace, reached as Lamp reaches them for an agent:
/// from the workspace one folder at a time, the path split on the slash
/// scalar as the kernel splits it and refused with a NUL in it, each folder
/// opened without following a link, the file itself without waiting (a pipe
/// would never answer), and taken only if it is a plain file. What Lamp
/// returns from a file it reached this way can carry nothing from outside the
/// workspace (`decisions/0026`).
public enum LampWorkspaceFiles {
    public enum Refusal: Error, Equatable {
        /// Not a plain file reached by plain folder steps.
        case notReachable
        case workspaceUnreadable
        case noRoom
        case writeFailed(String)
    }

    /// A relative path's parts, split on the slash scalar as the kernel
    /// splits it, refused with a NUL, a leading slash, an empty part, `.` or
    /// `..`.
    nonisolated static func parts(of relativePath: String) throws -> [String] {
        let scalars = relativePath.unicodeScalars
        let parts = scalars.split(separator: "/", omittingEmptySubsequences: false)
            .map { String(String.UnicodeScalarView($0)) }
        guard !scalars.contains("\0"), scalars.first != "/", !parts.isEmpty,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else { throw Refusal.notReachable }
        return parts
    }

    /// The folder a deck file at `deckPath` in the workspace stands in, `""`
    /// for the workspace's top, split on the slash scalar as `parts` splits
    /// a path. The files a deck names are found beside it: so the deck
    /// format says, and so Lamp's library, Slide Studio, the phone, the
    /// skill's validator and `lamp-mcp --render-deck` find them.
    nonisolated public static func folder(ofDeckAt deckPath: String) -> String {
        guard let slash = deckPath.unicodeScalars.lastIndex(of: "/") else { return "" }
        return String(String.UnicodeScalarView(deckPath.unicodeScalars[..<slash]))
    }

    /// `named`, a path a deck names, as a path in the workspace for a deck
    /// standing in `folder` (`folder(ofDeckAt:)`).
    nonisolated public static func path(_ named: String, besideDeckIn folder: String) -> String {
        folder.isEmpty ? named : folder + "/" + named
    }

    /// The folder at `relativePath` under the open folder `workspace`, each
    /// step a folder opened without following a link. The caller closes it.
    nonisolated public static func openPlainFolder(_ relativePath: String, in workspace: Int32) throws -> Int32 {
        let parts = try parts(of: relativePath)
        var folder = dup(workspace)
        guard folder >= 0 else { throw Refusal.workspaceUnreadable }
        for part in parts {
            let next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(folder)
            guard next >= 0 else { throw Refusal.notReachable }
            folder = next
        }
        return folder
    }

    /// The names in an open folder, `.` and `..` left out.
    nonisolated public static func names(in folder: Int32) throws -> [String] {
        let listing = dup(folder)
        guard listing >= 0, let directory = fdopendir(listing) else {
            if listing >= 0 { close(listing) }
            throw Refusal.notReachable
        }
        defer { closedir(directory) }
        rewinddir(directory)
        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// The plain file at `relativePath` under the open folder `workspace`,
    /// open for reading. The caller closes it.
    nonisolated public static func openPlainFile(_ relativePath: String, in workspace: Int32) throws -> Int32 {
        let parts = try parts(of: relativePath)
        var folder = dup(workspace)
        guard folder >= 0 else { throw Refusal.workspaceUnreadable }
        defer { close(folder) }
        for part in parts.dropLast() {
            let next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw Refusal.notReachable }
            close(folder)
            folder = next
        }
        let file = openat(folder, parts[parts.count - 1], O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw Refusal.notReachable }
        var status = stat()
        guard fstat(file, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG else {
            close(file)
            throw Refusal.notReachable
        }
        return file
    }

    /// Why `openSoleFile` refused a file.
    public enum SoleRefusal: Error, Equatable {
        /// Not a plain file reached by plain folder steps.
        case notReachable
        case unreadable
        /// A file with another name too, which may be outside the folder.
        case hardLink(links: Int)
        /// Its name led to another file, or to none, by the time it was
        /// looked at again.
        case changed
    }

    /// The plain file at `relativePath` under the open folder `root`, open
    /// for reading, reached as `openPlainFile` reaches one, and taken only
    /// with one name (record 0102). A file with a second name is refused,
    /// since a hard link can make a file outside the folder look like one
    /// in it; and its name is looked at again in the folder holding it,
    /// without following it, to be this very file with this one name, since
    /// a second name removed, or the name replaced, between the open and the
    /// check would leave the descriptor one name, and that name outside. Read
    /// it through the descriptor returned, and close it. `afterOpening`
    /// runs between the open and the second look, for tests.
    nonisolated public static func openSoleFile(
        _ relativePath: String, in root: Int32, afterOpening: (() -> Void)? = nil
    ) throws(SoleRefusal) -> (file: Int32, status: stat) {
        guard let parts = try? parts(of: relativePath) else { throw .notReachable }
        let folder: Int32
        if parts.count == 1 {
            folder = dup(root)
        } else if let opened = try? openPlainFolder(parts.dropLast().joined(separator: "/"), in: root) {
            folder = opened
        } else {
            throw .notReachable
        }
        guard folder >= 0 else { throw .notReachable }
        defer { close(folder) }
        let name = parts[parts.count - 1]
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw .notReachable }
        var handedOver = false
        defer { if !handedOver { close(file) } }
        var status = stat()
        guard fstat(file, &status) == 0 else { throw .unreadable }
        guard (status.st_mode & S_IFMT) == S_IFREG else { throw .notReachable }
        afterOpening?()
        var named = stat()
        guard fstatat(folder, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_dev == status.st_dev, named.st_ino == status.st_ino
        else { throw .changed }
        // The file as it is now, after the look at its name.
        guard fstat(file, &status) == 0 else { throw .unreadable }
        let links = max(status.st_nlink, named.st_nlink)
        guard links <= 1 else { throw .hardLink(links: Int(links)) }
        handedOver = true
        return (file, status)
    }

    /// The workspace itself, opened afresh, or -1: refused where it has
    /// become a link since the deck was read from it, as the deck's own
    /// file is, so a walk begun here stays in it.
    nonisolated public static func openRoot(_ workspace: URL) -> Int32 {
        open(workspace.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }

    /// Whether `relativePath` is a plain file in `workspace`, reached so.
    nonisolated public static func exists(_ relativePath: String, in workspace: URL) -> Bool {
        let root = openRoot(workspace)
        guard root >= 0 else { return false }
        defer { close(root) }
        guard let file = try? openPlainFile(relativePath, in: root) else { return false }
        close(file)
        return true
    }

    /// The open file `file`, cloned or else copied as `name` into the open
    /// folder `folder`, a piece at a time, stopping if the task is.
    nonisolated public static func copy(_ file: Int32, to name: String, in folder: Int32) throws {
        if fclonefileat(file, folder, name, 0) == 0 { return }
        var status = stat()
        var volume = statfs()
        if fstat(file, &status) == 0, fstatfs(folder, &volume) == 0 {
            let free = Int64(volume.f_bavail) * Int64(volume.f_bsize)
            guard free > Int64(status.st_size) + 1_000_000_000 else { throw Refusal.noRoom }
        }
        let output = openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw Refusal.writeFailed(String(cString: strerror(errno))) }
        defer { close(output) }
        // A copy that stops part way is taken away, not left to look whole.
        var finished = false
        defer { if !finished { unlinkat(folder, name, 0) } }
        var buffer = [UInt8](repeating: 0, count: 4 * 1_024 * 1_024)
        while true {
            if Task.isCancelled { throw CancellationError() }
            let count = buffer.withUnsafeMutableBytes { read(file, $0.baseAddress, $0.count) }
            if count == 0 { break }
            guard count > 0 else { throw Refusal.writeFailed(String(cString: strerror(errno))) }
            var sent = 0
            while sent < count {
                let wrote = buffer.withUnsafeBytes { write(output, $0.baseAddress! + sent, count - sent) }
                guard wrote > 0 else { throw Refusal.writeFailed(String(cString: strerror(errno))) }
                sent += wrote
            }
        }
        finished = true
    }

    /// Puts the files a deck names, from beside it in `workspace`, its folder
    /// there `deckFolder`, at the same paths under `folder`, for a deck
    /// written there to be drawn or checked as if it stood in the workspace.
    /// A picture is cloned or copied; a video or a
    /// clip, which a drawing shows as its still, is only marked as there, by
    /// a file of its size with nothing written in it (sparse), so a range
    /// measured from it (`videoRange.bytes`, record 0072) is still trusted.
    /// A path not reached is left out, and reads as missing.
    nonisolated public static func bringIn(
        pictures: [String], movies: [String], from workspace: URL, besideDeckIn deckFolder: String = "", into folder: URL
    ) {
        let root = openRoot(workspace)
        guard root >= 0 else { return }
        defer { close(root) }
        for (path, keepsContent) in pictures.map({ ($0, true) }) + movies.map({ ($0, false) }) {
            guard LampPresentationDeckValidator.isSafeAssetPath(path),
                  let file = try? openPlainFile(self.path(path, besideDeckIn: deckFolder), in: root) else { continue }
            defer { close(file) }
            let destination = folder.appendingPathComponent(path)
            let parent = destination.deletingLastPathComponent()
            guard (try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)) != nil else { continue }
            let parentHandle = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard parentHandle >= 0 else { continue }
            defer { close(parentHandle) }
            let name = destination.lastPathComponent
            if keepsContent {
                try? copy(file, to: name, in: parentHandle)
            } else {
                let marker = openat(parentHandle, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                if marker >= 0 {
                    var status = stat()
                    if fstat(file, &status) == 0 { _ = ftruncate(marker, status.st_size) }
                    close(marker)
                }
            }
        }
    }

    /// The paths a deck names: pictures, whose content a drawing reads,
    /// a design's still among them (core's `LampPresentationSlide.assetPaths`,
    /// record 0125), and videos and clips, whose presence alone is checked.
    nonisolated public static func paths(in deck: LampPresentationDeck) -> (pictures: [String], movies: [String]) {
        var pictures: [String] = []
        var movies: [String] = []
        for slide in deck.slides {
            for block in slide.blocks where block.kind == .image {
                if let assetPath = block.assetPath { pictures.append(assetPath) }
                if let video = block.video { movies.append(video) }
                if let clip = block.clip?.assetPath { movies.append(clip) }
            }
            if let still = slide.design?.drawnStill { pictures.append(still) }
        }
        return (pictures, movies)
    }
}
