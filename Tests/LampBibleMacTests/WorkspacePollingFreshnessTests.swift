import Foundation
import Testing

/// The agent pane polls its workspace from a `.task(id:)` loop that outlives
/// every redraw. That closure holds the view struct as it was when the pane
/// opened: `@State` read through it stays live, because it goes via SwiftUI's
/// own storage, but a plain `let` keeps whatever it was handed and never
/// changes again.
///
/// A `let` holding the writing's text would be one of those. Resolving a
/// manuscript-following deck's speaker notes against one meant that editing
/// the writing and then letting a deck import land rewrote the notes from the
/// draft as it stood when the pane opened, undoing the correct notes saved
/// moments earlier, and nothing short of relaunching the app cleared it.
///
/// So the pane is handed the editor's `WritingProse`, a reference read live,
/// and anything the loop reaches takes the draft from the workspace, from
/// `@State` or from that reference, never from a copy of the text.
struct WorkspacePollingFreshnessTests {
    private var source: String {
        get throws {
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent(
                    "Sources/LampBibleMac/Library/DevotionalAgentWorkspaceView.swift"
                )
            return try String(contentsOf: url, encoding: .utf8)
        }
    }

    /// The body of `private func <name>`, by brace matching.
    private func body(of name: String, in source: String) throws -> String {
        let signature = try #require(
            source.range(of: "private func \(name)("),
            "\(name) is gone — this guard needs updating, not deleting"
        )
        let open = try #require(source.range(of: "{", range: signature.upperBound..<source.endIndex))
        var depth = 0
        var index = open.lowerBound
        while index < source.endIndex {
            if source[index] == "{" { depth += 1 }
            if source[index] == "}" {
                depth -= 1
                if depth == 0 { return String(source[open.upperBound..<index]) }
            }
            index = source.index(after: index)
        }
        Issue.record("Could not find the end of \(name)")
        return ""
    }

    /// Everything the 400ms poll calls, directly or one level down.
    ///
    /// The poll is asked for by `schedulePoll` and does its work in `runPoll`,
    /// behind the pane's job queue. `apply` is what takes a pass's answer up,
    /// and it decides whether the writer has moved on since — so it must read
    /// the editor's live text, never the frozen property.
    private let reachedByThePoll = [
        "schedulePoll",
        "runPoll",
        "apply",
        // Not the poll, but the same trap: it runs inside the same
        // long-lived `.task` closure, after an await that can last seconds,
        // and it decides which side of a conflict is kept.
        "prepareWorkspace",
        "refreshWorkspaceMetadata",
        "importPresentationArtifactIfNeeded",
        "collectTerminalTurns",
        "collectTerminalTurnsIfAny",
        "takeInTerminalTurns",
        // The notes are resolved in `LampWorkspaceDeckImport.run`, against
        // the text this reads from the workspace (record 0110).
        "manuscript",
        // Asked for on every keystroke rather than by the poll, but it runs
        // in the same queue and reads the same live text.
        "runEditorSync",
    ]

    @Test func thePollingLoopNeverReadsTheFrozenDraftProperty() throws {
        let source = try source
        #expect(source.contains("    let draft: WritingProse\n"), "the pane holds a copy of the text again")
        #expect(!source.contains("draftMarkdown"), "the pane holds a copy of the text again")
        for function in reachedByThePoll {
            let body = try body(of: function, in: source)
            // The helper's documentation names the property it exists to avoid.
            let code = body
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            #expect(
                !code.contains("draftMarkdown"),
                """
                \(function) is reached by the polling task, where `draftMarkdown` \
                is frozen at whatever it was when the pane opened. Read the draft \
                from the workspace, or from @State, instead.
                """
            )
        }
    }

    /// The draft is taken from the file both sides write, so it is current
    /// whichever of them changed it last.
    @Test func theManuscriptIsReadFromTheWorkspace() throws {
        let body = try body(of: "manuscript", in: try source)
        #expect(body.contains("DevotionalAgentWorkspaceStore.readDraft"))
    }

}
