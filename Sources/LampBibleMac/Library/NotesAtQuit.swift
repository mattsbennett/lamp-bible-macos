import AppKit
import LampCore

/// Saves every unsaved note in every window before Lamp quits, and asks once
/// about any it can't save.
@MainActor
struct NotesAtQuit {
    enum Answer { case keepMine, keepOther, cancel }

    /// A note that quitting would lose, or where something else failed meanwhile.
    struct Unsaved {
        let window: NSWindow
        let tab: UUID
        let draft: PersonalNoteDraft

        var name: String {
            let verse = LampBibleReferenceFormatter.describeRange(from: draft.reference, to: draft.reference)
            return draft.target.id == LampPersonalModule.notes.id ? verse : "\(verse) in \(draft.target.name)"
        }
    }

    let model: LibraryModel
    /// The Reader's tabs in each window, the frontmost window first.
    var readers = CommandPaletteWindows.registry.readers
    var ask: ([Unsaved]) -> Answer = { NotesAtQuit.ask(about: $0) }
    var show: (Unsaved) -> Void = { CommandPaletteWindows.registry.show($0.draft.key, in: $0.tab, of: $0.window) }

    private var panes: [(window: NSWindow, tabs: ReaderTabPool, tab: UUID, pane: StudyPaneState)] {
        readers.flatMap { window, tabs in
            // The tab on screen first: its note is the one to show.
            tabs.keptIDs.reversed().compactMap { tab in tabs.studyPane(for: tab).map { (window, tabs, tab, $0) } }
        }
    }

    /// Whether any note has words to save, or a page that may hold some.
    var areNeeded: Bool { panes.contains { $0.pane.hasNotesToSettle } }

    /// Whether Lamp may quit. Where it may not, the first note that can't be saved is shown.
    func save() async -> Bool {
        var unsaved = await saveAll()
        guard !unsaved.isEmpty else { return true }
        switch ask(unsaved) {
        case .keepOther: return true
        case .keepMine:
            // Over the version asked about, and no later one.
            for note in unsaved { note.draft.replaceOtherVersion() }
            unsaved = await saveAll()
        case .cancel: break
        }
        guard let first = unsaved.first else { return true }
        show(first)
        return false
    }

    /// Every tab is asked at once, so that one page that doesn't answer holds up quitting no longer than one wait.
    private func saveAll() async -> [Unsaved] {
        let panes = panes
        var lost = panes.map { _ in [Unsaved]() }, left = panes.count
        guard left > 0 else { return [] }
        await withCheckedContinuation { done in
            for (index, place) in panes.enumerated() {
                place.tabs.saveNotes(in: place.tab, for: .quitting, model: model) { notes in
                    lost[index] = notes.compactMap { note in
                        place.pane.noteDraft(on: note.reference, in: note.module.string)
                            .map { Unsaved(window: place.window, tab: place.tab, draft: $0) }
                    }
                    left -= 1
                    if left == 0 { done.resume() }
                }
            }
        }
        return lost.flatMap { $0 }
    }

    private static func ask(about notes: [Unsaved]) -> Answer {
        NSApp.activate()
        return answer(alert(about: notes).runModal(), about: notes)
    }

    /// The first button tries again, or shows the note where nothing here can be.
    static func answer(_ response: NSApplication.ModalResponse, about notes: [Unsaved]) -> Answer {
        switch response {
        case .alertFirstButtonReturn: notes.contains(where: \.draft.isLostByQuitting) ? .keepMine : .cancel
        case .alertSecondButtonReturn: .keepOther
        default: .cancel
        }
    }

    static func alert(about notes: [Unsaved]) -> NSAlert {
        // One note can be unsaved in two tabs.
        func names(_ notes: [Unsaved]) -> [String] {
            notes.reduce(into: []) { names, note in if !names.contains(note.name) { names.append(note.name) } }
        }
        func list(_ names: [String]) -> String { "\(names.count == 1 ? "note" : "notes") on \(names.formatted(.list(type: .and)))" }
        let unsaved = notes.filter(\.draft.isLostByQuitting)
        let changed = unsaved.filter(\.draft.changedElsewhere), failed = unsaved.filter { !$0.draft.changedElsewhere }
        // What can't be tried again, such as a picture that couldn't be copied, is said and no more.
        let finished = notes.filter { !$0.draft.isLostByQuitting || $0.draft.changedElsewhere && $0.draft.errorMessage != nil }
        let said = finished.compactMap { note in
            note.draft.errorMessage.map { names(notes).count == 1 ? $0 : "\(note.name): \($0)" }
        }
        let all = names(unsaved), alert = NSAlert()
        if unsaved.isEmpty {
            alert.messageText = "Something went wrong with your \(list(names(notes)))."
            alert.informativeText = said.joined(separator: " ")
            alert.addButton(withTitle: "Show Note")
            alert.addButton(withTitle: "Quit Anyway")
            return alert
        }
        if failed.isEmpty {
            alert.messageText = "Your \(list(all)) \(all.count == 1 ? "was" : "were") changed elsewhere."
            alert.informativeText = all.count == 1
                ? "It also has words of yours that aren’t saved. Keep Mine saves them over the other version. Keep the Other Version loses them."
                : "They also have words of yours that aren’t saved. Keep Mine saves them over the other versions. Keep the Other Versions loses them."
            alert.addButton(withTitle: "Keep Mine")
            alert.addButton(withTitle: all.count == 1 ? "Keep the Other Version" : "Keep the Other Versions")
        } else {
            alert.messageText = "Lamp couldn’t save your \(list(all))."
            var reasons = Set(failed.compactMap(\.draft.errorMessage)).sorted()
            if !changed.isEmpty {
                let names = names(changed)
                reasons.append("Your \(list(names)) \(names.count == 1 ? "was" : "were") changed elsewhere. Keep Mine saves over the other version.")
            }
            reasons.append("If you quit without saving, you’ll lose your words.")
            alert.informativeText = reasons.joined(separator: " ")
            alert.addButton(withTitle: changed.isEmpty ? "Try Again" : "Keep Mine")
            alert.addButton(withTitle: "Quit Without Saving")
        }
        alert.informativeText = ([alert.informativeText] + said).joined(separator: " ")
        alert.buttons[1].hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert
    }
}
