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

    /// A notice stands in the header's row, wrapping there, with the row's
    /// buttons beside its first line, not on a row of its own below them.
    /// The trailing button is drawn as its symbol: a borderless button is
    /// AppKit's, which `ImageRenderer` shows only as a placeholder.
    @Test func aHeaderNoticeSharesItsRowWithTheButtons() throws {
        let stopped = ChatHeaderNotice(
            id: "stopped",
            text: "That reply was stopped. Claude still has the conversation, so your next message carries on from it.",
            systemImage: "stop.circle"
        )
        let billing = ChatHeaderNotice(
            id: "billing", text: "Codex reports this chat uses an API key (env), so it is billed by the token rather than to your subscription.",
            systemImage: "creditcard", isWarning: true
        )
        var heights: [String: CGFloat] = [:]
        for width in [420.0, 720.0] {
            for (name, notices) in [("one", [stopped]), ("two", [stopped, billing]), ("none", [])] {
                let size = try Self.render("header-\(name)", width: width, ChatHeaderRow(notices: notices, activity: nil) {
                    EmptyView()
                } trailing: {
                    Image(systemName: "checkmark.shield")
                })
                #expect(abs(size.width - width) < 1, "\(size)")
                heights["\(name)-\(Int(width))"] = size.height
            }
        }
        // One line wide, wrapped narrow; and never a second row for the
        // button: no taller than the notice itself needs.
        #expect(heights["one-720"]! < 34, "\(heights)")
        #expect(heights["one-420"]! > heights["one-720"]!, "\(heights)")
        #expect(heights["two-420"]! > heights["one-420"]!, "\(heights)")
        #expect(heights["none-720"]! < 34, "\(heights)")
    }

    /// In a writing, whose own row holds New Chat and Full Access, the
    /// chat's notice stands in that row, wrapping, with the row's buttons
    /// beside its first line; with none, the row is its one height.
    @Test func aWritingsRowSaysTheChatsNoticeBesideItsButtons() throws {
        let stopped = ChatHeaderNotice(
            id: "stopped",
            text: "That reply was stopped. Claude still has the conversation, so your next message carries on from it.",
            systemImage: "stop.circle"
        )
        var heights: [String: CGFloat] = [:]
        for width in [420.0, 720.0] {
            for (name, notices) in [("one", [stopped]), ("none", [])] {
                let size = try Self.render("hosted-header-\(name)", width: width, HostedChatHeaderRow(notices: notices, height: 36) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        Image(systemName: "sparkle").foregroundStyle(.secondary)
                        Text("Claude · Deck draft").font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Label("Connected", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green).lineLimit(1)
                        if notices.isEmpty { Spacer(minLength: 0) }
                    }
                    // As the writing's summary asks, to be pressed anywhere
                    // on the row.
                    .frame(maxHeight: .infinity)
                } trailing: {
                    Image(systemName: "lock.shield")
                    Image(systemName: "square.and.pencil")
                }
                .padding(.horizontal, 12))
                #expect(abs(size.width - width) < 1, "\(size)")
                heights["\(name)-\(Int(width))"] = size.height
            }
        }
        // With none, one height; a notice grows the row only as it wraps.
        #expect(abs(heights["none-720"]! - 36) < 1, "\(heights)")
        #expect(abs(heights["none-420"]! - 36) < 1, "\(heights)")
        #expect(heights["one-420"]! > heights["one-720"]!, "\(heights)")

        // Laid out in a pane of bounded height, the row takes what its
        // content needs, not a share of the pane.
        for width in [420.0, 720.0] {
            let row = HostedChatHeaderRow(notices: [stopped], height: 36) {
                HStack(spacing: 6) {
                    Text("Claude · Deck draft").font(.callout.weight(.medium)).lineLimit(1)
                }
                .frame(maxHeight: .infinity)
            } trailing: {
                Image(systemName: "square.and.pencil")
            }
            let fitted = NSHostingController(rootView: row.padding(.horizontal, 12))
                .sizeThatFits(in: CGSize(width: width, height: 600))
            #expect(fitted.height < 100, "\(width): \(fitted)")
        }
    }

    @Test func aWaitingMessageShowsWhatItsButtonWillDo() throws {
        let messages = [
            AgentChatQueue.Message(text: "Use the blue theme for the title slides, and keep the map on slide four."),
            AgentChatQueue.Message(text: "Then check the verse references."),
        ]
        for width in [320.0, 420.0, 720.0] {
            for way in [AgentChatSteering.Way.steer, .stopAndSend] {
                let size = try Self.render("queue-\(way == .steer ? "steer" : "stop-and-send")", width: width, QueuedMessagesView(
                    messages: messages, isReserved: { $0 == messages[1].id }, edit: { _, _ in }, remove: { _ in },
                    moveUp: { _ in }, way: { _ in way }, sendNow: { _, _ in },
                    taken: [AgentChatQueue.Message(text: "Use the blue theme for the title slides.")]
                ))
                #expect(abs(size.width - width) < 1, "\(size)")
            }
        }
    }
}
