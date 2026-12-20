import AppKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit
import SwiftUI

/// SwiftUI's Font doesn't expose its size on macOS 15.
struct BookTextFont {
    var size: CGFloat
    var weight: Font.Weight = .regular
    var design: Font.Design = .default

    func font(scale: CGFloat = 1) -> Font {
        .system(size: size * scale, weight: weight, design: design)
    }

    /// Media captions and reader notes can override an enclosing book font.
    func resolved(for font: Font?) -> Self {
        switch font {
        case .caption: Self(size: NSFont.preferredFont(forTextStyle: .caption1).pointSize)
        case .callout: Self(size: NSFont.preferredFont(forTextStyle: .callout).pointSize)
        case .body: Self(size: NSFont.preferredFont(forTextStyle: .body).pointSize)
        default: self
        }
    }
}

extension EnvironmentValues {
    @Entry var bookTextFont = BookTextFont(size: NSFont.preferredFont(forTextStyle: .body).pointSize)
}

extension View {
    func bookFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design) -> some View {
        let style = BookTextFont(size: size, weight: weight, design: design)
        return font(style.font()).environment(\.bookTextFont, style)
    }
}

struct BookInlineText: View {
    @Environment(\.bookTextFont) private var bookFont
    let attributedText: AttributedString
    let footnotes: [BookReaderFootnote]
    let selectFootnote: (BookReaderFootnote) -> Void
    @Environment(\.font) private var font
    @Environment(\.bookLinkActions) private var linkActions
    @StateObject private var pointerTracker = BookInlineTextPointerTracker()
    @State private var previewLink: LampScriptureLink?
    @State private var previewAnchor = CGRect.zero

    var body: some View {
        Text(Self.drawingSmallCaps(Self.drawingSuperscripts(attributedText, in: bookFont, font: font), in: font))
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
                Self.follow(
                    url,
                    footnotes: footnotes,
                    actions: linkActions,
                    preview: preview,
                    selectFootnote: selectFootnote,
                    openWeb: { NSWorkspace.shared.open($0) }
                )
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

    /// Opens a link in the text: a passage in its preview, a footnote in
    /// its sheet, a place through `actions`, and anything else as the system
    /// would. Every link but a place tells `actions` it was followed, so a
    /// place still being looked up lands nowhere once another link overtakes
    /// it.
    @MainActor
    static func follow(
        _ url: URL,
        footnotes: [BookReaderFootnote],
        actions: BookLinkActions,
        preview: @escaping @MainActor (ScriptureAnnotationLink) -> Void,
        selectFootnote: (BookReaderFootnote) -> Void,
        openWeb: @escaping @MainActor (URL) -> Void
    ) -> OpenURLAction.Result {
        if actions.opensDictionaryURLs, let place = DictionaryArticlePlace(url: url) {
            actions.open(place.link) {}
            return .handled
        }
        if let fallback = actions.bookURLFallback, let destination = LampApplicationLink(url: url),
           case .book(.some, .some, _) = destination {
            actions.open(destination) { fallback(destination) }
            return .handled
        }
        let link = BookTextLink(url: url)
        if case .place(let place, let web) = link {
            // A see-note citation falls back to its own preview; a link to
            // its web address.
            if let web, case .passage(let scripture)? = BookTextLink(url: web) {
                let previewIt: @MainActor () -> Void = {
                    if let previewPassage = actions.previewPassage { previewPassage(scripture) } else { preview(scripture) }
                }
                if let openCitation = actions.openCitation {
                    openCitation(place, scripture, previewIt)
                } else {
                    actions.open(place, previewIt)
                }
            } else {
                actions.open(place) { if let web { openWeb(web) } }
            }
            return .handled
        }
        actions.followed()
        switch link {
        case .passage(let scripture):
            if let previewPassage = actions.previewPassage {
                previewPassage(scripture)
            } else {
                preview(scripture)
            }
            return .handled
        case .footnote(let id):
            guard let footnote = footnotes.first(where: { $0.id == id }) else { return .systemAction }
            selectFootnote(footnote)
            return .handled
        case .place, nil:
            return .systemAction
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

    static func drawingSuperscripts(_ text: AttributedString, in bookFont: BookTextFont, font: Font? = nil) -> AttributedString {
        let runs = text.runs.filter { $0.bookSuperscript == true && $0[SwiftUIFont.self] == nil }
        guard !runs.isEmpty else { return text }
        let style = bookFont.resolved(for: font)
        var value = text
        for run in runs {
            var font = style.font(scale: 0.68)
            if run.bookSmallCaps == true { font = font.smallCaps() }
            if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true { font = font.bold() }
            if run.inlinePresentationIntent?.contains(.emphasized) == true { font = font.italic() }
            value[run.range][SwiftUIFont.self] = font
            value[run.range].baselineOffset = (style.size * 0.36).rounded()
        }
        return value
    }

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
