import Foundation
import LampCore
import LampModuleKit
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// The library's one access-policy file follows the settings and the modules
/// (record 0110): `LibraryModel` is its only writer, and after every change
/// the file is what `agentAccessPolicy` says, written by the time the change
/// settles. Before, each window wrote its own policy, and hiding a
/// translation with no writing open left the file allowing it.
@MainActor
struct AgentAccessPolicyFileTests {
    private func translation(_ id: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("\(id).lamp")
        _ = try LampModuleCompiler().compile(
            data: Data(#"""
            {"meta": {"schemaVersion": "1.0", "id": "\#(id)", "type": "translation", "name": "\#(id)", "abbreviation": "\#(id)", "language": "en"},
             "books": [{"id": "John", "name": "John", "number": 43, "testament": "NT", "chapters": [{"chapter": 1, "verses": [{"v": 1, "content": {"text": "In the beginning"}}]}]}]}
            """#.utf8),
            sourceFilename: "\(id).json",
            destinationURL: url
        )
        return url
    }

    @Test func theFileIsThePolicyAfterEveryChange() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-policy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
        let library = LampLibrary(rootURL: libraryRoot)
        _ = try await library.install(from: try translation("ONE", in: root))
        let temporary = TemporaryDefaults("lamp.policy.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
        defaults.set(true, forKey: AIFeatures.key)
        let file = LampAgentAccessPolicyFile.url(libraryRootURL: libraryRoot)

        let model = LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil)
        // Nothing before the modules load: a policy of enabled modules would
        // allow none.
        #expect(!FileManager.default.fileExists(atPath: file.path))
        await model.refreshNow()

        /// The file, once it says `expected`, within a second: a preference
        /// is settled on the next turn.
        func written(_ expected: LampAgentAccessPolicy, _ comment: Comment) async throws {
            for _ in 0..<100 {
                if (try? LampAgentAccessPolicyFile.read(from: file)) == expected { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(try LampAgentAccessPolicyFile.read(from: file) == expected, comment)
            #expect(try LampAgentAccessPolicyFile.read(from: file) == model.agentAccessPolicy, comment)
        }
        try await written(.init(allowedModuleIDs: ["ONE"]), "loaded")

        model.setModuleHidden("ONE", hidden: true)
        try await written(.init(allowedModuleIDs: []), "hidden")
        model.setModuleHidden("ONE", hidden: false)
        try await written(.init(allowedModuleIDs: ["ONE"]), "unhidden")

        _ = try await library.install(from: try translation("TWO", in: root))
        await model.refreshNow()
        try await written(.init(allowedModuleIDs: ["ONE", "TWO"]), "installed")

        defaults.set(AgentModuleAccessScope.allInstalledModules.rawValue, forKey: "agent.moduleAccess.scope")
        try await written(.init(), "every module")
        defaults.set(true, forKey: "agent.moduleAccess.personal")
        try await written(.init(includesPersonalContent: true), "personal")
        defaults.set(false, forKey: AIFeatures.key)
        try await written(.disabled, "AI off")

        // A write that fails leaves the file as it was.
        defaults.set(true, forKey: AIFeatures.key)
        try await written(.init(includesPersonalContent: true), "AI on")
        let before = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defaults.set(false, forKey: "agent.moduleAccess.personal")
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try Data(contentsOf: file) == before)
        // And says so, for Test Module Tools not to call the old file Ready.
        #expect(throws: (any Error).self) { try model.publishAgentAccessPolicy() }
    }

    /// Revocation first: a file an earlier run left allowing every module is
    /// turned off as the model is made, before any module is read, when the
    /// AI features or module access are off now.
    @Test func aRevocationIsWrittenBeforeTheModulesLoad() throws {
        for (ai, access) in [(false, true), (true, false)] {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lamp-revoke-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let libraryRoot = root.appendingPathComponent("Library", isDirectory: true)
            let file = LampAgentAccessPolicyFile.url(libraryRootURL: libraryRoot)
            try LampAgentAccessPolicyFile.encoded(.init(), libraryRootURL: libraryRoot).write(to: file)
            let temporary = TemporaryDefaults("lamp.revoke.")
            defer { temporary.remove() }
            let defaults = temporary.defaults
            defaults.set(ai, forKey: AIFeatures.key)
            defaults.set(access, forKey: "agent.moduleAccess.enabled")
            let model = LibraryModel(
                library: LampLibrary(rootURL: libraryRoot), defaults: defaults, agentApplicationSupportURL: nil
            )
            #expect(model.modules.isEmpty)
            #expect(try LampAgentAccessPolicyFile.read(from: file).isEnabled == false, "AI \(ai), access \(access)")
        }
    }

    /// The descriptor that lets outside apps in goes out only beside a policy
    /// written now; where that write waits for the modules or fails, it goes
    /// out with every switch off, and one granting nothing always goes out.
    /// A writing's preparation likewise starts no helper on an older file.
    @Test func accessIsGrantedOnlyBesideAWrittenPolicy() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-grant-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        let folder = root.appendingPathComponent("Lamp", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: root)
        }
        let libraryRoot = folder.appendingPathComponent("Library", isDirectory: true)
        let library = LampLibrary(rootURL: libraryRoot)
        _ = try await library.install(from: try translation("ONE", in: root))
        let temporary = TemporaryDefaults("lamp.grant.")
        defer { temporary.remove() }
        let defaults = temporary.defaults
        defaults.set(true, forKey: AIFeatures.key)
        let model = LibraryModel(library: library, defaults: defaults, agentApplicationSupportURL: nil)
        let file = LampAgentAccessPolicyFile.url(libraryRootURL: libraryRoot)
        func publish(granting: Bool) throws -> LampAgentDescriptor {
            AgentModuleAccessPreferences.publishDescriptor(
                model: model, bundledModulesArchiveURL: nil,
                allowsExternalApps: granting, allowsExternalWriting: granting,
                allowsExternalReadingPlans: granting, allowsWritingStarts: granting,
                skillsTurnedOff: [], applicationSupportURL: support
            )
            return try LampAgentDescriptorStore.read(inApplicationSupport: support)
        }

        // The modules unread, the allowlist waits, and so does the grant.
        let waiting = try publish(granting: true)
        #expect(!waiting.allowsExternalApps && !waiting.allowsExternalWriting && !waiting.allowsWritingStarts)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        await #expect(throws: LibraryModel.AgentAccessPolicyNotPublished.self) {
            _ = try await WritingChatTurns.prepare(
                writingID: "light", draft: "", context: "", libraryModel: model, bundledModulesArchiveURL: nil
            )
        }
        #expect(!FileManager.default.fileExists(atPath: libraryRoot.appendingPathComponent("AgentWorkspaces").path))

        // Written, it is granted, naming the file written.
        await model.refreshNow()
        let granted = try publish(granting: true)
        #expect(granted.allowsExternalApps && granted.allowsWritingStarts)
        #expect(granted.policyURL.standardizedFileURL == file.standardizedFileURL)
        #expect(try LampAgentAccessPolicyFile.read(from: file) == .init(allowedModuleIDs: ["ONE"]))

        // A write that fails takes the grant back; one granting nothing still
        // goes out.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        model.setModuleHidden("ONE", hidden: true)
        #expect(try !publish(granting: true).allowsExternalApps)
        try FileManager.default.removeItem(at: LampAgentDescriptorStore.url(inApplicationSupport: support))
        #expect(try !publish(granting: false).allowsExternalApps)
    }
}
