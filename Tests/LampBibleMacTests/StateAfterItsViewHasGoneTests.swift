import AppKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// What a closure a view handed out can still do with that view's state once
/// the view has gone. The writing editor relies on it: a page let go is read
/// after its editor may have been taken down, and its text is written into
/// the editor's state and saved from there
/// (`lamp-bible-core/Documentation/PageTextHandOffPlan.md`, item 5a).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5)))
struct StateAfterItsViewHasGoneTests {
    /// The closures a probe view hands out as it appears.
    final class Probe {
        var setText: ((String) -> Void)?
        var text: (() -> String)?
        var setItem: ((String) -> Void)?
        var item: (() -> String)?
        var disappeared = false
    }

    struct ProbeView: View {
        let probe: Probe
        @State private var text = "start"
        @State private var items = ["first"]

        var body: some View {
            Text(text).onAppear {
                probe.setText = { text = $0 }
                probe.text = { text }
                probe.setItem = { items[0] = $0 }
                probe.item = { items[0] }
            }
            .onDisappear { probe.disappeared = true }
        }
    }

    final class Host: ObservableObject {
        @Published var generation = 0
    }

    /// The probe shown under `generation` 0; a later generation is another
    /// view, with a probe of its own.
    struct HostView: View {
        @ObservedObject var host: Host
        let probe: Probe

        var body: some View {
            ProbeView(probe: host.generation == 0 ? probe : Probe()).id(host.generation)
        }
    }

    private func window(showing view: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 200, height: 100),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.showOffScreen()
        return window
    }

    /// Waits until `condition` holds, however long the machine takes to get
    /// there: what is tested is what a closure can do once the view has gone,
    /// not how soon SwiftUI takes it down. A deadline here was a ceiling a
    /// loaded machine reached (22 s at a load of 100–290 on minitail,
    /// 2026-11-30), failing a test whose answer had not changed. The suite's
    /// time limit is the only bound, against a view that never goes at all.
    /// Each pass asks the window to lay out, so SwiftUI's update runs as soon
    /// as the main thread is free rather than on its next frame.
    private func waitUntil(_ window: NSWindow?, _ condition: () -> Bool) async throws {
        while !condition() {
            window?.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func expectStateStillWorks(_ probe: Probe) {
        #expect(probe.disappeared, "the view had gone")
        probe.setText?("written after")
        #expect(probe.text?() == "written after", "text read back: \(String(describing: probe.text?()))")
        probe.setItem?("item after")
        #expect(probe.item?() == "item after", "item read back: \(String(describing: probe.item?()))")
    }

    /// Taken down by an `.id` change in a window still open, as choosing
    /// another writing takes the editor down.
    @Test func aGoneViewsStateStillTakesAndGivesWhatIsWrittenAfterAnIDChange() async throws {
        let probe = Probe()
        let host = Host()
        let window = window(showing: HostView(host: host, probe: probe))
        defer { window.close() }
        try await waitUntil(window) { probe.text?() == "start" }
        host.generation = 1
        try await waitUntil(window) { probe.disappeared }
        expectStateStillWorks(probe)
    }

    /// Taken down with its window, as closing the editor's window does.
    @Test func aGoneViewsStateStillTakesAndGivesWhatIsWrittenAfterItsWindowCloses() async throws {
        let probe = Probe()
        var window: NSWindow? = window(showing: ProbeView(probe: probe))
        try await waitUntil(window) { probe.text?() == "start" }
        window?.close()
        window?.contentView = nil
        window = nil
        try await waitUntil(nil) { probe.disappeared }
        expectStateStillWorks(probe)
    }
}
