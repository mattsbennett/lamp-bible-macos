import AppKit
import LampCore
import LampModuleKit
import SwiftUI
import Testing
@testable import LampBibleMac

/// The line over a dictionary's articles that offers its pictures.
@MainActor
struct PictureEditionOfferRowTests {
    private typealias State = OfferedModuleDownload.State

    private static let english = Locale(identifier: "en_US")
    /// What the row is told when a download fails.
    private static let sentences = [
        "You’re offline. Connect to the internet, then try again.",
        "The download didn’t arrive whole. Try again.",
        "The pictures aren’t available right now. Try again later.",
        "Lamp couldn’t save the download. Check that this Mac has free space, then try again.",
    ]
    private static let states: [State] =
        [.idle, .downloading(0), .downloading(0.4), .downloading(1), .waiting, .installing] + sentences.map(State.failed)

    private func edition(pictures: Int, size: Int64) -> LampPictureEdition {
        let fauna = LampPictureEdition.fauna.download
        return LampPictureEdition(
            download: LampOfferedModule(
                id: fauna.id, name: fauna.name, abbreviation: fauna.abbreviation, version: fauna.version,
                url: fauna.url, size: size, sha256: fauna.sha256, refusedStorefronts: []),
            pictureCount: pictures)
    }

    private func text(_ state: State, _ edition: LampPictureEdition = .fauna, _ locale: Locale = english) -> String {
        PictureEditionOfferLine.text(for: state, of: edition, locale: locale)
    }

    // MARK: Words

    @Test func eachStateSaysItsOwnWords() {
        #expect(text(.idle, .fauna) == "153 pictures · 64 MB download")
        #expect(text(.idle, .flora) == "198 pictures · 104 MB download")
        #expect(text(.idle, .realia) == "282 pictures · 109 MB download")
        #expect(text(.downloading(0.4)) == "Downloading pictures…")
        #expect(text(.waiting) == "Waiting to add the pictures…")
        #expect(text(.installing) == "Adding the pictures…")
        for sentence in Self.sentences { #expect(text(.failed(sentence)) == sentence) }
    }

    @Test func onePictureIsNotPictures() {
        #expect(text(.idle, edition(pictures: 1, size: 1_500_000)) == "1 picture · 2 MB download")
        #expect(text(.idle, edition(pictures: 2, size: 1_499_999)) == "2 pictures · 1 MB download")
    }

    @Test func numbersAreWrittenTheReadersWay() {
        let large = edition(pictures: 1_234, size: 5_678_000_000)
        #expect(text(.idle, large) == "1,234 pictures · 5,678 MB download")
        #expect(text(.idle, large, Locale(identifier: "de_DE")) == "1.234 pictures · 5.678 MB download")
    }

    @Test func voiceOverIsToldOfEachStateAndNotOfEachStep() {
        func said(_ state: State) -> String? {
            PictureEditionOfferLine.announcement(for: state, of: .fauna, locale: Self.english)
        }
        #expect(said(.idle) == nil)
        #expect(said(.downloading(0)) == "Downloading pictures…")
        #expect(said(.downloading(0)) == said(.downloading(0.7)))
        #expect(said(.failed(Self.sentences[0])) == Self.sentences[0])
    }

    // MARK: Size

    private func line(_ state: State, _ edition: LampPictureEdition = .realia) -> PictureEditionOfferLine {
        PictureEditionOfferLine(edition: edition, state: state, start: {}, cancel: {}, announce: { _ in })
    }

    /// What the row takes in a pane this wide, over an article of any length.
    private func size(_ state: State, in width: CGFloat) -> CGSize {
        NSHostingController(rootView: line(state).environment(\.locale, Self.english))
            .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    /// The study pane at its narrowest less its insets, either side of where
    /// the buttons move, and the Dictionaries page.
    private static let widths: [CGFloat] = [
        268, 300, 340, PictureEditionOfferLine.sideBySideWidth - 1, PictureEditionOfferLine.sideBySideWidth, 440, 640, 1_000,
    ]

    @Test(arguments: widths) func theArticleBelowStaysPutAndThePaneIsNoWider(width: CGFloat) {
        let idle = size(.idle, in: width)
        #expect(idle.height > 0)
        for state in Self.states {
            let size = size(state, in: width)
            #expect(size.height == idle.height, "\(state) at \(width)")
            #expect(size.width <= width, "\(state) at \(width)")
        }
    }

    @Test func aWidePaneHasItOnOneLine() {
        #expect(size(.idle, in: 640).height <= 28)
        #expect(size(.idle, in: 268).height > size(.idle, in: 640).height)
    }

    /// Words longer than any it has now make it taller, and are never cut.
    @Test(arguments: [268, 640] as [CGFloat]) func longWordsAreNeverCut(width: CGFloat) {
        let long = State.failed(Array(repeating: Self.sentences[3], count: 5).joined(separator: " "))
        #expect(size(long, in: width).height > size(.idle, in: width).height + 13)
        #expect(size(long, in: width).width <= width)
    }

    // MARK: Buttons

    /// Holds a download that says how far it is and then waits to be let go.
    private struct Held {
        let download: OfferedModuleDownload
        let letGo: AsyncStream<Void>.Continuation

        @MainActor init(then outcome: LampModuleDownload.Outcome = .offline) {
            let (held, holding) = AsyncStream.makeStream(of: Void.self)
            letGo = holding
            download = OfferedModuleDownload { _, _, progress in
                progress(0.4)
                for await _ in held { break }
                return outcome
            }
        }
    }

    private func withModel(_ check: (LibraryModel) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = TemporaryDefaults("lamp.pictures.")
        defer { defaults.remove() }
        try await check(LibraryModel(
            library: LampLibrary(rootURL: root), defaults: defaults.defaults, agentApplicationSupportURL: nil))
    }

    private func offScreen(_ view: some View, size: CGSize) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func settle(_ window: NSWindow) async {
        for _ in 0..<20 {
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in onNextIdle { _ in continuation.resume() } }
        }
    }

    @Test(.timeLimit(.minutes(5)), arguments: [300, 640] as [CGFloat])
    func itsButtonsNameTheDictionaryAndDoWhatTheySay(width: CGFloat) async throws {
        try await withModel { model in
            let held = Held()
            defer { held.letGo.finish() }
            let edition = LampPictureEdition.fauna
            var tasks: [Task<Void, Never>?] = [], here: [String] = [], elsewhere: [String] = []
            // The same offer in two panes.
            let window = offScreen(VStack {
                PictureEditionOfferRow(edition: edition, download: held.download, start: {
                    tasks.append(held.download.start(edition.download, into: model))
                }, announce: { here.append($0) })
                PictureEditionOfferRow(edition: edition, download: held.download, start: {
                    tasks.append(held.download.start(edition.download, into: model))
                }, announce: { elsewhere.append($0) })
            }, size: CGSize(width: width, height: 300))
            defer { window.contentView = nil; window.close() }
            @MainActor func named(_ name: String) -> [SpokenElement] {
                SpokenElement.all(in: window.contentView).filter { $0.name == name }
            }
            let offer = "Download pictures for Animals in the Bible"
            let progress = "Downloading pictures for Animals in the Bible"
            let cancel = "Cancel downloading pictures for Animals in the Bible"
            try await withAssistiveReading {
                await settle(window)
                #expect(named(offer).count == 2 && named(cancel).isEmpty && named(progress).isEmpty)
                try #require(named(offer).first).press()
                while held.download.state != .downloading(0.4) { await Task.yield() }
                await settle(window)
                #expect(named(offer).isEmpty && named(cancel).count == 2 && named(progress).count == 2)
                try #require(named(cancel).first).press()
                #expect(held.download.state == .idle)
                await settle(window)
                #expect(named(offer).count == 2 && named(cancel).isEmpty)

                // Let go, it fails, and the same button asks again.
                try #require(named(offer).first).press()
                held.letGo.finish()
                await tasks.last??.value
                await settle(window)
                #expect(held.download.state == .failed(Self.sentences[0]))
                #expect(named(Self.sentences[0]).count == 2 && named(offer).count == 2)
                #expect(tasks.count == 2)
                #expect(here.first == "Downloading pictures…" && here.last == Self.sentences[0])
                #expect(here.filter { $0 == "Downloading pictures…" }.count <= 2)
                #expect(elsewhere.isEmpty)

                // Asked for again in the other pane, it is told there alone.
                let told = here.count
                try #require(named(offer).last).press()
                await tasks.last??.value
                await settle(window)
                #expect(tasks.count == 3)
                #expect(here.count == told && elsewhere.last == Self.sentences[0])
            }
        }
    }

    @Test func nothingIsPressedWhileThePicturesGoIn() async throws {
        let window = offScreen(line(.installing, .flora), size: CGSize(width: 300, height: 200))
        defer { window.contentView = nil; window.close() }
        try await withAssistiveReading {
            await settle(window)
            #expect(SpokenElement.all(in: window.contentView).map(\.name) == ["Adding the pictures…"])
        }
    }

    // MARK: Capture

    /// LAMP_PICTURES_CAPTURE names the folder the pictures of it go to.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LAMP_PICTURES_CAPTURE"] != nil))
    func theOfferDrawsOverAnArticle() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LAMP_PICTURES_CAPTURE"])
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let named: [(String, State)] = [
            ("idle", .idle), ("downloading", .downloading(0.4)), ("waiting", .waiting), ("installing", .installing),
            ("failed", .failed(Self.sentences[2])), ("failed-longest", .failed(Self.sentences[3])),
        ]
        for (name, state) in named {
            for width in [640, 300] as [CGFloat] {
                for dark in [false, true] {
                    try await EditableModuleListsTests().capture(
                        // As `DictionaryArticleView` lays out an article.
                        VStack(alignment: .leading, spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Hyena").font(.system(size: 22, weight: .bold, design: .serif))
                                Text("Animals in the Bible").font(.caption).foregroundStyle(.secondary)
                            }
                            line(state, .fauna)
                            Text("The Striped Hyena is a dog-like animal with a sloping back and a mane along its neck and shoulders. It was well known in the land of Israel, where it lived among rocks and tombs, and came out at night to feed on what other animals had left.")
                                .font(.system(size: 15, design: .serif)).lineSpacing(5)
                                .foregroundStyle(Color.lampProse)
                        }
                        .padding(StudyPaneMetrics.contentInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading),
                        size: CGSize(width: width, height: width == 300 ? 340 : 220), dark: dark,
                        to: output.appendingPathComponent("offer-\(name)-\(Int(width))-\(dark ? "dark" : "light").png"))
                }
            }
        }
    }
}
