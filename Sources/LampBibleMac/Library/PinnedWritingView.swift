import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampModuleKit
import SwiftUI

extension LampPinnedItem {
    static func writing(moduleID: String, id: String, title: String) -> Self {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(kind: .writing, moduleID: moduleID, key: id, title: name.isEmpty ? "Untitled" : name)
    }

    func writingRoute(in writings: [LampDevotional]) -> LibraryRoute? {
        writing(in: writings).map { .writing($0.id, module: LampExactID($0.moduleID)) }
    }

    func writing(in writings: [LampDevotional]) -> LampDevotional? {
        guard kind == .writing else { return nil }
        return writings.first { LampExactID.same($0.id, key) && LampExactID.same($0.moduleID, moduleID) }
    }
}

extension LampDevotional {
    var writingPin: LampPinnedItem { .writing(moduleID: moduleID, id: id, title: title) }

    /// The library's saved text, including while a window owns the editable page.
    @MainActor
    func readingPage(
        root: URL, size: Double, typeface: ProseTypeface, text: String, isVisible: Bool,
        pinScroll: ReaderScrollMemory.WritingPin? = nil,
        ready: @escaping (TipTapEditorCoordinator) -> Void = { _ in }
    ) -> TipTapEditorView {
        TipTapEditorView(
            markdownContent: .constant(text), fontSize: size, mediaScopeID: id,
            libraryRootURL: root, isVisible: isVisible, mediaReferences: mediaReferences,
            viewMode: .read, footnoteClicks: .popover, proseTypeface: typeface,
            pinScroll: pinScroll, onCoordinatorReady: ready
        )
    }
}

struct PinnedWritingView: View {
    let item: LampPinnedItem
    @Environment(StudyPaneState.self) private var pane
    @EnvironmentObject private var model: LibraryModel
    @State private var finishedInitialRead = false
    @AppStorage("devotional.fontSize") private var fontSize = LampTextScale.writingReadingText.defaultValue
    @AppStorage("devotional.typeface") private var typeface = ProseTypeface.readerDefault

    var body: some View {
        if let writing = item.writing(in: model.devotionals) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Writing · Read Only", systemImage: LampLibraryPlace.writing.systemImage)
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(writing.writingPin.title)
                        .font(.system(size: 24, weight: .bold, design: typeface.design))
                        .lineLimit(3)
                    if let subtitle = writing.subtitle, !subtitle.isEmpty {
                        Text(subtitle).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(StudyPaneMetrics.contentInset)
                Divider()
                let text = writing.displayMarkdown
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("This writing has no text yet.").foregroundStyle(.secondary).studyPaneState()
                } else if pane.showsPinnedWriting {
                    writing.readingPage(
                        root: model.library.rootURL, size: fontSize, typeface: typeface,
                        text: text, isVisible: true,
                        pinScroll: pane.scrollMemory.writingPin(passage: item.writingPassage)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else if model.devotionalsRevision == 0 && !finishedInitialRead {
            // Tabs can reopen before the library publishes its writings.
            ProgressView().studyPaneState().task {
                await model.restOfTheLibraryRead?.value
                if !Task.isCancelled { finishedInitialRead = true }
            }
        } else {
            UnavailablePin(item: item)
        }
    }
}
