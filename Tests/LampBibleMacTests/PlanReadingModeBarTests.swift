import AppKit
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// The bar over a plan's reading, in readers of every width.
@MainActor
struct PlanReadingModeBarTests {
    /// Beside an open study pane on a small screen the reader is about 300
    /// points wide. The bar stays a bar there.
    @Test(arguments: [280.0, 304, 420, 500, 640, 1_000])
    func theBarStaysLowAndInsideANarrowReader(width: Double) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let temporary = TemporaryDefaults("lamp.planbar.")
        defer {
            temporary.remove()
            try? FileManager.default.removeItem(at: root)
        }
        let model = LibraryModel(
            library: LampLibrary(rootURL: root.appendingPathComponent("Library")), defaults: temporary.defaults,
            agentApplicationSupportURL: root.appendingPathComponent("Support")
        )
        let readings = [18_039_001, 39_001_001, 66_017_001].enumerated().map { index, start in
            LampPlanReading(id: index, startReference: start, endReference: start + 13)
        }
        let mode = PlanReadingMode(
            planID: "companion", planName: "The Bible Companion", day: 363, year: 2026, readings: readings, activeReadingID: 0)
        let bar = PlanReadingModeBar(mode: .constant(mode), showingQuiz: .constant(false), openReading: { _ in })
            .environmentObject(model)
        let size = NSHostingController(rootView: bar).sizeThatFits(in: NSSize(width: width, height: 2_000))
        #expect(size.height > 30 && size.height < 90, "\(size)")
        #expect(size.width <= width, "\(size)")
    }
}
