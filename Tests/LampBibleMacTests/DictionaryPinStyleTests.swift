import Foundation
import Testing

struct DictionaryPinStyleTests {
    @Test func dictionaryPinIsSmallAndSecondary() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/LampBibleMac/Library/DictionariesView.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let body = try #require(source.range(of: "private struct DictionaryBody: View"))
        let start = try #require(source[body.upperBound...].range(of: "PinBesideReaderButton("))
        let end = try #require(source[start.upperBound...].firstIndex(of: "}"))
        let pin = source[start.lowerBound..<end]
        #expect(pin.contains("alignment: .trailing"))
        #expect(pin.contains(".buttonStyle(.lampSecondary)"))
        #expect(pin.contains(".controlSize(.small)"))
        #expect(!pin.contains(".lampProminent"))
    }
}
