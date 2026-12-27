import AppKit
import AVFoundation
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import os
import SwiftUI
import UniformTypeIdentifiers

struct WritingModuleLine: View {
    let name: String

    var body: some View {
        LabeledContent("Module") { Text(name).multilineTextAlignment(.trailing) }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Identifies which devotional an editor window is for. A `nil` id opens a blank one.
struct DevotionalEditorRequest: Codable, Hashable {
    var devotionalID: String?
    var moduleID: String?
    /// Opens the writing with its agent pane showing: for a writing started
    /// from a reader chat, whose conversation is in that pane.
    var opensAgentPane = false
    /// Tells one new writing from the next: two asked for in turn were the
    /// same request, so the second kept the first's editor and typed into
    /// the draft it had saved. Also distinguishes reopening the original
    /// after this editor has switched to a recovered copy.
    var draftID: UUID?

    init(devotionalID: String? = nil, moduleID: String? = nil, opensAgentPane: Bool = false) {
        self.devotionalID = devotionalID
        self.moduleID = moduleID
        self.opensAgentPane = opensAgentPane
        self.draftID = devotionalID == nil ? UUID() : nil
    }

    init(opening id: String, replacing previous: Self?) {
        self.init(devotionalID: id)
        // A recovered copy still has the request that opened the original.
        if LampExactID.same(previous?.devotionalID, id) { draftID = UUID() }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        moduleID = try container.decodeIfPresent(String.self, forKey: .moduleID)
        devotionalID = try container.decodeIfPresent(String.self, forKey: .devotionalID)
        opensAgentPane = try container.decodeIfPresent(Bool.self, forKey: .opensAgentPane) ?? false
        draftID = try container.decodeIfPresent(UUID.self, forKey: .draftID)
    }

    func draftDestination(in modules: [LampEditableModule]) -> (id: String, name: String) {
        guard let moduleID else { return (LampPersonalModule.writing.id, LampPersonalModule.writing.name) }
        // Preserve the choice even if the module disappeared before load.
        let name = modules.first { LampExactID.same($0.id, moduleID) }?.name
        return (moduleID, name ?? "The writing module")
    }

    /// What an editor for this request is known by: the writing, or the
    /// new draft.
    var editorIdentity: String {
        draftID?.uuidString ?? devotionalID ?? "new"
    }
}

/// A tab in the writing editor's rank, for tracking which one is under the
/// pointer.
private struct HoveredDocumentTab: Hashable {
    let id: String?
}

private enum DevotionalSaveState: Equatable {
    case idle
    case saving
    case saved
    case failed(String)
}

/// A snapshot of one published row and everything needed to open its prose.
struct WritingEditorLoad: Sendable {
    let writing: LampDevotional
    let digest: String?
    let page: TipTapOpening

    nonisolated static func prepare(
        _ writing: LampDevotional, root: URL,
        probe: @Sendable () -> Void = {}
    ) async -> Self {
        probe()
        let media = TipTapEditorCoordinator.MediaSource(
            scopeID: writing.id, scope: .devotional, references: writing.mediaReferences, libraryRootURL: root
        )
        return Self(
            writing: writing, digest: LampAgentRemoteWritingRevision.digest(of: writing),
            page: TipTapOpening(markdown: writing.displayMarkdown, media: media)
        )
    }

    @MainActor static func row(_ id: String, in model: LibraryModel) -> LampDevotional? {
        model.devotionals.first { $0.isEditable && LampExactID.same($0.id, id) }
            ?? model.devotionals.first { LampExactID.same($0.id, id) }
    }

    /// The body and its digest depend on exact bytes. A replacement can
    /// differ only in Unicode spelling, even in the same stored second.
    nonisolated private func matches(_ current: LampDevotional) async -> Bool {
        writing == current && LampExactID.same(writing.moduleID, current.moduleID)
            && LampExactID.same(writing.content, current.content)
            && LampExactID.same(writing.contentJSON, current.contentJSON)
            && LampExactID.same(writing.mediaJSON, current.mediaJSON)
    }

    @MainActor static func open(
        id: String?, in model: LibraryModel, active: () -> Bool,
        beforeApplying: (@MainActor () async -> Void)? = nil,
        apply: (Self?) -> Void
    ) async {
        let opening = id.map { WritingActivity([$0]) }
        defer { withExtendedLifetime(opening) {} }
        var prepared: Self?
        var revision = model.devotionalsRevision
        while !Task.isCancelled && active() {
            guard let id else { return apply(nil) }
            // The outgoing editor can still owe its last read and save.
            if WritingChatTurns.isHeld(id) {
                await WritingChatTurns.waitUntilReleased(id)
                continue
            }
            // Apply in the same turn as the revision and hold checks.
            if let prepared, revision == model.devotionalsRevision {
                return apply(prepared)
            }
            guard let current = row(id, in: model) else { return apply(nil) }
            revision = model.devotionalsRevision
            if let prepared, await prepared.matches(current) { continue }
            guard !Task.isCancelled, active() else { return }
            prepared = await prepare(current, root: model.library.rootURL)
            if let beforeApplying { await beforeApplying() }
        }
    }
}

/// Decodes a writing's media list, and keeps the answer against the JSON it
/// was decoded from.
///
/// A reference type, so the editor can ask it from a computed property: the
/// list is wanted during `body`, which runs on every keystroke, and what it
/// must never do there is parse the JSON again for an answer that changes
/// only when a picture or recording is added.
private final class DevotionalMediaReferenceCache {
    /// Doubly optional on purpose: the outer says whether anything has been
    /// decoded, the inner is the JSON itself, which is nil for a writing with
    /// no media. Without that, a writing with no media decodes on every pass.
    private var decodedFrom: String??
    private var decoded: [LampDevotionalMediaReference] = []

    func seed(_ load: WritingEditorLoad) {
        decodedFrom = .some(load.writing.mediaJSON)
        decoded = load.page.media.references
    }

    func references(for json: String?) -> [LampDevotionalMediaReference] {
        if let decodedFrom, decodedFrom == json { return decoded }
        decodedFrom = .some(json)
        decoded = Self.decode(json)
        return decoded
    }

    private static func decode(_ json: String?) -> [LampDevotionalMediaReference] {
        guard let json else { return [] }
        return (try? JSONDecoder().decode(
            [LampDevotionalMediaReference].self, from: Data(json.utf8)
        )) ?? []
    }
}

/// What the workspace's debounced save watches: each open file's identity and
/// its text as it stands.
///
/// The texts are the same string values the documents hold, so building this
/// copies references. Interpolating the id and the text into one string
/// instead made a fresh copy of every open file's whole text on every body
/// pass — a couple of microseconds each time, but two 70KB files' worth of
/// garbage per pass, and the body is evaluated as the writer types.
private struct WorkspaceEditTrigger: Equatable {
    let ids: [String]
    let texts: [String]
    /// A conflict answered or settled is a reason to save again: the
    /// writer's words were held back while it stood, and nothing else about
    /// the document need change when it goes.
    let conflicts: [Bool]
    let unreadable: [Bool]
}

struct DevotionalWorkspaceEditorDocument: Identifiable, Equatable {
    /// The opening path stays with the page, outstanding reads and tab.
    /// Files and durable records use the current relative path.
    let id: String
    var url: URL
    var relativePath: String
    var text: String
    var persistedText: String
    var selection = NSRange(location: 0, length: 0)
    var externalText: String?
    var wasRemovedExternally = false
    var unreadable = false
    var errorMessage: String?
    /// Whether this file was opened by hand rather than listed automatically.
    /// The listing covers the writing's companions only, so a hand-opened file
    /// is refreshed from its own URL and is not missing when absent from it.
    let isHandOpened: Bool
    /// How many newer versions have come in over it (`TipTapEditorView.arrivals`).
    var arrivals = 0

    init(
        url: URL,
        relativePath: String? = nil,
        text: String,
        persistedText: String,
        isHandOpened: Bool = false
    ) {
        self.url = url
        self.id = relativePath ?? url.lastPathComponent
        self.relativePath = id
        self.text = text
        self.persistedText = persistedText
        self.isHandOpened = isHandOpened
    }

    // A hand-opened file can have any extension. During a look the editor
    // still holds the previous URL, so eligibility belongs to the match.
    var supportsRevisionHistory: Bool {
        isHandOpened || WorkspaceTextFileStore.supportedExtensions.contains(url.pathExtension.lowercased())
    }

    var revisionPath: String? { supportsRevisionHistory ? relativePath : nil }
    var isDirty: Bool { text != persistedText }
    var hasExternalConflict: Bool { externalText != nil || wasRemovedExternally }
}

/// Capture the version the writer is entitled to replace before the
/// workspace owner compares it with the live file.
struct WorkspaceDocumentSave: Sendable {
    enum Intent {
        case edit
        case keepMine(String?)
        case restore(String, replacing: String)
    }

    let text: String
    let expectation: WorkspaceTextFileStore.Expectation
    let kind: DevotionalAgentRevisionKind
    let saver: LampDocumentSaver?

    /// Every intent is something the person asked for, so `saver` is nil
    /// only where there is no library to tell.
    init?(_ intent: Intent, for document: DevotionalWorkspaceEditorDocument, by saver: LampDocumentSaver?) {
        self.saver = saver
        switch intent {
        case .edit:
            guard !document.hasExternalConflict else { return nil }
            text = document.text
            expectation = .text(document.persistedText)
            kind = .userEdit
        case .keepMine(let shown):
            guard document.hasExternalConflict, document.wasRemovedExternally == (shown == nil),
                  WorkspaceObservation.same(document.externalText, shown) else { return nil }
            text = document.text
            expectation = shown.map(WorkspaceTextFileStore.Expectation.text) ?? .absent
            kind = .conflictAnswer
        case .restore(let revision, let shown):
            guard !document.isDirty, !document.hasExternalConflict,
                  document.persistedText == shown, document.text != revision else { return nil }
            text = revision
            expectation = .text(shown)
            kind = .restoration
        }
    }

    @WritingWorkspaceFiles
    static func write(_ request: Self, to url: URL, in workspace: URL) throws -> WorkspaceTextFileStore.Save {
        try WorkspaceTextFileStore.writeOpened(
            request.text, to: url, in: workspace, expecting: request.expectation, savedBy: request.saver
        )
    }

    /// Close, quit and page hand-off need the decision before the editor
    /// can accept another event. Only the synchronous file operation runs
    /// on the owner. It never calls back to the editor or waits for history,
    /// nor for a busy library (`LampDocumentSaver.person(besideWriting:in:)`).
    @MainActor
    func perform(at url: URL, in workspace: URL) throws -> WorkspaceTextFileStore.Save {
        let done = DispatchSemaphore(value: 0)
        let answer = OSAllocatedUnfairLock<Result<WorkspaceTextFileStore.Save, Error>?>(initialState: nil)
        Task.detached(priority: .userInitiated) { @WritingWorkspaceFiles in
            let result = Result { try Self.write(self, to: url, in: workspace) }
            answer.withLock { $0 = result }
            done.signal()
        }
        done.wait()
        return try answer.withLock { $0! }.get()
    }
}

/// What a look at the workspace does with an open document whose file it
/// finds holding `disk`. Apart from the view so a test can run it.
enum WorkspaceDiskChange: Equatable {
    /// The file holds what the document last loaded or saved.
    case none
    /// The file holds what the document holds, so the document is saved now.
    case caughtUp
    /// The writer has unsaved work in the document, so the file's text is
    /// held beside it as a conflict to answer.
    case conflict
    /// The document has nothing unsaved, so it takes the file's text.
    case adopt
    /// The document looks clean, but a page of it may hold typing it has not
    /// reported yet: the page reports only after a pause. Taking the file's
    /// text now would put it over that typing, so the page is read first and
    /// the document looked at again, when it may be a conflict.
    case readPageFirst

    static func of(
        disk: String, persisted: String, text: String, pageMayHoldTyping: Bool
    ) -> WorkspaceDiskChange {
        if disk == persisted { return .none }
        if disk == text { return .caughtUp }
        if text != persisted { return .conflict }
        return pageMayHoldTyping ? .readPageFirst : .adopt
    }
}

/// Whether a document still holding a file's text as a conflict has two
/// versions left to choose between, once a look finds the file unchanged.
/// The writer's words can come to match the file's — typed back, or the
/// same edit made on another device — and then there is nothing to answer,
/// but the flag never went: the document is clean, so no save clears it.
///
/// Not cleared on the words alone while a page may hold typing it has not
/// reported. A conflict is also flagged ahead of that typing
/// (`giveTakenTextToThePage`), so that no save writes it over the file's
/// text unasked; cleared before the typing arrives, nothing would stop one.
/// A removal is not this: its file is gone, and there are no words to match.
enum WorkspaceConflictSettling: Equatable {
    /// Two versions stand, or there was no conflict to settle.
    case keep
    /// The words match, but the page is read first, and the document looked
    /// at again.
    case readPageFirst
    /// The words match, with the page's text in: the conflict goes.
    case clear

    /// `disk` is what the file holds now, which a look that reaches this
    /// has found to be what the document last loaded or saved.
    static func of(
        text: String, externalText: String?, disk: String, pageMayHoldTyping: Bool
    ) -> WorkspaceConflictSettling {
        guard let externalText else { return .keep }
        // The file no longer holds the other version: a save found it, then
        // the file went back to what the document saved. Nothing stands
        // against the writer's words, which save as any edit does.
        if externalText != disk { return .clear }
        guard text == externalText else { return .keep }
        return pageMayHoldTyping ? .readPageFirst : .clear
    }
}

enum WorkspaceConflictAnswer { case useFile, keepMine }

/// What the editor says about a document in conflict with its file, in one
/// place: the bar over the document, the tab's mark and menu, and the status
/// bar all say it alike. The file's other version is not always an
/// assistant's, nor from outside Lamp — a sync pass can bring the writer's
/// own edit from their phone — so it is named by where it is: on disk.
struct WorkspaceConflictWording: Equatable {
    let message: String
    let status: String
    let useFile: String
    let keepMine: String
    let help: String

    static func of(removed: Bool) -> WorkspaceConflictWording {
        removed
            ? WorkspaceConflictWording(
                message: "This file was removed from the workspace.",
                status: "Conflict — this file was removed",
                useFile: "Close Tab",
                keepMine: "Keep It",
                help: "This file was removed from the workspace. Close its tab, or keep it and write it back."
            )
            : WorkspaceConflictWording(
                message: "This file changed on disk while you had unsaved edits.",
                status: "Conflict — this file changed on disk",
                useFile: "Use the File’s Version",
                keepMine: "Keep Mine",
                help: "This file changed on disk while you had unsaved edits. Use the file’s version, or keep yours and write it over the file."
            )
    }
}

/// A document's conflict with its file, said over the document with the two
/// ways to answer it, on the find bar's measures so the two read as one kind
/// of bar. The status bar's note alone, at the window's foot with its buttons
/// at mini size, was easy to miss beside a tab marked in orange.
private struct WorkspaceConflictBar: View {
    let wording: WorkspaceConflictWording
    let useFile: () -> Void
    let keepMine: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(wording.message)
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(wording.useFile, action: useFile)
                .buttonStyle(.lampSecondary)
                .controlSize(.small)
            Button(wording.keepMine, action: keepMine)
                .buttonStyle(.lampSecondary)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .accessibilityElement(children: .contain)
    }
}

private struct DevotionalRevisionHistoryRequest: Identifiable {
    let id = UUID()
    let documentID: String?
    let documentPath: String
    let documentTitle: String
    let shownText: String?
    let revisions: [DevotionalAgentRevision]
}

struct WorkspaceRecoverySheet: View {
    enum Source {
        /// `refusal` says why no document can be made beside the writing now,
        /// and `open` why the one just made was not opened.
        case writing(WorkspaceRecoveryFiles, WritingWorkspaceDocuments, LampDocumentSaver,
                     refusal: () -> String?, open: (WorkspaceNewDocument) -> String?)
        case library(root: URL?, existingWritingIDs: [String])
    }

    /// Makes a document of `copy` beside its writing and opens it. `finish`
    /// is told why not, or nil.
    @discardableResult
    static func save(
        _ copy: DevotionalAgentRevision, named name: String, in source: Source, finish: @escaping (String?) -> Void
    ) -> Task<Void, Never>? {
        guard case .writing(let files, let documents, let saver, let refusal, let open) = source else { return nil }
        if let refused = refusal() {
            finish(refused)
            return nil
        }
        return documents.createFromRecovery(
            copy, named: name, in: files.workspace, savedBy: saver, writes: .shared
        ) { result in
            switch result {
            case .success(let created): finish(open(created))
            case .failure(let error): finish(error.localizedDescription)
            }
        }
    }

    let source: Source
    let queue: WorkspaceRecoveryQueue

    private var inLibrary: Bool {
        if case .library = source { return true }
        return false
    }

    @Environment(\.dismiss) private var dismiss
    @State private var copies: [WorkspaceRecoveryFiles.Entry]?
    @State private var loading = false
    @State private var issues: [String] = []
    @State private var selected: DevotionalAgentRevision?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recovery Copies").font(.title2.bold())
                    Text(inLibrary
                         ? "Edits held in memory and copies of writings no longer in the library."
                         : "Unsaved edits kept on this Mac for this writing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.lampProminent)
            }
            .padding(16)
            Divider()
            if !issues.isEmpty {
                ScrollView {
                    Text(issues.joined(separator: "\n")).font(.caption).textSelection(.enabled)
                }
                .frame(maxHeight: 72)
                .padding(.horizontal, 16)
            }
            if let copies {
                if copies.isEmpty {
                    ContentUnavailableView("No Recovery Copies", systemImage: "clock.arrow.circlepath")
                } else {
                    List(copies) { copy in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(copy.resolvedDocumentPath).font(.headline)
                                Spacer()
                                Text(copy.effectiveDate.formatted(date: .abbreviated, time: .standard))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if inLibrary {
                                Text("Writing ID: \(copy.writingID)").font(.caption).foregroundStyle(.secondary)
                            }
                            if copy.url == nil {
                                Text("Held in memory. Copy this text before quitting.").font(.caption)
                            }
                            Text(copy.preview).font(.callout).lineLimit(3)
                            HStack {
                                Spacer()
                                Button("Copy Text") {
                                    load(copy) { revision in
                                        Self.copyText(revision, issues: &issues)
                                    }
                                }
                                .buttonStyle(.lampSecondary)
                                if !inLibrary {
                                    Button("Save as New Document…") {
                                        load(copy) { selected = $0 }
                                    }
                                    .buttonStyle(.lampProminent)
                                }
                            }
                            .controlSize(.small)
                        }
                        .padding(.vertical, 7)
                    }
                    .listStyle(.inset)
                }
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
        }
        .frame(minWidth: 680, minHeight: 480)
        .disabled(loading)
        .interactiveDismissDisabled(loading)
        .task {
            switch source {
            case .writing(let files, _, _, _, _):
                copies = await queue.copies(for: files) {
                    await files.copies { issues.append($0) }
                }
            case .library(let root, let ids):
                copies = await queue.copies {
                    await WorkspaceRecoveryFiles.orphanedCopies(
                        under: root, existingWritingIDs: ids
                    ) { issues.append($0) }
                }
            }
        }
        .sheet(item: $selected) { copy in
            WorkspaceRecoverySaveSheet(copy: copy, source: source) { dismiss() }
        }
    }

    static func copyText(_ revision: DevotionalAgentRevision, issues: inout [String]) {
        copyText(revision, issues: &issues) { text in
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        }
    }

    static func copyText(
        _ revision: DevotionalAgentRevision, issues: inout [String], write: (String) -> Bool
    ) {
        let message = "Couldn’t copy \(revision.resolvedDocumentPath) to the clipboard. Your recovery copy is still here. Try Copy Text again."
        issues.removeAll { $0 == message }
        if !write(revision.afterMarkdown) { issues.insert(message, at: 0) }
    }

    private func load(_ entry: WorkspaceRecoveryFiles.Entry, use: @escaping (DevotionalAgentRevision) -> Void) {
        loading = true
        Task {
            defer { loading = false }
            do { use(try await entry.load()) }
            catch { issues.append(error.localizedDescription) }
        }
    }
}

struct WorkspaceRecoverySaveSheet: View {
    let copy: DevotionalAgentRevision
    let source: WorkspaceRecoverySheet.Source
    let done: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var filename = ""
    @State private var saving = false
    @State private var saveError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Save as New Document").font(.title2.bold())
            TextField("Filename", text: $filename, prompt: Text("Recovered.md"))
            if copy.afterMarkdown.utf8.contains(0) {
                Text("The new document will omit null characters (U+0000). The recovery copy will keep them.")
            }
            if let saveError { Text(saveError).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.lampProminent)
                    .disabled(WorkspaceTextFileStore.normalizedMarkdownFilename(filename) == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        saving = true
        WorkspaceRecoverySheet.save(copy, named: filename, in: source) { failure in
            saving = false
            saveError = failure
            guard failure == nil else { return }
            dismiss()
            done()
        }
    }
}

private struct NewWorkspaceMarkdownDocumentSheet: View {
    let create: (String) -> String?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFilenameFocused: Bool
    @State private var filename = ""
    @State private var errorMessage: String?

    private var normalizedFilename: String? {
        WorkspaceTextFileStore.normalizedMarkdownFilename(filename)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Markdown File")
                .font(.title2.bold())
            Text("Create a companion document beside Main Prose. If you omit the extension, Lamp adds `.md`.")
                .font(.callout)
                .foregroundStyle(.secondary)

            TextField("Filename", text: $filename, prompt: Text("outline.md"))
                .focused($isFilenameFocused)
                .onChange(of: filename) { _, _ in errorMessage = nil }

            if let normalizedFilename, normalizedFilename != filename {
                Text("Will create \(normalizedFilename)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.lampSecondary)
                Button("Create") { createDocument() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.lampProminent)
                    .disabled(normalizedFilename == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task { isFilenameFocused = true }
    }

    private func createDocument() {
        guard normalizedFilename != nil else { return }
        if let error = create(filename) {
            errorMessage = error
        } else {
            dismiss()
        }
    }
}

/// Which surface the author types on.
/// A read of the visual editor's selection waiting to run: changed on every
/// keystroke without telling SwiftUI anything.
@MainActor
private final class PendingSelectionRead {
    var task: Task<Void, Never>?
    var id = 0
}

enum DevotionalEditorMode: String, CaseIterable, Identifiable {
    case visual
    case markdown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .visual: "Visual"
        case .markdown: "Markdown"
        }
    }

    var systemImage: String {
        switch self {
        case .visual: "textformat"
        case .markdown: "chevron.left.forwardslash.chevron.right"
        }
    }

    var help: String {
        switch self {
        case .visual: "Write with formatting applied as you type"
        case .markdown: "Write in Markdown source"
        }
    }
}

/// The line between two panes, dragged to resize one of them. The pane it
/// resizes is the one after it — to the right, or below — unless it says the
/// one before.
///
/// The size the person chose and the size shown are kept apart: a smaller
/// window clamps what's shown without touching the choice, so the pane comes
/// back to it when there's room again. A drag starts from what's shown.
struct PaneResizeHandle: View {
    enum ResizedPane {
        case before
        case after
    }

    let axis: Axis
    var resizes: ResizedPane = .after
    @Binding var preferredSize: Double
    let displayedSize: Double
    let minimumSize: Double
    let maximumSize: Double

    @State private var sizeAtDragStart: Double?
    @State private var isShowingResizeCursor = false

    var body: some View {
        Divider()
            .frame(width: axis == .horizontal ? 1 : nil, height: axis == .vertical ? 1 : nil)
            .frame(maxWidth: axis == .vertical ? .infinity : nil, maxHeight: axis == .horizontal ? .infinity : nil)
            .overlay {
                // Keep the separator visually light while making it forgiving
                // enough to grab beside a text editor or terminal.
                Color.clear
                    .frame(width: axis == .horizontal ? 9 : nil, height: axis == .vertical ? 9 : nil)
                    .contentShape(Rectangle())
                    .onHover { isHovering in
                        setResizeCursor(isHovering)
                    }
                    .gesture(
                        DragGesture(coordinateSpace: .global)
                            .onChanged { value in
                                let start = sizeAtDragStart ?? displayedSize
                                sizeAtDragStart = start
                                let moved = axis == .horizontal ? value.translation.width : value.translation.height
                                preferredSize = min(
                                    max(resizes == .after ? start - moved : start + moved, minimumSize),
                                    maximumSize
                                )
                            }
                            .onEnded { _ in sizeAtDragStart = nil }
                    )
                    .onDisappear { setResizeCursor(false) }
            }
            .zIndex(1)
            // Dragging is the only other way to size the pane, so VoiceOver
            // and Full Keyboard Access get the same range as a slider.
            .accessibilityRepresentation {
                // A window too narrow to resize the pane leaves a range of one
                // size, and a Slider over it traps (opening the agent pane in
                // a narrow window crashed).
                if maximumSize > minimumSize {
                    Slider(
                        value: Binding(
                            get: { displayedSize },
                            set: { preferredSize = min(max($0, minimumSize), maximumSize) }
                        ),
                        in: minimumSize...maximumSize,
                        step: min(10, maximumSize - minimumSize)
                    ) {
                        Text(axis == .horizontal ? "Pane width" : "Pane height")
                    }
                } else {
                    Text(axis == .horizontal ? "Pane width" : "Pane height")
                }
            }
    }

    private func setResizeCursor(_ isShowing: Bool) {
        guard isShowing != isShowingResizeCursor else { return }
        isShowingResizeCursor = isShowing
        if isShowing {
            (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
        } else {
            NSCursor.pop()
        }
    }
}

private struct DevotionalToolbarScrollState: Equatable {
    var offset: CGFloat = 0
    var maximumOffset: CGFloat = 0

    var canScrollBackward: Bool { offset > 2 }
    var canScrollForward: Bool { maximumOffset - offset > 2 }
}

/// A format bar control: a quiet glyph that lights on hover and press, and
/// takes the accent while what it sets is in force at the caret.
///
/// Bordered buttons drew every control as a grey lozenge, and a row of
/// sixteen lozenges read as a form above the writing rather than as tools
/// beside it.
struct FormatBarButtonStyle: ButtonStyle {
    var isActive = false

    func makeBody(configuration: Configuration) -> some View {
        FormatBarButtonBody(configuration: configuration, isActive: isActive)
    }
}

private struct FormatBarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isActive: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    /// On is a filled, neutral key, as the format controls in Pages and
    /// Notes show it: a faint red tint was both too quiet to find and the
    /// only colour in the bar, so it looked arbitrary.
    private var fill: Color {
        if isActive { return Color.primary.opacity(configuration.isPressed ? 0.2 : 0.14) }
        if configuration.isPressed { return Color.primary.opacity(0.14) }
        if isHovered, isEnabled { return Color.primary.opacity(0.07) }
        return .clear
    }

    var body: some View {
        configuration.label
            .font(.system(size: 15, weight: isActive ? .semibold : .regular))
            .foregroundStyle(Color.primary.opacity(isEnabled ? 1 : 0.3))
            .padding(.horizontal, 7)
            .frame(minWidth: 30, minHeight: 28)
            .background(fill, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onHover { isHovered = $0 }
    }
}

struct DevotionalEditorToolbarScrollView<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var scrollState = DevotionalToolbarScrollState()
    @State private var scrollPosition = ScrollPosition(x: 0)

    private let scrollStep: CGFloat = 240

    var body: some View {
        ScrollView(.horizontal) {
            // Centred over the writing while there is room, as the column of
            // text below it is; scrolled only when the window is too narrow.
            //
            // The room is the scroll view's own width, read as the bar is laid
            // out, so the bar moves in the transaction that moved the pane:
            // with a sidebar's slide when one comes or goes, at once for
            // anything else. It was measured once laid out and kept as state,
            // which arrived a turn late, outside that transaction, and so was
            // animated on every change of width: a bar made for another
            // document's tab started with no width and slid in from the
            // leading edge, and a window being resized dragged the bar behind.
            ZStack {
                Color.clear
                    .frame(height: 0)
                    .containerRelativeFrame(.horizontal)
                content
            }
        }
        // Never, as the arrows at its ends scroll it: `.hidden` still draws the
        // bar where macOS always shows scroll bars.
        .scrollIndicators(.never)
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: DevotionalToolbarScrollState.self) { geometry in
            let offset = max(geometry.contentOffset.x, 0)
            let maximumOffset = max(geometry.contentSize.width - geometry.containerSize.width, 0)
            return DevotionalToolbarScrollState(
                offset: min(offset, maximumOffset),
                maximumOffset: maximumOffset
            )
        } action: { _, state in
            scrollState = state
        }
        .overlay(alignment: .leading) {
            if scrollState.canScrollBackward {
                scrollAffordance(direction: .backward)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .trailing) {
            if scrollState.canScrollForward {
                scrollAffordance(direction: .forward)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: scrollState)
    }

    private enum Direction {
        case backward
        case forward
    }

    private func scrollAffordance(direction: Direction) -> some View {
        let background = Color(nsColor: .controlBackgroundColor)
        return Button {
            let delta = direction == .forward ? scrollStep : -scrollStep
            let target = min(max(scrollState.offset + delta, 0), scrollState.maximumOffset)
            withAnimation(.easeInOut(duration: 0.2)) {
                scrollPosition.scrollTo(x: target)
            }
        } label: {
            ZStack {
                LinearGradient(
                    colors: direction == .forward
                        ? [.clear, background.opacity(0.98)]
                        : [background.opacity(0.98), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                Image(systemName: direction == .forward ? "chevron.right" : "chevron.left")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .background(.regularMaterial, in: Circle())
            }
            .frame(width: 42)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(direction == .forward ? "Scroll toolbar right" : "Scroll toolbar left")
        .accessibilityLabel(direction == .forward ? "Scroll toolbar right" : "Scroll toolbar left")
    }
}

/// The writing window: the editor, with the reader's writing listed beside
/// it so another can be opened in its place, as a writing app's library sits
/// beside its page. Without the list the only way back to the rest of one's
/// writing was another window.
struct WritingEditorWindow: View {
    /// The window's own value: the writing open here, the one asked for and
    /// then whichever is chosen. Kept as the window's value, so asking for a
    /// writing again finds the window showing it, not the one it opened on.
    @Binding var request: DevotionalEditorRequest?

    @AppStorage("writing.editorShowsLibrary") private var showsLibrary = true
    /// For a window restored without its value.
    @State private var blank = DevotionalEditorRequest()

    // Change the WindowGroup value on recovery so opening the old ID
    // cannot find this window. Keep the live editor mounted across the
    // change, including any typing since its save began.
    @State private var continued: WritingEditorLocation?
    private var shown: DevotionalEditorRequest {
        let value = request ?? blank
        return continued?.editor(forWindow: value) ?? value
    }

    private var selection: Binding<DevotionalEditorRequest?> {
        Binding(get: { shown }, set: { next in
            let value = chrome.windowValue(askedFor: next)
            continued = value.continued
            request = value.request
        })
    }

    @Environment(\.dismissWindow) private var dismissWindow
    /// The editor's toolbar, kept from one writing to the next.
    @State private var chrome = WritingEditorChrome()
    @State private var places = WritingPlaces()

    /// The way back, named: the writing is saved as it is typed, so being
    /// done is closing the window, back to the library.
    private var done: WritingEditorDone {
        let editing = shown
        var done = WritingEditorDone(help: "Close the editor and go back to Writing") { dismissWindow() }
        done.recovered = { id in
            guard shown == editing else { return }
            continued = WritingEditorLocation(request: editing, loadedID: id)
            request = DevotionalEditorRequest(devotionalID: id)
        }
        // The writing deleted while open: the window closes, if it still
        // shows that editor.
        done.gone = {
            guard shown == editing else { return }
            dismissWindow()
        }
        return done
    }

    var body: some View {
        HStack(spacing: 0) {
            // By width, so the editor beside it moves with it rather than
            // jumping once the list has gone (see `LampPaneWidth`).
            HStack(spacing: 0) {
                WritingEditorLibrary(request: selection, selectedID: chrome.writingID(for: shown), isShown: showsLibrary,
                                     chrome: chrome)
                    .frame(width: 304)
                    // A side pane, so it recedes one step from the writing,
                    // as the in-place writing list does.
                    .background(Color.lampPaneGround)
                Divider()
            }
            .lampPaneWidth(showsLibrary ? 305 : 0)
            // A new editor for each writing: the one going saves what it has
            // as it goes (`flushPendingSaves`), and nothing of it is carried
            // into the next. Its toolbar is kept (`WritingEditorChrome`).
            WritingEditor(request: shown)
                .id(LampExactID(shown.editorIdentity))
                .environment(chrome)
                .environment(\.writingPlaces, places)
                .environment(\.writingEditorDone, done)
        }
        .sharesWritingPaneRows()
        .modifier(WritingEditorChrome.OffersWriting(chrome: chrome, done: done.action))
        // Said as it is drawn, so not for a writing stepped past before then.
        .onChange(of: shown, initial: true) { _, shown in chrome.mounted = shown }
        // Attached to the value, not left to the toggle's `withAnimation`:
        // `showsLibrary` lives in defaults, whose change is published on its
        // own turn of the run loop, outside that transaction. See
        // `Animation.lampPaneReveal`.
        .animation(.lampPaneReveal, value: showsLibrary)
        // The pane separators run from here to the bottom of the window and,
        // with nothing across the top, stopped in mid-air under the toolbar.
        // The main window closes them off on its content
        // (`LibraryRootView.detail`); this window has no sidebar, so the rule
        // goes across all of it.
        .overlay(alignment: .top) { Divider() }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(showsLibrary ? "Hide Writing List" : "Show Writing List", systemImage: "sidebar.left") {
                    withAnimation(.lampPaneReveal) { showsLibrary.toggle() }
                }
                .help(showsLibrary ? "Hide the list of writing" : "Show the list of writing")
            }
            WritingEditorToolbar(chrome: chrome, done: done)
        }
        .toolbarLabelsFit(from: ToolbarLabelFit.writingEditor)
    }
}

/// Said above an editor whose writing was deleted on another device: it
/// stays open on it, and an edit brings it back (decisions 8 and 9). Close
/// moves on, as the host does when a writing goes.
struct WritingGoneElsewhereNotice: View {
    @ObservedObject var model: LibraryModel
    let moduleID: String
    /// Known once a save has been refused for it.
    var deletedHere = false

    static func message(moduleGone: Bool, deletedHere: Bool = false) -> String {
        if deletedHere {
            return (moduleGone ? "This writing’s module was deleted on this Mac" : "This writing was deleted on this Mac")
                + ", so new edits can’t be saved. When you close it, Lamp keeps them in File › Recovery Copies."
        }
        return moduleGone
            ? "This module was deleted on another device. Your edits will be saved in My Writing."
            : "This writing was deleted on another device. Editing it brings it back."
    }

    let close: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Label(
                Self.message(moduleGone: !model.writingModuleIDs.contains(LampExactID(moduleID)),
                             deletedHere: deletedHere),
                systemImage: "trash"
            )
                .wrapsAtFullHeight()
            Spacer(minLength: 0)
            Button("Close", action: close)
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// A save's put-back of the writing an editor in a window of its own holds
/// (`saveHeldWriting`), said above it: Writing, which says it too, may not
/// be open. Only of that writing; dismissed, it is gone from the windows,
/// and Writing's own notice stays.
struct WritingPutBackNotice: View {
    let writingID: String
    @EnvironmentObject private var model: LibraryModel

    var body: some View {
        if let notice = model.writingsPutBack[LampExactID(writingID)] {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label(notice.message, systemImage: "arrow.uturn.backward")
                    .wrapsAsANotice()
                Spacer(minLength: 0)
                Button("Dismiss", systemImage: "xmark") {
                    // This put-back's only: one made since stays.
                    if model.writingsPutBack[LampExactID(writingID)]?.event == notice.event {
                        model.writingsPutBack[LampExactID(writingID)] = nil
                    }
                }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            .font(.callout)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}

/// Which writings the writing window's search finds, each asked once until
/// the search or the writing changes: Go's step pair asks at every save, and
/// a search reads all a writing's words.
final class WritingEditorMatches {
    private struct Searched: Equatable {
        let title: String
        let moduleName: String?
        let content: String
    }

    private var query = ""
    private var found: [LampExactID: (words: Searched, matches: Bool)] = [:]
    private let search: (LampDevotional, String) -> Bool

    init(search: @escaping (LampDevotional, String) -> Bool = { $0.matchesWritingSidebar($1) }) { self.search = search }

    func matches(_ writing: LampDevotional, _ query: String) -> Bool {
        if query != self.query {
            self.query = query
            found = [:]
        }
        guard !query.isEmpty else { return true }
        let id = LampExactID(writing.id)
        let words = Searched(title: writing.title, moduleName: writing.editableWritingModuleName, content: writing.content)
        if let known = found[id], known.words == words { return known.matches }
        let matches = search(writing, query)
        found[id] = (words, matches)
        return matches
    }
}

/// What the writing window lists: the writer's own writings by title, of the
/// kind chosen, that match its search.
struct WritingEditorList {
    let all: [LampDevotional]
    let query: String
    let category: String?
    private let matches: WritingEditorMatches

    init(
        _ all: [LampDevotional], query: String = "", category: String? = nil,
        matches: WritingEditorMatches = WritingEditorMatches()
    ) {
        self.all = all
        self.matches = matches
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.category = category
    }

    private func lists(_ writing: LampDevotional) -> Bool {
        writing.isEditable
            && (category == nil || LampWritingCategory.foldedKey(writing.category) == LampWritingCategory.foldedKey(category))
            && matches.matches(writing, query)
    }

    private static func isBefore(_ one: LampDevotional, _ other: LampDevotional) -> Bool {
        one.title.localizedStandardCompare(other.title) == .orderedAscending
    }

    var writings: [LampDevotional] { all.filter(lists).sorted(by: Self.isBefore) }

    /// Where the writing with `id` is, listed or hidden by the search.
    private func place(of id: String?) -> Int? { all.firstIndex { LampExactID.same($0.id, id) } }

    /// Whether the writing at `index` comes after the one at `place`. Two of
    /// one title keep the order they are given in.
    private func isAfter(_ index: Int, _ place: Int) -> Bool {
        index < place ? Self.isBefore(all[place], all[index]) : !Self.isBefore(all[index], all[place])
    }

    /// Whether there is a writing to step to each way. Asked at every save,
    /// so nothing is sorted, and no more is searched than it takes.
    func ends(around id: String?) -> LampMenuContext.Ends {
        var ends = LampMenuContext.Ends()
        guard let place = place(of: id) else { return ends }
        for index in all.indices where index != place && !(ends.previous && ends.next) {
            let isAfter = isAfter(index, place)
            if !(isAfter ? ends.next : ends.previous), lists(all[index]) {
                if isAfter { ends.next = true } else { ends.previous = true }
            }
        }
        return ends
    }

    /// The writings on one side of the one with `id`, nearest first.
    func beside(_ id: String?, forward: Bool) -> [LampDevotional] {
        guard let place = place(of: id) else { return [] }
        let side = all.indices
            .filter { $0 != place && isAfter($0, place) == forward && lists(all[$0]) }
            .map { all[$0] }.sorted(by: Self.isBefore)
        return forward ? side : side.reversed()
    }
}

/// Where a step from the writing in a window goes: to a writing it opens
/// there, or to another window that has the nearest open already.
enum WritingEditorStep: Equatable {
    case open(String)
    case bringForward(String)

    /// The step to take, of the writings `ahead`, nearest first. One open in
    /// another window, or that no editor may open now, would close this one
    /// (`OpenWritingEditors.claim`), and is passed over; with no other, the
    /// nearest's window comes forward. A held key steps again only once an
    /// editor holds the writing it asked for.
    static func next(
        ahead: [String], isHeld: Bool, isRepeating: Bool,
        isOpenElsewhere: (String) -> Bool, isBarred: (String) -> Bool, hasWindow: (String) -> Bool
    ) -> Self? {
        if isRepeating, !isHeld { return nil }
        if let id = ahead.first(where: { !isOpenElsewhere($0) && !isBarred($0) }) { return .open(id) }
        return ahead.first(where: hasWindow).map(Self.bringForward)
    }
}

/// The writing window's list of writing: the Writing section's list as it is
/// there. Its own view, as the only part of the window that watches the
/// writings: the window around it, and the editor beside it, are not drawn
/// again each time a save changes the list.
private struct WritingEditorLibrary: View {
    @Binding var request: DevotionalEditorRequest?
    let selectedID: String?
    /// Whether the list is in view. Hidden, it is still there, at no width,
    /// so that it slides back; it takes no updates then, and is brought up
    /// to date as it comes back. Drawn while hidden, every save of the
    /// writing drew every row of a list nobody could see.
    let isShown: Bool
    let chrome: WritingEditorChrome

    @EnvironmentObject private var model: LibraryModel
    @State private var query = ""
    @State private var category: String?
    @State private var matches = WritingEditorMatches()
    @Environment(\.commandHost) private var commandHost
    @AppStorage(LampReadingMode.defaultsKey) private var readingModeRawValue = LampReadingMode.silent.rawValue
    @AppStorage(LampReadingMode.silent.wordsPerMinuteKey)
    private var silentWordsPerMinute = LampReadingMode.silent.defaultWordsPerMinute
    @AppStorage(LampReadingMode.aloud.wordsPerMinuteKey)
    private var aloudWordsPerMinute = LampReadingMode.aloud.defaultWordsPerMinute

    private func list(of all: [LampDevotional]) -> WritingEditorList {
        WritingEditorList(all, query: query, category: category, matches: matches)
    }

    /// The writings are read here, outside the gate, and handed in. Read in
    /// it, they would draw the hidden list again on every save themselves,
    /// whatever the gate says (`LibraryWritings`).
    var body: some View {
        let all = model.devotionals
        OutOfSightUpdates(isShown: isShown) { library(all) }
            .equatable()
            // Go's step pair, whether or not the list shows.
            .modifier(TakesSteps(steps: .init(.writing, list(of: all).ends(around: selectedID)), step: step))
    }

    private func step(forward: Bool) {
        let event = NSApp.currentEvent
        let ahead = list(of: model.devotionals)
            .beside(request.flatMap { chrome.writingID(for: $0) }, forward: forward).map(\.id)
        let step = WritingEditorStep.next(
            ahead: ahead, isHeld: chrome.isHeld, isRepeating: event?.type == .keyDown && event?.isARepeat == true,
            isOpenElsewhere: { OpenWritingEditors.isOpen($0, otherThanIn: commandHost?.window) },
            isBarred: WritingChatTurns.isBarred, hasWindow: { OpenWritingEditors.window(showing: $0) != nil }
        )
        switch step {
        case .open(let id): request = DevotionalEditorRequest(opening: id, replacing: request)
        case .bringForward(let id): OpenWritingEditors.window(showing: id)?.makeKeyAndOrderFront(nil)
        case nil: break
        }
    }

    /// The Writing section's list as it is there: the same search over it,
    /// and rows with their opening words and date, chosen in the same grey.
    private func library(_ all: [LampDevotional]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search writing", text: $query)
                        .textFieldStyle(.plain)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.lampTileFill))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.lampCardStroke))
                NewWritingControl(modules: model.editableWritingModules, icon: "plus") { moduleID in
                    request = DevotionalEditorRequest(moduleID: moduleID)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Create new writing")
            }
            .padding(.horizontal, 12)
            // The format bar and the assistant's header stand beside this
            // row, so it takes their height and its rule meets theirs.
            .frame(height: LampMetrics.paneHeaderHeight)
            .writingPaneRow(.list, isShown ? 0 : nil)
            Divider()
            categoryChips(all)
            List(selection: Binding(
                get: { selectedID },
                set: { id in
                    if let id, id != selectedID, !OpenWritingEditors.isShownInKeyWindow(id) {
                        request = DevotionalEditorRequest(opening: id, replacing: request)
                    }
                }
            )) {
                Section {
                    ForEach(list(of: all).writings) { writing in
                        // A view of its own, drawn again only when what it
                        // shows has changed: a save changes one writing,
                        // and every row was drawn again for it.
                        WritingEditorLibraryRow(
                            writing: writing, summary: model.writings.summaries.slot(for: writing),
                            readingMode: readingMode, wordsPerMinute: wordsPerMinute
                        )
                            .equatable()
                            .padding(.vertical, 5)
                            .listRowSeparator(.visible)
                            .tag(Optional(writing.id))
                            .lampListRow(isSelected: selectedID == writing.id)
                    }
                }
            }
            .listStyle(.inset)
            // A `List` paints a ground of its own, over the pane's step.
            .scrollContentBackground(.hidden)
            .onAppear { model.writings.summaries.prepareMissing(model.writings.list) }
        }
    }

    /// The library's category chips, so the list is filtered here as it is
    /// there. Under the search row's rule, closed off from the rows by one
    /// of their own.
    @ViewBuilder
    private func categoryChips(_ all: [LampDevotional]) -> some View {
        let chips = WritingEditorLibraryChip.chips(of: all)
        if chips.count > 2 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    // Each with its count in what it is given, not worked
                    // out inside: a chip whose kind is still held, given
                    // the same, is not drawn again, count and all.
                    ForEach(chips) { chip($0.title, count: $0.count, category: $0.kind) }
                }
                .padding(.horizontal, 12)
            }
            .padding(.vertical, 8)
            Divider()
        }
    }

    /// As the library's chips are, with their counts.
    private func chip(_ title: String, count: Int, category kind: String?) -> some View {
        let isChosen = LampWritingCategory.foldedKey(category) == LampWritingCategory.foldedKey(kind)
            || (kind == nil && category == nil)
        return Button { category = kind } label: {
            Text("\(title) \(Text("\(count)").foregroundStyle(Color.lampSecondaryText))")
                .lampFilterChip(isChosen: isChosen, compact: true)
        }
        .buttonStyle(.plain)
    }

    private var readingMode: LampReadingMode { LampReadingMode(storedValue: readingModeRawValue) }

    private var wordsPerMinute: Int { readingMode == .aloud ? aloudWordsPerMinute : silentWordsPerMinute }
}

/// One of the writing window's category chips: All first, then each kind
/// held, with how many writings it holds.
private struct WritingEditorLibraryChip: Identifiable, Equatable {
    let kind: String?
    let title: String
    let count: Int

    var id: String { kind.map { "kind:\($0)" } ?? "all" }

    static func chips(of all: [LampDevotional]) -> [Self] {
        let editable = all.filter(\.isEditable)
        let kinds = LampWritingCategory.kindsHeld(all.map(\.category))
        return [Self(kind: nil, title: "All", count: editable.count)] + kinds.map { kind in
            Self(
                kind: kind,
                title: LampWritingCategory.displayName(kind) ?? kind,
                count: editable.filter {
                    LampWritingCategory.foldedKey($0.category) == LampWritingCategory.foldedKey(kind)
                }.count
            )
        }
    }
}

/// One row of the writing window's list: its title, opening words, date and
/// how long it takes to read. Compared by what it shows, so a save draws only
/// the saved writing's row.
private struct WritingEditorLibraryRow: View, Equatable {
    let writing: LampDevotional
    let summary: WritingRowSummaries.Slot
    let readingMode: LampReadingMode
    let wordsPerMinute: Int
    /// What its date is written in. Read here, so a change of region draws
    /// every row again, not only the next one saved.
    @Environment(\.locale) private var locale

    /// What it is given; the locale draws it again itself.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.summary === rhs.summary && WritingRowLabels(lhs.writing) == WritingRowLabels(rhs.writing)
            && lhs.readingMode == rhs.readingMode && lhs.wordsPerMinute == rhs.wordsPerMinute
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(writing.title)
                .font(.system(size: LampMetrics.listTitleSize, weight: .medium))
                .lineLimit(2)
            WritingRowSnippet(entry: summary.entry)
            // The library row's line: its date and how long it takes to read.
            Text(metadata)
                .font(.system(size: LampMetrics.listCaptionSize))
                .foregroundStyle(Color.lampSecondaryText)
        }
    }

    private var metadata: String {
        let duration = summary.entry?.statistics.duration(mode: readingMode, wordsPerMinute: wordsPerMinute)
        return writing.writingRowMetadata(
            date: displayDate(writing.date), duration: duration, sidebar: true, pending: summary.entry == nil
        )
    }

    /// A stored date as the library shows it, or as stored if unreadable.
    private func displayDate(_ stored: String?) -> String? {
        guard let stored, !stored.isEmpty else { return nil }
        guard let date = Self.storedDates.date(from: String(stored.prefix(10))) else { return stored }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale))
    }

    /// One parser for every row: making a formatter is the dear part.
    private static let storedDates: DateFormatter = {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        // Kept for the app's life, so it follows the Mac's time zone as it
        // changes, as the date shown from what it reads does.
        parser.timeZone = .autoupdatingCurrent
        return parser
    }()
}

struct DevotionalEditorView: View, Equatable {
    let request: DevotionalEditorRequest
    /// The library, held rather than watched (`WritingEditor`). The few
    /// things of it the editor shows are each read by a small view of their
    /// own (`LibraryReading`), which is all a change to them draws again.
    let model: LibraryModel

    init(request: DevotionalEditorRequest, model: LibraryModel, windowStarted: ContinuousClock.Instant = .now) {
        self.request = request
        self.model = model
        _windowStarted = State(initialValue: windowStarted)
        _reviewSession = State(initialValue: WritingReviewSession(obligations: { model.reviewObligations }))
    }

    /// Equal for the same writing in the same library: all the rest is the
    /// editor's own state and environment, which draw it again themselves.
    /// Left to SwiftUI's own compare, a new copy of the editor always
    /// differed from the last, since each copy makes new starting values for
    /// its state (a new `WritingEditorStatus`, find controller and so on)
    /// that are then thrown away for the ones already held.
    ///
    /// The writing's id by its bytes (`LampExactID`): two spellings of one
    /// id are two writings to the library, and an editor shown the other
    /// must be drawn for it.
    static func == (lhs: Self, rhs: Self) -> Bool {
        LampExactID.same(lhs.request.devotionalID, rhs.request.devotionalID)
            && LampExactID.same(lhs.request.moduleID, rhs.request.moduleID)
            && lhs.request.draftID == rhs.request.draftID
            && lhs.request.opensAgentPane == rhs.request.opensAgentPane
            && lhs.model === rhs.model
    }

    @Environment(\.openWindow) private var openWindow
    @AppStorage("devotional.editor.fontSize")
    private var editorFontSize = LampTextScale.writingEditorText.defaultValue
    /// The face the writing is read in, from the Writing section's text menu,
    /// so the visual editor sets it as the preview does.
    @AppStorage("devotional.typeface") private var writingTypeface = ProseTypeface.readerDefault
    @AppStorage("devotional.editor.showsDetails") private var showsDetails = true
    @AppStorage("devotional.editor.detailsWidth") private var detailsWidth = 320.0
    @AppStorage("devotional.editor.agentWidth") private var agentWidth = 480.0
    @State private var showingAgentWorkspace = false
    /// Where this window left each writing, for its next editor to take up.
    @Environment(\.writingPlaces) private var places

    private static let assistantAsked = NotificationCenter.default.publisher(for: .lampShowWritingAssistant)

    /// Shows the assistant where a turn's notification asks it for this
    /// writing.
    private func showAssistant(asked note: Notification) {
        guard let id = note.object as? String, aiFeaturesEnabled, !showingAgentWorkspace else { return }
        guard hasLoaded else {
            if LampExactID.same(id, request.devotionalID) { mount.assistantRequested = true }
            return
        }
        guard LampExactID.same(id, identifier) else { return }
        withAnimation(.lampPaneReveal) { showingAgentWorkspace = true }
    }
    /// The chat turn running in the agent pane, where one is open.
    ///
    /// Held here rather than in that pane because the agent writes to the
    /// workspace's other documents as well as the draft, and those are
    /// this view's to record. Nil while no turn is running, and while the
    /// pane is closed — a run outlives its pane, and a change nobody was
    /// watching is a change nobody can say the turn made.
    @State private var agentChatTurn: UUID?
    @State private var reportedChatTurn: UUID?
    /// Done, where the host gives one: the way back from editing.
    @Environment(\.writingEditorDone) private var done
    @Environment(\.writingEditorMinimumWidth) private var minimumWidth
    @Environment(\.writingEditorStarted) private var editorStarted
    @State private var windowStarted: ContinuousClock.Instant
    /// Whether AI features are shown (`AIFeatures`): off, the editor has no
    /// Agent button and no agent pane. The workspace on disk is kept.
    @AppStorage(AIFeatures.key) private var aiFeaturesEnabled = AIFeatures.defaultValue
    /// As last looked for, a moment ago: by then the editor can have gone
    /// over to a recovered copy.
    @State private var decksFound: [LampPresentationDeck] = []
    private var linkedPresentationDecks: [LampPresentationDeck] {
        decksFound.filter { LampExactID.same($0.writingID, identifier) }
    }
    @State private var isOpeningPresentation = false
    /// The documents beside the writing, held where the typing in one draws
    /// only what reads its text (`WritingWorkspaceDocuments`).
    @State private var workspace = WritingWorkspaceDocuments()
    /// The documents beside the writing. Anything that sets them here draws
    /// the editor again; a surface's typing comes in through
    /// `WritingWorkspaceDocuments.surfaceTextBinding`. Read unwatched, so
    /// reading them in `body` does not draw the editor for each report.
    private var workspaceDocuments: [DevotionalWorkspaceEditorDocument] {
        get { workspace.all }
        nonmutating set { workspace.set(newValue) }
    }
    @State private var selectedWorkspaceDocumentID: String?
    /// The companion tabs closed in this writing, remembered on this Mac
    /// (`WritingClosedTabs`). Their documents are still looked at, saved and
    /// recorded; only the rank leaves them out.
    @State private var closedTabs: Set<String> = []
    /// Main Prose's tab closed while another is in front. Not remembered: a
    /// writing always opens on its prose.
    @State private var proseTabIsClosed = false
    /// Closed tabs whose files changed on disk since, in this editor's time,
    /// marked in the open menu. Nil for Main Prose.
    @State private var changedWhileClosed: Set<String?> = []
    /// A document the writer asked to move to the Trash, awaiting their word.
    @State private var trashRequest: String?
    /// Documents on their way to the Trash: out of the editor, their files
    /// not yet gone. The look at the workspace passes over them, or it would
    /// list one afresh as a file just written.
    @State private var trashing: Set<String> = []
    /// Which tab the pointer is over. A wrapper, because a tab's id is itself
    /// optional — the writing's own prose has none — and `String??` says
    /// nothing a reader can follow.
    @State private var hoveredDocumentTab: HoveredDocumentTab?
    @State private var hoveredTabBarButton: String?
    @State private var workspaceIsAvailable = false
    @State private var workspaceDocumentsInitialized = false
    /// A failed workspace operation can leave the active document clean.
    private var workspaceDocumentError: String? {
        get { workspace.operationError }
        nonmutating set { workspace.operationError = newValue }
    }
    @State private var revisionHistoryRequest: DevotionalRevisionHistoryRequest?
    @State private var showingRecoveryCopies = false
    @State private var showingNewWorkspaceDocument = false

    /// Visual editing is deliberately the approachable default; Markdown is the
    /// source surface behind it.
    @State private var editorMode: DevotionalEditorMode = .visual
    @State private var identifier = UUID().uuidString
    @State private var draftEditors: LibraryModel.ModuleEditors?
    @State private var moduleID = LampPersonalModule.writing.id
    @State private var moduleName = LampPersonalModule.writing.name
    @State private var createdDate: Date?
    @State private var title = ""
    @State private var subtitle = ""
    @State private var author = ""
    @State private var date = ""
    @State private var tags = ""
    @State private var category = DevotionalEditorView.firstKindOffered

    /// The kind as the library holds it, which is not always how it is shown:
    /// a `sermon` reads as Exhortation and a `Prayer` as a prayer. Kept so an
    /// autosave of someone else's spelling leaves it alone — the writing is
    /// saved every 1.5 seconds, and none of those saves was a decision to
    /// rename its kind.
    @State private var originalCategory: String?
    @State private var seriesName = ""
    @State private var seriesOrder = 0
    @State private var summary = ""
    /// The writing's text, held where the page's report of the typing
    /// draws only what reads it (`WritingProse`).
    @State private var prose = WritingProse()
    /// The writing's text. Anything that sets it here is not the page, so
    /// the editor draws again and hands it to both surfaces; the page's own
    /// reports come in through `WritingProse.pageBinding`. Read only away
    /// from `body`: read there, every report would draw the whole editor.
    private var content: String {
        get { prose.text }
        nonmutating set { prose.set(newValue) }
    }
    @State private var originalContentJSON: String?
    @State private var originalPlainContent = ""
    @State private var originalProjectedMarkdown = ""
    @State private var mediaJSON: String?
    /// Holds the media list last decoded from `mediaJSON`, so reading
    /// `mediaReferences` from `body` is a comparison rather than a parse.
    @State private var mediaCache = DevotionalMediaReferenceCache()
    @State private var footnotes = ""
    @State private var keyScriptures: [LampScriptureLink] = []

    /// The writing's caret and selection in the Markdown view
    /// (`WritingProse.selection`). Anything that sets it here draws the
    /// editor again, which hands it to the view.
    private var contentSelection: NSRange {
        get { prose.currentSelection }
        nonmutating set { prose.setSelection(newValue) }
    }
    /// Where the caret sits in the Footnotes field, so that clicking a marker
    /// whose note is kept there can put the writer on that line.
    @State private var footnotesSelection = NSRange(location: 0, length: 0)
    @State private var footnotesRevealToken = 0
    /// Moved to show a place in the body: one a chat link led to.
    @State private var bodyRevealToken = 0
    /// Where a chat link led in the body's Markdown view, and in which
    /// document: a text view made later for another document is handed no
    /// place to flash.
    @State private var bodyReveal: BodyReveal?
    /// A place a chat link asked for in a document whose page is still being
    /// made, for that page to show once it reports ready.
    @State private var pendingChatReveal: PendingChatReveal?
    /// Handed to the chat once; its action is set as the window appears.
    @State private var chatPlaceOpener = WritingChatPlaceOpener()
    /// Inspector groups the writer has opened or closed by hand. A group
    /// left alone is open while it holds something and folded while empty.
    @State private var foldedOpen: [String: Bool] = [:]
    private var tipTapCoordinator: TipTapEditorCoordinator? { visualPage.coordinator }
    /// A surface asked for while the page's text is read, before the switch.
    @State private var requestedEditorMode: DevotionalEditorMode?
    /// Counts surface requests, so only the latest one's read switches.
    @State private var modeRequest = 0
    /// Set as the way out begins: the page's text
    /// is being taken, and nothing after should wait on the page for it again.
    @State private var isLeaving = false
    /// What this editor claims: the writing asked for, once the library has
    /// it, before the editor loads; otherwise the writing as loaded, so an
    /// editor that could not find its writing holds no claim on it.
    private var claimedWritingID: String {
        guard let id = request.devotionalID else { return identifier }
        // Loaded: the writing it opened, which is the one asked for only if
        // the library had it then. One that arrives later is not claimed by
        // an editor showing a blank draft in its place.
        if hasLoaded { return identifier }
        return model.devotionals.contains(where: { $0.id == id }) ? id : identifier
    }

    /// Another editor has this writing: this one is going, and loads nothing
    /// (`OpenWritingEditorRegistration`).
    @State private var isTurnedAway = false
    @State private var editorClaim = WritingEditorClaim()
    /// The toolbar's, kept by the view hosting this editor
    /// (`WritingEditorChrome`), and this editor's claim on it.
    @Environment(WritingEditorChrome.self) private var chrome: WritingEditorChrome?
    @State private var chromeToken = UUID()
    /// This editor's part of its pages' keys (`pageKey`).
    @State private var pageScope = UUID().uuidString
    /// Moved by every navigation — a tab chosen, a chat link followed — so a
    /// step waiting on the page's text runs only for the latest
    /// (`afterPageText(latestOnly:)`).
    @State private var navigationTurn = 0
    /// A look at the workspace is waiting on the page's text before it is
    /// made again (`WorkspaceDiskChange.readPageFirst`). The polls meanwhile
    /// leave it to that look.
    private var diskLookWaitsOnPage: Bool { workspace.waitingForPage }
    /// The poll's reads of the workspace, made away from the main thread
    /// (`WorkspacePoll`).
    @State private var workspacePoll = WorkspacePoll()
    /// The copy of the writing this editor holds, said to a phone's turn
    /// (`WritingChatTurns.watched`).
    @State private var writingHold: WritingHold?
    /// Gone from screen: a save finishing after that does not take a hold
    /// it would never give up.
    @State private var editorIsGone = false
    /// When the stored copy this editor holds was saved: the one it loaded,
    /// or its own last save. Every save is made only over that copy, so a
    /// newer one sync brings in while the writing is open is never written
    /// over by the editor's older text. Nil for a writing not stored yet.
    @State private var heldRevision: Date?
    /// Whether a restore is being made and kept. One at a time.
    @State private var isRestoring = false
    /// The newest request to offer a restore, or to say why one is refused.
    /// Each is worked out off the main actor, and only the newest answers
    /// the writer.
    @State private var restoreAsking = 0
    /// Raised whenever the writing is replaced wholesale by something that
    /// is not the writer's own editing: a turn's draft, a newer copy from
    /// another device, a version put back from the history. A restore
    /// waiting for a save watches this, because a save of *some* later
    /// text is not a save of the restore — the draft that replaced it
    /// would otherwise report it as safely stored.
    @State private var documentLineage = 0
    /// The last set of edits the Markdown view said it had made.
    @State private var markdownEditsApplied = 0
    /// Restores the surface made that no save has carried to storage yet.
    ///
    /// A restore's own save can be overtaken again and again — the writer
    /// typing while each conversion runs — and giving up then left the
    /// passage put back, the rollback rightly refusing to take their
    /// typing with it, and nothing recorded at all. Each is owed until a
    /// save that holds it commits, and recorded then.
    ///
    /// Several at once: restore a passage, let its save be overtaken,
    /// restore another, and the writing holds both while neither is
    /// written down. One slot lost the first.
    /// The ids of restores this editor made in the writing's prose, so that
    /// the copy its edits are kept as takes those and not another window's.
    /// Not one made in a document beside it: the copy holds the prose and
    /// none of those, so its restore stays owed where the document is, and
    /// that document's save settles it.
    @State private var restoresMadeHere: Set<UUID> = []
    /// The settle now running, so the next waits for it: they are
    /// written down in the order their saves committed, not the order
    /// their proving happens to finish in.
    @State private var settling: Task<Void, Never>?

    /// A newer stored copy than the one held, arrived while this editor had
    /// edits of its own, and those edits not yet kept elsewhere. Nothing is
    /// saved while it is here.
    @State private var newerCopy: LampDevotional?
    /// Why the edits could not be kept as a copy, when they could not.
    @State private var keepingFailed: String?
    /// The copy this conflict's edits are kept in, once one is stored, so
    /// another pass or a retry writes to it rather than making a second.
    @State private var keptCopyID: String?
    /// The text the last pass of a keep anchored the copy's marks in, which
    /// the next pass carries them from: its own anchors may be in no text the
    /// writing has known.
    @State private var keptCopyText: String?
    /// When that copy was last written by this editor: later passes write
    /// over it only if it is still that copy, not one edited elsewhere.
    @State private var keptCopyRevision: Date?
    /// The page's answers to a newer copy, which the way out waits on no longer.
    @State private var pageAnswers = WritingPageAnswers()
    /// A newer copy is being weighed against the page, which is read first.
    @State private var isWeighingNewerCopy = false
    /// The writing, saved once, is no longer listed: deleted on another
    /// device. Said above the editor, which stays (decision 9).
    @State private var isGoneElsewhere = false
    /// A save was refused because the writing, or its module, was deleted on
    /// this Mac by something that didn't close this editor first. The text
    /// stays on screen, and is kept as a recovery copy on the way out.
    @State private var isDeletedHere = false
    /// Every save, keep and restore of the prose not yet over, for the way
    /// out and a Share or Export to wait on.
    @State private var wordsInFlight = WritingWordsInFlight()
    /// How many keeps of this editor's edits over a newer copy have begun
    /// (`keepEditsNow`), counted so an ask of what is stored
    /// (`storeForReader`) knows one came in while it waited, finished or not.
    @State private var keepsBegun = 0
    /// The writer's edits, kept as a writing of their own when a newer
    /// version came in over them, for the status bar to say so.
    @State private var keptEdits: LampDevotional?
    /// What the assistant changed that the writer has not yet read, where
    /// they keep marks (`WritingReviewMarks`).
    @State private var reviewSession: WritingReviewSession
    @AppStorage(WritingReviewMarks.key) private var reviewMarksEnabled = LampPreferenceDefaults.writingReviewMarksEnabled
    /// A restore the writer has been shown and not yet taken: what would
    /// change, before anything does.
    @State private var restoreOffer: RestoreOffer?
    /// Edits asked of the Markdown surface, so they are one entry in the
    /// writer's own Undo rather than a new text set over the old.
    @State private var markdownEdits: WritingTextEdits?
    /// What those edits were worked out in. One surface draws whatever is
    /// open, so edits meant for a document must not be made in another —
    /// and a file holding the same text would pass a check on the text
    /// alone and have its own words replaced.
    @State private var markdownEditsKey: WritingReviewKey?
    @State private var markdownEditsToken = 0
    /// Why a restore was not offered, said rather than left to be guessed:
    /// the control is there while anything can come back, so a selection it
    /// will not act on owes the writer a reason.
    @State private var refusedRestore: String?
    /// A restore made in the writing whose save has not yet recorded it.
    @State private var restoreNotRecorded = false
    /// Which styles are on where the caret is, for the format bar.
    @State private var tipTapSelection = TipTapSelectionHolder()
    /// What the assistant's pane is told is open and selected
    /// (`WritingFocusFeed`), the visual editor's selected text among it.
    @State private var focusFeed = WritingFocusFeed()
    /// The read of the selection waiting for it to hold still. Held in a
    /// reference, not as state: the page reports a selection on every
    /// keystroke and every mouse move of a drag, and state written that
    /// often ran this whole view again each time — across a large selection
    /// being dragged, a rebuild of the editor per move.
    @State private var selectionRead = PendingSelectionRead()
    /// The save's state, the count and the selection's words the status bar
    /// shows, and what was last saved (`WritingEditorStatus`).
    @State private var status = WritingEditorStatus()
    @State private var writes = WritingEditorWrites()
    @State private var visualPage = WritingVisualPage()
    @State private var mount = WritingMountProgress()
    @State private var find = WritingFindController()
    @State private var markdownFinder = MarkdownTextFinder()
    /// Whether anything has been counted yet, so the first count is immediate
    /// and a writing never opens reading "No words".
    @State private var hasMeasuredStatistics = false
    /// Identifies this editor to the quit hook, for as long as it is on screen.
    @State private var pendingWritesID = UUID()
    @State private var showingAudioRecorder = false
    @State private var hasLoaded = false

    /// Every value a save would persist.
    private var editedFields: [String] {
        fieldValues(content: content)
    }

    /// Every value a save would persist, with `content` as the text; the
    /// text is at `WritingFieldsBesideText.textIndex`.
    private func fieldValues(content: String) -> [String] {
        [
            title, subtitle, author, date, tags, category, seriesName,
            String(seriesOrder), summary, content, footnotes,
            keyScriptures.map(\.id).joined(separator: "|"),
            mediaJSON ?? "",
        ]
    }

    /// The fields besides the text, for `body` to hand to the views that
    /// read the text themselves: the editor still draws again for a change
    /// of title or tags, as it did, and not for the page's report.
    private var fieldsBesideText: WritingFieldsBesideText {
        WritingFieldsBesideText(values: fieldValues(content: ""))
    }

    /// The writing's media, decoded once per change of `mediaJSON`.
    ///
    /// This is read from `body` — the visual editor is handed the list, and
    /// asks it for its media map — and `body` runs on every keystroke, so
    /// decoding here put a JSON parse of every picture and recording in the
    /// writing on the typing path. The cache is asked for the JSON in hand
    /// rather than told when it changes, because `addMedia` reads this in the
    /// same breath as it appends to `mediaJSON` (see `updateRichMediaIDs`),
    /// where anything updated on a later pass would answer with the media as
    /// it was before.
    private var mediaReferences: [LampDevotionalMediaReference] {
        mediaCache.references(for: mediaJSON)
    }

    private var isDirty: Bool {
        status.isDirty(editedFields, hasLoaded: hasLoaded)
    }

    private var workspaceURL: URL {
        DevotionalAgentWorkspaceFiles.workspaceURL(
            libraryRootURL: model.library.rootURL,
            devotionalID: identifier
        )
    }

    private var activeWorkspaceDocument: DevotionalWorkspaceEditorDocument? {
        guard let selectedWorkspaceDocumentID else { return nil }
        return workspaceDocuments.first { $0.id == selectedWorkspaceDocumentID }
    }

    private var isEditingPrimaryDocument: Bool {
        activeWorkspaceDocument == nil
    }

    /// Where the caret sits in whatever is open, which is the document's
    /// own when one is: the writing's selection means nothing in it, and
    /// moving the writing's caret moves nothing the writer can see.
    private var activeSelection: NSRange {
        get { activeWorkspaceDocument?.selection ?? contentSelection }
        nonmutating set {
            guard let id = activeWorkspaceDocument?.id else {
                contentSelection = newValue
                return
            }
            guard let index = workspaceDocuments.firstIndex(where: { $0.id == id }) else { return }
            workspaceDocuments[index].selection = newValue
        }
    }

    private var activeText: String {
        activeWorkspaceDocument?.text ?? content
    }

    /// Which marks the editor is showing: the writing's own prose, one of
    /// the documents beside it, or none at all.
    ///
    /// None is not the prose. A file the writer opened by hand from a
    /// subdirectory is not one of the writing's documents — it does not
    /// sync to the phone and has no record of its own — and showing the
    /// prose's marks over it would draw them against text they were never
    /// made of.
    private var reviewKey: WritingReviewKey? {
        guard let document = activeWorkspaceDocument else {
            return WritingReviewKey(writingID: identifier)
        }
        return reviewDocumentName(of: document)
            .map { WritingReviewKey(writingID: identifier, document: $0) }
    }

    /// The name a document's marks are kept under: the name the library
    /// syncs it by, which is its name in the workspace's `Documents`. Nil
    /// for a file that is none of the writing's documents — one opened by
    /// hand from a subdirectory, which has a path for a name, does not
    /// reach the phone and has no record of its own.
    private func reviewDocumentName(of document: DevotionalWorkspaceEditorDocument) -> String? {
        guard !document.relativePath.contains("/"),
              LampWritingWorkspaceLayout.isDocumentName(document.relativePath)
        else { return nil }
        return document.relativePath.precomposedStringWithCanonicalMapping
    }

    /// Whether the open document can be written visually: the writing itself
    /// or any Markdown file beside it. A plain text file isn't Markdown, so it
    /// stays in the Markdown editor, which keeps it exactly as written.
    private var visualUnavailableReason: String? {
        visualPage.unavailableReason(isMarkdown: activeDocumentIsMarkdown, documentID: selectedWorkspaceDocumentID)
    }

    private var activeDocumentIsMarkdown: Bool {
        activeWorkspaceDocument.map { WorkspaceTextFileStore.isMarkdown($0.url) } ?? true
    }

    private var activeDocumentSupportsVisual: Bool { visualUnavailableReason == nil }

    private var isEditingVisually: Bool {
        activeDocumentSupportsVisual && editorMode == .visual
    }

    private var activeEditorMode: DevotionalEditorMode {
        activeDocumentSupportsVisual ? editorMode : .markdown
    }

    private var activeRevisionDocumentPath: String? {
        guard let document = activeWorkspaceDocument else {
            return DevotionalAgentRevisionStore.primaryDocumentPath
        }
        return document.revisionPath
    }

    /// The open document's text, for anything but the page to write.
    private var activeTextBinding: Binding<String> {
        guard let selectedWorkspaceDocumentID else { return prose.hostBinding }
        return Binding(
            get: {
                workspaceDocuments.first { $0.id == selectedWorkspaceDocumentID }?.text ?? ""
            },
            set: { text in
                guard let index = workspaceDocuments.firstIndex(where: {
                    $0.id == selectedWorkspaceDocumentID
                }) else { return }
                workspaceDocuments[index].text = text
                workspaceDocuments[index].errorMessage = nil
            }
        )
    }

    /// The open document's text as the visual page is given it: its reports
    /// go in without drawing the editor again while the page is shown
    /// (`WritingProse.pageBinding`,
    /// `WritingWorkspaceDocuments.surfaceTextBinding`).
    private var pageTextBinding: Binding<String> {
        // The mode and the tab alone, not the editor: the page's coordinator
        // keeps this binding, and an editor kept with it would keep its own
        // state, that coordinator among it, after the page is let go.
        let mode = $editorMode
        guard let id = selectedWorkspaceDocumentID else {
            return prose.pageBinding { mode.wrappedValue == .visual }
        }
        let selected = $selectedWorkspaceDocumentID
        return workspace.surfaceTextBinding(id) {
            mode.wrappedValue == .visual && selected.wrappedValue == id
        }
    }

    /// The open document's text as the Markdown view is given it: its typing
    /// goes in without drawing the editor again while the view is shown, as
    /// the page's does. Only the document it was made for, in Markdown: the
    /// view hands its text on a turn after the key, and one that lands
    /// after a switch is text nothing shown has, which draws the editor.
    private var markdownTextBinding: Binding<String> {
        let isShown = markdownIsShown
        guard let id = selectedWorkspaceDocumentID else { return prose.markdownBinding(isShown: isShown) }
        return workspace.surfaceTextBinding(id, isShown: isShown)
    }

    /// The Markdown view's selection, taken as its text is.
    private var markdownSelectionBinding: Binding<NSRange> {
        let isShown = markdownIsShown
        guard let id = selectedWorkspaceDocumentID else { return prose.markdownSelectionBinding(isShown: isShown) }
        return workspace.surfaceSelectionBinding(id, isShown: isShown)
    }

    /// Whether the Markdown view made now is still the one shown, asked as
    /// it writes.
    private var markdownIsShown: () -> Bool {
        let mode = $editorMode
        let selected = $selectedWorkspaceDocumentID
        let id = selectedWorkspaceDocumentID
        let visual = activeDocumentSupportsVisual
        return { selected.wrappedValue == id && (!visual || mode.wrappedValue == .markdown) }
    }

    private var activeSelectionBinding: Binding<NSRange> {
        guard let selectedWorkspaceDocumentID else { return prose.hostSelectionBinding }
        return Binding(
            get: {
                workspaceDocuments.first { $0.id == selectedWorkspaceDocumentID }?.selection
                    ?? NSRange(location: 0, length: 0)
            },
            set: { selection in
                guard let index = workspaceDocuments.firstIndex(where: {
                    $0.id == selectedWorkspaceDocumentID
                }) else { return }
                workspaceDocuments[index].selection = selection
            }
        )
    }

    /// What the writing chat is told the editor has open and selected.
    /// Worked out in `WritingFocusFollower`, where it reads the text and the
    /// selection watched, and handed to the pane through `focusFeed`.
    private var editorFocus: WritingEditorFocus {
        let document = selectedWorkspaceDocumentID.flatMap { id in
            workspace.documents.first { $0.id == id }
        }
        let path = document?.relativePath ?? LampWritingWorkspace.draftFilename
        let name = document == nil ? "Main Prose" : path
        guard !isEditingVisually else {
            return WritingEditorFocus(
                documentPath: path, documentName: name, isVisual: true,
                selectedText: focusFeed.visualSelectedText(in: selectedWorkspaceDocumentID)
            )
        }
        // The text only while something is selected: a key moves the
        // caret, and reading the text as well would work all this out
        // again from the whole of it.
        let selection = document?.selection ?? prose.selection
        guard selection.length > 0 else {
            return WritingEditorFocus(documentPath: path, documentName: name, isVisual: false)
        }
        return .markdown(
            documentPath: path,
            documentName: name,
            text: document?.text ?? prose.text,
            selection: selection
        )
    }

    /// The page's selection, read once it has stopped changing: it reports a
    /// change for every caret move, which is every keystroke, and the text is
    /// a trip into the page.
    /// Reads what is selected once the selection holds still: for the
    /// assistant, while it is open, and for the count of selected words.
    private func readVisualSelectionSoon() {
        let pending = selectionRead
        pending.task?.cancel()
        pending.id += 1
        let readID = pending.id
        pending.task = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let tipTapCoordinator else { return }
            if showingAgentWorkspace {
                // The document whose page is asked, which its answer is
                // kept with.
                let document = selectedWorkspaceDocumentID
                tipTapCoordinator.getSelectedText { text in
                    // Only the latest read: one from before a switch of
                    // document would hand the assistant the last one's words.
                    guard readID == pending.id else { return }
                    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    focusFeed.setVisualSelection(text, in: document)
                }
            }
            // The page's selection as WebKit reads it, a line break a
            // break: words across one are two.
            tipTapCoordinator.getSelectionString { text in
                Task {
                    // Counted off the main thread: a selection can be the
                    // whole writing.
                    let count = await Task.detached(priority: .utility) {
                        WritingStatistics.words(inPlainText: text)
                    }.value
                    // Only the latest read: a count of a large selection can
                    // finish after a newer one, a deletion or a change of
                    // document.
                    guard readID == pending.id, isEditingVisually else { return }
                    let selected = count > 0 ? count : nil
                    if status.selectedWordCount != selected { status.selectedWordCount = selected }
                }
            }
        }
    }

    /// Read in `body`: the text only by whether it holds anything, which
    /// changes far less often than the text (`WritingProse.hasContent`).
    private var hasSavableContent: Bool {
        prose.hasContent
            || [title, subtitle, author, tags, seriesName, summary, footnotes]
                .contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || !keyScriptures.isEmpty
    }

    private var windowTitle: String {
        if !hasLoaded, let id = request.devotionalID, let row = WritingEditorLoad.row(id, in: model) {
            return row.title
        }
        return title.isEmpty ? "New Writing" : title
    }

    var body: some View {
        // Text set by anything but the page draws the editor again, which
        // hands it to the page and the Markdown view (`WritingProse`).
        #if DEBUG || LAMP_MEASURE
        let _ = model.writings.summaries.recording?.tally.editorBodies += 1
        #endif
        let _ = prose.hostRevision
        let _ = workspace.hostRevision
        // A draft keeps its initial ID, so loading it must change the task key too.
        let loadedID = hasLoaded ? LampExactID(identifier) : nil
        GeometryReader { geometry in
            let usesSidePane = showsDetails || showingAgentWorkspace
            let dividerWidth = 1.0
            let minimumEditorWidth = 360.0
            let preferredSidebarWidth = showingAgentWorkspace ? agentWidth : detailsWidth
            let desiredMinimumSidebarWidth = showingAgentWorkspace ? 360.0 : 240.0
            let fullWidth = Double(geometry.size.width)
            // Too narrow for the writing and the pane side by side — beside
            // Writing's list the editor has no least width, so the window
            // never grows for it — the pane floats over the writing at its
            // least width, as the list floats over the editor. In a window
            // of its own the editor has a least width, and the pane narrows
            // beside the writing instead.
            let paneFloats = usesSidePane && minimumWidth == nil
                && fullWidth < minimumEditorWidth + desiredMinimumSidebarWidth + dividerWidth
            let maximumSidebarWidth = paneFloats
                ? min(desiredMinimumSidebarWidth, fullWidth)
                : max(fullWidth - minimumEditorWidth - dividerWidth, 0)
            let minimumSidebarWidth = min(desiredMinimumSidebarWidth, maximumSidebarWidth)
            let sidebarWidth = usesSidePane
                ? min(max(preferredSidebarWidth, minimumSidebarWidth), maximumSidebarWidth)
                : 0
            let editorWidth = paneFloats
                ? fullWidth
                : max(fullWidth - sidebarWidth - (usesSidePane ? dividerWidth : 0), 0)
            ZStack(alignment: .trailing) {
                contentColumn
                    // Horizontal editor toolbars have a much wider intrinsic
                    // content size than the document. Give the complete editor
                    // column its exact share of the split so those ScrollViews
                    // scroll inside this viewport instead of expanding beneath
                    // the sidebar.
                    .frame(width: editorWidth, height: geometry.size.height)
                    .clipped()
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 0) {
                if usesSidePane {
                    if paneFloats {
                        Divider()
                    } else {
                        PaneResizeHandle(
                            axis: .horizontal,
                            preferredSize: showingAgentWorkspace ? $agentWidth : $detailsWidth,
                            displayedSize: sidebarWidth,
                            minimumSize: minimumSidebarWidth,
                            maximumSize: maximumSidebarWidth
                        )
                    }
                }
                ZStack {
                    if showingAgentWorkspace, !isTurnedAway {
                        // In a scope of its own: it is handed the text, and
                        // only it draws again for the page's report.
                        #if DEBUG
                        if let standIn = model.writings.summaries.testRecording?.assistantPane {
                            standIn()
                        } else {
                            OwnObservationScope { agentWorkspacePane }
                        }
                        #else
                        OwnObservationScope { agentWorkspacePane }
                        #endif
                    }
                    // Kept in the view tree whether it is shown or not.
                    // Taking it out had AppKit validate the toolbar and draw
                    // every button disabled for about 200ms: measured as a
                    // 1.9 dip in the title bar's brightness on each close and
                    // 5.4 where the assistant displaced it, against 0.01 for
                    // putting it back. Zero width rather than removal also
                    // lets the pane slide, as the writing list does
                    // (`LampPaneWidth`).
                    OwnObservationScope {
                        if mount.fields {
                            detailsPane
                                .opacity(showingAgentWorkspace ? 0 : 1)
                                .allowsHitTesting(!showingAgentWorkspace)
                                .accessibilityHidden(showingAgentWorkspace)
                                #if DEBUG || LAMP_MEASURE
                                .onAppear { model.writings.summaries.testRecording?.mounted.append(.fields) }
                                #endif
                        } else {
                            Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                }
                .frame(width: sidebarWidth, height: geometry.size.height)
                .clipped()
                // A side pane, so it recedes one step from the writing, as the
                // slide studio's inspector does.
                .background(Color.lampPaneGround)
                .accessibilityHidden(!usesSidePane)
                // Closed, it is still in the tree at no width, and clipping
                // hides only what it draws: its content went on taking the
                // clicks meant for the writing's trailing edge, so the tab
                // bar's workspace buttons did nothing with both panes shut.
                .allowsHitTesting(usesSidePane)
                }
                .shadow(color: .black.opacity(paneFloats ? 0.18 : 0), radius: 8)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            // The side pane's flags: `showsDetails` is kept in defaults, so
            // the reveal is animated from the value rather than left to the
            // toggle's transaction (see `Animation.lampPaneReveal`). The
            // width itself is not in the list, so dragging the divider still
            // follows the pointer exactly.
            .animation(.lampPaneReveal, value: [showsDetails, showingAgentWorkspace])
            .preference(key: WritingAssistantOpenKey.self, value: showingAgentWorkspace)
            .clipped()
        }
        .modifier(WritingPageReadiness(
            page: visualPage, loaded: hasLoaded, visual: isEditingVisually, find: find, markdown: markdownFinder
        ))
        .background {
            if hasLoaded, !isTurnedAway {
                OwnObservationScope {
                    Color.clear.onChange(of: mount.stage, initial: true) { _, drawn in
                        observeMount(drawn)
                    }
                }
            }
        }
        // In place it asks for neither: the library window's size is its own.
        .frame(minWidth: minimumWidth, minHeight: minimumWidth == nil ? nil : 540)
        // The writing deleted on another device, said above the editor,
        // which stays open on it; and a writing this editor's save put back,
        // said above it in a window of its own: in place, Writing says it.
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if isGoneElsewhere || isDeletedHere {
                    WritingGoneElsewhereNotice(model: model, moduleID: moduleID, deletedHere: isDeletedHere) { done?.gone?() }
                }
                if minimumWidth != nil { WritingPutBackNotice(writingID: identifier) }
            }
        }
        // The save state is said once, in the status bar beneath the
        // writing, where its conflict buttons sit. The title bar carried it
        // too, so a quiet document said "Up to date" twice.
        .navigationTitle(windowTitle)
        // The toolbar is the host's, kept across writings: a toolbar made
        // again for each writing was most of what opening one cost.
        .modifier(WritingEditorChromeFeed(chrome: chrome, token: chromeToken, state: { toolbarState }))
        // One editor per writing: asked for while another editor has it, this
        // one goes, before anything is loaded or typed into it, and that one
        // is brought forward, with its assistant if this was asked to show
        // it. Claimed by the request's id as the editor appears, before it
        // loads, so a turned-away editor never mounts an assistant that would
        // write the workspace.
        .modifier(OpenWritingEditorRegistration(writingID: claimedWritingID, editor: editorClaim) { id in
            isTurnedAway = true
            if request.opensAgentPane {
                NotificationCenter.default.post(name: .lampShowWritingAssistant, object: id)
            }
            DispatchQueue.main.async { done?.action() }
        })
        .task(id: request) {
            guard !isTurnedAway else { return }
            editorMode = visualPage.failed(selectedWorkspaceDocumentID) ? .markdown : .visual
            await load()
            guard hasLoaded, !Task.isCancelled, !isLeaving, !isTurnedAway else { return }
            chrome?.claim(chromeToken, state: toolbarState, actions: toolbarActions, review: reviewSession)
        }
        .task(id: loadedID) {
            guard loadedID != nil, !isTurnedAway else { return }
            #if DEBUG || LAMP_MEASURE
            model.writings.summaries.testRecording?.deckMonitors.append(identifier)
            #endif
            await monitorLinkedPresentationDecks()
        }
        .task(id: loadedID) {
            guard loadedID != nil, !isTurnedAway else { return }
            // Before the first look, so a closed tab is never drawn and then
            // taken away. A writing opens on its prose.
            closedTabs = WritingClosedTabs().closed(inWriting: identifier)
            proseTabIsClosed = false
            changedWhileClosed = []
            #if DEBUG || LAMP_MEASURE
            model.writings.summaries.testRecording?.workspaceMonitors.append(identifier)
            #endif
            await monitorWorkspaceDocuments()
        }
        // The autosave, the count and the review marks follow the text in a
        // view of their own, which is all a surface's report draws; so do
        // the documents' saves, and what the assistant is told is open.
        .background(textFollower)
        .background(WorkspaceSaveFollower(workspace: workspace) { saveDirtyWorkspaceDocuments() })
        // Only while the assistant is open to be told: it is worked out
        // afresh as it opens, and a message is sent with the focus as it
        // is then (`currentFocus`).
        .background {
            if showingAgentWorkspace {
                WritingFocusFollower(focus: { editorFocus }, feed: focusFeed)
            }
        }
        .onAppear {
            chatPlaceOpener.open = { place, words in showChatPlace(place, words: words) }
            // Quitting saves what the page has reported at once, then waits
            // on the page's text and saves what that brings, counted from
            // before the read (`LampPendingWrites.leave`).
            LampPendingWrites.shared.register(pendingWritesID) { leaveEditor() }
        }
        .onDisappear {
            leavePlace()
            // The closure holds this view's state, which holds the opener.
            chatPlaceOpener.open = nil
            // The toolbar's closures hold it too; the next editor may have
            // claimed the toolbar already, and keeps it.
            chrome?.release(chromeToken)
            LampPendingWrites.shared.unregister(pendingWritesID)
            editorIsGone = true
            draftEditors?.drafts.remove(LampExactID(identifier))
            // A keep running as it leaves, or one the way out's last save
            // starts, leaves the editor clean once it finishes.
            let keepsAtLeaving = keepsBegun
            let keepingAtLeaving = newerCopy != nil
            // Asked no more what is stored: what it leaves is waited for.
            writingHold?.leave()
            let places = places, left = identifier
            // What the page has reported is saved at once, so it never waits
            // on a page that stalls. What the page's last read brings is
            // saved once it is in, and the hold is given up after that save.
            leaveEditor {
                // One still to be recorded can ask for the writing's save.
                await UnrecordedDocumentSaves.shared.retry(identifier)
                // Whatever is still going reads the hold's mark of a Delete
                // here as every save does. Given up, the hold keeps that mark
                // for any save still to come.
                await wordsInFlight.settled(within: .seconds(120))
                // Words that landed nowhere by now have only this.
                keepUnsavedProse(finishing: true)
                await workspace.exit.waitForRecovery()
                // What it leaves unstored is said to a Share or Export
                // waiting on its way out.
                places?.finishedLeaving(left, savedAs: heldRevision == nil ? nil : WritingDestination(
                    id: LampExactID(identifier), module: LampExactID(moduleID)
                ))
                let kept = keepingAtLeaving || keepsBegun != keepsAtLeaving
                writingHold?.release(leaving: kept ? .newerCopy : leavingVerdict)
            }
        }
        #if DEBUG || LAMP_MEASURE
        .onAppear {
            let controls = LampMeasure.EditorControls(
                pageScope: pageScope,
                writingID: request.devotionalID,
                documentIDs: { workspaceDocuments.map(\.id) },
                tabs: { (shownTabs, selectedWorkspaceDocumentID) },
                select: { selectWorkspaceDocument($0) },
                save: { saveActiveDocument() },
                decks: { linkedPresentationDecks.map(\.id) },
                restore: {
                    restoreOffer.map { offer in
                        {
                            restoreOffer = nil
                            takeRestore(offer)
                        }
                    }
                },
                restoreRefusal: { refusedRestore },
                quit: { leaveEditor() },
                create: { createWorkspaceDocument(named: $0) },
                recoverySource: { recoverySource },
                useFile: { acceptExternalWorkspaceDocument($0) },
                showMarkdown: { switchEditorMode(to: .markdown) },
                showsAssistant: { showingAgentWorkspace },
                showsDetails: { showsDetails && !showingAgentWorkspace },
                showsMarkdown: { editorMode == .markdown },
                folds: $foldedOpen,
                text: { prose.currentText },
                pageAnswers: pageAnswers,
                keepingFailed: { keepingFailed },
                tryAgain: { if let newerCopy { keepEdits(over: newerCopy) } }
            )
            model.writings.summaries.testRecording?.editorAppeared?(controls)
            LampMeasure.writingEditorAppeared(controls)
        }
        #endif
        .focusedSceneValue(\.writingFind, find)
        // What ⌘S saves is whatever is open here: the writing, or the
        // workspace file in front of it. Offered with nothing to save too
        // (`SaveRow`).
        .modifier(TakesSave(canSave: true, save: saveActiveDocument))
        // What is selected when the agent pane opens, or another document is
        // shown, has had no change of selection to report it.
        .onChange(of: showingAgentWorkspace) { _, _ in
            readVisualSelectionSoon()
        }
        // The writing's review marks, followed while it is open and marks
        // are shown; another writing, or marks turned off, starts again.
        // What an editor closed before its record could be written left
        // behind. Nothing else is coming for these: the writing is saved.
        // Keyed on what is open as well as the writing: a restore left
        // owed in one document is tried again when the writer comes back
        // to it, not only when they open the writing afresh.
        .task(id: reviewKey) {
            retryOwedRecords()
        }
        .task(id: reviewFollowing) { await followReviewMarks() }
        // Marks off and on again: a record that could not be written
        // while they were off can be written now.
        .onChange(of: showsReviewMarks) { _, shown in if shown { retryOwedRecords() } }
        // The same page shows the writing and the Markdown documents
        // beside it. The page draws the writing's marks only: a document's
        // are drawn in the Markdown editor, where the words the marks were
        // made of are the words on screen.
        // The page draws whatever is open, so its marks change with the
        // document rather than going away with it.
        .onChange(of: selectedWorkspaceDocumentID) { _, _ in
            guard let tipTapCoordinator else { return }
            showReviewMarks(showsReviewMarks && reviewKey != nil, on: tipTapCoordinator)
        }
        .confirmationDialog(
            "Restore the original wording?",
            isPresented: Binding(
                get: { restoreOffer != nil },
                set: { if !$0 { restoreOffer = nil } }
            ),
            presenting: restoreOffer
        ) { offer in
            Button("Restore") {
                restoreOffer = nil
                takeRestore(offer)
            }
            Button("Cancel", role: .cancel) { restoreOffer = nil }
        } message: { offer in
            Text(offer.message)
        }
        .alert(
            "That wording can’t be put back",
            isPresented: Binding(
                get: { refusedRestore != nil },
                set: { if !$0 { refusedRestore = nil } }
            ),
            presenting: refusedRestore
        ) { _ in
            Button("OK", role: .cancel) { refusedRestore = nil }
        } message: { reason in
            Text(reason)
        }
        .modifier(RestoreNotRecordedAlert(isPresented: $restoreNotRecorded))
        // Published only when the writings change, so this is not asked on
        // every keystroke. The new value is passed in: read off the model
        // here, it would still be the old one.
        .onReceive(model.writings.changes, perform: writingsChanged)
        // A save can precede the first drawing of the Details fields.
        .onReceive(model.$editableModules) { modules in
            if let current = modules.first(where: { LampExactID.same($0.id, moduleID) }),
               current.name != moduleName {
                moduleName = current.name
            }
        }
        // A Delete here of this writing closes the editor first, and the
        // deletion waits for its way out (`LibraryModel.deletePersonalDevotional`).
        .onReceive(model.writingsToClose, perform: closeIfDeletedHere)
        // A turn's notification clicked: the assistant, where its reply or
        // what it waits on is.
        .onReceive(Self.assistantAsked, perform: showAssistant(asked:))
        // Turned off while the agent's pane is open: it closes, and the
        // details take its place as they would on closing it by hand.
        .onChange(of: aiFeaturesEnabled) { _, enabled in
            if !enabled, showingAgentWorkspace {
                withAnimation(.lampPaneReveal) {
                    showingAgentWorkspace = false
                    showsDetails = true
                }
            }
        }
        .onChange(of: selectedWorkspaceDocumentID) {
            focusFeed.setVisualSelection("", in: selectedWorkspaceDocumentID)
            status.selectedWordCount = nil
            readVisualSelectionSoon()
        }
        .sheet(isPresented: $showingAudioRecorder) {
            DevotionalAudioRecorderView(store: storeAndInsertMedia)
        }
        .sheet(item: $revisionHistoryRequest) { request in
            DevotionalAgentRevisionHistoryView(
                documentTitle: request.documentTitle,
                revisions: request.revisions, recoverySource: recoverySource
            ) { markdown in
                restoreRevision(markdown, request: request)
            }
        }
        .sheet(isPresented: $showingNewWorkspaceDocument) {
            NewWorkspaceMarkdownDocumentSheet { proposedName in
                createWorkspaceDocument(named: proposedName)
            }
        }
    }

    private var textFollower: WritingTextFollower {
        WritingTextFollower(
            prose: prose,
            workspace: workspace,
            documentID: selectedWorkspaceDocumentID,
            fields: fieldsBesideText,
            canSave: hasSavableContent && newerCopy == nil && !isDeletedHere,
            autosave: autosave,
            count: countActiveText,
            textChanged: { reviewSession.textChanged($0) }
        )
    }

    /// Autosave starts after any authored field has content. A newly
    /// opened, untouched editor still never leaves an empty writing behind.
    private func autosave() async {
        guard isDirty, hasSavableContent, newerCopy == nil, !isDeletedHere else { return }
        #if DEBUG
        model.writings.summaries.testRecording?.autosavesBegun += 1
        defer { model.writings.summaries.testRecording?.autosavesOver += 1 }
        #endif
        try? await Task.sleep(for: .milliseconds(1_500))
        guard !Task.isCancelled else { return }
        #if DEBUG
        model.writings.summaries.testRecording?.autosavesDue += 1
        if model.writings.summaries.testRecording?.holdsAutosaves == true { return }
        #endif
        // A save still going has its copy from before this typing, and
        // `save()` would do nothing. Tried once when it ends, however it
        // ends: a store that keeps failing is tried again by the next edit.
        await writes.waitUntilIdle()
        // Saved another way in the meantime, there is nothing to write: the
        // same words again would only give the writing a later time.
        guard !Task.isCancelled, isDirty else { return }
        save()
    }

    /// Counted as the text settles rather than in the status bar's own body,
    /// so a keystroke does not measure the document. The pause is what keeps
    /// it off the typing path; a count that lands a moment after the typing
    /// stops reads the same as one that kept up with it.
    private func countActiveText() async {
        if hasMeasuredStatistics {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
        }
        // Counted off the main thread as well as off the typing path.
        // Measured with `-O` over writing from the corpus: 1.3ms for a
        // 10KB writing, 4.1ms for 30KB, around 10ms for 70KB. Even once
        // per pause, a 70KB writing would drop a frame counting itself.
        let text = activeText
        let measured = await Task.detached(priority: .utility) {
            WritingStatistics.measuring(markdown: text)
        }.value
        guard !Task.isCancelled else { return }
        status.statistics = measured
        hasMeasuredStatistics = true
    }

    /// The assistant's pane, drawn inside `OwnObservationScope`: it reads
    /// the writing's text, which the editor's own `body` must not.
    private var agentWorkspacePane: some View {
        let owner = identifier
        return DevotionalAgentWorkspaceView(
            libraryRootURL: model.library.rootURL,
            bundledModulesArchiveURL: LampBundledModules.archiveURL,
            devotionalID: identifier,
            editorToken: editorClaim.token,
            devotionalTitle: title,
            setupContentsReady: { mount.status },
            draft: prose,
            recoverySource: recoverySource,
            contextDocument: agentContextDocument,
            editorFocus: focusFeed.focus,
            currentFocus: { editorFocus },
            reviewNote: reviewSession.agentNote,
            importDraft: { importedDraft in
                guard LampExactID.same(owner, identifier) else { return }
                // Held before anything else runs: the turn's marks are
                // anchored in it, and typing before the next settle would
                // otherwise keep it from this editor's carries and clears.
                reviewSession.holds(importedDraft)
                documentLineage += 1
                content = importedDraft
                // The writing itself changed: its tab is shown again, unlike
                // a companion's.
                proseTabIsClosed = false
                // Saved now rather than on the next autosave. A crash in
                // between left the library holding the version the workspace
                // had just moved away from, and the next open read that as
                // the writer's newer text and put it back — undoing the undo.
                save()
            },
            // Asked before a draft, an undo or a restore replaces the
            // writing, so typing the page has not reported yet is in
            // `content` first, and is read from it directly rather than after
            // the pane hears of the change.
            readEditorPage: { await readPage() },
            editorWriting: { [prose] in prose.currentText },
            chatTurn: Binding(
                get: { reportedChatTurn },
                set: { turn in
                    guard LampExactID.same(owner, identifier) else { return }
                    reportedChatTurn = turn
                    // Joining or leaving a pane is only an attribution
                    // change. It cannot start or finish verification.
                    if turn != agentChatTurn {
                        workspace.observations?.invalidateTurn()
                        refreshWorkspaceDocuments()
                        agentChatTurn = turn
                    }
                }
            ),
            observeCompanions: { ending, starting in
                guard LampExactID.same(owner, identifier) else { return }
                // SwiftUI can coalesce two changes. Look synchronously
                // before the provider starts and when the model ends it.
                let observer = workspace.observe(in: workspaceURL)
                observer.boundary(ending: ending, starting: starting) {
                    lookAtWorkspace(underTurn: ending, pageTextIsIn: false, read: readWorkspaceHere())
                }
                agentChatTurn = starting
            }
        )
        // Its chat links to this writing's documents open here, in their tabs
        // (`WritingChatLinksPlan.md`).
        .environment(\.writingChatDocuments, chatDocuments)
        .environment(\.writingChatPlaceOpener, chatPlaceOpener)
        .id(identifier)
    }

    /// Observe the commit of the page with its document, then each row
    /// as it arrives. A window closed during a commit has nothing to add.
    private func observeMount(_ drawn: WritingEditorMount) {
        #if DEBUG || LAMP_MEASURE
        let probe = model.writings.summaries.testRecording?.mountCommitted
        guard drawn != .details || probe != nil else { return }
        #else
        guard drawn != .details else { return }
        #endif
        onNextIdle { _ in
            @MainActor func advance() {
                guard !editorIsGone, !isLeaving, !isTurnedAway, mount.stage == drawn else { return }
                mount.stage.committed(drawn)
            }
            #if DEBUG || LAMP_MEASURE
            if let probe { return probe(drawn, advance) }
            #endif
            advance()
        }
    }

    /// Everything that belongs to the document itself: the writing surface and
    /// the status bar beneath it. The details and agent sidebars sit outside
    /// this, since they are about the document rather than part of it.
    private var contentColumn: some View {
        VStack(spacing: 0) {
            // Only once there is more than the writing itself to move
            // between. With the prose alone, a rank holding one tab was a
            // third band of chrome over the page; making, opening and
            // revealing workspace files are in the toolbar's Workspace menu.
            if !workspaceDocuments.isEmpty {
                documentTabBar
                Divider()
            }

            editorPane

            Divider()
            OwnObservationScope {
                if mount.status {
                    WritingEditorStatusBar(
                        status: status,
                        prose: prose,
                        fields: fieldsBesideText,
                        hasLoaded: hasLoaded,
                        hasSavableContent: hasSavableContent,
                        isNewWriting: request.devotionalID == nil,
                        keepingFailed: keepingFailed,
                        newerCopy: newerCopy,
                        keptEdits: keptEdits,
                        workspace: workspace,
                        activeDocumentID: selectedWorkspaceDocumentID,
                        workspaceDocumentError: workspaceDocumentError,
                        isEditingVisually: isEditingVisually,
                        tryAgain: { keepEdits(over: $0) }
                    )
                    #if DEBUG || LAMP_MEASURE
                    .onAppear { model.writings.summaries.testRecording?.mounted.append(.status) }
                    #endif
                } else {
                    // The status row is one line at the system subheadline size.
                    Text(" ").modifier(WritingStatusLine()).hidden().accessibilityHidden(true)
                }
            }
        }
        .sheet(isPresented: $showingRecoveryCopies) {
            WorkspaceRecoverySheet(
                source: recoverySource, queue: model.writingRecoveries
            )
        }
    }

    /// The Reader's tab height, so the two ranks line up.

    /// The documents open for this writing, drawn as the reader and Search
    /// draw their tabs: the rank shares the bar's width, the open one is a
    /// raised rounded tab, and a resting tab is divided from the next by a
    /// hairline.
    ///
    /// Every button here sits at the trailing edge, outside the rank and so
    /// out of the scroll. Making a new file was at the end of the rank, as
    /// the reader's new-tab button used to be; it moved with the reader's,
    /// because a button that scrolls away with the tabs is a button you
    /// cannot reach when you have most need of it.
    private var documentTabBar: some View {
        HStack(spacing: 0) {
            documentTabRank
            tabSeparator
            workspaceControls
        }
        .frame(height: LibraryTabStrip.height)
        .writingPaneRow(.page, pageRowIndex(.tabs))
        // The `Divider()` under it draws the line, as the one under the
        // assistant's header does, so the two lines meet across the window.
        .background { LibraryTabBarTrack(drawsBottomLine: false) }
    }

    /// One step per press. Use the same handoff as a click so the outgoing
    /// page's final text goes to its own document.
    static func stepDocument(from selected: String?, in tabs: [String?], forward: Bool,
                             event: NSEvent?, select: (String?) -> Void) {
        if event?.type == .keyDown, event?.isARepeat == true { return }
        guard let id = LibraryTabStrip.neighbour(of: selected, in: tabs, forward: forward) else { return }
        select(id)
    }

    /// The rows across the top of the page, from the top, each paired with
    /// the assistant's row at its place (`WritingPaneRows`). The format bar
    /// is always there, the visual editor's or the Markdown one's.
    private enum PageRow {
        case tabs
        case conflict
        case find
        case format
    }

    private func pageRowIndex(_ row: PageRow) -> Int? {
        var rows: [PageRow] = []
        if !workspaceDocuments.isEmpty { rows.append(.tabs) }
        if activeWorkspaceDocument?.hasExternalConflict == true { rows.append(.conflict) }
        if find.isVisible { rows.append(.find) }
        rows.append(.format)
        return rows.firstIndex(of: row)
    }

    private var documentTabRank: some View {
        // Pass the selection into the scroll reader as a value. The order
        // and width of the tabs can stay the same across a step.
        let selected = selectedWorkspaceDocumentID
        return HStack(spacing: 0) {
            GeometryReader { proxy in
                let available = proxy.size.width - LibraryTabStrip.inset
                let ids = shownTabs
                let width = LibraryTabStrip.cellWidth(
                    available: available, count: ids.count
                )
                ScrollViewReader { scroller in
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(Array(ids.enumerated()), id: \.offset) { index, id in
                                documentTab(
                                    id: id,
                                    // The next tab decides the hairline: one is
                                    // drawn only between two resting tabs, since
                                    // beside a raised or hovered one it would cut
                                    // into that tab's shape.
                                    nextID: index + 1 < ids.count ? ids[index + 1] : nil,
                                    isLast: index + 1 == ids.count,
                                    width: width
                                )
                            }
                        }
                        .padding(.leading, LibraryTabStrip.inset)
                        .frame(height: LibraryTabStrip.height)
                    }
                    .scrollIndicators(.never)
                    // One stepped to off the edge is brought into view, as
                    // the reader's are.
                    .onChange(of: selected) { _, id in
                        guard let index = ids.firstIndex(of: id) else { return }
                        var animation: Animation? = .easeOut(duration: 0.15)
                        #if DEBUG
                        // Off-screen tests inspect the final layout without a display clock.
                        if model.writings.summaries.testRecording != nil { animation = nil }
                        #endif
                        withAnimation(animation) { scroller.scrollTo(index) }
                    }
                }
            }
            // The button that adds to the rank stays at its trailing edge
            // rather than scrolling away with the tabs, as the reader's does.
            tabBarButton(
                "New Markdown File",
                systemImage: "plus",
                help: "Create a companion Markdown file"
            ) { showingNewWorkspaceDocument = true }
            .frame(width: LibraryTabStrip.newTabButtonWidth)
        }
        .frame(height: LibraryTabStrip.height)
    }

    /// What belongs to the workspace rather than to the rank, kept where it
    /// cannot scroll out of reach: the writing's files, to open one whose
    /// tab is closed, with the panel and the Finder below them.
    private var workspaceControls: some View {
        Menu {
            workspaceFilesMenuItems
        } label: {
            Label("Files", systemImage: "doc.on.doc")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .help("Open one of this writing's files")
        .padding(.horizontal, 10)
    }

    /// The writing's files as its tabs name them, closed ones included, then
    /// the ways to add one. Shared by the tab bar's menu and the toolbar's,
    /// so the two cannot drift apart. The Finder panel and Reveal come last:
    /// they reach the whole workspace, which is seldom what is wanted.
    private var workspaceFilesMenuItems: some View {
        WritingWorkspaceFilesMenuItems(state: workspaceMenuState) { toolbarActions }
    }

    /// The tabs the rank draws (`WritingWorkspaceTabs.shown`).
    private var shownTabs: [String?] {
        WritingWorkspaceTabs.shown(
            documents: workspaceDocuments.map {
                WritingWorkspaceTabs.Document(
                    id: $0.id,
                    needsShowing: $0.isDirty || $0.hasExternalConflict || $0.errorMessage != nil
                )
            },
            closed: closedTabs,
            proseIsClosed: proseTabIsClosed,
            selected: selectedWorkspaceDocumentID
        )
    }

    private var tabSeparator: some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1)
    }

    /// One of the workspace controls at the end of the rank, drawn as a cell of
    /// the rank rather than as a button on top of it.
    private func tabBarButton(
        _ title: String,
        systemImage: String,
        help: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: LibraryTabStrip.height)
                .background(
                    hoveredTabBarButton == title
                        ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                    ignoresSafeAreaEdges: []
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .disabled(!isEnabled)
        .onHover { isHovering in
            hoveredTabBarButton = isHovering
                ? title : (hoveredTabBarButton == title ? nil : hoveredTabBarButton)
        }
        .help(help)
    }

    /// One document as the rank draws it, with the measures, the raised
    /// shape, the hairline and the close button the reader's and Search's
    /// tabs use — and arranged as they arrange theirs, so a click anywhere
    /// on a tab chooses it.
    ///
    /// What is this rank's own is what a tab here *is*: a file, so it can be
    /// unsaved or in conflict with what is on disk, and the writing's own
    /// prose is always first and cannot be closed. The accent underline the
    /// old cells wore is gone — the open tab is raised instead, which is how
    /// macOS has drawn window tabs since Finder and Safari took this shape.
    private func documentTab(
        id: String?,
        nextID: String??,
        isLast: Bool,
        width: CGFloat
    ) -> some View {
        let document = id.flatMap { documentID in
            workspaceDocuments.first { $0.id == documentID }
        }
        let title = document.map(title(of:)) ?? "Main Prose"
        let hasConflict = document?.hasExternalConflict ?? false
        let conflictWording = document.flatMap { document in
            document.hasExternalConflict
                ? WorkspaceConflictWording.of(removed: document.wasRemovedExternally) : nil
        }
        let canClose = WritingWorkspaceTabs.canClose(id, shown: shownTabs)
        let isSelected = selectedWorkspaceDocumentID == id
        let isHovered = hoveredDocumentTab == HoveredDocumentTab(id: id)
        // Only between two tabs that are both at rest: beside the raised tab
        // or a hovered one it would cut into that tab's shape.
        let next = nextID ?? nil
        let showsSeparator = !isLast && !isSelected && !isHovered
            && next != selectedWorkspaceDocumentID
            && HoveredDocumentTab(id: next) != hoveredDocumentTab

        return ZStack {
            // The whole cell chooses the document. Laid out as siblings
            // instead, the close button's corner of the tab answered no
            // click at all, and on a tab that cannot be closed that corner
            // was simply dead.
            Button {
                selectWorkspaceDocument(id)
            } label: {
                HStack(spacing: 5) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    // Beside the title rather than at the cell's trailing
                    // edge: a tab is as wide as the bar divided by the
                    // documents open, and a mark that far from its own title
                    // reads as belonging to the tab after it.
                    //
                    // A file's state, which a reader tab has no equivalent of
                    // and which is why this rank is not simply `LibraryTabBar`.
                    if hasConflict {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .accessibilityLabel("File conflict")
                            .help(conflictWording?.help ?? "")
                    } else if let document {
                        CompanionUnsavedMark(workspace: workspace, id: document.id)
                    } else {
                        ProseUnsavedMark(status: status, prose: prose, fields: fieldsBesideText, hasLoaded: hasLoaded)
                    }
                }
                // Room for the close button at the leading edge, and as much
                // at the trailing edge so the title stays centred.
                .padding(.horizontal, 22)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Siblings rather than nested: a Button inside another Button's
            // label is a fight over the click.
            if canClose, conflictWording == nil {
                HStack {
                    LibraryTabCloseButton(title: title) { closeTab(id) }
                        .opacity(isHovered ? 1 : 0)
                        .help("Close this tab")
                    Spacer(minLength: 0)
                }
                .padding(.leading, 6)
            }
        }
        .font(.subheadline)
        .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        // The share it was given, and no more: padding outside this would
        // put the rank over the width it was measured for, so the last tab
        // would be clipped and the bar would scroll when everything fits.
        .frame(width: width, height: LibraryTabStrip.height)
        .background {
            LibraryTabShape(isSelected: isSelected, isHovered: isHovered)
                .padding(.vertical, LibraryTabStrip.verticalInset)
                .padding(.horizontal, 1)
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(width: 1, height: 14)
                .opacity(showsSeparator ? 1 : 0)
                .offset(x: 0.5)
        }
        .contentShape(Rectangle())
        .onHover { isHovering in
            let tab = HoveredDocumentTab(id: id)
            hoveredDocumentTab = isHovering
                ? tab : (hoveredDocumentTab == tab ? nil : hoveredDocumentTab)
        }
        .help(title)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .contextMenu {
            // Any tab's, not only the one in front: the mark is on the tab.
            if let conflictWording, let id {
                Button(conflictWording.useFile) { answerConflict(id, .useFile) }
                Button(conflictWording.keepMine) { answerConflict(id, .keepMine) }
                Divider()
            }
            // Not beside a conflict's answers: a tab in conflict does not
            // close until it is answered, and a removal's answer is itself
            // Close Tab.
            if canClose, conflictWording == nil {
                Button("Close Tab") { closeTab(id) }
            }
            if canTrash(id), let id {
                Divider()
                Button("Move to Trash…") { trashRequest = id }
            }
        }
    }

    /// Closes a tab, Main Prose's included, once the page's text is in.
    private func closeTab(_ id: String?) {
        // Closing the tab in front is a navigation of its own: a chat link
        // still waiting on the page's text does not then choose where the
        // editor lands.
        if selectedWorkspaceDocumentID == id { navigationTurn += 1 }
        afterPageText {
            onceThePageHasAnswered(id, until: Date().addingTimeInterval(2)) {
                closeAnsweredTab(id)
            }
        }
    }

    /// Whether the workspace's listing of companions holds `id`, so a look
    /// would put its document back if it were dropped.
    private func isListedCompanion(_ id: String) -> Bool {
        let listed = (try? DevotionalAgentWorkspaceFiles.companions(in: workspaceURL)) ?? []
        guard let document = workspaceDocuments.first(where: { $0.id == id }) else { return false }
        return !WorkspaceListing.matches([document.url], to: listed.map(\.url), in: workspaceURL).isEmpty
    }

    /// Whether `id` is a document the writer can move to the Trash: one of
    /// the writing's own, by the name sync keeps it under
    /// (`WorkspaceTextFileStore.moveToTrash`), and still on disk.
    private func canTrash(_ id: String?) -> Bool {
        guard let id, let document = workspaceDocuments.first(where: { $0.id == id }) else { return false }
        return reviewDocumentName(of: document) != nil && !document.wasRemovedExternally
    }

    private func tabTitle(_ id: String) -> String {
        workspaceDocumentTitles[id] ?? WorkspaceDocumentTitle.formatted(id)
    }

    /// Moves a document to the Trash once the page's text is in, so the
    /// writer's last words are in its history before it goes.
    private func moveToTrash(_ id: String) {
        if selectedWorkspaceDocumentID == id { navigationTurn += 1 }
        afterPageText {
            onceThePageHasAnswered(id, until: Date().addingTimeInterval(2)) {
                trashAnsweredDocument(id)
            }
        }
    }

    /// Saved first, as a close saves: the file then holds the writer's
    /// words, and the Trash keeps them. A document that will not save — the
    /// file changed under it, or the write failed — stays, and says why.
    ///
    /// The document then leaves the editor, in one stretch, so the look at
    /// the workspace never finds it here with its file gone, which it would
    /// record as the assistant's removal under a turn still running. The
    /// file goes on the workspace's owner, after any import sync is running
    /// there (`WorkspaceTextFileStore.moveToTrash`). If it cannot, the
    /// document comes back, and the window says why; nothing of the writer's
    /// is lost meanwhile, the file holding all of it.
    private func trashAnsweredDocument(_ id: String) {
        guard canTrash(id),
              let index = workspace.indexReadyToLeave(id, save: { saveWorkspaceDocument(id) }) else {
            workspaceDocumentError = "“\(tabTitle(id))” wasn’t moved to the Trash: save it, or answer its conflict, first."
            return
        }
        let document = workspaceDocuments[index]
        prepareObservations()
        let observer = workspace.observe(in: workspaceURL)
        guard let onDisk = observer.prepareTrash(document, turn: agentChatTurn) else {
            workspaceDocumentError = "“\(tabTitle(id))” wasn’t moved to the Trash: it can’t be read as text."
            return
        }
        let landing = WritingWorkspaceTabs.landing(afterClosing: id, shown: shownTabs)
        let wasClosed = closedTabs.contains(id)
        let turn = agentChatTurn
        workspaceDocumentError = nil
        trashing.insert(document.relativePath)
        workspaceDocuments.remove(at: index)
        closedTabs.remove(id)
        changedWhileClosed.remove(id)
        if selectedWorkspaceDocumentID == id { navigate(to: landing ?? nil) }
        // Quitting waits for the move and its record, as for any write. The
        // window's own close needn't: this holds none of the prose.
        LampPendingWrites.shared.begin()
        Task { [workspace = workspaceURL] in
            defer {
                trashing.remove(document.relativePath)
                LampPendingWrites.shared.end()
            }
            do {
                let publication = try await WorkspaceTextFileStore.moveToTrash(
                    document.url, in: workspace, expecting: onDisk
                )
                await observer.trashed(document, publication: publication, turn: turn)
            } catch {
                observer.invalidateTurn()
                // Back as it was, unless a look has found the file again
                // meanwhile and listed it afresh.
                if !workspaceDocuments.contains(where: { $0.id == id }) {
                    workspaceDocuments.append(document)
                    workspaceDocuments.sort {
                        $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
                    }
                    if wasClosed { closedTabs.insert(id) }
                }
                workspaceDocumentError = "“\(tabTitle(id))” wasn’t moved to the Trash: \(error.localizedDescription)"
                return
            }
        }
    }

    private func answerConflict(_ id: String, _ answer: WorkspaceConflictAnswer) {
        // Taking a removal closes the tab, which is a navigation of its own.
        if selectedWorkspaceDocumentID == id { navigationTurn += 1 }
        prepareObservations()
        workspace.answerConflict(
            id, answer, recovery: recoveryFiles,
            afterPageText: { afterPageText($0) },
            afterReadBack: { onceThePageHasAnswered(id, until: Date().addingTimeInterval(2), $0) },
            active: { !editorIsGone },
            refresh: refreshWorkspaceDocuments,
            useFile: acceptExternalWorkspaceDocument,
            keepMine: { saveWorkspaceDocument($0, intent: $1) }
        )
    }

    /// Text going to the page, from the host or a file taken from disk,
    /// makes a read made meanwhile out of date, and its answer is dropped:
    /// typing it held reaches the document only once that text's answer is
    /// in. So a step that acts on what was typed — a close, a conflict
    /// answered — waits for it first.
    /// A page that never answers leaves the step undone, to be asked for
    /// again, rather than taken unread; and a click is not acted on long
    /// after it, once the page does answer.
    private func onceThePageHasAnswered(
        _ id: String?, until deadline: Date, _ action: @escaping () -> Void
    ) {
        guard Date() < deadline else { return }
        guard holdsPage(for: id), let coordinator = tipTapCoordinator, coordinator.awaitingReadBack else {
            action()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            afterPageText { onceThePageHasAnswered(id, until: deadline, action) }
        }
    }

    /// With the page's text in. A file's unsaved words are saved first, with
    /// no question: a companion saves itself after a pause anyway, and there
    /// is no "don't save" anywhere in the editor. If the save finds the file
    /// changed meanwhile, or fails, the tab stays, and says why.
    ///
    /// A listed file's tab is hidden, its document still looked at; a file
    /// opened by hand is let go, as it is no part of the listing. The prose
    /// is the writing, saved at the editor's level whatever is in front.
    private func closeAnsweredTab(_ id: String?) {
        let shown = shownTabs
        guard WritingWorkspaceTabs.canClose(id, shown: shown) else { return }
        if let id {
            guard let index = workspace.indexReadyToLeave(id, save: { saveWorkspaceDocument(id) }) else { return }
            // Dropped only if the listing would not bring it back: a file
            // opened by hand that turns out to be a companion — opened before
            // the first look found it — is hidden like the rest.
            if workspaceDocuments[index].isHandOpened, !isListedCompanion(id) {
                workspaceDocuments.remove(at: index)
            } else {
                closedTabs.insert(id)
            }
        } else {
            proseTabIsClosed = true
        }
        if selectedWorkspaceDocumentID == id,
           let landing = WritingWorkspaceTabs.landing(afterClosing: id, shown: shown) {
            navigate(to: landing)
        }
    }

    /// Nothing to read first: the page being left is read as it is let go
    /// (`TipTapEditorCoordinator.detach`), into its own document.
    private func selectWorkspaceDocument(_ id: String?) {
        workspaceDocumentError = nil
        // The tab in front, chosen again, is a choice too: a chat link still
        // waiting to go elsewhere gives way to it.
        guard selectedWorkspaceDocumentID != id else {
            navigationTurn += 1
            return
        }
        navigate(to: id)
    }

    /// A navigation: the document in front changes, and any step still
    /// waiting on the page for an earlier one is moot.
    private func navigate(to id: String?) {
        navigationTurn += 1
        selectedWorkspaceDocumentID = id
    }

    /// Runs `action` once the page's text is in its documents: the page in
    /// front read, and every page of this editor still being let go answered
    /// (`PageReleaseReads`). With `latestOnly`, only if nothing was navigated
    /// to meanwhile: a click the writer has since moved on from does nothing.
    private func afterPageText(latestOnly: Bool = false, _ action: @escaping () -> Void) {
        let turn = navigationTurn
        // The pages being let go first, then the page in front, last before
        // `action`: typed into while the others answered, it is read after.
        func settle() {
            PageReleaseReads.shared.whenSettled(scope: pageScope) {
                collectVisualEditorText {
                    // A page let go while the one in front was read: its
                    // text too, before `action`.
                    guard !PageReleaseReads.shared.isOwed(scope: pageScope) else { return settle() }
                    guard !latestOnly || turn == navigationTurn else { return }
                    action()
                }
            }
        }
        // On the next turn, once SwiftUI has taken down any page a switch
        // just let go, so its read is owed before anything is checked.
        DispatchQueue.main.async { settle() }
    }

    /// The key a document's page goes by: this editor, then the document.
    /// This editor's own, fixed while it lives: `identifier` changes as a
    /// writing loads, after its first page may already be made.
    private func pageKey(_ documentID: String?) -> String {
        // The writing itself by a name no file can have, apart from a
        // workspace file that happens to be called draft.md.
        "\(pageScope)/\(documentID ?? "#writing")"
    }

    /// Whether the page held now is the one made for `documentID`. Just
    /// after a switch, until the next page reports ready, it is still the
    /// last document's.
    private func holdsPage(for documentID: String?) -> Bool {
        tipTapCoordinator?.documentKey == pageKey(documentID)
    }

    private var editorPane: some View {
        VStack(spacing: 0) {
            if let document = activeWorkspaceDocument, document.hasExternalConflict {
                WorkspaceConflictBar(
                    wording: .of(removed: document.wasRemovedExternally),
                    useFile: { answerConflict(document.id, .useFile) },
                    keepMine: { answerConflict(document.id, .keepMine) }
                )
                .writingPaneRow(.page, pageRowIndex(.conflict))
                .background(Color(nsColor: .controlBackgroundColor))
                Divider()
            }
            if find.isVisible {
                WritingFindBar(controller: find)
                    .writingPaneRow(.page, pageRowIndex(.find))
                    .background(Color(nsColor: .controlBackgroundColor))
                Divider()
            }
            // Outside the page's identity, which is the document's: inside
            // it, each tab made a format bar of its own, and the new bar
            // slid into place on every switch of tab.
            if isEditingVisually {
                // Drawn in a scope of its own, which is all a change of
                // style under the caret draws again
                // (`TipTapSelectionHolder`).
                formatRow { OwnObservationScope { visualFormattingToolbar } }
                Divider()
            }
            visualPage.surfaces(hasLoaded: hasLoaded, isMarkdown: activeDocumentIsMarkdown,
                                documentID: selectedWorkspaceDocumentID, showsMarkdown: activeEditorMode == .markdown) {
                // Each document gets its own undo history.
                visualEditorPane.id(selectedWorkspaceDocumentID ?? "")
            } markdown: {
                markdownEditorPane
            }
            .overlay {
                if isEditingVisually, selectedWorkspaceDocumentID == nil {
                    OwnObservationScope {
                        WritingTextProgress(start: editorStarted ?? windowStarted, ready: visualPage.finishedOpening)
                    }
                }
            }
        }
        .onChange(of: selectedWorkspaceDocumentID) { _, selected in
            // Whatever brought it to the front — its tab, the files menu, a
            // chat link — a closed tab is open again.
            if let selected {
                closedTabs.remove(selected)
            } else {
                proseTabIsClosed = false
            }
            changedWhileClosed.remove(selected)
            // A place asked for in a tab the writer has since left is not
            // shown when they come back to it.
            if let pending = pendingChatReveal, pending.documentID != selected { pendingChatReveal = nil }
            if let reveal = bodyReveal, reveal.documentID != selected { bodyReveal = nil }
        }
        .onChange(of: WritingWorkspaceTabs.closedPaths(closedTabs, in: workspaceDocuments)) { _, closed in
            WritingClosedTabs().setClosed(closed, inWriting: identifier)
        }
        // On the editor rather than its tab bar, which comes with the first
        // document. The last tab closes the window, so that the editor never
        // shows nothing.
        .modifier(StepsTabs(tabs: .init(kind: .document, count: shownTabs.count)) { forward in
            Self.stepDocument(from: selectedWorkspaceDocumentID, in: shownTabs, forward: forward,
                              event: NSApp.currentEvent, select: selectWorkspaceDocument)
        } close: {
            guard shownTabs.count > 1 else { return false }
            closeTab(selectedWorkspaceDocumentID)
            return true
        })
        .confirmationDialog(
            "Move “\(trashRequest.map(tabTitle) ?? "")” to the Trash?",
            isPresented: Binding(
                get: { trashRequest != nil },
                set: { if !$0 { trashRequest = nil } }
            ),
            presenting: trashRequest
        ) { id in
            Button("Move to Trash", role: .destructive) { moveToTrash(id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It will be removed from this writing on all your devices at the next sync. The Trash keeps a copy on this Mac.")
        }
        .onChange(of: editorMode) { _, _ in
            // Nor in a view made again for another mode, nor in a page kept
            // out of sight.
            pendingChatReveal = nil
            bodyReveal = nil
            tipTapCoordinator?.cancelReveal()
        }
    }

    // MARK: - Panes

    private var visualEditorPane: some View {
        // The document this page is made for: `onCoordinatorReady` is kept
        // from when the page was made, so it names that document.
        let pageDocumentID = selectedWorkspaceDocumentID
        let prose = prose
        let workspace = workspace
        return VStack(spacing: 0) {
            WritingPageHost(isShown: editorMode == .visual, follow: {
                if let pageDocumentID {
                    _ = workspace.documents.first { $0.id == pageDocumentID }?.text
                } else {
                    _ = prose.text
                }
            }) {
                TipTapEditorView(
                    markdownContent: pageTextBinding,
                    fontSize: editorFontSize,
                    mediaScopeID: identifier,
                    libraryRootURL: model.library.rootURL,
                    isVisible: editorMode == .visual,
                    mediaReferences: mediaReferences,
                    // A note written beneath the prose opens in a panel by its
                    // marker, which the page draws itself. A note kept in the
                    // Footnotes field isn't on the page for it to open, so the
                    // page reports the click and `revealFootnote` answers it.
                    footnoteClicks: .popover,
                    proseTypeface: writingTypeface,
                    // Each document has a page of its own, read as it is let go.
                    documentKey: pageKey(pageDocumentID),
                    opening: pageDocumentID == nil ? visualPage.opening : nil,
                    arrivals: pageDocumentID.map { id in
                        workspace.all.first { $0.id == id }?.arrivals ?? 0
                    } ?? prose.arrivals,
                    relinking: pageDocumentID == nil ? { prose.relinking } : nil,
                    onLoadFailure: {
                        guard pageDocumentID == selectedWorkspaceDocumentID else { return }
                        // No baseline exists to flush. Retire the page and
                        // invalidate any outstanding switch back to Visual.
                        if pageDocumentID == nil { visualPage.opening = nil }
                        visualPage.loadFailed(documentID: pageDocumentID)
                        modeRequest += 1
                        requestedEditorMode = nil
                        editorMode = .markdown
                        status.selectedWordCount = nil
                    },
                    onCoordinatorReady: { coordinator in
                        guard !visualPage.failed(pageDocumentID) else { return }
                        if pageDocumentID == nil { visualPage.opening = nil }
                        visualPage.coordinator = coordinator
                        // Only the opening waits. Coming back from another
                        // document must not restart an expired delay.
                        visualPage.loaded()
                        // Only the page made for the document it was asked in: the
                        // last document's page can still report ready after a switch.
                        if let pending = pendingChatReveal, pending.documentID == pageDocumentID,
                           pageDocumentID == selectedWorkspaceDocumentID {
                            pendingChatReveal = nil
                            coordinator.reveal(pending.marked)
                        }
                        // The writing's own page only. A companion document's
                        // page would take these marks, draw them wherever its
                        // text happened to match, and hand a press back as
                        // though it were the writing's — putting a restore
                        // into the writing from a file that is not it.
                        if reviewKey != nil { connectReviewMarks(to: coordinator) }
                        coordinator.onFootnoteNotInPage = { label in
                            revealFootnote(label)
                        }
                        coordinator.onSelectionChanged = { selection in
                            DispatchQueue.main.async {
                                // The page reports a selection with every
                                // keystroke, and this state is read by the format
                                // bar — so writing a value equal to the one held
                                // rebuilt the editor, its status bar and both
                                // surfaces for a caret that had moved one
                                // character. It carries which styles are on,
                                // nothing about where the caret is, so typing
                                // inside a paragraph reports the same state over
                                // and over: only a change of style is news.
                                if tipTapSelection.state != selection {
                                    tipTapSelection.state = selection
                                }
                                // What is selected does change with the caret, and
                                // this reads it on its own clock, a moment later.
                                readVisualSelectionSoon()
                            }
                        }
                        // Nothing should reach this editor's text once it has gone.
                        // The editor for the next document can report in first, so
                        // only the editor still held is let go.
                        coordinator.onDetached = { [weak coordinator] in
                            guard let coordinator, tipTapCoordinator === coordinator else { return }
                            visualPage.coordinator = nil
                            tipTapSelection.state = TipTapSelectionState()
                        }
                    }
                )
            }
        }
        // No colour here either. The page is transparent and shows whatever
        // is behind it, so a colour here would be the one it showed — and
        // the window's own ground is what every other surface shows.
    }

    private var visualFormattingToolbar: some View {
        DevotionalEditorToolbarScrollView {
            HStack(alignment: .center, spacing: 10) {
                editorControlGroup("Style") {
                    Menu {
                        Button("Paragraph") { tipTapCoordinator?.applyStyle(.paragraph) }
                        Divider()
                        Button("Heading 1") { tipTapCoordinator?.applyStyle(.heading1) }
                        Button("Heading 2") { tipTapCoordinator?.applyStyle(.heading2) }
                        Button("Heading 3") { tipTapCoordinator?.applyStyle(.heading3) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(visualStyleLabel)
                                .frame(minWidth: 56, alignment: .leading)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Paragraph Style")
                    .help("Paragraph and heading style")
                }

                formatBarSeparator

                editorControlGroup("Text") {
                    visualCommandButton(
                        "Bold",
                        systemImage: "bold",
                        isActive: tipTapSelection.state.bold
                    ) { tipTapCoordinator?.applyStyle(.bold) }
                    visualCommandButton(
                        "Italic",
                        systemImage: "italic",
                        isActive: tipTapSelection.state.italic
                    ) { tipTapCoordinator?.applyStyle(.italic) }
                    visualCommandButton(
                        "Underline",
                        systemImage: "underline",
                        isActive: tipTapSelection.state.underline
                    ) { tipTapCoordinator?.applyStyle(.underline) }
                    visualCommandButton(
                        "Strikethrough",
                        systemImage: "strikethrough",
                        isActive: tipTapSelection.state.strikethrough
                    ) { tipTapCoordinator?.applyStyle(.strikethrough) }
                    if tipTapSelection.state.link {
                        visualCommandButton(
                            "Remove Link",
                            systemImage: "link",
                            isActive: true
                        ) { tipTapCoordinator?.removeLink() }
                    }
                }

                formatBarSeparator

                editorControlGroup("Lists") {
                    visualCommandButton(
                        "Bulleted List",
                        systemImage: "list.bullet",
                        isActive: tipTapSelection.state.bulletList
                    ) { tipTapCoordinator?.applyStyle(.bullet) }
                    visualCommandButton(
                        "Numbered List",
                        systemImage: "list.number",
                        isActive: tipTapSelection.state.orderedList
                    ) { tipTapCoordinator?.applyStyle(.numberedList) }
                    visualCommandButton("Decrease Indent", systemImage: "decrease.indent") {
                        tipTapCoordinator?.applyStyle(.outdent)
                    }
                    visualCommandButton("Increase Indent", systemImage: "increase.indent") {
                        tipTapCoordinator?.applyStyle(.indent)
                    }
                }

                formatBarSeparator

                editorControlGroup("Blocks") {
                    visualCommandButton(
                        "Quote",
                        systemImage: "text.quote",
                        isActive: tipTapSelection.state.blockquote
                    ) { tipTapCoordinator?.applyStyle(.quote) }
                    visualCommandButton("Divider", systemImage: "minus") {
                        tipTapCoordinator?.insertHorizontalRule()
                    }
                    Menu {
                        Button("2 × 2 Table") { tipTapCoordinator?.insertTable(rows: 2, columns: 2) }
                        Button("3 × 3 Table") { tipTapCoordinator?.insertTable(rows: 3, columns: 3) }
                        Button("4 × 4 Table") { tipTapCoordinator?.insertTable(rows: 4, columns: 4) }
                    } label: {
                        toolbarIcon("tablecells")
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Table")
                    .help("Insert table")
                }

                formatBarSeparator

                editorControlGroup("Insert") {
                    insertMenu(includesFootnote: true)
                }

                formatBarSeparator

                editorTextSizeControls(showsTypeface: true)
            }
            .buttonStyle(FormatBarButtonStyle())
            .disabled(tipTapCoordinator == nil)
            .padding(.horizontal, 16)
            // The assistant's setup row stands beside this one, so both
            // take the shared height rather than each adding up its own.
            .frame(height: LampMetrics.paneHeaderHeight)
        }
            }

    /// What can be put into the writing, under one labelled menu. As four
    /// labelled buttons beside a row of glyphs, the bar mixed two kinds of
    /// control and ran long; and a greyed "Scripture" button said nothing of
    /// why. In the menu it says so.
    private func insertMenu(includesFootnote: Bool) -> some View {
        Menu {
            LibraryReading(\.selectedVerseReference) { reference in
                Button(
                    reference == nil
                        ? "Scripture Link (open a verse in the reader first)"
                        : "Scripture Link",
                    systemImage: "book"
                ) { insertScriptureLink() }
                    .disabled(reference == nil)
            }
            if includesFootnote {
                Button("Footnote", systemImage: "text.badge.plus") { insertFootnote() }
            }
            Divider()
            Button("Image or Audio File…", systemImage: "paperclip") { attachMedia() }
            Button("Record Audio…", systemImage: "mic") { showingAudioRecorder = true }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                Text("Insert")
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Insert")
        .help(includesFootnote
            ? "Insert a scripture link, a footnote, media or a recording"
            : "Insert a scripture link, media or a recording")
    }

    /// The hairline between groups of the format bar: groups read by their
    /// spacing and this, rather than by a caption over each one.
    private var formatBarSeparator: some View {
        Rectangle()
            .fill(.separator)
            .frame(width: 1, height: 16)
            .accessibilityHidden(true)
    }

    /// The row participates in height sharing from the first frame,
    /// including when a page fails and Markdown takes its place.
    private func formatRow<Bar: View>(@ViewBuilder _ bar: @escaping () -> Bar) -> some View {
        OwnObservationScope {
            if mount.format {
                bar()
                    #if DEBUG || LAMP_MEASURE
                    .onAppear { model.writings.summaries.testRecording?.mounted.append(.format) }
                    #endif
            } else {
                Color.clear.frame(height: LampMetrics.paneHeaderHeight).accessibilityHidden(true)
            }
        }
        .writingPaneRow(.page, pageRowIndex(.format))
    }

    private var markdownFormattingToolbar: some View {
        DevotionalEditorToolbarScrollView {
            HStack(alignment: .center, spacing: 10) {
                editorControlGroup("Text") {
                    ForEach([MarkdownCommand.bold, .italic, .underline, .strikethrough]) { command in
                        markdownCommandButton(command)
                    }
                }

                formatBarSeparator

                editorControlGroup("Blocks") {
                    ForEach([MarkdownCommand.heading, .quote]) { command in
                        markdownCommandButton(command)
                    }
                }

                formatBarSeparator

                editorControlGroup("Lists") {
                    ForEach([MarkdownCommand.bulletList, .numberedList]) { command in
                        markdownCommandButton(command)
                    }
                }

                formatBarSeparator

                editorControlGroup("Insert") {
                    insertMenu(includesFootnote: false)
                }

                formatBarSeparator

                editorTextSizeControls(showsTypeface: false)
            }
            .buttonStyle(FormatBarButtonStyle())
            .padding(.horizontal, 16)
            // The assistant's setup row stands beside this one, so both
            // take the shared height rather than each adding up its own.
            .frame(height: LampMetrics.paneHeaderHeight)
        }
    }

    private var markdownEditorPane: some View {
        VStack(spacing: 0) {
            formatRow { markdownFormattingToolbar }
            Divider()

            // Drawn in a scope of its own, which is all a change of the marks
            // drawn draws again (`WritingReviewSession`).
            OwnObservationScope {
                MarkdownTextEditor(
                    text: markdownTextBinding,
                    selection: markdownSelectionBinding,
                    fontSize: editorFontSize,
                    revealToken: bodyRevealToken,
                    revealIndicator: bodyReveal?.documentID == selectedWorkspaceDocumentID ? bodyReveal?.range : nil,
                    finder: markdownFinder,
                    measure: 76,
                    reviewRanges: reviewKey != nil ? reviewSession.ranges : [],
                    onMarkAsReviewed: reviewKey != nil ? { if marksAreFollowed { reviewSession.clear(range: $0) } } : nil,
                    onRestoreWording: reviewKey != nil ? { offerRestore(of: $0) } : nil,
                    // Only in what they were worked out in. One surface draws
                    // whatever is open, so edits for a document handed to
                    // another file — one holding the same text passes a check
                    // on the text alone — would replace its words instead.
                    pendingEdits: markdownEditsKey == reviewKey ? markdownEdits : nil,
                    onEditsConsidered: { token, applied in
                        if applied { markdownEditsApplied = token }
                        if markdownEdits?.token == token {
                            markdownEdits = nil
                            markdownEditsKey = nil
                        }
                    }
                )
            }
            // The text view draws no background of its own, so without this it
            // shows whatever happens to be behind the window — which is close to
            // the colour the visual editor is told to paint, but not equal to it.
            // Naming the colour here makes the two surfaces match by construction.
                    }
    }

    /// The writing's details, as a writing tool's inspector rather than a
    /// settings form: each field under its own small label, in a bordered
    /// box that says it can be typed in, at the inspector's full width. The
    /// grouped form set values right-aligned on unbordered rows, which read
    /// as settings and gave the eye no edge to an editable value.
    ///
    /// Series, Key Scripture, Summary and Footnotes fold away while empty,
    /// so a writing with none of them is not faced with four empty boxes;
    /// each opens with a click on its heading, and opens by itself once it
    /// holds something.
    private var detailsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                inspectorGroup("Details") {
                    WritingModuleLine(name: moduleName)
                        #if DEBUG || LAMP_MEASURE
                        .onAppear { model.writings.summaries.testRecording?.mountedModuleName = moduleName }
                        #endif
                    inspectorField("Title") {
                        TextField("Title", text: $title, prompt: Text("Untitled"))
                            .modifier(InspectorFieldBox())
                    }
                    inspectorField("Subtitle") {
                        TextField("Subtitle", text: $subtitle, prompt: Text("None"))
                            .modifier(InspectorFieldBox())
                    }
                    inspectorField("Author") {
                        TextField("Author", text: $author, prompt: Text("None"))
                            .modifier(InspectorFieldBox())
                    }
                    OwnObservationScope {
                        if mount.metadata {
                            HStack(alignment: .top, spacing: 12) {
                                inspectorField("Date") {
                                    WritingDateField(storedValue: $date)
                                }
                                inspectorField("Category") {
                                    // Read in a view of its own, so a save draws this
                                    // and not the editor (`LibraryWritings`).
                                    OwnObservationScope {
                                        WritingCategoryField(
                                            title: "Category",
                                            storedValue: $category,
                                            held: model.devotionals.map(\.category)
                                        )
                                    }
                                    .labelsHidden()
                                    .modifier(InspectorFieldBox(trailingInset: 4))
                                }
                            }
                            inspectorField("Tags") {
                                TextField("Tags", text: $tags, prompt: Text("Comma separated"))
                                    .modifier(InspectorFieldBox())
                            }
                            #if DEBUG || LAMP_MEASURE
                            .onAppear { model.writings.summaries.testRecording?.mounted.append(.metadata) }
                            #endif
                        }
                    }
                }

                OwnObservationScope {
                    if mount.details {
                        detailSections
                    }
                }
            }
            .textFieldStyle(.plain)
            .padding(.horizontal, 18)
            .padding(.vertical, 18)
        }
        // Its fields are the writing's text, for whether the caret is in a
        // writing (`WritingCaret`), while the pane shows.
        .modifier(WritingDetailsPaneMark(isShown: showsDetails && !showingAgentWorkspace))
        // No ground of its own: it is inside the side pane, which carries the
        // one step for everything in it. Its old colour overshot that step
        // and read as a hole (0.1408 against the window's 0.1863).
    }

    /// Appended below the fields. The scroll view and the fields keep
    /// their identity and position, including a caret already in a field.
    @ViewBuilder private var detailSections: some View {
        Divider()
            #if DEBUG || LAMP_MEASURE
            .onAppear { model.writings.summaries.testRecording?.mounted.append(.details) }
            #endif

        foldingGroup("Series", holdsContent: !seriesName.isEmpty) {
            inspectorField("Series") {
                TextField("Series", text: $seriesName, prompt: Text("None"))
                    .modifier(InspectorFieldBox())
            }
            Stepper("Order: \(seriesOrder)", value: $seriesOrder, in: 0...10_000)
                .disabled(seriesName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        Divider()

        foldingGroup("Key Scripture", holdsContent: !keyScriptures.isEmpty) {
            if keyScriptures.isEmpty {
                Text("No key scripture added")
                    .foregroundStyle(Color.lampSecondaryText)
            }
            ForEach(keyScriptures) { scripture in
                HStack {
                    Text(scripture.displayDescription)
                    Spacer()
                    Button("Remove", systemImage: "minus.circle", role: .destructive) {
                        keyScriptures.removeAll { $0.id == scripture.id }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }
            LibraryReading(\.selectedVerseReference) { reference in
                if let reference {
                    Button(
                        "Add \(LampBibleReferenceFormatter.describeRange(from: reference, to: reference))",
                        systemImage: "book"
                    ) {
                        guard !keyScriptures.contains(where: { $0.startReference == reference }) else { return }
                        keyScriptures.append(LampScriptureLink(startReference: reference))
                    }
                } else {
                    Text("Select a verse in the reader to add it here.")
                        .font(.callout)
                        .foregroundStyle(Color.lampSecondaryText)
                }
            }
        }

        Divider()

        foldingGroup("Summary", holdsContent: !summary.isEmpty) {
            TextEditor(text: $summary)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(minHeight: 80)
                .modifier(InspectorTextBox())
                .overlay(alignment: .topLeading) {
                    if summary.isEmpty {
                        fieldPlaceholder("A sentence or two on what this writing is about")
                            .padding(.leading, 9)
                            .padding(.top, 4)
                    }
                }
        }

        Divider()

        foldingGroup("Footnotes", holdsContent: !footnotes.isEmpty) {
            // A text view rather than `TextEditor`, which has no selection
            // to move: clicking a marker in the writing puts the caret on
            // that note's line here.
            MarkdownTextEditor(
                text: $footnotes,
                selection: $footnotesSelection,
                fontSize: 13,
                revealToken: footnotesRevealToken,
                monospaced: false
            )
            .frame(minHeight: 100)
            .modifier(InspectorTextBox())
            .overlay(alignment: .topLeading) {
                if footnotes.isEmpty {
                    fieldPlaceholder("Notes kept apart from the writing, in Markdown, as [^1]: …")
                        .font(.system(size: 13))
                        .padding(.leading, 12)
                        .padding(.top, 14)
                }
            }
            FootnotesFieldCaption(contentJSON: originalContentJSON)
        }
    }

    /// A titled group of the inspector, always open.
    private func inspectorGroup<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).lampSectionHeading()
            content()
        }
    }

    /// A group that folds away while it holds nothing, and opens on a click
    /// on its heading or as soon as something is put in it.
    private func foldingGroup<Content: View>(
        _ title: String,
        holdsContent: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isOpen = foldedOpen[title] ?? holdsContent
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { foldedOpen[title] = !isOpen }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text(title).lampSectionHeading()
                    Spacer()
                    if !isOpen && !holdsContent {
                        Text("Empty")
                            .font(.caption)
                            .foregroundStyle(Color.lampSecondaryText)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .help(isOpen ? "Hide \(title.lowercased())" : "Show \(title.lowercased())")
            if isOpen {
                content()
            }
        }
    }

    /// One field of the inspector, under its own small label.
    private func inspectorField<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.callout.weight(.medium))
                .foregroundStyle(Color.lampSecondaryText)
            content()
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// What an empty field is for, in the place its text will go.
    private func fieldPlaceholder(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(Color.lampSecondaryText)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// What the toolbar shows of this editor. The toolbar is the host's,
    /// which outlives each editor (`WritingEditorChrome`), so this is handed
    /// to it rather than drawn here. Worked out in `body`, where the toolbar's
    /// reads were made before, so it draws nothing more often.
    private var toolbarState: WritingEditorToolbarState {
        let writing = hasLoaded && heldRevision != nil && !isGoneElsewhere
            ? LampPinnedItem.writing(moduleID: moduleID, id: identifier, title: title) : nil
        return WritingEditorToolbarState(
            historyEnabled: activeRevisionDocumentPath != nil,
            workspace: workspaceMenuState,
            surface: activeEditorMode,
            visualUnavailableReason: visualUnavailableReason,
            showsDetails: showsDetails && !showingAgentWorkspace,
            showingAssistant: showingAgentWorkspace,
            decks: linkedPresentationDecks.map { .init(id: $0.id, title: $0.title) },
            canBuildDeck: canBuildDeck,
            hasSavableContent: hasSavableContent,
            showsReview: hasShownMarks,
            isEditingVisually: isEditingVisually,
            isEditingPrimaryDocument: isEditingPrimaryDocument,
            canMarkSelectionAsReviewed: canMarkSelectionAsReviewed,
            pin: isEditingPrimaryDocument ? writing : nil,
            writing: writing?.id,
            location: WritingEditorLocation(request: request, loadedID: hasLoaded && heldRevision != nil ? identifier : nil)
        )
    }

    private var canBuildDeck: Bool { hasSavableContent && !isOpeningPresentation }

    /// What the toolbar's controls and the menus' rows do, here. Each asks
    /// this editor's state as it is pressed whether it can be done, and does
    /// nothing where it can't: what was drawn is from before.
    private var toolbarActions: WritingEditorToolbarActions {
        WritingEditorToolbarActions(
            showHistory: { showActiveRevisionHistory() },
            showRecoveryCopies: { showingRecoveryCopies = true },
            selectTab: { id in
                guard id == nil || workspaceDocuments.contains(where: { $0.id == id }) else { return }
                selectWorkspaceDocument(id)
            },
            newFile: { showingNewWorkspaceDocument = true },
            trash: { if canTrash($0) { trashRequest = $0 } },
            openOtherFile: { if workspaceIsAvailable { openWorkspaceFile() } },
            revealWorkspace: { if workspaceIsAvailable { NSWorkspace.shared.activateFileViewerSelecting([workspaceURL]) } },
            setSurface: { switchEditorMode(to: $0) },
            setDetails: { isShowing in
                withAnimation(.lampPaneReveal) {
                    showingAgentWorkspace = false
                    showsDetails = isShowing
                }
            },
            setAssistant: { isShowing in
                guard !isShowing || aiFeaturesEnabled else { return }
                // The assistant covers the details rather than closing them:
                // closed again, it leaves the side as it found it, details
                // open or not.
                withAnimation(.lampPaneReveal) { showingAgentWorkspace = isShowing }
            },
            openDeck: { id in
                guard let id else {
                    // Not over a deck built since the control was drawn.
                    if linkedPresentationDecks.isEmpty, canBuildDeck { openPresentationDeck(nil) }
                    return
                }
                // A deck unlinked while the menu still showed it: nothing,
                // not the build that a nil deck asks for. The menu redraws
                // with the decks as they are.
                guard let deck = linkedPresentationDecks.first(where: { $0.id == id }) else { return }
                openPresentationDeck(deck)
            },
            markSelectionAsReviewed: { if hasShownMarks { markSelectionAsReviewed() } },
            markAllAsReviewed: { if hasShownMarks { reviewSession.clearAll() } },
            restoreOriginalWording: { if hasShownMarks { offerRestoreForSelection() } },
            stepToChange: { if hasShownMarks { stepToMarkedPassage(forward: $0) } },
            done: { action in
                // The page read before the editor goes, while its document
                // can still take the text: after, a write to it may be
                // dropped.
                afterPageText {
                    // Gone another way meanwhile: Done now would close
                    // whichever writing took its place.
                    guard !editorIsGone else { return }
                    action()
                }
            }
        )
    }

    /// The Workspace menu's rows, and what it may do.
    private var workspaceMenuState: WritingWorkspaceMenuState {
        let trashable = canTrash(selectedWorkspaceDocumentID) ? selectedWorkspaceDocumentID : nil
        return WritingWorkspaceMenuState(
            rows: WritingWorkspaceTabs.menuRows(
                documents: workspaceDocuments.map(\.id),
                titles: workspaceDocumentTitles,
                shown: shownTabs,
                active: selectedWorkspaceDocumentID,
                changedWhileClosed: changedWhileClosed
            ),
            trashable: trashable.map { .init(id: $0, title: tabTitle($0)) },
            isAvailable: workspaceIsAvailable
        )
    }

    // MARK: - Review marks

    /// Whether the assistant's changes are marked here: the writer asked for
    /// it, and AI is on.
    private var showsReviewMarks: Bool {
        aiFeaturesEnabled && reviewMarksEnabled
    }

    /// Whether there are marks here for the review commands to act on. None
    /// that are hidden is cleared.
    private var hasShownMarks: Bool {
        showsReviewMarks && reviewSession.hasMarks && marksAreFollowed
    }

    /// Whether a clear or a restore would be of what is on screen. The marks
    /// follow a moment after another document, or a recovered copy, is.
    private var marksAreFollowed: Bool { reviewKey != nil && reviewSession.shownKey == reviewKey }

    private var reviewFollowing: ReviewFollowing {
        let key = reviewKey
        return ReviewFollowing(
            writingID: identifier, document: key?.document,
            hasMarks: key != nil, isShown: showsReviewMarks
        )
    }

    private func followReviewMarks() async {
        let key = reviewKey
        await reviewSession.follow(
            writingID: identifier, document: key?.document, text: activeText,
            libraryRootURL: model.library.rootURL,
            isShown: showsReviewMarks && key != nil, hasMarks: key != nil
        )
    }

    private struct ReviewFollowing: Equatable {
        let writingID: String
        /// The document open, or nil for the writing's prose. A document of
        /// its own is followed when the writer opens it, since its marks
        /// are its own words'.
        let document: String?
        /// Whether anything is followed at all: a file opened by hand is
        /// none of the writing's documents and has no marks.
        let hasMarks: Bool
        let isShown: Bool
    }

    /// The visual page shows the session's marks and sends its clears back.
    ///
    /// Whatever the page is showing: the writing, or one of the Markdown
    /// documents beside it, which the page draws too. The session follows
    /// whichever is open and publishes that one's marks, so the page is
    /// only ever handed the marks of the text it is drawing.
    ///
    /// These gates used to ask whether the writing itself was open,
    /// because the session followed the writing alone and its marks were
    /// not the open document's. Now that it follows the document, asking
    /// would only hide a document's own marks from its own page.
    private func connectReviewMarks(to coordinator: TipTapEditorCoordinator) {
        coordinator.setReviewMarks(
            reviewSession.markedMarkdown, changes: reviewSession.markedChanges, askedIn: reviewSession.markedKey
        )
        reviewSession.onMarksChanged = { [weak coordinator, weak reviewSession] marked, changes in
            guard reviewKey != nil else {
                coordinator?.setReviewMarks(nil, changes: [])
                return
            }
            coordinator?.setReviewMarks(marked, changes: changes, askedIn: reviewSession?.markedKey)
        }
        // Each answer carries the document it was asked about, and is
        // dropped if the writer has moved to another since. The page
        // answers after a turn of its own, and two documents can begin
        // with the same words — matching the text is not enough to know
        // an answer is this document's, and one landing in the wrong
        // file writes or clears a passage nobody touched.
        coordinator.onReviewRestore = { asked in
            let askedIn = reviewKey
            guard askedIn != nil else { return }
            restoreFromPage(ids: asked.id, pageText: asked.pageText, askedIn: askedIn)
        }
        coordinator.onReviewClear = { [weak reviewSession] clear in
            let askedIn = reviewKey
            guard askedIn != nil else { return }
            reviewSession?.clear(
                markedMarkdown: clear.marked, pageText: clear.pageText, askedIn: askedIn, wholeBlock: true
            )
        }
        // The page's context menu, as the toolbar's review menu does it:
        // each asks the page what is selected when chosen.
        coordinator.onMenuMarkAsReviewed = { markSelectionAsReviewed() }
        coordinator.onMenuRestoreWording = { offerRestoreForSelection() }
        coordinator.menuCanRestoreWording = { [weak reviewSession] in
            !(reviewSession?.restorable.isEmpty ?? true)
        }
        coordinator.onReviewMarksRejected = { [weak reviewSession] asked in
            guard let askedIn = asked as? WritingReviewKey else { return }
            reviewSession?.marksRejected(askedIn: askedIn)
        }
        coordinator.onReviewMarksStale = { [weak reviewSession] asked in
            guard let askedIn = asked as? WritingReviewKey else { return }
            reviewSession?.marksStale(askedIn: askedIn)
        }
        // The page's redo branch, which decides whether a passage the
        // writer undid may be kept for a Redo. Attached where the
        // coordinator is made, and told `false` by the page's own
        // `ready` rather than by anything this view does: a page that
        // survives a view coming and going never says `ready` again,
        // and a host resetting on its own lifecycle would let go of
        // passages that are still redoable.
        coordinator.onReviewMarksDrawn = { [weak reviewSession] asked in
            guard let askedIn = asked as? WritingReviewKey else { return }
            reviewSession?.marksDrawn(askedIn: askedIn)
        }
        coordinator.onReviewMarksPartlyDrawn = { [weak reviewSession] asked, drawn in
            guard let askedIn = asked as? WritingReviewKey else { return }
            reviewSession?.marksPartlyDrawn(askedIn: askedIn, drawn: drawn)
        }
    }

    /// Takes the marks off the page, or puts them back, as the writer
    /// moves to something that has none.
    private func showReviewMarks(_ shown: Bool, on coordinator: TipTapEditorCoordinator) {
        if shown {
            coordinator.setReviewMarks(
                reviewSession.markedMarkdown, changes: reviewSession.markedChanges, askedIn: reviewSession.markedKey
            )
        } else {
            coordinator.setReviewMarks(nil, changes: [])
        }
    }

    /// What a restore would do, shown before it does it.
    ///
    /// Two of these are not optional. A passage the assistant only took
    /// words out of is a single marker in the text, so what would come back
    /// is invisible until it is written out; and a writer deciding between
    /// two wordings is comparing them, not reading one.
    private struct RestoreOffer: Identifiable {
        let id = UUID()
        /// What to ask again with when the writer says yes, so the plan is
        /// worked out in the text as it stands then rather than as it stood
        /// when they were shown it.
        let target: Target
        /// A selection of the writing's own Markdown, which is what the
        /// Markdown view has; or passages the page names by id, which is
        /// all the page can hand back — it widens a range to a whole link
        /// when it writes markers, and that would take in a neighbour.
        enum Target {
            case range(NSRange)
            case pageMarks(ids: String, pageText: String?)
        }
        /// The passages the writer was shown. A plan made again at the
        /// same selection can be a different passage's: a turn landing
        /// between the offer and the yes can take out text before it and
        /// move another mark into that place. What was shown is what is
        /// put back, or nothing is.
        let marks: Set<UUID>
        let passages: Int
        let words: String
        let restored: String
        let keepsMarked: Bool

        private static func quoted(_ text: String) -> String {
            let flat = text.replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let short = flat.count > 140 ? flat.prefix(139).trimmingCharacters(in: .whitespaces) + "…" : flat
            return "“\(short)”"
        }

        var message: String {
            var lines: [String] = []
            if passages > 1 {
                lines.append("This puts back \(passages) passages the assistant changed.")
            } else if words.isEmpty {
                lines.append("This puts \(Self.quoted(restored)) back where the assistant took it out.")
            } else if restored.isEmpty {
                lines.append("This takes out \(Self.quoted(words)), which the assistant put in.")
            } else {
                lines.append("\(Self.quoted(words)) becomes \(Self.quoted(restored)) again.")
            }
            if keepsMarked {
                lines.append(
                    "What comes back is the assistant's too, and nobody has read it, so it stays marked."
                )
            }
            return lines.joined(separator: "\n\n")
        }
    }

    /// Offers to put back every marked passage the selection touches.
    ///
    /// Refused whole where any one of them cannot be put back exactly: a
    /// passage the writer has typed into since holds their words and the
    /// assistant's together, and nothing here can tell which is which.
    /// Offers a restore of whatever the writer has selected, asking the
    /// surface they are working in where that is: the page knows its own
    /// selection, and this does not.
    private func offerRestoreForSelection() {
        guard marksAreFollowed else { return }
        guard activeEditorMode == .visual, let tipTapCoordinator else {
            offerRestore(of: activeSelection)
            return
        }
        // The document asked about, since the page answers after a turn
        // of its own and the writer can open another meanwhile.
        let askedIn = reviewKey
        tipTapCoordinator.reviewChangesForSelection { answer in
            guard askedIn == reviewKey else { return }
            guard let answer else {
                // A page older than that call: the selection in whatever
                // is open is the best this has.
                offerRestore(of: activeSelection)
                return
            }
            if answer.unnamed {
                // It covers a passage the page was told nothing of. Asked
                // by its words rather than by id, so the record gives the
                // reason rather than this guessing at one — and refuses the
                // lot rather than putting back the half it could.
                restoreAsking += 1
                let asking = restoreAsking
                Task {
                    let reason = await reasonRestoreRefused(of: answer.marked, in: answer.pageText)
                    guard askedIn == reviewKey, asking == restoreAsking else { return }
                    refusedRestore = reason
                }
                return
            }
            guard !answer.ids.isEmpty else {
                refusedRestore = answer.isCaret
                    ? "Put the caret in a passage the assistant changed, or select one, and try again."
                    : "Nothing the assistant changed is inside what you have selected."
                return
            }
            offerRestore(
                of: .pageMarks(ids: answer.ids.sorted().joined(separator: ","), pageText: answer.pageText)
            )
        }
    }

    /// Why a restore of what the page marked is refused, in the record's
    /// own words. Nil is never expected here — the page asked about a
    /// passage it is drawing — so it reads as the general refusal.
    private func reasonRestoreRefused(of marked: String?, in pageText: String?) async -> String {
        guard let marked else { return Self.restoreNotExactReason }
        for base in [pageText, activeText].compactMap({ $0 }) {
            guard let range = LampWritingReview.markedRange(in: marked, of: base) else { continue }
            switch await reviewSession.restoring(range, in: base) {
            case nil: return Self.restoreMarksChangedReason
            case .notKept: return Self.restoreNotKeptReason
            case .nothingTouched:
                return "Nothing the assistant changed is inside what you have selected."
            case .notExact, .plan: return Self.restoreNotExactReason
            }
        }
        return Self.restoreNotExactReason
    }

    private static let restoreNotExactReason =
        "This passage has been edited since the assistant changed it, so putting its wording back would take your own words with it. Mark it as reviewed instead."
    private static let restoreMarksChangedReason =
        "The marks changed while that was being worked out, so try again."
    private static let restoreNotKeptReason =
        "Lamp did not keep what this change replaced, so there is nothing to put back. It was made before Lamp kept it, or on a device whose Lamp does not."

    /// Whether two texts hold the same UTF-16 units, which restore ranges
    /// count in. Swift's `==` compares canonically, so it calls a composed
    /// and a decomposed é the same, whose lengths differ.
    private static func sameUnits(_ one: String, _ other: String) -> Bool {
        one.utf16.elementsEqual(other.utf16)
    }

    /// Offers a restore of passages the page named.
    private func offerRestore(of target: RestoreOffer.Target) {
        guard case .pageMarks(let ids, _) = target else { return }
        let wanted = Set(ids.split(separator: ",").compactMap { UUID(uuidString: String($0)) })
        let offered = reviewSession.restorable.filter { wanted.contains($0.markID) }
        guard !offered.isEmpty else {
            refusedRestore = Self.restoreNotExactReason
            return
        }
        restoreOffer = RestoreOffer(
            target: target,
            marks: Set(offered.map(\.markID)),
            passages: offered.count,
            words: offered.count == 1 ? offered[0].words : "",
            restored: offered.count == 1 ? offered[0].restored : "",
            keepsMarked: offered.contains { $0.wasUnread }
        )
    }

    private func offerRestore(of selection: NSRange) {
        guard marksAreFollowed else { return }
        // The text the selection is in, which for a document beside the
        // writing is its own. Against the writing's prose a document's
        // range means nothing — it was refused every time, whatever the
        // writer had picked.
        let text = activeText
        let askedIn = reviewKey
        restoreAsking += 1
        let asking = restoreAsking
        Task {
            let outcome = await reviewSession.restoring(selection, in: text)
            // Worked out off the main actor; meanwhile the writer can
            // open another document, type, or ask again.
            guard askedIn == reviewKey, asking == restoreAsking else { return }
            guard let outcome, Self.sameUnits(activeText, text) else {
                restoreOffer = nil
                refusedRestore = "The writing changed while that was being worked out, so try again."
                return
            }
            offerRestore(of: selection, outcome: outcome)
        }
    }

    private func offerRestore(of selection: NSRange, outcome: LampWritingReview.RestoreOutcome) {
        guard case .plan(let plan) = outcome else {
            restoreOffer = nil
            switch outcome {
            case .nothingTouched:
                refusedRestore = selection.length > 0
                    ? "Nothing the assistant changed is inside what you have selected."
                    : "Put the caret in a passage the assistant changed, or select one, and try again."
            case .notKept:
                // Nothing the writer did, so they are not told they did it.
                refusedRestore = Self.restoreNotKeptReason
            default:
                refusedRestore = Self.restoreNotExactReason
            }
            return
        }
        let offered = reviewSession.restorable.filter { plan.marks.contains($0.markID) }
        restoreOffer = RestoreOffer(
            target: .range(selection),
            marks: Set(plan.marks),
            passages: plan.edits.count,
            words: offered.count == 1 ? offered[0].words : "",
            restored: offered.count == 1 ? offered[0].restored : "",
            keepsMarked: offered.contains { $0.wasUnread }
        )
    }

    /// Keeps a restore the surface has made, until the writing that holds
    /// it has been saved.
    ///
    /// The marks live in their own file beside the writing. Recorded
    /// first and then not saved — the app quits, the save fails, a newer
    /// version arrives — the writing still holds the assistant's words
    /// while the record says they were put back: the marks are gone, so
    /// nothing offers them again, and the next autosave carries the words
    /// as the writer's own, so the assistant is never told either.
    ///
    /// So nothing is recorded here. The restore becomes something owed,
    /// and `settleOwedRestores` writes it down when a save whose text
    /// provably holds it has landed. One path for every restore: the
    /// first attempt, the one overtaken by typing, and the one whose
    /// marks file would not take it were three sets of rules, and each
    /// round of review found another place they disagreed.
    ///
    /// Nothing is rolled back either. Putting the old wording back over
    /// a writing the writer has since typed into is how a rollback took
    /// their sentences, replaced a companion document, and left commands
    /// standing for views that had gone — and it was only ever a
    /// courtesy, since the record now waits for proof rather than
    /// needing the text put back. A restore that cannot be saved stays
    /// in the writing, and the writer is told it is not recorded yet.
    ///
    /// `wasHolding` is the editor's own text when the restore began,
    /// which is not always the text the restore was worked out in: the
    /// page writes its own Markdown, and an untouched writing can be held
    /// here with `*` list markers while the page reports `-`.
    private func keepRestore(
        _ restore: WritingReviewSession.PageRestore,
        held: String,
        wasHolding: String,
        applied: @escaping () -> Bool,
        putInPlace: @escaping () -> Void
    ) {
        guard newerCopy == nil else {
            isRestoring = false
            refusedRestore = "A newer version of this writing arrived, so nothing was put back."
            return
        }
        let restoredDocument = activeWorkspaceDocument?.id
        reviewSession.holds(held)
        putInPlace()
        // Filed under the document it was made in, or the settle that
        // looks for it under that document never finds it and the record
        // is owed for ever.
        var owing = WritingReviewSession.OwedRestore(restore: restore, held: held)
        owing.document = reviewKey?.document
        model.reviewObligations.beginRestore(owing.id, for: reviewKey)
        // Counted, so quitting and closing wait for it: this is the half of a
        // restore that is not yet written anywhere.
        wordsInFlight.begin()
        Task {
            defer {
                model.reviewObligations.endRestore(owing.id)
                wordsInFlight.end()
                isRestoring = false
            }
            // Until the surface says it made the edit. A command it
            // refused is not a restore, and saving before it has made one
            // would store the old words.
            for _ in 0..<40 where !applied() { try? await Task.sleep(for: .milliseconds(50)) }
            guard applied() else {
                // Put down, or a Markdown view built later finds it still
                // standing and makes it against text nothing is watching.
                markdownEdits = nil
                refusedRestore = "That passage couldn’t be put back: the writing had moved on. Nothing was changed."
                return
            }
            model.reviewObligations.stillOwed(owing, for: identifier)
            if owing.document == nil { restoresMadeHere.insert(owing.id) }
            // The writing's save, which is the one that commits the prose.
            // A restore made in a document is saved by that document's own
            // save, which settles it there; this still runs, and settles
            // nothing of the document's, which is why the obligation is
            // kept rather than dropped when this returns.
            if let restoredDocument {
                saveWorkspaceDocument(restoredDocument)
            } else {
                _ = await saveAndWait()
            }
            // The save hands its proof to a settle that runs on after it,
            // off the main actor: until that has finished, every restore
            // still reads as owed, and asking at once told the writer each
            // one they made was not recorded.
            await settling?.value
            guard let key = reviewKey,
                  model.reviewObligations.owing(for: key)
                    .contains(where: { $0.id == owing.id })
            else { return }
            restoreNotRecorded = true
        }
    }

    /// Writes down the restores that `saved` is proof of.
    ///
    /// Proof, not bookkeeping: a restore takes the assistant's words
    /// out, so while the words it put back are still there, that text
    /// holds it. Undo puts them back and no generation, lineage or
    /// position would have noticed.
    ///
    /// The holder owns them throughout. Held in the editor instead, an
    /// obligation went with the window — and these are settled from
    /// tasks that outlive it.
    private func settleOwedRestores(in saved: String) {
        // Taken now, not when the proving finishes: a restore made after
        // this save is no business of this save's, and a settle that read
        // the list later would claim it.
        // The writing's own, whatever document is open. A save of the
        // prose is proof of the prose's text and of nothing else: taking
        // the open document's key here settled its restores against a
        // body that is not its own.
        settleOwedRestores(
            in: saved, for: WritingReviewKey(writingID: identifier), held: content
        )
    }

    /// The same for one document's restores, named rather than taken from
    /// whatever is open: a writer who saved a document and moved to
    /// another would otherwise leave the first one's owed for ever.
    private func settleOwedRestores(in saved: String, for key: WritingReviewKey?, held: String) {
        guard let key else { return }
        let owing = model.reviewObligations.owing(for: key)
        guard !owing.isEmpty else { return }
        // One settle at a time, in the order the saves committed.
        //
        // Each takes its obligations as its save commits, which is
        // right, and then proves them off the actor, which takes as
        // long as the writing is big. Two saves close together can
        // therefore finish the other way round, and the later one's
        // bookkeeping — written first — is then overwritten by the
        // earlier one's, which was reading what was owed before any of
        // this. Flagged by the iOS session from their own.
        let earlier = settling
        settling = Task {
            await earlier?.value
            // Off the main actor. Proving a restore aligns the whole
            // writing against the text it was made in, which iOS measured
            // at about 2.7 seconds for a writing of twelve thousand
            // words — a save's worth of frames the window could not draw.
            let proofs = await Task.detached(priority: .userInitiated) {
                owing.map { owed in
                    (
                        owed,
                        owed.restore.plan.standingByMark(from: owed.held, in: saved),
                        owed.restore.plan.standingByMark(from: owed.held, in: held)
                    )
                }
            }.value
            for (owed, answers, current) in proofs {
                await settle(owed, answers: answers, current: current, for: key)
            }
        }
    }

    /// Writes down what `answers` is proof of, and leaves the rest owed.
    /// Waits for the record to be written, not only asked for.
    ///
    /// The bookkeeping — what is settled, what is still owed — happens
    /// when the write comes back, so a settle that returned at the
    /// asking left the next one free to run against what this one had
    /// not finished changing. An older `waiting` set written after a
    /// newer settle had finished could bring a completed obligation
    /// back to life, and its retry make fresh marks and record the
    /// restore again.
    private func settle(
        _ owing: WritingReviewSession.OwedRestore,
        answers: [UUID: LampWritingReview.RestorePlan.Standing],
        current: [UUID: LampWritingReview.RestorePlan.Standing],
        for key: WritingReviewKey
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            settle(owing, answers: answers, current: current, for: key) {
                continuation.resume()
            }
        }
    }

    private func settle(
        _ taken: WritingReviewSession.OwedRestore,
        answers: [UUID: LampWritingReview.RestorePlan.Standing],
        current: [UUID: LampWritingReview.RestorePlan.Standing],
        for key: WritingReviewKey,
        then done: @escaping () -> Void
    ) {
        // As owed now, not as this save took it: the settle this one waited
        // for may have written some of it down, or all, and a retry may be
        // writing it now. Its passages written again would record the
        // restore twice.
        guard let owing = model.reviewObligations.takeForWriting(taken, for: key) else {
            return done()
        }
        let key = WritingReviewKey(writingID: key.writingID, document: owing.document)
        func finish() {
            model.reviewObligations.wrote(owing.id)
            done()
        }
        // Core's decision, which the phone makes too
        // (`RestorePlan.settlement`): what this save proves, and what
        // waits for a save that can answer for it.
        let pending = owing.pendingMarks
        let (stands, waiting, dormant) = LampWritingReview.RestorePlan.settlement(
            pending: pending, inSaved: answers, inCurrent: current
        )
        // A passage the writer has undone is let go. Core returns it
        // as `dormant`; nothing here keeps it.
        //
        // Keeping it is what a Redo needs, since the page puts the
        // wording back without asking the host anything — so an
        // undone-then-redone restore goes unrecorded, and the words it
        // put back that nobody has read carry no mark. That is a real
        // loss and this is still the right side of it.
        //
        // The other side records a restoration the writer never made.
        // A restore whose replacement is empty — a deletion put back —
        // is proved only negatively: it stands whenever the
        // assistant's words are absent, which an unrelated edit
        // eventually makes true.
        //
        // Keeping it safely needs the page to say whether a Redo
        // brought *this restore* back, and the iOS session showed over
        // four rounds that no signal built from the page's text and
        // history depth can: text cannot tell a Redo from typing or
        // pasting the same words, and every such signal races with a
        // settle. Their last round found a paste of the restore's
        // words recording a restore that was never redone. A sound
        // version would have the page track the restore through its
        // own history, and even that cannot mark a restore that only
        // deletes — the dangerous case to begin with. They shelved it;
        // this followed.
        //
        // So: do not wire a redo signal to this without reading
        // `held-redo` on the iOS side first. The holes are not
        // obvious and they are not in the parts that look hard.
        let owed = waiting
        guard !stands.isEmpty else {
            if owed.count != pending.count {
                model.reviewObligations.stillOwed(owing.pending(owed), for: key.writingID)
            }
            return finish()
        }
        // Written against the whole plan, so each passage is put back where
        // the plan actually put it, and only these passages are recorded.
        // Read now, not as it was when the proving started: a writer who
        // cleared while it ran cleared these passages, and a record
        // written with the captured flag would make fresh marks their
        // clear could not have retired.
        let cleared = owing.cleared || model.reviewObligations
            .owing(for: key).first { $0.id == owing.id }?.cleared == true
        reviewSession.recordRestore(
            owing.restore, held: owing.held, for: key, only: stands,
            remarkingUnread: !cleared
        ) { kept in
            // `owed`, not `waiting`: a passage held for a Redo is not
            // finished with. `bodyCommitted` below still asks
            // `waiting`, deliberately — a passage held for a Redo was
            // proved absent from this very body, so it has no claim on
            // that body's commit. Do not make the two agree on
            // symmetry grounds.
            if kept, owed.isEmpty {
                model.reviewObligations.settled(owing.id, for: key.writingID)
            } else {
                // Not committed where anything is still waiting: a
                // passage the words could not answer for needs a save
                // that can, and marking the remainder as committed had
                // it written down later against the text it was made
                // in, with nothing having proved it at all.
                //
                // A write that failed leaves the passages that stood owed
                // again, and those still waiting, but not those this save
                // found undone: owed with the rest, a retry recorded them as
                // restored, since a retry asks no text again. They are let
                // go whatever becomes of the record, as when nothing stood.
                var again = owing.pending(kept ? owed : owed.union(stands))
                again.bodyCommitted = waiting.isEmpty
                again.cleared = cleared
                model.reviewObligations.stillOwed(again, for: key.writingID)
                if !kept {
                    refusedRestore = "The wording was put back, but Lamp couldn’t record it. It will try again."
                }
            }
            finish()
        }
    }

    /// Tries again to write down restores whose writing is already
    /// saved. They need no save of their own, so nothing else would come
    /// back for them: the editor is clean, and leaving it writes nothing.
    private func retryOwedRecords() {
        guard let key = reviewKey else { return }
        // Not while the writer's edits are being kept as a copy: the keep
        // writes these into the copy's record from the writing's, and one
        // written into the writing's meanwhile would reach the copy as a
        // mark of another id, or one naming the writing's own pictures. They
        // stay with the writing, and are tried again once it is done.
        guard newerCopy == nil else { return }
        // Not one whose record is being written already, by an earlier call
        // or a save's settle: the way out calls this twice, and the same
        // restore written twice can push an unrelated one out of a full
        // history.
        model.reviewObligations.retryCommitted(for: key) { owing, done in
            reviewSession.recordRestore(
                owing.restore, held: owing.held, for: key, only: owing.pendingMarks,
                remarkingUnread: !owing.cleared, then: done
            )
        }
    }

    /// Puts back the passages the page named.
    ///
    /// `offered` is what the writer was shown, where they were shown
    /// something: the page's own list can have moved on between the offer
    /// and the yes, and only what was shown may be put back.
    private func restoreFromPage(
        ids: String, pageText: String?, offered: Set<UUID>? = nil,
        askedIn: WritingReviewKey? = nil
    ) {
        if let askedIn, askedIn != reviewKey {
            // Asked in a document the writer has left. The answer is
            // that document's, and putting it into this one would write
            // one file's words into another.
            return
        }
        guard marksAreFollowed else { return }
        // The document it was asked in, by every route: the plan is worked
        // out off the main actor, and the writer can open another meanwhile,
        // which may hold the same words.
        let askedIn = askedIn ?? reviewKey
        // Held while the plan is worked out, off the main actor, as a restore
        // being made is: a second press meanwhile would plan against the
        // same text and race the first.
        guard !isRestoring else {
            refusedRestore = "One passage is being put back already. Try again in a moment."
            return
        }
        isRestoring = true
        // Counted from the asking, so quitting waits for the plan as it waits
        // for the restore: worked out inline, it was made before Quit could be
        // handled, and off the main actor a quit meanwhile went without it.
        // Held until `makeRestore` has taken its own count.
        wordsInFlight.begin()
        Task {
            defer { wordsInFlight.end() }
            let restore = await reviewSession.pageRestore(ids: ids, pageText: pageText)
            isRestoring = false
            // Left for another document while it was worked out.
            guard askedIn == reviewKey else { return }
            guard let restore else {
                // The page has changed nothing, so saying so is the whole of
                // it: it asked about passages this cannot place.
                refusedRestore = "That passage couldn’t be put back. Try again once the writing has settled."
                return
            }
            if let offered, Set(restore.plan.marks) != offered {
                refusedRestore = "The writing changed while that was open, so nothing was put back."
                return
            }
            makeRestore(restore)
        }
    }

    /// Makes a restore in whichever surface the writer is working in, and
    /// keeps it only once the writing holding it has been saved.
    ///
    /// One at a time. Two in quick succession raced each other through the
    /// save: the second stored both, and the first then saw its own text
    /// gone, refused, and left its passage put back with nothing recorded.
    private func makeRestore(_ restore: WritingReviewSession.PageRestore) {
        guard !isRestoring else {
            refusedRestore = "One passage is being put back already. Try again in a moment."
            return
        }
        // The writer's edits are being kept as a copy while a newer version
        // waits to be shown: a restore made now would be made in text that
        // is on its way out.
        guard newerCopy == nil else {
            refusedRestore = "A newer version of this writing arrived, so nothing was put back."
            return
        }
        let base = restore.base
        let restored = restore.restored
        // The editor's own text, which the page's may be spelled
        // differently from while nothing has been typed.
        let hostText = activeText
        guard activeEditorMode == .visual, let tipTapCoordinator else {
            isRestoring = true
            let token = markdownEditsToken + 1
            keepRestore(
                restore, held: restored, wasHolding: hostText,
                applied: { markdownEditsApplied == token }
            ) {
                // The text view makes the edits and reports the new text
                // as it reports typing. Nothing sets the content here:
                // assigning it first would leave the view already holding
                // the result, and the edits — made only in the text they
                // were worked out in — would be dropped, taking the
                // writer's Undo entry with them.
                markdownEditsToken += 1
                markdownEditsKey = reviewKey
                markdownEdits = WritingTextEdits(
                    token: markdownEditsToken,
                    actionName: "Restore Original Wording",
                    edits: restore.plan.edits.map {
                        WritingTextEdit(range: $0.range, replacement: $0.replacement)
                    },
                    expected: base,
                    result: restored
                )
            }
            return
        }
        isRestoring = true
        // The page's answer is part of the restore, and nothing of it is
        // written anywhere until the answer comes: quitting waits.
        wordsInFlight.begin()
        let askedIn = reviewKey
        let request = UUID()
        model.reviewObligations.beginRestore(request, for: askedIn)
        tipTapCoordinator.restoreWording(restored, expected: base) { made in
            // Let go only once whatever comes next has taken its own
            // count: at zero, quitting goes, and between the two there
            // would be nothing to wait for.
            defer {
                model.reviewObligations.endRestore(request)
                wordsInFlight.end()
            }
            // Another document opened while the page worked: its text can
            // hold the same words, and the answer written into it would put
            // one file's wording into another.
            guard reviewKey == askedIn else {
                isRestoring = false
                guard case .done(let held) = made else {
                    refusedRestore = "Another document was opened while that was being put back, so nothing was changed."
                    return
                }
                // The page made it in the document it was showing, and the
                // switch reads the page's edits, this one and any typing
                // not yet reported, back into that document. So it is owed
                // there, filed under that document, and that document's
                // save settles it as any restore's does, by finding the
                // restored words in what was saved.
                var owing = WritingReviewSession.OwedRestore(id: request, restore: restore, held: held)
                owing.document = askedIn?.document
                model.reviewObligations.stillOwed(owing, for: identifier)
                // Made here, as `keepRestore`'s are, so a newer copy arriving
                // before the save carries one made in the prose with the
                // writer's own edits.
                if owing.document == nil { restoresMadeHere.insert(owing.id) }
                return
            }
            switch made {
            case .done(let held):
                // A turn can have landed in the writing while the page was
                // working. The page's own check guards what it holds, not
                // what arrived here in the meantime, and putting the page's
                // answer in now would write over that draft.
                // The text the page is drawing, which is a document's own
                // where one is open: the page shows those too, and putting
                // the answer into the writing would write one file's words
                // into another.
                guard activeText == hostText else {
                    isRestoring = false
                    refusedRestore = "A new draft arrived while that was being put back, so nothing was changed."
                    reviewSession.marksNeedResend()
                    return
                }
                // A newer version arrived while the page worked. The page has
                // made the restore, and keeping the edits as a copy reads it
                // from the page into the copy: so it is owed, as any restore
                // is, and the keep takes it into the copy's record with the
                // rest. Not `keepRestore`, which would say nothing was put
                // back, and save a writing that is being replaced.
                guard newerCopy == nil else {
                    isRestoring = false
                    var owing = WritingReviewSession.OwedRestore(restore: restore, held: held)
                    owing.document = reviewKey?.document
                    model.reviewObligations.stillOwed(owing, for: identifier)
                    if owing.document == nil { restoresMadeHere.insert(owing.id) }
                    return
                }
                keepRestore(
                    restore, held: held, wasHolding: hostText, applied: { true }
                ) {
                    activeTextBinding.wrappedValue = held
                }
            case .unsupported:
                // A page older than that API: the writing goes in the way
                // a turn's draft does, and only ⌘Z does not cover it.
                guard activeText == hostText else {
                    isRestoring = false
                    refusedRestore = "A new draft arrived while that was being put back, so nothing was changed."
                    return
                }
                keepRestore(
                    restore, held: restored, wasHolding: hostText, applied: { true }
                ) {
                    activeTextBinding.wrappedValue = restored
                }
            case .refused:
                isRestoring = false
                refusedRestore = "That passage couldn’t be put back: the writing had moved on. Nothing was changed."
                // What it refused was drawn from marks it may no longer
                // agree with, so it is told them again.
                reviewSession.marksNeedResend()
            }
        }
    }


    /// Puts the wording back, in the surface the writer is working in, so
    /// that ⌘Z takes it back as it takes back their own typing.
    ///
    /// The plan is worked out again here rather than kept from the offer:
    /// the writer may have typed in the moment the offer stood, and ranges
    /// from before that would splice in the wrong place — and what comes
    /// back must be the passages they were shown, no others.
    private func takeRestore(_ offer: RestoreOffer) {
        guard marksAreFollowed else {
            refusedRestore = "The writing changed while that was open, so nothing was put back."
            return
        }
        if case .pageMarks(let ids, let pageText) = offer.target {
            restoreFromPage(ids: ids, pageText: pageText, offered: offer.marks)
            return
        }
        guard case .range(let selection) = offer.target else { return }
        // The text the offer was made in — a document's own, where one is
        // open. Against the writing's prose the plan would be worked out
        // in text the writer is not looking at.
        let text = activeText
        let askedIn = reviewKey
        // As `restoreFromPage`: one plan at a time, and counted from the
        // asking until `makeRestore` has taken its own count, so a quit
        // meanwhile waits for it.
        guard !isRestoring else {
            refusedRestore = "One passage is being put back already. Try again in a moment."
            return
        }
        isRestoring = true
        wordsInFlight.begin()
        Task {
            defer { wordsInFlight.end() }
            let outcome = await reviewSession.restoring(selection, in: text)
            isRestoring = false
            guard askedIn == reviewKey else { return }
            // The plan was made in `text`, and in these marks, so it is put
            // back only there. Typed into while it was worked out — even a
            // character spelled another way, which Swift calls equal — its
            // ranges would splice in the wrong place.
            guard Self.sameUnits(activeText, text), case .plan(let plan)? = outcome,
                  Set(plan.marks) == offer.marks else {
                refusedRestore = "The writing changed while that was open, so nothing was put back."
                return
            }
            makeRestore(WritingReviewSession.PageRestore(
                base: text, restored: plan.applied(to: text), plan: plan
            ))
        }
    }


    /// Moves to the next marked passage, or the one before it, wrapping at
    /// either end: there is no other way to walk what the assistant
    /// changed, and walking them is what the pair of controls is for.
    private func stepToMarkedPassage(forward: Bool) {
        let ranges = reviewSession.ranges
        guard !ranges.isEmpty else { return }
        if activeEditorMode == .visual, let tipTapCoordinator {
            // The page knows where its own selection is; this does not.
            tipTapCoordinator.goToReviewMark(forward: forward)
            return
        }
        if forward {
            let after = NSMaxRange(activeSelection)
            activeSelection = ranges.first { $0.location > after } ?? ranges[0]
        } else {
            let before = activeSelection.location
            activeSelection = ranges.last { NSMaxRange($0) < before } ?? ranges[ranges.count - 1]
        }
    }

    /// Clears the marks in the selection: the page's own in the visual
    /// editor, the Markdown view's in Markdown. Nothing while the visual
    /// editor has no page ready — a tab just switched to, still loading:
    /// the selection kept is the Markdown view's, which the writer has not
    /// made on this page, and clearing by it would clear passages nobody
    /// selected.
    private func markSelectionAsReviewed() {
        guard marksAreFollowed else { return }
        guard activeEditorMode == .visual else {
            reviewSession.clear(range: activeSelection)
            return
        }
        guard let tipTapCoordinator else { return }
        let askedIn = reviewKey
        tipTapCoordinator.reviewMarkdownForSelection { clear in
            guard let clear, askedIn == reviewKey else { return }
            reviewSession.clear(markedMarkdown: clear.marked, pageText: clear.pageText, askedIn: askedIn)
        }
    }

    /// Whether there is a selection to clear by: see `markSelectionAsReviewed`.
    private var canMarkSelectionAsReviewed: Bool {
        activeEditorMode != .visual || tipTapCoordinator != nil
    }

    /// Whether ⌘S has something to write in this document, or in the writing
    /// for nil. The writing's can wait for the save, or the picture being
    /// stored, that is under way.
    private func documentCanSave(_ documentID: String?) -> Bool {
        if let documentID {
            guard let document = workspaceDocuments.first(where: { $0.id == documentID }) else {
                return false
            }
            return document.isDirty && !document.hasExternalConflict
        }
        return hasSavableContent && isDirty && newerCopy == nil && !isDeletedHere
    }

    /// Tab labels for the open companions, read the way "Main Prose" reads
    /// rather than as raw filenames. Computed over all of them at once because
    /// two files can format to one title, and then both show their paths.
    private var workspaceDocumentTitles: [String: String] {
        let titles = WorkspaceDocumentTitle.titles(for: workspaceDocuments.map(\.relativePath))
        return Dictionary(uniqueKeysWithValues: workspaceDocuments.map {
            ($0.id, titles[$0.relativePath] ?? WorkspaceDocumentTitle.formatted($0.relativePath))
        })
    }

    /// This writing's documents as its chat links them: the writing itself
    /// as "Main Prose", the rest by their tabs' names.
    private var chatDocuments: WritingChatDocuments {
        var tabs = [LampWritingWorkspace.draftFilename: "Main Prose"]
        let titles = workspaceDocumentTitles
        for document in workspaceDocuments {
            tabs[document.relativePath] = titles[document.id]
                ?? WorkspaceDocumentTitle.formatted(document.relativePath)
        }
        return WritingChatDocuments(workspace: workspaceURL, tabs: tabs)
    }

    /// Shows a place a chat link led to: its document's tab, then the place
    /// in it, by the link's words near the cited line, as a caret and a
    /// flash, in whichever view the document is open in. Never a selection,
    /// which the first keystroke would replace.
    ///
    /// The page's typing is read in first, as a tab switch reads it: the page
    /// reports edits after a pause, so a click just after typing would
    /// otherwise lose them to the switch, or look for the place in text the
    /// page no longer holds.
    private func showChatPlace(_ place: WritingChatDocuments.Place, words: String?) {
        let id: String? = place.relativePath == LampWritingWorkspace.draftFilename
            ? nil
            : workspaceDocuments.first { $0.relativePath == place.relativePath }?.id
        guard id != nil || place.relativePath == LampWritingWorkspace.draftFilename else { return }
        // A navigation of its own: a tab chosen, or another link followed,
        // while the page's text is read wins over this one.
        navigationTurn += 1
        afterPageText(latestOnly: true) { showCollectedChatPlace(place, in: id, words: words) }
    }

    private func showCollectedChatPlace(_ place: WritingChatDocuments.Place, in id: String?, words: String?) {
        // Closed while the page's text was read.
        if let id, !workspaceDocuments.contains(where: { $0.id == id }) { return }
        workspaceDocumentError = nil
        let switches = selectedWorkspaceDocumentID != id
        if switches { selectedWorkspaceDocumentID = id }  // this click's own navigation
        let text = id.flatMap { id in workspaceDocuments.first { $0.id == id }?.text } ?? content
        guard let found = LampWritingChatLink.place(words: words, lines: place.lines, in: text) else { return }
        let caret = NSRange(location: found.location, length: 0)
        if let id, let index = workspaceDocuments.firstIndex(where: { $0.id == id }) {
            workspaceDocuments[index].selection = caret
        } else {
            contentSelection = caret
        }
        if activeEditorMode == .visual,
           let marked = LampWritingReview.markedMarkdown(text, ranges: [found]) {
            // A switch gives the document a page of its own (`editorPane`),
            // which takes the place when it reports ready; so does a page
            // for it still being made.
            pendingChatReveal = nil
            if !switches, let tipTapCoordinator, holdsPage(for: id) {
                tipTapCoordinator.reveal(marked)
            } else {
                pendingChatReveal = PendingChatReveal(documentID: id, marked: marked)
            }
        } else {
            bodyReveal = BodyReveal(documentID: id, range: found)
            bodyRevealToken += 1
        }
    }

    private func title(of document: DevotionalWorkspaceEditorDocument) -> String {
        workspaceDocumentTitles[document.id]
            ?? WorkspaceDocumentTitle.formatted(document.relativePath)
    }


    private var agentContextDocument: String {
        WritingChatTurns.contextDocument(
            title: title, subtitle: subtitle, author: author, date: date, category: category,
            tags: tags, seriesName: seriesName, seriesOrder: seriesOrder, keyScriptures: keyScriptures,
            summary: summary, footnotes: footnotes
        )
    }


    // MARK: - Editing

    private var editorModeBinding: Binding<DevotionalEditorMode> {
        Binding(
            get: { editorMode },
            set: { switchEditorMode(to: $0) }
        )
    }

    private var editorSurfaceSelection: Binding<DevotionalEditorMode> {
        Binding(
            get: { activeEditorMode },
            set: { switchEditorMode(to: $0) }
        )
    }

    private var visualStyleLabel: String {
        tipTapSelection.state.heading == 0 ? "Body" : "H\(tipTapSelection.state.heading)"
    }

    private func switchEditorMode(to newMode: DevotionalEditorMode) {
        guard activeDocumentSupportsVisual, newMode != (requestedEditorMode ?? editorMode) else { return }
        requestedEditorMode = newMode
        modeRequest += 1
        let request = modeRequest
        // The Markdown view shows the text once the page's is in, so nothing
        // typed there can be overwritten by the page's last words arriving.
        // Only the latest choice: a click back before the page answered wins.
        // After every page's text, not only the one in front: a page of this
        // document still being let go would otherwise land after Markdown
        // typing, and be refused.
        afterPageText {
            // This request's own answer, not an earlier one for the same mode:
            // that read may be from before typing this one's covers.
            guard request == modeRequest else { return }
            requestedEditorMode = nil
            guard newMode != editorMode else { return }
            editorMode = newMode
            // Another surface: what the page had selected is not selected, and
            // a count still on its way is from before.
            status.selectedWordCount = nil
            readVisualSelectionSoon()
        }
    }

    /// Brings the visual editor's latest text into the document it is editing,
    /// before leaving it for the Markdown editor or another document. The editor
    /// reports what is typed only after a pause, so it has to be asked. The
    /// text goes where the page's reports go, its own document's binding
    /// (`TipTapEditorCoordinator.flush`); nothing here takes or compares it.
    /// `then` runs once the page's text is in, or at once if no page is
    /// being edited.
    private func collectVisualEditorText(then: (() -> Void)? = nil) {
        // Only a page made for the document selected: one still held from
        // the last is that document's, and is read as it is let go.
        // Hidden behind the Markdown view the page is still there, and may
        // hold a keystroke from the moment of the switch: read it either way.
        // What the Markdown view typed has gone to it since, or is refused.
        guard activeDocumentSupportsVisual, let coordinator = tipTapCoordinator,
              holdsPage(for: selectedWorkspaceDocumentID)
        else {
            then?()
            return
        }
        coordinator.flush { then?() }
    }

    /// One group of the format bar. The group's name is spoken rather than
    /// printed: captions over every group doubled the bar's height and
    /// crowded it, and each control already says what it does in its tooltip.
    private func editorControlGroup<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 2) {
            content()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var typefaceMenu: some View {
        Menu {
            Picker("Typeface", selection: $writingTypeface) {
                ForEach(ProseTypeface.allCases) { option in
                    Label(option.title, systemImage: option.systemImage).tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: "textformat.size")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.trailing, 2)
        .accessibilityLabel("Typeface")
        .help("Choose the writing's typeface")
    }

    private var textSizeSymbol: some View {
        Image(systemName: "textformat.size")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.trailing, 2)
            .accessibilityHidden(true)
    }

    /// - Parameter showsTypeface: whether the typeface can be chosen: the
    ///   Markdown pane's face is fixed.
    private func editorTextSizeControls(showsTypeface: Bool) -> some View {
        let scale = LampTextScale.writingEditorText
        return editorControlGroup("Text Size") {
            // The typeface, chosen where the writing is: the read view's
            // text menu, where it was, no longer shows the writer's own
            // (always-edit plan, decision 6).
            if showsTypeface { typefaceMenu } else { textSizeSymbol }
            Button {
                editorFontSize = scale.stepped(editorFontSize, by: -1)
            } label: {
                toolbarIcon("minus")
            }
            .accessibilityLabel("Smaller")
            .disabled(!scale.canDecrease(editorFontSize))
            .help("Decrease editor text size")

            Text("\(editorFontSize.formatted(.number.precision(.fractionLength(0)))) pt")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.primary.opacity(0.8))
                .frame(minWidth: 36)

            Button {
                editorFontSize = scale.stepped(editorFontSize, by: 1)
            } label: {
                toolbarIcon("plus")
            }
            .accessibilityLabel("Larger")
            .disabled(!scale.canIncrease(editorFontSize))
            .help("Increase editor text size")
        }
    }

    /// A toolbar button's icon, in a box of its own.
    ///
    /// A symbol's own height is what would decide a button's height, and
    /// the symbols here are nothing like each other: `minus` drew a button
    /// 15.5pt tall where `link` drew one of 28.5, with four more heights in
    /// between and no two of the rest matching. Boxing every icon the same
    /// makes every button the same.
    private func toolbarIcon(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .frame(width: 16, height: 16)
    }

    private func visualCommandButton(
        _ title: String,
        systemImage: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { toolbarIcon(systemImage) }
            .buttonStyle(FormatBarButtonStyle(isActive: isActive))
            .accessibilityLabel(title)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .help(title)
    }

    private func markdownCommandButton(_ command: MarkdownCommand) -> some View {
        Button {
            apply(command)
        } label: {
            toolbarIcon(command.systemImage)
        }
        .accessibilityLabel(command.title)
        .help(command.title)
    }

    private func apply(_ command: MarkdownCommand) {
        let result = command.apply(
            to: activeTextBinding.wrappedValue,
            selection: activeSelectionBinding.wrappedValue
        )
        activeTextBinding.wrappedValue = result.text
        activeSelectionBinding.wrappedValue = result.selection
    }

    private func insert(_ snippet: String, onOwnLine: Bool = true) {
        let result = MarkdownEditor.insert(
            snippet,
            in: activeTextBinding.wrappedValue,
            selection: activeSelectionBinding.wrappedValue,
            onOwnLine: onOwnLine
        )
        activeTextBinding.wrappedValue = result.text
        activeSelectionBinding.wrappedValue = result.selection
    }

    private func insertScriptureLink() {
        guard let reference = model.selectedVerseReference else { return }
        let description = LampBibleReferenceFormatter.describeRange(from: reference, to: reference)
        let url = "lampbible://read?reference=\(reference)"
        if isEditingVisually, let coordinator = tipTapCoordinator {
            coordinator.getSelectedText { selectedText in
                if selectedText.isEmpty {
                    coordinator.insertTextLink(label: description, url: url)
                } else {
                    coordinator.insertLink(url: url)
                }
            }
        } else {
            insert("[\(description)](\(url))", onOwnLine: false)
        }
    }

    private func attachMedia() {
        let panel = NSOpenPanel()
        panel.title = "Attach Image or Audio"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .audio]
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }
        Task {
            do { try await storeAndInsertMedia(sourceURL) }
            catch { status.saveState = .failed(error.localizedDescription) }
        }
    }

    /// A recording sheet can outlive a change of ID. Read the current ID
    /// here, after the save, and keep the turn through metadata and insertion.
    private func storeAndInsertMedia(_ sourceURL: URL) async throws {
        await writes.waitUntilIdle()
        guard !isLeaving, newerCopy == nil, writes.beginStorage() else {
            throw LampLibraryError.invalidPersonalContent("The writing is changing. Try attaching the file again.")
        }
        wordsInFlight.begin()
        defer {
            if writes.finish() { saveWhatIsLeft() }
            lookForNewerCopy(in: model.devotionals)
            wordsInFlight.end()
        }
        let storedURL = try await model.library.storePersonalDevotionalMedia(
            from: sourceURL, devotionalID: identifier
        )
        let isImage = UTType(filenameExtension: storedURL.pathExtension)?
            .conforms(to: .image) == true
        let label = storedURL.deletingPathExtension().lastPathComponent
        if !isEditingPrimaryDocument {
            // Only the writing keeps a list of its media, so a file
            // beside it links the stored file by name. The visual
            // editor writes a media ID it doesn't know as that link.
            let filename = storedURL.lastPathComponent
            if isEditingVisually, let coordinator = tipTapCoordinator {
                if isImage {
                    coordinator.insertImage(mediaID: filename, caption: label, localURL: storedURL)
                } else {
                    coordinator.insertAudio(mediaID: filename, caption: "▶︎ \(label)")
                }
                return
            }
            let legacyURL = "lamp-media://\(identifier)/\(filename)"
            insert(isImage
                ? "![\(label)](\(legacyURL))"
                : "[▶︎ \(label)](\(legacyURL))")
            return
        }
        let reference = try await registerMedia(
            at: storedURL, type: isImage ? .image : .audio, label: label
        )
        let portableURL = "media/\(reference.id)"
        if isEditingPrimaryDocument, editorMode == .visual, let coordinator = tipTapCoordinator {
            if isImage {
                coordinator.insertImage(
                    mediaID: reference.id,
                    caption: label,
                    localURL: storedURL
                )
            } else {
                coordinator.insertAudio(
                    mediaID: reference.id,
                    caption: "▶︎ \(label)"
                )
            }
        } else {
            insert(isImage
                ? "![\(label)](\(portableURL))"
                : "[▶︎ \(label)](\(portableURL))")
        }
    }

    private func registerMedia(
        at url: URL,
        type: LampDevotionalMediaType,
        label: String
    ) async throws -> LampDevotionalMediaReference {
        let filename = url.lastPathComponent
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let dimensions: (width: Int, height: Int)?
        if type == .image, let image = NSImage(contentsOf: url),
           let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            dimensions = (bitmap.width, bitmap.height)
        } else {
            dimensions = nil
        }
        let duration: Double?
        if type == .audio,
           let time = try? await AVURLAsset(url: url).load(.duration) {
            let seconds = CMTimeGetSeconds(time)
            duration = seconds.isFinite && seconds >= 0 ? seconds : nil
        } else {
            duration = nil
        }
        let reference = LampDevotionalMediaReference(
            type: type, filename: filename,
            mimeType: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                ?? "application/octet-stream",
            size: size, width: dimensions?.width, height: dimensions?.height,
            duration: duration, alt: type == .image ? label : nil
        )
        mediaJSON = try LampPortableDevotionalMedia.appending(reference, to: mediaJSON)
        tipTapCoordinator?.updateRichMediaIDs(Set(mediaReferences.map(\.id)))
        return reference
    }

    // MARK: - Persistence

    /// ⌘S: writes whatever is open here, and nothing when there is nothing
    /// to write.
    ///
    /// The guard is why it can be pressed at any time. Without it a reflex
    /// ⌘S over a saved writing would write the file again, which is a new
    /// revision for sync to carry and a conflict to settle on another
    /// device, for no change in the words. A file changed outside Lamp is
    /// held back the same way: that is a conflict to answer in the status
    /// bar, not something to overwrite from a shortcut.
    ///
    /// The save is made once the page's text is in. The visual page reports
    /// typing only after a pause, so a ⌘S just after a keystroke would write
    /// the copy from before it, or nothing over a document that had looked
    /// saved. So the guard is asked then too, and only then: asked before,
    /// it would turn that second case away. What is saved is the document in
    /// front as ⌘S is pressed, though another tab is chosen while the page
    /// answers.
    private func saveActiveDocument() {
        let documentID = selectedWorkspaceDocumentID
        afterPageText {
            guard documentCanSave(documentID) else { return }
            if let documentID {
                saveWorkspaceDocument(documentID)
            } else {
                saveAgain()
            }
        }
    }

    private func saveDirtyWorkspaceDocuments() {
        workspace.saveDirty { saveWorkspaceDocument($0) }
    }

    private func createWorkspaceDocument(named proposedName: String) -> String? {
        guard !isDeletedHere else { return Self.deletedHere }
        do {
            let created = try WorkspaceTextFileStore.createMarkdownDocument(
                named: proposedName, in: workspaceURL, savedBy: documentSaver
            )
            return openCreatedDocument(created)
        } catch {
            return error.localizedDescription
        }
    }

    private func reconcileReviews(_ listing: WorkspaceListing) {
        listing.reconcileReviews(
            writingID: identifier, store: LampWritingReviewStore(rootURL: model.library.rootURL), obligations: model.reviewObligations
        )
    }

    /// Answers why it was not opened, where that is for the writer to know.
    private func openCreatedDocument(_ created: WorkspaceNewDocument) -> String? {
        let snapshot = created.snapshot
        take(created.outcome, of: snapshot.url.lastPathComponent, holding: snapshot.contents)
        // Its words are kept by now, and its file goes with the writing.
        guard !isDeletedHere else { return Self.deletedHere }
        let needsDevotionalRecord = !model.devotionals.contains { isThisWriting($0) }
        guard let id = workspace.open(
            snapshot, in: workspaceURL, byHand: false, reconcileReviews: reconcileReviews
        ) else { return nil }
        workspaceDocuments.sort {
            $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }
        workspaceIsAvailable = true
        workspaceDocumentsInitialized = true
        selectWorkspaceDocument(id)
        if needsDevotionalRecord {
            // The library requires one authored field for a durable record.
            // A neutral title keeps an outline-first workspace reachable
            // without pretending the companion filename is the talk title.
            if !hasSavableContent { title = "Untitled" }
            save()
        }
        return nil
    }

    private func showActiveRevisionHistory() {
        guard let documentPath = activeRevisionDocumentPath else { return }
        let documentID = activeWorkspaceDocument?.id
        let shownText = activeWorkspaceDocument?.persistedText
        let documentTitle = activeWorkspaceDocument.map(title(of:)) ?? "Main Prose"
        let workspace = workspaceURL
        Task {
            do {
                let revisions = try await WorkspaceListing.history(for: documentPath, in: workspace)
                revisionHistoryRequest = DevotionalRevisionHistoryRequest(
                    documentID: documentID,
                    documentPath: documentPath,
                    documentTitle: documentTitle,
                    shownText: shownText,
                    revisions: revisions
                )
            } catch {
                if let documentID,
                   let index = workspaceDocuments.firstIndex(where: { $0.id == documentID }) {
                    workspaceDocuments[index].errorMessage = error.localizedDescription
                } else {
                    status.saveState = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func restoreRevision(
        _ markdown: String,
        request: DevotionalRevisionHistoryRequest
    ) {
        if let documentID = request.documentID {
            guard let shown = request.shownText else { return }
            afterPageText {
                onceThePageHasAnswered(documentID, until: Date().addingTimeInterval(2)) {
                    guard !editorIsGone,
                          let document = workspaceDocuments.first(where: { $0.id == documentID }),
                          document.relativePath == request.documentPath, document.text != markdown else { return }
                    saveWorkspaceDocument(documentID, intent: .restore(markdown, replacing: shown))
                }
            }
            return
        }

        guard content != markdown else { return }
        // Recorded before the draft is replaced, so an interrupted restore leaves
        // the version it moved away from recoverable rather than lost.
        //
        // **Including whatever is in the file.** A run outlives the agent
        // pane, so `draft.md` can hold something this editor has not taken
        // up yet — and with the pane closed there is nothing polling for
        // it. Recording only what this view holds wrote that version out
        // of existence. The same two steps a save makes: what arrived
        // first, then the restore on top of it.
        let onDisk = try? WorkspaceTextFileStore.openableSnapshot(
            at: workspaceURL.appendingPathComponent(
                DevotionalAgentRevisionStore.primaryDocumentPath
            ),
            in: workspaceURL
        ).contents
        let restored = savedRevisions(
            persisted: content,
            onDisk: onDisk,
            submitted: markdown,
            changeKind: .restoration
        )
        let workspace = workspaceURL
        wordsInFlight.begin()
        Task {
            // Ended once its save has begun, which is counted in its turn
            // before `save()` returns.
            defer { wordsInFlight.end() }
            do {
                try await recordWorkspaceRevisions(
                    restored,
                    documentPath: DevotionalAgentRevisionStore.primaryDocumentPath
                )
                try WorkspaceTextFileStore.write(
                    markdown,
                    to: workspace.appendingPathComponent(
                        DevotionalAgentRevisionStore.primaryDocumentPath
                    ),
                    in: workspace
                )
                try await DevotionalAgentRevisionHistory.shared.markSynced(
                    markdown,
                    in: workspace
                )
                documentLineage += 1
                content = markdown
                save()
            } catch {
                status.saveState = .failed(error.localizedDescription)
            }
        }
    }

    /// Opens any text file in the workspace, at any depth.
    ///
    /// The tabs list the writing's companions automatically; infrastructure,
    /// context and skills are left out so they don't bury them. That is a
    /// reason not to list a file, not a reason to refuse to open it, so
    /// anything in the workspace can be opened deliberately from here.
    private func openWorkspaceFile() {
        let panel = NSOpenPanel()
        panel.title = "Open Workspace File"
        panel.message = "Choose a file from this writing's workspace."
        panel.prompt = "Open"
        panel.directoryURL = workspaceURL
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = true
        guard panel.runModal() == .OK else { return }

        var opened: String?
        workspaceDocumentError = nil
        prepareObservations()
        for url in panel.urls {
            do {
                if let id = try workspace.openByHand(
                    url, in: workspaceURL, trashing: trashing, turn: agentChatTurn, reconcileReviews: reconcileReviews
                ) {
                    closedTabs.remove(id)
                    opened = id
                }
            } catch {
                workspaceDocumentError = error.localizedDescription
            }
        }
        workspaceDocuments.sort {
            $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }
        if let opened { selectWorkspaceDocument(opened) }
    }

    /// Writes transitions to a document's history, in the order they happened.
    private func recordWorkspaceRevisions(
        _ pending: [PendingWorkspaceRevision],
        documentPath: String
    ) async throws {
        let writer = WorkspaceHistoryWriter.writer(in: workspaceURL)
        try await writer.record(pending.map { .init($0, path: documentPath) }).value
    }

    /// Main Prose restores also collect the current draft.
    private func savedRevisions(
        persisted: String,
        onDisk: String?,
        submitted: String,
        changeKind: DevotionalAgentRevisionKind
    ) -> [PendingWorkspaceRevision] {
        // No file to compare against: it was deleted, and the save recreated it.
        let base = onDisk ?? ""
        var pending: [PendingWorkspaceRevision] = []
        if base != persisted {
            pending.append(PendingWorkspaceRevision(
                kind: .agentEdit,
                before: persisted,
                after: base,
                turnID: agentChatTurn
            ))
        }
        if submitted != base {
            pending.append(PendingWorkspaceRevision(
                kind: changeKind,
                before: base,
                after: submitted,
                // The writer's own change, even where it lands during a
                // turn. Only what the agent wrote is the turn's to undo.
                turnID: changeKind == .agentEdit ? agentChatTurn : nil
            ))
        }
        return pending
    }

    /// Carries a document's marks onto the text its save wrote.
    ///
    /// Every save of the writing's prose does this through the library;
    /// nothing did it for the documents beside it, so the first keystroke
    /// after a mark would stray every one of them. The rule is core's
    /// (`LampWritingDocumentReview.carry`), which the phone calls too.
    ///
    /// In line with the saves' carries and off the main actor, for the
    /// reason `WritingReviewWork` exists: the whole document is compared,
    /// and a carry asked for before a turn's marks were made must be done
    /// before them or it would take the turn's new marks back to the text
    /// before it.
    /// The texts the writing's own marks are carried from.
    ///
    /// Not the session's: it follows whichever document is open, and a
    /// prose save that took its texts from there would hand the outline's
    /// words to the writing's carry and leave out the prose's own —
    /// marks stranded at anchors nothing matches, and never retired.
    private var knownProseTexts: [String] {
        WritingReviewTexts.shared.known(for: WritingReviewKey(writingID: identifier))
    }

    private func carryReviewMarks(
        ofDocument documentID: String, to saved: String, from previous: String
    ) {
        // Not `showsReviewMarks`: a record already written must be
        // carried onto every save whether or not its marks are being
        // drawn. Left behind while they were hidden, it stays anchored in
        // a body that no longer exists — passages gone from review
        // without ever being retired, and stale marks waking on wording
        // that happens to match. Core writes nothing where there is no
        // record, so a document nobody marked costs a file check.
        guard let document = workspaceDocuments.first(where: { $0.id == documentID }),
              let name = reviewDocumentName(of: document)
        else { return }
        let key = WritingReviewKey(writingID: identifier, document: name)
        let known = WritingReviewTexts.shared.known(for: key) + [previous]
        WritingReviewTexts.shared.remember(saved, for: key)
        let store = LampWritingReviewStore(rootURL: model.library.rootURL)
        let writingID = identifier
        let url = document.url
        let root = workspaceURL
        WritingReviewWork.shared.run {
            // Only while the file still holds what this save wrote. A
            // carry waits its turn, and a sync pass can resolve a
            // conflict meanwhile — keeping this body as a copy and
            // putting the other device's at this name. Carried anyway,
            // the marks of a body that is no longer here would retire
            // the passages of the one that is.
            guard let onDisk = try? WorkspaceTextFileStore.observeOpened(at: url, in: root).text,
                  onDisk.utf8.elementsEqual(saved.utf8)
            else { return }
            _ = try? LampWritingDocumentReview.carry(
                saved, ofDocument: name, writingID: writingID, from: known, in: store
            )
            // And again if the file moved on while that was running: a
            // pass can replace the body between the check above and the
            // record being written, and the record would then describe a
            // body nobody holds — passages still plainly there, their
            // marks retired. Carried forward instead, from the text this
            // carry just wrote to the one that stands now.
            if let now = try? WorkspaceTextFileStore.observeOpened(at: url, in: root).text,
               !now.utf8.elementsEqual(saved.utf8) {
                _ = try? LampWritingDocumentReview.carry(
                    now, ofDocument: name, writingID: writingID,
                    from: known + [saved], in: store
                )
            }
        }
    }

    @discardableResult
    private func saveWorkspaceDocument(
        _ documentID: String, intent: WorkspaceDocumentSave.Intent = .edit
    ) -> WritingWorkspaceDocuments.Save? {
        guard !isDeletedHere else {
            // Left unsaved, for the way out to keep.
            if case .restore = intent { refusedRestore = Self.deletedHere }
            return nil
        }
        guard let document = workspaceDocuments.first(where: { $0.id == documentID }) else { return nil }
        prepareObservations()
        guard let saved = workspace.save(
            document, in: workspaceURL, closed: closedTabs.contains(documentID),
            intent: intent, turn: agentChatTurn, savedBy: documentSaver
        ) else {
            if case .restore = intent, let reason = workspace.operationError,
               workspaceDocuments.first(where: { $0.id == documentID })?.hasExternalConflict == false {
                refusedRestore = reason
            }
            return nil
        }
        let submittedText = saved.text
        let persistedText = saved.previous ?? document.persistedText
        carryReviewMarks(ofDocument: documentID, to: submittedText, from: persistedText)
        take(saved.outcome, of: document.relativePath, holding: submittedText)
        // What this save's own copy of the document is proof of. The
        // writing's save settles the prose's; nothing settled a
        // document's, so a restore made in one stayed owed for ever.
        if let document = workspaceDocuments.first(where: { $0.id == documentID }),
           let name = reviewDocumentName(of: document) {
            settleOwedRestores(
                in: submittedText,
                for: WritingReviewKey(writingID: identifier, document: name),
                held: submittedText
            )
        }
        return saved
    }

    private var documentSaver: LampDocumentSaver {
        .person(besideWriting: identifier, in: model.library)
    }

    /// An edit of a companion document is an edit of the writing: one
    /// deleted on another device is put back with it, as an edit of its text
    /// would, from the text here whether or not it has changed. Core says
    /// when that is, and never for a writing deleted on this Mac, whose text
    /// then stays on screen (`isDeletedHere`). The document's own words went
    /// to a file the next sweep takes, so they are kept as a recovery copy.
    private func take(_ outcome: LampDocumentSaveOutcome, of path: String, holding text: String) {
        // The editor may follow a recovered copy, or have gone, before a
        // retry has its answer.
        let saved = identifier, files = recoveryFiles, exit = workspace.exit, queue = model.writingRecoveries
        let editor = editorClaim.token
        UnrecordedDocumentSaves.shared.take(outcome, for: saved, document: (path, text), editor: editor, deletedHere: { documents in
            // One just made can have no words to keep.
            exit.keepLocally(documents.filter { !$0.value.isEmpty }, files: files, queue: queue)
            if LampExactID.same(identifier, saved) { showDeletedHere() }
        }) {
            if LampExactID.same(identifier, saved), writingHold?.isReleased == false {
                status.putBackOwed = UUID()
                saveAgain()
            }
        }
    }

    private static let deletedHere = "This writing was deleted on this Mac."

    /// The list can still have the row, since whatever deleted it told
    /// nobody. Taken out of it here, the row is listed again only where the
    /// writing really is back.
    private func showDeletedHere() {
        isDeletedHere = true
        status.putBackOwed = nil
        status.saveState = .failed(Self.deletedHere)
        let deleted = identifier
        Task {
            if let stored = await model.dropWritingDeletedHere(id: deleted), isThisWriting(stored) { showStoredAgain(stored) }
        }
    }

    /// The writing is back in the library, so its saves go on, beginning
    /// with what was typed meanwhile. A copy older than the one held, from a
    /// device that never had this editor's last save, settles nothing: what
    /// that save held is still only here.
    private func showStoredAgain(_ stored: LampDevotional) {
        guard isDeletedHere || status.putBackOwed != nil else { return }
        if status.putBackOwed != nil, let heldRevision, let storedRevision = stored.lastModified,
           LampAgentRemoteWritingRevision.of(lastModified: storedRevision)
            < LampAgentRemoteWritingRevision.of(lastModified: heldRevision) {
            return saveAgain()
        }
        isDeletedHere = false
        status.putBackOwed = nil
        if case .failed(let reason) = status.saveState, reason == Self.deletedHere || !isDirty {
            status.saveState = .idle
        }
    }

    private func acceptExternalWorkspaceDocument(_ documentID: String) {
        guard let index = workspaceDocuments.firstIndex(where: { $0.id == documentID }) else {
            return
        }
        if workspaceDocuments[index].wasRemovedExternally {
            let landing = WritingWorkspaceTabs.landing(afterClosing: documentID, shown: shownTabs)
            workspace.acceptExternal(documentID)
            closedTabs.remove(documentID)
            if selectedWorkspaceDocumentID == documentID {
                navigate(to: landing ?? nil)
            }
            return
        }
        guard workspaceDocuments[index].externalText != nil else { return }
        workspace.acceptExternal(documentID)
    }

    private func prepareObservations() {
        let observer = workspace.observe(in: workspaceURL)
        observer.review = showsReviewMarks ? WritingReviewChanges(
            writingID: identifier, store: LampWritingReviewStore(rootURL: model.library.rootURL)
        ) : nil
    }

    @MainActor
    private func monitorWorkspaceDocuments() async {
        refreshWorkspaceDocuments()
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            pollWorkspace()
        }
    }

    /// The poll: the workspace read away from the main thread, for a hint
    /// only, and looked at here only if the hint says it might have changed.
    ///
    /// Read on the main thread, every 700 ms, the companions were each read
    /// whole while the writer typed, and on a workspace of long documents a
    /// read held a key back. Nearly always nothing has changed, and the read
    /// away answers only that: whether the files there might differ from
    /// what the editor holds (`WorkspaceHint`). Where they might, the look
    /// is made as every other look is, from the disk read here and now, so
    /// nothing read away is ever taken for the disk's word: a read away can
    /// be overtaken (a save, a file closed and opened again, a sync landing,
    /// a write the assistant declares) and acted on, any of those went
    /// wrong. Overtaken, a hint that something changed costs a look that
    /// finds nothing, and one that nothing did leaves the change to the next
    /// poll.
    ///
    /// Where what the editor holds is not something a read can be compared
    /// with (`WorkspaceKnown.of`), the look is made here at once, as before.
    private func pollWorkspace() {
        guard !diskLookWaitsOnPage, !workspacePoll.isReading else { return }
        self.workspace.observations?.history.retryIfNeeded()
        let workspace = workspaceURL
        guard var known = WorkspaceKnown.of(
            workspaceDocuments, closed: closedTabs,
            in: workspace, available: workspaceIsAvailable,
            initialized: workspaceDocumentsInitialized, trashing: !trashing.isEmpty
        ) else {
            refreshWorkspaceDocuments()
            return
        }
        known.unreadable = self.workspace.observations?.unreadableRoutes ?? []
        known.generations = self.workspace.observations?.generations(for: workspaceDocuments) ?? [:]
        let watched = self.workspace.watchedURLs
        let handOpened = workspaceDocuments.filter(\.isHandOpened).map { ($0.relativePath, $0.url) }
        Task {
            await workspacePoll.tick(
                known: known,
                readAway: { WorkspaceRead.of(workspace, handOpened: handOpened, observing: watched) },
                mayLook: { !editorIsGone && !diskLookWaitsOnPage && workspace == workspaceURL },
                readHere: { readWorkspaceHere() },
                look: { lookAtWorkspace(underTurn: agentChatTurn, pageTextIsIn: false, read: $0) }
            )
        }
    }

    /// Brings the open document tabs back in line with the workspace on disk.
    ///
    /// Polled several times a second, so it works on a copy and publishes it only
    /// when it differs. Assigning the documents unconditionally — the array was
    /// re-sorted on every pass — invalidated this view a few times a second
    /// whether or not an agent had touched anything, and the editor is a large
    /// view to rebuild while someone is typing into it.
    private func refreshWorkspaceDocuments() {
        lookAtWorkspace(underTurn: agentChatTurn, pageTextIsIn: false, read: readWorkspaceHere())
    }

    /// The workspace as it is on disk now, read on the main thread.
    private func readWorkspaceHere() -> WorkspaceRead {
        prepareObservations()
        return WorkspaceRead.of(
            workspaceURL,
            handOpened: workspaceDocuments.filter(\.isHandOpened).map { ($0.relativePath, $0.url) },
            observing: workspace.watchedURLs
        )
    }

    /// A page of this document may hold typing it has not reported: the
    /// page in front is its, or one of its is still being let go.
    private func pageMayHoldTyping(_ documentID: String) -> Bool {
        holdsPage(for: documentID) || PageReleaseReads.shared.isOwed(pageKey(documentID))
    }

    /// Only the page decision waits. A fresh look uses the turn then open.
    private func lookAgainAfterPageText() {
        workspace.waitForPage({ afterPageText($0) }) {
            guard !editorIsGone else { return }
            lookAtWorkspace(underTurn: agentChatTurn, pageTextIsIn: true, read: readWorkspaceHere())
        }
    }

    /// Gives the page in front a file's text the document has just taken
    /// from disk, only if the page holds no typing since it was read: that
    /// typing would not be reported yet, and the text would go over it. If
    /// it does hold some, the typing goes to the document, and the file's
    /// text is held beside it as a conflict, as the look holds it for any
    /// document with unsaved work.
    ///
    /// `arrived`, a version from another device, goes in as a document of its
    /// own, which Undo stops at; an edit made here, the assistant's say, can
    /// be undone.
    private func giveTakenTextToThePage(_ text: String, arrived: Bool, inDocument id: String) {
        guard let coordinator = tipTapCoordinator else { return }
        coordinator.replaceIfUnchanged(text, asNewDocument: arrived) { replaced in
            // Refused: the page held typing the file never saw. It reaches the
            // document now, or by the page's release read if a tab switch let
            // the page go meanwhile, so the document may not look dirty yet.
            // The conflict is flagged either way, before any save can write
            // the typing over the file's text unasked.
            guard !replaced,
                  let index = workspaceDocuments.firstIndex(where: { $0.id == id }),
                  workspaceDocuments[index].persistedText == text
            else { return }
            workspaceDocuments[index].externalText = text
        }
    }

    /// `refreshWorkspaceDocuments`, with what it records said to be `turn`'s.
    /// With `pageTextIsIn`, the page's text has just been read in, so a
    /// document that looks clean is.
    /// What `read` found is looked at against the documents as they are now.
    private func lookAtWorkspace(underTurn turn: UUID?, pageTextIsIn: Bool, read: WorkspaceRead) {
        do {
            let available = read.available
            if workspaceIsAvailable != available { workspaceIsAvailable = available }
            let look = try workspace.look(
                read, in: workspaceURL, initialized: workspaceDocumentsInitialized,
                ignoring: trashing, turn: turn, reconcile: reconcileReviews,
                pageMayHoldTyping: { !pageTextIsIn && pageMayHoldTyping($0) }
            )
            var documents = look.documents
            for file in look.adopted where closedTabs.contains(file.id) { changedWhileClosed.insert(file.id) }
            // A closed tab's file gone, with nothing unsaved in it, has no
            // tab to say so and nothing to answer: the removal is recorded
            // above, and the document goes, from the closed set too. Not
            // from a workspace that is missing altogether, which would
            // otherwise forget every closed tab when it came back.
            if available {
                let gone = Set(documents.filter { document in
                    document.wasRemovedExternally && !document.unreadable && closedTabs.contains(document.id)
                        && !document.isDirty && document.id != selectedWorkspaceDocumentID
                        && !pageMayHoldTyping(document.id)
                }.map(\.id))
                if !gone.isEmpty {
                    documents.removeAll { gone.contains($0.id) }
                    closedTabs.subtract(gone)
                    changedWhileClosed.subtract(gone.map(Optional.some))
                }
            }
            documents.sort {
                $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
            }
            workspace.set(documents)
            for file in look.adopted where holdsPage(for: file.id) {
                giveTakenTextToThePage(file.text, arrived: file.arrived, inDocument: file.id)
            }
            if !workspaceDocumentsInitialized { workspaceDocumentsInitialized = true }
            if look.needsPage { lookAgainAfterPageText() }
        } catch {
            guard let selectedWorkspaceDocumentID,
                  let index = workspaceDocuments.firstIndex(where: {
                      $0.id == selectedWorkspaceDocumentID
                  }) else { return }
            workspaceDocuments[index].errorMessage = error.localizedDescription
        }
    }

    private func resetWorkspace() {
        navigate(to: nil)
        workspaceIsAvailable = false
        workspaceDocumentsInitialized = false
        revisionHistoryRequest = nil
        showingNewWorkspaceDocument = false
        showingRecoveryCopies = false
        trashRequest = nil
        trashing = []
    }

    private func load() async {
        await WritingEditorLoad.open(id: request.devotionalID, in: model, active: {
            !isLeaving && !editorIsGone && !isTurnedAway && !hasLoaded
        }, apply: applyOpening)
    }

    private func applyOpening(_ load: WritingEditorLoad?) {
        workspaceDocuments = []
        resetWorkspace()
        guard let load else {
            let destination = request.draftDestination(in: model.editableWritingModules)
            if destination.id != LampPersonalModule.writing.id {
                let group = model.editors(in: destination.id)
                guard !group.closedHere else {
                    closeIfDeletedHere(identifier)
                    return
                }
                group.drafts.insert(LampExactID(identifier))
                draftEditors = group
            }
            moduleID = destination.id
            moduleName = destination.name
            date = Self.today
            mediaJSON = nil
            originalContentJSON = nil
            originalPlainContent = ""
            originalProjectedMarkdown = ""
            status.savedFields = editedFields
            hasLoaded = true
            return
        }
        let devotional = load.writing
        if (request.opensAgentPane || mount.assistantRequested), aiFeaturesEnabled { showingAgentWorkspace = true }
        identifier = devotional.id
        keptEdits = nil
        keptCopyID = nil
        keptCopyText = nil
        mediaCache.seed(load)
        visualPage.opening = load.page
        show(devotional, markdown: load.page.markdown)
        writingHold?.release()
        writingHold = takeHold(
            devotional.id, revision: devotional.lastModified ?? .distantPast,
            digest: load.digest
        )
        if let place = places?.place(of: devotional.id, in: devotional.moduleID) {
            foldedOpen = place.folds
            if place.showsMarkdown { editorMode = .markdown }
        }
    }

    /// Notes how the writing is left, for the window's next editor of it.
    private func leavePlace() {
        guard hasLoaded, !isTurnedAway else { return }
        places?.leave(identifier, in: moduleID, at: WritingPlace(
            // Not where the page failed: that is no choice of the writer's.
            showsMarkdown: (requestedEditorMode ?? editorMode) == .markdown
                && !visualPage.failed(selectedWorkspaceDocumentID),
            folds: foldedOpen
        ), isNew: request.devotionalID == nil)
    }

    /// A hold on the writing that, while this editor is open, answers
    /// whether what it has is stored (`storeForReader`). Taken on the way
    /// out, it answers nothing: the way out's saves are waited for instead.
    private func takeHold(_ writingID: String, revision: Date, digest: String?) -> WritingHold {
        var store: (@MainActor () async -> WritingStored)?
        if !editorIsGone { store = { await storeForReader() } }
        return WritingChatTurns.hold(writingID, revision: revision, digest: digest, editor: editorClaim.token, store: store)
    }

    /// What the way out leaves unstored, if anything: said, as the hold is
    /// given up, to a Share or Export waiting on it.
    private var leavingVerdict: WritingStored? {
        if newerCopy != nil { return .newerCopy }
        guard isDirty else { return nil }
        if case .failed(let reason) = status.saveState { return .unsaved(reason) }
        return .unsaved(nil)
    }

    /// Reads the page, saves what it holds if that is not stored, and says
    /// whether the stored writing now holds what the page had: for Share and
    /// Export, which read the stored writing.
    private func storeForReader() async -> WritingStored {
        // Counted from the ask, before anything is waited on: a keep that
        // runs while the page is read, or a save already going finishes,
        // leaves the editor clean.
        let keepsBefore = keepsBegun
        guard await writes.waitUntilIdle(for: .seconds(60)) else { return .stillSaving }
        var keptAsCopy = newerCopy != nil
        await withCheckedContinuation { (read: CheckedContinuation<Void, Never>) in
            afterPageText { read.resume() }
        }
        await wordsInFlight.settled(within: .seconds(60))
        // A newer copy being kept when asked, or one coming in over the
        // save made here: the page shows it, not what the writer was
        // looking at.
        var savedHere = false
        if isDirty, hasSavableContent, newerCopy == nil {
            savedHere = await saveAndWait()
        }
        keptAsCopy = keptAsCopy || keepsBegun != keepsBefore || newerCopy != nil
        await wordsInFlight.settled(within: .seconds(60))
        let failure: String? = if case .failed(let reason) = status.saveState { reason } else { nil }
        return WritingStored.of(
            isDirty: isDirty,
            savedHere: savedHere, failure: failure,
            newerCopyWaits: newerCopy != nil, keptAsCopy: keptAsCopy
        )
    }

    /// Puts a stored copy of the writing in the editor as it stands: on
    /// opening, and when a newer one comes in.
    private func show(_ devotional: LampDevotional, markdown: String) {
        moduleID = devotional.moduleID
        moduleName = devotional.moduleName
        createdDate = devotional.created
        title = devotional.title
        subtitle = devotional.subtitle ?? ""
        author = devotional.author ?? ""
        date = devotional.date ?? Self.today
        tags = devotional.tags.joined(separator: ", ")
        originalCategory = devotional.category
        // Blank, not the first kind offered: a writing with no kind keeps
        // none, rather than being given one by having been opened.
        category = LampWritingCategory.displayName(devotional.category) ?? ""
        seriesName = devotional.seriesName ?? ""
        seriesOrder = devotional.seriesOrder ?? 0
        summary = devotional.summary ?? ""
        documentLineage += 1
        prose.takeArrival(markdown)
        originalContentJSON = devotional.contentJSON
        originalPlainContent = devotional.content
        originalProjectedMarkdown = markdown
        mediaJSON = devotional.mediaJSON
        footnotes = devotional.footnotes ?? ""
        keyScriptures = devotional.keyScriptures
        status.saveState = .idle
        status.savedFields = editedFields
        status.putBackOwed = nil
        heldRevision = devotional.lastModified
        newerCopy = nil
        keepingFailed = nil
        hasLoaded = true
    }

    /// Looks for a stored copy saved after the one this editor holds: one
    /// sync brought in from another device. With nothing typed since, it is
    /// simply shown; over edits of the writer's own, those are kept first.
    /// Asked as the writings change, and again as a save finishes, since a
    /// copy that lands while a save is working is seen only then.
    private func writingsChanged(_ devotionals: [LampDevotional]) {
        lookForNewerCopy(in: devotionals)
        // Only said: nothing acts on it, so it may lag. Saved once and no
        // longer listed, it was deleted elsewhere; put back, listed again.
        let listed = devotionals.first(where: isThisWriting), hadLeft = isGoneElsewhere
        isGoneElsewhere = hasLoaded && heldRevision != nil && listed == nil
        // Only a row that had left the list can have come back.
        if let listed, hadLeft { showStoredAgain(listed) }
    }

    /// Asked by a Delete here: this editor's writing, by exact id, moves
    /// on. One that has claimed the writing and not yet loaded it is asked
    /// too, by the id it claimed, and does not load it after.
    private func closeIfDeletedHere(_ writingID: String) {
        let mine = hasLoaded ? identifier : claimedWritingID
        guard !mine.isEmpty, LampExactID(writingID) == LampExactID(mine) else { return }
        if !hasLoaded { isTurnedAway = true }
        done?.gone?()
    }

    /// Whether a listed writing is this editor's: one of the writer's own,
    /// by its exact id. An installed writing can share the id, and two of
    /// the writer's can differ only in their Unicode spelling, which Swift's
    /// compare takes for the same. Found by a Codex review.
    private func isThisWriting(_ listed: LampDevotional) -> Bool {
        listed.isEditable && LampExactID.same(listed.moduleID, moduleID) && LampExactID.same(listed.id, identifier)
    }

    private func lookForNewerCopy(in devotionals: [LampDevotional]) {
        guard hasLoaded, !writes.storing, status.saveState != .saving, newerCopy == nil, !isWeighingNewerCopy,
              newerStoredCopy(in: devotionals) != nil
        else { return }
        isWeighingNewerCopy = true
        Task {
            defer { isWeighingNewerCopy = false }
            // Again where the page would not take it: typed in since it was
            // read, that typing is the writer's to keep.
            while newerStoredCopy(in: model.devotionals) != nil {
                // What the visual page holds now: it reports typing only after
                // a pause, and an editor that looks clean may not be.
                await readPage()
                guard !writes.storing, status.saveState != .saving, newerCopy == nil,
                      let stored = newerStoredCopy(in: model.devotionals)
                else { return }
                let held = editedFields
                guard held == status.savedFields || held == fields(of: stored) else { return keepEdits(over: stored) }
                // Nothing typed, or typed exactly what arrived.
                let answer = await takeIn(stored) {
                    !writes.storing && status.saveState != .saving && newerCopy == nil && editedFields == held
                }
                // Asked again once it answers, or at the next look.
                guard answer != .unanswered else { return }
            }
        }
    }

    /// Takes the visual page's text into its document now, rather than after
    /// the page's own pause: the writing's, or the companion file in front,
    /// whichever the page shows. Only what was typed: a page that only spelled
    /// the Markdown its own way (`*` lists as `-`) delivers nothing, so an
    /// untouched writing is not made to look edited.
    private func readPage() async {
        await withCheckedContinuation { continuation in
            afterPageText { continuation.resume() }
        }
    }

    /// A stored copy's fields as `editedFields` would hold them once shown.
    private func fields(of devotional: LampDevotional) -> [String] {
        [
            devotional.title, devotional.subtitle ?? "", devotional.author ?? "",
            devotional.date ?? Self.today, devotional.tags.joined(separator: ", "),
            LampWritingCategory.displayName(devotional.category) ?? "",
            devotional.seriesName ?? "", String(devotional.seriesOrder ?? 0), devotional.summary ?? "",
            devotional.displayMarkdown, devotional.footnotes ?? "",
            devotional.keyScriptures.map(\.id).joined(separator: "|"), devotional.mediaJSON ?? "",
        ]
    }

    private func newerStoredCopy(in devotionals: [LampDevotional]) -> LampDevotional? {
        guard let heldRevision,
              let stored = devotionals.first(where: { isThisWriting($0) }),
              let storedRevision = stored.lastModified,
              LampAgentRemoteWritingRevision.of(lastModified: storedRevision)
                > LampAgentRemoteWritingRevision.of(lastModified: heldRevision)
        else { return nil }
        return stored
    }

    /// Shows a newer stored copy, once the page has taken it. Until then the
    /// editor holds its own text and fields, so typing the page had not
    /// reported joins the text it was typed in, and is kept with that text's
    /// title, footnotes and pictures.
    ///
    /// Refused, with nothing shown, if the page held such typing, which is in
    /// `content` now, or if `isSettled`, asked in the turn it is shown, says
    /// the editor has moved on. `settle` runs just before it is shown.
    ///
    /// Unanswered, with nothing shown, by a page that has not answered in
    /// time: it may hold typing, so its text stays. The caller stops there,
    /// and a late answer is acted on as it comes. Behind the Markdown view the
    /// page is not the one typed in, and is not waited for further.
    ///
    /// On the way out the page's text has been taken already, and a stalled
    /// page is not waited for: an ask under way is given up on, as refused.
    private func takeIn(
        _ stored: LampDevotional, if isSettled: @escaping () -> Bool, settle: @escaping () -> Void = {}
    ) async -> WritingPageAnswers.Answer {
        #if DEBUG
        await model.writings.summaries.testRecording?.newerCopyGoesIn?()
        #endif
        if !isLeaving, holdsPage(for: nil), let coordinator = tipTapCoordinator {
            let answer = await pageAnswers.wait { isWanted, answered in
                coordinator.takeNewerCopy(stored.displayMarkdown, if: isWanted) { taken in
                    // Let go of since, it says nothing of the page now shown.
                    let isCurrent = tipTapCoordinator === coordinator
                    // Answered late, the editor may hold a recovered copy now,
                    // which is another writing.
                    let isShown = taken && isCurrent && isWanted() && isThisWriting(stored) && isSettled()
                    if isShown {
                        settle()
                        takeIn(stored)
                    } else if taken, isCurrent {
                        // The page has it and the editor does not: back to
                        // the text the editor holds, with the copy not one
                        // Undo away.
                        coordinator.setContent(content, asNewDocument: true)
                    }
                    let isLate = !answered(isShown ? .shown : .refused)
                    if isLate { lookAgainAfterLateAnswer() }
                }
            }
            guard answer == .unanswered, editorMode == .markdown else { return answer }
            pageAnswers.giveUp()
        }
        guard isSettled() else { return .refused }
        settle()
        takeIn(stored)
        // Asked before the way out began, a page may answer yet: that answer
        // is about the text before this.
        if holdsPage(for: nil), let coordinator = tipTapCoordinator, coordinator.awaitingReadBack {
            coordinator.setContent(stored.displayMarkdown, asNewDocument: true)
        }
        return .shown
    }

    /// A page that was given up on answers again: a keep it held up is tried
    /// again, or the writing looked at, since the copy it was asked to take is
    /// not shown, or may no longer be the newest.
    private func lookAgainAfterLateAnswer() {
        guard !isLeaving, !editorIsGone else { return }
        if let newer = newerCopy {
            if keepingFailed != nil { keepEdits(over: newer) }
        } else {
            lookForNewerCopy(in: model.devotionals)
        }
    }

    private func takeIn(_ stored: LampDevotional) {
        // Held before the text changes, as a draft taken in is: the marks a
        // turn on the other device made are anchored in this text, and this
        // window's clears and carries take marks only from texts it held.
        let markdown = stored.displayMarkdown
        reviewSession.holds(markdown)
        visualPage.opening = nil
        show(stored, markdown: markdown)
        writingHold?.update(
            revision: stored.lastModified ?? .distantPast,
            digest: LampAgentRemoteWritingRevision.digest(of: stored)
        )
    }

    /// Keeps the writer's edits as a writing of their own, then shows the
    /// newer version that came in over them: as the phone does. Nothing is
    /// saved over the newer version, and nothing typed is lost, the title,
    /// details and pictures included. Quitting waits for it.
    private func keepEdits(over stored: LampDevotional) {
        // An answer still to come to a keep that failed is not this one's, and
        // could come before this one has begun.
        pageAnswers.giveUp()
        newerCopy = stored
        keepingFailed = nil
        wordsInFlight.begin()
        Task {
            defer { wordsInFlight.end() }
            await keepEditsNow()
        }
    }

    /// Whether the restores owed now differ from those a pass was given:
    /// one more, one fewer, or one cleared (some passages, or all), or partly
    /// written down, since.
    private static func owedChanged(
        from taken: [WritingReviewSession.OwedRestore], to now: [WritingReviewSession.OwedRestore]
    ) -> Bool {
        func state(_ list: [WritingReviewSession.OwedRestore]) -> [UUID: String] {
            Dictionary(list.map { owed in
                (owed.id, "\(owed.cleared) \(owed.clearedAll == true) \(owed.remarksRead?.count ?? 0) \(owed.remarkClearances?.count ?? 0) \(owed.pendingMarks.map(\.uuidString).sorted())")
            }, uniquingKeysWith: { first, _ in first })
        }
        return state(taken) != state(now)
    }

    /// The prose restores this editor made that are not yet written down.
    private var proseRestoresOwedHere: [WritingReviewSession.OwedRestore] {
        model.reviewObligations.owing(for: WritingReviewKey(writingID: identifier))
            .filter { restoresMadeHere.contains($0.id) }
    }

    /// The same, from inside a task that already counts as a pending write.
    ///
    /// The restores the writer made in these edits go with them into the
    /// copy, written into the copy's marks by the same write that files its
    /// marks (`carryReviewMarks`), and nothing is filed under the copy until
    /// the passes are over. The copy's marks have one writer, so a pass that
    /// files them afresh cannot lose a restore an earlier pass recorded: it
    /// records it again, from the same obligation, against its own text.
    /// A keep that fails leaves every obligation where it was, under this
    /// writing, which still holds the edits; Try Again works it all out
    /// again.
    private func keepEditsNow() async {
        // Counted on every way in: from a newer copy coming in, and from a
        // save that met one.
        keepsBegun += 1
        // A record the writing's last save is still writing goes down first:
        // the passes then read a record nothing else writes while they run,
        // since the writing is not saved while a newer version waits, nor
        // its restores retried (`retryOwedRecords`).
        await settling?.value
        do {
            // Saved again, under the same id, while typing goes on during the
            // save, so the copy holds everything the writer typed before the
            // newer version is shown. Each pass saves one snapshot taken
            // before it waits, and the editor is compared with that snapshot.
            var snapshot = editsSnapshot()
            var kept: LampDevotional?
            // The restores the last pass's carry was given, and of those the
            // passages its text could not answer for.
            var taken: [WritingReviewSession.OwedRestore] = []
            var waiting: [WritingReviewSession.OwedRestore] = []
            // The clears made by the time the last pass was given its
            // restores (`WritingReviewObligations.clearing`).
            var clears = 0
            while true {
                // Nothing newer waits any more, so the edits are not over
                // anything. The copy made of them is done with.
                guard newerCopy != nil else {
                    keptCopyID = nil
                    keptCopyText = nil
                    keptCopyRevision = nil
                    break
                }
                // A clear still being made goes first: its write to the
                // writing's record, which the pass reads, and what it read of
                // the owed restores' own marks.
                await model.reviewObligations.clearsMade(for: identifier)
                // On the way out the page's text has been taken already, and a
                // stalled page would spend quitting's five seconds being asked
                // again.
                if !isLeaving { await readPage() }
                snapshot = editsSnapshot()
                // At the same moment as the snapshot, so each restore given
                // to the carry is one the snapshot's text could hold.
                taken = proseRestoresOwedHere
                clears = model.reviewObligations.clears(for: identifier).made
                // The copy's id is chosen before it is written, so a retry
                // after any failure writes to the same copy.
                let id = keptCopyID ?? UUID().uuidString
                keptCopyID = id
                switch try await saveEditsAsCopy(snapshot, as: id, over: keptCopyRevision) {
                case .written(let written):
                    kept = written
                    // Recorded before the marks are written, so a failure
                    // there leaves a retry writing to this copy.
                    keptCopyRevision = written.lastModified
                    // What the writer holds now the save is done, which a
                    // save of the writing also asks about.
                    let current = editsSnapshot().markdown
                    waiting = try await carryReviewMarks(
                        of: snapshot, current: current, to: id, restores: taken
                    )
                    // Typed while this pass was saving: another pass.
                    await readPage()
                case .editedElsewhere:
                    // The copy was edited somewhere else since this editor
                    // wrote it: those edits stay, and a new copy is made.
                    kept = nil
                    keptCopyID = nil
                    keptCopyText = nil
                    keptCopyRevision = nil
                }
                func isKept() -> Bool {
                    kept != nil && editedFields == snapshot.fields
                        // A restore filed since the last pass's snapshot,
                        // whose words may already be in the page, or one the
                        // last pass was given that has changed since (cleared,
                        // or some of it written down): no pass has answered
                        // for it as it now stands.
                        && !Self.owedChanged(from: taken, to: proseRestoresOwedHere)
                        // A clear asked for that no pass has been given: its
                        // write to the writing's record, or what it read of
                        // the restores' own marks. With no restore owed, a
                        // clear landing after the last pass read the writing's
                        // record would otherwise never reach the copy.
                        && model.reviewObligations.clears(for: identifier).asked == clears
                }
                guard isKept() else { continue }
                // The newest stored copy now, which may be later than the one
                // that set this off.
                func newest() -> LampDevotional? { model.devotionals.first(where: { isThisWriting($0) }) ?? newerCopy }
                guard let latest = newest() else { break }
                // Asked again as the page answers. From then to the newer
                // version being shown there is no suspension, so nothing is
                // filed in between: what the last pass was given leaves this
                // writing now, and what its text could not answer for is owed
                // to the copy. Refused, the page held typing: another pass.
                // Answered late, the copy may have been deleted since the keep
                // failed, and the edits are then only here: another keep. A
                // save lists its copy before it returns.
                let answer = await takeIn(latest, if: {
                    isKept() && newerCopy != nil && newest()?.lastModified == latest.lastModified
                        && (keepingFailed == nil || model.devotionals.contains {
                            $0.isEditable && LampExactID.same($0.id, kept?.id ?? "")
                        })
                }, settle: {
                    if let kept {
                        model.reviewObligations.keptAsCopy(
                            Set(taken.map(\.id)), of: identifier, as: kept.id, waiting: waiting
                        )
                    }
                    // None of them was made in the text about to be shown.
                    restoresMadeHere = []
                    keptEdits = kept
                    keptCopyID = nil
                    keptCopyText = nil
                    keptCopyRevision = nil
                    newerCopy = nil
                })
                if answer == .shown { break }
                // What the page may hold is not kept, so this is a keep that
                // failed: tried again when the page answers, by Try Again, or
                // on the way out, and into the same copy.
                if answer == .unanswered {
                    keepingFailed = "The editor isn’t responding."
                    break
                }
            }
        } catch LampLibraryError.moduleNotFound(let id) where id != LampPersonalModule.writing.id
            && LampExactID.same(id, moduleID) {
            // The module went while keeping edits over a newer copy. Recover
            // the writing itself through the same save as a normal edit.
            newerCopy = nil
            keptCopyID = nil
            keptCopyText = nil
            keptCopyRevision = nil
            status.saveState = .idle
            _ = await saveAndWait(keepingEdits: false)
        } catch {
            keepingFailed = error.localizedDescription
        }
    }

    /// The writing's marks, carried into the text kept and filed under the
    /// copy, so its unread passages are still marked there. Whether or not
    /// marks are shown now: turned on again, the copy has them as the
    /// writing does.
    ///
    /// With them, `restores` that the copy's text proves: each written into
    /// the writing's record first, where its marks still stand and the plan
    /// was made, as a save of the writing would have settled it, and the
    /// whole then carried. One write of the copy's record per pass, which adds
    /// to what earlier passes filed, as successive saves of the writing add
    /// to its record: nothing one pass filed is dropped or contradicted by a
    /// later one. Returns the passages the
    /// copy's text could not answer for, which wait for a save of the copy.
    /// Those it shows undone are let go before anything is written
    /// (`letGo`).
    private func carryReviewMarks(
        of snapshot: EditsSnapshot, current: String, to copyID: String,
        restores: [WritingReviewSession.OwedRestore]
    ) async throws -> [WritingReviewSession.OwedRestore] {
        let originalID = identifier
        let store = LampWritingReviewStore(rootURL: model.library.rootURL)
        // Relinked alike in the texts the marks are carried from and the one
        // they are carried to, or every picture's link reads as a change and
        // a mark over a picture is lost.
        func relinked(_ text: String) -> String {
            text.replacingOccurrences(of: "lamp-media://\(originalID)/", with: "lamp-media://\(copyID)/")
        }
        // The writing's own texts, where a restore's plan was made.
        let saved = snapshot.markdown
        let proseTexts = snapshot.reviewTexts
        let known = proseTexts.map(relinked) + (keptCopyText.map { [$0] } ?? [])
        let text = relinked(saved)
        let (filed, worked) = try await Task.detached(priority: .userInitiated) {
            // What an earlier pass of this keep filed, which this one adds to.
            let filed = try? store.review(writingID: copyID)
            return (filed, WritingReviewSession.keptCopyRecord(
                of: try store.review(writingID: originalID), filed: filed, as: copyID,
                saved: saved, current: current, text: text, proseTexts: proseTexts, known: known,
                relinked: relinked, restores: restores
            ))
        }.value
        // Before the record is written, as a save of the writing lets them go
        // whether or not its marks go down: a write that fails leaves the
        // decision made, and a Try Again does not take words pasted back
        // since for a redo.
        letGo(worked.dormant)
        let carried = worked.record
        try await Task.detached(priority: .userInitiated) {
            // Nothing a pass filed is ever taken back: an earlier pass's record
            // may have synced out already, and a sync would only bring back
            // what a later one dropped.
            guard let carried else { return }
            try store.update(writingID: copyID) { now in
                // A sync that landed since the pass read the record is joined
                // in, not written over.
                now == filed ? carried : carried.merged(with: now)
            }
        }.value
        keptCopyText = text
        return worked.waiting
    }

    /// The passages a pass of the keep found undone, taken out of their
    /// obligations at once, as a save of the writing takes them out: so
    /// neither a later pass nor a Try Again takes words pasted back for a
    /// redo. The change makes one more pass, which asks only about the rest.
    ///
    /// The obligation stays, though nothing of it may be left, until the
    /// keep is done (`keptAsCopy`): a cleared one goes on retiring the marks
    /// it would have made in every pass, so a later pass's record, filed
    /// afresh from the writing's, does not drop the retirement an earlier
    /// one filed. And one a save of the writing itself committed is left
    /// alone: the writing's body holds it still, and its record is owed
    /// there.
    private func letGo(_ dormant: [UUID: Set<UUID>]) {
        for (obligation, gone) in dormant {
            guard let owed = proseRestoresOwedHere.first(where: { $0.id == obligation }), !owed.bodyCommitted
            else { continue }
            var next = owed.pending(owed.pendingMarks.subtracting(gone))
            // Remembered, with the obligation, for a cleared restore to go on
            // retiring the marks an earlier pass may have filed for them.
            next.keptLetGo = (owed.keptLetGo ?? []).union(gone)
            model.reviewObligations.stillOwed(next, for: identifier)
        }
    }

    /// Everything a copy of the edits is made from, taken at once.
    private struct EditsSnapshot {
        let fields: [String]
        let devotional: LampDevotional
        let markdown: String
        let originalJSON: String?
        let originalPlainContent: String
        let originalProjectedMarkdown: String
        let reviewTexts: [String]
    }

    private func editsSnapshot() -> EditsSnapshot {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return EditsSnapshot(
            fields: editedFields,
            devotional: LampDevotional(
                id: identifier,
                moduleID: moduleID,
                moduleName: moduleName,
                title: "\(name.isEmpty ? "Untitled" : name) (your edits)",
                subtitle: subtitle,
                author: author,
                date: date,
                tags: tags.split(separator: ",").map {
                    String($0).trimmingCharacters(in: .whitespacesAndNewlines)
                }.filter { !$0.isEmpty },
                category: categoryToSave,
                seriesName: seriesName,
                seriesOrder: seriesName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil : seriesOrder,
                keyScriptures: keyScriptures,
                summary: summary,
                content: "",
                footnotes: footnotes,
                mediaJSON: mediaJSON,
                created: Date(),
                lastModified: Date(),
                isEditable: true
            ),
            markdown: content,
            originalJSON: originalContentJSON,
            originalPlainContent: originalPlainContent,
            originalProjectedMarkdown: originalProjectedMarkdown,
            reviewTexts: knownProseTexts
        )
    }

    /// The snapshot saved under `copyID`, with the pictures and recordings
    /// it uses copied for it, links that name this writing pointed at the
    /// copy, and the passages still marked for review marked there too.
    /// What one pass's write of the copy came to.
    private enum CopyWrite {
        case written(LampDevotional)
        /// Edited elsewhere, or deleted, since this editor wrote it.
        case editedElsewhere
    }

    private func saveEditsAsCopy(
        _ snapshot: EditsSnapshot, as copyID: String, over revision: Date?
    ) async throws -> CopyWrite {
        let originalID = identifier
        let copying = WritingActivity([originalID, copyID])
        defer { withExtendedLifetime(copying) {} }
        let root = model.library.rootURL
        // Every pass, so a picture added while the copy was being saved is
        // in its folder too. Files already there are left as they are.
        if let from = LampPortableDevotionalMedia.folderURL(rootURL: root, scope: .devotional, ownerID: originalID),
           let to = LampPortableDevotionalMedia.folderURL(rootURL: root, scope: .devotional, ownerID: copyID) {
            try await Task.detached(priority: .userInitiated) {
                let files = FileManager.default
                guard files.fileExists(atPath: from.path) else { return }
                try files.createDirectory(at: to, withIntermediateDirectories: true)
                for name in try files.contentsOfDirectory(atPath: from.path)
                where !files.fileExists(atPath: to.appendingPathComponent(name).path) {
                    try files.copyItem(at: from.appendingPathComponent(name), to: to.appendingPathComponent(name))
                }
            }.value
        }
        // A link that names its writing (`lamp-media://<id>/…`) names the copy.
        // In the rich body's JSON its slashes may be escaped.
        func relinked(_ text: String) -> String {
            text.replacingOccurrences(of: "lamp-media://\(originalID)/", with: "lamp-media://\(copyID)/")
                .replacingOccurrences(of: #"lamp-media:\/\/\#(originalID)\/"#, with: #"lamp-media:\/\/\#(copyID)\/"#)
        }
        let markdown = relinked(snapshot.markdown)
        let body = try await WritingChatTurns.storedBody(
            markdown: markdown,
            footnotes: snapshot.devotional.footnotes ?? "",
            originalJSON: snapshot.originalJSON.map(relinked),
            originalPlainContent: relinked(snapshot.originalPlainContent),
            bodyChanged: snapshot.markdown != snapshot.originalProjectedMarkdown
        )
        let d = snapshot.devotional
        let copy = LampDevotional(
            id: copyID, moduleID: d.moduleID, moduleName: d.moduleName, title: d.title,
            subtitle: d.subtitle, author: d.author, date: d.date, tags: d.tags, category: d.category,
            seriesName: d.seriesName, seriesOrder: d.seriesOrder, keyScriptures: d.keyScriptures,
            summary: d.summary, content: body.plainContent, contentJSON: body.contentJSON,
            footnotes: body.footnotes, mediaJSON: d.mediaJSON, created: d.created,
            lastModified: d.lastModified, isEditable: true
        )
        // The first pass makes the copy. Later ones write over it only while
        // it is the copy this editor wrote: edited elsewhere since, or
        // deleted, it is left, and a new copy is made.
        guard let revision else { return .written(try await model.savePersonalDevotional(copy)) }
        guard case .saved(let saved) = try await model.savePersonalDevotional(copy, overCopySavedAt: revision)
        else { return .editedElsewhere }
        return .written(saved)
    }

    private var recoverySource: WorkspaceRecoverySheet.Source {
        .writing(recoveryFiles, workspace, documentSaver,
                 refusal: { isDeletedHere ? Self.deletedHere : nil }, open: openCreatedDocument)
    }

    private var recoveryFiles: WorkspaceRecoveryFiles {
        WorkspaceRecoveryFiles(
            workspace: workspaceURL, writingID: identifier, localRoot: model.writingRecoveryRoot,
            writingExists: { [weak model] id in
                model?.devotionals.contains { $0.isEditable && LampExactID.same($0.id, id) } == true
            }
        )
    }

    private func leaveEditor(finished: @escaping () async -> Void = {}) {
        isLeaving = true
        pageAnswers.giveUp()
        workspace.exit.leave(
            queue: model.writingRecoveries, documents: workspace, files: recoveryFiles,
            turn: agentChatTurn, keepsOnlyLocally: { isDeletedHere }, save: { saveWorkspaceDocument($0) },
            saveReported: flushPendingSaves,
            whenPageTextIsIn: { afterPageText($0) },
            saveProse: saveArrivedProse,
            finished: {
                retryOwedRecords()
                await finished()
            }
        )
    }

    /// Start the writing's own save immediately. A save overtaken by typing
    /// needs a counted follow-up because no autosave follows the editor out.
    private func flushPendingSaves() {
        if let newer = newerCopy {
            // Their edits are being kept, or could not be: try once more on
            // the way out, rather than leave them only in this window.
            if keepingFailed != nil { keepEdits(over: newer) }
        } else if isDirty, hasSavableContent {
            if status.saveState == .saving {
                // A save already has its copy of the writing, taken before
                // the last sentence was typed; `save()` would do nothing
                // and the window is going. Queued behind it, and counted,
                // so quitting waits for this too.
                wordsInFlight.begin()
                Task {
                    defer { wordsInFlight.end() }
                    // Until it is done, not for a fixed while: giving up
                    // early left the last sentence in no file at all, and
                    // the view is going, so nothing else will write it.
                    // Quitting has its own deadline over this.
                    for _ in 0..<1_200 where status.saveState == .saving {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    if isDirty, hasSavableContent, newerCopy == nil, status.saveState != .saving { save() }
                }
            } else {
                save()
            }
        }
        // A restore whose writing is saved and whose record would not go
        // down needs no save of its own, so this is the last chance here
        // to write it — and what is still owed after that is left where
        // the next editor of this writing will find it, rather than going
        // with the window.
        retryOwedRecords()
    }

    /// Wait for Main Prose only after the page's companion edits have been
    /// saved or reserved for recovery. A keep may itself bring more text.
    private func saveArrivedProse() async {
        // One that never ends leaves no turn to save in, only the copy.
        guard await wordsInFlight.settled(within: .seconds(120)) else { return keepUnsavedProse() }
        if let newer = newerCopy {
            if keepingFailed != nil { keepEdits(over: newer) }
        } else {
            // Again while the writing is still dirty after a save that landed:
            // a report can come in while the save is writing, and no autosave
            // follows on the way out to take it.
            for _ in 0..<3 {
                guard isDirty, hasSavableContent, newerCopy == nil, await saveAndWait() else { break }
            }
            // A save that found a newer stored copy as it landed tries to keep
            // the edits as a copy; one that failed is tried once more.
            if let newer = newerCopy, keepingFailed != nil { keepEdits(over: newer) }
        }
        // A keep retried in either branch is waited for, since keeping reads
        // the page and may bring text.
        await wordsInFlight.settled(within: .seconds(120))
        keepUnsavedProse()
    }

    /// Typing still unsaved with the editor going, whatever the reason: it
    /// goes with the documents' own unsaved words, out of the library and of
    /// sync. A save that lands after all leaves a copy nobody needed, which
    /// is better than the words lost.
    ///
    /// Stored prose is kept too, where a document's save is still to be
    /// recorded as the editor is `finishing`: that can find the writing gone
    /// once no editor is left to put it back.
    private func keepUnsavedProse(finishing: Bool = false) {
        // As Lamp quits the editor is still here, and nothing comes after this.
        let isLast = finishing || !editorIsGone
        guard isDirty || isLast && UnrecordedDocumentSaves.shared.writingIDs.contains(identifier),
              hasSavableContent else { return }
        let saved = status.savedFields, index = WritingFieldsBesideText.textIndex
        // All of it, changed or not: the writing may have gone, and a note
        // typed on the page can be stored in the Footnotes field.
        let words = [title, subtitle, summary, content, footnotes].filter { !$0.isEmpty }
        workspace.exit.capture(
            [], before: [],
            prose: (saved.indices.contains(index) ? saved[index] : "", words.joined(separator: "\n\n")),
            inHistory: false, files: recoveryFiles, queue: model.writingRecoveries)
    }

    /// Writes the writing now, and says whether that write landed in
    /// **this** writing.
    ///
    /// The autosave starts it and lets it run. A restore awaits it,
    /// because it has to know: the marks live in another file, and
    /// recording a restore the writing never took leaves the two
    /// disagreeing for good. Inferring the answer from what other saves
    /// did — a count, a high-water mark, a floor — took five rounds of
    /// review and was wrong every time.
    @discardableResult
    private func saveNow(_ submittedText: String, keepingEdits: Bool = true) async -> Bool {
        let saving = WritingActivity([identifier], editor: editorClaim.token)
        defer { withExtendedLifetime(saving) {} }
        var ownsSave = true
        defer {
            if ownsSave, writes.finish() { saveWhatIsLeft() }
            wordsInFlight.end()
        }
        var committed = false
            // One asked for from here on is met by a later save.
            let putBackOwed = status.putBackOwed
            let markdown = submittedText
            // Taken with the text: the field stored is made from this one, so
            // this is the one recorded as saved, whatever is typed in it
            // while the body is worked out.
            let submittedFootnotes = footnotes
            let body: StoredWritingBody
            do {
                body = try await WritingChatTurns.storedBody(
                    markdown: markdown,
                    footnotes: submittedFootnotes,
                    originalJSON: originalContentJSON,
                    originalPlainContent: originalPlainContent,
                    bodyChanged: markdown != originalProjectedMarkdown
                )
            } catch {
                status.saveState = .failed(error.localizedDescription)
            return false
            }
            // The writing moved on while the body was being worked out, so this
            // save would write one document and record another as saved. The
            // edit that overtook it has already started the next autosave.
            guard content == markdown else {
                status.saveState = .idle
            return false
            }

            var submitted = editedFields
            let textIndex = WritingFieldsBesideText.textIndex
            submitted[textIndex + 1] = submittedFootnotes
            let previouslySavedContent = status.savedFields.indices.contains(textIndex)
                ? status.savedFields[textIndex] : ""
            let devotional = LampDevotional(
                id: identifier,
                moduleID: moduleID,
                moduleName: moduleName,
                title: title,
                subtitle: subtitle,
                author: author,
                date: date,
                tags: tags.split(separator: ",").map {
                    String($0).trimmingCharacters(in: .whitespacesAndNewlines)
                }.filter { !$0.isEmpty },
                category: categoryToSave,
                seriesName: seriesName,
                seriesOrder: seriesName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil : seriesOrder,
                keyScriptures: keyScriptures,
                summary: summary,
                content: body.plainContent,
                contentJSON: body.contentJSON,
                footnotes: body.footnotes,
                mediaJSON: mediaJSON,
                created: createdDate ?? Date(),
                lastModified: Date(),
                isEditable: true
            )
            // A draft's first save: its hold is taken before the row is
            // written, so a Delete here made while the save finishes marks
            // it. Found by a Codex review.
            // Closing too: a first save the way out makes is a row a Delete
            // from another window can take before the way out's last save.
            if heldRevision == nil, writingHold == nil {
                writingHold = takeHold(identifier, revision: .distantPast, digest: nil)
            }
            do {
                #if DEBUG
                if heldRevision == nil { try await model.writings.summaries.testRecording?.beforeFirstSave?() }
                #endif
                var recovery: LampWritingRecovery?
                let outcome = try await model.saveHeldWriting(
                    devotional, reviewTexts: knownProseTexts, heldAt: heldRevision, draftEditors: draftEditors,
                    editor: editorClaim, onRecovery: { recovery = $0 }, mayPutBack: { [writingHold] in writingHold?.isReleased == false }
                )
                if outcome == .discarded {
                    if draftEditors?.closedHere != true {
                        moduleID = LampPersonalModule.writing.id
                        moduleName = LampPersonalModule.writing.name
                    }
                    status.savedFields = submitted
                    status.saveState = .idle
                    return false
                }
                if outcome == .deletedHere {
                    showDeletedHere()
                    return false
                }
                guard case .saved(let saved, _) = outcome else {
                    // A newer copy is stored; nothing was written over it.
                    // The edits are kept inside this task, which quitting and
                    // closing already wait for. Still saving until it has
                    // chosen, so the check made as the writings change stands
                    // back rather than start a second copy of the same edits.
                    if let stored = model.devotionals.first(where: { isThisWriting($0) }) {
                        // Not on the way out, whose page text is taken already
                        // (`isLeaving`): a stalled page would hold the copy
                        // past quitting's five seconds.
                        var answer = WritingPageAnswers.Answer.refused
                        repeat {
                            if !isLeaving { await readPage() }
                            let held = editedFields
                            guard held == status.savedFields || held == fields(of: stored) else { break }
                            // Nothing typed since, or typed what arrived.
                            answer = await takeIn(stored) { newerCopy == nil && editedFields == held }
                        } while answer == .refused
                        // A title or a note typed during the wait has had its
                        // autosave turned away by this save.
                        if answer == .unanswered, editedFields != status.savedFields,
                           editedFields != fields(of: stored) { answer = .refused }
                        if answer == .refused {
                            newerCopy = stored
                            // The save of a keep that lost its module starts no
                            // other keep, which would lose it again. Try Again does.
                            keepingFailed = keepingEdits ? nil : "The writing’s module was not found."
                            status.saveState = .idle
                            guard keepingEdits else { return false }
                            // A keep that loses its module starts a new save.
                            _ = writes.finish()
                            ownsSave = false
                            await keepEditsNow()
                            return false
                        }
                        // Not asked again at once: the page has stopped.
                        if answer == .unanswered {
                            status.saveState = .idle
                            return false
                        }
                    }
                    status.saveState = .idle
                    // One later still may have landed while that one went in.
                    lookForNewerCopy(in: model.devotionals)
                    return false
                }
                draftEditors?.drafts.remove(LampExactID(identifier))
                draftEditors = nil
                if let recovery {
                    if !isLeaving { await readPage() }
                    moduleID = saved.moduleID
                    isGoneElsewhere = false
                    // Kept under the old ID until the library answers for it.
                    UnrecordedDocumentSaves.shared.retrySoon(devotional.id)
                    writingHold?.leave()
                    writingHold?.release(leaving: .newerCopy)
                    writingHold = nil
                    identifier = saved.id
                    if editorIsGone { editorClaim.cancelReservation() }
                    if !isLeaving { done?.recovered?(saved.id) }
                    workspace = workspace.forRecoveredCopy(
                        from: devotional.id, files: recoveryFiles, queue: model.writingRecoveries,
                        obligations: model.reviewObligations, restores: restoresMadeHere)
                    resetWorkspace()
                    // An outstanding chat callback holds the old prose. So do
                    // the page and the Markdown view until they are next
                    // drawn, and a key typed before then goes to the copy.
                    prose = prose.forRecoveredCopy(updatingLinks: recovery.updatingLinks)
                    agentChatTurn = nil
                    reportedChatTurn = nil
                    showingAgentWorkspace = false
                    // Keep the text and the field on screen, with the same links
                    // as the copy we just switched to. The copy's own can hold a
                    // note in the field that is on the page here, and one taken
                    // without the other would lose it. Never reopen the old folder.
                    content = recovery.updatingLinks(in: content)
                    footnotes = recovery.updatingLinks(in: footnotes)
                    subtitle = recovery.updatingLinks(in: subtitle)
                    summary = recovery.updatingLinks(in: summary)
                    if title != submitted[0] { title = recovery.updatingLinks(in: title) }
                    mediaJSON = saved.mediaJSON
                    submitted[1] = saved.subtitle ?? ""
                    submitted[textIndex - 1] = saved.summary ?? ""
                    submitted[textIndex] = recovery.updatingLinks(in: submitted[textIndex])
                    submitted[textIndex + 1] = recovery.updatingLinks(in: submitted[textIndex + 1])
                    submitted[submitted.count - 1] = saved.mediaJSON ?? ""
                }
                if moduleName != saved.moduleName { moduleName = saved.moduleName }
                #if DEBUG
                let isFirst = heldRevision == nil
                #endif
                heldRevision = saved.lastModified
                #if DEBUG
                // At once, before anything is drawn of it.
                if isFirst { model.writings.summaries.testRecording?.firstSaved?() }
                #endif
                // What this save's own copy of the writing is proof of.
                settleOwedRestores(in: submittedText)
                if writingHold == nil, !editorIsGone {
                    writingHold = takeHold(
                        saved.id, revision: saved.lastModified ?? Date(),
                        digest: LampAgentRemoteWritingRevision.digest(of: saved)
                    )
                } else {
                    writingHold?.update(
                        revision: saved.lastModified ?? Date(),
                        digest: LampAgentRemoteWritingRevision.digest(of: saved)
                    )
                }
                createdDate = saved.created
                originalContentJSON = saved.contentJSON
                originalPlainContent = saved.content
                originalProjectedMarkdown = submitted[WritingFieldsBesideText.textIndex]
                // The library supplies a useful display title for body-only
                // drafts. Adopt it only if the user did not type a title while
                // this save was in flight.
                if title == submitted[0] {
                    title = saved.title
                }
                // Compare against what was actually written, so edits made while the
                // save was in flight stay marked dirty.
                var persistedFields = submitted
                persistedFields[0] = saved.title
                status.savedFields = persistedFields
                if status.putBackOwed == putBackOwed { status.putBackOwed = nil }
                status.saveState = .saved
                committed = true
                lookForNewerCopy(in: model.devotionals)
                #if DEBUG
                // At once, before anything is drawn of it.
                if recovery != nil { model.writings.summaries.testRecording?.recovered?() }
                #endif
                await recordPrimaryUserRevision(
                    before: previouslySavedContent,
                    after: submitted[WritingFieldsBesideText.textIndex]
                )
            } catch {
                status.saveState = .failed(error.localizedDescription)
            }
        return committed
    }

    /// Starts a save and does not wait: the autosave's way in. A writing
    /// deleted here can't be saved, so nothing is tried. Its words stay on
    /// screen, and `keepUnsavedProse` keeps them on the way out.
    private func save() {
        guard hasSavableContent, status.saveState != .saving, newerCopy == nil, !isDeletedHere,
              writes.beginSave() else { return }
        let submitted = content
        status.saveState = .saving
        // Counted before the task, so a save started on the way out is
        // already something for quitting to wait on.
        wordsInFlight.begin()
        Task { await saveNow(submitted) }
    }

    /// Starts a save that must not be taken for one already running, which
    /// can have finished with the library before this was asked for.
    private func saveAgain() {
        if !writes.saveAfterThis() { save() }
    }

    /// The save asked for during the one that has just ended, of the writing
    /// as it is by now. That one can have held it all: the same words again
    /// would only give the writing a later time.
    private func saveWhatIsLeft() {
        if isDirty { save() }
    }

    /// Saves what the editor holds now and waits for the answer, after
    /// any save already running has finished. `keepingEdits` is whether a
    /// newer copy met on the way may have the edits kept beside it.
    private func saveAndWait(keepingEdits: Bool = true) async -> Bool {
        // A save gives up where the writing moved on while its body was
        // being worked out — the edit that overtook it starts the next
        // autosave, which is right for an autosave and not for a caller
        // that has to know. Tried again while that is what happened.
        await LampPendingWrites.saveUntilLanded(
            tries: 3,
            ready: {
                guard await writes.waitUntilIdle(for: .seconds(60)) else { return false }
                return hasSavableContent && status.saveState != .saving && newerCopy == nil && !isDeletedHere
            },
            held: { content },
            save: { submitted in
                guard writes.beginSave() else { return false }
                status.saveState = .saving
                wordsInFlight.begin()
                return await saveNow(submitted, keepingEdits: keepingEdits)
            }
        )
    }

    /// Adds a footnote where the caret is: its marker in the prose, and an
    /// empty definition with the writing's others beneath it.
    ///
    /// The label is a number nothing else has taken, counted across the prose
    /// and the Footnotes field together — a new note must not collide with one
    /// kept in the field, which the editor cannot see.
    ///
    /// The editor opens the new note's panel itself, empty and focused, so
    /// adding a footnote and writing it are one gesture. Asking for the text
    /// first, as the phone does with a sheet, would be a heavier way in.
    private func insertFootnote() {
        guard let coordinator = tipTapCoordinator else { return }
        coordinator.insertFootnote(
            id: LampFootnoteLabels.next(content: content, field: footnotes)
        )
    }

    /// Takes the writer to the note a marker refers to, when that note is kept
    /// in the Footnotes field rather than written beneath the prose.
    ///
    /// The caret goes to the start of what the note says, not over it: the
    /// phone does the same for a note on the page, and a selected line would
    /// be gone on the first keystroke.
    ///
    /// Nothing happens when the field has no definition for that label. The
    /// marker is then one nothing defines anywhere, and opening the sidebar to
    /// show the writer an absence would be worse than leaving the click alone.
    private func revealFootnote(_ label: String) {
        guard let found = LampFootnoteField.location(of: label, in: footnotes) else { return }
        // The sidebar holds either the details or the agent's workspace, so
        // showing the field means putting the details back. One click returns
        // the workspace, and the writer asked to see this note.
        withAnimation(.lampPaneReveal) {
            showingAgentWorkspace = false
            showsDetails = true
        }
        func focus() {
            footnotesSelection = NSRange(location: found.content.location, length: 0)
            footnotesRevealToken += 1
        }
        if mount.details, foldedOpen["Footnotes"] != false {
            focus()
            return
        }

        // The field needs a window before it can act on the reveal token.
        // Leave the keys alone if the writer moves elsewhere in the meantime.
        let window = tipTapCoordinator?.webView?.window
        let responder = window?.firstResponder
        let writing = identifier
        mount.revealDetails()
        foldedOpen["Footnotes"] = true
        onNextIdle { _ in
            // Let the new text view report its initial selection first.
            Task { @MainActor in
                guard let window, !editorIsGone, !isLeaving, !isTurnedAway,
                      LampExactID.same(identifier, writing),
                      tipTapCoordinator?.webView?.window === window,
                      window.firstResponder === responder,
                      showsDetails, !showingAgentWorkspace, foldedOpen["Footnotes"] == true else { return }
                focus()
            }
        }
    }

    /// Writes the saved body to the workspace's history, after the devotional
    /// itself is durable.
    ///
    /// `continuingLatest`, because `before` is this editor's own last-saved copy:
    /// an agent change may have landed since, and the store then records this
    /// edit as continuing from the agent's result rather than discarding it.
    private func recordPrimaryUserRevision(before: String, after: String) async {
        guard before != after else { return }
        let workspace = workspaceURL
        do {
            try await WorkspaceHistoryWriter.writer(in: workspace).reserve {
                try await DevotionalAgentRevisionHistory.shared.record(
                    kind: .userEdit,
                    documentPath: DevotionalAgentRevisionStore.primaryDocumentPath,
                    before: before,
                    after: after,
                    continuingLatest: true,
                    in: workspace
                )
            }.value
        } catch {
            // The devotional itself is already durable at this point. A later
            // save can resume history without misreporting the successful save.
        }
    }

    private func openPresentationDeck(_ deck: LampPresentationDeck?) {
        if let deck {
            openWindow(
                id: "slide-studio",
                value: SlideStudioRequest(deckID: deck.id)
            )
            return
        }

        if model.devotionals.contains(where: { isThisWriting($0) }) {
            openWindow(
                id: "slide-studio",
                value: SlideStudioRequest(devotionalID: identifier)
            )
            return
        }

        guard hasSavableContent, !isOpeningPresentation else { return }
        isOpeningPresentation = true
        save()
        Task { @MainActor in
            for _ in 0..<50 {
                if model.devotionals.contains(where: { isThisWriting($0) }) {
                    openWindow(
                        id: "slide-studio",
                        value: SlideStudioRequest(devotionalID: identifier)
                    )
                    isOpeningPresentation = false
                    return
                }
                if case .failed = status.saveState {
                    isOpeningPresentation = false
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else {
                    isOpeningPresentation = false
                    return
                }
            }
            status.saveState = .failed("Save this writing before building its deck.")
            isOpeningPresentation = false
        }
    }

    @MainActor
    private func monitorLinkedPresentationDecks() async {
        let rootURL = model.library.rootURL
        while !Task.isCancelled {
            // Finding this writing's decks means decoding every deck in the
            // library, every two seconds, for a list that only changes when
            // someone builds a deck. Not on the thread taking keystrokes.
            let devotionalID = identifier
            let decks = await Task.detached(priority: .utility) {
                try? LinkedPresentationDeckLookup.decks(
                    rootURL: rootURL,
                    devotionalID: devotionalID
                )
            }.value
            if let decks, decks != decksFound {
                decksFound = decks
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private static var today: String {
        LampCalendarDate.today()
    }

    /// What a new writing starts as. Not a kind named here: the vocabulary is
    /// core's, and a writing of no kind at all is a fair reading of an empty
    /// one, so this cannot be a crash either.
    private static var firstKindOffered: String {
        LampWritingCategory.suggestions.first.flatMap(LampWritingCategory.displayName) ?? ""
    }

    /// The kind to store. The rule is core's, because the phone needs the same
    /// one and neither app can test it from inside a view.
    private var categoryToSave: String? {
        LampWritingCategory.kindToStore(shown: category, held: originalCategory)
    }

}

/// Restarts the autosave countdown whenever the document changes, so the save lands
/// once typing pauses rather than on every keystroke.
private struct AutosaveTrigger: Equatable {
    let fields: [String]
    let canSave: Bool
}

/// The box around an inspector's text area: the system's text ground with a
/// hairline, as a bordered text field is drawn, so it reads as somewhere to
/// type and not as an empty panel.
private struct InspectorTextBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14))
            }
    }
}

/// A field of the writing inspector: the system's text ground and a hairline
/// strong enough to hold its edge on the dark inspector, where the bordered
/// field's own outline all but vanished.
private struct InspectorFieldBox: ViewModifier {
    var trailingInset: CGFloat = 8

    func body(content: Content) -> some View {
        content
            .font(.body)
            .padding(.leading, 8)
            .padding(.trailing, trailingInset)
            .frame(minHeight: 28)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18))
            }
    }
}

/// The writing's date: the day, which opens a calendar when clicked, and one
/// menu for the rest. Three icon buttons beside a field (calendar, today,
/// remove) read as a busy cluster of look-alike glyphs.
private struct WritingDateField: View {
    @Binding var storedValue: String
    @State private var showingCalendar = false

    private var trimmed: String { storedValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsed: Date? { LampCalendarDate.date(from: trimmed) }

    private var selection: Binding<Date> {
        Binding(
            get: { parsed ?? Calendar.current.startOfDay(for: Date()) },
            set: { storedValue = LampCalendarDate.storedString(from: $0) }
        )
    }

    var body: some View {
        HStack(spacing: 4) {
            if parsed != nil {
                DatePicker("Date", selection: selection, displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .labelsHidden()
                Menu {
                    Button("Choose from Calendar…", systemImage: "calendar") {
                        showingCalendar = true
                    }
                    Button("Today", systemImage: "calendar.badge.clock") {
                        storedValue = LampCalendarDate.today()
                    }
                    .disabled(parsed.map(Calendar.current.isDateInToday) ?? false)
                    Button("Remove Date", systemImage: "xmark.circle", role: .destructive) {
                        storedValue = ""
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Date Options")
                .help("Choose from a calendar, use today, or remove the date")
            } else {
                if !trimmed.isEmpty {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .help("Unrecognized date: \(storedValue)")
                }
                Button(trimmed.isEmpty ? "Add Date" : "Choose Date", systemImage: "calendar.badge.plus") {
                    storedValue = LampCalendarDate.today()
                }
                .buttonStyle(.lampSecondary)
                .controlSize(.small)
            }
        }
        .frame(minHeight: 28)
        .popover(isPresented: $showingCalendar, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Choose Date")
                    .font(.headline)
                DatePicker("Date", selection: selection, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
            }
            .padding()
        }
    }
}


/// A toolbar can still belong to the preceding editor as the next one opens.
struct WritingEditorLocation: Equatable {
    let request: DevotionalEditorRequest
    let loadedID: String?

    func editor(forWindow value: DevotionalEditorRequest) -> DevotionalEditorRequest {
        guard let loadedID, LampExactID.same(loadedID, value.devotionalID) else { return value }
        return request
    }

    func writingID(for editing: DevotionalEditorRequest) -> String? {
        guard LampExactID.same(request.editorIdentity, editing.editorIdentity) else { return editing.devotionalID }
        return loadedID ?? editing.devotionalID
    }

    /// What a window holds to show this editor: the request it was made
    /// for, or, where that doesn't name the writing it has open (a new one
    /// since saved, or one recovered into a copy), a request for that
    /// writing, by which opening it elsewhere finds the window.
    var windowValue: (request: DevotionalEditorRequest, continued: Self?) {
        guard let loadedID, !LampExactID.same(request.devotionalID, loadedID) else { return (request, nil) }
        return (DevotionalEditorRequest(devotionalID: loadedID), self)
    }

    /// What the window holds once asked for `next`, this editor being the
    /// one still on its page, whatever it was asked for since.
    ///
    /// Asked for the writing this has open, or is opening, it goes on: a
    /// second editor would find the writing taken, and close the window. For
    /// another writing under this editor's own identity, as the original of
    /// a recovered copy is, the request takes a new one, or this editor
    /// would stay on the page in its place.
    func windowValue(askedFor next: DevotionalEditorRequest) -> (request: DevotionalEditorRequest, continued: Self?) {
        guard let id = next.devotionalID else { return (next, nil) }
        if LampExactID.same(loadedID ?? request.devotionalID, id) { return windowValue }
        var next = next
        if LampExactID.same(next.editorIdentity, request.editorIdentity) { next.draftID = UUID() }
        return (next, nil)
    }
}

// MARK: - The toolbar, kept across writings

/// What the writing editor's toolbar shows, as the editor in front last
/// worked it out.
struct WritingEditorToolbarState: Equatable {
    struct Deck: Equatable, Identifiable {
        let id: String
        let title: String
    }

    var historyEnabled = false
    var workspace = WritingWorkspaceMenuState()
    var surface: DevotionalEditorMode = .visual
    var visualUnavailableReason: String?
    var showsDetails = false
    var showingAssistant = false
    var decks: [Deck] = []
    var canBuildDeck = false
    var hasSavableContent = false
    var showsReview = false
    var isEditingVisually = true
    var isEditingPrimaryDocument = true
    var canMarkSelectionAsReviewed = false
    var pin: LampPinnedItem?
    /// The writing itself, whichever of its documents is in front.
    var writing: LampPinnedItem.ID?
    var location: WritingEditorLocation?

    // What each control reads of it, compared apart, so a change draws only
    // the controls it concerns (`WritingEditorChrome`).
    struct Surface: Equatable {
        var surface: DevotionalEditorMode = .visual
        var visualUnavailableReason: String?
    }
    struct SidePanes: Equatable {
        var showsDetails = false
        var showingAssistant = false
    }
    struct Decks: Equatable {
        var decks: [Deck] = []
        var canBuildDeck = false
        var hasSavableContent = false
    }
    struct Review: Equatable {
        var isEditingVisually = true
        var isEditingPrimaryDocument = true
        var canMarkSelectionAsReviewed = false
    }

    var surfaceState: Surface { Surface(surface: surface, visualUnavailableReason: visualUnavailableReason) }
    var sidePanes: SidePanes { SidePanes(showsDetails: showsDetails, showingAssistant: showingAssistant) }
    var deckState: Decks { Decks(decks: decks, canBuildDeck: canBuildDeck, hasSavableContent: hasSavableContent) }
    var reviewState: Review {
        Review(
            isEditingVisually: isEditingVisually, isEditingPrimaryDocument: isEditingPrimaryDocument,
            canMarkSelectionAsReviewed: canMarkSelectionAsReviewed
        )
    }
}

/// The Workspace menu's rows, and what it may do: shared by the toolbar's
/// menu and the tab bar's, so the two cannot drift apart.
struct WritingWorkspaceMenuState: Equatable {
    struct Trashable: Equatable {
        let id: String
        let title: String
    }

    var rows: [WritingWorkspaceTabs.MenuRow] = []
    var trashable: Trashable?
    var isAvailable = false
}

/// What the toolbar's controls do in the editor in front. Empty while no
/// editor holds the toolbar.
struct WritingEditorToolbarActions {
    var showHistory: () -> Void = {}
    var showRecoveryCopies: () -> Void = {}
    var selectTab: (String?) -> Void = { _ in }
    var newFile: () -> Void = {}
    var trash: (String) -> Void = { _ in }
    var openOtherFile: () -> Void = {}
    var revealWorkspace: () -> Void = {}
    var setSurface: (DevotionalEditorMode) -> Void = { _ in }
    var setDetails: (Bool) -> Void = { _ in }
    var setAssistant: (Bool) -> Void = { _ in }
    /// A linked deck by id, or nil to build one.
    var openDeck: (String?) -> Void = { _ in }
    var markSelectionAsReviewed: () -> Void = {}
    var markAllAsReviewed: () -> Void = {}
    var restoreOriginalWording: () -> Void = {}
    /// Forward, or back.
    var stepToChange: (Bool) -> Void = { _ in }
    /// Runs the host's Done once the editor has let its page go.
    var done: (@escaping () -> Void) -> Void = { $0() }
}

/// The writing editor's toolbar, its state and its actions, kept by the view
/// that hosts the editor and handed to the editor in front, which claims it
/// as it loads and gives it up as it goes.
///
/// Each writing gets an editor of its own (`editorIdentity`), and SwiftUI
/// makes every toolbar item declared inside that editor again with it,
/// whoever declares it and whatever it shows, explicit ids or not: about
/// 64 ms of the 155 ms that opening a writing took. Items the host declares
/// are kept. So the host declares the toolbar (`WritingEditorToolbar`), and
/// the editor hands it what to show and what to do.
///
/// Claimed by token: the editor going can disappear after the next has
/// appeared and claimed it, and must not take it back from that one.
@MainActor @Observable
final class WritingEditorChrome {
    /// What the editor in front last published, whole, to compare the next
    /// with. Not watched: each control watches only its part of it, below,
    /// so a Details toggle draws the side-pane toggles and nothing else.
    @ObservationIgnored private var state = WritingEditorToolbarState()
    fileprivate private(set) var pin: LampPinnedItem?
    fileprivate private(set) var writing: LampPinnedItem.ID?
    fileprivate private(set) var historyEnabled = false
    fileprivate private(set) var workspace = WritingWorkspaceMenuState()
    fileprivate private(set) var surface = WritingEditorToolbarState.Surface()
    fileprivate private(set) var sidePanes = WritingEditorToolbarState.SidePanes()
    fileprivate private(set) var decks = WritingEditorToolbarState.Decks()
    fileprivate private(set) var reviewState = WritingEditorToolbarState.Review()
    /// Adds or removes an item, so the toolbar is declared again only when
    /// it changes.
    fileprivate private(set) var showsReview = false
    fileprivate private(set) var review: WritingReviewSession?
    fileprivate private(set) var isHeld = false
    /// The writing the editor in front has open, by its id: a new one's
    /// once it is first saved. Nil between editors.
    private var location: WritingEditorLocation?

    /// Offers the menus the writing in front: to pin, and all that the
    /// Writing menu does with it and with its editor. Read here and nowhere
    /// else in the host's view, which its title would draw as it is typed.
    struct OffersWriting: ViewModifier {
        let chrome: WritingEditorChrome
        var covered = false
        /// What Done does, in a window that has one.
        var done: (() -> Void)?
        @EnvironmentObject private var model: LibraryModel
        @Environment(\.openWindow) private var openWindow
        @Environment(\.commandHost) private var host

        func body(content: Content) -> some View {
            content
                .modifier(OffersPin(item: covered ? nil : chrome.pin, shown: covered ? nil : chrome.writing))
                .modifier(TakesWritingRows(editor: covered ? nil : chrome) { row in
                    if row == "writing.done" {
                        if let done { chrome.done(done) }
                    } else if !chrome.choose(row), let open = chrome.writing,
                              let writing = model.devotionals.first(where: {
                                  LampExactID($0.moduleID) == open.moduleID && LampExactID($0.id) == open.key
                              }) {
                        WritingOutput(model: model, openWindow: openWindow) { [weak host] in host?.window }.choose(row, for: writing)
                    }
                })
        }
    }

    /// What `menuWriting` reads, so that a row drawn from some of it is drawn
    /// again only as that changes.
    struct MenuParts: OptionSet {
        let rawValue: Int
        static let surface = MenuParts(rawValue: 1), history = MenuParts(rawValue: 2), deck = MenuParts(rawValue: 4)
        static let files = MenuParts(rawValue: 8), review = MenuParts(rawValue: 16), panes = MenuParts(rawValue: 32)
        static let all: MenuParts = [.surface, .history, .deck, .files, .review, .panes]
    }

    /// The writing being edited as the menus have it, by what the toolbar's
    /// own controls read. Nil while no editor holds the toolbar, which has
    /// those disabled.
    func menuWriting(_ parts: MenuParts) -> LampMenuContext.Writing? {
        guard isHeld else { return nil }
        var shown = LampMenuContext.Writing(
            id: writing.map { LampMenuBar.writingKey(module: $0.moduleID.string, id: $0.key.string) } ?? ""
        )
        shown.isSaved = writing != nil
        shown.canExport = writing.map { WritingOutput.canExport(module: $0.moduleID.string) } ?? false
        if parts.contains(.surface) {
            shown.isVisual = surface.surface == .visual
            shown.canWriteVisually = surface.visualUnavailableReason == nil
        }
        if parts.contains(.history) { shown.hasHistory = historyEnabled }
        if parts.contains(.panes) {
            shown.showsDetails = sidePanes.showsDetails
            shown.showsAssistant = sidePanes.showingAssistant
        }
        if parts.contains(.deck) {
            shown.canBuildDeck = decks.canBuildDeck
            shown.decks = decks.decks.map { .init(id: $0.id, title: $0.title) }
        }
        if parts.contains(.files) {
            shown.files = workspace.rows.map { .init(id: $0.id, title: $0.label, tab: $0.state) }
            shown.trashableFile = workspace.trashable?.title
            shown.isWorkspaceAvailable = workspace.isAvailable
        }
        if parts.contains(.review), showsReview, let review {
            shown.review = .init(
                canMarkSelection: reviewState.canMarkSelectionAsReviewed,
                canRestoreWording: review.canRestoreWording,
                canStep: review.canStep(visually: reviewState.isEditingVisually)
            )
        }
        return shown
    }

    /// Does what the toolbar's control for the row does. False for a row
    /// that isn't the editor's.
    func choose(_ row: String) -> Bool {
        switch row {
        case "view.writingDetails": actions.setDetails(!sidePanes.showsDetails)
        case "view.writingAssistant": actions.setAssistant(!sidePanes.showingAssistant)
        case "writing.surface.visual": actions.setSurface(.visual)
        case "writing.surface.markdown": actions.setSurface(.markdown)
        case "writing.history": actions.showHistory()
        case "writing.deck": actions.openDeck(nil)
        case "writing.newFile": actions.newFile()
        case "writing.trashFile": if let trashable = workspace.trashable { actions.trash(trashable.id) }
        case "writing.openOtherFile": actions.openOtherFile()
        case "writing.revealWorkspace": actions.revealWorkspace()
        case "writing.nextChange": actions.stepToChange(true)
        case "writing.previousChange": actions.stepToChange(false)
        case "writing.markSelection": actions.markSelectionAsReviewed()
        case "writing.markAll": actions.markAllAsReviewed()
        case "writing.restoreWording": actions.restoreOriginalWording()
        default:
            if row.hasPrefix("writing.deck.") {
                actions.openDeck(String(row.dropFirst("writing.deck.".count)))
            } else if row.hasPrefix("writing.file.") {
                let tab = String(row.dropFirst("writing.file.".count))
                actions.selectTab(tab.isEmpty ? nil : tab)
            } else {
                return false
            }
        }
        return true
    }

    func writingID(for request: DevotionalEditorRequest) -> String? {
        location?.writingID(for: request) ?? request.devotionalID
    }

    /// The request of the editor on the window's page, from before it has
    /// loaded, when it hasn't claimed this yet.
    @ObservationIgnored var mounted: DevotionalEditorRequest?

    /// What the window holds once asked for `next`, given the editor on its page.
    func windowValue(
        askedFor next: DevotionalEditorRequest?
    ) -> (request: DevotionalEditorRequest?, continued: WritingEditorLocation?) {
        guard let next, let mounted else { return (next, nil) }
        let isLoaded = LampExactID.same(location?.request.editorIdentity, mounted.editorIdentity)
        return WritingEditorLocation(request: mounted, loadedID: isLoaded ? location?.loadedID : nil)
            .windowValue(askedFor: next)
    }

    @ObservationIgnored fileprivate private(set) var actions = WritingEditorToolbarActions()
    @ObservationIgnored private var holder: UUID?

    init() {}

    func claim(
        _ token: UUID, state: WritingEditorToolbarState,
        actions: WritingEditorToolbarActions, review: WritingReviewSession
    ) {
        holder = token
        self.actions = actions
        if self.review !== review { self.review = review }
        if !isHeld { isHeld = true }
        publish(state, from: token)
    }

    func publish(_ state: WritingEditorToolbarState, from token: UUID) {
        guard holder == token, state != self.state else { return }
        self.state = state
        update(\.historyEnabled, state.historyEnabled)
        update(\.workspace, state.workspace)
        update(\.surface, state.surfaceState)
        update(\.sidePanes, state.sidePanes)
        update(\.decks, state.deckState)
        update(\.reviewState, state.reviewState)
        update(\.showsReview, state.showsReview)
        update(\.pin, state.pin)
        update(\.writing, state.writing)
        update(\.location, state.location)
    }

    /// Set only when it differs: a set of an equal value still draws every
    /// view that watches it.
    private func update<Value: Equatable>(_ key: ReferenceWritableKeyPath<WritingEditorChrome, Value>, _ value: Value) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    /// The items stay, disabled, until the next editor claims them, so the
    /// toolbar keeps the same items throughout.
    func release(_ token: UUID) {
        guard holder == token else { return }
        holder = nil
        actions = WritingEditorToolbarActions()
        review = nil
        isHeld = false
        location = nil
        state.location = nil
        pin = nil
        state.pin = nil
        writing = nil
        state.writing = nil
    }

    /// The host's Done, run once the editor in front has let its page go.
    func done(_ action: @escaping () -> Void) {
        if holder == nil { action() } else { actions.done(action) }
    }
}

/// Has the Writing menu's rows act here, for as long as this view shows the
/// writing: one being edited, by its toolbar, or one being read.
struct TakesWritingRows: ViewModifier {
    var editor: WritingEditorChrome?
    var read: LampMenuContext.Writing?
    var aiEnabled: () -> Bool = { AIFeatures.isEnabledNow }
    let choose: (_ row: String) -> Void
    @Environment(\.commandHost) private var host
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: editor.map(ObjectIdentifier.init), initial: true) { host?.publishWriting(editedIn: editor, read: read, by: id) }
            .onChange(of: read) { host?.publishWriting(editedIn: editor, read: read, by: id) }
            .onDisappear { host?.publishWriting(by: id) }
            .onReceive(NotificationCenter.default.publisher(for: .lampStep)) { note in
                guard let host, let window = note.object as? NSWindow, window === host.window, host.hasWriting(of: id),
                      case .writing(let row) = note.userInfo?["step"] as? CommandPaletteWindows.Host.Step,
                      isOn(row, in: host) else { return }
                choose(row)
            }
    }

    /// Asked again as a row is chosen: the menu can be a moment behind, and
    /// the toolbar's controls are disabled by then.
    private func isOn(_ row: String, in host: CommandPaletteWindows.Host) -> Bool {
        var context = LampMenuContext()
        context.window = host.kind
        context.aiEnabled = aiEnabled()
        context.writing = host.writing()
        // A list has an id too, and does nothing.
        return LampMenuBar.rows(context)[row].map { $0.isEnabled && $0.items.isEmpty } == true
    }
}

/// Only this modifier, the toolbar feed and the controls that need a
/// page watch it become ready. The editor itself can stay as drawn.
private struct WritingPageReadiness: ViewModifier {
    let page: WritingVisualPage
    let loaded: Bool
    let visual: Bool
    let find: WritingFindController
    let markdown: MarkdownTextFinder

    func body(content: Content) -> some View {
        let target: (any WritingFindTarget)? = visual ? page.coordinator : markdown
        content
            .disabled(!loaded || (visual && !page.finishedOpening))
            .onChange(of: target.map(ObjectIdentifier.init), initial: true) {
                find.attach(target)
            }
    }
}

/// Hands the frame's toolbar this editor's state as it changes.
fileprivate struct WritingEditorChromeFeed: ViewModifier {
    let chrome: WritingEditorChrome?
    let token: UUID
    let state: () -> WritingEditorToolbarState

    func body(content: Content) -> some View {
        content.onChange(of: state(), initial: true) { _, state in
            chrome?.publish(state, from: token)
        }
    }
}

/// The writing editor's toolbar. No Save button: the writing saves itself
/// 1.5 seconds after a change, a workspace file 900 ms after one, and
/// everything on the way out; the status bar under the writing says which
/// of those states it is in, and the conflict buttons live there too. ⌘S is
/// File's (`SaveRow`).
///
/// Declared by the view that hosts the editor, never inside the editor
/// (`WritingEditorChrome`). Each item's content is a view of its own that
/// reads the chrome, so a change draws that item alone.
struct WritingEditorToolbar: ToolbarContent {
    let chrome: WritingEditorChrome
    /// The way back from editing, where the host offers one.
    let done: WritingEditorDone?
    var covered = false

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) { WritingHistoryButton(chrome: chrome).disabled(covered) }
        ToolbarItem(placement: .navigation) { WritingWorkspaceToolbarMenu(chrome: chrome).disabled(covered) }
        ToolbarItem { WritingSurfacePicker(chrome: chrome).disabled(covered) }
        // The side pane's two kinds, named, together: two small unlabelled
        // icons were hunted for. One pressed shows its pane; pressed again,
        // it closes.
        ToolbarItem { WritingSidePaneToggles(chrome: chrome).disabled(covered) }
        if chrome.showsReview {
            ToolbarItem { WritingReviewToolbarControl(chrome: chrome).disabled(covered) }
        }
        ToolbarItem {
            RequestStudyPinButton(item: chrome.pin, inToolbar: true)
                .controlSize(.small)
                .fittingToolbarLabel()
                .disabled(covered)
        }
        ToolbarItem { WritingDeckToolbarControl(chrome: chrome).disabled(covered) }
        // The way out where the way in was, at the right.
        if let done {
            WritingDoneToolbarItem(done: WritingEditorDone(help: done.help) { chrome.done(done.action) })
        }
    }
}

fileprivate struct WritingHistoryButton: View {
    let chrome: WritingEditorChrome

    var body: some View {
        let enabled = chrome.isHeld && chrome.historyEnabled
        Button {
            chrome.actions.showHistory()
        } label: {
            Label("History", systemImage: "clock.arrow.circlepath")
        }
        .fittingToolbarLabel()
        .accessibilityLabel("Revision History")
        .disabled(!enabled)
        .help(chrome.historyEnabled
            ? "Review or restore revisions for this Markdown file"
            : "Revision history is available for Markdown workspace files")
    }
}

fileprivate struct WritingWorkspaceToolbarMenu: View {
    let chrome: WritingEditorChrome

    var body: some View {
        Menu("Workspace", systemImage: "folder") {
            WritingWorkspaceFilesMenuItems(state: chrome.workspace) { chrome.actions }
        }
        .fittingToolbarLabel()
        .disabled(!chrome.isHeld)
        .help("Companion files in this writing's workspace")
    }
}

/// The writing's files as its tabs name them, closed ones included, then
/// the ways to add one. The Finder panel and Reveal come last: they reach
/// the whole workspace, which is seldom what is wanted.
fileprivate struct WritingWorkspaceFilesMenuItems: View {
    let state: WritingWorkspaceMenuState
    /// Asked as an item is chosen, not as the menu is drawn: in the toolbar,
    /// the next editor can take it over with the same rows, which draws
    /// nothing again, and a menu holding the last editor's actions would act
    /// on the editor that just went.
    let actions: () -> WritingEditorToolbarActions

    var body: some View {
        Section("This Writing’s Files") {
            ForEach(state.rows) { row in
                // A check on the tab in front and a dash on the others open;
                // choosing any row brings it to the front, opening its tab
                // if it was closed.
                MarkedToggle(title: row.label, state: row.state.mark) { actions().selectTab(row.tab) }
            }
        }
        Divider()
        Button("New Markdown File…", systemImage: "doc.badge.plus") {
            actions().newFile()
        }
        if let trashable = state.trashable {
            Button("Move “\(trashable.title)” to Trash…", systemImage: "trash") { actions().trash(trashable.id) }
        }
        Divider()
        Button("Recovery Copies…", systemImage: "clock.arrow.circlepath") {
            actions().showRecoveryCopies()
        }
        Button("Open Other File…", systemImage: "folder.badge.plus") {
            actions().openOtherFile()
        }
        .disabled(!state.isAvailable)
        Button("Reveal Workspace in Finder", systemImage: "folder") {
            actions().revealWorkspace()
        }
        .disabled(!state.isAvailable)
    }
}

fileprivate struct WritingSurfacePicker: View {
    let chrome: WritingEditorChrome

    var body: some View {
        let unavailable = chrome.surface.visualUnavailableReason
        LampSegmentedPicker(
            "Writing Surface",
            selection: Binding(get: { chrome.surface.surface }, set: { chrome.actions.setSurface($0) }),
            items: DevotionalEditorMode.allCases.map { .init(id: $0, title: $0.title) }
        )
        .controlSize(.small)
        .disabled(!chrome.isHeld || unavailable != nil)
        .help(unavailable ?? "Choose the writing surface")
    }
}

fileprivate struct WritingSidePaneToggles: View {
    let chrome: WritingEditorChrome
    @AppStorage(AIFeatures.key) private var aiFeaturesEnabled = AIFeatures.defaultValue

    var body: some View {
        let state = chrome.sidePanes
        ControlGroup {
            Toggle(isOn: Binding(get: { state.showsDetails }, set: { chrome.actions.setDetails($0) })) {
                Label("Details", systemImage: "info.circle")
            }
            .tint(Color.lampAccentMuted)
            .help(state.showsDetails ? "Hide details" : "Show details")
            if aiFeaturesEnabled {
                Toggle(isOn: Binding(get: { state.showingAssistant }, set: { chrome.actions.setAssistant($0) })) {
                    Label("Assistant", systemImage: "sparkles")
                }
                .tint(Color.lampAccentMuted)
                .help(state.showingAssistant ? "Hide the assistant" : "Show the assistant")
            }
        }
        .fittingToolbarLabel()
        .disabled(!chrome.isHeld)
        // Shown on as a neutral pressed state, as Pages and Notes show
        // their inspectors, not in the accent: a red disc in the title
        // bar outshouted the writing beneath it. Strong enough to read
        // as on in dark mode, where the secondary grey did not.
        .tint(Color.primary.opacity(0.55))
    }
}

extension WritingReviewSession {
    var canRestoreWording: Bool { !restorable.isEmpty }

    /// Whether Next and Previous Change can go anywhere. Both step by the
    /// page's own marks while it is showing, so neither can when it has
    /// refused them all; with some drawn, they step through those.
    func canStep(visually: Bool) -> Bool {
        !ranges.isEmpty && !(visually && isUnshown && !isPartlyShown)
    }
}

/// How much is still to read, and the clears that do not need a paragraph:
/// the selection, or everything. A view of its own, which is all a change of
/// the marks drawn draws again (`WritingReviewSession`).
fileprivate struct WritingReviewToolbarControl: View {
    let chrome: WritingEditorChrome

    var body: some View {
        if let session = chrome.review {
            control(session, chrome.reviewState) { chrome.actions }
        }
    }

    /// `actions` is asked as an item is chosen (`WritingWorkspaceFilesMenuItems`).
    private func control(
        _ session: WritingReviewSession, _ state: WritingEditorToolbarState.Review,
        _ actions: @escaping () -> WritingEditorToolbarActions
    ) -> some View {
        // Whether the warning applies: only where the page is what is
        // drawing the marks. In the Markdown editor they are drawn from
        // ranges, with no Markdown to parse and nothing to refuse, so an
        // answer the hidden page gave about its own copy says nothing about
        // what the writer is looking at.
        let unshown = session.isUnshown && state.isEditingVisually
        return Menu {
            Button("Mark Selection as Reviewed") { actions().markSelectionAsReviewed() }
                .disabled(!state.canMarkSelectionAsReviewed)
            Button("Mark All as Reviewed") { actions().markAllAsReviewed() }
            Divider()
            // Enabled by what was last drawn, which says whether anything
            // can come back; which passages, and whether this selection
            // holds one that cannot, is the record's to answer when pressed.
            Button("Restore Original Wording…") { actions().restoreOriginalWording() }
                .disabled(!session.canRestoreWording)
            Divider()
            Button("Next Change") { actions().stepToChange(true) }
                .disabled(!session.canStep(visually: state.isEditingVisually))
            Button("Previous Change") { actions().stepToChange(false) }
                .disabled(!session.canStep(visually: state.isEditingVisually))
        } label: {
            // Named for what it counts, and marked when none of it can
            // be drawn where it belongs: a document that looks unchanged
            // tells the writer the opposite of the truth.
            Label(
                session.count == 1 ? "1 to Review" : "\(session.count) to Review",
                systemImage: unshown ? "exclamationmark.circle" : "checkmark.circle"
            )
        }
        .fittingToolbarLabel()
        .disabled(!chrome.isHeld)
        // Named for what it counts, so a writer moving between the writing
        // and a document can see the count is a different one.
        .help(Self.help(session, unshown: unshown, isEditingPrimaryDocument: state.isEditingPrimaryDocument))
    }

    private static func help(_ session: WritingReviewSession, unshown: Bool, isEditingPrimaryDocument: Bool) -> String {
        if unshown, session.isPartlyShown {
            // Next Change steps through those that are drawn; the rest are
            // in the Markdown, where the record draws them all.
            return """
                Passages the assistant changed. Some of them this editor cannot mark \
                in place, so what is marked here is not all of it: write in Markdown \
                to see every one.
                """
        }
        if unshown {
            // Not "use Next Change": that asks the page where its next
            // mark is, and the page has none — it is why this is being
            // said at all. Markdown draws them from the record itself,
            // which is where they can be read and cleared.
            return """
                \(session.count == 1 ? "A passage" : "Passages") the assistant changed \
                that this editor cannot mark in place. Write in Markdown to see \
                \(session.count == 1 ? "it" : "them") in the text.
                """
        }
        return isEditingPrimaryDocument
            ? "Passages the assistant changed that you have not read yet"
            : "Passages the assistant changed in this document that you have not read yet"
    }
}

fileprivate struct WritingDeckToolbarControl: View {
    let chrome: WritingEditorChrome

    var body: some View {
        let state = chrome.decks
        Group {
            if state.decks.count > 1 {
                Menu("Decks", systemImage: LinkedPresentationDeckLookup.systemImage) {
                    ForEach(state.decks) { deck in
                        Button(deck.title) { chrome.actions.openDeck(deck.id) }
                    }
                }
                .help("Open a deck linked to this writing")
            } else if let deck = state.decks.first {
                Button("Open Deck", systemImage: LinkedPresentationDeckLookup.systemImage) {
                    chrome.actions.openDeck(deck.id)
                }
                .help("Open the deck linked to this writing")
            } else {
                Button("Build Deck", systemImage: LinkedPresentationDeckLookup.systemImage) {
                    chrome.actions.openDeck(nil)
                }
                .disabled(!state.canBuildDeck)
                .help(state.hasSavableContent
                    ? "Build a deck accompanying this writing"
                    : "Add writing content before building a deck")
            }
        }
        .disabled(!chrome.isHeld)
    }
}

/// Done, last in the toolbar and in a group of its own. Its key is that of
/// Done Editing, in the Writing menu.
struct WritingDoneToolbarItem: ToolbarContent {
    let done: WritingEditorDone

    private var button: some View {
        Button("Done", action: done.action)
        .buttonStyle(.lampSecondary)
        .controlSize(.small)
            .help("\(done.help) (\(LampMenuBar.doneEditing(.init()).shortcut?.description ?? ""))")
    }

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed)
            ToolbarItem { button }
        } else {
            ToolbarItem { button }
        }
    }
}

/// What the host does as its editor is done with a writing: a writing
/// window closes. In Writing's pane there is no Done; the host is told only
/// when its editor is turned away, because another window has the writing,
/// and when the writing is gone (`InPlaceWritingEditor`).
///
/// Made with a closure, which never compares equal to the last: a host
/// drawn again draws the whole editor again. So each host makes it in a
/// view that the library's changes do not draw (`WritingEditorWindow`,
/// `InPlaceWritingEditor`).
struct WritingEditorDone {
    let help: String
    let action: () -> Void
    /// The editor's writing is gone: deleted here, or deleted elsewhere with
    /// nothing of it unsaved. The host moves on from it.
    var gone: (() -> Void)? = nil
    /// A standalone window is also found by its system window value.
    var recovered: ((String) -> Void)? = nil
}

/// The editor's save and its media storage share one turn. A save requested
/// while storage suspends must take its snapshot after registration finishes.
@MainActor
final class WritingEditorWrites {
    private enum Operation { case save, storage }
    private var active: Operation?
    private var saveRequested = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var storing: Bool { active == .storage }

    /// A save or storage is under way, which a deferred save can follow.
    var isBusy: Bool { active != nil }

    func beginSave() -> Bool {
        guard active == nil else {
            saveRequested = true
            return false
        }
        active = .save
        return true
    }

    /// One more save once the save or storage under way ends, or false with
    /// nothing under way.
    func saveAfterThis() -> Bool {
        guard active != nil else { return false }
        saveRequested = true
        return true
    }

    func beginStorage() -> Bool {
        guard active == nil else { return false }
        active = .storage
        return true
    }

    /// A deferred save starts on this turn, before awakened waiters resume.
    func finish() -> Bool {
        active = nil
        let waiting = waiters
        waiters.removeAll()
        for waiter in waiting { waiter.resume() }
        defer { saveRequested = false }
        return saveRequested
    }

    /// A stalled write must not hold a save, Share or window close indefinitely.
    /// Timing out leaves the active writer and any deferred save alone.
    func waitUntilIdle(for timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while active != nil {
            guard ContinuousClock.now < deadline else { return false }
            do { try await Task.sleep(until: min(deadline, .now + .milliseconds(100)), clock: .continuous) }
            catch { return false }
        }
        return true
    }

    func waitUntilIdle() async {
        while active != nil {
            await withCheckedContinuation { waiters.append($0) }
        }
    }
}

/// Where a note written on the page is kept, beneath the Footnotes field: in
/// the prose of a writing stored as Markdown, and in the field of one stored
/// as blocks (`WritingChatTurns.storedBody`).
private struct FootnotesFieldCaption: View {
    let contentJSON: String?
    @State private var keepsBlocks = false

    var body: some View {
        Text(keepsBlocks
            ? "A note written in the prose with Insert › Footnote stays there until you close the writing. When you open it again, the note is here."
            : "Notes written in the prose with Insert › Footnote stay there; these are kept beside it.")
            .font(.caption)
            .foregroundStyle(Color.lampSecondaryText)
            .fixedSize(horizontal: false, vertical: true)
            // Read off the main actor: the blocks are as long as the writing.
            .task(id: contentJSON) {
                let json = contentJSON
                let found = await Task.detached {
                    json.map { LampPortableDevotionalMedia.plainMarkdown(from: $0) == nil } ?? false
                }.value
                if !Task.isCancelled { keepsBlocks = found }
            }
    }
}

/// An editor's work on its prose, begun and not over: a save, one queued
/// behind it, a keep of its edits, a picture being stored, a restore being
/// planned, made or recorded. Quitting waits on the same work
/// (`LampPendingWrites`), so what the window's own way out waits on can't be
/// less. Each begins the next before it ends, so none is missed between two.
@MainActor
final class WritingWordsInFlight {
    private var count = 0

    func begin() {
        count += 1
        LampPendingWrites.shared.begin()
    }

    func end() {
        count -= 1
        LampPendingWrites.shared.end()
    }

    /// Whether all of it ended in time. A stalled write must not hold a
    /// window's close, Share or Export indefinitely.
    @discardableResult
    func settled(within timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while count > 0 {
            guard ContinuousClock.now < deadline else { return false }
            do { try await Task.sleep(until: min(deadline, .now + .milliseconds(50)), clock: .continuous) }
            catch { return false }
        }
        return true
    }
}

/// Waits for a page's answer to a newer copy: for a while, or until the way
/// out gives up on it.
@MainActor
final class WritingPageAnswers {
    enum Answer { case shown, refused, unanswered }

    /// Long past a slow page's answer, so only one that has stopped is given
    /// up on.
    var patience: TimeInterval = 10
    /// As `PageReleaseReads.schedule`: a test replaces it to end a wait when
    /// it chooses.
    var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
    }
    private var waiting: [UUID: CheckedContinuation<Answer, Never>] = [:]
    /// The last ask, until it is given up on.
    private var wanted: UUID?

    /// Asks in the caller's own turn. An answer that comes after the wait has
    /// ended unanswered is still wanted, until something else is asked: only
    /// `answered` says it was too late for the caller, by returning false.
    func wait(
        for ask: (_ isWanted: @escaping () -> Bool, _ answered: @escaping (Answer) -> Bool) -> Void
    ) async -> Answer {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            waiting[id] = continuation
            wanted = id
            schedule(patience) { [weak self] in _ = self?.end(id, .unanswered) }
            ask({ self.wanted == id }, { self.end(id, $0) })
        }
    }

    /// Ends every wait as refused, and wants no answer still to come.
    func giveUp() {
        wanted = nil
        for id in Array(waiting.keys) { _ = end(id, .refused) }
    }

    private func end(_ id: UUID, _ answer: Answer) -> Bool {
        guard let waiter = waiting.removeValue(forKey: id) else { return false }
        waiter.resume(returning: answer)
        return true
    }
}

/// What the editor's status bar shows of the writing, and what was last
/// saved of it, held apart from the editor's own state.
///
/// Each changes on its own between keystrokes: a save starting and then
/// finishing, the count a moment after the typing stops, the words of a
/// selection. Held as the editor's state, each change drew the whole editor
/// again, its toolbar and details pane with it, for a word in the status
/// bar, and an autosave landing as the writer typed on held a key back by a
/// frame or more. Here, they draw only the views that show them: the status
/// bar, and the unsaved mark on Main Prose's tab.
@MainActor @Observable
private final class WritingEditorStatus {
    var saveState: DevotionalSaveState = .idle
    /// The document as last written to the library. Dirtiness is this compared with
    /// the live fields — a snapshot rather than a flag, so no ordering between
    /// loading and change-tracking can leave a freshly opened devotional "edited".
    var savedFields: [String] = []
    /// Set while a document's save has asked for the writing to be put back
    /// and none of its own has landed since: new each time one asks. The row
    /// may have gone, so what was last saved can be only in the editor.
    var putBackOwed: UUID?
    /// The count and reading time the status bar shows, measured once the
    /// text has settled rather than inside `body`.
    ///
    /// Measuring walks the whole document and builds a prose copy of it to
    /// count. In `body` that ran on every keystroke, and the cost grew with
    /// the writing — which is the wrong way round, since it is the long
    /// writing whose typing must stay smooth.
    var statistics = WritingStatistics(wordCount: 0, characterCount: 0)
    /// The words selected in the page, or nil with nothing selected: read
    /// once the selection holds still, never as it is dragged.
    var selectedWordCount: Int?

    /// Whether the writing as it stands may not be stored: it differs from
    /// what was last saved, or is still to be put back.
    func isDirty(_ editedFields: [String], hasLoaded: Bool) -> Bool {
        hasLoaded && (putBackOwed != nil || editedFields != savedFields)
    }
}

/// The writing's text, held apart from the editor's state.
///
/// The page reports the writer's typing a moment after each pause, and the
/// Markdown view with every key. Held as the editor's state, each of those
/// drew the whole editor again, toolbar, details and both surfaces with it:
/// 15 to 22 ms on a long writing, landing as the writer took up typing
/// again. Held here, they draw only the views that read the text: the status
/// bar, the unsaved mark on Main Prose's tab, the view the autosave, the
/// count and the review marks follow it in (`WritingTextFollower`), and the
/// page while the Markdown view is shown in its place (`WritingPageHost`).
///
/// The surface shown, the page or the Markdown view, is the only writer that
/// does not draw the editor: it holds the text it reports already. Anything
/// else that sets the text (loading, a draft, a restore, a surface out of
/// sight) raises `hostRevision`, which the editor reads in its `body`, so the
/// editor draws again and hands the text to both surfaces as it always did.
/// The Markdown view's selection is held here for the same reason: it moves
/// with every key.
///
/// The bindings read the text unwatched. A binding reads its value as it is
/// made, and the editor makes the page's inside its layout's closure: read
/// watched, every report rebuilt the whole of that closure, which is most of
/// the editor, and updated the page with it.
@MainActor @Observable
final class WritingProse {
    private(set) var text = ""
    /// Whether the text holds anything but blanks. Set only when that
    /// changes, so a view that reads it is not drawn for each report.
    private(set) var hasContent = false
    /// Raised by every write that is not the shown surface's.
    private(set) var hostRevision = 0
    /// How many stored copies have been taken in. Raised with `hostRevision`,
    /// which the editor watches.
    @ObservationIgnored private(set) var arrivals = 0
    /// The Markdown view's caret and selection.
    private(set) var selection = NSRange(location: 0, length: 0)
    /// `text`, for the bindings, which must not watch it.
    @ObservationIgnored private var unwatchedText = ""
    @ObservationIgnored private var unwatchedSelection = NSRange(location: 0, length: 0)
    /// The recovered copy's prose, once the editor holds that in place of
    /// this, and what changes the links of a text from here to the copy's.
    @ObservationIgnored private var recovered: (prose: WritingProse, updatingLinks: (String) -> String)?

    /// Prose of its own for the copy a save was recovered as. This one keeps
    /// its text for whatever still reads the old writing, but a surface not
    /// yet drawn again with the copy's bindings writes through to the copy.
    func forRecoveredCopy(updatingLinks: @escaping (String) -> String) -> WritingProse {
        let copy = WritingProse()
        copy.set(currentText)
        copy.setSelection(currentSelection)
        recovered = (copy, updatingLinks)
        return copy
    }

    /// Text from anything but the surface shown.
    func set(_ newText: String) {
        hostRevision += 1
        store(newText)
    }

    /// Text of a stored copy newer than the one held: the page is given it as
    /// a document of its own (`TipTapEditorView.arrivals`).
    func takeArrival(_ newText: String) {
        arrivals += 1
        set(newText)
    }

    /// Text the surface shown reported, which it holds already.
    func takeFromPage(_ newText: String) {
        store(newText)
    }

    /// A selection from anything but the Markdown view while it is shown:
    /// the editor draws again to hand it to the view.
    func setSelection(_ range: NSRange) {
        hostRevision += 1
        storeSelection(range)
    }

    /// The binding the visual page is given. `isShown` is asked as each
    /// report arrives: a report from a page out of sight (one late from
    /// before a switch to the Markdown view, whose read gave up waiting) is
    /// text that what is shown has not got, so it is taken as any other
    /// write, and the editor draws again to hand it on. Taken quietly, the
    /// Markdown view kept the older text, and its next edit wrote that back
    /// over the report.
    func pageBinding(isShown: @escaping () -> Bool) -> Binding<String> {
        surfaceBinding(isShown: isShown)
    }

    /// The binding the Markdown view is given, as the page's is: its edits
    /// go in quietly while it is shown. One that lands after a switch to
    /// the page (the view hands its text on a turn after the key) is text
    /// the page has not got, and draws the editor to hand it on.
    func markdownBinding(isShown: @escaping () -> Bool) -> Binding<String> {
        surfaceBinding(isShown: isShown)
    }

    /// The Markdown view's selection, taken as its text is.
    func markdownSelectionBinding(isShown: @escaping () -> Bool) -> Binding<NSRange> {
        Binding(
            get: { self.surfaceSelection },
            set: { self.takeSelectionFromSurface($0, isShown: isShown()) }
        )
    }

    /// The binding everything else is given: the edits and restores made
    /// through the open document's text.
    var hostBinding: Binding<String> {
        Binding(get: { self.unwatchedText }, set: { self.set($0) })
    }

    /// The text, unwatched, for a read made away from a view's `body`.
    var currentText: String { unwatchedText }

    /// The selection, unwatched, for the editor to read away from `body`.
    var currentSelection: NSRange { unwatchedSelection }

    /// The selection as everything but the Markdown view sets it.
    var hostSelectionBinding: Binding<NSRange> {
        Binding(get: { self.unwatchedSelection }, set: { self.setSelection($0) })
    }

    private func surfaceBinding(isShown: @escaping () -> Bool) -> Binding<String> {
        Binding(
            get: { self.surfaceText },
            set: { self.takeFromSurface($0, isShown: isShown()) }
        )
    }

    /// What changes the links of this text to those of the copy its bindings
    /// read, once the editor holds one in its place.
    var relinking: ((String) -> String)? {
        guard let recovered else { return nil }
        let next = recovered.prose.relinking
        return { text in
            let copy = recovered.updatingLinks(text)
            return next?(copy) ?? copy
        }
    }

    private var surfaceText: String { recovered?.prose.surfaceText ?? unwatchedText }
    private var surfaceSelection: NSRange { recovered?.prose.surfaceSelection ?? unwatchedSelection }

    /// What a surface wrote through a binding to this. To the copy it is as
    /// any other write, which draws the editor to hand the surface the copy's.
    private func takeFromSurface(_ newText: String, isShown: Bool) {
        if let recovered {
            recovered.prose.takeFromSurface(recovered.updatingLinks(newText), isShown: false)
        } else if isShown {
            takeFromPage(newText)
        } else {
            set(newText)
        }
    }

    private func takeSelectionFromSurface(_ range: NSRange, isShown: Bool) {
        if let recovered {
            recovered.prose.takeSelectionFromSurface(range, isShown: false)
        } else if isShown {
            storeSelection(range)
        } else {
            setSelection(range)
        }
    }

    private func store(_ newText: String) {
        // Compared by bytes: text that differs only in how its characters
        // are composed is taken, as the editor's state took it, and the
        // restores here compare by units. Equal by `==`, it tells nothing
        // that reads the text.
        if !unwatchedText.utf8.elementsEqual(newText.utf8) {
            unwatchedText = newText
            text = newText
        }
        let filled = newText.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
        if hasContent != filled { hasContent = filled }
    }

    private func storeSelection(_ range: NSRange) {
        guard unwatchedSelection != range else { return }
        unwatchedSelection = range
        selection = range
    }
}

/// The documents beside the writing, held apart from the editor's state, as
/// `WritingProse` holds the writing's text.
///
/// Held as the editor's state, every report of the typing in a document's
/// page, and every key in its Markdown view, drew the whole editor again.
/// Held here, those draw only what follows the document's text: its tab's
/// unsaved mark (`dirty`), the status bar, the save and the count
/// (`WorkspaceSaveFollower`, `WritingTextFollower`), and its page while the
/// Markdown view is shown in its place. Every other change, a save, a look
/// at the disk, a conflict, a document opened or closed, raises
/// `hostRevision`, which the editor reads in its `body`, and draws the editor
/// as before.
///
/// The editor reads `all`, which is not watched, everywhere: its `body`
/// would otherwise be drawn for each report.
@MainActor @Observable
final class WritingWorkspaceDocuments {
    /// A different text owns the old workspace. Preserve unsaved typing
    /// with the copy, without writing to any of the original files.
    func forRecoveredCopy(
        from original: String, files: WorkspaceRecoveryFiles, queue: WorkspaceRecoveryQueue,
        obligations: WritingReviewObligations, restores: Set<UUID>
    ) -> WritingWorkspaceDocuments {
        let pending = obligations.owing(for: WritingReviewKey(writingID: original))
            .filter { restores.contains($0.id) }
        obligations.keptAsCopy(restores, of: original, as: files.writingID, waiting: pending)
        let fresh = WritingWorkspaceDocuments()
        fresh.exit.capture(all, before: all, files: files, queue: queue)
        // The page and the Markdown view write here until they are next
        // drawn, and a page let go then answers later still.
        keepTypedLate = { [exit = fresh.exit] in exit.capture([$0], before: [$0], files: files, queue: queue) }
        return fresh
    }

    /// Set once a recovered copy's documents have taken the place of these:
    /// takes a document a surface has written to since, as a recovery copy
    /// again if it holds words the last had not. Its file moves to the
    /// copy's folder at a time of its own, so the words are written neither
    /// there nor where it was.
    @ObservationIgnored private var keepTypedLate: ((DevotionalWorkspaceEditorDocument) -> Void)?

    let exit = WorkspaceExit()
    @ObservationIgnored var observations: WorkspaceObservation?
    @ObservationIgnored var waitingForPage = false

    var watchedURLs: [URL] {
        // An omission must be addressed to the tab even when a removal
        // was published under another spelling of the same route.
        let managed = all.filter { !$0.isHandOpened }.map(\.url)
        guard let outstanding = observations?.outstanding, !outstanding.isEmpty else { return managed }
        var seen = Set(all.map { LampDocumentPublication.route($0.url) })
        return managed + outstanding.filter { seen.insert(LampDocumentPublication.route($0)).inserted }
    }

    // Reserve a name against a second creation only. A finishing look
    // must still see a file that beat this request to the name.
    @ObservationIgnored private(set) var creating = Set<String>()

    @discardableResult
    func createFromRecovery(
        _ copy: DevotionalAgentRevision, named name: String, in workspace: URL, savedBy saver: LampDocumentSaver,
        writes: LampPendingWrites, finish: @escaping (Result<WorkspaceNewDocument, Error>) -> Void
    ) -> Task<Void, Never> {
        guard let filename = WorkspaceTextFileStore.normalizedMarkdownFilename(name) else {
            finish(.failure(CocoaError(.fileWriteInvalidFileName)))
            return Task {}
        }
        // A missing file can still have a tab holding the writer's words.
        // Reserve names with the same comparison as the file store.
        guard !all.contains(where: { $0.relativePath.caseInsensitiveCompare(filename) == .orderedSame }),
              !creating.contains(where: { $0.caseInsensitiveCompare(filename) == .orderedSame }) else {
            finish(.failure(CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "A document named \(filename) is already open or being created."
            ])))
            return Task {}
        }
        creating.insert(filename)
        writes.begin()
        return Task {
            defer {
                creating.remove(filename)
                writes.end()
            }
            do {
                let created = try await WorkspaceRecoveryHistory.saveAsNewDocument(
                    copy, named: filename, in: workspace, savedBy: saver
                )
                finish(.success(created))
            } catch {
                finish(.failure(error))
            }
        }
    }

    // A failed restore leaves a clean tab usable. A failed Keep must
    // speak above the conflict, even after another look at the file.
    var operationError: String? {
        didSet { failedOperationDocument = nil }
    }
    private var failedOperationDocument: String?

    func openByHand(
        _ url: URL, in workspace: URL, trashing: Set<String>, turn: UUID?,
        reconcileReviews: (WorkspaceListing) -> Void
    ) throws -> String? {
        let publications = observe(in: workspace).publications
        let acquired = publications.watch(url)
        var opened: String?
        defer {
            if opened == nil, let acquired { publications.stopWatching(acquired) }
        }
        let snapshot: WorkspaceTextFileSnapshot
        do { snapshot = try WorkspaceTextFileStore.openableSnapshot(at: url, in: workspace) }
        catch {
            observations?.invalidateTurn()
            throw error
        }
        guard let path = WorkspaceTextFileStore.relativePath(of: snapshot.url, in: workspace) else { return nil }
        guard !trashing.contains(path) else {
            operationError = "\(snapshot.url.lastPathComponent) is being moved to the Trash."
            return nil
        }
        opened = open(snapshot, in: workspace, byHand: true, turn: turn, reconcileReviews: reconcileReviews)
        return opened
    }

    func open(
        _ snapshot: WorkspaceTextFileSnapshot, in workspace: URL, byHand: Bool, turn: UUID? = nil,
        reconcileReviews: (WorkspaceListing) -> Void
    ) -> String? {
        let listing = WorkspaceListing([snapshot], in: workspace, holding: all, byHand: byHand)
        guard let index = listing.files.first?.index else { return nil }
        // A look may have already observed a rewrite of the new file.
        // Completion of creation only selects that existing tab.
        if !byHand, index < all.count { return all[index].id }
        reconcileReviews(listing)
        let observer = observe(in: workspace)
        let document = listing.documents[index]
        if observer.position(at: snapshot.url) != nil
            || (observer.initialized && LampWritingWorkspaceLayout.isDocumentName(document.relativePath)) {
            observer.accept(document, text: snapshot.contents, generation: snapshot.generation, turn: turn)
        } else {
            observer.open(snapshot)
        }
        set(listing.documents)
        return all[index].id
    }

    /// The bar and the tab menu answer only the conflict visible at the
    /// click. A page read can itself be superseded by a pending read-back.
    /// Both must finish before either action takes the writer's current words.
    func answerConflict(
        _ id: String, _ answer: WorkspaceConflictAnswer, recovery: WorkspaceRecoveryFiles? = nil,
        afterPageText: @escaping (@escaping () -> Void) -> Void,
        afterReadBack: @escaping (@escaping () -> Void) -> Void,
        active: @escaping () -> Bool = { true },
        refresh: @escaping () -> Void,
        useFile: @escaping (String) -> Void,
        keepMine: @escaping (String, WorkspaceDocumentSave.Intent) -> Save?
    ) {
        guard let observer = observations,
              let shown = all.first(where: { $0.id == id }), shown.hasExternalConflict else { return }
        let history = observer.history
        func current() -> DevotionalWorkspaceEditorDocument? {
            guard active(), self.observations === observer, let now = self.all.first(where: { $0.id == id }),
                  now.hasExternalConflict, now.wasRemovedExternally == shown.wasRemovedExternally,
                  now.relativePath == shown.relativePath,
                  WorkspaceObservation.same(now.externalText, shown.externalText)
            else { return nil }
            guard !now.unreadable,
                  let live = try? WorkspaceTextFileStore.observeOpened(at: now.url, in: observer.workspace) else {
                observer.invalidateTurn()
                refresh()
                return nil
            }
            guard live.generation == observer.position(at: now.url)?.generation,
                  WorkspaceObservation.same(live.text, now.externalText) else {
                refresh()
                return nil
            }
            return now
        }
        func readPage(_ action: @escaping () -> Void) {
            afterPageText { afterReadBack(action) }
        }
        func stage(_ now: DevotionalWorkspaceEditorDocument) async {
            if answer == .keepMine, now.text.utf8.contains(0) {
                self.operationError = "Remove the null character (U+0000) before saving this file."
                self.failedOperationDocument = id
                return
            }
            let file = now.externalText ?? ""
            let before = answer == .useFile ? now.text : file
            let after = answer == .useFile ? file : now.text
            // Keep the discarded side independently until the answer
            // lands in history. If local storage fails, file it first.
            let copy = try? await recovery?.store(.init(
                kind: .recoveredTyping, documentPath: now.relativePath,
                beforeMarkdown: after, afterMarkdown: before
            ))
            if copy == nil {
                let recovered = WorkspaceHistoryWriter.Entry(
                    .init(kind: .recoveredTyping, before: after, after: before), path: now.relativePath
                )
                do { try await history.record([recovered]).value }
                catch {
                    self.operationError = "Couldn’t preserve the discarded version. " + error.localizedDescription
                    self.failedOperationDocument = id
                    return
                }
            }
            // Either write can take time. Only the exact version
            // just preserved may be discarded.
            readPage {
                guard let latest = current(), latest.text.utf8.elementsEqual(now.text.utf8) else { return }
                let entry: WorkspaceHistoryWriter.Entry
                switch answer {
                case .useFile:
                    useFile(id)
                    guard self.all.first(where: { $0.id == id })?.hasExternalConflict != true else { return }
                    entry = .init(.init(kind: .conflictAnswer, before: before, after: after), path: now.relativePath)
                case .keepMine:
                    guard let save = keepMine(id, .keepMine(shown.externalText)) else { return }
                    guard save.wrote else {
                        if let copy { try? FileManager.default.removeItem(at: copy) }
                        return
                    }
                    entry = .init(
                        .init(kind: .conflictAnswer, before: save.previous ?? "", after: save.text), path: now.relativePath
                    )
                }
                let task = history.record([entry])
                Task {
                    do {
                        try await task.value
                        if let copy { try? FileManager.default.removeItem(at: copy) }
                    } catch {
                        let directions: String
                        if copy != nil, let recovery {
                            directions = "Lamp saved a copy of the discarded version. " + recovery.recoveryDirections
                        } else {
                            directions = "The discarded version is in history as recovered typing."
                        }
                        self.operationError = "History couldn’t be updated. " + directions
                    }
                }
            }
        }
        Task {
            await history.wait()
            readPage {
                guard let now = current() else { return }
                Task { await stage(now) }
            }
        }
    }

    func acceptExternal(_ id: String) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        var next = all
        if next[index].wasRemovedExternally {
            next.remove(at: index)
        } else if let text = next[index].externalText {
            next[index].text = text
            next[index].persistedText = text
            next[index].externalText = nil
            next[index].errorMessage = nil
            // The text let go of is not one Undo away, to be saved over the
            // file it was let go for.
            next[index].arrivals += 1
            let caret = min(next[index].selection.location, (text as NSString).length)
            next[index].selection = NSRange(location: caret, length: 0)
        } else {
            return
        }
        if failedOperationDocument == id { operationError = nil }
        set(next)
    }

    func saveDirty(_ save: (String) -> Void) {
        for document in all where document.isDirty && !document.hasExternalConflict {
            save(document.id)
        }
    }

    /// The documents, watched: for the views that follow their text.
    private(set) var documents: [DevotionalWorkspaceEditorDocument] = []
    /// Raised by every change but the shown surface's typing.
    private(set) var hostRevision = 0
    /// The documents with text not yet saved, told only as that changes.
    private(set) var dirty: Set<String> = []
    /// The documents, not watched.
    @ObservationIgnored private(set) var all: [DevotionalWorkspaceEditorDocument] = []

    /// The documents as anything but a shown surface's typing leaves them.
    /// The same documents, by their bytes, change nothing and draw nothing.
    func set(_ new: [DevotionalWorkspaceEditorDocument]) {
        guard !Self.identical(all, new) else { return }
        if let observations {
            for document in all where document.isHandOpened
                && !LampWritingWorkspaceLayout.isDocumentName(document.relativePath)
                && !new.contains(where: { $0.id == document.id }) {
                observations.release(document.url)
            }
        }
        hostRevision += 1
        store(new)
    }

    /// Text the surface showing document `id` reported, which it holds
    /// already. It clears the document's error, as any edit does; an error
    /// is shown, so that draws the editor.
    func takeFromSurface(_ text: String, in id: String) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        var next = all
        next[index].text = text
        guard next[index].errorMessage == nil else {
            next[index].errorMessage = nil
            return set(next)
        }
        // This document's bytes alone: the others are as they were, and a
        // long one compared on each report would cost the key.
        guard !Self.identical(all[index], next[index]) else { return }
        store(next, changed: index)
    }

    /// Document `id` saved as `text`. Only its unsaved mark and the status
    /// bar say so, and they follow the documents themselves, so a save that
    /// settles nothing else draws nothing more; one that clears a conflict
    /// or an error draws the editor, which shows those.
    func takeSaved(_ text: String, in id: String) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        var next = all
        let settled = next[index].externalText == nil && !next[index].wasRemovedExternally
            && next[index].errorMessage == nil
        next[index].persistedText = text
        next[index].unreadable = false
        next[index].externalText = nil
        next[index].wasRemovedExternally = false
        next[index].errorMessage = nil
        guard settled else { return set(next) }
        guard !Self.identical(all[index], next[index]) else { return }
        store(next, changed: index)
    }

    struct Save {
        let text: String
        let previous: String?
        let wrote: Bool
        var outcome: LampDocumentSaveOutcome = .nothingToRecord
    }

    /// Close and Trash both wait for the page, then ask here. The save
    /// itself may discover a conflict or fail, leaving the tab in place.
    func indexReadyToLeave(_ id: String, save: () -> Void) -> Int? {
        guard let before = all.first(where: { $0.id == id }), !before.hasExternalConflict else { return nil }
        if before.isDirty { save() }
        guard let index = all.firstIndex(where: { $0.id == id }),
              !all[index].isDirty, !all[index].hasExternalConflict, all[index].errorMessage == nil
        else { return nil }
        return index
    }

    func save(
        _ document: DevotionalWorkspaceEditorDocument, in workspace: URL, closed: Bool,
        intent: WorkspaceDocumentSave.Intent = .edit, turn: UUID? = nil, savedBy saver: LampDocumentSaver? = nil,
        write: @MainActor (WorkspaceDocumentSave, URL, URL) throws -> WorkspaceTextFileStore.Save = {
            try $0.perform(at: $1, in: $2)
        }
    ) -> Save? {
        guard let index = all.firstIndex(where: { $0.id == document.id }) else { return nil }
        let before = all[index]
        guard let request = WorkspaceDocumentSave(intent, for: before, by: saver) else {
            if case .restore = intent {
                operationError = "The document changed. Save your edits or answer the conflict before restoring a version."
                failedOperationDocument = before.id
            }
            return nil
        }
        var next = all
        let result: WorkspaceTextFileStore.Save
        do {
            result = try write(request, before.url, workspace)
        } catch {
            observations?.invalidateTurn()
            let reason = request.text.utf8.contains(0)
                ? "Remove the null character (U+0000) before saving this file." : error.localizedDescription
            if request.kind != .userEdit {
                operationError = reason
                failedOperationDocument = before.id
            } else {
                if (try? WorkspaceTextFileStore.observeOpened(at: before.url, in: workspace)) == nil {
                    observations?.failed(before.url)
                    next[index].unreadable = true
                }
                next[index].errorMessage = reason
                set(next)
            }
            return nil
        }

        // Reserve all arrivals before the writer's operation and review carry.
        observations?.save(
            result.observed, publication: result.publication, document: before,
            turn: turn, restoring: request.kind == .restoration, answering: request.kind == .conflictAnswer
        )
        next[index].errorMessage = nil
        next[index].unreadable = false
        let saved: Save
        switch result.result {
        case .changed, .removed:
            // A clean restore has no typing to displace. Offer its proposal
            // against the version that refused it.
            if request.kind == .restoration { next[index].text = request.text }
            if case .changed(let other) = result.result {
                if request.kind != .userEdit { next[index].persistedText = other }
                next[index].externalText = other
                next[index].wasRemovedExternally = false
            } else {
                next[index].externalText = nil
                next[index].wasRemovedExternally = true
            }
            set(next)
            return nil
        case .alreadyCurrent(let observed):
            saved = Save(text: observed, previous: before.persistedText, wrote: false, outcome: result.outcome)
        case .saved(let previous):
            saved = Save(text: request.text, previous: previous, wrote: true, outcome: result.outcome)
        }
        if failedOperationDocument == before.id { operationError = nil }
        if closed || !before.text.utf8.elementsEqual(saved.text.utf8) {
            next[index].text = saved.text
            next[index].persistedText = saved.text
            next[index].externalText = nil
            next[index].wasRemovedExternally = false
            set(next)
        } else {
            takeSaved(saved.text, in: before.id)
        }
        return saved
    }

    /// The caret the Markdown view showing document `id` reported.
    func takeSelectionFromSurface(_ range: NSRange, in id: String) {
        guard let index = all.firstIndex(where: { $0.id == id }), all[index].selection != range else { return }
        var next = all
        next[index].selection = range
        store(next, changed: index)
    }

    /// A surface's binding to document `id`'s text: quiet while `isShown`,
    /// as `WritingProse.pageBinding` is, and otherwise taken as any other
    /// change, which draws the editor to hand it on.
    func surfaceTextBinding(_ id: String, isShown: @escaping () -> Bool) -> Binding<String> {
        Binding(
            get: { self.all.first { $0.id == id }?.text ?? "" },
            set: { text in
                guard let index = self.all.firstIndex(where: { $0.id == id }) else { return }
                if isShown() {
                    self.takeFromSurface(text, in: id)
                } else {
                    var next = self.all
                    next[index].text = text
                    next[index].errorMessage = nil
                    self.set(next)
                }
                self.keepTypedLate?(self.all[index])
            }
        )
    }

    /// The Markdown view's binding to document `id`'s selection, taken as
    /// its text is.
    func surfaceSelectionBinding(_ id: String, isShown: @escaping () -> Bool) -> Binding<NSRange> {
        Binding(
            get: { self.all.first { $0.id == id }?.selection ?? NSRange(location: 0, length: 0) },
            set: { range in
                if isShown() { return self.takeSelectionFromSurface(range, in: id) }
                guard let index = self.all.firstIndex(where: { $0.id == id }) else { return }
                var next = self.all
                next[index].selection = range
                self.set(next)
            }
        )
    }

    /// `changed`: the one document that differs, whose unsaved mark alone
    /// is worked out again; nil for any change.
    private func store(_ new: [DevotionalWorkspaceEditorDocument], changed: Int? = nil) {
        all = new
        documents = new
        var unsaved = dirty
        if let changed {
            if new[changed].isDirty { unsaved.insert(new[changed].id) } else { unsaved.remove(new[changed].id) }
        } else {
            unsaved = Set(new.filter(\.isDirty).map(\.id))
        }
        if dirty != unsaved { dirty = unsaved }
    }

    /// Equal, the texts by their bytes: a text composed another way is a
    /// change, as the editor's state took it.
    private static func identical(
        _ lhs: [DevotionalWorkspaceEditorDocument], _ rhs: [DevotionalWorkspaceEditorDocument]
    ) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { identical($0, $1) }
    }

    private static func identical(
        _ a: DevotionalWorkspaceEditorDocument, _ b: DevotionalWorkspaceEditorDocument
    ) -> Bool {
        func bytes(_ a: String?, _ b: String?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (a?, b?): return a.utf8.elementsEqual(b.utf8)
            default: return false
            }
        }
        return a == b && bytes(a.text, b.text) && bytes(a.persistedText, b.persistedText)
            && bytes(a.externalText, b.externalText)
    }
}

/// The visual page, made in a view of its own that follows the text it
/// shows while the Markdown view is shown in its place.
///
/// The Markdown view's typing goes in without drawing the editor
/// (`WritingProse`), and the page kept out of sight behind it must still be
/// given each key: a report it sends late, typed before the switch, is not
/// taken over text it has been given since (`TipTapEditorCoordinator`), and
/// a page left holding the older text would put it back over the Markdown
/// view's. So while it is out of sight this view watches the text, and each
/// change draws it alone, handing the page the text as the editor's drawing
/// did. Shown, it watches nothing: the page's own reports draw nothing.
struct WritingPageHost<Page: View>: View {
    let isShown: Bool
    /// Reads the text the page shows, watched.
    let follow: () -> Void
    @ViewBuilder let page: () -> Page

    var body: some View {
        let _ = isShown ? () : follow()
        page()
    }
}

/// What the assistant's pane is told the editor has open and selected,
/// held apart so the pane is drawn only when that changes
/// (`WritingFocusFollower`), not for each key.
@MainActor @Observable
final class WritingFocusFeed {
    var focus = WritingEditorFocus(
        documentPath: LampWritingWorkspace.draftFilename, documentName: "Main Prose", isVisual: true
    )
    /// The text selected in the visual editor, read from the page a moment
    /// after the selection settles, while the assistant is open to be told;
    /// and the document it was read in, nil for the writing itself.
    private(set) var visualSelection: (documentID: String?, text: String) = (nil, "")

    /// What is selected in the visual editor showing document
    /// `documentID`. Asked with the document's own path, it is that
    /// document's selection or none: a selection read in another document
    /// is never sent as if it were in this one.
    func visualSelectedText(in documentID: String?) -> String? {
        visualSelection.documentID == documentID ? visualSelection.text : nil
    }

    func setVisualSelection(_ text: String, in documentID: String?) {
        guard visualSelection.documentID != documentID || visualSelection.text != text else { return }
        visualSelection = (documentID, text)
    }
}

/// Works out what the editor has open and selected, in a view of its own,
/// and hands it to the assistant's pane only when it changes. In the
/// Markdown view it reads the selection, and the text only while something
/// is selected, so a key draws this and not the pane.
struct WritingFocusFollower: View {
    let focus: () -> WritingEditorFocus
    let feed: WritingFocusFeed

    var body: some View {
        let current = focus()
        Color.clear
            .onChange(of: current, initial: true) { _, now in
                if feed.focus != now { feed.focus = now }
            }
            .accessibilityHidden(true)
    }
}

/// Follows the documents' text for the editor, in a view of its own, and
/// saves a document 900 ms after the last change to it, so a report of the
/// typing in a document draws this and not the editor
/// (`WritingWorkspaceDocuments`).
private struct WorkspaceSaveFollower: View {
    let workspace: WritingWorkspaceDocuments
    let save: () -> Void

    var body: some View {
        let documents = workspace.documents
        Color.clear
            .task(id: WorkspaceEditTrigger(
                ids: documents.map(\.id),
                texts: documents.map(\.text),
                conflicts: documents.map(\.hasExternalConflict), unreadable: documents.map(\.unreadable)
            )) {
                guard workspace.all.contains(where: { $0.isDirty && !$0.hasExternalConflict }) else { return }
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                save()
            }
            .accessibilityHidden(true)
    }
}

/// A document's unsaved mark on its tab: its own view, so the report of the
/// typing in it draws the mark alone, and only as it comes and goes.
private struct CompanionUnsavedMark: View {
    let workspace: WritingWorkspaceDocuments
    let id: String

    var body: some View {
        if workspace.dirty.contains(id) { UnsavedMark() }
    }
}

/// What a save would persist, with the writing's text left out for a view
/// that reads it (`WritingProse`) to put in: the editor reads the other
/// fields in its `body`, as before, and hands them on.
struct WritingFieldsBesideText: Equatable {
    /// Where the text stands among the fields, in `editedFields` and in
    /// what was last saved.
    static let textIndex = 9
    let values: [String]

    func with(text: String) -> [String] {
        var all = values
        all[Self.textIndex] = text
        return all
    }
}

/// Follows the open document's text for the editor, in a view of its own,
/// so a surface's report draws this and not the editor (`WritingProse`,
/// `WritingWorkspaceDocuments`): the autosave starts again, the count is
/// taken once the text settles, and the review marks are told the text
/// moved.
private struct WritingTextFollower: View {
    let prose: WritingProse
    let workspace: WritingWorkspaceDocuments
    /// The document beside the writing that is open; nil for the writing's
    /// own, and the writing's is followed where the document is not found.
    let documentID: String?
    let fields: WritingFieldsBesideText
    let canSave: Bool
    let autosave: () async -> Void
    let count: () async -> Void
    let textChanged: (String) -> Void

    var body: some View {
        let open = documentID.flatMap { id in workspace.documents.first { $0.id == id }?.text } ?? prose.text
        Color.clear
            .task(id: AutosaveTrigger(fields: fields.with(text: prose.text), canSave: canSave)) { await autosave() }
            .task(id: open) { await count() }
            .onChange(of: open) { _, text in textChanged(text) }
            .accessibilityHidden(true)
    }
}

/// The unsaved mark on Main Prose's tab: its own view, so a save finishing
/// or the page's report of the typing draws only the mark
/// (`WritingEditorStatus`, `WritingProse`).
private struct ProseUnsavedMark: View {
    let status: WritingEditorStatus
    let prose: WritingProse
    let fields: WritingFieldsBesideText
    let hasLoaded: Bool

    var body: some View {
        if status.isDirty(fields.with(text: prose.text), hasLoaded: hasLoaded) { UnsavedMark() }
    }
}

/// A tab's mark for changes not yet saved.
private struct UnsavedMark: View {
    var body: some View {
        Circle()
            .fill(.secondary)
            .frame(width: 5, height: 5)
            .accessibilityLabel("Unsaved changes")
    }
}

/// The writing editor's status bar: the save, or the open file's state, and
/// the count. Its own view, so that what changes only here changes only
/// this (`WritingEditorStatus`).
private struct WritingEditorStatusBar: View {
    let status: WritingEditorStatus
    /// Read here rather than by the editor, so the page's report draws the
    /// status bar alone (`WritingProse`).
    let prose: WritingProse
    let fields: WritingFieldsBesideText
    let hasLoaded: Bool
    let hasSavableContent: Bool
    let isNewWriting: Bool
    let keepingFailed: String?
    let newerCopy: LampDevotional?
    let keptEdits: LampDevotional?
    /// Read here rather than by the editor, so the report of the typing in
    /// a document draws the status bar alone (`WritingWorkspaceDocuments`).
    let workspace: WritingWorkspaceDocuments
    let activeDocumentID: String?
    let workspaceDocumentError: String?
    let isEditingVisually: Bool
    let tryAgain: (LampDevotional) -> Void

    @Environment(\.openWindow) private var openWindow
    /// Whether the count, and the reading time with it, take in the
    /// headings and the footnotes under the prose (owner, 2026-11-28).
    @AppStorage(WordCountMenu.countsEverythingKey) private var countsEverything = true

    private var isDirty: Bool { status.isDirty(fields.with(text: prose.text), hasLoaded: hasLoaded) }

    private var activeDocument: DevotionalWorkspaceEditorDocument? {
        activeDocumentID.flatMap { id in workspace.documents.first { $0.id == id } }
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(activeSaveStateDescription)
                .foregroundStyle(activeSaveStateIsProblem ? AnyShapeStyle(.red) : AnyShapeStyle(Color.lampSecondaryText))

            if activeDocument == nil, keepingFailed != nil, let newer = newerCopy {
                Button("Try Again") { tryAgain(newer) }
                    .controlSize(.mini)
            } else if activeDocument == nil, let keptEdits, !isDirty {
                Button("Open Your Edits") {
                    if OpenWritingEditors.bringForward(keptEdits.id) { return }
                    openWindow(id: "devotional-editor", value: DevotionalEditorRequest(devotionalID: keptEdits.id))
                }
                .controlSize(.mini)
            }

            Spacer(minLength: 8)

            // Its own figure, beside the writing's: the writing's count and
            // its reading time stay what they are while text is selected.
            if let selectedWordCount = status.selectedWordCount, isEditingVisually {
                Text(selectedWordCount == 1 ? "1 selected" : "\(selectedWordCount.formatted()) selected")
                    .monospacedDigit()
                Text("·")
                    .foregroundStyle(.tertiary)
            }
            WordCountMenu(statistics: status.statistics)
            Text("·")
                .foregroundStyle(.tertiary)
            ReadingTimeMenu(statistics: status.statistics.counted(everything: countsEverything))
        }
        .modifier(WritingStatusLine())
    }

    private var activeSaveStateIsProblem: Bool {
        if let activeDocument {
            return activeDocument.errorMessage != nil || activeDocument.hasExternalConflict
        }
        if keepingFailed != nil { return true }
        if case .failed = status.saveState { return true }
        return false
    }

    private var saveStateDescription: String {
        if let keepingFailed {
            return "Not saved — a newer version arrived, and your edits couldn’t be kept: \(keepingFailed)"
        }
        if newerCopy != nil { return "A newer version arrived — keeping your edits…" }
        if let keptEdits, !isDirty {
            return "A newer version arrived from another device. Your edits are kept as “\(keptEdits.title)”."
        }
        if case .failed(let message) = status.saveState { return "Not saved — \(message)" }
        if status.saveState == .saving { return "Saving…" }
        if isDirty { return hasSavableContent ? "Unsaved changes" : "Add content to save" }
        if status.saveState == .saved { return "Saved" }
        return isNewWriting ? "Not saved yet" : "Up to date"
    }

    private var activeSaveStateDescription: String {
        if let workspaceDocumentError { return "Issue — \(workspaceDocumentError)" }
        guard let document = activeDocument else { return saveStateDescription }
        if document.hasExternalConflict {
            return WorkspaceConflictWording.of(removed: document.wasRemovedExternally).status
        }
        if let errorMessage = document.errorMessage {
            return errorMessage.hasPrefix("Saved,")
                ? errorMessage : "Issue — \(errorMessage)"
        }
        return document.isDirty ? "Unsaved changes" : "Up to date"
    }
}

private struct WritingStatusLine: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.subheadline)
            .foregroundStyle(Color.primary.opacity(0.72))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
    }
}

/// Which styles are on where the caret is, held apart from the editor's
/// state and read only by the format bar.
///
/// The caret moving into or out of a bold word, a link or a list changes
/// it, and a writer types across those boundaries all the time. As the
/// editor's state, each change drew the whole editor again for a button's
/// pressed look, and a key typed across a boundary waited behind that.
@MainActor @Observable
private final class TipTapSelectionHolder {
    var state = TipTapSelectionState()
}

/// Draws `content` as a view of its own, so the observable values it reads
/// are watched by this view alone, not by the view that made it: a change
/// to them draws only `content` again.
struct OwnObservationScope<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

/// The writing editor's poll of its workspace (`pollWorkspace`): a read
/// away from the main thread, for a hint, then a look here where the hint
/// says something might have changed.
@MainActor
final class WorkspacePoll {
    /// The poll is reading the disk now.
    private(set) var isReading = false

    /// One poll. `readAway` reads the workspace away from the main thread,
    /// and its read is only compared with `known` (`WorkspaceHint`), there
    /// too: where
    /// it might differ, and `mayLook` still holds, `look` is given a read
    /// made here by `readHere`, never the one made away, which something
    /// may have overtaken. Returns whether a look was made.
    @discardableResult
    func tick(
        known: WorkspaceKnown,
        readAway: @escaping @Sendable () -> WorkspaceRead,
        mayLook: () -> Bool,
        readHere: () -> WorkspaceRead,
        look: (WorkspaceRead) -> Void
    ) async -> Bool {
        guard !isReading else { return false }
        isReading = true
        // Compared away too: each file's text against the editor's.
        let mightDiffer = await Task.detached(priority: .userInitiated) {
            WorkspaceHint.mightDiffer(readAway(), from: known)
        }.value
        isReading = false
        guard mightDiffer, mayLook() else { return false }
        look(readHere())
        return true
    }
}

/// What the editor holds of its workspace's files, as a poll's read away
/// from the main thread is compared with it.
struct WorkspaceKnown: Sendable {
    /// One document as the editor holds it.
    struct Document {
        let id: String
        let persistedText: String
        /// It holds a file's text beside its own, as a conflict.
        let inConflict: Bool
        let removed: Bool
        /// Its tab is closed.
        let closed: Bool
        /// It shows an error.
        let failed: Bool
        var unreadable = false
    }

    let workspace: URL
    let available: Bool
    /// Each document whose file the editor holds as there, by its path in
    /// the workspace: the text it last knew the file to hold.
    let saved: [String: String]
    var generations: [String: UInt64] = [:]
    var unreadable: Set<Data> = []

    static func of(
        _ documents: [DevotionalWorkspaceEditorDocument], closed: Set<String>,
        in workspace: URL, available: Bool, initialized: Bool, trashing: Bool
    ) -> WorkspaceKnown? {
        of(documents.map {
            Document(
                id: $0.relativePath, persistedText: $0.persistedText, inConflict: $0.externalText != nil,
                removed: $0.wasRemovedExternally, closed: closed.contains($0.id),
                failed: $0.errorMessage != nil, unreadable: $0.unreadable
            )
        }, in: workspace, available: available, initialized: initialized, trashing: trashing)
    }

    /// What a read can be compared with, or nil where a look would act on
    /// more than the disk's difference from the documents, so only a look
    /// can tell what it would do: before the first look; while a file goes
    /// to the Trash; with a conflict held, which a look settles against the
    /// document's text as well as the disk; or with a removed document that
    /// a look would still change, letting a closed tab's go or clearing an
    /// error. Each of those is looked at every poll, as before.
    static func of(
        _ documents: [Document], in workspace: URL, available: Bool, initialized: Bool, trashing: Bool
    ) -> WorkspaceKnown? {
        guard initialized, !trashing else { return nil }
        var saved: [String: String] = [:]
        for document in documents {
            if document.unreadable { continue }
            if document.inConflict { return nil }
            if document.removed {
                if document.closed || document.failed { return nil }
                continue
            }
            saved[document.id] = document.persistedText
        }
        return WorkspaceKnown(workspace: workspace, available: available, saved: saved)
    }
}

/// Whether a read of the workspace might differ from what the editor holds.
enum WorkspaceHint {
    /// False only where a look at `read` would find nothing to do: the
    /// workspace there or not as the editor holds it, the files there
    /// exactly those it holds as there, each holding the text it last knew.
    /// Compared as a look compares them (`WorkspaceDiskChange`), so where
    /// this says nothing differs, a look would say so too. Anything it
    /// cannot tell, such as a listing that failed, might differ.
    nonisolated static func mightDiffer(_ read: WorkspaceRead, from known: WorkspaceKnown) -> Bool {
        guard Set(read.unreadable.map(LampDocumentPublication.route)) == known.unreadable,
              read.available == known.available, let companions = try? read.companions.get() else {
            return true
        }
        // The read already reconciled hand-opened routes with this listing.
        // A new spelling needs one look even when the words are unchanged.
        let files = companions + read.reopened
        guard files.count == known.saved.count else { return true }
        for (file, value) in read.omitted {
            guard value.text == nil, let path = LampPath.relativePath(of: file, under: known.workspace),
                  value.generation == known.generations[path] else { return true }
        }
        for file in files {
            guard let path = LampPath.relativePath(of: file.url, under: known.workspace),
                  let saved = known.saved[path], saved.utf8.elementsEqual(file.contents.utf8),
                  file.generation == known.generations[path, default: 0]
            else { return true }
        }
        return false
    }
}

/// What one look at a writing's workspace read of the disk: its companions,
/// and any file opened by hand that the listing leaves out.
struct WorkspaceRead: Sendable {
    let available: Bool
    let companions: Result<[WorkspaceTextFileSnapshot], any Error>
    /// Files recovered by individual reads outside the listing.
    let reopened: [WorkspaceTextFileSnapshot]
    /// A directory omission alone proves neither absence nor a generation.
    /// Retain successful observations separately from the editor's listing.
    let omitted: [URL: WorkspaceTextFileStore.Opened]
    let unreadable: Set<URL>
    var hadReadFailure = false

    nonisolated static func of(
        _ workspace: URL, handOpened: [(relativePath: String, url: URL)],
        observing known: [URL] = [],
        inspectedName: (String) -> Void = { _ in }
    ) -> WorkspaceRead {
        var directory: ObjCBool = false
        let available = FileManager.default.fileExists(atPath: workspace.path, isDirectory: &directory) && directory.boolValue
        var unreadable = Set<URL>()
        let companions = Result {
            try WorkspaceTextFileStore.snapshots(
                in: workspace, excludingFilenames: DevotionalAgentWorkspaceFiles.notCompanionFilenames,
                unreadable: { unreadable.insert($0) }
            )
        }
        let hadReadFailure = !unreadable.isEmpty
        let listed = WorkspaceListing.matches(
            handOpened.map(\.url), to: ((try? companions.get()) ?? []).map(\.url), in: workspace
        )
        let found = Set(listed.values)
        var omitted: [URL: WorkspaceTextFileStore.Opened] = [:]
        var reopened: [WorkspaceTextFileSnapshot] = []
        if !known.isEmpty, let snapshots = try? companions.get() {
            let matched = Set(WorkspaceListing.matches(known, to: snapshots.map(\.url), in: workspace).values)
            lazy var seen = Set((snapshots.map(\.url) + handOpened.map(\.url)).map(LampDocumentPublication.route))
            for (index, url) in known.enumerated() where !matched.contains(index) {
                guard seen.insert(LampDocumentPublication.route(url)).inserted else { continue }
                do {
                    let read = try WorkspaceTextFileStore.observeOpened(at: url, in: workspace)
                    if let text = read.text {
                        reopened.append(.init(url: url, contents: text, generation: read.generation))
                    } else {
                        omitted[url] = read
                    }
                    unreadable.remove(url)
                } catch { unreadable.insert(url) }
            }
        }
        for (index, file) in handOpened.enumerated() where !found.contains(index) {
            let read: WorkspaceTextFileStore.Opened
            do { read = try WorkspaceTextFileStore.observeOpened(at: file.url, in: workspace) }
            catch { unreadable.insert(file.url); continue }
            guard let text = read.text else {
                omitted[file.url] = read
                continue
            }
            let snapshot = WorkspaceTextFileSnapshot(url: file.url, contents: text, generation: read.generation)
            if let name = actualName(of: file.url, in: workspace) {
                inspectedName(name)
                if name != file.url.lastPathComponent {
                    let candidate = file.url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
                    if WorkspaceListing.matches([file.url], to: [candidate], in: workspace)[0] == 0 {
                        reopened.append(WorkspaceTextFileSnapshot(
                            url: candidate, contents: snapshot.contents, generation: snapshot.generation
                        ))
                        continue
                    }
                }
            }
            reopened.append(snapshot)
        }
        #if DEBUG || LAMP_MEASURE
        if Thread.isMainThread { MainActor.assumeIsolated { WritingOpenTally.current?.workspacesReadOnMain.append(workspace) } }
        WritingOpenTally.count(\.wholeFileReads, by: ((try? companions.get())?.count ?? 0) + reopened.count)
        #endif
        return WorkspaceRead(available: available, companions: companions, reopened: reopened, omitted: omitted,
                             unreadable: unreadable, hadReadFailure: hadReadFailure)
    }

    /// The old route can still open after a case change. Ask the kernel
    /// for that one entry, even when a conflict forces a main-thread look.
    private static func actualName(of url: URL, in workspace: URL) -> String? {
        guard let pathInWorkspace = LampPath.relativePath(of: url, under: workspace) else { return nil }
        // System paths above the workspace can include a link such as /var.
        let root = open(workspace.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { return nil }
        defer { close(root) }
        let fd = openat(root, pathInWorkspace, O_EVTONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &path) == 0 else { return nil }
        return (String(cString: path) as NSString).lastPathComponent
    }
}

/// The writing editor, given the library it edits in.
///
/// Only this watches the library. Every save of the open writing changes the
/// library's list of writings, as do sync and the reader; watched by the
/// editor itself, each of those drew all of it again, toolbar and details
/// pane included, and an autosave landing during typing held a key back by
/// a frame. Drawn again here, the editor is handed the same library and is
/// left as it was.
struct WritingEditor: View {
    let request: DevotionalEditorRequest
    @EnvironmentObject private var model: LibraryModel

    var body: some View {
        // Compared by what it is given: the editor's own state, at the
        // default compare, made it differ from itself each time.
        DevotionalEditorView(request: request, model: model).equatable()
    }
}

/// One value of the library's, read by a view of its own so that a change
/// to it draws only that view: for a view that holds the library without
/// watching it (`WritingEditor`).
struct LibraryReading<Value, Content: View>: View {
    @EnvironmentObject private var model: LibraryModel
    let value: KeyPath<LibraryModel, Value>
    @ViewBuilder let content: (Value) -> Content

    init(_ value: KeyPath<LibraryModel, Value>, @ViewBuilder content: @escaping (Value) -> Content) {
        self.value = value
        self.content = content
    }

    var body: some View {
        content(model[keyPath: value])
    }
}

/// Whether the writing editor's assistant pane is open, for a host that
/// makes room for it.
struct WritingAssistantOpenKey: PreferenceKey {
    static var defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension EnvironmentValues {
    @Entry var writingEditorDone: WritingEditorDone?
    /// When the in-place editor stage began, before mounting the page.
    @Entry var writingEditorStarted: ContinuousClock.Instant?
    /// The editor's least width: comfortable in a window of its own, none
    /// beside Writing's list, which gives way instead (`WritingPaneRoom`).
    @Entry var writingEditorMinimumWidth: CGFloat? = CGFloat(WritingPaneRoom.comfortableEditorWidth)
}

/// Said when a restore is in the writing but no save has recorded it: its
/// own modifier, since the editor's body is at the type checker's limit.
private struct RestoreNotRecordedAlert: ViewModifier {
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.alert("Put back, but not recorded yet", isPresented: $isPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The wording is back, but the writing hasn’t saved yet, so it isn’t recorded. Lamp will record it with the next save.")
        }
    }
}

/// A place a chat link led to in the body's Markdown view.
private struct BodyReveal {
    let documentID: String?
    let range: NSRange
}

/// A place a chat link asked for, held until its document's page is ready.
private struct PendingChatReveal {
    let documentID: String?
    let marked: String
}

/// Only the commit observer reads every stage. Each slot watches its
/// own flag so adding a row doesn't rebuild the rows above it or the
/// assistant alongside it.
@MainActor @Observable
private final class WritingMountProgress {
    var stage = WritingEditorMount.page {
        didSet {
            switch stage {
            case .page: break
            case .format: format = true
            case .status: status = true
            case .fields: fields = true
            case .metadata: metadata = true
            case .details: details = true
            }
        }
    }
    private(set) var format = false
    private(set) var status = false
    private(set) var fields = false
    private(set) var metadata = false
    private(set) var details = false
    @ObservationIgnored var assistantRequested = false

    func revealDetails() {
        fields = true
        metadata = true
        details = true
    }
}

/// A failed retry leaves only the native Markdown surface for that
/// document. A late ready callback cannot bring the failed page back.
@MainActor @Observable
final class WritingVisualPage {
    var coordinator: TipTapEditorCoordinator?
    // Handed to a newly made page only. Releasing the prepared text
    // after its hand-off has no effect on the page already showing it.
    @ObservationIgnored var opening: TipTapOpening?

    private(set) var finishedOpening = false
    private var failures: Set<String?> = []

    func failed(_ documentID: String?) -> Bool { failures.contains(documentID) }

    func loaded() { finishedOpening = true }

    func loadFailed(documentID: String? = nil) {
        failures.insert(documentID)
        finishedOpening = true
    }

    @MainActor @ViewBuilder
    func surfaces<Visual: View, Markdown: View>(
        hasLoaded: Bool, isMarkdown: Bool, documentID: String?, showsMarkdown: Bool,
        @ViewBuilder visual: () -> Visual, @ViewBuilder markdown: () -> Markdown
    ) -> some View {
        // A ready spare accepts its first document immediately. Mount
        // neither surface until the binding holds this writing, even if
        // that writing is an empty draft.
        if !hasLoaded {
            Color.clear
        } else if isMarkdown {
            // Keep Markdown in the same branch when a hidden page fails.
            ZStack {
                if !failed(documentID) { visual() }
                if showsMarkdown { markdown() }
            }
        } else {
            markdown()
        }
    }

    func unavailableReason(isMarkdown: Bool, documentID: String? = nil) -> String? {
        if failed(documentID) { return "The visual editor couldn't load this writing" }
        return isMarkdown ? nil : "Plain text files use the Markdown editor"
    }
}

/// The delay starts at the editor stage, including the cost of mounting
/// the editor. Only the overlay redraws when the delay expires.
struct WritingTextProgress: View {
    let start: ContinuousClock.Instant
    let ready: Bool
    @State private var elapsed: Duration = .zero
    private static let delay: Duration = .milliseconds(300)

    static func shows(elapsed: Duration, ready: Bool) -> Bool {
        !ready && elapsed >= delay
    }

    var body: some View {
        Color.clear
            .overlay {
                if Self.shows(elapsed: elapsed, ready: ready) {
                    ProgressView().controlSize(.small)
                }
            }
            .allowsHitTesting(false)
            .task(id: ready) {
                guard !ready else { return }
                do {
                    try await Task.sleep(until: start + Self.delay, clock: .continuous)
                    try Task.checkCancellation()
                    elapsed = .now - start
                } catch { return }
            }
    }
}
