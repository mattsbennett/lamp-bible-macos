import SwiftUI

/// A window takes its least size from its content measured at its least
/// width, where text free to wrap breaks after nearly every letter. A writing's
/// title asked 1385 points of a 923-point screen that way, and a one-line
/// notice 1398: the window can't grow past the screen, so its content is laid
/// out taller than it and centred, its top out of reach.
extension View {
    /// Wraps to its full height at any width it is laid out at, never cut,
    /// and asks for no height at a width too narrow to hold a word.
    func wrapsAtFullHeight() -> some View {
        NoHeightWhenUnreadable { fixedSize(horizontal: false, vertical: true) }
    }

    /// What a notice above a page says: all of it, scrolling past a height
    /// that leaves the page its room, as a title in it can be any length.
    func wrapsAsANotice() -> some View {
        let words = fixedSize(horizontal: false, vertical: true)
        return ViewThatFits(in: .vertical) {
            words
            ScrollView { words }
        }
        .frame(maxHeight: WindowHeight.mostNotice)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Fills the height it is given, and asks for the same least height
    /// whatever it holds, so that nothing shown in a window's sections can
    /// make its content taller than the window.
    func asksItsWindowForTheSameHeight() -> some View {
        frame(minHeight: WindowHeight.leastSection, maxHeight: .infinity, alignment: .top)
    }
}

enum WindowHeight {
    /// Room for an editor's rows, a few lines of its page and its status bar.
    static let leastSection: CGFloat = 400
    static let mostNotice: CGFloat = 120
}

private struct NoHeightWhenUnreadable: Layout {
    /// Narrower than any word of a title at its smallest size.
    static let unreadableWidth: CGFloat = 40

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        if let width = proposal.width, width < Self.unreadableWidth {
            return CGSize(width: width, height: 0)
        }
        return subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
