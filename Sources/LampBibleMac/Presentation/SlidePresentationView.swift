import AppKit
import LampCore
import LampPresentationUI
import SwiftUI

/// Where Play asks a presenter to begin: the slide chosen in Slide Studio.
///
/// Handed over beside the window's request rather than in it.
/// `openWindow(value:)` brings forward a window whose value is equal, so a
/// request naming the slide would open a second presenter on a deck
/// already being shown each time Play was pressed on another slide. Naming
/// the deck alone, the presenter already open comes forward and hears the
/// cue here, and the request keeps the coded form it has always had.
@MainActor
final class SlidePresenterCues: ObservableObject {
    static let shared = SlidePresenterCues()

    struct Cue: Equatable {
        let slideID: String?
        /// The deck as Studio showed and stored it when Play was pressed,
        /// which the presenter presents rather than what it finds on disk:
        /// sync or another window may have written another revision since,
        /// one the presenter would reset a live presentation to (Codex,
        /// round 5). Nil from a cue that names no deck.
        let deck: LampPresentationDeck?
        /// Each press of Play its own, so pressing it again on the same
        /// slide still brings an open presenter back to it.
        let token = UUID()
    }

    /// The last cue for each deck, by its id.
    @Published private(set) var cues: [String: Cue] = [:]

    /// Cues the presenter of `deck`, as stored, at the slide `slideID`.
    func cue(_ slideID: String?, in deck: LampPresentationDeck) {
        cues[deck.id] = Cue(slideID: slideID, deck: deck)
    }
}

/// The slide a presentation begins at.
enum SlidePresentationStart {
    /// Where among the slides shown, those not skipped while presenting, a
    /// presentation of `slides` begins when Play is pressed with `slideID`
    /// chosen: at that slide; where it is skipped, at the next one shown
    /// after it; else, or with no slide of the deck's chosen, at the first.
    static func index(of slideID: String?, in slides: [LampPresentationSlide]) -> Int {
        guard let slideID, let chosen = slides.firstIndex(where: { $0.id == slideID }),
              let shown = slides[chosen...].firstIndex(where: { !$0.isHidden }) else { return 0 }
        return slides[..<shown].filter { !$0.isHidden }.count
    }

    /// What Play does to a presentation already open: it presents the cued
    /// slide from its start, as arriving at any new slide does. The slide
    /// arrives afresh at its first step, its own view rebuilt, the screen
    /// lit and its clip unpaused, whatever was on screen before: the same
    /// slide, another in its place, or the slide with its clip replaced.
    ///
    /// Asked of the presenter's state so a test can hold that none of it
    /// carries over (Codex, rounds 1 to 3: a blackout, then a pause, kept
    /// by a cue the presenter took for staying where it was).
    /// What a presenter does with a cue: presents the deck the cue carries,
    /// or else the one on disk, from the cued slide's start (`cued`), whether
    /// it was showing a deck or recovering from one it couldn't show; where
    /// that deck has nothing to show, it stays as it was, or says why where
    /// it was showing nothing (Codex, round 5).
    enum CueOutcome: Equatable {
        case present(LampPresentationDeck, Cued)
        case stay
        case unavailable
    }

    static func outcome(
        of cue: SlidePresenterCues.Cue, onDisk: () -> LampPresentationDeck?, showing: Bool,
        from position: LampPresentationPosition, isBlack: Bool, isClipPaused: Bool
    ) -> CueOutcome {
        guard let deck = cue.deck ?? onDisk(), deck.slides.contains(where: { !$0.isHidden }) else {
            return showing ? .stay : .unavailable
        }
        return .present(deck, cued(cue.slideID, in: deck.slides, from: position, isBlack: isBlack, isClipPaused: isClipPaused))
    }

    struct Cued: Equatable {
        var position: LampPresentationPosition
        var isBlack = false
        var isClipPaused = false
        /// Always: the slide's view is made anew, as for a new slide.
        var arrivesAfresh = true
    }

    static func cued(
        _ slideID: String?, in slides: [LampPresentationSlide],
        from position: LampPresentationPosition, isBlack: Bool, isClipPaused: Bool
    ) -> Cued {
        Cued(position: LampPresentationPosition(slide: index(of: slideID, in: slides), step: 0))
    }
}

struct SlidePresentationView: View {
    @EnvironmentObject private var model: LibraryModel
    @EnvironmentObject private var remoteHost: LampPresentationRemoteHost
    @ObservedObject private var cues = SlidePresenterCues.shared

    let request: SlidePresentationRequest

    @State private var deck: LampPresentationDeck?
    /// The slide on screen and how far into its reveal; see
    /// `LampPresentationPosition` for what a click does.
    @State private var position = LampPresentationPosition()
    /// Counts changes of slide, so the slide arriving is always drawn above
    /// the one leaving.
    @State private var slideLayer = 0
    @State private var isBlack = false
    /// Whether the presenter has paused the slide's clip. A new slide, or a
    /// step back before the clip, starts it unpaused.
    @State private var isClipPaused = false
    @State private var errorMessage: String?
    @State private var presentationStartedAt = Date()

    private var visibleSlides: [LampPresentationSlide] {
        deck?.slides.filter { !$0.isHidden } ?? []
    }

    private var currentIndex: Int { position.slide }

    private var currentSlide: LampPresentationSlide? {
        guard visibleSlides.indices.contains(currentIndex) else { return nil }
        return visibleSlides[currentIndex]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let deck, let currentSlide {
                LampPresentationSlideCanvas(
                    slide: currentSlide,
                    deck: deck,
                    store: LampPresentationDeckStore(rootURL: model.library.rootURL)
                )
                    .revealed(atStep: position.step)
                    // In front of the room, so a picture set to drift does,
                    // from when this slide arrived (each has its own id), and
                    // a clip plays at its step.
                    .presenting(clipPaused: isClipPaused)
                    .aspectRatio(deck.aspectRatio.ratio, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // One view per slide, so a change of slide is the old one
                    // giving way to the new — a dissolve when animated, a cut
                    // when not — while a step within it fades its parts in.
                    // Its arrival too, so a slide Play presents again from
                    // its start is made anew, as a new slide is.
                    .id("\(currentSlide.id)#\(slideLayer)")
                    // The arriving slide fades in over the one leaving, which
                    // stays whole beneath it until it has gone. Both fading
                    // at once over the black dimmed the screen midway, even
                    // between two slides of the same colour.
                    .transition(.lampSlide)
                    // Each slide above the one before it, whichever way the
                    // presenter moves, and above the black throughout.
                    .zIndex(Double(slideLayer) + 1)
                    .opacity(isBlack ? 0 : 1)
            } else if let errorMessage {
                ContentUnavailableView(
                    "Presentation Unavailable",
                    systemImage: "rectangle.on.rectangle.slash",
                    description: Text(errorMessage)
                )
                .foregroundStyle(.white)
            } else {
                ProgressView("Loading Presentation…")
                    .controlSize(.large)
                    .tint(.white)
                    .foregroundStyle(.white)
            }

            if isBlack {
                Color.black.ignoresSafeArea()
                    // Over the slide, which now has an order of its own.
                    .zIndex(Double(Int32.max))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { advance() }
        .task(id: request.deckID) { loadDeck() }
        // Play pressed again while this presenter is open: it comes forward
        // with the deck as Studio has just saved it, at the slide chosen.
        .onChange(of: cues.cues[request.deckID]) { _, cue in
            if let cue { takeCue(cue) }
        }
        .task {
            remoteHost.commandHandler = handleRemoteCommand
            remoteHost.start()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                broadcastRemoteState()
            }
        }
        .onChange(of: position) { broadcastRemoteState() }
        .onChange(of: isBlack) { broadcastRemoteState() }
        .onChange(of: isClipPaused) { broadcastRemoteState() }
        .onDisappear { remoteHost.commandHandler = nil }
        .background(SlidePresentationWindowController(handleCommand: handleKeyboardCommand))
    }

    private func handleKeyboardCommand(_ command: SlidePresentationKeyboardCommand) {
        switch command {
        case .next:
            advance()
        case .previous:
            retreat()
        case .first:
            goToSlide(at: 0)
        case .last:
            goToSlide(at: visibleSlides.count - 1)
        case .toggleBlackout:
            withAnimation { isBlack.toggle() }
        case .toggleClip:
            toggleClip()
        }
    }

    /// Pauses or resumes the slide's clip, once it is playing.
    private func toggleClip() {
        guard let currentSlide, let clip = currentSlide.playedClip,
              currentSlide.revealPlan.isPlaying(clip, atStep: position.step)
        else { return }
        isClipPaused.toggle()
    }

    private func loadDeck() {
        do {
            let store = LampPresentationDeckStore(rootURL: model.library.rootURL)
            // The deck Studio stored as Play was pressed, else the library's.
            guard let loaded = try cues.cues[request.deckID]?.deck ?? store.deck(id: request.deckID) else {
                errorMessage = "The deck was removed or is no longer available."
                return
            }
            guard !loaded.slides.filter({ !$0.isHidden }).isEmpty else {
                errorMessage = "Every slide in this deck is hidden."
                return
            }
            deck = loaded
            position = LampPresentationPosition(
                slide: SlidePresentationStart.index(of: cues.cues[request.deckID]?.slideID, in: loaded.slides)
            )
            presentationStartedAt = Date()
            broadcastRemoteState()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Presents what `cue` asks, as `SlidePresentationStart.outcome` says:
    /// the deck Studio stored, from the cued slide's start, the screen lit,
    /// as for a presenter showing a deck as for one recovering from a deck
    /// it couldn't show, whose screen may have been blacked out meanwhile.
    /// The clock keeps running, unless the presenter was showing nothing.
    private func takeCue(_ cue: SlidePresenterCues.Cue) {
        let store = LampPresentationDeckStore(rootURL: model.library.rootURL)
        let showing = deck != nil
        switch SlidePresentationStart.outcome(
            of: cue, onDisk: { try? store.deck(id: request.deckID) }, showing: showing,
            from: position, isBlack: isBlack, isClipPaused: isClipPaused
        ) {
        case .stay:
            return
        case .unavailable:
            loadDeck()
        case let .present(loaded, cued):
            deck = loaded
            if !showing {
                errorMessage = nil
                presentationStartedAt = Date()
            }
            let animation = (loaded.transition ?? .dissolve).animation(
                changesSlide: true,
                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            )
            withAnimation(animation) {
                if cued.arrivesAfresh { slideLayer += 1 }
                position = cued.position
                isBlack = cued.isBlack
            }
            isClipPaused = cued.isClipPaused
            // Told whatever changed: the remote hears the cue though the
            // position compares equal (Codex, round 3).
            broadcastRemoteState()
        }
    }

    private func advance() {
        if let next = position.advanced(in: visibleSlides) { move(to: next) }
    }

    private func retreat() {
        if let previous = position.retreated(in: visibleSlides) { move(to: previous) }
    }

    /// Moves to `next` the way the deck asks: a part fades in, a slide
    /// dissolves into the next unless the deck cuts. Unhurried, since a
    /// change the room notices as motion has taken too long or gone too far,
    /// and nothing at all with Reduce Motion on.
    private func move(to next: LampPresentationPosition) {
        let changesSlide = next.slide != position.slide
        // Read at the moment of the move rather than from the environment:
        // the remote's handler is installed once and would keep the value
        // the presentation opened with.
        let animation = (deck?.transition ?? .dissolve).animation(
            changesSlide: changesSlide,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        withAnimation(animation) {
            if changesSlide { slideLayer += 1 }
            position = next
            isBlack = false
        }
        // A pause holds while the clip is still the one playing: revealing
        // more of its slide keeps it, and a new slide, or a step back before
        // the clip, starts afresh.
        let clipStillPlaying = !changesSlide && visibleSlides.indices.contains(next.slide)
            && visibleSlides[next.slide].playedClip.map {
                visibleSlides[next.slide].revealPlan.isPlaying($0, atStep: next.step)
            } == true
        if !clipStillPlaying { isClipPaused = false }
    }

    private func handleRemoteCommand(_ command: LampPresentationRemoteCommand) {
        switch command.action {
        case .next:
            advance()
        case .previous:
            retreat()
        case .first:
            goToSlide(at: 0)
        case .last:
            goToSlide(at: visibleSlides.count - 1)
        case .goTo:
            if let index = command.slideIndex { goToSlide(at: index) }
        case .toggleBlackout:
            withAnimation { isBlack.toggle() }
        case .showBlackout:
            withAnimation { isBlack = true }
        case .hideBlackout:
            withAnimation { isBlack = false }
        case .toggleNotes:
            break
        case .toggleClip:
            toggleClip()
        }
    }

    private func goToSlide(at index: Int) {
        guard visibleSlides.indices.contains(index) else { return }
        move(to: LampPresentationPosition(slide: index, step: 0))
    }

    /// What a remote is sent of the next slide: its layout's projection, and
    /// beside it the arranged slide where it is one (core record 0058). A
    /// comparison goes with its marks written in as emphasis both ways, as
    /// the current slide does in `sent`, so a remote doesn't mark it its own
    /// way (core record 0105).
    static func sentNext(_ slide: LampPresentationSlide?) -> (slide: LampPresentationSlide?, composed: LampPresentationSlide?) {
        let next = slide?.comparisonProjection
        return (next?.layoutProjection, next?.composedPlan == nil ? nil : next)
    }

    private func broadcastRemoteState() {
        guard let deck, let currentSlide else { return }
        let nextIndex = currentIndex + 1
        // An arranged slide goes as its layout's projection, which a remote
        // that draws only layouts shows as the room sees it, and beside it as
        // it is (core record 0058).
        let current = LampPresentationRemoteState.sent(currentSlide, at: position.step)
        let next = Self.sentNext(visibleSlides.indices.contains(nextIndex) ? visibleSlides[nextIndex] : nil)
        remoteHost.broadcast(
            LampPresentationRemoteState(
                deckID: deck.id,
                deckTitle: deck.title,
                aspectRatio: deck.aspectRatio,
                theme: deck.theme,
                currentSlideIndex: currentIndex,
                slideCount: visibleSlides.count,
                slideReferences: visibleSlides.enumerated().map { index, slide in
                    .init(index: index, id: slide.id, title: slide.displayTitle)
                },
                currentSlide: current.slide,
                nextSlide: next.slide,
                elapsedSeconds: max(0, Int(Date().timeIntervalSince(presentationStartedAt))),
                isBlackout: isBlack,
                canGoPrevious: position.retreated(in: visibleSlides) != nil,
                canGoNext: position.advanced(in: visibleSlides) != nil,
                currentRevealStep: current.step,
                composedSlide: current.composed,
                composedNextSlide: next.composed,
                composedRevealStep: current.composedStep,
                isClipPaused: isClipPaused
            )
        )
    }
}

private enum SlidePresentationKeyboardCommand: Equatable {
    case next
    case previous
    case first
    case last
    case toggleBlackout
    case toggleClip
}

private struct SlidePresentationWindowController: NSViewRepresentable {
    let handleCommand: (SlidePresentationKeyboardCommand) -> Void

    func makeNSView(context: Context) -> SlidePresentationWindowView {
        let view = SlidePresentationWindowView()
        view.handleCommand = handleCommand
        return view
    }

    func updateNSView(_ view: SlidePresentationWindowView, context: Context) {
        view.handleCommand = handleCommand
    }
}

private final class SlidePresentationWindowView: NSView {
    var handleCommand: ((SlidePresentationKeyboardCommand) -> Void)?

    private var didEnterFullScreen = false
    private var eventMonitor: Any?

    /// How long the pointer has to sit still before it comes off the slide.
    ///
    /// Long enough that a presenter reaching for the next click is not chasing
    /// a pointer that keeps vanishing under their hand, short enough that one
    /// left over a picture is gone before the room has read the slide.
    private static let pointerIdleDelay: TimeInterval = 3
    /// The pointer is watched by asking where it is rather than by a
    /// mouse-moved monitor. Hiding it is a property of the whole application,
    /// so what matters is where the pointer sits on the desktop, not which
    /// window an event happened to be delivered to.
    private static let pointerPollInterval: TimeInterval = 0.5

    private var pointerTimer: Timer?
    private var pointerLocation = NSEvent.mouseLocation
    private var pointerRestingSince = Date()
    private var isPointerHidden = false

    deinit {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
        pointerTimer?.invalidate()
        // Nothing of this view is left to ask, so the pointer is put back
        // unconditionally rather than through `showPointer`.
        if isPointerHidden {
            DispatchQueue.main.async { NSCursor.setHiddenUntilMouseMoves(false) }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installKeyboardMonitorIfNeeded()
        watchPointerIfNeeded()
        guard let window, !didEnterFullScreen else { return }
        didEnterFullScreen = true
        DispatchQueue.main.async {
            if let mainScreen = NSScreen.main,
               let presentationScreen = NSScreen.screens.first(where: { $0 !== mainScreen }) {
                window.setFrame(presentationScreen.frame, display: true)
            }
            window.collectionBehavior.insert(.fullScreenPrimary)
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        }
    }

    /// Starts watching the pointer. A presentation lasts as long as its window
    /// does, so this runs for the whole of it rather than being started and
    /// stopped around each still spell.
    private func watchPointerIfNeeded() {
        guard window != nil, pointerTimer == nil else { return }
        pointerLocation = NSEvent.mouseLocation
        pointerRestingSince = Date()
        pointerTimer = Timer.scheduledTimer(
            withTimeInterval: Self.pointerPollInterval,
            repeats: true
        ) { [weak self] _ in
            self?.checkPointer()
        }
    }

    /// Hides the pointer once it has been still long enough, and shows it again
    /// the moment it moves or the show stops being the window in front.
    ///
    /// `setHiddenUntilMouseMoves` is what does the hiding, so the system brings
    /// the pointer back itself on the first movement — this only has to decide
    /// when it should go, and keep its own record of whether it is gone.
    private func checkPointer() {
        let location = NSEvent.mouseLocation
        if location != pointerLocation {
            pointerLocation = location
            pointerRestingSince = Date()
        }

        // Only while the show is the window in front: the pointer is hidden
        // for the whole application, and a presenter who has stepped over to
        // the editor or their notes still needs theirs.
        guard window?.isKeyWindow == true,
              Date().timeIntervalSince(pointerRestingSince) >= Self.pointerIdleDelay
        else {
            showPointer()
            return
        }
        hidePointer()
    }

    private func hidePointer() {
        guard !isPointerHidden else { return }
        isPointerHidden = true
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    private func showPointer() {
        guard isPointerHidden else { return }
        isPointerHidden = false
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    private func installKeyboardMonitorIfNeeded() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  let command = self.keyboardCommand(for: event) else {
                return event
            }

            if command == .close {
                window.orderOut(nil)
                DispatchQueue.main.async {
                    window.close()
                }
            } else if let presentationCommand = command.presentationCommand {
                self.handleCommand?(presentationCommand)
            }
            return nil
        }
    }

    private func keyboardCommand(for event: NSEvent) -> WindowKeyboardCommand? {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option) {
            return nil
        }

        switch event.keyCode {
        case 53:
            return .close
        case 49:
            return modifiers.contains(.shift) ? .presentation(.previous) : .presentation(.next)
        case 36, 76:
            return .presentation(.next)
        case 51:
            return .presentation(.previous)
        default:
            break
        }

        switch event.specialKey {
        case .rightArrow, .downArrow, .pageDown:
            return .presentation(.next)
        case .leftArrow, .upArrow, .pageUp:
            return .presentation(.previous)
        case .home:
            return .presentation(.first)
        case .end:
            return .presentation(.last)
        default:
            break
        }

        switch event.charactersIgnoringModifiers?.lowercased() {
        case "b", ".":
            return .presentation(.toggleBlackout)
        // K pauses and plays, as video players have it.
        case "k", "p":
            return .presentation(.toggleClip)
        default:
            return nil
        }
    }

    private enum WindowKeyboardCommand: Equatable {
        case close
        case presentation(SlidePresentationKeyboardCommand)

        var presentationCommand: SlidePresentationKeyboardCommand? {
            guard case .presentation(let command) = self else { return nil }
            return command
        }
    }
}

