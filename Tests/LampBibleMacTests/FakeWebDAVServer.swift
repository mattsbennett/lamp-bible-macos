import Foundation
import LampBibleMacSupport
import LampCore
import LampModuleKit
@testable import LampBibleMac

/// A WebDAV server held in memory, for driving `LibrarySyncController`
/// through whole passes: its offloads and its Move included.
///
/// As faithful as the controller needs, and no more:
/// - by default every file has a strong, quoted ETag, the same from a listing, a
///   revision check and a read, so a conditional write is confirmed at once
///   rather than after core's patience runs out;
/// - a conditional write or delete the server refuses throws
///   `LampSyncError.remoteChanged`, as the real client does;
/// - a listing is one level deep, with the folder's own entry left out and
///   each entry's path carrying a share prefix, as a Synology's does;
/// - a folder exists while anything is under it;
/// - a request whose task is cancelled fails, and changes nothing.
///
/// It also records every connection made to it, with the credentials it
/// was made with, and every request, and runs a test's hook before each one.
final class FakeWebDAVServer: @unchecked Sendable {
    /// A request, as the hook and the log see it.
    struct Request: Sendable, Equatable {
        enum Method: String, Sendable {
            /// `read(path:)`: what a pass downloads with.
            case get
            /// `read(path:into:)`: what an offload's read-back is.
            case streamedGet
            case prefixGet
            case revision
            case list
            case put
            case delete
        }

        let method: Method
        let path: String

        var isAReadBack: Bool {
            method == .streamedGet && path.contains("/Context/")
        }
    }

    struct Connection: Sendable, Hashable {
        let url: URL
        let username: String?
        let password: String?
    }

    private let lock = NSLock()
    private var files: [String: (data: Data, etag: String)] = [:]
    private var nextTag = 1
    private var untaggedDownloads = Set<String>()

    func omitDownloadTag(for path: String) {
        lock.withLock { _ = untaggedDownloads.insert(normalized(path)) }
    }
    private var outOfDate: [String: LampSyncRemoteFile] = [:]

    /// Reads of `path` give this copy until told otherwise, whatever is there.
    func answer(_ path: String, with old: LampSyncRemoteFile?) {
        lock.withLock { outOfDate[normalized(path)] = old }
    }
    private var _connections: [Connection] = []
    private var _requests: [Request] = []
    private var _hook: (@Sendable (Request) async throws -> Void)?
    private var _storeHook: (@Sendable () -> Void)?

    /// The share prefix a listing's paths carry.
    static let sharePrefix = "/dav/"

    var connections: [Connection] { lock.withLock { _connections } }
    var requests: [Request] { lock.withLock { _requests } }
    /// The sources read whole, in order: an offload's read-backs, and a
    /// Download's fetches. The bundle is read the same way, so it is left
    /// out.
    var readBacks: [String] {
        requests.filter(\.isAReadBack).map(\.path)
    }
    /// Passes that reached the server: each lists the notes folder once.
    var passes: Int {
        requests.filter { $0.method == .list && $0.path == "Notes" }.count
    }
    var writes: [Request] {
        requests.filter { $0.method == .put || $0.method == .delete }
    }

    /// Runs before every request, and may throw to fail it. Called off the
    /// main actor; change main-actor state with `await MainActor.run`.
    func onRequest(_ hook: (@Sendable (Request) async throws -> Void)?) {
        lock.withLock { _hook = hook }
    }

    /// Runs whenever the controller makes a store for this server.
    func onStore(_ hook: (@Sendable () -> Void)?) {
        lock.withLock { _storeHook = hook }
    }

    /// The store a connection to `url` with `credentials` gets: the one the
    /// controller's `makeWebDAVStore` hands out.
    func store(at url: URL, credentials: LampWebDAVCredentials?) -> any LampSyncRemoteStore {
        lock.withLock {
            _connections.append(Connection(
                url: url, username: credentials?.username, password: credentials?.password
            ))
        }
        lock.withLock { _storeHook }?()
        return Store(server: self)
    }

    // MARK: What another device does

    /// Writes `data` at `path` as another device would: a new ETag.
    func put(_ data: Data, at path: String) {
        lock.withLock { _ = store(data, at: normalized(path)) }
    }

    func remove(_ path: String) {
        lock.withLock { _ = files.removeValue(forKey: normalized(path)) }
    }

    func data(at path: String) -> Data? {
        lock.withLock { files[normalized(path)]?.data }
    }

    func revision(at path: String) -> String? {
        lock.withLock { files[normalized(path)]?.etag }
    }

    var paths: [String] { lock.withLock { files.keys.sorted() } }

    // MARK: The store

    private func normalized(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// Under the lock.
    private func store(_ data: Data, at path: String) -> String {
        let etag = "\"fake-\(nextTag)\""
        nextTag += 1
        files[path] = (data, etag)
        return etag
    }

    private func perform<T>(_ request: Request, _ body: () throws -> T) async throws -> T {
        // As URLSession treats a cancelled task: a new request is never sent,
        // and one under way ends.
        if Task.isCancelled { throw URLError(.cancelled) }
        let hook = lock.withLock {
            _requests.append(request)
            return _hook
        }
        try await hook?(request)
        if Task.isCancelled { throw URLError(.cancelled) }
        return try lock.withLock(body)
    }

    private func admits(_ condition: LampSyncWriteCondition, at path: String) -> Bool {
        switch condition {
        case .unconditional: true
        case .ifAbsent: files[path] == nil
        // As a server compares If-Match: the tag exactly, strong only.
        case .ifRevision(let revision):
            files[path].map { $0.etag == revision && !revision.hasPrefix("W/") } ?? false
        }
    }

    fileprivate func list(_ directory: String) async throws -> [LampSyncRemoteEntry]? {
        let folder = normalized(directory)
        return try await perform(Request(method: .list, path: folder)) {
            let prefix = folder.isEmpty ? "" : folder + "/"
            var entries: [String: LampSyncRemoteEntry] = [:]
            var found = folder.isEmpty
            for (path, file) in files where path.hasPrefix(prefix) {
                found = true
                let rest = path.dropFirst(prefix.count)
                guard let first = rest.split(separator: "/", omittingEmptySubsequences: true).first
                else { continue }
                let name = String(first)
                let isDirectory = rest.count > first.count
                let full = Self.sharePrefix + prefix + name + (isDirectory ? "/" : "")
                if isDirectory {
                    entries[name] = entries[name] ?? LampSyncRemoteEntry(
                        path: full, name: name, isDirectory: true,
                        revision: nil, modifiedAt: nil, size: nil
                    )
                } else {
                    entries[name] = LampSyncRemoteEntry(
                        path: full, name: name, isDirectory: false,
                        revision: file.etag, modifiedAt: nil, size: Int64(file.data.count)
                    )
                }
            }
            return found ? entries.values.sorted { $0.name < $1.name } : nil
        }
    }

    fileprivate func read(_ path: String, as method: Request.Method) async throws -> LampSyncRemoteFile? {
        let path = normalized(path)
        return try await perform(Request(method: method, path: path)) {
            outOfDate[path] ?? files[path].map { LampSyncRemoteFile(data: $0.data, revision: untaggedDownloads.contains(path) ? nil : $0.etag) }
        }
    }

    fileprivate func revision(_ path: String) async throws -> String? {
        let path = normalized(path)
        return try await perform(Request(method: .revision, path: path)) { files[path]?.etag }
    }

    fileprivate func write(
        _ data: Data, to path: String, condition: LampSyncWriteCondition
    ) async throws -> String? {
        let path = normalized(path)
        return try await perform(Request(method: .put, path: path)) {
            guard admits(condition, at: path) else { throw LampSyncError.remoteChanged }
            return store(data, at: path)
        }
    }

    fileprivate func delete(_ path: String, condition: LampSyncWriteCondition) async throws {
        let path = normalized(path)
        try await perform(Request(method: .delete, path: path)) {
            if case .unconditional = condition {} else {
                guard admits(condition, at: path) else { throw LampSyncError.remoteChanged }
            }
            files.removeValue(forKey: path)
        }
    }

    private struct Store: LampSyncRemoteStore {
        let server: FakeWebDAVServer

        func list(directory: String) async throws -> [LampSyncRemoteEntry]? {
            try await server.list(directory)
        }

        func read(path: String) async throws -> LampSyncRemoteFile? {
            try await server.read(path, as: .get)
        }

        func read(path: String, into url: URL) async throws -> LampSyncDownloadedFile? {
            guard let file = try await server.read(path, as: .streamedGet) else { return nil }
            try file.data.write(to: url, options: .atomic)
            return LampSyncDownloadedFile(url: url, revision: file.revision)
        }

        func readPrefix(path: String, count: Int) async throws -> LampSyncRemoteFile? {
            guard let file = try await server.read(path, as: .prefixGet) else { return nil }
            return LampSyncRemoteFile(data: file.data.prefix(max(count, 0)), revision: file.revision)
        }

        func revision(path: String) async throws -> String? {
            try await server.revision(path)
        }

        func write(_ data: Data, to path: String, condition: LampSyncWriteCondition) async throws -> String? {
            try await server.write(data, to: path, condition: condition)
        }

        func write(fileAt url: URL, to path: String, condition: LampSyncWriteCondition) async throws -> String? {
            try await server.write(Data(contentsOf: url), to: path, condition: condition)
        }

        func delete(path: String, condition: LampSyncWriteCondition) async throws {
            try await server.delete(path, condition: condition)
        }
    }
}

/// What a locked keychain throws, as far as these tests need.
struct KeychainLocked: Error {}

/// A password store for the controller that is never the keychain.
final class FakeSyncPasswords: @unchecked Sendable {
    private let lock = NSLock()
    private var _password: String?
    private var _server: String?
    private var _onRead: (@Sendable () -> Void)?
    private var _unreadable = false
    private var _refusesToStore = false
    private var _reads = 0
    private var _writes: [String] = []

    init(_ password: String? = nil) { _password = password }

    var password: String? {
        get { lock.withLock { _password } }
        set { lock.withLock { _password = newValue } }
    }

    /// The server the password names, nil for one an earlier version kept.
    var server: String? {
        get { lock.withLock { _server } }
        set { lock.withLock { _server = newValue } }
    }

    /// Runs as the password is read, before it is given.
    var onRead: (@Sendable () -> Void)? {
        get { lock.withLock { _onRead } }
        set { lock.withLock { _onRead = newValue } }
    }

    /// A keychain that is locked or refused: `read` throws, `peek` is nil.
    var unreadable: Bool {
        get { lock.withLock { _unreadable } }
        set { lock.withLock { _unreadable = newValue } }
    }

    /// A keychain that lets none be stored.
    var refusesToStore: Bool {
        get { lock.withLock { _refusesToStore } }
        set { lock.withLock { _refusesToStore = newValue } }
    }

    var reads: Int { lock.withLock { _reads } }
    var writes: [String] { lock.withLock { _writes } }

    var seam: SyncPasswords {
        SyncPasswords(
            read: { [self] in
                onRead?()
                return try lock.withLock {
                    _reads += 1
                    if _unreadable { throw KeychainLocked() }
                    return SyncPasswords.Kept(password: _password ?? "", server: _server)
                }
            },
            peek: { [self] in lock.withLock { _unreadable ? nil : _password.map { .init(password: $0, server: _server) } } },
            set: { [self] password, server in
                try lock.withLock {
                    if _refusesToStore { throw KeychainLocked() }
                    _writes.append(password)
                    _password = password.isEmpty ? nil : password
                    _server = password.isEmpty ? nil : server
                }
            },
            stored: { [self] in
                lock.withLock { _unreadable ? nil : _password == nil ? .notSet : .kept(server: _server) }
            }
        )
    }
}
