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
    @StateObject private var pointerTracker = BookInlineTextPointerTracker()
    @State private var previewLink: LampScriptureLink?
    @State private var previewAnchor = CGRect.zero

    var body: some View {
        Text(attributedText)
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
                if let scripture = ScriptureAnnotationLink(url: url) {
                    previewAnchor = pointerTracker.location.map {
                        CGRect(x: $0.x - 1, y: $0.y - 1, width: 2, height: 2)
                    } ?? .zero
                    previewLink = LampScriptureLink(
                        startReference: scripture.startReference,
                        endReference: scripture.endReference
                    )
                    return .handled
                }
                if let footnoteID = footnoteID(from: url),
                   let footnote = footnotes.first(where: { $0.id == footnoteID }) {
                    selectFootnote(footnote)
                    return .handled
                }
                return .systemAction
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

    private func footnoteID(from url: URL) -> String? {
        guard url.scheme == "lamp-book", url.host == "footnote",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        return components.queryItems?.first { $0.name == "id" }?.value
    }
}

@MainActor
final class BookInlineTextPointerTracker: ObservableObject {
    var location: CGPoint?
}
