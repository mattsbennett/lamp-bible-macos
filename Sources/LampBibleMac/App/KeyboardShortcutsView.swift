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

    /// Include conditional commands even when the shortcuts window has focus.
    static let groups: [Group] = {
        var context = LampMenuContext()
        context.window = .library
        context.place = .reader
        context.step = .chapter
        context.aiEnabled = true
        // Document tabs expose the built Close Tab command.
        context.tabs = .init(kind: .document, count: 2)
        context.formatTarget = .visual

        var groups = LampMenuBar.menus(context).compactMap { menu -> Group? in
            let rows = menu.items.flatMap(\.flattened).compactMap { item -> Row? in
                guard item.isBuilt, let key = item.shortcut else { return nil }
                // A pin's menu title is the current headword, or "No Pinned Item".
                let title = item.id == "study.pinned" ? "Show Pinned Item" : item.title
                return Row(title: title, keys: [key] + item.alternates)
            }
            return rows.isEmpty ? nil : Group(title: menu.title, rows: rows)
        }
        let listed = Set(groups.flatMap(\.rows).flatMap(\.keys))
        let editors = LampMenuBar.editorShortcuts.filter { !listed.contains($0.key) }
            .map { Row(title: $0.value, keys: [$0.key]) }
            .sorted { $0.title < $1.title }
        groups.append(Group(title: "Text editors", rows: editors))
        return groups
    }()

    @State private var showingChanges = false

    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach(Self.groups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.rows, id: \.keys) { row in
                            Self.shortcutRow(row)
                        }
                    }
                }
            }
            .listStyle(.inset)
            Divider()
            HStack {
                Spacer()
                Button("Keyboard Changes…") { showingChanges = true }
            }
            .padding()
        }
        .frame(minWidth: 400, minHeight: 320)
        .sheet(isPresented: $showingChanges) { KeyboardChangesSheet() }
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
