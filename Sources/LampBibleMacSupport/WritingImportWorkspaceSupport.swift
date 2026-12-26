import CryptoKit
import Darwin
import Foundation
import LampCore
import LampModuleKit

// Limits:
// - Undo compares a file's data only: Finder tags or a resource fork added
//   since it was imported are not kept when it is taken back.
// - Undo prunes a source's shared object through the pane's path-based
//   pruner, which a process of the same user could point elsewhere by
//   making the objects folder a link. Placing never does: it opens that
//   folder with no link followed.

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
    /// Whether the library's disk ignores case in names. Asked of the
    /// volume; tests answer for it.
    let volumeIgnoresCase: @Sendable (URL) -> Bool

    public init(
        libraryRootURL: URL,
        trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        volumeIgnoresCase: @escaping @Sendable (URL) -> Bool = WritingImportWorkspaceState.volumeIgnoresCase
    ) {
        self.libraryRootURL = libraryRootURL
        self.trash = trash
        self.volumeIgnoresCase = volumeIgnoresCase
    }

    /// On a disk that tells names apart by case, a name, its folders and the
    /// spelling undo looks for could each be two files, so no document or
    /// source is added, or taken back, there.
    public var workspaceRefusal: String? {
        volumeIgnoresCase(libraryRootURL) ? nil : WritingImportWorkspaceState.caseSensitiveRefusal
    }

    public func workspaceState(
        of file: LampWritingImportWorkspaceFile, writingID: String
    ) async throws -> LampWritingImportWorkspaceState {
        if let refusal = workspaceRefusal { return .taken(refusal) }
        return await WritingImportWorkspaceFiles.state(of: file, writingID: writingID, libraryRootURL: libraryRootURL)
    }

    public func addImportedWorkspaceFile(
        _ file: LampWritingImportWorkspaceFile, writingID: String
    ) async throws -> LampWritingImportWorkspaceAddition {
        if let refusal = workspaceRefusal { return .nameTaken(refusal) }
        return try await WritingImportWorkspaceFiles.add(file, writingID: writingID, libraryRootURL: libraryRootURL)
    }

    /// Refused on a disk that tells names apart by case, as a failure, so
    /// the undo keeps its record.
    public func removeImportedWorkspaceFile(
        _ file: LampWritingImportUndo.WorkspaceFile
    ) async throws -> LampWritingImportWorkspaceRemoval {
        if let refusal = workspaceRefusal {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: refusal])
        }
        return try await WritingImportWorkspaceFiles.remove(file, libraryRootURL: libraryRootURL, trash: trash)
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
            guard var ledger = WorkspaceFileLedger.loadIfReadable(in: workspace) else {
                throw WorkspaceFileLedger.UnreadableLedger()
            }
            let added = try addSource(file, digest: digest, workspace: workspace, libraryRootURL: libraryRootURL)
            if case .added(let path) = added {
                // Dated as the pane dates what it attaches: a source shares
                // its file with others of the same bytes, whose date can be
                // older than a removal of this name. The source is in its
                // place by now, so a date that can't be saved is left to sync
                // rather than have the undo know nothing of the file.
                ledger.noteAttached(at: path)
                try? ledger.save(in: workspace)
            }
            return added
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
        // The workspace reached from the library with no link followed: one
        // swapped for a link to another writing's is not this writing's.
        // Only a missing file is gone: any other error is a failure, which
        // keeps the undo's record.
        func failed(_ code: Int32) -> Error { NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        let opened: Int32?
        do {
            opened = try WritingImportWorkspaceState.openWorkspace(writingID: file.writingID, libraryRootURL: libraryRootURL)
        } catch WritingImportWorkspaceState.Refusal.notAPlainFolder {
            return .changed
        }
        switch file.kind {
        case .document:
            guard let folder = opened else { return .gone }
            defer { close(folder) }
            let there = file.name
            var info = stat()
            guard fstatat(folder, there, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return .gone }
                throw failed(errno)
            }
            // One read: the digest and the bytes the Trash is asked to expect
            // are of the same bytes, so an edit saved meanwhile is kept.
            guard info.st_mode & S_IFMT == S_IFREG, Int64(info.st_size) == file.bytes else { return .changed }
            guard let data = try contents(named: there, in: folder, atMost: file.bytes),
                  LampWritingImport.fingerprint(data) == file.digest
            else { return .changed }
            do {
                try WorkspaceTextFileStore.moveToTrash(
                    workspace.appendingPathComponent(there), in: workspace, expectingBytes: data, trash: trash
                )
            } catch is WorkspaceTextFileStore.TrashRefusal {
                return .changed
            }
            return .removed
        case .source:
            guard var ledger = WorkspaceFileLedger.loadIfReadable(in: workspace) else {
                if let opened { close(opened) }
                throw WorkspaceFileLedger.UnreadableLedger()
            }
            let act = ledger.contextActs()[file.name]
            guard let folder = opened else { return act.map { $0 == .leaving ? .gone : .notHere } ?? .gone }
            defer { close(folder) }
            var info = stat()
            guard fstatat(folder, "context", &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                guard errno == ENOENT else { throw failed(errno) }
                return act.map { $0 == .leaving ? .gone : .notHere } ?? .gone
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { return .changed }
            let context = workspace.appendingPathComponent("context", isDirectory: true)
            // Exactly where it was placed, as the disk spelled it then:
            // nothing is looked for by folding, so a file of another
            // spelling is never taken for it.
            let name = file.name
            let path = context.appendingPathComponent(name).path
            var probe = stat()
            // A local import can have a name that cannot answer an offload.
            if let act, act != .leaving, !LampWorkspaceSources.isReadableSource(name, in: workspace) {
                return .notHere
            }
            guard lstat(path, &probe) == 0 else {
                if errno == ENOENT { return .gone }
                throw failed(errno)
            }
            // Read only a file of the size added: anything else has changed.
            guard probe.st_mode & S_IFMT == S_IFREG, Int64(probe.st_size) == file.bytes,
                  let verified = VerifiedSource.verify(relativePath: name, inContext: context),
                  verified.digest == file.digest
            else { return .changed }
            do {
                try WorkspaceContextFileStore.unlink(verified, libraryRootURL: libraryRootURL)
            } catch {
                // The unlink comes before pruning the shared object: a
                // failure after it leaves the source gone, and its removal
                // is still recorded.
                if LampWorkspaceSync.isHere(name, inContextOf: workspace) { throw error }
            }
            // Empty folders are left where they are: they may be the
            // writer's own.
            try recordRemoval(of: name, in: workspace, ledger: &ledger, libraryRootURL: libraryRootURL)
            return .removed
        }
    }

    /// The act that means "delete it everywhere", as the pane's removal
    /// records it: without it, a source already published comes back at the
    /// next pass. A failure throws, and the undo keeps its record and says
    /// so; asked again, it finds the source gone and records nothing, so a
    /// published source comes back on the next pass rather than be lost.
    @WritingWorkspaceFiles
    private static func recordRemoval(
        of name: String, in workspace: URL, ledger: inout WorkspaceFileLedger, libraryRootURL: URL
    ) throws {
        let deletion = ledger.recordDeletion(of: WorkspaceFileLedger.contextKey(name))
        if let member = try? LampWritingWorkspaceLayout.contextPath(folder: workspace.lastPathComponent, relativePath: name) {
            try LampSyncRemovedModules.update(inLibraryAt: libraryRootURL) { $0.record(member, at: deletion) }
        }
        try ledger.save(in: workspace)
    }

    /// A plain file's bytes in `folder`, opened with no link followed, if it
    /// holds no more than `limit`. Throws where it cannot be opened for any
    /// reason but being a link.
    private static func contents(named name: String, in folder: Int32, atMost limit: Int64) throws -> Data? {
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else {
            if errno == ELOOP { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
            if count < 0 { return nil }
            if count == 0 { return data }
            data.append(buffer, count: count)
            if Int64(data.count) > limit { return nil }
        }
    }

    /// Whether the writing's workspace holds any document or source: a
    /// document at its top, any file under its context folder, or a source
    /// let go to the server or asked back.
    @WritingWorkspaceFiles
    public static func holdsFiles(writingID: String, libraryRootURL: URL) -> Bool {
        let workspace = LampWritingWorkspace.url(libraryRootURL: libraryRootURL, writingID: writingID)
        let fileManager = FileManager.default
        // A workspace that is there and cannot be read could hold anything:
        // it holds, and the writing is kept.
        guard let names = try? fileManager.contentsOfDirectory(atPath: workspace.path) else {
            var info = stat()
            return !(lstat(workspace.path, &info) != 0 && errno == ENOENT)
        }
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
        guard lstat(context.path, &info) == 0 else { return errno != ENOENT }
        guard info.st_mode & S_IFMT == S_IFDIR else { return false }
        var unreadable = false
        guard let walk = fileManager.enumerator(
            at: context, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [], errorHandler: { _, _ in unreadable = true; return false }
        ) else { return true }
        for case let url as URL in walk {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { walk.skipDescendants(); continue }
            if values?.isRegularFile == true { return true }
        }
        return unreadable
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

    @TaskLocal static var beforeDocumentPlacement: (@Sendable (URL) throws -> Void)?

    @WritingWorkspaceFiles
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
        // Short whatever the name: a name near the longest a file may have
        // would not fit with a suffix.
        let draft = ".lamp-import-\(UUID().uuidString)"
        let out = openat(folder, draft, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard out >= 0 else { throw refusal("Lamp couldn\u{2019}t write \(file.name) in this writing.") }
        let wrote = data.withUnsafeBytes { write(out, $0.baseAddress, $0.count) }
        close(out)
        guard wrote == data.count else {
            unlinkat(folder, draft, 0)
            throw refusal("Lamp couldn\u{2019}t write \(file.name) in this writing.")
        }
        let url = workspace.appendingPathComponent(file.name)
        do {
            try LampWritingDocumentStore.placeExclusively(
                data, at: url, source: .imported
            ) {
                try beforeDocumentPlacement?(url)
                guard renameatx_np(folder, draft, folder, file.name, UInt32(RENAME_EXCL)) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        } catch {
            unlinkat(folder, draft, 0)
            guard (error as? POSIXError)?.code == .EEXIST else {
                throw refusal("Lamp couldn\u{2019}t put \(file.name) in this writing.")
            }
            return held(file, digest: digest, in: folder, named: file.name)
        }
        return .added(placedAs: file.name)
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

    /// The library's shared objects folder, opened from the library one
    /// part at a time with no link followed, made where missing.
    private static func openObjects(libraryRootURL: URL) throws -> Int32 {
        var folder = open(libraryRootURL.standardizedFileURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { throw refusal("Lamp couldn\u{2019}t open the library.") }
        for part in ["AgentWorkspaces", ".ContextObjects"] {
            var next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0, errno == ENOENT, mkdirat(folder, part, 0o755) == 0 || errno == EEXIST {
                next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            close(folder)
            guard next >= 0 else { throw refusal("The library\u{2019}s \(part) is not a plain folder, so Lamp added nothing.") }
            folder = next
        }
        return folder
    }

    private static func addSource(
        _ file: LampWritingImportWorkspaceFile, digest: String, workspace: URL, libraryRootURL: URL
    ) throws -> LampWritingImportWorkspaceAddition {
        let objects = try openObjects(libraryRootURL: libraryRootURL)
        defer { close(objects) }
        let temporary = ".import-\(UUID().uuidString)"
        defer { unlinkat(objects, temporary, 0) }

        // Copied from the one open, bytes and extended attributes, into the
        // objects folder by its descriptor, never more than its limit.
        let copied: Bool = try file.withOpenFile { source in
            var info = stat()
            guard fstat(source, &info) == 0 else { throw refusal("\(file.path) could not be read.") }
            guard Int64(info.st_size) <= file.byteLimit else { return false }
            let out = openat(objects, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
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
        let check = openat(objects, temporary, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard check >= 0 else { throw refusal("Lamp couldn\u{2019}t read back its copy of \(file.path).") }
        let copiedDigest = try WritingImportWorkspaceState.digest(of: check, limit: file.byteLimit)
        let readOnly = fchmod(check, 0o444) == 0
        close(check)
        guard readOnly else { throw refusal("Lamp couldn\u{2019}t make its copy of \(file.path) read-only.") }
        guard let copiedDigest else { return tooLarge }
        guard copiedDigest == digest else {
            throw refusal("\(file.path) changed after the import was planned, so Lamp did not add it.")
        }

        // One object per bytes, shared by every workspace holding them.
        if renameatx_np(objects, temporary, objects, digest, UInt32(RENAME_EXCL)) != 0 {
            guard errno == EEXIST else { throw refusal("Lamp couldn\u{2019}t keep \(file.path) in the library.") }
            // Not blocking, and a regular file before any read: anything
            // else there must not hold the workspaces' owner.
            let existing = openat(objects, digest, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard existing >= 0 else { throw refusal("A shared copy of \(file.path) could not be read.") }
            defer { close(existing) }
            var kind = stat()
            guard fstat(existing, &kind) == 0, kind.st_mode & S_IFMT == S_IFREG else {
                throw refusal("A shared context object is not a plain file.")
            }
            // Read no more than the file's own size: the object holds these
            // bytes, or it is not the one to link.
            guard try WritingImportWorkspaceState.digest(of: existing, limit: file.bytes) == digest else {
                throw refusal("A shared context object failed its integrity check.")
            }
            // Read-only before it is linked again, as the pane's add makes
            // it: a writable object would let an edit through one workspace
            // change every workspace that holds it.
            guard kind.st_mode & 0o222 == 0 || fchmod(existing, 0o444) == 0 else {
                throw refusal("Lamp couldn\u{2019}t make a shared copy of \(file.path) read-only.")
            }
        }

        // The folder it lands in, opened from the workspace one part at a
        // time, split on the slash scalar, with no link followed, made
        // where missing.
        var parts = ["context"] + LampWritingImportWorkspaceFiles.pathParts(file.name)
        let name = parts.removeLast()
        var folder: Int32
        switch LampWorkspaceFile.openWorkspace(workspace, creating: true) {
        case .success(let opened): folder = opened
        case .failure: throw refusal("Lamp couldn\u{2019}t open the writing\u{2019}s folder, so it added nothing.")
        }
        // Each folder as the disk spells it, found or made: where undo will
        // look, exactly.
        var spelled: [String] = []
        for part in parts {
            guard part != ".", part != ".." else { close(folder); throw refusal("\(file.name) is not a path Lamp places.") }
            spelled.append(WritingImportWorkspaceState.entry(exactly: part, in: folder)
                ?? WritingImportWorkspaceState.entry(foldingTo: part, in: folder) ?? part)
            var next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0, errno == ENOENT, mkdirat(folder, part, 0o755) == 0 || errno == EEXIST {
                next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            }
            close(folder)
            guard next >= 0 else {
                return .nameTaken("\(part) in the writing\u{2019}s workspace is not a plain folder, so nothing was added under it.")
            }
            folder = next
        }
        defer { close(folder) }
        let placed = (spelled.dropFirst() + [name]).joined(separator: "/")
        if linkat(objects, digest, folder, name, 0) == 0 { return .added(placedAs: placed) }
        let failure = errno
        if failure == EEXIST { return held(file, digest: digest, in: folder, named: name) }
        // A volume without hard links: a read-only copy of its own, placed
        // as exclusively.
        let draft = ".lamp-context-\(UUID().uuidString)"
        let source = openat(objects, digest, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard source >= 0 else { throw refusal("Lamp couldn\u{2019}t add \(file.name) to the writing\u{2019}s sources.") }
        defer { close(source) }
        var kind = stat()
        guard fstat(source, &kind) == 0, kind.st_mode & S_IFMT == S_IFREG else {
            throw refusal("A shared context object is not a plain file.")
        }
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
        return .added(placedAs: placed)
    }

}

