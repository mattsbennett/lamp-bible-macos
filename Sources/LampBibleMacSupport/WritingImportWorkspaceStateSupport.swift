import CryptoKit
import Darwin
import Foundation
import LampCore
import LampModuleKit

/// What already holds the landing name of a file a writing import would add
/// to a writing's workspace, read from the disk with no link followed.
///
/// The one reading of it, for both the app, which plans and adds, and the
/// helper, which plans an agent's import before writing it down. It writes
/// nothing. A name is compared as the disk compares names: decomposed and
/// case folded, so `Outline.md` holds `outline.md`.
public enum WritingImportWorkspaceState {
    /// A name as the disk compares it.
    static func fold(_ name: String) -> String {
        name.decomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
    }

    /// The writing's workspace folder, opened from the library one part at
    /// a time with no link followed, or why not: nil where it is not there.
    static func openWorkspace(writingID: String, libraryRootURL: URL) throws -> Int32? {
        var folder = open(libraryRootURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { return nil }
        for part in LampWritingWorkspace.steps(writingID: writingID).split(separator: "/").map(String.init) {
            let next = openat(folder, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let failure = errno
            close(folder)
            guard next >= 0 else {
                if failure == ENOENT { return nil }
                throw Refusal.notAPlainFolder
            }
            folder = next
        }
        return folder
    }

    enum Refusal: Error { case notAPlainFolder }

    /// The source's path under the context folder as the disk spells it,
    /// each part found by folding as the disk does, so a source that landed
    /// under an existing `Research` folder is named `Research/…`, as sync
    /// names it. Nil where a part is missing or not a plain folder.
    static func spelling(ofSource name: String, inContext context: Int32) -> String? {
        var folder = dup(context)
        defer { close(folder) }
        var found: [String] = []
        let parts = LampWritingImportWorkspaceFiles.pathParts(name)
        for (index, part) in parts.enumerated() {
            // The name as written first: on a volume that does not fold
            // case, `research` beside `Research` is the one the import made.
            guard let there = entry(exactly: part, in: folder) ?? entry(foldingTo: part, in: folder) else { return nil }
            found.append(there)
            if index == parts.count - 1 { break }
            let next = openat(folder, there, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return nil }
            close(folder)
            folder = next
        }
        return found.joined(separator: "/")
    }

    /// The entry in `folder` named exactly `name`, if any.
    static func entry(exactly name: String, in folder: Int32) -> String? {
        let copy = dup(folder)
        guard copy >= 0, let directory = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            return nil
        }
        defer { closedir(directory) }
        // A duplicate shares the folder's read position: from the start,
        // whatever an earlier listing of the same folder left.
        rewinddir(directory)
        while let item = readdir(directory) {
            let found = withUnsafePointer(to: item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(item.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if found == name { return found }
        }
        return nil
    }

    /// The entry in `folder` whose name folds to `name`'s, if any.
    static func entry(foldingTo name: String, in folder: Int32) -> String? {
        let wanted = fold(name)
        let copy = dup(folder)
        guard copy >= 0, let directory = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            return nil
        }
        defer { closedir(directory) }
        // A duplicate shares the folder's read position: from the start,
        // whatever an earlier listing of the same folder left.
        rewinddir(directory)
        while let item = readdir(directory) {
            let found = withUnsafePointer(to: item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(item.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if found != ".", found != "..", fold(found) == wanted { return found }
        }
        return nil
    }

    /// Whether `name` in `folder` is a plain file holding exactly the bytes
    /// whose SHA-256 is `digest`, `bytes` long. A file of another size is
    /// not read.
    static func holds(digest: String?, bytes: Int64, named name: String, in folder: Int32) -> Bool {
        guard let digest else { return false }
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
              Int64(info.st_size) == bytes else { return false }
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return false }
        defer { close(file) }
        return (try? Self.digest(of: file, limit: bytes)) == digest
    }

    /// The SHA-256 of a descriptor's bytes as hex, at most `limit`: nil past
    /// it.
    static func digest(of file: Int32, limit: Int64) throws -> String? {
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var total: Int64 = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
            if count < 0 { throw CocoaError(.fileReadUnknown) }
            if count == 0 { break }
            total += Int64(count)
            if total > limit { return nil }
            hasher.update(data: buffer[0..<count])
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// What holds the file's landing name in the writing's workspace.
    ///
    /// `offloaded` holds the folded paths, under the context folder, of the
    /// sources let go to the server or asked back: not on the disk, and
    /// still theirs. A source landing on one, inside one, or holding one
    /// under it is taken.
    public static func state(
        of file: LampWritingImportWorkspaceFile, writingID: String, libraryRootURL: URL,
        offloaded: Set<String>
    ) -> LampWritingImportWorkspaceState {
        let workspace: Int32?
        do {
            workspace = try openWorkspace(writingID: writingID, libraryRootURL: libraryRootURL)
        } catch {
            return .taken("The writing\u{2019}s folder is not a plain folder, so Lamp adds nothing to it.")
        }
        guard let workspace else { return .free }
        defer { close(workspace) }
        switch file.kind {
        case .document:
            guard let there = entry(foldingTo: file.name, in: workspace) else { return .free }
            return holds(digest: file.digest, bytes: file.bytes, named: there, in: workspace)
                ? .sameBytes
                : .taken("The writing\u{2019}s workspace already has a different \(there). It was left as it is.")
        case .source:
            let landing = fold(file.name)
            if offloaded.contains(where: { $0 == landing || $0.hasPrefix(landing + "/") || landing.hasPrefix($0 + "/") }) {
                return .taken("A source of the writing at \(file.name), or around it, is on the server and not on this Mac. It was left as it is.")
            }
            var folder = dup(workspace)
            defer { close(folder) }
            let parts = ["context"] + LampWritingImportWorkspaceFiles.pathParts(file.name)
            for (index, part) in parts.enumerated() {
                guard let there = entry(foldingTo: part, in: folder) else { return .free }
                var info = stat()
                guard fstatat(folder, there, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return .free }
                if index == parts.count - 1 {
                    return holds(digest: file.digest, bytes: file.bytes, named: there, in: folder)
                        ? .sameBytes
                        : .taken("The writing\u{2019}s sources already have a different \(file.name). It was left as it is.")
                }
                // Said from the workspace's top: at the first part, the
                // obstruction is the sources' own folder.
                let held = parts[0...index].joined(separator: "/")
                guard info.st_mode & S_IFMT == S_IFDIR else {
                    return .taken("\(held) in the writing\u{2019}s workspace is not a plain folder, so nothing is added under it.")
                }
                let next = openat(folder, there, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else {
                    return .taken("\(held) in the writing\u{2019}s workspace could not be opened, so nothing is added under it.")
                }
                close(folder)
                folder = next
            }
            return .free
        }
    }
}

/// The helper's workspace for planning an agent's import: it reads what
/// holds each name, and adds nothing, since only Lamp adds, after the
/// person's review.
///
/// It cannot read this Mac's record of the sources let go to the server,
/// which lives in sync's code the helper is not built with, so a name held
/// by an offloaded source reads free here. Lamp's own plan, which the
/// review shows, knows them, and leaves such a name alone.
public struct LampMacWritingImportWorkspacePlanner: LampWritingImportWorkspace {
    public let libraryRootURL: URL

    public init(libraryRootURL: URL) {
        self.libraryRootURL = libraryRootURL
    }

    public var workspaceRefusal: String? { nil }

    public func workspaceState(
        of file: LampWritingImportWorkspaceFile, writingID: String
    ) async throws -> LampWritingImportWorkspaceState {
        WritingImportWorkspaceState.state(
            of: file, writingID: writingID, libraryRootURL: libraryRootURL, offloaded: []
        )
    }

    public func addImportedWorkspaceFile(
        _ file: LampWritingImportWorkspaceFile, writingID: String
    ) async throws -> LampWritingImportWorkspaceAddition {
        .nameTaken("Only Lamp adds a writing\u{2019}s documents and sources, once the person has reviewed them.")
    }

    public func removeImportedWorkspaceFile(
        _ file: LampWritingImportUndo.WorkspaceFile
    ) async throws -> LampWritingImportWorkspaceRemoval {
        .notHere
    }

    public func workspaceHoldsFiles(writingID: String) async throws -> Bool {
        true
    }
}
