import Foundation
import Testing

/// AppKit records every window as it opens and closes and hands those records
/// back at the next launch. SwiftUI restores a window that carries a value
/// without its value, and each of Lamp's value-carrying groups reads no value as
/// "start a new one" — so a writing editor open when the app was killed came
/// back as a blank new writing. The groups opt out of restoration instead; this
/// holds the opt-out to every group that carries a value, including ones added
/// later, because the failure only shows itself after a crash or a rebuild.
struct WindowRestorationTests {
    @Test func everyWindowGroupCarryingAValueOptsOutOfRestoration() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/LampBibleMac/App/LampBibleMacApp.swift"),
            encoding: .utf8
        )

        // Each scene declaration, in order, so a group's own text can be read
        // without the next group's.
        let scenes = source.components(separatedBy: "\n        WindowGroup(").dropFirst()
        #expect(!scenes.isEmpty, "no window groups found — has the app been restructured?")

        for scene in scenes {
            let declaration = scene.prefix { $0 != "{" }
            guard declaration.contains(", for: ") else { continue }
            // The group's title: the first quoted word of its declaration,
            // which may begin on the line below `WindowGroup(`.
            let name = declaration
                .split(separator: "\"")
                .first { $0.contains(where: \.isLetter) } ?? "?"
            #expect(
                scene.contains(".restorationBehavior(.disabled)"),
                "the \(name) window group carries a value, so it must opt out of restoration"
            )
        }
    }
}

extension WindowRestorationTests {
    /// Reference and import windows are opened when wanted, not found again
    /// at the next launch, where one could be in front of the library.
    @Test func noWindowSceneComesBackAtLaunch() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/LampBibleMac/App/LampBibleMacApp.swift"),
            encoding: .utf8
        )
        let scenes = source.components(separatedBy: "\n        Window(").dropFirst()
        #expect(scenes.count == 2)
        for scene in scenes {
            let own = scene.components(separatedBy: "\n        WindowGroup(")[0]
            #expect(own.contains("\n        .restorationBehavior(.disabled)"), "\(scene.prefix { $0 != "," })")
        }
    }
}

/// The app holds its long-lived objects without watching them. Watched by
/// the app, any change one of them published built every scene again —
/// every window's toolbar, the menus, the menu bar item — and an autosave
/// is such a change, landing as the writer takes up typing again. The views
/// inside watch what they show, which is all that needs to follow a change.
struct AppWatchesNoObjectTests {
    @Test func theAppWatchesNothingThatPublishes() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/LampBibleMac/App/LampBibleMacApp.swift"),
            encoding: .utf8
        )
        let app = try #require(source.range(of: "struct LampBibleMacApp: App {").flatMap { start in
            source.range(of: "var body: some Scene", range: start.upperBound..<source.endIndex)
                .map { source[start.upperBound..<$0.lowerBound] }
        })
        let watched = app.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                ["@StateObject", "@ObservedObject", "@EnvironmentObject"].contains { line.hasPrefix($0) }
            }
        #expect(watched == ["@StateObject private var objects = LampAppObjects()"])

        // And what it watches never publishes.
        let holder = try #require(source.range(of: "final class LampAppObjects: ObservableObject {").flatMap { start in
            source.range(of: "\n}\n", range: start.upperBound..<source.endIndex)
                .map { source[start.upperBound..<$0.lowerBound] }
        })
        #expect(!holder.contains("@Published"))
        #expect(!holder.contains("objectWillChange"))
    }
}

/// The menu bar holds none of the rows SwiftUI and AppKit add for what Lamp
/// has another way to: an audit of the live bar (`LampMeasure`'s `menus`)
/// shows they are gone, and this holds the source to what removes them.
struct SystemMenuRowsTests {
    private func source(_ file: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/LampBibleMac/App/\(file)"),
            encoding: .utf8
        )
    }

    /// AppKit adds its tab rows as a menu is first brought up to date, so
    /// the setting comes before anything else the app does.
    @Test func windowTabbingIsOffBeforeAnythingElse() throws {
        let app = try source("LampBibleMacApp.swift")
        let start = try #require(app.range(of: "\n    init() {\n")).upperBound
        let first = app[start...].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.hasPrefix("//") }
        #expect(first == "NSWindow.allowsAutomaticWindowTabbing = false")
    }

    /// A `Window` scene puts a row in the Window menu unless it opts out.
    @Test func noWindowSceneListsItselfInTheMenus() throws {
        let scenes = try source("LampBibleMacApp.swift").components(separatedBy: "\n        Window(").dropFirst()
        #expect(!scenes.isEmpty)
        for scene in scenes {
            let own = scene.components(separatedBy: "\n        WindowGroup(")[0]
            #expect(own.contains("\n        .commandsRemoved()"), "\(scene.prefix { $0 != "," })")
        }
    }

    @Test func newAndHelpAreLampsRowsAlone() throws {
        let commands = try source("LampBibleCommands.swift")
        for placement in [".newItem", ".help"] {
            #expect(commands.contains("CommandGroup(replacing: \(placement))"), "\(placement)")
        }
        // Each File row's key, by its title.
        let file = commands.components(separatedBy: "CommandGroup(replacing: .newItem)")[1]
            .components(separatedBy: "CommandGroup(")[0]
        let keys = Dictionary(uniqueKeysWithValues: file.components(separatedBy: "Button(\"").dropFirst().map { row in
            (
                String(row.prefix { $0 != "\"" }),
                row.firstMatch(of: #/\.keyboardShortcut\((.+)\)/#).map { String($0.output.1) }
            )
        })
        #expect(keys["New Window"] == #""n", modifiers: .command"#)
        #expect(keys["New Writing Window"] == .some(nil))
        // New Deck's ⌥⇧⌘N is another chord.
        for (title, key) in keys {
            #expect(key?.contains(#/^"n", modifiers: \[\.(command, \.option|option, \.command)\]$/#) != true, "\(title)")
        }
        // Lamp's study column isn't SwiftUI's inspector, which these rows show.
        #expect(!commands.contains("InspectorCommands()"))
    }
}
