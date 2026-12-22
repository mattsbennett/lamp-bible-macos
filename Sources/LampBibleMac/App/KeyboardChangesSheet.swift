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

/// Shows the changes on the first library window that can be seen. One
/// restored minimised would take the sheet, and count it as seen, in the Dock.
struct KeyboardChangesOnLaunch: ViewModifier {
    let launch: KeyboardChangesLaunch
    var canBeSeen: @MainActor (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }
    @State private var window = WeakWindow()
    @State private var showing = false

    private final class WeakWindow { weak var value: NSWindow? }

    func body(content: Content) -> some View {
        content
            .environment(\.isShowingKeyboardChanges, showing)
            .background {
                WindowReader { window.value = $0; offer() }
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
                if note.object as? NSWindow === window.value { offer() }
            }
            .sheet(isPresented: $showing) {
                KeyboardChangesSheet().onAppear { launch.markSeen() }
            }
    }

    private func offer() {
        guard let window = window.value, canBeSeen(window), launch.claim() else { return }
        // Not in the update that put the view in its window.
        DispatchQueue.main.async { showing = true }
    }
}

extension EnvironmentValues {
    /// Whether the changes are shown over the library window a view is in,
    /// from when they are asked for: their sheet is attached some turns later.
    @Entry var isShowingKeyboardChanges = false
}

/// Says which window it is in, as it comes to be in it.
private struct WindowReader: NSViewRepresentable {
    let found: @MainActor (NSWindow) -> Void

    final class Probe: NSView {
        var found: (@MainActor (NSWindow) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found?(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.found = found
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {}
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
                            .foregroundStyle(Color.lampSecondaryText)
                            .gridCellColumns(3)
                            .accessibilityLabel(Text(row.former.reduce(note) {
                                $0.replacingOccurrences(of: $1.description, with: $1.spoken)
                            }))
                    }
                }
            }
            HStack {
                Text("See Help › Keyboard Shortcuts for the full list.")
                    .foregroundStyle(Color.lampSecondaryText)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(minWidth: 560)
        // A sheet holds off Quit unless it says otherwise, and this one asks nothing.
        .background { WindowReader { $0.preventsApplicationTerminationWhenModal = false } }
    }

    /// One row to VoiceOver, on its title: a modifier on the `GridRow` goes
    /// to each of its cells.
    static func changeRow(_ row: LampKeyboardChange) -> some View {
        GridRow {
            // Measure the full title so the grid won't reserve a second line before sharing out width.
            Text(row.title).fixedSize()
                .accessibilityLabel(Text("\(row.title). Before, \(row.former.spoken). Now, \(row.current.spoken)."))
            ShortcutKeys(keys: row.former).foregroundStyle(Color.lampSecondaryText)
                .accessibilityHidden(true)
            Group {
                if row.current.isEmpty {
                    Text("None")
                } else {
                    ShortcutKeys(keys: row.current).fontWeight(.semibold)
                }
            }
            .accessibilityHidden(true)
        }
    }
}
