import AppKit
import Foundation
import SwiftUI
import Testing
@testable import LampBibleMac

/// The writing editor's rows and the assistant's beside them line up, and
/// the format bar stays put when only its document changes.
///
/// Each hosted test draws in a window off the display, see-through and
/// passing clicks through, as the measuring harness keeps its windows.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct WritingPaneRowsTests {
    private func window(width: CGFloat, showing view: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: width, height: 120),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: view)
        window.orderBack(nil)
        return window
    }

    /// Lays the window out until `condition` holds, however long the machine
    /// takes: the suite's time limit is the only bound.
    private func waitUntil(_ window: NSWindow, _ condition: () -> Bool) async throws {
        while !condition() {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    // MARK: - Pairing

    @Test func theRowsAtOnePlaceTakeTheTallest() {
        typealias Slot = WritingPaneRows.Slot
        let shared = WritingPaneRows.shared([
            // The tabs, the list's search and an assistant header a notice
            // has made taller.
            Slot(column: .page, index: 0): 42,
            Slot(column: .list, index: 0): 42,
            Slot(column: .pane, index: 0): 70,
            // The find bar beside the setup row.
            Slot(column: .page, index: 1): 38,
            Slot(column: .pane, index: 1): 43,
            // The format bar, with nothing beside it.
            Slot(column: .page, index: 2): 42,
        ])
        #expect(shared == [0: 70, 1: 43])
    }

    final class Heights {
        var byName: [String: CGFloat] = [:]
    }

    private func row(_ name: String, natural: CGFloat, _ column: WritingPaneRows.Column, _ index: Int,
                     into heights: Heights) -> some View {
        Color.clear
            .frame(height: natural)
            .writingPaneRow(column, index)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.byName[name] = $0 }
    }

    /// Rows side by side take one height, the taller's; a row with nothing
    /// beside it keeps its own, at least the shared header height.
    @Test func rowsSideBySideTakeOneHeight() async throws {
        let heights = Heights()
        let view = HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                row("page 0", natural: 30, .page, 0, into: heights)
                row("page 1", natural: 30, .page, 1, into: heights)
            }
            VStack(spacing: 0) {
                row("pane 0", natural: 60, .pane, 0, into: heights)
            }
        }
        .sharesWritingPaneRows()
        let window = window(width: 400, showing: view)
        defer { window.close() }
        // The shared height comes round once the rows have reported theirs;
        // a pairing that never comes round is the suite's time limit.
        try await waitUntil(window) { heights.byName["page 0"] == 60 && heights.byName["page 1"] != nil }
        #expect(heights.byName["pane 0"] == 60)
        #expect(heights.byName["page 1"] == LampMetrics.paneHeaderHeight)
    }

    // MARK: - The format bar

    /// A plain view whose frame SwiftUI sets, so where the bar is drawn can
    /// be read off it.
    final class Marker: NSView {}

    struct MarkerView: NSViewRepresentable {
        func makeNSView(context: Context) -> Marker { Marker() }
        func updateNSView(_ view: Marker, context: Context) {}
    }

    private func marker(in view: NSView?) -> Marker? {
        guard let view else { return nil }
        if let marker = view as? Marker { return marker }
        for subview in view.subviews {
            if let found = marker(in: subview) { return found }
        }
        return nil
    }

    private func markerMidX(in window: NSWindow) -> CGFloat? {
        guard let marker = marker(in: window.contentView) else { return nil }
        return marker.convert(marker.bounds, to: nil).midX
    }

    private var bar: some View {
        DevotionalEditorToolbarScrollView {
            MarkerView().frame(width: 200, height: 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// A bar made anew, as one was for each document's tab, is centred in
    /// its first layout. It used to start at the leading edge and slide to
    /// the centre once its width had been measured.
    @Test func aNewBarIsCentredInItsFirstLayout() async throws {
        let window = window(width: 600, showing: bar)
        defer { window.close() }
        var first: CGFloat?
        try await waitUntil(window) {
            first = markerMidX(in: window)
            return first != nil
        }
        #expect(first == 300)
    }

    /// A change of width that nothing animates (a window resized) moves the
    /// bar to its new centre in the same layout: no turn late, and so not
    /// animated after the fact.
    @Test func aBarFollowsAWidthChangeInTheSameLayout() async throws {
        let window = window(width: 600, showing: bar)
        defer { window.close() }
        try await waitUntil(window) { markerMidX(in: window) == 300 }
        window.setContentSize(NSSize(width: 400, height: 120))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(markerMidX(in: window) == 200)
    }
}
