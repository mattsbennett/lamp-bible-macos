import Foundation
import LampCore
@testable import LampBibleMacSupport
import Testing

struct RevisionMembersHeldTests {
    /// The log line says where, never what the reader called it.
    @Test func namesTheFolderAndNotTheReadersOwnFilename() {
        let folders = LampSyncDiagnostics.folders(named: [
            "WritingReview/W1__My Private Doubts.json",
            "Workspaces/Writing/W1-abc/Revisions/1-A.json",
            "Workspaces/Presentations/easter.lampdeck",
        ])

        #expect(!folders.contains("My Private Doubts"))
        #expect(!folders.contains(".json"))
        #expect(folders == "Workspaces/Presentations, Workspaces/Writing, WritingReview")
    }

    /// And nothing a publisher named either. A book's picture lives under its
    /// module id, and a module id carries words from the book's title.
    @Test func namesNoModuleTheReaderHas() {
        let folders = LampSyncDiagnostics.folders(named: [
            "BookMedia/nic-romans-moo/plate-3.png",
            "CommentaryMedia/esvsb-crossway/map-01.png",
            "Media/Notes/43011035/tomb.png",
            "Workspaces/Writing/W1-abc/Revisions/1-A.json",
        ])

        #expect(!folders.contains("nic-romans-moo"))
        #expect(!folders.contains("esvsb-crossway"))
        #expect(folders == "BookMedia, CommentaryMedia, Media, Workspaces/Writing")
    }

    @Test func aMarkCannotExposeAModuleIDInDiagnostics() {
        let paths = ["BookMedia/\u{301}private/plate.png", "Workspaces/Presentations/\u{FF9E}hope.lampdeck"]
        #expect(LampSyncDiagnostics.folders(named: paths) == "BookMedia, Workspaces/Presentations")
    }

    /// A bare name is all name, so it gives up none of itself.
    @Test func givesUpNothingForAbareFilename() {
        #expect(!LampSyncDiagnostics.folders(named: ["My Private Doubts.lamp"])
            .contains("My Private Doubts"))
    }
}
