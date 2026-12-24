import AppKit
import AVFoundation
import Foundation
import LampCore
import SwiftUI
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif

@MainActor
final class ReadAloudController: NSObject, ObservableObject {
    enum State: Equatable {
        case stopped
        case playing
        case paused

        func menuEnabled(hasVerses: Bool, hasVoice: Bool) -> Bool {
            self != .stopped || (hasVerses && hasVoice)
        }
    }

    @Published private(set) var state: State = .stopped {
        didSet {
            guard (state == .stopped) != (oldValue == .stopped) else { return }
            readingAloud.note(self, isReading: state != .stopped)
        }
    }
    @Published private(set) var currentReference: Int?

    private let readingAloud: ReadingAloud
    private let synthesizer = AVSpeechSynthesizer()
    private var references: [ObjectIdentifier: Int] = [:]
    private var awaitingLastStart: ObjectIdentifier?
    private var onFinish: (() -> Void)?
    private let speaker: ((AVSpeechUtterance) -> Void)?

    init(readingAloud: ReadingAloud? = nil, speaker: ((AVSpeechUtterance) -> Void)? = nil) {
        self.readingAloud = readingAloud ?? .shared
        self.speaker = speaker
        super.init()
        synthesizer.delegate = self
    }

    private func installedSpeaker(for language: String) -> ((AVSpeechUtterance) -> Void)? {
        guard SpeechVoices.hasVoice(for: language),
              let voice = SpeechVoices.voice(language: language, stored: SpeechVoices.storedVoice(for: language))
        else { return nil }
        return { [synthesizer] utterance in
            utterance.voice = voice
            synthesizer.speak(utterance)
        }
    }

    /// Reads `items` in `language`, with the reader's voice for it. With no
    /// voice for the language nothing is read: an utterance without a voice
    /// is spoken in the system's own, which reads Spanish with English sounds.
    func play(
        items: [ReadAloudItem],
        startingAt reference: Int?,
        language: String,
        rate: Double,
        onFinish: @escaping () -> Void
    ) {
        stop()
        guard let speak = speaker ?? installedSpeaker(for: language) else { return }
        let queue = ReadAloudQueue(items: items, startingAt: reference)
        // "Verse" is English; another language's voice says the number alone.
        let announces = SpeechVoices.baseLanguage(language) == "en"

        for item in queue.remainingItems {
            let utterance = AVSpeechUtterance(string: announces
                ? "Verse \(item.verseNumber). \(item.text)"
                : "\(item.verseNumber). \(item.text)")
            utterance.rate = Float(min(max(rate, 0.3), 0.65))
            utterance.preUtteranceDelay = 0.04
            let id = ObjectIdentifier(utterance)
            references[id] = item.reference
            awaitingLastStart = id
            speak(utterance)
        }
        if !references.isEmpty {
            self.onFinish = onFinish
            state = .playing
        }
    }

    func pause() {
        guard state == .playing, synthesizer.pauseSpeaking(at: .word) else { return }
        state = .paused
    }

    func resume() {
        guard state == .paused, synthesizer.continueSpeaking() else { return }
        state = .playing
    }

    func stop() {
        references.removeAll()
        awaitingLastStart = nil
        onFinish = nil
        // Only a change is published: a reader stopped when nothing was
        // playing must not lay itself out again.
        if currentReference != nil { currentReference = nil }
        if state != .stopped { state = .stopped }
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}

/// The Readers reading aloud now, a paused one included, in any window: each
/// says so itself, so that the menus can stop it wherever it is.
@MainActor @Observable
final class ReadingAloud {
    static let shared = ReadingAloud()

    private(set) var isOn = false
    /// Held until they stop, so what is heard can always be stopped.
    @ObservationIgnored private var readers: [ReadAloudController] = []

    fileprivate func note(_ reader: ReadAloudController, isReading: Bool) {
        readers.removeAll { $0 === reader }
        if isReading { readers.append(reader) }
        isOn = !readers.isEmpty
    }

    func stop() {
        for reader in readers { reader.stop() }
    }
}

extension ReadAloudController: AVSpeechSynthesizerDelegate {
    /// Carry the utterance to the main queue so its address cannot be reused
    /// before the callback runs. Only its identity is read there.
    private struct Identity: @unchecked Sendable {
        private let utterance: AVSpeechUtterance
        init(_ utterance: AVSpeechUtterance) { self.utterance = utterance }
        var id: ObjectIdentifier { ObjectIdentifier(utterance) }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didStart utterance: AVSpeechUtterance
    ) {
        let identity = Identity(utterance)
        DispatchQueue.main.async { [weak self] in
            guard let self, let reference = references[identity.id] else { return }
            if identity.id == awaitingLastStart { awaitingLastStart = nil }
            currentReference = reference
            state = .playing
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        finish(utterance, cancelled: false)
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        finish(utterance, cancelled: true)
    }

    nonisolated private func finish(_ utterance: AVSpeechUtterance, cancelled: Bool) {
        let identity = Identity(utterance)
        DispatchQueue.main.async { [weak self] in
            guard let self, references.removeValue(forKey: identity.id) != nil else { return }
            if cancelled { onFinish = nil }
            guard references.isEmpty else { return }
            let finished = awaitingLastStart == nil ? onFinish : nil
            awaitingLastStart = nil
            onFinish = nil
            currentReference = nil
            state = .stopped
            finished?()
        }
    }
}

/// Speaks one quiz card at a time. It deliberately shares the reader's voice and
/// rate preferences, so read-aloud sounds consistent when the quiz is opened
/// beside a plan reading.
@MainActor
final class QuizReadAloudController: NSObject, ObservableObject {
    @Published private(set) var state: ReadAloudController.State = .stopped
    @Published private(set) var currentQuestionID: Int64?

    private let synthesizer = AVSpeechSynthesizer()
    private var activeUtteranceID: ObjectIdentifier?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(
        questionID: Int64,
        text: String,
        voiceIdentifier: String,
        rate: Double
    ) {
        if currentQuestionID == questionID {
            switch state {
            case .playing:
                guard synthesizer.pauseSpeaking(at: .word) else { return }
                state = .paused
                return
            case .paused:
                guard synthesizer.continueSpeaking() else { return }
                state = .playing
                return
            case .stopped:
                break
            }
        }
        play(
            questionID: questionID,
            text: text,
            voiceIdentifier: voiceIdentifier,
            rate: rate
        )
    }

    func play(
        questionID: Int64,
        text: String,
        voiceIdentifier: String,
        rate: Double
    ) {
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = SpeechVoices.voice(language: SpeechVoices.english, stored: voiceIdentifier)
        utterance.rate = Float(min(max(rate, 0.3), 0.65))
        activeUtteranceID = ObjectIdentifier(utterance)
        currentQuestionID = questionID
        state = .playing
        synthesizer.speak(utterance)
    }

    func stop() {
        activeUtteranceID = nil
        currentQuestionID = nil
        state = .stopped
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}

extension QuizReadAloudController: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        finish(utterance)
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        finish(utterance)
    }

    nonisolated private func finish(_ utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, activeUtteranceID == id else { return }
            activeUtteranceID = nil
            currentQuestionID = nil
            state = .stopped
        }
    }
}

/// The installed voices, and which one speaks: the reader's Read Aloud
/// choice when it speaks the language, and otherwise the best installed, by
/// core's rule, so the phone chooses alike.
enum SpeechVoices {
    /// The language questions are read in, and the IPA spoken; and a
    /// translation's, when it declares none.
    static let english = "en-US"

    /// The language a translation is read aloud in: the one it declares, or
    /// English, as the importer assumes of one that declares none.
    static func language(of translation: LampInstalledModule?) -> String {
        guard let code = translation?.language?.trimmingCharacters(in: .whitespaces),
              !code.isEmpty else { return english }
        return code
    }

    /// "es" from "es-ES" or "es_MX", lowercased.
    static func baseLanguage(_ code: String) -> String {
        String(code.lowercased().prefix { $0 != "-" && $0 != "_" })
    }

    /// Where the reader's voice for `language` is kept. English keeps the key
    /// it always had, which the dictionary's word speaker and quizzes read
    /// too; each other language has its own, as on the phone, so a Spanish
    /// voice chosen never replaces the English one.
    static func voiceKey(for language: String) -> String {
        let base = baseLanguage(language)
        return base == "en" ? "reader.readAloud.voice" : "reader.readAloud.voice.\(base)"
    }

    static func storedVoice(for language: String) -> String? {
        UserDefaults.standard.string(forKey: voiceKey(for: language))
    }

    /// The voices that can read `language`, by name, for a list to choose
    /// from.
    @MainActor
    static func voices(for language: String) -> [AVSpeechSynthesisVoice] {
        let base = baseLanguage(language)
        return all()
            .filter { baseLanguage($0.language) == base }
            .sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    /// Whether any installed voice reads `language`. No voice speaks Koine
    /// Greek or biblical Hebrew, so their translations are never read aloud.
    @MainActor
    static func hasVoice(for language: String) -> Bool {
        let base = baseLanguage(language)
        return installed().contains {
            baseLanguage($0.language) == base && !$0.isNovelty && !$0.isPersonal
                && !$0.identifier.contains(".siri.")
        }
    }

    /// The language's name, as a reader knows it (core's): "Greek", not
    /// the locale's "Ancient Greek".
    static func languageName(_ language: String) -> String {
        LampTranslationLanguages.name(of: language) ?? language
    }

    /// The installed voices, held until the system says they changed.
    ///
    /// Enumerating them costs about 55 ms on a Mac with 181 voices
    /// installed, and the Settings pane asks three times for every redraw —
    /// the list, the voice Automatic resolves to, and the voice in use — so
    /// opening it, and every slider drag on it, spent a sixth of a second
    /// here before this was held.
    @MainActor
    private static var held: (voices: [AVSpeechSynthesisVoice], described: [LampSpeechVoice])?
    /// Registered once and never removed, so a voice downloaded while the app
    /// is open is still picked up by whatever asks next — the cache would
    /// otherwise outlast the thing it describes.
    @MainActor private static var watching: [any NSObjectProtocol] = []

    @MainActor
    static func installed() -> [LampSpeechVoice] { enumerated().described }

    /// The voices themselves, for a list that shows them.
    @MainActor
    static func all() -> [AVSpeechSynthesisVoice] { enumerated().voices }

    /// Drops what is held. The Settings pane calls this as it redraws on the
    /// same notification, so the order the two observers happen to fire in
    /// cannot leave it drawing a list the system has already changed.
    @MainActor
    static func forget() {
        held = nil
        generation &+= 1
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// Advanced whenever what is held is dropped, so a background read begun
    /// before cannot put back a list the system has since changed.
    @MainActor private static var generation = 0

    /// Posted whenever what is held changes: dropped because the system said
    /// the voices changed, or replaced by a background read that found them
    /// changed. Anything that draws from the voices redraws on it; the
    /// reader's toolbar has no other way to know.
    static let didChange = Notification.Name("LampSpeechVoicesDidChange")

    @MainActor private static var isRefreshing = false

    /// Reads the voices again off the main thread, keeping what is held until
    /// the new list is in. Coming back to the app used to drop the list, and
    /// the reader's toolbar, which asks on every draw whether the translation
    /// has a voice, then enumerated them on the main thread: 67 ms, measured,
    /// at every return to Lamp. Held meanwhile rather than dropped, so Read
    /// Aloud never draws disabled while the new list is read.
    @MainActor
    static func refreshInBackground() {
        guard held != nil, !isRefreshing else { return }
        isRefreshing = true
        let begun = generation
        Task.detached(priority: .utility) {
            let voices = AVSpeechSynthesisVoice.speechVoices()
            let described = voices.map(describe)
            await MainActor.run {
                isRefreshing = false
                // Dropped meanwhile: the system said the voices changed after
                // this read began, and the next ask reads them afresh. A list
                // read since then is newer than this one.
                guard generation == begun, held != nil,
                      held?.described != described else { return }
                held = (voices: voices, described: described)
                NotificationCenter.default.post(name: didChange, object: nil)
            }
        }
    }

    @MainActor
    private static func enumerated()
        -> (voices: [AVSpeechSynthesisVoice], described: [LampSpeechVoice]) {
        if watching.isEmpty {
            // Two, because the first has never been seen to fire here and a
            // cache that misses it is wrong until the app is relaunched —
            // not only in the Settings list but in every speaking path. The
            // second cannot be missed: voices are installed in System
            // Settings, so coming back to Lamp is the one thing a reader who
            // has just downloaded one is certain to do. That one reads the
            // voices again in the background, not on the next draw.
            watching = [
                NotificationCenter.default.addObserver(
                    forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification,
                    object: nil, queue: .main
                ) { _ in MainActor.assumeIsolated { forget() } },
                NotificationCenter.default.addObserver(
                    forName: NSApplication.didBecomeActiveNotification,
                    object: nil, queue: .main
                ) { _ in MainActor.assumeIsolated { refreshInBackground() } },
            ]
        }
        if let held { return held }
        let enumerated = AVSpeechSynthesisVoice.speechVoices()
        let answer = (voices: enumerated, described: enumerated.map(describe))
        held = answer
        return answer
    }

    static func describe(_ voice: AVSpeechSynthesisVoice) -> LampSpeechVoice {
        LampSpeechVoice(
            identifier: voice.identifier,
            name: voice.name,
            language: voice.language,
            quality: voice.quality.rawValue,
            isNovelty: voice.voiceTraits.contains(.isNoveltyVoice),
            isPersonal: voice.voiceTraits.contains(.isPersonalVoice)
        )
    }

    @MainActor
    static func voice(language: String, stored: String?) -> AVSpeechSynthesisVoice? {
        let preferred = AVSpeechSynthesisVoice.currentLanguageCode()
        let chosen = LampSpeechVoice.choose(
            language: language,
            stored: stored,
            among: installed(),
            preferredLanguage: preferred,
            systemDefaults: Set([language, preferred].compactMap { AVSpeechSynthesisVoice(language: $0)?.identifier })
        )
        return chosen.flatMap { AVSpeechSynthesisVoice(identifier: $0.identifier) }
            ?? AVSpeechSynthesisVoice(language: language)
    }
}

/// Where to start reading from, in the Read Aloud button's menu. While a
/// voice is reading, that menu opens even with no verses on screen or no
/// voice for them, for Pause and Stop. Starting again then would do nothing,
/// or only stop the reading, so these rows have a condition of their own.
struct ReadAloudStartRows: View {
    let beginning: String
    let selectedVerse: Int?
    let canStart: Bool
    let start: (Int?) -> Void

    var body: some View {
        Group {
            Button(beginning, systemImage: "text.book.closed") { start(nil) }
            if let selectedVerse {
                Button("Read from Selected Verse", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    start(selectedVerse)
                }
            }
        }
        .disabled(!canStart)
    }
}
