import Foundation
import LampCore
import Testing
@testable import LampBibleMac

struct ModuleInfoFileTests {
    @Test func getInfoOmitsOnlyTheUndatedArchiveTime() {
        func labels(_ name: String, seconds: TimeInterval) -> [String] {
            let file = LampModuleRecord.File(
                url: URL(fileURLWithPath: name), byteCount: 12,
                modifiedAt: Date(timeIntervalSince1970: seconds), sha256: "abc"
            )
            return ModuleInfoWindow.fileRows("File", file).map { $0.0 }
        }

        let dated = ["File path", "File size", "File modified", "File SHA-256"]
        #expect(labels("/study.lamp", seconds: 0) == ["File path", "File size", "File SHA-256"])
        #expect(labels("/study.lamp", seconds: 1_800_000_001) == dated)
        #expect(labels("/study.sqlite", seconds: 0) == dated)
    }
}
