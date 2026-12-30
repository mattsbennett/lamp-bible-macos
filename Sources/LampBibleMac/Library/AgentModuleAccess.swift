import Foundation
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import LampCore

enum AgentModuleAccessScope: String, CaseIterable, Identifiable {
    case enabledModules
    case allInstalledModules

    var id: Self { self }

    var title: String {
        switch self {
        case .enabledModules: "Enabled Modules"
        case .allInstalledModules: "All Installed Modules"
        }
    }
}

enum AgentModuleAccessPreferences {
    static func policy(
        isEnabled: Bool,
        scope: AgentModuleAccessScope,
        includesPersonalContent: Bool,
        modules: [LampInstalledModule],
        editableModuleIDs: [String],
        hiddenModuleIDs: Set<String>
    ) -> LampAgentAccessPolicy {
        var allowedModuleIDs: Set<String>?
        if scope == .enabledModules {
            allowedModuleIDs = Set(
                modules.lazy.filter { !hiddenModuleIDs.contains($0.id) }.map(\.id)
            )
            if includesPersonalContent {
                allowedModuleIDs?.formUnion(editableModuleIDs)
                allowedModuleIDs?.formUnion([
                    "personal-devotionals", "personal-notes", "personal-highlights",
                ])
            }
        }
        return LampAgentAccessPolicy(
            isEnabled: isEnabled,
            allowedModuleIDs: allowedModuleIDs,
            includesPersonalContent: includesPersonalContent
        )
    }

    /// What stands for the helper in a test, whose process has none beside it.
    static var helperForTesting: URL?

    static var mcpHelperExecutableURL: URL? {
        if let helperForTesting { return helperForTesting }
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("lamp-mcp")
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        if let executable = Bundle.main.executableURL {
            let adjacent = executable.deletingLastPathComponent().appendingPathComponent("lamp-mcp")
            if FileManager.default.isExecutableFile(atPath: adjacent.path) { return adjacent }
        }
        return nil
    }

    static func accessPolicyURL(libraryRootURL: URL) -> URL {
        LampAgentAccessPolicyFile.url(libraryRootURL: libraryRootURL)
    }


    /// The key behind the switch that lets apps other than Lamp use the
    /// library. Off until the user turns it on, and carried in the descriptor
    /// so the helper sees the same answer.
    static let allowsExternalAppsKey = "agent.externalApps.enabled"

    /// The key behind the switch that lets those apps change a writing. Its
    /// own, so reading cannot grant writing.
    static let allowsExternalWritingKey = "agent.externalApps.writing"

    /// The key behind the switch that lets those apps add a reading plan. Its
    /// own for the same reason, and narrower: it grants adding a plan Lamp
    /// lays out, not changing or removing anything already in the library.
    static let allowsExternalReadingPlansKey = "agent.externalApps.readingPlans"

    /// The key behind the switch that lets an agent start a writing: one in a
    /// reader chat, or one in another app. Its own, and off until turned on,
    /// because it is the one way a reader chat can add to the library.
    static let allowsWritingStartsKey = "agent.writingStarts"

    /// Writes the descriptor that tells a helper started by another app where
    /// to find the library and its policy.
    ///
    /// `policyURL` comes from `LibraryModel.publishAgentAccessPolicy`, which
    /// has written the policy first: a descriptor naming a policy that was
    /// never written is worse than having neither, as the helper would start,
    /// read a stale policy, and serve against it. Called whenever any of the
    /// agent-access settings are applied.
    static func publish(
        policyURL: URL,
        libraryRootURL: URL,
        bundledModulesArchiveURL: URL?,
        allowsExternalApps: Bool,
        allowsExternalWriting: Bool,
        allowsExternalReadingPlans: Bool,
        allowsWritingStarts: Bool,
        skillsTurnedOff: Set<String> = LampSkillChoices.current().offEverywhere,
        applicationSupportURL: URL? = LampAgentDescriptorStore.defaultApplicationSupportURL()
    ) throws {
        guard let applicationSupportURL else {
            // Nowhere agreed to put it, so an outside app cannot be served.
            // The workspace flow passes its paths explicitly and is unharmed.
            throw LampAgentDescriptorStore.StoreError.unreadable(
                URL(fileURLWithPath: "/Library/Application Support")
            )
        }
        try LampAgentDescriptorStore.write(
            LampAgentDescriptor(
                libraryRootPath: libraryRootURL.path,
                policyPath: policyURL.path,
                bundledModulesArchivePath: bundledModulesArchiveURL?.path,
                allowsExternalApps: allowsExternalApps,
                allowsExternalWriting: allowsExternalWriting,
                allowsExternalReadingPlans: allowsExternalReadingPlans,
                allowsWritingStarts: allowsWritingStarts,
                skillsTurnedOff: skillsTurnedOff.sorted()
            ),
            inApplicationSupport: applicationSupportURL
        )
    }

    /// Publishes the descriptor an outside app's helper starts from, beside a
    /// policy written now (record 0110). It grants access only with the URL
    /// `model.publishAgentAccessPolicy()` returned: where that publish failed
    /// or waits for the modules, a new helper would read an older, maybe
    /// broader file, so the descriptor goes out with every switch off
    /// instead. One that grants nothing always goes out.
    @MainActor
    static func publishDescriptor(
        model: LibraryModel,
        bundledModulesArchiveURL: URL?,
        allowsExternalApps: Bool,
        allowsExternalWriting: Bool,
        allowsExternalReadingPlans: Bool,
        allowsWritingStarts: Bool,
        skillsTurnedOff: Set<String>,
        applicationSupportURL: URL?
    ) {
        let written = try? model.publishAgentAccessPolicy()
        let granted = written != nil
        try? publish(
            policyURL: written ?? model.agentAccessPolicyURL,
            libraryRootURL: model.library.rootURL,
            bundledModulesArchiveURL: bundledModulesArchiveURL,
            allowsExternalApps: granted && allowsExternalApps,
            allowsExternalWriting: granted && allowsExternalWriting,
            allowsExternalReadingPlans: granted && allowsExternalReadingPlans,
            allowsWritingStarts: granted && allowsWritingStarts,
            skillsTurnedOff: skillsTurnedOff,
            applicationSupportURL: applicationSupportURL
        )
    }

    /// Withdraws what an outside app may read, where it was ever offered:
    /// with AI features off, a helper Claude Desktop starts must find the
    /// library closed rather than serve it. Nothing is written for someone
    /// who never set it up.
    static func withdrawIfPublished(
        policyURL: URL,
        libraryRootURL: URL,
        applicationSupportURL: URL? = LampAgentDescriptorStore.defaultApplicationSupportURL()
    ) {
        guard let support = applicationSupportURL,
              FileManager.default.fileExists(
                atPath: LampAgentDescriptorStore.url(inApplicationSupport: support).path
              ) else { return }
        try? publish(
            policyURL: policyURL,
            libraryRootURL: libraryRootURL,
            bundledModulesArchiveURL: nil,
            allowsExternalApps: false,
            allowsExternalWriting: false,
            allowsExternalReadingPlans: false,
            allowsWritingStarts: false,
            applicationSupportURL: support
        )
    }

    /// Runs the helper against the library's own policy file, as published
    /// by `LibraryModel`, so the check sees what an agent would; it writes
    /// nothing itself.
    static func healthCheck(
        policyURL: URL,
        libraryRootURL: URL,
        bundledModulesArchiveURL: URL?
    ) async -> String {
        guard let helper = mcpHelperExecutableURL else { return "Helper not installed" }
        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            let output = Pipe()
            process.executableURL = helper
            process.arguments = ["--library-root", libraryRootURL.path]
            if let bundledModulesArchiveURL {
                process.arguments? += ["--bundled-modules-archive", bundledModulesArchiveURL.path]
            }
            process.arguments? += ["--policy", policyURL.path, "--health-check"]
            process.standardOutput = output
            process.standardError = output
            do {
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    return String(decoding: data, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let result = try JSONDecoder().decode(HealthCheck.self, from: data)
                return "Ready — \(result.moduleCount) sources across \(result.moduleKinds.count) kinds"
            } catch {
                return error.localizedDescription
            }
        }.value
    }

    private struct HealthCheck: Decodable {
        let moduleCount: Int
        let moduleKinds: [String]
    }
}
