import AppKit
import Foundation
import LampCore
import SwiftUI
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A writing's documents and sources in the review sheet and the result
/// sheet: their row counted as what it is, its files listed with their
/// reasons. Every fixture is made up.
///
/// With `LAMP_IMPORT_SHEET_CAPTURES` set to a folder, both sheets are drawn
/// in a window kept off-screen and never shown, and saved there as PNGs,
/// for a person to look at.
@MainActor
struct WritingImportSheetWorkspaceTests {
    @Test func importSaysWhatEachTickedRowIsAndAFileLeftOutIsANote() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (pending, _) = try await sample(in: root)
        let items = pending.plan.items
        #expect(items.map(\.kind) == [.writing, .workspace])
        #expect(WritingImportSheet.importLabel(items) == "Import 1 Writing and Documents and Sources")
        #expect(WritingImportSheet.importLabel([items[1]]) == "Import Documents and Sources")
        #expect(WritingImportSheet.importLabel([items[0]]) == "Import 1 Writing")
        #expect(!WritingImportSheet.hasNotes(items[0]))
        #expect(WritingImportSheet.hasNotes(items[1]))
    }

    private func write(_ text: String, to path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// A review and its result, as an agent's import of one talk with its
    /// outline and research shows them: planned and applied for real, in a
    /// scratch library whose workspace already holds a different set of
    /// leader's notes and the same map.
    private func sample(in root: URL) async throws -> (PendingWritingImport, WritingImportReceipt) {
        let bundle = root.appendingPathComponent("bundle", isDirectory: true)
        try write("---\nid: noah\ntitle: The Days of Noah\nlastModified: 2026-01-02T10:00:00Z\n---\n\nAs it was in the days of Noah.", to: "talks/noah.md", in: bundle)
        try write("# Outline\n\n1. The ark\n2. The flood\n3. The covenant", to: "talks/noah/outline.md", in: bundle)
        try write("# For the leader\n\nAsk who has seen a flood.", to: "talks/noah/leader-notes.md", in: bundle)
        try write(String(repeating: "flood narratives ", count: 4_000), to: "talks/noah/research/flood.pdf", in: bundle)
        try write(String(repeating: "ararat ", count: 9_000), to: "talks/noah/research/ararat.jpg", in: bundle)
        try write("the map", to: "talks/noah/research/map.pdf", in: bundle)
        try write("x", to: "talks/noah/research/.DS_Store", in: bundle)
        try write("""
            {"writings": [{"file": "talks/noah.md",
              "documents": [{"file": "talks/noah/outline.md"}, {"file": "talks/noah/leader-notes.md"}],
              "sources": [{"folder": "talks/noah/research"}]}]}
            """, to: "lamp-import.json", in: bundle)
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        let workspaceURL = LampWritingWorkspace.url(libraryRootURL: libraryRoot, writingID: "noah")
        try write("My own notes for leading this.", to: "leader-notes.md", in: workspaceURL)
        try write("the map", to: "context/research/map.pdf", in: workspaceURL)
        let library = LampLibrary(rootURL: libraryRoot)
        let workspace = LampMacWritingImportWorkspace(libraryRootURL: libraryRoot, trash: { _ in })
        let plan = try await LampWritingImport.plan(LampWritingImport.files(at: bundle), in: library, workspace: workspace)
        let result = try await LampWritingImport.apply(
            plan, selecting: Set(plan.items.filter(\.importsByDefault).map(\.id)),
            to: LampMacWritingImportStore(library: library), workspace: workspace
        )
        let outcome = LampWritingImportRequests.Outcome(requestID: "r", result: result, libraryRoot: libraryRoot)
        let pending = PendingWritingImport(sourceName: "bundle", plan: plan, requestID: "r", note: "The flood talk, with its outline and research.")
        return (pending, WritingImportReceipt(sourceName: "bundle", outcome: outcome))
    }

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-import-sheet-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
    }

    @Test func theResultSaysWhatArrivedAndWhatWasLeftOut() async throws {
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (pending, receipt) = try await sample(in: root)
        #expect(pending.plan.items.last?.workspace?.line.hasPrefix("1 document, 2 sources (") == true)
        #expect(pending.plan.items.last?.workspace?.line.hasSuffix(") to add; 1 already there; 2 not added") == true)
        let parts = try #require(receipt.outcome.writings.first?.workspace)
        #expect(WritingImportResultRow.workspaceFacts(parts) == "1 document and 2 sources added, 1 already there, 2 not added")
        #expect(WritingImportResultSheet.summary(of: receipt.outcome.writings) == "1 in part")
    }

    @Test func bothSheetsDrawOffScreenForALook() async throws {
        guard let folder = ProcessInfo.processInfo.environment["LAMP_IMPORT_SHEET_CAPTURES"] else { return }
        let root = scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (pending, receipt) = try await sample(in: root)
        let out = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try capture(WritingImportSheet(pending: pending, onImport: { _ in }), size: CGSize(width: 640, height: 560), to: out.appendingPathComponent("review-sheet.png"), opening: true)
        try capture(WritingImportResultSheet(receipt: receipt, openWriting: { _ in }, openDeck: { _ in }), size: CGSize(width: 640, height: 480), to: out.appendingPathComponent("result-sheet.png"), opening: true)
    }

    /// Draws a view in a borderless window far off-screen, never ordered
    /// in, with every disclosure in it opened, and saves it as a PNG.
    private func capture(_ view: some View, size: CGSize, to url: URL, opening: Bool) throws {
        let host = NSHostingView(rootView: view
            .environment(\.writingImportFilesStartOpen, opening)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        window.close()
    }
}
