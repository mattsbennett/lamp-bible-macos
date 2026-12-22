#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// Shared by the library windows. Take the snapshot before any window saves tabs.
@MainActor
final class KeyboardChangesLaunch {
    private static let version = 1
    private static let seenKey = "keyboardChanges.seenVersion"
    private let defaults: UserDefaults
    private var pending: Bool

    static func shouldShow(seenVersion: Int, keymapVersion: Int, ranEarlierVersion: Bool) -> Bool {
        ranEarlierVersion && seenVersion < keymapVersion
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let seen = defaults.integer(forKey: Self.seenKey)
        let returning = !ReaderTabSessionStore.sessions(defaults: defaults).isEmpty
        pending = Self.shouldShow(seenVersion: seen, keymapVersion: Self.version, ranEarlierVersion: returning)
        // On a new install the first session saved must not look like an update next launch.
        if !returning && seen < Self.version { markSeen() }
    }

    func claim() -> Bool {
        defer { pending = false }
        return pending
    }

    func markSeen() {
        defaults.set(Self.version, forKey: Self.seenKey)
    }
}

struct KeyboardChangesOnLaunch: ViewModifier {
    let launch: KeyboardChangesLaunch
    @State private var showing = false

    func body(content: Content) -> some View {
        content
            .onAppear { if launch.claim() { showing = true } }
            .sheet(isPresented: $showing) {
                KeyboardChangesSheet().onAppear { launch.markSeen() }
            }
    }
}

struct KeyboardChangesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let rows = LampMenuBar.keyboardChanges

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keyboard changes").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    Text("Command")
                    Text("Before")
                    Text("Now")
                }
                .font(.headline)
                ForEach(rows) { row in
                    Divider()
                    Self.changeRow(row)
                    if let note = row.note {
                        Text(note)
                            .foregroundStyle(.secondary)
                            .gridCellColumns(3)
                            .accessibilityLabel(Text(row.former.reduce(note) {
                                $0.replacingOccurrences(of: $1.description, with: $1.spoken)
                            }))
                    }
                }
            }
            HStack {
                Text("See Help › Keyboard Shortcuts for the full list.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(minWidth: 560)
    }

    static func changeRow(_ row: LampKeyboardChange) -> some View {
        GridRow {
            // Measure the full title so the grid won't reserve a second line before sharing out width.
            Text(row.title).fixedSize()
            ShortcutKeys(keys: row.former).foregroundStyle(.secondary)
            if row.current.isEmpty {
                Text("None")
            } else {
                ShortcutKeys(keys: row.current).fontWeight(.semibold)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(row.title). Before, \(row.former.spoken). Now, \(row.current.spoken)."))
    }
}
