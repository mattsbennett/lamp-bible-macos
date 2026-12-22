#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI
import UniformTypeIdentifiers

/// The measures a rank of tabs is drawn with, shared by the reader's tabs,
/// the Search pane's, and the documents open for a writing.
///
/// The bar follows the tabs macOS draws for Finder and Safari, since those
/// are the tabs people who never open a code editor already know: the tabs
/// share the bar's width, the open one is a raised rounded tab rather than
/// an underlined cell, and a tab's close button sits at its leading edge and
/// shows on hover.
///
/// Shown with one tab, as Safari shows it, rather than hidden until a second
/// as Finder does: hidden, nothing on screen said tabs existed, and the only
/// way to a second was ⌘T or the File menu (owner, 2026-11-12).
enum LibraryTabStrip {
    /// The bar's height: a pane's header height, since a rank of tabs stands
    /// beside the writing list's search, a format bar or the assistant's
    /// header, and the line under them reads as one across the window.
    static let height: CGFloat = LampMetrics.paneHeaderHeight
    /// The raised tab itself, kept to the size it had in a 32pt bar: grown
    /// with the bar, a tab became a slab taller than the controls beside it.
    static let tabHeight: CGFloat = 26
    /// The gap above and below the raised tab, which the bar's extra height
    /// goes into.
    static var verticalInset: CGFloat { (height - tabHeight) / 2 }
    /// Below this a tab stops shrinking and the rank scrolls instead, so a
    /// title stays readable however many tabs are open.
    static let minimumCellWidth: CGFloat = 116
    static let newTabButtonWidth: CGFloat = 30
    /// The gap kept at the rank's ends, so the raised tab reads as sitting in
    /// the bar rather than as a block cut out of it. Wider than it was at
    /// 32pt, so the gap at the end is not a sliver beside the one above.
    static let inset: CGFloat = 6
    static let cornerRadius: CGFloat = 7

    /// A tab's width: an equal share of the bar, but never so narrow that a
    /// title can't be read. Below that the rank scrolls.
    static func cellWidth(available: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return minimumCellWidth }
        return max(minimumCellWidth, (available / CGFloat(count)).rounded(.down))
    }

    /// The tab after `id` in `ids`, or before it, the ends meeting: nil with
    /// no other, or where `id` isn't there.
    static func neighbour<ID: Equatable>(of id: ID, in ids: [ID], forward: Bool) -> ID? {
        guard ids.count > 1, let index = ids.firstIndex(of: id) else { return nil }
        return ids[(index + (forward ? 1 : ids.count - 1)) % ids.count]
    }
}

/// ⌃⇥ and ⌃⇧⇥, as in every Mac app with tabs.
struct TabKeys: View {
    /// A shortcut keeps the first of these it is given, so it reads the tabs
    /// as they stand when it runs.
    let step: (_ forward: Bool) -> Void

    var body: some View {
        Group {
            Button("Show Next Tab") { step(true) }
                .keyboardShortcut(.tab, modifiers: .control)
            // As the back-tab character ⌃⇧Tab types, not as Tab with
            // Shift: SwiftUI matches a Tab shortcut whatever the Shift
            // key, so the two Tab shortcuts were one and the last
            // declared took both directions.
            Button("Show Previous Tab") { step(false) }
                .keyboardShortcut(KeyEquivalent("\u{19}"), modifiers: [.control, .shift])
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One tab as the bar draws it.
struct LibraryTabStripItem: Identifiable, Equatable {
    let id: UUID
    let title: String
    /// Whether someone named it, which offers the way back to the name it
    /// would otherwise take.
    let isNamed: Bool
}

/// A pane's rank of tabs, drawn the way macOS draws window tabs.
///
/// One view for the reader and for Search, so the two cannot drift: what
/// differs between them — what a new tab opens on, and what a name falls
/// back to — comes in from the pane.
struct LibraryTabBar: View {
    let kind: LampMenuContext.Tabs.Kind
    let items: [LibraryTabStripItem]
    let selectedID: UUID
    let select: (UUID) -> Void
    let close: (UUID) -> Void
    /// Closes the tab just `chosen`, which the pane has yet to open, or else
    /// the open one, and says whether there was another to leave.
    let closeInFront: (_ chosen: UUID?) -> Bool
    let duplicate: (UUID) -> Void
    let rename: (UUID, String?) -> Void
    let move: (UUID, Int) -> Void
    /// The context-menu item that clears a tab's own name, e.g. "Use the
    /// Chapter's Name".
    let clearNameTitle: String
    let newTabHelp: String
    let newTab: () -> Void

    @State private var hoveredID: UUID?
    @State private var isHoveringNewTab = false
    @State private var renamingID: UUID?
    @State private var draftName = ""
    @State private var targetedID: UUID?
    /// The tab just clicked, drawn as the open one at once: the pane behind
    /// it takes a moment to lay out, and the click should not wait on it.
    @State private var choosingID: UUID?
    /// Window's pair and the ⌃Tab shortcuts read the tabs as last drawn.
    /// A shortcut keeps the action it was first given.
    @State private var current = CurrentTabs()

    var body: some View {
        let _ = current.update(ids: items.map(\.id), selectedID: selectedID)
        // The "+" stays at the trailing edge, as in Safari, rather than
        // scrolling off with the tabs when there are more than fit.
        HStack(spacing: 0) {
            GeometryReader { proxy in
                let available = proxy.size.width - LibraryTabStrip.inset
                let width = LibraryTabStrip.cellWidth(available: available, count: items.count)
                ScrollViewReader { scroller in
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                cell(item, at: index, width: width)
                                    .id(item.id)
                            }
                        }
                        .padding(.leading, LibraryTabStrip.inset)
                        .frame(height: LibraryTabStrip.height)
                    }
                    .scrollIndicators(.never)
                    // When the tabs run past the bar, the trailing edge fades
                    // rather than cutting a title off against the "+".
                    .mask {
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: width * CGFloat(items.count) > available ? 24 : 0)
                        }
                    }
                    // A tab chosen off the edge, by ⌃Tab or from elsewhere,
                    // is brought into view.
                    .onChange(of: selectedID) { _, id in
                        withAnimation(.easeOut(duration: 0.15)) { scroller.scrollTo(id) }
                    }
                }
            }
            newTabButton
                .padding(.trailing, LibraryTabStrip.inset)
        }
        .frame(height: LibraryTabStrip.height)
        // The bar a shade down from the content, so the open tab — the
        // content's own colour — reads as the page it opens on.
        .background { LibraryTabBarTrack() }
        .modifier(StepsTabs(tabs: .init(kind: kind, count: items.count), step: step, close: closeTabInFront))
    }

    private func step(forward: Bool) {
        // From a tab chosen whose pane has not yet caught up, where there is one.
        guard let shown = choosingID ?? current.selectedID,
              let id = LibraryTabStrip.neighbour(of: shown, in: current.ids, forward: forward) else { return }
        choose(id)
    }

    private func closeTabInFront() -> Bool {
        let chosen = choosingID
        choosingID = nil
        return closeInFront(chosen)
    }

    /// The tab drawn as the open one: the one just clicked, until the pane
    /// has caught up with it.
    private var shownSelectedID: UUID { choosingID ?? selectedID }

    /// Shows the tab chosen at once and opens it after: the tab bar answers
    /// the click, and any wait is the content's. Opened in the same turn,
    /// the click showed nothing until the passage behind it had laid out,
    /// about a quarter of a second (owner, 2026-11-12).
    ///
    /// Opened once the run loop has drawn the highlight, not on its next
    /// turn or after a short delay: both ran before the drawing pass, and
    /// the highlight waited for the content as before. Measured in a test
    /// window by counting drawing passes between the press and the switch.
    private func choose(_ id: UUID) {
        // The open tab as last drawn, not `selectedID`: a shortcut calls this
        // through the first copy of the bar it was given.
        guard id != (choosingID ?? current.selectedID) else { return }
        choosingID = id
        afterNextDraw {
            // Closed since, or another chosen.
            guard choosingID == id else { return }
            select(id)
            choosingID = nil
        }
    }

    private func cell(_ item: LibraryTabStripItem, at index: Int, width: CGFloat) -> some View {
        let isSelected = item.id == shownSelectedID
        let isHovered = hoveredID == item.id
        // A separator only between two resting tabs: beside the raised tab
        // or a hovered one, it would cut into that tab's shape.
        let next = index + 1 < items.count ? items[index + 1].id : nil
        let showsSeparator = next != nil && !isSelected && !isHovered
            && next != shownSelectedID && next != hoveredID
        return ZStack {
            Button { choose(item.id) } label: {
                Text(item.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // Room at the leading edge for the close button, and the
                    // same at the trailing edge so the title stays centred.
                    .padding(.horizontal, 22)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Siblings rather than nested: a Button inside another Button's
            // label is a fight over the click.
            if items.count > 1 {
                HStack {
                    LibraryTabCloseButton(title: item.title) { close(item.id) }
                        .opacity(isHovered ? 1 : 0)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 6)
            }
        }
        .font(.subheadline)
        .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .frame(width: width, height: LibraryTabStrip.height)
        .background {
            LibraryTabShape(isSelected: isSelected, isHovered: isHovered || targetedID == item.id)
                .padding(.vertical, LibraryTabStrip.verticalInset)
                .padding(.horizontal, 1)
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(width: 1, height: 14)
                .opacity(showsSeparator ? 1 : 0)
                .offset(x: 0.5)
        }
        .contentShape(Rectangle())
        .onHover { isHovering in
            hoveredID = isHovering ? item.id : (hoveredID == item.id ? nil : hoveredID)
        }
        .help(item.title)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        // Dragged by its id, and dropped on another tab to take its place.
        .draggable(item.id.uuidString) {
            Text(item.title)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: LibraryTabStrip.cornerRadius))
        }
        .dropDestination(for: String.self) { dropped, _ in
            guard let raw = dropped.first, let id = UUID(uuidString: raw),
                  id != item.id, items.contains(where: { $0.id == id }) else { return false }
            move(id, index)
            return true
        } isTargeted: { isTargeted in
            targetedID = isTargeted ? item.id : (targetedID == item.id ? nil : targetedID)
        }
        .contextMenu {
            Button("Rename Tab…") {
                draftName = item.isNamed ? item.title : ""
                renamingID = item.id
            }
            if item.isNamed {
                Button(clearNameTitle) { rename(item.id, nil) }
            }
            Button("Duplicate Tab") { duplicate(item.id) }
            if items.count > 1 {
                Divider()
                Button("Close Tab") { close(item.id) }
            }
        }
        .popover(isPresented: Binding(
            get: { renamingID == item.id },
            set: { if !$0, renamingID == item.id { renamingID = nil } }
        ), arrowEdge: .bottom) {
            renamePopover(item)
        }
    }

    private func renamePopover(_ item: LibraryTabStripItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Name this tab")
                .font(.subheadline.weight(.semibold))
            TextField("Name", text: $draftName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .onSubmit { commitRename(item.id) }
            Text("Leave it empty to name the tab after what it shows.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { renamingID = nil }
                    .buttonStyle(.lampSecondary)
                    .controlSize(.small)
                Button("Rename") { commitRename(item.id) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.lampProminent)
                    .controlSize(.small)
            }
        }
        .padding(14)
    }

    private func commitRename(_ id: UUID) {
        rename(id, draftName)
        renamingID = nil
    }

    private var newTabButton: some View {
        Button(action: newTab) {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: LibraryTabStrip.newTabButtonWidth - 4, height: LibraryTabStrip.tabHeight - 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHoveringNewTab ? 0.08 : 0))
                )
                .frame(width: LibraryTabStrip.newTabButtonWidth, height: LibraryTabStrip.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringNewTab = $0 }
        .help(newTabHelp)
        .accessibilityLabel("New Tab")
    }
}

/// Runs `work` once the main run loop has drawn the pending frame.
///
/// The run loop draws in its before-waiting pass: SwiftUI renders, then
/// Core Animation commits. A one-shot observer ordered after both sees the
/// frame on its way to the screen, and hands `work` to the next turn.
@MainActor
func afterNextDraw(_ work: @escaping @MainActor () -> Void) {
    let observer = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max
    ) { _, _ in
        DispatchQueue.main.async { work() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
}

/// The tab order and open tab for Window's pair and the ⌃Tab shortcuts.
private final class CurrentTabs {
    private(set) var ids: [UUID] = []
    private(set) var selectedID: UUID?

    func update(ids: [UUID], selectedID: UUID) {
        self.ids = ids
        self.selectedID = selectedID
    }
}

/// The bar behind the tabs: a shade down from the content in light, a shade
/// darker in dark, so the raised tab — drawn in the content's own colour —
/// reads as lifted out of it. A hairline under it meets the content.
/// The bar the tabs sit in.
struct LibraryTabBarTrack: View {
    /// Whether the bar draws the line under itself, inside its height. A bar
    /// with a `Divider()` under it, as the writing's document tabs have,
    /// leaves it off: drawn twice, the line was two points thick and began a
    /// point above the line under the assistant's header beside it.
    var drawsBottomLine = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(colorScheme == .dark ? Color.black.opacity(0.22) : Color.black.opacity(0.045))
            // A shape style fills the safe area unless told not to, and the
            // bar sits right under the toolbar.
            .background(.background, ignoresSafeAreaEdges: [])
            .overlay(alignment: .bottom) {
                if drawsBottomLine {
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(height: 1)
                }
            }
    }
}

/// The open tab raised, a hovered one tinted, the rest left as the bar.
///
/// Internal rather than file-private: a writing's document tabs are drawn
/// with these three as well, so the two ranks cannot drift apart. What
/// differs there is what a tab *is* — a file, with a saved state and a
/// conflict of its own — not how it is drawn.
struct LibraryTabShape: View {
    let isSelected: Bool
    let isHovered: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LibraryTabStrip.cornerRadius, style: .continuous)
        if isSelected {
            shape
                .fill(colorScheme == .dark ? Color.white.opacity(0.13) : Color.white)
                .overlay(shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), lineWidth: 0.5))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.10), radius: 1, y: 0.5)
        } else {
            shape.fill(Color.primary.opacity(isHovered ? 0.06 : 0))
        }
    }
}

/// A tab's close button: a small cross on a circle that shows on approach.
struct LibraryTabCloseButton: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color.primary.opacity(isHovered ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Close Tab")
        .accessibilityLabel("Close \(title)")
    }
}
