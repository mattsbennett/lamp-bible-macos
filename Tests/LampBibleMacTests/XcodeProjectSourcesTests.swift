import Foundation
import Testing

/// The package builds by globbing `Sources`, and the Xcode project — which is
/// what actually ships the app — lists every file by hand. A new file compiles
/// under `swift build` and fails in Xcode with "cannot find X in scope", which
/// is a confusing way to learn that the two disagree.
struct XcodeProjectSourcesTests {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test func fileMenuRoutesRecoveryCopiesToTheLibrarySheet() throws {
        let app = repositoryRoot.appendingPathComponent("Sources/LampBibleMac")
        func source(_ path: String) throws -> String {
            try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
        }
        let commands = try source("App/LampBibleCommands.swift")
        let file = try #require(commands.components(separatedBy: "CommandGroup(replacing: .newItem)").dropFirst().first)
            .components(separatedBy: "\n        }\n")[0]
        let action = try #require(file.components(separatedBy: #"Button("Recovery Copies…")"#).dropFirst().first)
            .components(separatedBy: "Button(")[0]
        #expect(!action.contains(".keyboardShortcut"))
        #expect(action.contains(#"CommandPaletteWindows.send(.recovery) { openWindow(id: "reader") }"#))

        let root = try source("Library/LibraryRootView.swift")
        let afterSplash = try #require(root.components(separatedBy: "LampSplashView()").dropFirst().first)
            .components(separatedBy: "model.start()")[0]
        #expect(afterSplash.contains(".modifier(LibraryCommandReceiver("))
        #expect(root.contains(".onAppear { interfaceMounted = true }"))
        #expect(root.contains(".onChange(of: interfaceMounted)"))
        let receiver = try #require(root.components(separatedBy: "publisher(for: .lampLibraryCommand)").dropFirst().first)
        #expect(receiver.contains("receive(command, from: note)"))
        #expect(receiver.contains("target === host.window"))
        #expect(receiver.contains("NSWindow.didEndSheetNotification"))
        #expect(receiver.contains("window.attachedSheet != nil"))
        #expect(receiver.contains("showingRecoveryCopies = true"))
        #expect(root.contains(".sheet(isPresented: $showingRecoveryCopies) {\n            WorkspaceRecoverySheet(source: .library("))
    }

    @Test func sidebarFooterKeepsOnlyImportOrCreate() throws {
        let path = repositoryRoot.appendingPathComponent("Sources/LampBibleMac/Library/LibrarySidebar.swift")
        let sidebar = try String(contentsOf: path, encoding: .utf8)
        let footer = try #require(sidebar.components(separatedBy: "Divider()").dropFirst().first)
            .components(separatedBy: ".background(Color.lampSidebarTint)")[0]
        #expect(sidebar.contains(".background(Color.lampSidebarTint)"))
        #expect(footer.contains("Import or Create…"))
        #expect(footer.components(separatedBy: "Button {")[0].contains(".padding(.horizontal)"))
        #expect(footer.contains(".buttonStyle(.plain)\n            .padding()"))
        #expect(!sidebar.contains("Recovery Copies"))
    }

    @Test func sidebarGroupsOpenOnTheirWholeHeading() throws {
        let library = repositoryRoot.appendingPathComponent("Sources/LampBibleMac/Library")
        let sidebar = try String(contentsOf: library.appendingPathComponent("LibrarySidebar.swift"), encoding: .utf8)
        // A native expandable Section gives only its hover chevron a hit target.
        #expect(!sidebar.contains("Section(isExpanded:"))
        #expect(!sidebar.contains(".disclosureGroupStyle("))
        let header = try #require(sidebar.components(separatedBy: "header: {").dropFirst().first)
        #expect(header.contains("LampDisclosureHeading(isExpanded: isExpanded)"))
        let colors = try String(contentsOf: library.appendingPathComponent("LampColors.swift"), encoding: .utf8)
        let heading = try #require(colors.components(separatedBy: "struct LampDisclosureHeading").dropFirst().first)
            .components(separatedBy: "\n}")[0]
        #expect(heading.contains("Button {"))
        #expect(heading.contains("isExpanded.toggle()"))
        #expect(heading.contains(".frame(maxWidth: .infinity"))
        #expect(heading.contains(".contentShape(Rectangle())"))
        #expect(heading.contains(".buttonStyle(.plain)"))
        #expect(heading.contains(".accessibilityHidden(true)"))
        #expect(heading.contains(".accessibilityAddTraits(.isHeader)"))
    }

    /// Every disclosure opens on its whole heading, not on the triangle.
    ///
    /// The owner asked for this as a rule rather than a fix (2026-11-17), and
    /// `LampDisclosureStyle` has done it since the Septuagint section — but
    /// the system style is what a plain `DisclosureGroup` gets, so forgetting
    /// the modifier gives back a target a few points wide against a heading
    /// that can run to three lines. Two of them had been forgotten when this
    /// was written, both from the same day's work.
    @Test func everyDisclosureOpensOnItsWholeHeading() throws {
        let sources = repositoryRoot.appendingPathComponent("Sources", isDirectory: true)
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" } ?? []
        var unstyled: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            // No file is exempt, the style's own included. It names
            // `DisclosureGroupStyle` and discusses `DisclosureGroup` in prose,
            // and neither opens a call, so the counting below already passes it.
            // Exempting that file by name would have hidden a real group in it
            // from the day it became the home of shared view modifiers.
            let groups = text.components(separatedBy: "DisclosureGroup").count - 1
            let styled = text.components(separatedBy: "disclosureGroupStyle(LampDisclosureStyle").count - 1
            // A mention in a comment is not a group; count the ones that open
            // a call, which is what a drawn disclosure is.
            let drawn = text.components(separatedBy: "DisclosureGroup(").count - 1
                + text.components(separatedBy: "DisclosureGroup {").count - 1
            if drawn > styled {
                unstyled.append("\(file.lastPathComponent): \(drawn) drawn, \(styled) styled (\(groups) mentions)")
            }
        }
        #expect(
            unstyled.isEmpty,
            """
            These draw a DisclosureGroup without .disclosureGroupStyle(LampDisclosureStyle()), \
            so only their triangle opens them: \(unstyled.joined(separator: "; "))
            """
        )
    }

    @Test func theXcodeProjectListsEverySourceFile() throws {
        let project = try String(
            contentsOf: repositoryRoot
                .appendingPathComponent("Lamp Bible.xcodeproj/project.pbxproj"),
            encoding: .utf8
        )
        let pattern = try NSRegularExpression(pattern: #"path = (Sources/[^;]+\.swift);"#)
        let listed = Set(
            pattern.matches(
                in: project,
                range: NSRange(project.startIndex..., in: project)
            ).compactMap { match -> String? in
                Range(match.range(at: 1), in: project).map { String(project[$0]) }
            }
        )

        let sources = repositoryRoot.appendingPathComponent("Sources", isDirectory: true)
        var onDisk: Set<String> = []
        let walker = FileManager.default.enumerator(
            at: sources,
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        let root = repositoryRoot.standardizedFileURL.path + "/"
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let path = url.standardizedFileURL.path
            onDisk.insert(path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path)
        }

        #expect(
            onDisk.subtracting(listed).isEmpty,
            "add these to the Xcode project: \(onDisk.subtracting(listed).sorted())"
        )
        #expect(
            listed.subtracting(onDisk).isEmpty,
            "these are in the Xcode project but not on disk: \(listed.subtracting(onDisk).sorted())"
        )
    }

    /// Every object in the project file is defined once.
    ///
    /// The identifiers here are assigned by hand, in a series per kind, and
    /// reusing one does not fail to parse: the last definition wins, and
    /// whatever an earlier one named leaves the build without a word. The
    /// test above does not see it, because the file is still listed and still
    /// on disk — it is simply attached to an identifier that now means
    /// something else. `swift build` globs `Sources` and stays green, so the
    /// first sign of it is "cannot find X in scope" about a file plainly
    /// there.
    @Test func notwoObjectsShareAnIdentifier() throws {
        let project = try String(
            contentsOf: repositoryRoot
                .appendingPathComponent("Lamp Bible.xcodeproj/project.pbxproj"),
            encoding: .utf8
        )
        let pattern = try NSRegularExpression(
            pattern: #"^\s*([0-9A-F]{24}) (?:/\* (.*?) \*/ )?= \{"#
        )
        let lines = project.components(separatedBy: .newlines)
        var namesByIdentifier: [String: [String]] = [:]
        for (index, line) in lines.enumerated() {
            guard let match = pattern.firstMatch(
                in: line, range: NSRange(line.startIndex..., in: line)
            ) else { continue }
            // An object says what it is, on its line or the next. The same
            // identifier also appears as a plain key under `TargetAttributes`,
            // which is a mention of the target, not a second one.
            let declares = line.contains("isa = ")
                || (lines.indices.contains(index + 1) && lines[index + 1].contains("isa = "))
            guard declares,
                  let identifier = Range(match.range(at: 1), in: line)
                      .map({ String(line[$0]) })
            else { continue }
            let name = Range(match.range(at: 2), in: line)
                .map { String(line[$0]) } ?? "unnamed"
            namesByIdentifier[identifier, default: []].append(name)
        }

        let reused = namesByIdentifier
            .filter { $0.value.count > 1 }
            .map { "\($0.key) is \($0.value.joined(separator: " and "))" }
        #expect(reused.isEmpty, "give each object its own identifier: \(reused.sorted())")
        #expect(namesByIdentifier.count > 100, "the project file is parsed, not merely read")
    }

    /// Xcode compiles the support sources straight into the target that needs
    /// them, so inside the app — and inside the MCP helper — `LampBibleMacSupport`
    /// is not a module and importing it unconditionally fails dependency
    /// scanning, while `swift build`, which does build it as a module, passes.
    /// Hence the `#if canImport` guard on every such import, and hence this.
    ///
    /// Only the import needs guarding. The *types* are present either way, so
    /// guarding a declaration that uses one removes it under Xcode alone — which
    /// is a far more confusing failure than a missing import.
    @Test(arguments: ["Sources/LampBibleMac", "Sources/LampMCPServer"])
    func everySourceGuardsItsSupportImport(directory: String) throws {
        let walker = FileManager.default.enumerator(
            at: repositoryRoot.appendingPathComponent(directory, isDirectory: true),
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        var unguarded: [String] = []
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let lines = try String(contentsOf: url, encoding: .utf8)
                .components(separatedBy: .newlines)
            for (index, line) in lines.enumerated()
            where line.trimmingCharacters(in: .whitespaces) == "import LampBibleMacSupport" {
                let guarded = lines[..<index].reversed().prefix(3).contains {
                    $0.contains("#if canImport(LampBibleMacSupport)")
                }
                if !guarded { unguarded.append(url.lastPathComponent) }
            }
        }
        #expect(
            unguarded.isEmpty,
            "wrap the import in #if canImport(LampBibleMacSupport): \(unguarded.sorted())"
        )
    }

    /// Every file the helper references has to be in its own Sources phase as
    /// well as the app's: Xcode builds no `LampBibleMacSupport` module, so a
    /// file listed only for the app is missing from the tool.
    @Test func theHelperTargetCompilesTheSupportSourcesItUses() throws {
        let project = try String(
            contentsOf: repositoryRoot
                .appendingPathComponent("Lamp Bible.xcodeproj/project.pbxproj"),
            encoding: .utf8
        )
        // The lamp-mcp target's Sources phase, from its declaration to its end.
        let marker = "C10000000000000000000004 /* Sources */ = {"
        let start = try #require(project.range(of: marker))
        let phase = project[start.upperBound...]
            .prefix(while: { $0 != ")" })
        for name in [
            "AgentDescriptorSupport.swift",
            // The deck tools and the two files behind them: the helper serves
            // them over MCP, and the app target compiles none of the three.
            "DeckBuildSupport.swift",
            "DeckPreviewSupport.swift",
            "DeckToolSupport.swift",
            "UnifiedDiffSupport.swift",
            "WritingChangesSupport.swift",
            // Where a workspace is, and the revision history's names, which
            // `writing_changes` reads through.
            "WritingWorkspaceSupport.swift",
            // `add_reading_plan` writes a plan down for Lamp to install, and
            // the form's rules are what tell it the shape to write.
            "ReadingPlanRequestSupport.swift",
            // `start_writing` writes a writing down for Lamp to start.
            "WritingStartSupport.swift",
            // `open_writing` writes down a writing for Lamp to open.
            "WritingOpenSupport.swift",
            "BundledSkillSupport.swift",
        ] {
            #expect(
                phase.contains(name),
                "add \(name) to the lamp-mcp target's Sources phase"
            )
        }
    }

    /// The hardened runtime, which notarization needs, refuses the microphone
    /// to an app without this entitlement, whatever its Info.plist asks.
    /// Writing records audio.
    @Test func theAppMayUseTheMicrophoneItAsksFor() throws {
        func plist(_ path: String) throws -> [String: Any] {
            let data = try Data(contentsOf: repositoryRoot.appendingPathComponent(path))
            return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        #expect(try plist("Resources/Info.plist")["NSMicrophoneUsageDescription"] as? String
                == "Record audio for your writing.")
        let project = try String(
            contentsOf: repositoryRoot.appendingPathComponent("Lamp Bible.xcodeproj/project.pbxproj"), encoding: .utf8
        )
        // Debug's and Release's.
        #expect(project.components(separatedBy: "CODE_SIGN_ENTITLEMENTS = Resources/LampBible.entitlements;").count == 3)
        #expect(try plist("Resources/LampBible.entitlements")["com.apple.security.device.audio-input"] as? Bool == true)
    }

    /// Sparkle offers a release by its build number, and the helper ships in the
    /// app. Every copy from before the first release is build 1.
    @Test func everyTargetHasOneBuildNumber() throws {
        let project = try String(
            contentsOf: repositoryRoot.appendingPathComponent("Lamp Bible.xcodeproj/project.pbxproj"), encoding: .utf8
        )
        let numbers = project.split(separator: "\n").filter { $0.contains("CURRENT_PROJECT_VERSION = ") }
            .compactMap { Int($0.filter(\.isNumber)) }
        #expect(numbers.count == 4)
        #expect(numbers.allSatisfy { $0 > 1 })
        #expect(Set(numbers).count == 1)
    }

    /// The app's version changes only with a release, so the only way to tell one installed
    /// copy from another is the commits its build wrote into its Info.plist.
    /// The phase has to belong to the app target, after the helper is embedded,
    /// or a shipped app is back to needing a note beside it.
    @Test func theAppNamesTheSourcesItWasBuiltFrom() throws {
        let project = try String(
            contentsOf: repositoryRoot
                .appendingPathComponent("Lamp Bible.xcodeproj/project.pbxproj"),
            encoding: .utf8
        )
        let target = try #require(project.range(of: "D10000000000000000000001 /* Lamp Bible */ = {"))
        let phases = project[target.upperBound...].prefix(while: { $0 != ")" })
        let lastPhase = phases.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
        #expect(lastPhase == "C10000000000000000000007 /* Name the Build's Sources */,")

        let declaration = try #require(
            project.range(of: "C10000000000000000000007 /* Name the Build's Sources */ = {")
        )
        // To the object's end, `};`: its script holds braces of its own.
        let rest = project[declaration.upperBound...]
        let end = try #require(rest.range(of: "};"))
        #expect(rest[..<end.lowerBound].contains("scripts/stamp-build-sources.sh"))
    }

    /// Run as Xcode runs it, against a plist of its own, twice: the second run
    /// replaces what the first wrote, as every incremental build does.
    @Test func theStampNamesThisCheckout() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("stamp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let plist = scratch.appendingPathComponent("Info.plist")
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "test"], format: .xml, options: 0
        ).write(to: plist)

        for _ in 0..<2 {
            let stamp = Process()
            stamp.executableURL = repositoryRoot
                .appendingPathComponent("scripts/stamp-build-sources.sh")
            stamp.environment = [
                "PATH": "/usr/bin:/bin",
                "PROJECT_DIR": repositoryRoot.path,
                "TARGET_BUILD_DIR": scratch.path,
                "INFOPLIST_PATH": "Info.plist",
            ]
            try stamp.run()
            stamp.waitUntilExit()
            #expect(stamp.terminationStatus == 0)
        }

        let written = try #require(
            PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
                as? [String: Any]
        )
        let head = Process()
        let output = Pipe()
        head.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        head.arguments = ["-C", repositoryRoot.path, "rev-parse", "HEAD"]
        head.standardOutput = output
        try head.run()
        head.waitUntilExit()
        let commit = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let mac = try #require(written["LampMacCommit"] as? String)
        #expect(mac == commit || mac == commit + "-modified")
        let core = try #require(written["LampCoreCommit"] as? String)
        #expect(core.wholeMatch(of: #/[0-9a-f]{40}(-modified)?/#) != nil)
        let archive = try #require(written["LampBundledModulesSHA256"] as? String)
        #expect(archive == "missing" || archive.wholeMatch(of: #/[0-9a-f]{64}/#) != nil)
        #expect(written["CFBundleIdentifier"] as? String == "test", "the rest of the plist is kept")
    }

    /// Builds are made again from what they name rather than kept, so one
    /// that cannot name its commit has to fail rather than ship nameless.
    @Test func theStampFailsWhereThereIsNoCommitToName() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("stamp-\(UUID().uuidString)", isDirectory: true)
        let checkout = scratch.appendingPathComponent("not-a-checkout", isDirectory: true)
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let plist = scratch.appendingPathComponent("Info.plist")
        let original = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "test"], format: .xml, options: 0
        )
        try original.write(to: plist)

        let stamp = Process()
        stamp.executableURL = repositoryRoot
            .appendingPathComponent("scripts/stamp-build-sources.sh")
        stamp.environment = [
            "PATH": "/usr/bin:/bin",
            // Outside any repository, so git has no commit to give.
            "GIT_CEILING_DIRECTORIES": scratch.path,
            "PROJECT_DIR": checkout.path,
            "TARGET_BUILD_DIR": scratch.path,
            "INFOPLIST_PATH": "Info.plist",
        ]
        stamp.standardError = Pipe()
        try stamp.run()
        stamp.waitUntilExit()

        #expect(stamp.terminationStatus != 0)
        #expect(try Data(contentsOf: plist) == original, "nothing is written for a nameless build")
    }
}
