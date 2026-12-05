import SwiftUI

/// The rows across the top of a writing being edited, paired by their place
/// from the top across its columns (the writing list, the page and the
/// assistant), so that the line under each row meets the line under the
/// rows beside it.
///
/// The columns hold different rows. The page has its document tabs, a
/// conflict, the find bar and the format bar, each only while it is there;
/// the assistant has its header, then its setup or the chat's status row;
/// the list has its search. Rows side by side were each as tall as what they
/// held, so the line under them stepped at the pane's divider: the chat's
/// status row stood 9 points short of the format bar beside it, the find bar
/// 5 short of the setup row, and a notice wrapping in the assistant's header
/// made it 28 taller than the tabs. Now the rows at one place take the
/// tallest of their heights, whatever each holds: a find bar showing Replace
/// too, a setup row gone to two lines in a narrow pane, a notice.
///
/// A row with nothing beside it keeps its own height, and nothing is drawn
/// opposite it to make up the difference: with the find bar open the page
/// has a row more than the assistant, and the assistant's content just goes
/// on beneath its own rows. The list takes part with its search alone: what
/// lies under it differs between the window and the Writing section.
///
/// Every row is at least `LampMetrics.paneHeaderHeight`, so in the common
/// case, one line in each, the rows already agree and nothing waits on a
/// measurement. The extra room a taller neighbour asks for goes beneath a
/// row's content, which keeps its own controls on the line they share with
/// their neighbour's first.
enum WritingPaneRows {
    enum Column: Hashable {
        case list
        case page
        case pane
    }

    struct Slot: Hashable {
        let column: Column
        let index: Int
    }

    /// The height the rows at each place take, by place from the top: the
    /// tallest of them, at each place where more than one column has a row.
    static func shared(_ heights: [Slot: CGFloat]) -> [Int: CGFloat] {
        let places = Dictionary(grouping: heights, by: { $0.key.index })
        return places.compactMapValues { rows in
            rows.count > 1 ? rows.map(\.value).max() : nil
        }
    }
}

/// Each row's own height, by its column and place.
struct WritingPaneRowsKey: PreferenceKey {
    static let defaultValue: [WritingPaneRows.Slot: CGFloat] = [:]

    static func reduce(
        value: inout [WritingPaneRows.Slot: CGFloat],
        nextValue: () -> [WritingPaneRows.Slot: CGFloat]
    ) {
        value.merge(nextValue()) { max($0, $1) }
    }
}

extension EnvironmentValues {
    /// Each pair's height, by its place from the top (`WritingPaneRows`).
    @Entry var writingPaneRowHeights: [Int: CGFloat] = [:]
}

private struct WritingPaneRow: ViewModifier {
    let column: WritingPaneRows.Column
    let index: Int?
    @Environment(\.writingPaneRowHeights) private var heights

    func body(content: Content) -> some View {
        // The same modifiers whether the row has a place or not, so a row
        // that moves out of the pairing (the chat's status row, once the
        // setup opens above it) keeps its identity and what it holds.
        content
            .frame(minHeight: index == nil ? nil : LampMetrics.paneHeaderHeight)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: WritingPaneRowsKey.self,
                        value: index.map { [WritingPaneRows.Slot(column: column, index: $0): proxy.size.height] } ?? [:]
                    )
                }
            }
            .frame(minHeight: index.flatMap { heights[$0] }, alignment: .top)
    }
}

private struct SharesWritingPaneRows: ViewModifier {
    @State private var heights: [Int: CGFloat] = [:]

    func body(content: Content) -> some View {
        content
            .environment(\.writingPaneRowHeights, heights)
            .onPreferenceChange(WritingPaneRowsKey.self) { reported in
                let shared = WritingPaneRows.shared(reported)
                if shared != heights { heights = shared }
            }
    }
}

extension View {
    /// This view is the row at `index` from the top of `column`, or, with no
    /// index, a row that isn't paired just now (`WritingPaneRows`).
    func writingPaneRow(_ column: WritingPaneRows.Column, _ index: Int?) -> some View {
        modifier(WritingPaneRow(column: column, index: index))
    }

    /// Pairs the rows of the columns inside this view: the view that holds
    /// the writing list and the editor beside it.
    func sharesWritingPaneRows() -> some View {
        modifier(SharesWritingPaneRows())
    }
}
