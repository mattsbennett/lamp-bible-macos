import Foundation
import LampCore
import LampModuleKit
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif

/// One writing turn, the same wherever it is asked from: the writing's own
/// window, or a paired phone (`AgentRemoteHost`). How the writing's
/// workspace is made ready, what each message is sent with, and how what the
/// agent wrote reaches the writing — recorded in its history under the turn,
/// and marked for review where the writer keeps marks.
///
/// The window watches its workspace and takes the agent's draft in as it
/// lands. A turn nobody has a window open on is taken in by `collect`, which
/// asks the same reconciler the same question: a turn from the phone gets
/// the same history, the same undo and the same marks as one asked at the
/// Mac.
@MainActor
enum WritingChatTurns {
    /// What the check before an OpenCode writing turn found
    /// (`checkOpenCode`).
    enum OpenCodeCheck: Equatable {
        case clear
        /// Not started, and why. `paths`: settings of the writing's that
        /// Lamp didn't put there, for the person to look at. `code`: what a
        /// paired device is told (`LampAgentRemoteFailure`), chosen so a
        /// phone that doesn't know the case still says it rightly.
        case refused(String, paths: [String] = [], code: String = LampAgentRemoteFailure.needsSetup)
    }

    /// Checks a writing before an OpenCode turn (`decisions/0043`): an
    /// OpenCode writing chat starts only from Lamp's settings and the
    /// person's own (`~/.config/opencode`), never the writing's. OpenCode
    /// reads its project settings from the writing's folder and every folder
    /// above it, again at every request, and documents no way to be told not
    /// to; another provider's agent in the writing could have written them,
    /// and a setting is mostly a pointer (a plugin, an instruction file, a
    /// command), so no approval of its bytes binds what it runs. Lamp's own
    /// file is written again whole, then anything else OpenCode would read
    /// stops the turn, named. Nothing is asked and no answer is kept; the
    /// Terminal, which asks, is the way to use such settings.
    ///
    /// Clear, it is noted against the turns begun as it began, and the
    /// chat's send checks that nothing began since
    /// (`KeptAgentChats.takeOpenCodeCheck`).
    static func checkOpenCode(in workspace: URL) async -> OpenCodeCheck {
        // Counted before anything is looked at, so a turn begun while the
        // check runs makes it stale.
        let generation = KeptAgentChats.turnsBegun(in: workspace)
        // A Terminal's agent writes while it runs, and OpenCode rereads its
        // settings at every request.
        if AgentTerminalHolds.shared.hasTerminal(in: workspace) {
            return .refused(
                "OpenCode wasn’t started: a Terminal session is open in this writing on your Mac. End it there, then send again.",
                code: LampAgentRemoteFailure.terminalOpen
            )
        }
        // Nor while any chat's agent is at work in it, OpenCode's own turn
        // from another pane included: it could change what is checked here
        // and finish before the send looks.
        if KeptAgentChats.isRunning(in: workspace) {
            return .refused(
                "OpenCode wasn’t started: another chat is answering in this writing. Send it again when that has finished.",
                code: LampAgentRemoteFailure.busy
            )
        }
        // Before anything is written: a linked parent leading out of the
        // library would take the write with it.
        guard AgentTerminalLaunchCheck.isInsideLibrary(workspace) else {
            return .refused(
                Self.openCodeRefusal([.init(path: "..", fingerprint: "incomplete", detail: "")]),
                paths: [".."], code: LampAgentRemoteFailure.writingSettings
            )
        }
        let lampServer = mcpConfiguration(forWorkspace: workspace)
        if let lampServer {
            do {
                try await DevotionalAgentWorkspaceStore.restoreProviderFiles(in: workspace, configuration: lampServer, only: [.openCode])
            } catch {
                // The writing's folder, not the provider's setup: told so,
                // under a code whose words a phone shows.
                return .refused(
                    "Lamp didn’t start OpenCode: it couldn’t write its own settings into this writing on your Mac (\(error.localizedDescription)).",
                    code: LampAgentRemoteFailure.writingSettings
                )
            }
        }
        let scanned = await DevotionalAgentWorkspaceStore.openCodeScan(in: workspace, lampServer: lampServer)
        let above = await Task.detached(priority: .userInitiated) {
            AgentTerminalLaunchCheck.openCodeAncestorFindings(of: workspace)
        }.value
        let findings = scanned.findings.filter(AgentTerminalLaunchCheck.openCodeReads) + above
        guard findings.isEmpty else {
            return .refused(Self.openCodeRefusal(findings), paths: findings.map(\.path), code: LampAgentRemoteFailure.writingSettings)
        }
        KeptAgentChats.noteOpenCodeChecked(in: workspace, at: generation)
        return .clear
    }

    /// Why an OpenCode turn didn't start, naming what is in the way.
    nonisolated static func openCodeRefusal(_ findings: [AgentTerminalLaunchCheck.Finding]) -> String {
        let paths = Array(NSOrderedSet(array: findings.map(\.path))) as? [String] ?? findings.map(\.path)
        let named = paths.prefix(5).joined(separator: ", ") + (paths.count > 5 ? ", and \(paths.count - 5) more" : "")
        // A writing that resolves outside the library: what is above it
        // can't be bounded, and there is nothing to remove.
        if paths.contains("..") {
            return "OpenCode wasn’t started: this writing’s folder is reached through a link that leads outside Lamp’s library, so Lamp can’t check what OpenCode would read above it."
        }
        // The Terminal asks about what is in the writing, not above it.
        let above = paths.contains { $0.hasPrefix("../") }
        return "OpenCode wasn’t started: this writing holds settings for OpenCode that Lamp didn’t put there (\(named)). "
            + "OpenCode chats start from Lamp’s settings and your own in ~/.config/opencode. "
            + (above
                ? "Remove these: those above the writing are in Lamp’s library folder, where only Lamp’s files belong."
                : "Remove these from the writing’s folder, or use the Terminal, which asks about them.")
    }

    /// The writing's workspace, set up for an agent and holding the writing
    /// as it is now: its draft, its brief, and the helper that gives the
    /// agent Lamp's modules under the library's policy, which `libraryModel`
    /// writes first. Where it cannot (a failed write, or modules not yet
    /// read), this throws rather than start a helper on an older file
    /// (record 0110).
    ///
    /// On `WritingWorkspaceFiles`, which owns every writer of these files,
    /// so this cannot overlap a skill edit, a context write or a second
    /// pane's preparation. It writes the helper's configuration,
    /// the skills and the instructions — 25 to 33 ms on a fresh workspace,
    /// measured in Debug — and none of that is safe to interleave: the
    /// skills catalogue is copied, and the instructions and provider
    /// configurations are rewritten whole.
    @WritingWorkspaceFiles
    static func prepare(
        writingID: String,
        draft: String,
        context: String,
        libraryModel: LibraryModel,
        bundledModulesArchiveURL: URL?
    ) async throws -> URL {
        let policyURL = try await libraryModel.publishAgentAccessPolicy()
        return try prepareNow(
            writingID: writingID, draft: draft, context: context,
            libraryRootURL: await libraryModel.library.rootURL, policyURL: policyURL,
            bundledModulesArchiveURL: bundledModulesArchiveURL
        )
    }

    @WritingWorkspaceFiles
    private static func prepareNow(
        writingID: String,
        draft: String,
        context: String,
        libraryRootURL: URL,
        policyURL: URL,
        bundledModulesArchiveURL: URL?
    ) throws -> URL {
        guard let helperExecutableURL = AgentModuleAccessPreferences.mcpHelperExecutableURL else {
            throw CocoaError(.fileNoSuchFile, userInfo: [
                NSLocalizedDescriptionKey: "The bundled Lamp module helper is unavailable.",
            ])
        }
        let mcpConfiguration = LampAgentMCPConfiguration(
            helperExecutableURL: helperExecutableURL,
            libraryRootURL: libraryRootURL,
            bundledModulesArchiveURL: bundledModulesArchiveURL,
            policyURL: policyURL,
            // So the agent can read what changed in the writing rather than
            // keeping copies of `draft.md` to compare for itself. The path
            // is derived the same way `prepare` derives it, below.
            workspaceURL: DevotionalAgentWorkspaceStore.workspaceURL(
                libraryRootURL: libraryRootURL,
                devotionalID: writingID
            )
        )
        let workspace = try DevotionalAgentWorkspaceStore.prepare(
            libraryRootURL: libraryRootURL,
            devotionalID: writingID,
            initialDraft: draft,
            contextDocument: context,
            mcpConfiguration: mcpConfiguration
        )
        try DevotionalAgentWorkspaceStore.writeContext(context, to: workspace)
        return workspace
    }

    /// Lamp's server for the writing whose workspace is `workspace`, made as
    /// `prepare` makes it, from what Lamp knows: the helper in the app, the
    /// library the workspace sits in (`<library>/AgentWorkspaces/Writing/…`,
    /// as `LampWritingWorkspace.root` places it), its access policy and the
    /// bundled modules. Nil for a folder that is not a writing's workspace.
    static func mcpConfiguration(
        forWorkspace workspace: URL,
        helperExecutableURL: URL? = AgentModuleAccessPreferences.mcpHelperExecutableURL
    ) -> LampAgentMCPConfiguration? {
        let writing = workspace.deletingLastPathComponent()
        let workspaces = writing.deletingLastPathComponent()
        guard writing.lastPathComponent == "Writing", workspaces.lastPathComponent == "AgentWorkspaces",
              let helperExecutableURL
        else { return nil }
        let libraryRootURL = workspaces.deletingLastPathComponent()
        return LampAgentMCPConfiguration(
            helperExecutableURL: helperExecutableURL,
            libraryRootURL: libraryRootURL,
            bundledModulesArchiveURL: LampBundledModules.archiveURL,
            policyURL: AgentModuleAccessPreferences.accessPolicyURL(libraryRootURL: libraryRootURL),
            workspaceURL: workspace
        )
    }

    /// The chat on a writing's workspace: the same model its window shows,
    /// if one is open.
    static func model(provider: AIProviderCLI, workspace: URL) -> NativeAgentChatModel {
        KeptAgentChats.model(provider: provider, workspace: workspace, mode: .writing)
    }

    /// The reconciler for a writing's workspace, marking what it takes in
    /// where the writer keeps marks.
    static func reconciler(writingID: String, workspace: URL, libraryModel: LibraryModel) -> DevotionalAgentDraftReconciler {
        DevotionalAgentDraftReconciler(
            workspace: workspace,
            writingID: writingID,
            applicationSupportURL: libraryModel.agentApplicationSupportURL
        )
    }

    /// Makes the marks a pass asked for, where the writer keeps marks.
    static func reviewChanges(writingID: String, libraryRootURL: URL) -> WritingReviewChanges {
        WritingReviewChanges(
            writingID: writingID, store: WritingReviewMarks.store(libraryRootURL: libraryRootURL)
        )
    }

    // MARK: - What a message is sent with

    /// A message as the provider is sent it: what the editor had open and
    /// selected, what of the writing is still marked for the writer to read,
    /// and the message.
    ///
    /// The marks are said so the agent can leave alone what the writer has
    /// already read: a change there is marked again, and read again. `note`
    /// is `reviewNote`, nil only while marks are off.
    static func prompt(for message: String, focus: WritingEditorFocus, note: String?) -> String {
        guard let note else { return focus.prompt(for: message) }
        return "\(focus.contextText)\n\n\(note)\n\nThe user's message:\n\(message)"
    }

    nonisolated static let reviewPassageLimit = 20
    nonisolated static let reviewPassageCharacters = 160

    /// Said while marks are on but what is marked is not known: before the
    /// marks file is first read, or when it cannot be. Never nothing, which
    /// the agent is told means marks are off.
    nonisolated static let unreadReviewNote = """
        The writer reads through each change you make and clears it, but Lamp has not been able to \
        read which passages are still marked: change only what the message asks for, and leave the \
        rest as it is.
        """

    /// What the agent is told of the marks in `writing`, the draft it will
    /// read: nil while marks are off, `unreadReviewNote` for a review that
    /// could not be read. The stored marks are carried into `writing` from
    /// the texts this Mac has seen (`WritingReviewTexts`), as the editor
    /// draws them, so a mark typed into since the last save is still said.
    /// Compares whole drafts, so it is for off the main actor.
    nonisolated static func reviewNote(
        _ review: LampWritingReview?, marksAreOn: Bool, in writing: String, known: [String]
    ) -> String? {
        guard marksAreOn else { return nil }
        guard let review else { return unreadReviewNote }
        let live = review.carryingToText(writing, from: known)
        return reviewNote(
            ranges: live.highlightedRanges(in: writing), in: writing,
            restorations: live.restorations
        )
    }

    /// The note from what is marked in `writing`, as the editor draws it:
    /// said only where there are marks, at most `reviewPassageLimit` of
    /// them, each shortened, since the agent can read the whole file.
    nonisolated static func reviewNote(
        ranges: [NSRange], in writing: String,
        restorations: [LampWritingReview.Restoration] = []
    ) -> String {
        let source = writing as NSString
        let passages = ranges.filter { $0.length > 0 }
        let removals = ranges.count - passages.count
        guard !passages.isEmpty || removals > 0 else {
            return [
                """
                The writer reads through each change you make and clears it. Everything in the \
                writing has been read and cleared: change only what the message asks for, and \
                leave the rest as it is.
                """,
                restorationLines(restorations),
            ].compactMap { $0 }.joined(separator: "\n")
        }
        var lines = [
            "The writer reads through each change you make and clears it. These passages of the writing are still marked as not yet read:",
        ]
        for range in passages.prefix(reviewPassageLimit) {
            let text = source.substring(with: range).replacingOccurrences(of: "\n", with: " ")
            let shown = text.count > reviewPassageCharacters
                ? String(text.prefix(reviewPassageCharacters)) + "…"
                : text
            lines.append("- \"\(shown)\"")
        }
        if passages.count > reviewPassageLimit {
            lines.append("- and \(passages.count - reviewPassageLimit) more")
        }
        if removals > 0 {
            lines.append("- and \(removals) place\(removals == 1 ? "" : "s") where words were taken out")
        }
        lines.append(
            "Everything else has been read and cleared: change it only where the message asks you to, since anything you change there is marked for the writer to read again."
        )
        if let restored = restorationLines(restorations) { lines.append(restored) }
        return lines.joined(separator: "\n")
    }

    /// What the agent is told of the marks in the documents beside the
    /// writing, each named.
    ///
    /// Without this an agent is told of the prose's marks alone and reads
    /// the rest as cleared, so it rewrites passages the writer has not
    /// looked at yet — and anything it is told without a name it takes
    /// for the writing's own, which is worse than silence: it would look
    /// for those words in the draft and not find them.
    ///
    /// Each document is its own record, read and carried as the prose's
    /// is. Nil where no document has a mark, so nothing is said of a
    /// writing whose documents are all clear.
    nonisolated static func documentReviewNotes(
        _ documents: [(name: String, review: LampWritingReview, text: String, known: [String])]
    ) -> String? {
        var lines: [String] = []
        for document in documents.sorted(by: { $0.name < $1.name }) {
            let live = document.review.carryingToText(document.text, from: document.known)
            let ranges = live.highlightedRanges(in: document.text)
            guard !ranges.isEmpty else { continue }
            let source = document.text as NSString
            let passages = ranges.filter { $0.length > 0 }
            let removals = ranges.count - passages.count
            lines.append("In \(document.name), these are still marked as not yet read:")
            for range in passages.prefix(reviewPassageLimit) {
                let text = source.substring(with: range).replacingOccurrences(of: "\n", with: " ")
                let shown = text.count > reviewPassageCharacters
                    ? String(text.prefix(reviewPassageCharacters)) + "…"
                    : text
                lines.append("- \"\(shown)\"")
            }
            if passages.count > reviewPassageLimit {
                lines.append("- and \(passages.count - reviewPassageLimit) more")
            }
            if removals > 0 {
                lines.append("- and \(removals) place\(removals == 1 ? "" : "s") where words were taken out")
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    nonisolated static let restorationLimit = 10

    /// What the writer has lately put back, which nothing else here says.
    ///
    /// A mark says what the assistant changed and has not been read. A
    /// change the writer put back leaves no mark at all — the passage is
    /// theirs again, read — so without this the assistant would make the
    /// same change next turn, and mark it again, as often as the writer
    /// undid it. Nil where there is nothing to say.
    nonisolated static func restorationLines(
        _ restorations: [LampWritingReview.Restoration]
    ) -> String? {
        // Only while it is news. A restore is told so the assistant does
        // not make the same change again on the turns just after it; an
        // old one says nothing about this turn, and a record that reached
        // this device late should not reopen it.
        let since = Date().addingTimeInterval(-LampWritingReview.restorationWindow)
        let recent = restorations.filter { $0.restoredAt >= since }
            .sorted { $0.restoredAt > $1.restoredAt }
        guard !recent.isEmpty else { return nil }
        var lines = [
            "The writer has put their own wording back where you had changed these, so leave them as they stand unless the message asks for them:",
        ]
        for restoration in recent.prefix(restorationLimit) {
            let back = shortened(restoration.restored)
            let gone = shortened(restoration.discarded)
            if back.isEmpty {
                lines.append("- took out \"\(gone)\", which you had put in")
            } else if gone.isEmpty {
                lines.append("- put \"\(back)\" back, which you had taken out")
            } else {
                lines.append("- \"\(back)\" again, in place of your \"\(gone)\"")
            }
        }
        if recent.count > restorationLimit {
            lines.append("- and \(recent.count - restorationLimit) more")
        }
        return lines.joined(separator: "\n")
    }

    private nonisolated static func shortened(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > reviewPassageCharacters else { return flat }
        return String(flat.prefix(reviewPassageCharacters)) + "…"
    }

    // MARK: - Taking a turn in

    // MARK: - Whether a window has the writing

    /// The writings a window is open on, and how many.
    private static var watchers: [String: Int] = [:]

    /// Says a window is open on the writing, for as long as the watch lasts.
    ///
    /// A window keeps its draft level with the editor's live text, which the
    /// library holds only once the autosave lands, a second and a half
    /// later. Run against the library's copy meanwhile, `begin` would put
    /// the older text back into the draft and the window would take it,
    /// losing what was just typed; `collect` would read the window's typing
    /// as the writing moving and file the agent's work away. The window's
    /// own preparation and poll do this work against its live text, so
    /// while one is open both leave it to the window.
    ///
    /// `editor` is the token of the claim of the editor whose window it is.
    static func watch(writingID: String, editor: UUID?) -> WritingWatch {
        watchers[writingID, default: 0] += 1
        return WritingWatch(writingID: writingID, editor: editor)
    }

    static func isWatched(_ writingID: String) -> Bool {
        (watchers[writingID] ?? 0) > 0
    }

    /// The copy each open editor holds of each writing, one hold per editor.
    private static var holds: [ObjectIdentifier: (writingID: String, revision: Date, digest: String?)] = [:]

    /// Said by an editor for as long as it holds a copy of a writing, and
    /// said again after each save: the copy's `lastModified`, and its
    /// digest (`LampAgentRemoteWritingRevision.digest(of:)`).
    ///
    /// `store` is how an open editor answers whether what it has is stored
    /// (`stored(_:within:)`), reading its page and saving; nil for an editor
    /// on its way out, which has nothing more to save than its leaving
    /// saves are saving.
    ///
    /// `editor` is the token of the claim of the editor whose hold it is.
    static func hold(
        _ writingID: String, revision: Date, digest: String?, editor: UUID? = nil,
        store: (@MainActor () async -> WritingStored)? = nil
    ) -> WritingHold {
        let hold = WritingHold()
        hold.use = WritingActivity([writingID], editor: editor)
        holds[ObjectIdentifier(hold)] = (writingID, revision, digest)
        holders[ObjectIdentifier(hold)] = hold
        if let store { answerers[ObjectIdentifier(hold)] = store }
        return hold
    }

    /// Each hold, until it is given up, so what a leaving editor left
    /// unstored can be read once it is.
    private static var holders: [ObjectIdentifier: WritingHold] = [:]

    /// How each open editor's hold answers `stored(_:within:)`.
    private static var answerers: [ObjectIdentifier: @MainActor () async -> WritingStored] = [:]

    fileprivate static func leave(_ hold: WritingHold) {
        answerers[ObjectIdentifier(hold)] = nil
    }

    /// Whether the stored writing holds what its editors have of it: for
    /// Share and Export, which read the stored writing. An editor open on it,
    /// in any window, reads its page and saves, and says; one on its way
    /// out is waited for until its leaving saves are done. With none, it is.
    /// Past `within`, `.stillSaving`, and a later answer is not taken.
    static func stored(_ writingID: String, within: Duration = .seconds(10)) async -> WritingStored {
        await askStored(writingID).answer(within: within)
    }

    /// The editors of the writing as they are now, to be asked
    /// (`StoredAsk.answer`): those open, and those on their way out.
    static func askStored(_ writingID: String) -> StoredAsk {
        let key = LampExactID(writingID)
        let matching = holds.filter { LampExactID($0.value.writingID) == key }.map(\.key)
        return StoredAsk(
            open: matching.compactMap { id in
                guard let ask = answerers[id], let hold = holders[id] else { return nil }
                return (hold, ask)
            },
            leaving: matching.filter { answerers[$0] == nil }.compactMap { holders[$0] }
        )
    }

    @MainActor struct StoredAsk {
        let open: [(hold: WritingHold, ask: @MainActor () async -> WritingStored)]
        let leaving: [WritingHold]

        /// The open editors asked in turn, then the leaving ones waited
        /// for. Past `within`, `.stillSaving`, and a later answer is not
        /// taken.
        func answer(within: Duration) async -> WritingStored {
            let deadline = ContinuousClock.now + within
            // An editor that starts leaving while it answers is waited for
            // too: its way out's saves come after its answer.
            var leaving = leaving
            for (hold, ask) in open {
                let answer = AnswerBox()
                Task { @MainActor in answer.value = await ask() }
                while answer.value == nil {
                    guard ContinuousClock.now < deadline else { return .stillSaving }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                // Leaving as it answered: its way out's saves are the last
                // word, a refusal of its own included.
                if hold.hasLeft {
                    leaving.append(hold)
                    continue
                }
                if let value = answer.value, value != .stored { return value }
            }
            while leaving.contains(where: { !$0.isReleased }) {
                guard ContinuousClock.now < deadline else { return .stillSaving }
                try? await Task.sleep(for: .milliseconds(20))
            }
            // Its last save failed, or a newer copy took its edits: what is
            // stored is not what it had.
            return leaving.lazy.compactMap(\.leftUnstored).first ?? .stored
        }
    }

    fileprivate final class AnswerBox {
        var value: WritingStored?
    }

    fileprivate static func update(_ hold: WritingHold, revision: Date, digest: String?) {
        guard let held = holds[ObjectIdentifier(hold)] else { return }
        holds[ObjectIdentifier(hold)] = (held.writingID, revision, digest)
    }

    fileprivate static func release(_ hold: WritingHold) {
        answerers[ObjectIdentifier(hold)] = nil
        holders[ObjectIdentifier(hold)] = nil
        guard let held = holds.removeValue(forKey: ObjectIdentifier(hold)) else { return }
        if !isHeld(held.writingID),
           let waiting = releaseWaiters.removeValue(forKey: LampExactID(held.writingID)) {
            for continuation in waiting.values { continuation.resume() }
        }
        mayOpen(held.writingID)
    }

    private static var releaseWaiters: [LampExactID: [UUID: CheckedContinuation<Void, Never>]] = [:]

    /// Registration and the last release run on the same actor. Cancellation
    /// races release only for removal, and only the remover can resume.
    static func waitUntilReleased(_ writingID: String) async {
        let key = LampExactID(writingID)
        let token = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, isHeld(writingID) else { return continuation.resume() }
                releaseWaiters[key, default: [:]][token] = continuation
            }
        } onCancel: {
            Task { @MainActor in
                guard let waiter = releaseWaiters[key]?.removeValue(forKey: token) else { return }
                if releaseWaiters[key]?.isEmpty == true { releaseWaiters[key] = nil }
                waiter.resume()
            }
        }
    }

    #if DEBUG || LAMP_MEASURE
    static func waitingToOpen(_ writingID: String) -> Int {
        releaseWaiters[LampExactID(writingID)]?.count ?? 0
    }
    #endif

    /// Posted, with a writing's id, as something that kept it from opening
    /// in an editor ends: an editor letting it go, its last save landing, a
    /// bar lifting. A pane waiting on it looks again (`WritingPaneChoice`).
    static let mayOpenNotification = Notification.Name("LampWritingMayOpen")

    static func mayOpen(_ writingID: String) {
        NotificationCenter.default.post(name: mayOpenNotification, object: writingID)
    }

    /// Whether an editor holds a copy of the writing, by its exact id:
    /// open on it, or still saving on its way out.
    static func isHeld(_ writingID: String) -> Bool {
        let key = LampExactID(writingID)
        return holds.values.contains { LampExactID($0.writingID) == key }
    }

    /// Writings no editor may open, by exact id, each barred as many times
    /// as asked: an import's undo bars its writings while it runs, and a
    /// Delete its writing, so an editor opened meanwhile cannot hold what
    /// they weigh or delete.
    private static var barred: [LampExactID: Int] = [:]

    static func bar(_ writingIDs: some Sequence<String>) {
        for id in writingIDs { barred[LampExactID(id), default: 0] += 1 }
    }

    static func lift(_ writingIDs: some Sequence<String>) {
        for id in writingIDs {
            let key = LampExactID(id)
            barred[key] = (barred[key] ?? 1) > 1 ? barred[key]! - 1 : nil
            if barred[key] == nil { mayOpen(id) }
        }
    }

    static var barredWritingIDs: Set<String> { Set(barred.keys.map(\.string)) }

    static func isBarred(_ writingID: String) -> Bool {
        barred[LampExactID(writingID)] != nil
    }

    /// The oldest copy of a writing any open editor holds, or nil where none
    /// does. A turn asked on a newer copy than this would have the agent edit
    /// an older draft, which that editor then saves over the newer. Stored
    /// dates are whole seconds, while a save says its own to the fraction, so
    /// compare to the second, and by digest where the seconds agree.
    static func watched(_ writingID: String) -> (revision: Date, digest: String?)? {
        holds.values.filter { $0.writingID == writingID }
            .min { $0.revision < $1.revision }
            .map { ($0.revision, $0.digest) }
    }

    /// Every copy of a writing the open editors hold, one for each. Two
    /// editors can hold different bodies dated the same second, and no one
    /// date stands for both: a turn is to be checked against each.
    static func watchedCopies(_ writingID: String) -> [(revision: Date, digest: String?)] {
        holds.values.filter { $0.writingID == writingID }
            .map { ($0.revision, $0.digest) }
            .sorted { $0.revision < $1.revision }
    }

    /// The oldest revision any open editor holds of a writing.
    static func watchedRevision(_ writingID: String) -> Date? {
        watched(writingID)?.revision
    }

    fileprivate static func unwatch(_ writingID: String) {
        guard let count = watchers[writingID] else { return }
        watchers[writingID] = count > 1 ? count - 1 : nil
    }

    /// Brings the writing's draft level with the writing before a turn no
    /// window is watching, as a window does when it opens: the writing may
    /// have moved since — edited on the phone and synced here — and an agent
    /// given the older draft would edit what is no longer there. Call it
    /// after `prepare` and before sending.
    ///
    /// What a run that outlived its window left in the draft is taken in
    /// here too, under `turnID`, and saved as the writing.
    @discardableResult
    static func begin(
        writingID: String, turnID: UUID?, libraryModel: LibraryModel
    ) async throws -> DevotionalAgentDraftReconciler.Outcome {
        guard !isWatched(writingID) else { return .unchanged }
        let (writing, workspace, root) = try await located(writingID, in: libraryModel)
        // Opened while the copy was being read.
        guard !isWatched(writingID) else { return .unchanged }
        taken[LampExactID(writingID)] = nil
        let pass = try await reconciler(writingID: writingID, workspace: workspace, libraryModel: libraryModel)
            .prepare(writing: writing.displayMarkdown, turnID: turnID)
        return try await store(
            pass, over: writing, after: nil, turnID: turnID, workspace: workspace, root: root, in: libraryModel
        )
    }

    /// What the last write taken in with no window open was stored as.
    private struct Taken {
        let draft: String
        /// The stored copy as it was read back: storing trims the field.
        let stored: LampDevotional
        /// The field it was stored over, without the notes it wrote.
        let footnotes: String
    }

    /// By writing, until its next turn begins. Not kept past a quit, which
    /// ends the turn too.
    private static var taken: [LampExactID: Taken] = [:]

    #if DEBUG
    /// Waited for once a draft is taken and before it is saved.
    static var testWillStore: (() async throws -> Void)?
    #endif

    /// Takes in what a turn wrote to the writing's draft when no window is
    /// watching it, and saves it as the writing: recorded in the history
    /// under `turnID`, and marked for review where the writer keeps marks.
    ///
    /// The same reconciler a window asks, so a window opened on the writing
    /// meanwhile finds the work already accounted for, and one already open
    /// takes the text up rather than recording it a second time.
    ///
    /// Only the agent's own writing is saved. A window's `.adopt` — the
    /// draft and its mark agree, the writing does not — means another
    /// window wrote it, whose own save will follow; here, with none, it is
    /// as likely the writing moved under a draft nobody touched, by an edit
    /// synced in from the phone, and saving the draft would put that edit
    /// back. So it is left, and the next `begin` levels the draft instead.
    /// Where the writing moved and the agent wrote too, the writer's words
    /// stay and the agent's draft goes to the history, as it does in a
    /// window when both sides moved.
    ///
    /// Storing a write can move its notes to the Footnotes field, and the
    /// writing then differs from the draft with nobody having edited it. So
    /// where it is still byte for byte what the last write was stored as, and
    /// the draft has been levelled with nothing since, the next is taken too,
    /// over the field that one was stored over: a note the agent has since
    /// reworded takes the place of its own first wording, as in a window,
    /// which holds on to the field it opened with.
    @discardableResult
    static func collect(
        writingID: String, turnID: UUID?, libraryModel: LibraryModel
    ) async throws -> DevotionalAgentDraftReconciler.Outcome {
        guard !isWatched(writingID) else { return .unchanged }
        let (writing, workspace, root) = try await located(writingID, in: libraryModel)
        // Opened while the copy was being read.
        guard !isWatched(writingID) else { return .unchanged }
        let remembered = taken[LampExactID(writingID)].flatMap { $0.stored.hasBody(of: writing) ? $0 : nil }
        let (pass, wasStoredFrom) = try await reconciler(
            writingID: writingID, workspace: workspace, libraryModel: libraryModel
        ).reconcileUnwatched(writing: writing.displayMarkdown, storedFrom: remembered?.draft, turnID: turnID)
        // A window opened in between levels the draft with the writing, and
        // the notes in the field are no longer the draft's to write again.
        return try await store(
            pass, over: writing, after: wasStoredFrom ? remembered : nil,
            turnID: turnID, workspace: workspace, root: root, in: libraryModel
        )
    }

    /// The stored copy, not the list's: a pass writes what another device
    /// edited to the database, and the list is read again only when the
    /// whole pass is over. An edit judged by the list would not be seen.
    /// The list's copy where none is stored, whose save then says so.
    private static func located(
        _ writingID: String, in libraryModel: LibraryModel
    ) async throws -> (LampDevotional, URL, URL) {
        let root = libraryModel.library.rootURL
        guard let writing = try await libraryModel.library.heldWriting(id: writingID)
            ?? libraryModel.devotionals.first(where: { LampExactID.same($0.id, writingID) })
        else { throw notOnThisMac }
        return (writing, DevotionalAgentWorkspaceStore.workspaceURL(libraryRootURL: root, devotionalID: writingID), root)
    }

    private static var notOnThisMac: CocoaError {
        CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "That writing isn't on this Mac."])
    }

    /// Saves the draft a pass took as the writing, over the copy the pass
    /// was given, and remembers what it was stored as. `last` is the write
    /// that copy was stored from, where it is known.
    private static func store(
        _ pass: DevotionalAgentDraftReconciler.Pass<DevotionalAgentDraftReconciler.Outcome>,
        over writing: LampDevotional, after last: Taken?,
        turnID: UUID?, workspace: URL, root: URL, in libraryModel: LibraryModel
    ) async throws -> DevotionalAgentDraftReconciler.Outcome {
        let id = writing.id
        // The marks, then the save, with nothing awaited between them: a
        // save reserved after them saved the draft's text and runs after,
        // and one reserved before saved what came before it. See
        // `DevotionalAgentDraftReconciler.ReviewChange`.
        reviewChanges(writingID: id, libraryRootURL: root).make(pass.reviewChanges)
        // After a write whose notes moved, a draft that reads as the writing
        // does has had those notes taken out, and the field still holds them.
        guard case .take(let draft) = pass.outcome, last != nil || draft != writing.displayMarkdown else {
            return pass.outcome
        }
        let footnotes = last?.footnotes ?? writing.footnotes ?? ""
        let body = try await storedBody(
            markdown: draft, footnotes: footnotes, originalJSON: writing.contentJSON,
            originalPlainContent: writing.content, bodyChanged: true
        )
        #if DEBUG
        try await testWillStore?()
        #endif
        // Its marks are anchored in the draft, so they are carried from it.
        // Over the copy it was judged against, so long as one is stored: a
        // writing deleted while the turn ran is not brought back by its draft.
        var judged = writing
        while true {
            switch try await libraryModel.savePersonalDevotional(
                judged.replacingBody(body), reviewTexts: [draft], overCopySavedAt: judged.lastModified
            ) {
            case .saved(let stored):
                taken[LampExactID(id)] = Taken(draft: draft, stored: stored, footnotes: footnotes)
                return pass.outcome
            case .notStored:
                throw notOnThisMac
            case .newer:
                guard let newer = try await libraryModel.library.heldWriting(id: id) else { throw notOnThisMac }
                // Only its title or another detail was edited: the draft is
                // as good over this copy, whose details it keeps. Its date
                // is later, or the next save would be refused as this was.
                if newer.hasBody(of: judged), !isWatched(id),
                   newer.lastModified ?? .distantPast > judged.lastModified ?? .distantPast {
                    judged = newer
                    continue
                }
                // Edited on another device since it was read, which stays.
                // The draft is in the history already, and the agent goes on
                // from the writer's text, as when a pass finds both moved.
                taken[LampExactID(id)] = nil
                guard !isWatched(id) else { return .unchanged }
                _ = try await reconciler(writingID: id, workspace: workspace, libraryModel: libraryModel)
                    .synchronize(writing: newer.displayMarkdown, lastKnownMarker: draft, turnID: turnID)
                return .keep(note: "You had edited this writing since. Your text is unchanged, and the draft is in the history.")
            }
        }
    }

    // MARK: - The writing's brief and body

    /// The brief the agent reads beside the draft, from the writing's own
    /// fields.
    static func contextDocument(for writing: LampDevotional) -> String {
        contextDocument(
            title: writing.title, subtitle: writing.subtitle ?? "", author: writing.author ?? "",
            date: writing.date ?? "", category: writing.category ?? "",
            tags: writing.tags.joined(separator: ", "),
            seriesName: writing.seriesName ?? "", seriesOrder: writing.seriesOrder ?? 1,
            keyScriptures: writing.keyScriptures, summary: writing.summary ?? "",
            footnotes: writing.footnotes ?? ""
        )
    }

    /// The brief, from fields as an editor holds them.
    static func contextDocument(
        title: String, subtitle: String, author: String, date: String, category: String,
        tags: String, seriesName: String, seriesOrder: Int, keyScriptures: [LampScriptureLink],
        summary: String, footnotes: String
    ) -> String {
        let scriptureList = keyScriptures.isEmpty
            ? "- None selected"
            : keyScriptures.map { "- \($0.displayDescription)" }.joined(separator: "\n")
        let tagList = tags.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "None" : tags
        return """
        # Devotional brief

        - Title: \(title.isEmpty ? "Untitled" : title)
        - Subtitle: \(subtitle.isEmpty ? "None" : subtitle)
        - Author: \(author.isEmpty ? "Unknown" : author)
        - Date: \(date)
        - Category: \(LampWritingCategory.displayName(category) ?? "None")
        - Tags: \(tagList)
        - Series: \(seriesName.isEmpty ? "None" : "\(seriesName), item \(seriesOrder)")

        ## Key scripture

        \(scriptureList)

        ## Summary or intent

        \(summary.isEmpty ? "No summary has been written yet." : summary)

        ## Existing footnotes

        \(footnotes.isEmpty ? "No footnotes have been written yet." : footnotes)
        """ + "\n"
    }

    /// A writing's body as it will be stored: the Markdown projected back
    /// into the rich JSON it came from, where there is any, the plain text
    /// the library searches, and the Footnotes field that goes with them.
    ///
    /// Blocks have no place for a note written beneath the prose, so it goes
    /// to the field (`LampDevotionalFootnotes.storing`). Only what is stored
    /// says so: the caller's own text and field stay as they are, and give
    /// the same again at the next save.
    ///
    /// Worked out off the main actor. Projecting a talk-length manuscript back
    /// into its JSON costs about twenty milliseconds on a Release build —
    /// measured on nine thousand words — and it used to run on the keystroke
    /// thread every time the autosave landed, which is what the writer felt as
    /// the editor hesitating. `Task { }` on its own is no help here: a view is
    /// main-isolated, so everything it starts stays on the main thread unless
    /// it is detached.
    static func storedBody(
        markdown: String,
        footnotes: String,
        originalJSON: String?,
        originalPlainContent: String,
        bodyChanged: Bool
    ) async throws -> StoredWritingBody {
        let asMarkdown = StoredWritingBody(contentJSON: nil, plainContent: markdown, footnotes: footnotes)
        guard let originalJSON else { return asMarkdown }
        let asItWas = StoredWritingBody(
            contentJSON: originalJSON, plainContent: originalPlainContent, footnotes: footnotes
        )
        guard bodyChanged || markdown.contains("[^") else { return asItWas }
        return try await Task.detached(priority: .userInitiated) {
            let definesNote = LampDevotionalFootnotes.definesNote(in: markdown)
            // An unchanged text can still hold a note its blocks do not: the
            // last save took it to the field, and this one has to as well.
            if !bodyChanged, !definesNote || LampExactID.same(
                LampPortableDevotionalContent.markdown(from: originalJSON), markdown
            ) {
                return asItWas
            }
            // JSON that is only a carrier for Markdown has nothing structured
            // to keep, so the writing itself is the body.
            guard LampPortableDevotionalMedia.plainMarkdown(from: originalJSON) == nil else {
                return asMarkdown
            }
            let edit = try LampDevotionalFootnotes.storing(
                markdown: markdown, footnotes: footnotes, inBlocks: originalJSON
            )
            // Blocks an edit has brought down to such a carrier are Markdown
            // from the next save on. A text with a note is stored so now, or
            // that save would move the note back out of the field.
            if definesNote, LampPortableDevotionalMedia.plainMarkdown(from: edit.contentJSON) != nil {
                return asMarkdown
            }
            return StoredWritingBody(
                contentJSON: edit.contentJSON,
                plainContent: LampPortableDevotionalContent.plainText(from: edit.contentJSON) ?? "",
                footnotes: edit.footnotes ?? ""
            )
        }.value
    }
}

/// A window's claim on a writing (`WritingChatTurns.watch`), ended when the
/// window goes. Ended once; a second end does nothing.
@MainActor
final class WritingWatch {
    let writingID: String
    private var use: WritingActivity?

    fileprivate init(writingID: String, editor: UUID?) {
        self.writingID = writingID
        use = WritingActivity([writingID], editor: editor)
    }

    func end() {
        guard use != nil else { return }
        use = nil
        WritingChatTurns.unwatch(writingID)
    }
}

/// An editor's claim on the copy of a writing it holds
/// (`WritingChatTurns.hold`), updated as it saves and given up as it goes.
@MainActor
final class WritingHold {
    /// Given up: the editor's way out is done. A save after it — work that
    /// outlived the editor, an assistant's draft or a restore — puts back
    /// no writing deleted meanwhile (`LibraryModel.saveHeldWriting`).
    private(set) var isReleased = false

    /// Kept through the way out, whose last save can put the writing back.
    fileprivate var use: WritingActivity?

    func update(revision: Date, digest: String?) {
        WritingChatTurns.update(self, revision: revision, digest: digest)
    }

    /// The editor is on its way out: it answers no more asks of what is
    /// stored (`WritingChatTurns.stored`), which wait for its release.
    func leave() {
        hasLeft = true
        WritingChatTurns.leave(self)
    }

    /// The editor has started on its way out (`leave`).
    private(set) var hasLeft = false

    /// What the editor's way out left unstored, as it gave the hold up.
    private(set) var leftUnstored: WritingStored?

    /// - Parameter leaving: what the way out leaves unstored, if anything.
    func release(leaving: WritingStored? = nil) {
        guard !isReleased else { return }
        leftUnstored = leaving
        isReleased = true
        use = nil
        WritingChatTurns.release(self)
    }
}

/// A writing's body and Footnotes field, which are stored together.
struct StoredWritingBody: Equatable, Sendable {
    let contentJSON: String?
    let plainContent: String
    let footnotes: String
}

private extension LampDevotional {
    /// Whether two copies of a writing have one body, byte for byte.
    func hasBody(of other: LampDevotional) -> Bool {
        LampExactID.same(contentJSON, other.contentJSON) && LampExactID.same(content, other.content)
            && LampExactID.same(footnotes, other.footnotes)
    }

    /// The same writing with a new body, saved now.
    func replacingBody(_ body: StoredWritingBody) -> LampDevotional {
        LampDevotional(
            id: id, moduleID: moduleID, moduleName: moduleName, title: title, subtitle: subtitle,
            author: author, date: date, tags: tags, category: category, seriesName: seriesName,
            seriesOrder: seriesOrder, keyScriptures: keyScriptures, summary: summary,
            content: body.plainContent, contentJSON: body.contentJSON, footnotes: body.footnotes,
            mediaJSON: mediaJSON, created: created, lastModified: Date(), isEditable: isEditable
        )
    }
}
