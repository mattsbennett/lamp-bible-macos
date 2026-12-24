import Foundation
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore
import LampModuleKit

extension LampDocumentSaver {
    /// The person, saving or making a document beside a writing.
    ///
    /// Never waits for a busy library. An editor's save holds the main thread
    /// until it is done, and any other holds the workspace owner, which that
    /// save would wait for. A save the library couldn't take down then goes
    /// to `UnrecordedDocumentSaves`.
    static func person(besideWriting id: String, in library: LampLibrary) -> Self {
        .person(writingID: id, inLibraryAt: library.rootURL, waitingUpTo: 0)
    }
}

/// Takes what the library made of each document the person saved, and has
/// the writing saved again where the document outlives its deletion.
///
/// Keeps the saves the library was too busy to take down, one for each
/// document, since the library asks each one's file whether it is still there.
/// They are tried again at once, before every sync pass, and as Lamp quits,
/// whether or not their editor is still open, away from the main thread. A
/// sweep treats the writing as open meanwhile, so it takes none of its files.
@MainActor
final class UnrecordedDocumentSaves {
    static let shared = UnrecordedDocumentSaves()

    /// One document's last save, still to be recorded.
    private struct Kept {
        let token = UUID()
        let save: LampUnrecordedDocumentSave
        let text: String?
    }

    /// The saves kept beside one writing, and who to tell what they came to.
    private struct Writing {
        let token = UUID()
        let id: String
        var saves: [String: Kept]
        let writes: LampPendingWrites
        /// Whose they are, where one editor made them all.
        let editor: UUID?
        let use: WritingActivity
        let deletedHere: @MainActor ([String: String]) -> Void
        let putBack: @MainActor () -> Void

        var texts: [String: String] { saves.compactMapValues(\.text) }
    }

    private var kept: [LampExactID: Writing] = [:]
    private var retries: [LampExactID: Task<Void, Never>] = [:]

    #if DEBUG
    /// Called as each try begins, before the library is asked.
    var testBeforeTry: (() async -> Void)?
    #endif

    /// Those a save is kept for.
    var writingIDs: Set<String> { Set(kept.values.map(\.id)) }

    /// `putBack` saves the writing from the text its editor holds.
    /// `deletedHere` is given the text of `document`, and of any other the
    /// library was too busy to answer for: their files go with the writing.
    /// Either is called at once, or once a retry has the answer.
    /// `editor` is the token of the claim of the editor that saved it.
    @discardableResult
    func take(
        _ outcome: LampDocumentSaveOutcome, for writingID: String, document: (path: String, text: String)? = nil,
        editor: UUID? = nil, writes: LampPendingWrites? = nil, deletedHere: @escaping @MainActor ([String: String]) -> Void = { _ in },
        putBack: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>? {
        let path = document?.path ?? ""
        switch outcome {
        case .nothingToRecord:
            return nil
        case .recorded(let fate):
            // Of the writing, a deletion here answers for every document. Any
            // other answer is for this one, and an earlier save of it.
            if fate == .deletedHere {
                var texts = kept[LampExactID(writingID)]?.texts ?? [:]
                if let document { texts[path] = document.text }
                forget(writingID)
                deletedHere(texts)
            } else {
                answered([path], of: writingID)
                if Self.wantsTheWriting(fate) { putBack() }
            }
            return nil
        case .notRecorded(let save):
            let earlier = kept[LampExactID(writingID)]
            var saves = earlier?.saves ?? [:]
            saves[path] = Kept(save: save, text: document?.text)
            let editor = earlier == nil || earlier?.editor == editor ? editor : nil
            forget(writingID)
            let writing = Writing(id: writingID, saves: saves, writes: writes ?? .shared, editor: editor,
                                  use: WritingActivity([writingID], editor: editor), deletedHere: deletedHere, putBack: putBack)
            kept[LampExactID(writingID)] = writing
            writing.writes.register(writing.token) { [weak self] in _ = self?.retrySoon(writingID) }
            return retrySoon(writingID)
        }
    }

    /// Deleted on this Mac, so nothing a retry could learn brings one back.
    /// Its files can go at once, whether or not a retry is still running.
    func forget(_ writingIDs: [String]) {
        for writingID in writingIDs { forget(writingID) }
    }

    private func forget(_ writingID: String) {
        guard let writing = kept.removeValue(forKey: LampExactID(writingID)) else { return }
        writing.writes.unregister(writing.token)
    }

    private func answered(_ paths: [String], of writingID: String) {
        let id = LampExactID(writingID)
        for path in paths { kept[id]?.saves[path] = nil }
        if kept[id]?.saves.isEmpty == true { forget(writingID) }
    }

    /// Quitting waits for it, and for the save a put-back starts, which is
    /// counted before this one is over.
    @discardableResult
    func retrySoon(_ writingID: String) -> Task<Void, Never>? {
        guard let writes = kept[LampExactID(writingID)]?.writes else { return nil }
        writes.begin()
        return Task {
            await retry(writingID)
            writes.end()
        }
    }

    func retryAll() async {
        for writingID in kept.values.map(\.id) { await retry(writingID) }
    }

    /// Tries every save kept beside the writing. One try runs at a time, so
    /// a retry already going, and what it asks for, is over before this
    /// returns. If that one leaves a save kept, it is tried once more.
    func retry(_ writingID: String) async {
        let id = LampExactID(writingID)
        await retries[id]?.value
        // Another caller waiting here may have begun that second try.
        if let second = retries[id] { return await second.value }
        guard kept[id] != nil else { return }
        let retry = Task {
            await tryOnce(writingID)
            retries[id] = nil
        }
        retries[id] = retry
        await retry.value
    }

    private func tryOnce(_ writingID: String) async {
        let id = LampExactID(writingID)
        // Only the saves, not their hold on the files, which must end when
        // the writing is forgotten.
        guard let saves = kept[id]?.saves.mapValues({ (token: $0.token, save: $0.save) }) else { return }
        #if DEBUG
        await testBeforeTry?()
        #endif
        let answers = await Task.detached(priority: .userInitiated) {
            var answers: [String: (token: UUID, fate: LampDocumentSaveFate)] = [:]
            for (path, kept) in saves {
                // One library answers for them all, so if it is still too
                // busy for this one, the others would only wait as long again.
                guard case .recorded(let fate) = kept.save.retry() else { break }
                answers[path] = (kept.token, fate)
            }
            return answers
        }.value
        // What a later save or a Delete has answered meanwhile is left out.
        guard let writing = kept[id] else { return }
        let fates = answers.filter { path, answer in writing.saves[path]?.token == answer.token }.mapValues(\.fate)
        if fates.values.contains(.deletedHere) {
            forget(writingID)
            return writing.deletedHere(writing.texts)
        }
        answered(Array(fates.keys), of: writingID)
        if fates.values.contains(where: Self.wantsTheWriting) { writing.putBack() }
    }

    private static func wantsTheWriting(_ fate: LampDocumentSaveFate) -> Bool {
        switch fate {
        case .awaitsItsWriting, .before: true
        case .kept, .deletedHere: false
        }
    }
}
