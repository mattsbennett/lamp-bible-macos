import CryptoKit
import Darwin
import Foundation
import LampCore
import LampModuleKit

/// This Mac's writing workspaces, as a writing import's place for the
/// documents and sources a manifest names.
///
/// Every call forwards to `WritingImportWorkspaceFiles`, on the workspaces'
/// one owner. A struct, not an actor, so no call by name can land on
/// anything but these methods; the protocol has no extension either.
public struct LampMacWritingImportWorkspace: LampWritingImportWorkspace {
    public let libraryRootURL: URL
    /// Where an undone document goes: the Trash, as a writer's own delete.
    let trash: @Sendable (URL) throws -> Void

    public init(
        libraryRootURL: URL,
        trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) {
        self.libraryRootURL = libraryRootURL
        self.trash = trash
    }

    public var workspaceRefusal: String? { nil }

    public func workspaceState(
        of file: LampWritingImportWorkspaceFile, writingID: String
    ) async throws -> LampWritingImportWorkspaceState {
        await WritingImportWorkspaceFiles.state(of: file, writingID: writingID, libraryRootURL: libraryRootURL)
    }

    public func addImportedWorkspaceFile(
        _ file: LampWritingImportWorkspaceFile, writingID: String
    ) async throws -> LampWritingImportWorkspaceAddition {
        try await WritingImportWorkspaceFiles.add(file, writingID: writingID, libraryRootURL: libraryRootURL)
    }

    public func removeImportedWorkspaceFile(
        _ file: LampWritingImportUndo.WorkspaceFile
    ) async throws -> LampWritingImportWorkspaceRemoval {
        try await WritingImportWorkspaceFiles.remove(file, libraryRootURL: libraryRootURL, trash: trash)
    }

    public func workspaceHoldsFiles(writingID: String) async throws -> Bool {
        await WritingImportWorkspaceFiles.holdsFiles(writingID: writingID, libraryRootURL: libraryRootURL)
    }
}

/// The writing import's writes into a workspace: add only where nothing
/// holds a name, and take back only the bytes added. Each is on
/// `WritingWorkspaceFiles`, so it cannot interleave with a pane's writes or
/// a sync pass taking the workspace in.
///
/// - A file is read through `LampWritingImportWorkspaceFile.withOpenFile`:
///   from what was imported one part at a time with no link followed, a
///   regular file at the end. What is placed is digested on the way and
///   must be the bytes the plan read.
/// - A document is written beside its name and moved onto it with
///   `RENAME_EXCL`, which fails where anything holds the name, in any case.
///   Sync is told of its bytes first, so an open chat turn does not mark the
///   writer's document as the assistant's.
/// - A source is copied with `fcopyfile` (its bytes and extended
///   attributes, so a quarantine mark stays) into the library's shared
///   objects, then hard-linked at its name with `linkat`, which fails where
///   anything holds the name. Its folders are made with no link followed.
/// - The workspace's sync record must read before a source is added, as for
///   an attachment: one that will not read cannot say which names offloaded
///   sources hold.
public enum WritingImportWorkspaceFiles {
    /// What holds the file's landing name, offloaded sources counted.
    @WritingWorkspaceFiles
    public static func state(
        of file: LampWritingImportWorkspaceFile, writingID: String, libraryRootURL: URL
    ) -> LampWritingImportWorkspaceState {
        let workspace = LampWritingWorkspace.url(libraryRootURL: libraryRootURL, writingID: writingID)
        guard let offloaded = offloadedNames(in: workspace) else {
            return .taken("The writing\u{2019}s sync record could not be read, so Lamp adds nothing to it.")
        }
        return WritingImportWorkspaceState.state(
            of: file, writingID: writingID, libraryRootURL: libraryRootURL,
            offloaded: file.kind == .source ? offloaded : []
        )
    }

    /// Adds one file at its landing name, only where nothing holds it.
    @WritingWorkspaceFiles
    public static func add(
        _ file: LampWritingImportWorkspaceFile, writingID: String, libraryRootURL: URL
    ) throws -> LampWritingImportWorkspaceAddition {
        guard let digest = file.digest else {
            throw refusal("\(file.name) was not read when the import was planned, so Lamp did not add it.")
        }
        let workspace = LampWritingWorkspace.url(libraryRootURL: libraryRootURL, writingID: writingID)
        // Asked first, offloaded sources counted, so nothing is made for a
        // file that will not be added.
        switch state(of: file, writingID: writingID, libraryRootURL: libraryRootURL) {
        case .free: break
        case .sameBytes: return .alreadyThere
        case .taken(let reason): return .nameTaken(reason)
        }
        switch file.kind {
        case .document:
            return try addDocument(file, digest: digest, writingID: writingID, workspace: workspace)
        case .source:
            guard WorkspaceFileLedger.loadIfReadable(in: workspace) != nil else {
                throw WorkspaceFileLedger.UnreadableLedger()
            }
            return try addSource(file, digest: digest, workspace: workspace, libraryRootURL: libraryRootURL)
        }
    }

    /// Takes back one file an import added, only if it still holds the
    /// bytes added: a document to the Trash, a source unlinked and recorded
    /// as removed, so sync takes it away everywhere rather than bring it
    /// back.
    @WritingWorkspaceFiles
    public static func remove(
        _ file: LampWritingImportUndo.WorkspaceFile, libraryRootURL: URL,
        trash: @Sendable (URL) throws -> Void
    ) throws -> LampWritingImportWorkspaceRemoval {
        let workspace = LampWritingWorkspace.url(libraryRootURL: libraryRootURL, writingID: file.writingID)
        switch file.kind {
        case .document:
            guard let folder = try? WritingImportWorkspaceState.openWorkspace(
                writingID: file.writingID, libraryRootURL: libraryRootURL
            ) else { return .gone }
            defer { close(folder) }
            guard let there = WritingImportWorkspaceState.entry(foldingTo: file.name, in: folder) else { return .gone }
            guard there == file.name,
                  WritingImportWorkspaceState.holds(digest: file.digest, bytes: file.bytes, named: there, in: folder),
                  let text = try? String(contentsOf: workspace.appendingPathComponent(there), encoding: .utf8)
            else { return .changed }
            do {
                try WorkspaceTextFileStore.moveToTrash(
                    workspace.appendingPathComponent(there), in: workspace, expecting: text, trash: trash
                )
            } catch is WorkspaceTextFileStore.TrashRefusal {
                return .changed
            }
            return .removed
        case .source:
            guard var ledger = WorkspaceFileLedger.loadIfReadable(in: workspace) else {
                throw WorkspaceFileLedger.UnreadableLedger()
            }
            let context = workspace.appendingPathComponent("context", isDirectory: true)
            var info = stat()
            guard lstat(context.path, &info) == 0 else {
                return ledger.contextActs()[file.name].map { $0 == .leaving ? .gone : .notHere } ?? .gone
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { return .changed }
            guard LampWorkspaceSync.isHere(file.name, inContextOf: workspace) else {
                if let act = ledger.contextActs()[file.name], act != .leaving { return .notHere }
                var probe = stat()
                return lstat(context.appendingPathComponent(file.name).path, &probe) == 0 ? .changed : .gone
            }
            guard let verified = VerifiedSource.verify(relativePath: file.name, inContext: context),
                  verified.digest == file.digest
            else { return .changed }
            try WorkspaceContextFileStore.unlink(verified, libraryRootURL: libraryRootURL)
            // The act that means "delete it everywhere", as the pane's
            // removal records it: without it, a source already published
            // comes back at the next pass.
            if let member = try? LampWritingWorkspaceLayout.contextPath(
                folder: workspace.lastPathComponent, relativePath: file.name
            ) {
                let now = WorkspaceFileLedger.milliseconds(Date())
                try LampSyncRemovedModules.update(inLibraryAt: libraryRootURL) { $0.record(member, at: now) }
            }
            ledger.recordDeletion(of: WorkspaceFileLedger.contextKey(file.name))
            try ledger.save(in: workspace)
            removeEmptyFolders(above: file.name, in: context)
            return .removed
        }
    }

    /// Whether the writing's workspace holds any document or source: a
    /// document at its top, any file under its context folder, or a source
    /// let go to the server or asked back.
    @WritingWorkspaceFiles
    public static func holdsFiles(writingID: String, libraryRootURL: URL) -> Bool {
        let workspace = LampWritingWorkspace.url(libraryRootURL: libraryRootURL, writingID: writingID)
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: workspace.path) else { return false }
        for name in names where LampWritingWorkspaceLayout.isDocumentName(name) {
            var info = stat()
            if lstat(workspace.appendingPathComponent(name).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
                return true
            }
        }
        // A record that will not read could be hiding an offloaded source:
        // held, so nothing is taken on a guess.
        guard let ledger = WorkspaceFileLedger.loadIfReadable(in: workspace) else { return true }
        if ledger.contextActs().values.contains(where: { $0 != .leaving }) { return true }
        let context = workspace.appendingPathComponent("context", isDirectory: true)
        var info = stat()
        guard lstat(context.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              let walk = fileManager.enumerator(
                at: context, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
              )
        else { return false }
        for case let url as URL in walk {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { walk.skipDescendants(); continue }
            if values?.isRegularFile == true { return true }
        }
        return false
    }

    // MARK: - Placing

    /// The folded paths, under the context folder, that sources let go to
    /// the server or asked back still hold. Nil where the record will not
    /// read.
    static func offloadedNames(in workspace: URL) -> Set<String>? {
        guard let ledger = WorkspaceFileLedger.loadIfReadable(in: workspace) else { return nil }
        return Set(ledger.contextActs().filter { $0.value != .leaving }.keys.map(WritingImportWorkspaceState.fold))
    }

    private static func refusal(_ words: String) -> Error {
        CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: words])
    }

    /// The file's bytes, read with no link followed and no more than its
    /// limit, or why not: grown past it is `tooLarge`.
    private static func contents(of file: LampWritingImportWorkspaceFile) throws -> Data? {
        do {
            return try file.readContents()
        } catch LampWritingImportWorkspaceFiles.ReadError.tooLarge {
            return nil
        }
    }

    private static func addDocument(
        _ file: LampWritingImportWorkspaceFile, digest: String, writingID: String, workspace: URL
    ) throws -> LampWritingImportWorkspaceAddition {
        guard LampWritingWorkspaceLayout.isDocumentName(file.name),
              !LampWritingWorkspaceLayout.isInstructionName(file.name) else {
            throw refusal("\(file.name) is not a name a writing\u{2019}s document may have.")
        }
        guard let data = try contents(of: file) else {
            return .tooLarge("\(file.path) has grown past \(ByteCountFormatter.string(fromByteCount: file.byteLimit, countStyle: .file)) since the plan.")
        }
        guard LampWritingImport.fingerprint(data) == digest else {
            throw refusal("\(file.path) changed after the import was planned, so Lamp did not add it.")
        }
        let folder: Int32
        switch LampWorkspaceFile.openWorkspace(workspace, creating: true) {
        case .success(let opened): folder = opened
        case .failure: throw refusal("Lamp couldn\u{2019}t open this writing\u{2019}s folder, so it added nothing.")
        }
        defer { close(folder) }
        let draft = ".\(file.name).lamp-import-\(UUID().uuidString)"
        let out = openat(folder, draft, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard out >= 0 else { throw refusal("Lamp couldn\u{2019}t write \(file.name) in this writing.") }
        let wrote = data.withUnsafeBytes { write(out, $0.baseAddress, $0.count) }
        close(out)
        guard wrote == data.count else {
            unlinkat(folder, draft, 0)
            throw refusal("Lamp couldn\u{2019}t write \(file.name) in this writing.")
        }
        // Before it lands: an open chat turn's poll that sees it must know
        // these bytes as taken in, not written by the assistant.
        if let path = try? LampWritingWorkspaceLayout.documentPath(writingID: writingID, name: file.name) {
            WorkspaceDocumentsTakenIn.shared.tookIn(data, at: path)
        }
        guard renameatx_np(folder, draft, folder, file.name, UInt32(RENAME_EXCL)) == 0 else {
            let failure = errno
            unlinkat(folder, draft, 0)
            guard failure == EEXIST else { throw refusal("Lamp couldn\u{2019}t put \(file.name) in this writing.") }
            return held(file, digest: digest, in: folder, named: file.name)
        }
        return .added
    }

    /// What holds a name that turned out taken as the file was placed.
    private static func held(
        _ file: LampWritingImportWorkspaceFile, digest: String, in folder: Int32, named name: String
    ) -> LampWritingImportWorkspaceAddition {
        let there = WritingImportWorkspaceState.entry(foldingTo: name, in: folder) ?? name
        return WritingImportWorkspaceState.holds(digest: digest, bytes: file.bytes, named: there, in: folder)
            ? .alreadyThere
            : .nameTaken("Something named \(there) arrived in the writing\u{2019}s workspace as the file was added. It was left as it is.")
    }

    private static func addSource(
        _ file: LampWritingImportWorkspaceFile, digest: String, workspace: URL, libraryRootURL: URL
    ) throws -> LampWritingImportWorkspaceAddition {
        let objects = libraryRootURL.standardizedFileURL
            .appendingPathComponent("AgentWorkspaces", isDirectory: true)
            .appendingPathComponent(".ContextObjects", isDirectory: true)
        try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true)
        let temporary = objects.appendingPathComponent(".import-\(UUID().uuidString)")
        defer { unlink(temporary.path) }

        // Copied from the one open, bytes and extended attributes, never
        // more than one byte past its limit.
        let copied: Bool = try file.withOpenFile { source in
            var info = stat()
            guard fstat(source, &info) == 0 else { throw refusal("\(file.path) could not be read.") }
            guard Int64(info.st_size) <= file.byteLimit else { return false }
            let out = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard out >= 0 else { throw refusal("Lamp couldn\u{2019}t copy \(file.path) into the library.") }
            defer { close(out) }
            guard fcopyfile(source, out, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR)) == 0 else {
                throw refusal("Lamp couldn\u{2019}t copy \(file.path) into the library.")
            }
            return true
        }
        let tooLarge = LampWritingImportWorkspaceAddition.tooLarge(
            "\(file.path) has grown past \(ByteCountFormatter.string(fromByteCount: file.byteLimit, countStyle: .file)) since the plan."
        )
        guard copied else { return tooLarge }
        // The copy is what is checked, so what is checked is what is linked.
        let check = open(temporary.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard check >= 0 else { throw refusal("Lamp couldn\u{2019}t read back its copy of \(file.path).") }
        let copiedDigest = try WritingImportWorkspaceState.digest(of: check, limit: file.byteLimit)
        fchmod(check, 0o444)
        close(check)
        guard let copiedDigest else { return tooLarge }
        guard copiedDigest == digest else {
            throw refusal("\(file.path) changed after the import was planned, so Lamp did not add it.")
        }

        // One object per bytes, shared by every workspace holding them.
        let object = objects.appendingPathComponent(digest)
        if renameatx_np(AT_FDCWD, temporary.path, AT_FDCWD, object.path, UInt32(RENAME_EXCL)) != 0 {
            guard errno == EEXIST else { throw refusal("Lamp couldn\u{2019}t keep \(file.path) in the library.") }
            let existing = open(object.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard existing >= 0 else { throw refusal("A shared copy of \(file.path) could not be read.") }
            defer { close(existing) }
            guard try WritingImportWorkspaceState.digest(of: existing, limit: .max) == digest else {
                throw refusal("A shared context object failed its integrity check.")
            }
        }

        let folder: Int32, name: String
        switch LampWorkspaceFile.openFolder(of: "context/" + file.name, in: workspace, creating: true) {
        case .success(let opened): (folder, name) = opened
        case .failure(.notAPlainFolder(let part)):
            return .nameTaken("\(part) in the writing\u{2019}s sources is not a plain folder, so nothing was added under it.")
        case .failure:
            throw refusal("Lamp couldn\u{2019}t open the writing\u{2019}s sources, so it added nothing.")
        }
        defer { close(folder) }
        if linkat(AT_FDCWD, object.path, folder, name, 0) == 0 { return .added }
        let failure = errno
        if failure == EEXIST { return held(file, digest: digest, in: folder, named: name) }
        // A volume without hard links: a read-only copy of its own, placed
        // as exclusively.
        let draft = ".lamp-context-\(UUID().uuidString)"
        let source = open(object.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else { throw refusal("Lamp couldn\u{2019}t add \(file.name) to the writing\u{2019}s sources.") }
        defer { close(source) }
        let out = openat(folder, draft, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o444)
        guard out >= 0 else { throw refusal("Lamp couldn\u{2019}t add \(file.name) to the writing\u{2019}s sources.") }
        let copiedOut = fcopyfile(source, out, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR)) == 0
        close(out)
        guard copiedOut, renameatx_np(folder, draft, folder, name, UInt32(RENAME_EXCL)) == 0 else {
            let renameFailure = errno
            unlinkat(folder, draft, 0)
            if copiedOut, renameFailure == EEXIST { return held(file, digest: digest, in: folder, named: name) }
            throw refusal("Lamp couldn\u{2019}t add \(file.name) to the writing\u{2019}s sources.")
        }
        return .added
    }

    /// Removes the folders above a source taken back, from the deepest, as
    /// long as each is empty; never the context folder itself.
    private static func removeEmptyFolders(above relativePath: String, in context: URL) {
        var parts = relativePath.split(separator: "/").map(String.init)
        parts.removeLast()
        while !parts.isEmpty {
            let folder = context.appendingPathComponent(parts.joined(separator: "/"), isDirectory: true)
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  rmdir(folder.path) == 0 else { return }
            parts.removeLast()
        }
    }
}
