import Foundation
import LampCore
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// The presenter's side of the slide remote, with a remote that is only a
/// pair of closures: no listener, no network and no keychain.
@Suite struct LampPresentationRemoteHostTests {
    /// A remote's end of a connection: what it was sent, opened as it opens it.
    private final class Remote {
        private(set) var peer: LampPresentationRemoteHost.Peer!
        private let host: LampPresentationRemoteHost
        private(set) var isClosed = false
        private var sent = Data()
        private var challenge = ""
        /// Messages under `code`, oldest first.
        private(set) var heard: [LampPresentationRemoteMessage] = []
        var code: String

        init(_ host: LampPresentationRemoteHost, code: String) throws {
            self.host = host
            self.code = code
            peer = LampPresentationRemoteHost.Peer(
                write: { [unowned self] in if !isClosed { sent.append($0) } },
                close: { [unowned self] in isClosed = true }
            )
            host.queue.sync { host.join(peer) }
            challenge = try #require(
                try LampPresentationRemoteFrameCodec.decodeFrames(from: &sent).first?.pairingChallenge)
        }

        func send(_ message: LampPresentationRemoteMessage) throws {
            let frame = try LampPresentationRemoteSecureFrameCodec.encode(message, pairingCode: code)
            _ = host.queue.sync { host.take(frame, from: peer) }
            try listen()
        }

        func pair() throws { try send(.pair(code: code, challenge: challenge)) }

        func listen() throws {
            heard += try host.queue.sync {
                try LampPresentationRemoteSecureFrameCodec.decodeFrames(from: &sent, pairingCode: code)
            }
        }

        var kinds: [LampPresentationRemoteMessage.Kind] { heard.map(\.kind) }
    }

    private func host() -> (LampPresentationRemoteHost, LampPresentationRemoteTrustStore) {
        let trust = LampPresentationRemoteTrustStore(storage: LampPresentationRemoteTrustMemory())
        return (LampPresentationRemoteHost(trust: trust), trust)
    }

    private func state(_ index: Int = 0) -> LampPresentationRemoteState {
        LampPresentationRemoteState(
            deckID: "deck", deckTitle: "Advent", aspectRatio: .widescreen, theme: .parchment,
            currentSlideIndex: index, slideCount: 3, slideReferences: [], currentSlide: nil, nextSlide: nil,
            elapsedSeconds: 0, isBlackout: false, canGoPrevious: false, canGoNext: true)
    }

    /// The main queue's turn, which is where a command is handed over.
    @MainActor private func mainTurn() async {
        await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
    }

    @MainActor @Test func aForgottenRemoteIsCutOffAndTheOtherStays() async throws {
        let (host, trust) = host()
        var commands: [LampPresentationRemoteCommand] = []
        host.commandHandler = { commands.append($0) }
        let scanned = host.pairingCode
        let lost = try Remote(host, code: scanned)
        try lost.pair()
        let kept = try Remote(host, code: scanned)
        try kept.pair()
        #expect(lost.kinds == [.accepted] && kept.kinds == [.accepted])
        // Come back under the code it was given, as a remote does next time.
        let returned = try Remote(host, code: try #require(lost.heard.first?.deviceCode))
        try returned.pair()
        #expect(returned.kinds == [.accepted])

        // On its way to the main queue as the remote is forgotten there.
        try returned.send(.command(.init(action: .next)))
        let record = try #require(trust.remotes().first { $0.deviceCode == returned.code })
        host.forget(record)
        #expect(lost.isClosed && returned.isClosed && !kept.isClosed)

        // What it had on the way is not acted on, nor is it sent anything.
        try lost.send(.command(.init(action: .next)))
        try kept.send(.command(.init(action: .previous)))
        host.broadcast(state())
        try lost.listen()
        try kept.listen()
        await mainTurn()
        #expect(commands.map(\.action) == [.previous])
        #expect(lost.kinds == [.accepted])
        #expect(kept.kinds == [.accepted, .state])
    }

    /// Its connection gone before it is forgotten, with a command from it
    /// still on its way to the main queue.
    @MainActor @Test func aForgottenRemoteThatHadGoneIsNotObeyed() async throws {
        let (host, trust) = host()
        var commands: [LampPresentationRemoteCommand] = []
        host.commandHandler = { commands.append($0) }
        let remote = try Remote(host, code: host.pairingCode)
        try remote.pair()
        try remote.send(.command(.init(action: .next)))
        host.queue.sync { host.remove(remote.peer) }
        host.forget(try #require(trust.remotes().first))
        await mainTurn()
        #expect(commands.isEmpty)
    }

    /// The QR it read, or its own code, and a connection it had already
    /// opened under either: none lets it back in.
    @MainActor @Test(arguments: [false, true]) func aForgottenRemoteDoesNotComeBack(all: Bool) async throws {
        let (host, trust) = host()
        let scanned = host.pairingCode
        let remote = try Remote(host, code: scanned)
        try remote.pair()
        let own = try #require(remote.heard.first?.deviceCode)
        let waiting = try Remote(host, code: scanned)
        try waiting.send(.init(kind: .ping))
        #expect(waiting.kinds == [.pong])

        if all { host.forgetAllRemotes() } else { host.forget(try #require(trust.remotes().first)) }
        #expect(remote.isClosed)
        try waiting.pair()
        #expect(!waiting.kinds.contains(.accepted))
        for code in [scanned, own] {
            let again = try Remote(host, code: code)
            try again.pair()
            #expect(again.kinds.isEmpty && again.isClosed)
        }
        #expect(trust.remotes().isEmpty)

        // The QR shows the new code, which does let a remote in.
        await mainTurn()
        #expect(host.pairingCode != scanned)
        let fresh = try Remote(host, code: host.pairingCode)
        try fresh.pair()
        #expect(fresh.kinds == [.accepted])
    }

    @MainActor @Test func whatWasPresentedIsNotSentOnceItHasEnded() throws {
        let (host, _) = host()
        host.commandHandler = { _ in }
        host.broadcast(state(2))
        let during = try Remote(host, code: host.pairingCode)
        try during.pair()
        #expect(during.kinds == [.accepted, .state])

        host.presentationEnded()
        #expect(host.commandHandler == nil)
        let after = try Remote(host, code: host.pairingCode)
        try after.pair()
        #expect(after.kinds == [.accepted])
    }

    /// The presenter's own second-by-second telling ends with its task: told
    /// once more, the host would keep the state it has just let go of. So
    /// too where the pause was over before the task was cancelled.
    @MainActor @Test(arguments: [true, false]) func aPresenterThatHasGoneTellsNothingMore(pauseThrows: Bool) async {
        var pauses = 0
        var told = 0
        await Task { @MainActor in
            await LampPresentationRemoteHost.keepTelling({ told += 1 }, pause: {
                pauses += 1
                // A pause that says nothing of it, were it not looked at.
                guard pauses < 5 else { throw CancellationError() }
                if pauses == 3 { withUnsafeCurrentTask { $0?.cancel() } }
                if pauseThrows { try Task.checkCancellation() }
            })
        }.value
        #expect(told == 2)
    }
}
