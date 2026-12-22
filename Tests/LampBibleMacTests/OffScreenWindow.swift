import AppKit
import Foundation
import Testing

extension NSWindow {
    /// Shows a test's window, which stays off screen, without AppKit's
    /// opening and closing animations. On a Mac whose display is asleep, such
    /// an animation never ended, wherever the window was, and held a thread of
    /// the user-interactive queue. Each window closed took one more of the 64
    /// there are. With none left, no web page in the process loads.
    func showOffScreen() {
        animationBehavior = .none
        orderBack(nil)
    }
}

@Suite struct OffScreenWindowTests {
    @Test @MainActor func aWindowShownOffScreenDoesNotAnimate() {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.showOffScreen()
        #expect(window.isVisible && window.animationBehavior == .none)
    }

    /// The usual calls that show a window appear in no other test file here.
    @Test func noTestShowsAWindowItself() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "OffScreenWindow.swift" }
        try #require(files.count > 100)
        let shows = #/\.((orderBack|orderFront|orderFrontRegardless|makeKeyAndOrderFront)\((nil|self)?\)|order\(\.(above|below)|setIsVisible\(true)/#
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let showsOne = text.firstMatch(of: shows) != nil
            #expect(!showsOne, "\(file.lastPathComponent) shows a window itself")
        }
    }
}
