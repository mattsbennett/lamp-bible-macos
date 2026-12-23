#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

extension LampMenuShortcut {
    var spoken: String {
        var names: [String] = []
        if modifiers.contains(.control) { names.append("Control") }
        if modifiers.contains(.option) { names.append("Option") }
        if modifiers.contains(.shift) { names.append("Shift") }
        if modifiers.contains(.command) { names.append("Command") }
        let name = switch key {
        case Self.leftArrow: "Left Arrow"
        case Self.rightArrow: "Right Arrow"
        case Self.tab, Self.backTab: "Tab"
        case "\r": "Return"
        case "\u{8}": "Delete"
        case "\u{F728}": "Forward Delete"
        case "[": "Left Bracket"
        case "]": "Right Bracket"
        case ",": "Comma"
        case "+": "Plus"
        case "-": "Minus"
        case " ": "Space"
        default: key.uppercased()
        }
        return (names + [name]).joined(separator: " ")
    }
}

extension Array where Element == LampMenuShortcut {
    var spoken: String { isEmpty ? "None" : map(\.spoken).joined(separator: ", ") }
}

struct ShortcutKeys: View {
    let keys: [LampMenuShortcut]

    var body: some View {
        Text(keys.map(\.description).joined(separator: "   "))
            .fixedSize()
            .accessibilityLabel(Text(keys.spoken))
    }
}

struct KeyboardShortcutsView: View {
    struct Row {
        let title: String
        let keys: [LampMenuShortcut]
    }

    struct Group {
        let title: String
        let rows: [Row]
    }

    /// Commands whose keys work from a button before their row is in the menu bar.
    static let keysBeforeRows: Set<String> = [
        "view.studyTools", "view.readerChat", "view.larger", "view.smaller", "writing.done",
    ]

    /// A row's name whatever is in front: where its title in the menu says how
    /// things stand, the page says all it does.
    private static func title(of item: LampMenuItem) -> String {
        switch item.id {
        // The menu has the current headword, or "No Pinned Item".
        case "study.pinned": return "Show Pinned Item"
        case "study.note": return "Add or Edit Note"
        case "file.closeTab": return "Close Tab or Window"
        // Under Window in the menu bar, the app's name is enough.
        case "window.library": return "Show Lamp Bible Window"
        case "view.sidebar", "view.studyTools", "view.readerChat":
            return "Show or Hide " + item.title.split(separator: " ").dropFirst().joined(separator: " ")
        case "go.previousStep", "go.nextStep":
            let steps = LampMenuContext.Step.allCases.filter { $0 != .none }.map(\.rawValue)
            return (item.id == "go.nextStep" ? "Next " : "Previous ")
                + steps.dropLast().joined(separator: ", ") + " or " + steps[steps.count - 1]
        default: return item.title
        }
    }

    /// Include conditional commands even when the shortcuts window has focus.
    static func groups(aiEnabled: Bool) -> [Group] {
        var context = LampMenuContext()
        context.window = .library
        context.place = .reader
        context.step = .chapter
        context.aiEnabled = aiEnabled
        // Several, for all the rows that close.
        context.tabs = .init(kind: .reader, count: 2)
        context.formatTarget = .visual

        var groups = LampMenuBar.menus(context).compactMap { menu -> Group? in
            let rows = menu.items.flatMap(\.flattened).compactMap { item -> Row? in
                guard item.isBuilt || keysBeforeRows.contains(item.id), let key = item.shortcut else { return nil }
                return Row(title: title(of: item), keys: [key] + item.alternates)
            }
            return rows.isEmpty ? nil : Group(title: menu.title, rows: rows)
        }
        let listed = Set(groups.flatMap(\.rows).flatMap(\.keys))
        let editors = LampMenuBar.editorShortcuts.filter { !listed.contains($0.key) }
            .map { Row(title: $0.value, keys: [$0.key]) }
            .sorted { $0.title < $1.title }
        groups.append(Group(title: "Text editors", rows: editors))
        return groups
    }

    @AppStorage(AIFeatures.key) private var aiEnabled = AIFeatures.defaultValue
    @State private var showingChanges = false

    var body: some View {
        VStack(spacing: 0) {
            Shortcuts(aiEnabled: aiEnabled)
            Divider()
            HStack {
                Spacer()
                Button("Show Keyboard Changes") { showingChanges = true }
            }
            .padding()
        }
        .frame(minWidth: 400, minHeight: 320)
        .sheet(isPresented: $showingChanges) { KeyboardChangesSheet() }
    }

    /// Apart from the setting, which draws its view again at every write to
    /// the defaults.
    private struct Shortcuts: View {
        let aiEnabled: Bool

        var body: some View {
            List {
                ForEach(KeyboardShortcutsView.groups(aiEnabled: aiEnabled), id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.rows, id: \.keys) { row in
                            KeyboardShortcutsView.shortcutRow(row)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    static func shortcutRow(_ row: Row) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(row.title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 16)
            ShortcutKeys(keys: row.keys)
        }
        .accessibilityElement(children: .combine)
    }
}
