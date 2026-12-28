import SwiftUI

/// The detail column's places: the Reader, always mounted, and each other
/// place kept mounted once it has been shown, out of sight behind the one
/// chosen. A place made anew lays out all it shows before anything appears;
/// one kept only has to come forward.
///
/// Its own view, so what it notes as the choice changes redraws the places
/// and not the library around them.
struct LibraryPlaceStack<Reader: View, Place: View>: View {
    let shown: LibrarySection?
    let aiEnabled: Bool
    /// The Reader, told whether it is in use and whether its toolbar is up.
    @ViewBuilder let reader: (_ isShown: Bool, _ showsChrome: Bool) -> Reader
    @ViewBuilder let place: (LibrarySection?) -> Place
    @State private var visited: Set<LibrarySection> = []
    @State private var chrome = PlaceChrome()

    /// Whether a place stays once shown. Writing is made anew: what it does
    /// as it goes puts its open editor away and frees the writing for other
    /// windows. Search runs its search again and takes the keyboard as it
    /// appears.
    static func keeps(_ section: LibrarySection) -> Bool {
        switch section {
        case .devotionals, .search: false
        default: true
        }
    }

    private var kept: [LibrarySection] {
        LibrarySection.allCases.filter { section in
            section != .reader && Self.keeps(section) && (visited.contains(section) || section == shown)
                && (aiEnabled || !section.place.needsAI)
        }
    }

    var body: some View {
        PlacesLayout {
            stand(.reader) {
                let showsChrome = chrome.isUp(for: .reader, shown: shown)
                reader(shown == .reader || showsChrome, showsChrome)
            }
            ForEach(kept, id: \.self) { section in
                stand(section) { place(section) }
            }
            if shown.map({ !Self.keeps($0) }) ?? true {
                place(shown).id(shown)
            }
        }
        .onChange(of: shown, initial: true) { _, shown in
            if let shown, !visited.contains(shown) { visited.insert(shown) }
            chrome.follow(shown)
        }
    }

    private func stand(_ section: LibrarySection, @ViewBuilder content: @escaping () -> some View) -> some View {
        let isShown = section == shown
        let showsChrome = chrome.isUp(for: section, shown: shown)
        // A place on its way out is told so with its toolbar, a turn after
        // the next one shows: told at once, it was drawn again in the turn
        // that shows the next. Its commands ask `placeCommands` meanwhile.
        let isInUse = isShown || showsChrome
        return OutOfSightUpdates(isShown: isInUse, content: content)
            .equatable()
            .environment(\.isPlaceShown, isInUse)
            .environment(\.placeCommands, PlaceCommands(section: section, chrome: chrome))
            .environment(\.showsPlaceChrome, showsChrome)
            .disabled(!isInUse)
            .opacity(isShown ? 1 : 0)
            // Never faded: opacity part way puts a window of text through an
            // offscreen buffer on every frame.
            .animation(nil, value: isShown)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
            .layoutValue(key: PlacesLayout.Standing.self, value: .init(section: section, isShown: isShown))
    }
}

/// Whose toolbar, search field and title the window has. They follow the
/// place shown by a turn: making a toolbar takes several times as long as
/// bringing a kept place forward, and the place shouldn't wait for it.
@MainActor @Observable
final class PlaceChrome {
    private(set) var section: LibrarySection?
    /// The place chosen, from the moment it is.
    @ObservationIgnored fileprivate(set) var wanted: LibrarySection?
    @ObservationIgnored private var hasFollowed = false

    /// Up for the place shown, and for the one before it until its turn
    /// comes. Not beside a place made anew, which brings its own at once.
    func isUp(for section: LibrarySection, shown: LibrarySection?) -> Bool {
        guard self.section == section else { return false }
        return shown == section || shown.map(LibraryPlaceStack<EmptyView, EmptyView>.keeps) ?? false
    }

    /// The last place asked for wins, so going past a place never makes its
    /// toolbar.
    func follow(_ shown: LibrarySection?) {
        wanted = shown
        guard hasFollowed else {
            hasFollowed = true
            section = shown
            return
        }
        onNextIdle { [self] _ in
            if section != wanted { section = wanted }
        }
    }
}

/// Whether a place takes commands: not from the moment another is chosen.
/// Asked as each command comes, so nothing is drawn again for it.
@MainActor
struct PlaceCommands: Equatable {
    let section: LibrarySection
    let chrome: PlaceChrome

    var areTaken: Bool { chrome.wanted == section }

    nonisolated static func == (old: Self, new: Self) -> Bool {
        old.section == new.section && old.chrome === new.chrome
    }
}

/// Gives the place shown the whole column. One out of sight keeps the size it
/// was last shown at, so resizing the window lays out only what can be seen.
struct PlacesLayout: Layout {
    struct Standing: LayoutValueKey {
        struct Value: Equatable {
            var section: LibrarySection?
            var isShown = true
        }
        static let defaultValue = Value()
    }

    typealias Cache = [LibrarySection: CGSize]

    func makeCache(subviews: Subviews) -> Cache { [:] }
    func updateCache(_ cache: inout Cache, subviews: Subviews) {}

    /// As big as it is told, asking no place: a scroll view answers by
    /// measuring all it holds.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    /// None but its own edges. Left to be worked out, each switch measured
    /// every place kept, a third of the time it took.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) -> CGFloat? { nil }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        for subview in subviews {
            let standing = subview[Standing.self]
            var size = bounds.size
            if let section = standing.section {
                if standing.isShown { cache[section] = size } else { size = cache[section] ?? size }
            }
            subview.place(at: bounds.origin, proposal: ProposedViewSize(size))
        }
    }
}

private struct IsPlaceShownKey: EnvironmentKey { static let defaultValue = true }
private struct PlaceCommandsKey: EnvironmentKey { static let defaultValue: PlaceCommands? = nil }
private struct ShowsPlaceChromeKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    /// Whether the library place a view is in is the one shown. True for a
    /// view in no place, as in a window of its own.
    var isPlaceShown: Bool {
        get { self[IsPlaceShownKey.self] }
        set { self[IsPlaceShownKey.self] = newValue }
    }

    /// Whether the place a view is in takes commands. Nil in no place, where
    /// they always are.
    var placeCommands: PlaceCommands? {
        get { self[PlaceCommandsKey.self] }
        set { self[PlaceCommandsKey.self] = newValue }
    }

    /// Whether that place's toolbar, search field and title are the window's.
    var showsPlaceChrome: Bool {
        get { self[ShowsPlaceChromeKey.self] }
        set { self[ShowsPlaceChromeKey.self] = newValue }
    }
}

extension View {
    /// The window's title, toolbar and search field for this place. They
    /// hang from a view of their own, behind it, that comes and goes: a
    /// search field put on the place itself couldn't go without the place
    /// being made anew.
    func placeChrome(@ViewBuilder _ chrome: @escaping (Color) -> some View) -> some View {
        modifier(PlaceChromeModifier(chrome: chrome))
    }

    /// Runs each time the place comes into view, first or again.
    func onPlaceShown(_ action: @escaping () -> Void) -> some View {
        modifier(OnPlaceShown(shown: action, hidden: {}))
    }

    /// Runs each time the place goes out of view, kept or not.
    func onPlaceHidden(_ action: @escaping () -> Void) -> some View {
        modifier(OnPlaceShown(shown: {}, hidden: action))
    }

    /// `task(id:)` for as long as the place is in view: cancelled when it
    /// goes, and run again when it is back.
    func placeTask(id: some Equatable = 0, _ action: @escaping @MainActor () async -> Void) -> some View {
        modifier(PlaceTask(id: id, action: action))
    }
}

private struct PlaceChromeModifier<Chrome: View>: ViewModifier {
    @ViewBuilder let chrome: (Color) -> Chrome
    @Environment(\.showsPlaceChrome) private var shows

    func body(content: Content) -> some View {
        content.background { if shows { chrome(Color.clear) } }
    }
}

private struct OnPlaceShown: ViewModifier {
    let shown: () -> Void
    let hidden: () -> Void
    @Environment(\.isPlaceShown) private var isShown

    func body(content: Content) -> some View {
        content
            .onAppear { if isShown { shown() } }
            .onChange(of: isShown) { _, isShown in isShown ? shown() : hidden() }
            .onDisappear { if isShown { hidden() } }
    }
}

private struct PlaceTask<ID: Equatable>: ViewModifier {
    private struct Key: Equatable {
        let id: ID
        let isShown: Bool
    }

    let id: ID
    let action: @MainActor () async -> Void
    @Environment(\.isPlaceShown) private var isShown

    func body(content: Content) -> some View {
        content.task(id: Key(id: id, isShown: isShown)) {
            if isShown { await action() }
        }
    }
}
