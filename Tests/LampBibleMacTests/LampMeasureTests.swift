import Foundation
import LampCore
import Testing
@testable import LampBibleMac
import LampBibleMacSupport

// The harness compiles only where it can run: Debug, or LAMP_MEASURE.
#if DEBUG || LAMP_MEASURE

/// The measurement harness's parts that don't need the app running: what
/// starts it, what it refuses, the deck it measures on, and that the script
/// launching it names the same measures.
@MainActor
struct LampMeasureTests {
    @Test func anOrdinaryLaunchStartsNothing() {
        #expect(LampMeasure.launch(from: ["/Applications/Lamp Bible.app/Contents/MacOS/Lamp Bible"]) == nil)
        #expect(LampMeasure.launch(from: ["Lamp Bible", "--lamp-measure", "studio-edit"]) == nil)
        #expect(LampMeasure.launch(from: ["Lamp Bible", "--lamp-measure-output", "/tmp/x.jsonl"]) == nil)
        #expect(LampMeasure.launch(from: ["Lamp Bible", "--lamp-measure"]) == nil)
    }

    @Test func aMeasuringLaunchNamesItsMeasureAndFile() {
        let launch = LampMeasure.launch(from: [
            "Lamp Bible", "-sync.provider", "off", "--lamp-measure", "studio-drag",
            "--lamp-measure-output", "/tmp/out.jsonl",
        ])
        #expect(launch == LampMeasure.Launch(measure: "studio-drag", output: URL(fileURLWithPath: "/tmp/out.jsonl")))
    }

    @Test func itMeasuresOnlyInsideTheHomeItWasGiven() throws {
        let files = FileManager.default
        let top = files.temporaryDirectory.appendingPathComponent("measure-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: top) }
        func folder(_ path: String) throws -> URL {
            let url = top.appendingPathComponent(path, isDirectory: true)
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let real = try folder("real").path
        let own = try folder("real/Library/Application Support/Lamp Bible/Library")
        let home = try folder("home").path
        let clone = try folder("home/Library/Application Support/Lamp Bible/Library")
        #expect(LampMeasure.isScratchLibrary(clone, fixedHome: home, realHome: real))
        #expect(LampMeasure.isScratchLibrary(clone, fixedHome: home + "/", realHome: real))
        // No fixed home, or the user's own: the real library.
        #expect(!LampMeasure.isScratchLibrary(clone, fixedHome: nil, realHome: real))
        #expect(!LampMeasure.isScratchLibrary(clone, fixedHome: "", realHome: real))
        #expect(!LampMeasure.isScratchLibrary(own, fixedHome: real, realHome: real))
        #expect(!LampMeasure.isScratchLibrary(own, fixedHome: "/", realHome: real))
        // A library beside the fixed home, sharing its name's start.
        let beside = try folder("home2/Library/Application Support/Lamp Bible/Library")
        #expect(!LampMeasure.isScratchLibrary(beside, fixedHome: home, realHome: real))
        // A link on the way that leads out of the home: refused, however
        // the path reads.
        let support = try folder("linked/Library/Application Support")
        try files.createSymbolicLink(
            at: support.appendingPathComponent("Lamp Bible"),
            withDestinationURL: URL(fileURLWithPath: real).appendingPathComponent("Library/Application Support/Lamp Bible")
        )
        let throughLink = support.appendingPathComponent("Lamp Bible/Library", isDirectory: true)
        #expect(!LampMeasure.isScratchLibrary(throughLink, fixedHome: top.appendingPathComponent("linked").path,
                                              realHome: real))
        // A library that doesn't exist yet can't be checked: refused.
        let missing = top.appendingPathComponent("home/Library/Application Support/Other/Library")
        #expect(!LampMeasure.isScratchLibrary(missing, fixedHome: home, realHome: real))
    }

    @Test func theDeckItMeasuresHoldsAKitDesignAndPassesTheValidator() throws {
        let deck = LampMeasure.deck()
        let slide = try #require(deck.slides.first)
        #expect(slide.design?.page.map(LampDesignRenderer.isKitPage) == true)
        #expect(slide.design?.settings?["columns"] == .number(3))
        let errors = LampPresentationDeckValidator.validate(deck).filter { $0.severity == .error }
        #expect(errors.isEmpty, "\(errors)")
    }

    @Test func theScriptLaunchesEveryMeasureTheAppHasAndNoOther() throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/measure.py")
        let text = try String(contentsOf: script, encoding: .utf8)
        let block = try #require(text.range(of: "MEASURES = [").map { text[$0.upperBound...] })
        let list = block[..<(block.range(of: "\n]")?.lowerBound ?? block.endIndex)]
        let named = list.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: "\"")
            return parts.count >= 2 ? String(parts[1]) : nil
        }
        let names = LampMeasure.measures.map(\.name) + LampMeasure.writingMeasures.map(\.name)
            + LampMeasure.browseMeasures.map(\.name)
        #expect(Set(names).count == names.count)
        // In the script's own order, which runs those that write into the
        // clone after those that must find it as it was.
        #expect(named.sorted() == names.sorted())
    }
}
#endif
