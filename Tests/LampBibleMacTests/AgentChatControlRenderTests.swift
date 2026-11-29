import AppKit
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// The chat's small controls, drawn off screen at a narrow pane's width and a
/// wide one, in both appearances: each must draw, and keep to its width. The
/// pictures are left in the temporary folder (`lamp-chat-renders`) to look at.
/// A borderless toolbar button is drawn by AppKit, which `ImageRenderer`
/// shows only as a placeholder, so it is not drawn here.
@MainActor
struct AgentChatControlRenderTests {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lamp-chat-renders", isDirectory: true)

    /// Draws `view` `width` points wide and returns its size in points.
    @discardableResult
    static func render(_ name: String, width: CGFloat, _ view: some View) throws -> CGSize {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var size = CGSize.zero
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: view
                .frame(width: width)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme))
            renderer.scale = 2
            let image = try #require(renderer.nsImage)
            let drawn = try #require(renderer.cgImage)
            size = CGSize(width: CGFloat(drawn.width) / renderer.scale, height: CGFloat(drawn.height) / renderer.scale)
            let tiff = try #require(image.tiffRepresentation)
            let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent("\(name)-\(Int(width))-\(scheme == .light ? "light" : "dark").png"))
        }
        return size
    }

    @Test func theFullAccessStripAndTurnMarkDraw() throws {
        for width in [320.0, 420.0, 720.0] {
            let strip = try Self.render("full-access-strip", width: width, FullAccessStrip(providerName: "Claude") {})
            #expect(abs(strip.width - width) < 1, "\(strip)")
            // While a reply sent with it runs, Turn Off stops it too.
            try Self.render("full-access-strip-stops", width: width,
                            FullAccessStrip(providerName: "Claude", stopsTheReply: true) {})
            try Self.render("full-access-strip-stopping", width: width,
                            FullAccessStrip(kind: .stopping, providerName: "Claude") {})
            #expect(strip.height > 20 && strip.height < 120)
            let row = try Self.render("full-access-row", width: width, FullAccessTurnRow(providerName: "Claude"))
            #expect(row.height > 10)
        }
    }

    @Test func aWaitingMessageShowsWhatItsButtonWillDo() throws {
        let messages = [
            AgentChatQueue.Message(text: "Use the blue theme for the title slides, and keep the map on slide four."),
            AgentChatQueue.Message(text: "Then check the verse references."),
        ]
        for width in [320.0, 420.0, 720.0] {
            let size = try Self.render("queue-stop-and-send", width: width, QueuedMessagesView(
                messages: messages, isReserved: { $0 == messages[1].id }, edit: { _, _ in }, remove: { _ in },
                moveUp: { _ in }, canSendNow: { _ in true }, sendNow: { _ in }
            ))
            #expect(abs(size.width - width) < 1, "\(size)")
        }
    }
}
