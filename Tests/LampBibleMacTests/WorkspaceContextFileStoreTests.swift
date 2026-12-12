import Foundation
import Synchronization
import Testing
@testable import LampCore
@testable import LampBibleMacSupport

struct WorkspaceContextFileStoreTests {
    @Test func reusesIdenticalFilesWithinAndAcrossWorkspaces() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let firstSource = fixture.sourceDirectory.appendingPathComponent("research.md")
        let secondSource = fixture.sourceDirectory.appendingPathComponent("same-bytes.txt")
        try Data("shared context".utf8).write(to: firstSource)
        try Data("shared context".utf8).write(to: secondSource)

        let first = try await #require(try WorkspaceContextFileStore.addContextItem(
            from: firstSource,
            to: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot
        ))
        let repeated = try await #require(try WorkspaceContextFileStore.addContextItem(
            from: secondSource,
            to: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot
        ))
        let second = try await #require(try WorkspaceContextFileStore.addContextItem(
            from: secondSource,
            to: fixture.secondWorkspace,
            libraryRootURL: fixture.libraryRoot
        ))

        #expect(try sameFile(first, repeated))
        #expect(try contextChildren(in: fixture.firstWorkspace).map(\.lastPathComponent) == [
            "research.md",
        ])
        #expect(try sameFile(first, second))

        let objects = fixture.libraryRoot
            .appendingPathComponent("AgentWorkspaces/.ContextObjects", isDirectory: true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: objects.path).count == 1)
        let permissions = try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions]
            as? NSNumber
        #expect((permissions?.intValue ?? 0) & 0o222 == 0)

        try await WorkspaceContextFileStore.removeContextItem(
            at: first,
            from: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot
        )
        #expect(try FileManager.default.contentsOfDirectory(atPath: objects.path).count == 1)

        try await WorkspaceContextFileStore.removeContextItem(
            at: second,
            from: fixture.secondWorkspace,
            libraryRootURL: fixture.libraryRoot
        )
        #expect(try FileManager.default.contentsOfDirectory(atPath: objects.path).isEmpty)
    }

    @Test func preservesDirectoryLayoutWhileSharingIdenticalLeaves() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let sourceFolder = fixture.sourceDirectory.appendingPathComponent("Class Sources")
        let nested = sourceFolder.appendingPathComponent("Week 2", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let firstSource = sourceFolder.appendingPathComponent("reading.md")
        let nestedSource = nested.appendingPathComponent("reading-copy.md")
        try Data("one reading".utf8).write(to: firstSource)
        try Data("one reading".utf8).write(to: nestedSource)

        let addedFolder = try await #require(try WorkspaceContextFileStore.addContextItem(
            from: sourceFolder,
            to: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot
        ))
        let first = addedFolder.appendingPathComponent("reading.md")
        let second = addedFolder.appendingPathComponent("Week 2/reading-copy.md")

        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        #expect(try sameFile(first, second))
        let objects = fixture.libraryRoot
            .appendingPathComponent("AgentWorkspaces/.ContextObjects", isDirectory: true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: objects.path).count == 1)
    }

    @Test func addsFolderAroundEntriesThatCannotBecomeContext() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let sourceFolder = fixture.sourceDirectory.appendingPathComponent("Sermon Notes")
        let nested = sourceFolder.appendingPathComponent("Handouts", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: sourceFolder.appendingPathComponent("outline.md"))
        try Data("keep me too".utf8).write(to: nested.appendingPathComponent("week-1.md"))
        // The kind of entry a folder picked from Finder routinely carries.
        try FileManager.default.createSymbolicLink(
            at: sourceFolder.appendingPathComponent("elsewhere.md"),
            withDestinationURL: fixture.sourceDirectory.appendingPathComponent("absent.md")
        )
        try FileManager.default.createSymbolicLink(
            at: nested.appendingPathComponent("linked"),
            withDestinationURL: fixture.sourceDirectory
        )

        var skipped: [String] = []
        let addedFolder = try await #require(try WorkspaceContextFileStore.addContextItem(
            from: sourceFolder,
            to: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot,
            reportingSkipped: { skipped.append($0) }
        ))

        #expect(addedFolder.lastPathComponent == "Sermon Notes")
        #expect(try contextChildren(in: fixture.firstWorkspace).count == 1)
        #expect(FileManager.default.fileExists(
            atPath: addedFolder.appendingPathComponent("outline.md").path
        ))
        #expect(FileManager.default.fileExists(
            atPath: addedFolder.appendingPathComponent("Handouts/week-1.md").path
        ))
        #expect(!FileManager.default.fileExists(
            atPath: addedFolder.appendingPathComponent("elsewhere.md").path
        ))
        #expect(skipped.sorted() == ["Handouts/linked", "elsewhere.md"])
    }

    private final class LostLink: FileManager, @unchecked Sendable {
        override func linkItem(at source: URL, to destination: URL) throws {
            try super.linkItem(at: source, to: destination)
            if destination.lastPathComponent.hasPrefix(".lamp-context-") {
                try super.removeItem(at: destination)
            }
        }
    }

    @Test func failedConsolidationKeepsThePublishedFileInPlace() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let context = fixture.firstWorkspace.appendingPathComponent("context")
        try FileManager.default.createDirectory(at: context, withIntermediateDirectories: true)
        let file = context.appendingPathComponent("notes.txt")
        try await WorkspaceTextFileStore.writeOpened("held", to: file, in: fixture.firstWorkspace, expecting: .absent)
        try await WorkspaceContextFileStore.consolidate(
            in: fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot, fileManager: LostLink()
        )
        let read = try WorkspaceTextFileStore.observeOpened(at: file, in: fixture.firstWorkspace)
        #expect(read.text == "held" && read.generation == 1)
    }

    @Test func consolidationTakesNoLocksInsideToolFolders() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let context = fixture.firstWorkspace.appendingPathComponent("context")
        for path in ["node_modules/pkg/index.js", "project/.git/HEAD", "venv"] {
            let file = context.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: file)
        }
        let locked = Mutex<[String]>([])
        try await FileLocks.$onAcquisition.withValue({ file in
            locked.withLock { $0.append(file.lastPathComponent) }
        }) {
            try await WorkspaceContextFileStore.consolidate(
                in: fixture.firstWorkspace, libraryRootURL: fixture.libraryRoot
            )
        }
        // A regular file named like a tool folder is still a source.
        #expect(locked.withLock { $0 } == ["venv"])
    }

    @Test func consolidatesStandaloneFilesRestoredBySync() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let source = fixture.sourceDirectory.appendingPathComponent("source.pdf")
        try Data("restored bytes".utf8).write(to: source)
        let first = try await #require(try WorkspaceContextFileStore.addContextItem(
            from: source,
            to: fixture.firstWorkspace,
            libraryRootURL: fixture.libraryRoot
        ))

        let secondContext = fixture.secondWorkspace.appendingPathComponent("context")
        try FileManager.default.createDirectory(at: secondContext, withIntermediateDirectories: true)
        let restored = secondContext.appendingPathComponent("restored.pdf")
        try Data("restored bytes".utf8).write(to: restored)

        try await WorkspaceContextFileStore.consolidate(
            in: fixture.secondWorkspace,
            libraryRootURL: fixture.libraryRoot
        )

        #expect(try sameFile(first, restored))
        #expect(try Data(contentsOf: restored) == Data("restored bytes".utf8))
    }

    private func contextChildren(in workspace: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: workspace.appendingPathComponent("context"),
            includingPropertiesForKeys: nil
        )
    }

    private func sameFile(_ lhs: URL, _ rhs: URL) throws -> Bool {
        let left = try FileManager.default.attributesOfItem(atPath: lhs.path)
        let right = try FileManager.default.attributesOfItem(atPath: rhs.path)
        return (left[.systemNumber] as? NSNumber) == (right[.systemNumber] as? NSNumber)
            && (left[.systemFileNumber] as? NSNumber) == (right[.systemFileNumber] as? NSNumber)
    }

    private struct Fixture {
        let root: URL
        let libraryRoot: URL
        let sourceDirectory: URL
        let firstWorkspace: URL
        let secondWorkspace: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
            sourceDirectory = root.appendingPathComponent("Sources", isDirectory: true)
            firstWorkspace = libraryRoot
                .appendingPathComponent("AgentWorkspaces/Writing/first", isDirectory: true)
            secondWorkspace = libraryRoot
                .appendingPathComponent("AgentWorkspaces/Writing/second", isDirectory: true)
            try FileManager.default.createDirectory(
                at: sourceDirectory,
                withIntermediateDirectories: true
            )
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }
}
