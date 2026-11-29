import AppKit
// Xcode compiles the support sources straight into the app target, where there
// is no module of that name to import; the package builds it as one.
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import SwiftUI

/// What an agent actually said, rendered rather than printed.
///
/// A provider replies in Markdown — fenced code, lists, tables, emphasis — and
/// a chat bubble that holds a plain `String` shows the characters instead of
/// the writing. This shares the parser the devotional reader uses, so a heading
/// here and a heading there are the same heading; only the presentation differs,
/// because prose on a page and a reply in a bubble want different typography.
///
/// The prose between code blocks is one text view, so a selection can run from
/// one paragraph, list or table into the next. Code keeps its own panel.
struct AgentMarkdownMessageView: View {
    let markdown: String
    @Environment(\.writingChatDocuments) private var documents
    @Environment(\.writingChatPlaceOpener) private var opener

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(AgentProseText.segments(of: markdown).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .prose(let blocks):
                    SelectableProseView(blocks: blocks, documents: documents, opener: opener)
                case .code(let language, let code):
                    CodeBlockView(language: language, code: code)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Prose shown in an AppKit text view, which — unlike separate SwiftUI texts —
/// selects across everything it holds.
private struct SelectableProseView: NSViewRepresentable {
    let blocks: [LampProseBlock]
    /// In a writing's chat, its documents: links to them are drawn as the
    /// writer knows them and open in the editor.
    let documents: WritingChatDocuments?
    let opener: WritingChatPlaceOpener?

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// A reply is read at length, so it is set a point above the system's
    /// 13 with a little leading, as Claude and ChatGPT set theirs: at 13 and
    /// solid, a long answer in a narrow pane read as a wall of small print.
    private static let style: AgentProseText.Style = {
        var style = AgentProseText.Style()
        style.fontSize = 14
        style.lineSpacing = 3
        style.blockSpacing = 12
        style.listItemSpacing = 6
        return style
    }()

    func makeNSView(context: Context) -> NSTextView {
        // TextKit 1: quotes and tables are text blocks, which TextKit 2 doesn't draw.
        let textView = ProseTextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        textView.delegate = context.coordinator
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return textView
    }

    func updateNSView(_ textView: NSTextView, context: Context) {
        context.coordinator.openURL = context.environment.openURL
        context.coordinator.opener = opener
        guard context.coordinator.blocks != blocks || context.coordinator.documents != documents else { return }
        context.coordinator.blocks = blocks
        context.coordinator.documents = documents
        let text = AgentProseText.attributedString(for: blocks, style: Self.style)
        textView.textStorage?.setAttributedString(
            documents?.relabel(text, bodyFont: .systemFont(ofSize: Self.style.fontSize)) ?? text
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView textView: NSTextView, context: Context) -> CGSize? {
        guard let container = textView.textContainer,
              let layoutManager = textView.layoutManager
        else { return nil }
        // Without a width on offer, the reply's own limit.
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 640
        // Measuring lays the text out at the width on offer; afterwards it goes
        // back to the view's own width, which may not change to match.
        defer {
            if textView.frame.width > 0 {
                container.containerSize = NSSize(width: textView.frame.width, height: .greatestFiniteMagnitude)
            }
        }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        return CGSize(
            width: proposal.width == nil ? ceil(used.width) : width,
            height: ceil(used.height)
        )
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        /// Where a linked picture or video is cloned to be opened; see
        /// `AgentChatFileLink`.
        static let openedLinks = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Lamp Bible", isDirectory: true)
            .appendingPathComponent("Opened Links", isDirectory: true)

        var blocks: [LampProseBlock]?
        var openURL: OpenURLAction?
        var documents: WritingChatDocuments?
        var opener: WritingChatPlaceOpener?

        /// Links open as they did when replies were SwiftUI text, through the
        /// app's handler, so Lamp's own links stay in Lamp.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            // One of this writing's own documents: its tab, and the place in
            // it. Decided by the link's path alone; nothing is opened outside
            // Lamp. The label's words, as drawn, are what is looked for, unless
            // they are ¶ or the document's name with a line to go by: those are
            // Lamp's words, not the passage's, and the cited line decides.
            if let documents, let opener, let place = documents.place(linkedBy: link) {
                var words: String?
                if let storage = textView.textStorage, charIndex < storage.length {
                    var range = NSRange()
                    // The whole link: a style inside it splits a plain effective range.
                    _ = storage.attribute(.link, at: charIndex, longestEffectiveRange: &range,
                                          in: NSRange(location: 0, length: storage.length))
                    let label = (storage.string as NSString).substring(with: range)
                    // The tab's name is the passage's words only where there is
                    // no line to go by: a heading that reads "Outline".
                    let isLampsName = label == LampWritingChatLink.placeMark
                        || (label == documents.tabs[place.relativePath] && place.lines != nil)
                    if !isLampsName { words = label }
                }
                opener.open?(place, words)
                return true
            }
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            guard let url else { return false }
            // A file, by the checked route; see `AgentChatFileLink`. Known by
            // its link alone here; every look at the disk is off the main
            // thread, where a file on a slow disk or not yet downloaded
            // would otherwise hold the window.
            if AgentChatFileLink.namesAFile(url) {
                DispatchQueue.global(qos: .userInitiated).async {
                    // Nil for another computer's file: not looked for here,
                    // and never handed to macOS, which would look here.
                    let file = AgentChatFileLink.file(for: url)
                    let action = file.map { AgentChatFileLink.action(for: $0, cache: Self.openedLinks) } ?? .missing
                    DispatchQueue.main.async {
                        switch action {
                        case .open(let copy):
                            // With nothing to view it in, where it is.
                            if !NSWorkspace.shared.open(copy), let file {
                                NSWorkspace.shared.activateFileViewerSelecting([file])
                            }
                        case .reveal(let item):
                            NSWorkspace.shared.activateFileViewerSelecting([item])
                        case .missing:
                            NSSound.beep()
                        }
                    }
                }
                return true
            }
            guard let openURL else { return false }
            openURL(url)
            return true
        }
    }
}

/// Copies a table as rows of tab-separated cells, and without the lines that
/// only space blocks apart. Rich text keeps the table as a table.
private final class ProseTextView: NSTextView {
    /// Copying asks for plain text by its legacy name.
    private static let plainTextTypes: Set<NSPasteboard.PasteboardType> = [
        .string, NSPasteboard.PasteboardType("NSStringPboardType"),
    ]

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard Self.plainTextTypes.contains(type), let textStorage else {
            return super.writeSelection(to: pboard, type: type)
        }
        let text = selectedRanges
            .map { AgentProseText.plainText(of: textStorage, in: $0.rangeValue) }
            .joined(separator: "\n")
        return pboard.setString(text, forType: type)
    }
}
