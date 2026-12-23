import AppKit
import LampCore

/// Saves every unsaved note in every window before Lamp quits, and asks once
/// about any it can't save.
@MainActor
struct NotesAtQuit {
    enum Answer { case keepMine, keepOther, cancel }

    /// A note that quitting would lose, or where something else failed meanwhile.
    @MainActor struct Unsaved {
        let window: NSWindow
        let tab: UUID
        let draft: PersonalNoteDraft
        /// What it had to say when the question was asked.
        private let said: (errors: [String?], isCopying: Bool)
        /// Has its words replace the version it held when it was found unsaved, and no later one.
        let keepMine: () -> Void

        init(window: NSWindow, tab: UUID, draft: PersonalNoteDraft) {
            (self.window, self.tab, self.draft) = (window, tab, draft)
            keepMine = draft.keepingTheseWords()
            said = ([draft.otherError, draft.saveError], draft.isAttaching)
        }

        /// Whether it is still unsaved, or has something to say that a question about `asked` didn't.
        func isNews(since asked: [Unsaved]) -> Bool {
            guard !draft.hasWordsNotBeingSaved, let told = asked.first(where: { $0.draft === draft })?.said else { return true }
            return said.isCopying && !told.isCopying || said.errors.contains { $0 != nil && !told.errors.contains($0) }
        }

        var name: String {
            let verse = LampBibleReferenceFormatter.describeRange(from: draft.reference, to: draft.reference)
            return draft.target.id == LampPersonalModule.notes.id ? verse : "\(verse) in \(draft.target.name)"
        }
    }

    let model: LibraryModel
    /// The Reader's tabs in each window, the frontmost window first.
    var readers: () -> [(window: NSWindow, tabs: ReaderTabPool)] = { CommandPaletteWindows.registry.readers }
    var ask: ([Unsaved]) -> Answer = { NotesAtQuit.ask(about: $0) }
    var show: (Unsaved) -> Void = { CommandPaletteWindows.registry.show($0.draft.key, in: $0.tab, of: $0.window) }

    private var panes: [(window: NSWindow, tab: UUID, pane: StudyPaneState, verse: Int?)] {
        readers().flatMap { window, tabs in tabs.notePanes.map { (window, $0.tab, $0.pane, $0.verse) } }
    }

    /// Whether any note has words to save, a page that may hold some, or a failure nobody has seen.
    var areNeeded: Bool { panes.contains { $0.pane.hasNotesToSettle } }

    /// Whether Lamp may quit. Where it may not, the first note that can't be saved is shown.
    func save() async -> Bool {
        // What was said of losing words was said of another quitting.
        for draft in panes.flatMap(\.pane.keptNoteDrafts) { draft.takeBackDecline() }
        var unsaved = await saveAll()
        guard !unsaved.isEmpty else { return true }
        switch ask(unsaved) {
        case .keepOther:
            for note in unsaved { note.draft.decline() }
            return true
        case .keepMine:
            let asked = unsaved
            for note in asked { note.keepMine() }
            unsaved = await saveAll().filter { $0.isNews(since: asked) }
        case .cancel: break
        }
        guard let first = unsaved.first else { return true }
        show(first)
        return false
    }

    /// Saves what was typed since, as quitting ends, but no words the reader has said to lose. Nothing is asked: what quitting has stopped isn't started again.
    func saveAgain() async { _ = await saveAll() }

    /// Every window's notes go together, so that one page that doesn't answer
    /// holds up quitting no longer than one wait. Those of a tab or a window
    /// opened before they are all saved go with them.
    private func saveAll() async -> [Unsaved] {
        var panes = panes
        return await withCheckedContinuation { done in
            NotesClosing.save(panes.map { ($0.pane, $0.verse) }, for: .quitting, model: model, panesNow: {
                // One closed meanwhile is still known, to say what it lost.
                panes += self.panes.filter { now in !panes.contains { $0.pane === now.pane } }
                return panes.map { ($0.pane, $0.verse) }
            }) { lost in
                done.resume(returning: lost.compactMap { note in
                    panes.first { $0.pane === note.pane }.map { Unsaved(window: $0.window, tab: $0.tab, draft: note.draft) }
                })
            }
        }
    }

    static func ask(
        about notes: [Unsaved], run: @MainActor (NSAlert) -> NSApplication.ModalResponse = { NSApp.activate(); return $0.runModal() }
    ) -> Answer {
        // The first button does what it said, whatever has come of the notes since.
        let first = answer(.alertFirstButtonReturn, about: notes)
        let response = run(alert(about: notes))
        return response == .alertFirstButtonReturn ? first : answer(response, about: notes)
    }

    /// The first button tries again, or shows the note where trying again would change nothing.
    static func answer(_ response: NSApplication.ModalResponse, about notes: [Unsaved]) -> Answer {
        switch response {
        case .alertFirstButtonReturn: canTryAgain(notes) ? .keepMine : .cancel
        case .alertSecondButtonReturn: .keepOther
        default: .cancel
        }
    }

    private static func canTryAgain(_ notes: [Unsaved]) -> Bool {
        let unsaved = notes.filter(\.draft.hasWordsNotBeingSaved)
        return !unsaved.isEmpty && unsaved.allSatisfy { $0.draft.refusal == nil && !$0.draft.otherHoldsRecovery }
    }

    static func alert(about notes: [Unsaved]) -> NSAlert {
        // One note can be unsaved in two tabs.
        func names(_ notes: [Unsaved]) -> [String] {
            notes.reduce(into: []) { names, note in if !names.contains(note.name) { names.append(note.name) } }
        }
        func list(_ notes: [Unsaved]) -> String {
            let names = names(notes)
            return "\(names.count == 1 ? "note" : "notes") on \(names.formatted(.list(type: .and)))"
        }
        func say(_ notes: [Unsaved], _ one: String, _ several: String) -> String? {
            notes.isEmpty ? nil : "Your \(list(notes)) \(names(notes).count == 1 ? one : several)."
        }
        let unsaved = notes.filter(\.draft.hasWordsNotBeingSaved)
        let inTwoTabs = unsaved.filter { $0.draft.refusal == .differsInAnotherTab }
        let withoutID = unsaved.filter { $0.draft.refusal == .footnoteWithoutID }
        let others = unsaved.filter { $0.draft.refusal == nil }
        let changed = others.filter(\.draft.changedElsewhere), failed = others.filter { !$0.draft.changedElsewhere }
        let isInTwo = Dictionary(grouping: inTwoTabs, by: \.name).values.allSatisfy { $0.count <= 2 }
        let tabs = isInTwo ? "two tabs" : "several tabs"
        let open = say(inTwoTabs, "is open in \(tabs) with different words", "are open in \(tabs) with different words")
        let copying = notes.filter(\.draft.isAttaching)
        let onItsWay = copying.isEmpty ? nil : "A picture is still being copied into your \(list(copying))."
        // What can't be tried again, such as a picture that couldn't be copied, is said and no more.
        var said = notes.compactMap { note in
            (note.draft.hasWordsNotBeingSaved ? note.draft.otherError : note.draft.errorMessage)
                .map { names(notes).count == 1 ? $0 : "\(note.name): \($0)" }
        }
        let isOnlyCopying = unsaved.isEmpty && said.isEmpty
        if let onItsWay {
            if !isOnlyCopying { said.append(onItsWay) }
            said.append("If you quit now, \(names(copying).count == 1 ? "the note" : "each note") won’t have it.")
        }
        let alert = NSAlert()
        if unsaved.isEmpty {
            let wrong = "Something went wrong with your \(list(notes))."
            alert.messageText = isOnlyCopying ? onItsWay ?? wrong : wrong
            alert.informativeText = said.joined(separator: " ")
            alert.addButton(withTitle: "Show Note")
            alert.addButton(withTitle: "Quit Anyway")
            return alert
        }
        let isOne = names(unsaved).count == 1
        let canTryAgain = canTryAgain(notes)
        if changed.count == unsaved.count, canTryAgain {
            alert.messageText = say(changed, "was changed elsewhere", "were changed elsewhere") ?? ""
            alert.informativeText = isOne
                ? "It also has words of yours that aren’t saved. Keep Mine saves them over the other version. Keep the Other Version loses them."
                : "They also have words of yours that aren’t saved. Keep Mine saves them over the other versions. Keep the Other Versions loses them."
            alert.addButton(withTitle: "Keep Mine")
            alert.addButton(withTitle: isOne ? "Keep the Other Version" : "Keep the Other Versions")
        } else if let open, inTwoTabs.count == unsaved.count {
            alert.messageText = open
            alert.informativeText = "\(isInTwo ? "Neither was" : "None were") saved. Show the note to choose which words to keep. If you quit without saving, you’ll lose the unsaved words in \(isInTwo ? "both" : "every tab")."
            alert.addButton(withTitle: "Show Note")
            alert.addButton(withTitle: "Quit Without Saving")
        } else {
            alert.messageText = "Lamp couldn’t save your \(list(unsaved))."
            var reasons = Set(failed.compactMap(\.draft.saveError)).sorted()
            reasons += [open, say(withoutID, "has a footnote with words but no ID", "have footnotes with words but no ID")]
                .compactMap { $0 }
            if let changed = say(changed, "was changed elsewhere", "were changed elsewhere") {
                reasons.append(changed + (canTryAgain ? " Keep Mine saves over the other version." : ""))
            }
            reasons.append("If you quit without saving, you’ll lose your words.")
            alert.informativeText = reasons.joined(separator: " ")
            alert.addButton(withTitle: !canTryAgain ? "Show Note" : changed.isEmpty ? "Try Again" : "Keep Mine")
            alert.addButton(withTitle: "Quit Without Saving")
        }
        alert.informativeText = ([alert.informativeText] + said).joined(separator: " ")
        alert.buttons[1].hasDestructiveAction = true
        if canTryAgain { alert.addButton(withTitle: "Cancel") }
        return alert
    }
}
