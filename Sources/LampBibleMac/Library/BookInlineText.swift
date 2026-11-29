import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

struct BookInlineText: View {
    let attributedText: AttributedString
    let footnotes: [BookReaderFootnote]
    let selectFootnote: (BookReaderFootnote) -> Void
    @Environment(\.font) private var font
    @Environment(\.bookLinkActions) private var linkActions
    @StateObject private var pointerTracker = BookInlineTextPointerTracker()
    @State private var previewLink: LampScriptureLink?
    @State private var previewAnchor = CGRect.zero

    var body: some View {
        Text(Self.drawingSmallCaps(attributedText, in: font))
            // References, web links and footnote markers in the text carry no
            // colour of their own, so they are drawn in the tint. Without this
            // they would take the app's accent and read as controls. A run
            // with its own colour, such as a Strong's number, keeps it.
            .tint(.lampLink)
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    pointerTracker.location = location
                case .ended:
                    pointerTracker.location = nil
                }
            }
            .environment(\.openURL, OpenURLAction { url in
                switch BookTextLink(url: url) {
                case .passage(let scripture):
                    preview(scripture)
                    return .handled
                case .footnote(let id):
                    guard let footnote = footnotes.first(where: { $0.id == id }) else { return .systemAction }
                    selectFootnote(footnote)
                    return .handled
                case .note(let place, let scripture):
                    // The note where the app can show it; else the passage,
                    // as a reader that knows no notes opens it.
                    if !linkActions.open(place) { preview(scripture) }
                    return .handled
                case .place(let place, let web):
                    if linkActions.open(place) { return .handled }
                    return web.map { .systemAction($0) } ?? .handled
                case nil:
                    return .systemAction
                }
            })
            .popover(
                item: $previewLink,
                attachmentAnchor: previewAnchor == .zero
                    ? .rect(.bounds)
                    : .rect(.rect(previewAnchor))
            ) { link in
                ScriptureReferencePopover(
                    link: link,
                    contextAmount: .oneVerse
                )
            }
    }

    private func preview(_ scripture: ScriptureAnnotationLink) {
        previewAnchor = pointerTracker.location.map {
            CGRect(x: $0.x - 1, y: $0.y - 1, width: 2, height: 2)
        } ?? .zero
        previewLink = LampScriptureLink(
            startReference: scripture.startReference,
            endReference: scripture.endReference
        )
    }

    /// The text with the book's small capitals drawn as small capitals of
    /// `font`, the font the text is drawn in (`.body` where none is set).
    ///
    /// Here, on the main thread, rather than in the styler: the font is the
    /// reader's, which changes with its text size and typeface, and the
    /// styler runs off the main thread on texts styled once per section.
    /// `smallCaps()` rather than `lowercaseSmallCaps()`, as a book spells the
    /// letters as written, "ORD" in "LORD". A run with a font of its own, a
    /// footnote marker's, keeps it.
    /// SwiftUI's font by name: AppKit's is also `font`, and only one of the
    /// two draws in a `Text`.
    typealias SwiftUIFont = AttributeScopes.SwiftUIAttributes.FontAttribute

    static func drawingSmallCaps(_ text: AttributedString, in font: Font?) -> AttributedString {
        let ranges = text.runs[\.bookSmallCaps].compactMap { isSmallCaps, range in
            isSmallCaps == true ? range : nil
        }
        guard !ranges.isEmpty else { return text }
        var value = text
        let smallCaps = (font ?? .body).smallCaps()
        let runs = ranges.flatMap { range in
            value[range].runs
                .filter { $0[SwiftUIFont.self] == nil }
                .map { ($0.range, $0.inlinePresentationIntent ?? []) }
        }
        for (range, intent) in runs {
            // Emphasis goes on the font itself, so it does not hang on how
            // Text combines a run's font with its presentation intent.
            var runFont = smallCaps
            if intent.contains(.stronglyEmphasized) { runFont = runFont.bold() }
            if intent.contains(.emphasized) { runFont = runFont.italic() }
            value[range][SwiftUIFont.self] = runFont
        }
        return value
    }
}

@MainActor
final class BookInlineTextPointerTracker: ObservableObject {
    var location: CGPoint?
}
