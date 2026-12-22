import Combine
import Foundation
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import SwiftUI

/// Keeps the reader and the study tools looking at the same verse.
///
/// Each pane reports the verse that reached its top edge and listens to the subject
/// the *other* pane sends on, so neither one observes its own echo. Whether a report
/// is allowed through at all is the arbiter's call.
@MainActor
final class ReaderScrollLink: ObservableObject {
    /// Anchors travel by subject rather than `@Published` state, and that is the
    /// whole reason scrolling stays smooth. Publishing invalidates every view
    /// observing this object — which is both panes — so at scroll frequency it
    /// rebuilt the visible chapter and restyled every verse dozens of times a
    /// second. A subject moves the other pane without either body re-evaluating.
    let readerAnchors = PassthroughSubject<Int, Never>()
    let toolAnchors = PassthroughSubject<Int, Never>()

    @Published var isLinked: Bool {
        didSet {
            guard isLinked != oldValue else { return }
            defaults.set(isLinked, forKey: Self.defaultsKey)
            reset()
        }
    }

    /// Set while a note is being edited. Typing reflows the panel, and a reflow
    /// looks exactly like a scroll — without this the reader would wander off the
    /// verse as you write about it.
    @Published var isSuspended = false {
        didSet { if isSuspended != oldValue { reset() } }
    }

    private static let defaultsKey = "reader.scrollLink"
    private let defaults: UserDefaults
    private var arbiter = ScrollLinkArbiter()
    private(set) var currentReaderAnchor: Int?
    private var lastReaderAnchor: Int?
    private var lastToolAnchor: Int?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isLinked = defaults.object(forKey: Self.defaultsKey) as? Bool ?? true
    }

    func switchReader(from leaving: ReaderWorkspace, to shown: ReaderWorkspace) {
        leaving.savedReaderAnchor = currentReaderAnchor
        currentReaderAnchor = shown.savedReaderAnchor
        reset()
    }

    func readerDidScroll(to reference: Int?) {
        guard let reference else { return }
        currentReaderAnchor = reference

        // The unchanged-anchor check comes first because claiming has a side
        // effect: a pane that reports the same verse on every frame of a long
        // scroll would hold the link open without ever needing to move anything.
        guard reference != lastReaderAnchor, canDrive(.reader) else { return }
        lastReaderAnchor = reference
        readerAnchors.send(reference)
    }

    func toolDidScroll(to reference: Int?) {
        guard let reference, reference != lastToolAnchor, canDrive(.tool) else { return }
        lastToolAnchor = reference
        toolAnchors.send(reference)
    }

    /// Record the position a tool adopted from the reader without echoing it back.
    /// Subsequent layout reports for that same position are initialization noise,
    /// not a user scroll.
    func toolDidAdopt(_ reference: Int?) {
        lastToolAnchor = reference
    }

    /// Direct manipulation always wins immediately. The quiet-time arbiter is for
    /// ambiguous layout and programmatic-scroll reports; once the user starts a
    /// wheel, trackpad, or drag gesture, its source is no longer ambiguous.
    func readerUserScrollDidBegin() {
        userScrollDidBegin(from: .reader)
    }

    func toolUserScrollDidBegin() {
        userScrollDidBegin(from: .tool)
    }

    /// A person is still scrolling the tool: keep its lead. The tool reports
    /// only when the passage at its top changes, which in a long commentary
    /// passage takes longer than the arbiter's settle interval, and the
    /// reader's own report of the move it was given would then take the link
    /// back in the middle of the gesture.
    func toolUserScrollContinues() {
        guard isLinked, !isSuspended else { return }
        _ = arbiter.claim(.tool)
    }

    /// Hand control back after a chapter change or a jump, so the first scroll in
    /// either pane is honoured rather than losing to whoever moved last.
    func reset() {
        arbiter.reset()
        lastReaderAnchor = nil
        lastToolAnchor = nil
    }

    /// Preserve the reader as the source of truth while a newly selected study
    /// pane lays out at its default (usually first-verse) position.
    func prepareForStudyPaneChange() {
        reset()
        guard currentReaderAnchor != nil, isLinked, !isSuspended else { return }
        _ = arbiter.claim(.reader)
    }

    private func canDrive(_ source: ScrollLinkSource) -> Bool {
        guard isLinked, !isSuspended else { return false }
        return arbiter.claim(source)
    }

    private func userScrollDidBegin(from source: ScrollLinkSource) {
        guard isLinked, !isSuspended else { return }
        arbiter.reset()
        _ = arbiter.claim(source)
        // Force the gesture's first visibility report through even when it starts
        // on the same anchor that the pane last reported during layout.
        switch source {
        case .reader: lastReaderAnchor = nil
        case .tool: lastToolAnchor = nil
        }
    }
}

// The View menu reaches the frontmost reader's link through `.focusedObject`
// rather than a focused value. A focused *value* would have to be a fresh struct
// built on every body evaluation, and SwiftUI cannot tell one from the last —
// which is what "FocusedValue update tried to update multiple times per frame"
// means. The object is the same instance every time, so nothing re-publishes.

/// A covered tool keeps its exact offset unless its rows or the reader's
/// place changed. A selection follows even with scroll linking turned off.
struct CoveredStudyPosition<Document: Equatable> {
    let document: Document
    let anchor: Int?
    let focus: Int?

    @MainActor
    func destination(on document: Document, link: ReaderScrollLink, focus: Int?) -> Int? {
        if link.isLinked, !link.isSuspended, anchor != link.currentReaderAnchor,
           let current = link.currentReaderAnchor { return current }
        if self.focus != focus, let focus { return focus }
        return self.document != document ? link.currentReaderAnchor ?? focus : nil
    }
}

/// Verse and Notes can acquire their first rows while Chat is up. Only
/// a pane that has actually been visible has a scroll position to keep.
enum VersePanePosition {
    case new, visible, covered(CoveredStudyPosition<[VerseAnchor]>)

    @MainActor
    mutating func update(isOnScreen: Bool, anchors: [VerseAnchor], focus: Int?, link: ReaderScrollLink) -> Int? {
        guard isOnScreen else {
            if case .visible = self {
                self = .covered(CoveredStudyPosition(document: anchors, anchor: link.currentReaderAnchor, focus: focus))
            }
            return nil
        }
        let reference: Int?
        switch self {
        case .new: reference = link.currentReaderAnchor ?? focus
        case .visible: return nil
        case .covered(let saved): reference = saved.destination(on: anchors, link: link, focus: focus)
        }
        self = .visible
        guard let reference else { return nil }
        return VerseAnchorResolver.anchor(for: reference, in: anchors)?.reference
    }
}

/// Wraps a verse-anchored study panel in the reader's scroll link.
///
/// Children must carry `.id(Int)` matching an anchor's `reference`; anything else
/// (section headers, empty-state text) is invisible to the link because SwiftUI
/// only reports targets whose identifier is the type asked for.
struct VerseAnchoredScrollView<Content: View>: View {
    let anchors: [VerseAnchor]
    /// The verse the reader has selected. Following it is selection, not scroll
    /// linking, so it happens whether or not the link is on — and it covers the
    /// case where clicking a verse already at the top scrolls the reader nowhere
    /// and so reports nothing.
    var focusedReference: Int?
    /// A change that re-lays every card out (the notes pane switching
    /// between Read and Edit): the focused verse is scrolled to again once
    /// the new cards are in, or the old offset lands somewhere else.
    var relayout: Int = 0
    /// A verse to scroll to as soon as it has a card here, wherever the reader
    /// or this pane is, and what to do once it has been.
    var landing: Int?
    var landed: () -> Void = {}
    @ViewBuilder let content: Content

    @EnvironmentObject private var scrollLink: ReaderScrollLink
    /// The tab's pane, to tell whether it is on screen: the scroll link is
    /// the window's, and a pane kept out of sight must neither follow the
    /// reader on screen nor speak for it.
    @Environment(StudyPaneState.self) private var pane: StudyPaneState?
    private var isOnScreen: Bool { pane?.isStudyOnScreen ?? true }
    private struct Arrival: Equatable {
        let isOnScreen: Bool
        let landing: Int?
    }
    private var arrival: Arrival {
        Arrival(isOnScreen: isOnScreen, landing: anchors.contains { $0.reference == landing } ? landing : nil)
    }
    @State private var position = VersePanePosition.new
    @State private var isAdoptingReaderPosition = true
    @State private var pendingInitialAnchor: Int?
    @State private var visibleAnchors: [Int] = []

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        content
                    }
                    .scrollTargetLayout()

                    // This must be an eager sibling of the lazy content. If it is
                    // the lazy stack's last child, SwiftUI discovers its height
                    // only near the bottom and changes the scrollbar range.
                    Color.clear
                        .containerRelativeFrame(.vertical) { viewportHeight, _ in
                            ReaderScrollTail.height(for: viewportHeight)
                        }
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Named rather than the default `.padding()`, which happens to
                // be the same 16pt: the study panes' loading and empty states
                // line up with this number, and a silent change to it would
                // reintroduce the lurch they were aligned to remove.
                .padding([.horizontal, .bottom], StudyPaneMetrics.contentInset)
            }
            // The top inset as a margin of the scroll view, not padding on
            // its content: `scrollTo(_:anchor: .top)` stops a verse at the
            // margin, where it put padding above the scrolled-to verse out of
            // sight and left its heading flush against the tabs.
            .contentMargins(.top, StudyPaneMetrics.contentInset, for: .scrollContent)
            .onScrollTargetVisibilityChange(idType: Int.self) { visible in
                guard isOnScreen else { return }
                // The scroll view first lays out at its first item, even when it
                // is about to adopt a retained reader position. Never publish
                // that transient position back to the reader.
                if isAdoptingReaderPosition {
                    visibleAnchors = visible
                    if let pendingInitialAnchor,
                       visible.contains(pendingInitialAnchor) {
                        scrollLink.toolDidAdopt(visible.min())
                        self.pendingInitialAnchor = nil
                        isAdoptingReaderPosition = false
                    }
                    return
                }
                scrollLink.toolDidScroll(to: visible.min())
            }
            .onScrollPhaseChange { oldPhase, newPhase in
                guard isOnScreen, !oldPhase.isUserDriven, newPhase.isUserDriven else { return }
                scrollLink.toolUserScrollDidBegin()
            }
            .onReceive(scrollLink.readerAnchors) { reference in
                guard isOnScreen else { return }
                scroll(proxy, to: reference)
            }
            .task(id: arrival) {
                guard !Task.isCancelled, pane?.isOnScreen != false else { return }
                let kept = position.update(
                    isOnScreen: isOnScreen, anchors: anchors, focus: focusedReference, link: scrollLink
                )
                let landing = isOnScreen ? arrival.landing : nil
                guard let target = landing ?? kept else {
                    pendingInitialAnchor = nil
                    isAdoptingReaderPosition = false
                    return
                }
                scrollLink.prepareForStudyPaneChange()
                isAdoptingReaderPosition = true
                pendingInitialAnchor = target

                // Give the scroll targets one layout pass, then keep suppressing
                // their setup reports until the requested target becomes visible.
                await Task.yield()
                guard !Task.isCancelled, isOnScreen else { return }
                proxy.scrollTo(target, anchor: .top)
                defer { if landing != nil, !Task.isCancelled { landed() } }

                // `scrollTo` can be a no-op when the target was already visible,
                // in which case SwiftUI sends no second visibility callback. End
                // setup deterministically, seeding whichever anchor it actually
                // reported so a late duplicate cannot echo into the reader.
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled,
                      pendingInitialAnchor == target else { return }
                guard isOnScreen else {
                    pendingInitialAnchor = nil
                    isAdoptingReaderPosition = false
                    return
                }
                scrollLink.toolDidAdopt(visibleAnchors.min() ?? target)
                pendingInitialAnchor = nil
                isAdoptingReaderPosition = false
            }
            .onChange(of: focusedReference) { _, reference in
                guard isOnScreen else { return }
                scrollLink.reset()
                scroll(proxy, to: reference)
            }
            .onChange(of: relayout) { _, _ in
                guard isOnScreen else { return }
                // The reader stays where it is: this pane is following it,
                // not leading it to wherever the new cards happen to fall.
                scrollLink.prepareForStudyPaneChange()
                Task {
                    await Task.yield()
                    scroll(proxy, to: focusedReference)
                    // Lazy cards report their real heights as they come in;
                    // land again once they have.
                    try? await Task.sleep(for: .milliseconds(150))
                    scroll(proxy, to: focusedReference)
                }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to reference: Int?) {
        guard isOnScreen, let anchor = resolvedAnchor(for: reference) else { return }
        proxy.scrollTo(anchor, anchor: .top)
    }

    private func resolvedAnchor(for reference: Int?) -> Int? {
        guard let reference else { return nil }
        return VerseAnchorResolver.anchor(for: reference, in: anchors)?.reference
    }
}

extension ScrollPhase {
    /// Programmatic `scrollTo` movement is `.animating`; every other moving phase
    /// originates with direct manipulation and should take link ownership.
    var isUserDriven: Bool {
        switch self {
        case .tracking, .interacting, .decelerating: true
        case .idle, .animating: false
        }
    }
}
