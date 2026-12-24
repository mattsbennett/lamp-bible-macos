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

    /// A hand-off note's strip, above the composer, and its row under the
    /// question it went with, drawn in an off-screen window that is never
    /// shown, as they draw on screen: a scroll view is AppKit's, which
    /// `ImageRenderer` would not draw. Each keeps to its width; a long note's
    /// strip scrolls within a bound rather than pushing the composer away.
    /// Left in `LAMP_HAND_OFF_CAPTURES`, or the temporary folder.
    /// Where the hand-off pictures go: `LAMP_HAND_OFF_CAPTURES`, or the
    /// temporary folder.
    static var handOffFolder: URL {
        ProcessInfo.processInfo.environment["LAMP_HAND_OFF_CAPTURES"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? folder
    }

    /// Draws `view` `width` points wide in an off-screen window that is
    /// never shown, transparent and deaf to the mouse, as it draws on
    /// screen (a scroll view or a borderless button is AppKit's, which
    /// `ImageRenderer` would not draw), in both appearances; its size.
    @discardableResult
    static func drawInWindow(_ name: String, width: CGFloat, _ view: some View) throws -> CGSize {
        try FileManager.default.createDirectory(at: handOffFolder, withIntermediateDirectories: true)
        var size = CGSize.zero
        for dark in [false, true] {
            let host = NSHostingView(rootView: view.frame(width: width)
                .background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: 600),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:]))
                .write(to: handOffFolder.appendingPathComponent("\(name)-\(Int(width))-\(dark ? "dark" : "light").png"))
            size = host.bounds.size
        }
        return size
    }

    /// A hand-off note's strip, above the composer, and its row under the
    /// question it went with. Each keeps to its width; a long note's strip
    /// scrolls within a bound rather than pushing the composer away.
    @Test func theHandOffStripAndRowDraw() throws {
        let short = "The writer is tightening the opening. Keep the quotation from Romans 8:28 as it stands, and look again at the third paragraph, which says what the second already said."
        let long = (0..<16).map { "Paragraph \($0 + 1): the writer wants this one read against the passage again, and shortened where it repeats itself." }
            .joined(separator: "\n")
        let from = "the chat of \u{201C}Psalm 23 for Advent\u{201D}"
        for width in [320.0, 420.0] {
            let strip = try Self.drawInWindow("hand-off-strip", width: width,
                                              HandOffNoteStrip(note: .init(text: short, fromWritingFolder: "f"), from: from) {})
            #expect(abs(strip.width - width) < 1 && strip.height > 50, "\(strip)")
            try Self.drawInWindow("hand-off-strip-reader", width: width,
                                  HandOffNoteStrip(note: .init(text: short, fromWritingFolder: nil), from: "a reader chat") {})
            let tall = try Self.drawInWindow("hand-off-strip-long", width: width,
                                             HandOffNoteStrip(note: .init(text: long, fromWritingFolder: "f"), from: from) {})
            #expect(tall.height < 230, "\(tall)")
            let row = try Self.drawInWindow("hand-off-row", width: width, HandOffNoteRow(text: short, from: from))
            #expect(abs(row.width - width) < 1 && row.height > 30, "\(row)")
        }
    }

    /// The writing pane's header on the Terminal while a note waits: the
    /// notice beside the row's summary, one line at 720 points and at most
    /// two at 420, with Show Chat at its end.
    @Test func theTerminalsHandOffNoticeDraws() throws {
        let notice = HandOffTerminalNotice.notice
        for width in [420.0, 720.0] {
            let size = try Self.drawInWindow("hand-off-terminal-header", width: width,
                HostedChatHeaderRow(notices: [notice], height: LampMetrics.paneHeaderHeight) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        Image(systemName: "terminal").foregroundStyle(.secondary)
                        Text("Claude \u{00B7} Psalm 23 for Advent").font(.callout.weight(.medium)).lineLimit(1)
                    }
                } trailing: {
                    Button("Show Chat") {}
                        .buttonStyle(.lampSecondary)
                        .controlSize(.small)
                        .help(HandOffTerminalNotice.showChatHelp(from: "the chat of \u{201C}Psalm 23 for Advent\u{201D}"))
                }
                .padding(.horizontal, 12))
            #expect(abs(size.width - width) < 1, "\(size)")
            // One line at 720; at 420 it may take two, and no more.
            #expect(size.height >= LampMetrics.paneHeaderHeight, "\(size)")
            #expect(size.height < LampMetrics.paneHeaderHeight + (width < 720 ? 12 : 1), "\(size)")
        }
    }

    /// The asking chat's line, with the note it left under it.
    @Test func theOpenWritingLineShowsItsNote() throws {
        for width in [320.0, 420.0] {
            let size = try Self.drawInWindow("hand-off-open-line", width: width, OpenWritingRow(
                writingID: "w", note: "Romans 8 came up: the writer wants the second paragraph to answer it.",
                title: { _ in "Psalm 23 for Advent" }, lists: { _ in true }
            ))
            #expect(abs(size.width - width) < 1 && size.height > 40, "\(size)")
        }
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
                    moveUp: { _ in }, way: { _ in way }, sendNow: { _, _ in }
                ))
                #expect(abs(size.width - width) < 1, "\(size)")
            }
        }
    }
}
