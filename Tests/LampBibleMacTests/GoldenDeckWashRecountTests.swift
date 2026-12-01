import AppKit
import CoreGraphics
import Foundation
import LampCore
import LampPresentationUI
import SwiftUI
import Testing
@testable import LampBibleMacSupport

/// The slide design layer plan's item 5 re-count (record 0111): how many of
/// the golden deck's `auto` frames still need a cover, or are drawn in Lamp's
/// other ink, as stored, once each slide takes the least wash, and with the
/// loop its agents darkened offline put back as it was made.
///
/// It reads the owner's library deck, 3583373A, so it runs only on asking
/// (`LAMP_WASH_RECOUNT=1`) and never in CI. The deck and its files are copied
/// to a folder of the test's own first, and nothing is written to the
/// library. It prints what it counts, prefixed `RECOUNT`, and asserts only
/// what holds of any deck: the solve's answer passes where it was found.
@MainActor
struct GoldenDeckWashRecountTests {
    static let deckID = "3583373A-1A20-58DC-B485-E5B8A941A5ED"
    static let dimmedLoop = "Assets/window-dim-f2f2ffba"
    static let originalLoop = "Assets/window-loop-283e7040"

    static var library: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Lamp Bible/Library/Presentations", isDirectory: true)
    }

    /// One frame a wash should clear that doesn't, on a slide numbered from 1.
    struct Residual: CustomStringConvertible {
        var slide: Int
        var frame: String
        /// The least wash, in hundredths, at which it alone clears, judged;
        /// nil where none up to 1 does.
        var clears: Double?
        /// The contrast its ink keeps, uncovered, over 95% of its frame's
        /// rect at a wash of 0.5, as drawn; the least over a video's washed
        /// range too.
        var atHalf: Double?
        var description: String {
            let clears = clears.map { String(format: "%.2f", $0) } ?? "none"
            let half = atHalf.map { String(format: "%.2f:1 (%@ 3:1)", $0, $0 >= 3 ? "reaches" : "short of") } ?? "-"
            return "slide \(slide) frame \(frame): clears at \(clears); at 0.5 \(half)"
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_WASH_RECOUNT"] == "1"), .timeLimit(.minutes(60)))
    func recountTheGoldenDecksCoveredFrames() async throws {
        let source = Self.library.appendingPathComponent("\(Self.deckID).lampdeck")
        let deck = try LampPresentationDeckStore.decodeUnvalidated(try Data(contentsOf: source))
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-wash-recount-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Copied, never moved: the library is only read.
        let named = Set(deck.slides.flatMap { $0.blocks.flatMap(\.assetPaths) })
            .union(["\(Self.originalLoop).mp4", "\(Self.originalLoop).jpg"])
        for path in named where LampPresentationDeckValidator.isSafeAssetPath(path) {
            let from = Self.library.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            try FileManager.default.copyItem(at: from, to: scratch.appendingPathComponent(path))
        }
        let resolve: (LampPresentationBlock) -> URL? = { block in
            block.assetPath.map { scratch.appendingPathComponent($0) }.flatMap {
                FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
            }
        }

        // 1. As stored.
        let stored = failing(deck, resolve: resolve)
        print("RECOUNT stored: \(stored.count) frames on \(Set(stored.map(\.slide)).count) slides: "
            + stored.map { "\($0.slide)/\($0.frame)" }.joined(separator: " "))

        // 2. Each slide at the least wash it solves for.
        let (solvedDeck, leasts) = await solved(deck, resolve: resolve)
        let solvedFailing = failing(solvedDeck, resolve: resolve)
        print("RECOUNT solved: \(solvedFailing.count) frames; least by slide: "
            + leasts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.map { String(format: "%.2f", $0) } ?? "none")" }
                .joined(separator: " "))
        let residuals = residuals(of: stored, in: deck, resolve: resolve)
        for residual in residuals { print("RECOUNT residual stored \(residual)") }

        // 3. The original loop put back, measured afresh.
        let loopRange = try await LampVideoPreparation.videoRange(of: scratch.appendingPathComponent("\(Self.originalLoop).mp4"))
        print("RECOUNT original loop range: \(loopRange.map { "\($0.low ?? -1)...\($0.high ?? -1), \($0.bytes ?? -1) bytes" } ?? "none")")
        var restored = deck
        var playing: [Int] = []
        for (slideIndex, slide) in deck.slides.enumerated() {
            for (blockIndex, block) in slide.blocks.enumerated() where block.video == "\(Self.dimmedLoop).mp4" {
                restored.slides[slideIndex].blocks[blockIndex].video = "\(Self.originalLoop).mp4"
                restored.slides[slideIndex].blocks[blockIndex].assetPath = "\(Self.originalLoop).jpg"
                restored.slides[slideIndex].blocks[blockIndex].videoRange = loopRange
                playing.append(slideIndex + 1)
            }
        }
        print("RECOUNT original loop on slides \(playing)")
        let restoredStored = failing(restored, resolve: resolve)
        let (restoredSolved, restoredLeasts) = await solved(restored, resolve: resolve)
        let restoredFailing = failing(restoredSolved, resolve: resolve)
        print("RECOUNT loop restored, stored: \(restoredStored.count) frames: "
            + restoredStored.map { "\($0.slide)/\($0.frame)" }.joined(separator: " "))
        print("RECOUNT loop restored, solved: \(restoredFailing.count) frames; least on its slides: "
            + playing.map { "\($0)=\(restoredLeasts[$0].flatMap { $0 }.map { String(format: "%.2f", $0) } ?? "none")" }
                .joined(separator: " "))
        for residual in self.residuals(of: restoredStored.filter { playing.contains($0.slide) }, in: restored, resolve: resolve) {
            print("RECOUNT residual loop \(residual)")
        }

        // What holds of any deck: where a least was found, the slide passes
        // there.
        for (number, least) in leasts {
            guard let least else { continue }
            #expect(LampWashSolve.probe(slide: deck.slides[number - 1], wash: least, deck: deck, assetURL: resolve).passes,
                    "slide \(number) at \(least)")
        }
    }

    /// How long Least takes on the golden deck's slides (record 0111), each
    /// solved three times, the fastest kept: the whole solve, and its scan
    /// washing only the cells under the words against washing every cell.
    /// Measure in Release on a quiet machine (`LAMP_WASH_TIMING=1`).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_WASH_TIMING"] == "1"), .timeLimit(.minutes(60)))
    func timeTheSolveOnTheGoldenDeck() async throws {
        let source = Self.library.appendingPathComponent("\(Self.deckID).lampdeck")
        let deck = try LampPresentationDeckStore.decodeUnvalidated(try Data(contentsOf: source))
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-wash-timing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        for path in Set(deck.slides.flatMap { $0.blocks.flatMap(\.assetPaths) }) where LampPresentationDeckValidator.isSafeAssetPath(path) {
            let from = Self.library.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            try FileManager.default.copyItem(at: from, to: scratch.appendingPathComponent(path))
        }
        let resolve: (LampPresentationBlock) -> URL? = { block in
            block.assetPath.map { scratch.appendingPathComponent($0) }.flatMap {
                FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
            }
        }
        func seconds(_ work: () async -> Void) async -> Double {
            var best = Double.infinity
            for _ in 0..<3 {
                let start = DispatchTime.now().uptimeNanoseconds
                await work()
                best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
            }
            return best
        }
        var rows: [(slide: Int, solve: Double, limited: Double, every: Double, asks: Int)] = []
        for (index, slide) in deck.slides.enumerated() where slide.plan.background != nil {
            let first = LampWashSolve.probe(slide: slide, wash: nil, deck: deck, assetURL: resolve)
            guard let reading = first.reading else { continue }
            let asks = first.asks.filter(\.washable).compactMap(\.ask)
            let theme = first.theme
            let solve = await seconds { _ = await LampWashSolve.solve(slide: slide, deck: deck, assetURL: resolve) }
            let limited = await seconds { _ = reading.passingWashes(asks, theme: theme) }
            let every = await seconds {
                _ = asks.isEmpty ? Array(0...100) : (0...100).filter { hundredths in
                    let washed = reading.backdrop(washed: Double(hundredths) / 100)
                    return asks.allSatisfy { washed.judge($0, theme: theme).uncovered }
                }
            }
            rows.append((index + 1, solve, limited, every, asks.count))
        }
        let solves = rows.map(\.solve).sorted()
        print("TIMING \(rows.count) slides; solve median \(String(format: "%.3f", solves[solves.count / 2]))s, "
            + "max \(String(format: "%.3f", solves.last ?? 0))s")
        for row in rows.sorted(by: { $0.solve > $1.solve }).prefix(5) + rows.filter({ $0.slide == 2 || $0.slide == 50 }) {
            print(String(format: "TIMING slide %d (%d asks): solve %.3fs; scan under the words %.3fs, every cell %.3fs",
                         row.slide, row.asks, row.solve, row.limited, row.every))
        }
    }

    /// The `auto` frames without a floor on `deck`'s slides with a picture
    /// behind that still draw a cover or an ink not their own, as drawn.
    private func failing(
        _ deck: LampPresentationDeck, resolve: @escaping (LampPresentationBlock) -> URL?
    ) -> [(slide: Int, frame: String)] {
        deck.slides.enumerated().flatMap { index, slide -> [(slide: Int, frame: String)] in
            guard let background = slide.plan.background else { return [] }
            // As stored: the slide unchanged, not its wash rounded through
            // the writer (Codex, round 2 on item 5).
            _ = background
            return (LampWashSolve.probe(slide: slide, wash: nil, deck: deck, assetURL: resolve).failing ?? ["unreadable"])
                .map { (index + 1, $0) }
        }
    }

    /// `deck` with each slide's picture behind at the least wash it solves
    /// for, where one is found, and those leasts by slide number.
    private func solved(
        _ deck: LampPresentationDeck, resolve: @escaping (LampPresentationBlock) -> URL?
    ) async -> (LampPresentationDeck, [Int: Double?]) {
        var copy = deck
        var leasts: [Int: Double?] = [:]
        for (index, slide) in deck.slides.enumerated() {
            guard let background = slide.plan.background,
                  let blockIndex = slide.blocks.firstIndex(where: { $0.id == background.id }) else { continue }
            let least = await LampWashSolve.solve(slide: slide, deck: deck, assetURL: resolve).least
            leasts[index + 1] = least
            if let least { LampStudioWash.write(least, to: &copy.slides[index].blocks[blockIndex]) }
        }
        return (copy, leasts)
    }

    /// Each of `frames`, with the least wash at which it alone clears, read
    /// in twentieths, and the contrast it keeps at a wash of 0.5; listed
    /// where that least is above 0.5 or none.
    private func residuals(
        of frames: [(slide: Int, frame: String)], in deck: LampPresentationDeck,
        resolve: @escaping (LampPresentationBlock) -> URL?
    ) -> [Residual] {
        var found: [Residual] = []
        for number in Set(frames.map(\.slide)).sorted() {
            let slide = deck.slides[number - 1]
            let names = frames.filter { $0.slide == number }.map(\.frame)
            // Each frame alone, judged at every hundredth.
            let drawn = LampWashSolve.probe(slide: slide, wash: nil, deck: deck, assetURL: resolve)
            var clears: [String: Double] = [:]
            if let reading = drawn.reading {
                for name in names {
                    guard let ask = drawn.asks.first(where: { $0.name == name })?.ask else { continue }
                    clears[name] = LampWashSolve.scan([ask], over: reading, theme: drawn.theme).first.map { Double($0) / 100 }
                }
            }
            for name in names where (clears[name] ?? 2) > 0.5 {
                found.append(.init(
                    slide: number, frame: name, clears: clears[name],
                    atHalf: contrastAtHalf(frame: name, on: slide, in: deck, resolve: resolve)
                ))
            }
        }
        return found
    }

    /// The contrast frame `name`'s ink keeps over 95% of its rect on
    /// `slide` drawn without its words at a wash of 0.5, as the judge's
    /// coverage rule reads it; for a picture that plays a measured video,
    /// the least of that and its washed range's.
    private func contrastAtHalf(
        frame name: String, on slide: LampPresentationSlide, in deck: LampPresentationDeck,
        resolve: @escaping (LampPresentationBlock) -> URL?
    ) -> Double? {
        let theme = slide.readingTheme(over: deck.theme)
        guard let placed = slide.composedPlan?.frames.first(where: { $0.id == name }),
              let rect = placed.frame.unitRect,
              let background = slide.plan.background,
              let ink = LampPresentationColor(hex: theme.frameColor(placed.frame.ink) ?? theme.foregroundColor),
              let ground = LampPresentationColor(hex: theme.backgroundColor) else { return nil }
        var picture = background
        LampStudioWash.write(0.5, to: &picture)
        let bare = LampPresentationSlide(layout: slide.layout, blocks: [picture])
        let width = deck.aspectRatio == .widescreen ? 1_600 : 1_200
        let renderer = ImageRenderer(
            content: LampPresentationSlideCanvas(slide: bare, style: .init(deck: deck), assetURL: resolve)
                .frame(width: CGFloat(width), height: 900)
        )
        renderer.scale = 1
        guard let image = renderer.cgImage else { return nil }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let context = CGContext(
            data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var ratios: [Double] = []
        let minX = max(Int(rect.minX * Double(image.width)), 0), maxX = min(Int(rect.maxX * Double(image.width)), image.width)
        let minY = max(Int(rect.minY * Double(image.height)), 0), maxY = min(Int(rect.maxY * Double(image.height)), image.height)
        for y in stride(from: minY, to: maxY, by: 2) {
            for x in stride(from: minX, to: maxX, by: 2) {
                let offset = (y * image.width + x) * 4
                let color = LampPresentationColor(
                    red: Double(bytes[offset]) / 255, green: Double(bytes[offset + 1]) / 255, blue: Double(bytes[offset + 2]) / 255
                )
                ratios.append(LampPresentationColor.contrast(ink, color))
            }
        }
        ratios.sort()
        guard !ratios.isEmpty else { return nil }
        var contrast = ratios[min(Int(Double(ratios.count) * (1 - LampPresentationBackdrop.coverage)), ratios.count - 1)]
        // A video's frames, by its washed range: the still alone isn't them.
        if case .range(let greys)? = background.movingTones(
            locate: resolve, exists: { FileManager.default.fileExists(atPath: $0.path) },
            size: { url in (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) }
        ) {
            let washed = LampPresentationBackdrop.uniform(ground).washed(toward: ground, by: 0.5).greys(in: .range(greys))
            for cell in washed {
                contrast = min(contrast, LampPresentationColor.contrast(ink, cell.darkest), LampPresentationColor.contrast(ink, cell.lightest))
            }
        }
        return contrast
    }
}
