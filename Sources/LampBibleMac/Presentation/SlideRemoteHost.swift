import Combine
import Foundation
import LampCore
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import Network

final class LampPresentationRemoteHost: ObservableObject {
    enum Status: Equatable {
        case stopped
        case starting
        case waiting
        case connected
        case failed(String)

        var text: String {
            switch self {
            case .stopped: "Remote off"
            case .starting: "Starting remote…"
            case .waiting: "Waiting for a remote"
            case .connected: "Remote connected"
            case let .failed(message): message
            }
        }
    }

    @Published private(set) var status: Status = .stopped
    /// The code in the QR, for a remote not paired before. Good until this
    /// Mac forgets a remote, which may have read it.
    @Published private(set) var pairingCode: String
    @Published private(set) var connectedClientNames: [String] = []
    /// Remotes this Mac has paired before and will let straight in.
    @Published private(set) var rememberedRemotes: [LampPresentationTrustedRemote] = []

    var commandHandler: ((LampPresentationRemoteCommand) -> Void)?

    /// Reads what this Mac remembers, off the main thread.
    ///
    /// Deliberately not done when the host is made. The host is a
    /// `@StateObject` of the app itself, so its initialiser runs at launch
    /// before there is a window — and reading the keychain there can raise a
    /// system prompt with nothing on screen to explain it, or block the main
    /// thread waiting for one. A build signed differently from the one that
    /// wrote the item is prompted every time, which is anyone switching
    /// between Debug and Release builds. Nothing is read until someone turns
    /// the remote on or opens pairing.
    func refreshRememberedRemotes() {
        queue.async { [weak self] in
            self?.publishRememberedRemotes()
        }
    }

    /// Stops letting one remote in, and ends its connection. It must pair by
    /// QR again, and until the last remote is forgotten it can still tell
    /// this Mac apart from another — see `forgetAllRemotes`.
    func forget(_ remote: LampPresentationTrustedRemote) {
        queue.sync {
            end { $0.deviceCode == remote.deviceCode }
            trust.forget(deviceCode: remote.deviceCode)
            renewSessionCode()
        }
        publishRememberedRemotes()
    }

    /// Forgets every remote, ends every connection and mints a new presenter
    /// secret, so no device that was paired can connect to this Mac or
    /// recognise it again.
    func forgetAllRemotes() {
        queue.sync {
            end { _ in true }
            trust.forgetAll()
            renewSessionCode()
        }
        publishRememberedRemotes()
    }

    /// Ends the connections `ends` picks. On `queue`.
    private func end(where ends: (Peer) -> Bool) {
        for peer in peers.values.filter(ends) {
            // What has already arrived from it is not acted on either.
            peer.isAuthorized = false
            remove(peer)
        }
    }

    /// A new code for the QR: a remote forgotten may hold the last one. Those
    /// connected go on under the code they joined with. On `queue`.
    private func renewSessionCode() {
        let code = LampPresentationRemotePairing.generateCode()
        sessionCode = code
        DispatchQueue.main.async { [weak self] in self?.pairingCode = code }
    }

    private func publishRememberedRemotes() {
        let remotes = trust.remotes().sorted { $0.pairedAt > $1.pairedAt }
        DispatchQueue.main.async { [weak self] in
            self?.rememberedRemotes = remotes
        }
    }

    /// One connection, reached only through `write` and `close`, so that a
    /// test can stand for a remote with no network. Used on `queue`.
    final class Peer {
        let write: (Data) -> Void
        let close: () -> Void
        var buffer = Data()
        var clientName = "Remote"
        var isAuthorized = false
        let pairingChallenge = LampPresentationRemotePairing.generateChallenge()
        /// The code this peer's frames are sealed under: the session code for
        /// a device pairing by QR, or its own code for one that has paired
        /// before. Settled by the first frame that opens.
        var code: String?
        /// The code this Mac remembers the device by, once it is let in: not
        /// `code` for one that has just paired by QR.
        var deviceCode: String?

        init(write: @escaping (Data) -> Void, close: @escaping () -> Void) {
            self.write = write
            self.close = close
        }
    }

    /// The remotes this presenter has paired before. In the keychain, never
    /// in the library, which syncs.
    private let trust: LampPresentationRemoteTrustStore
    /// Everything about a connection happens here, one thing at a time.
    let queue = DispatchQueue(label: "com.neus.lamp-bible.presentation-remote")
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: Peer] = [:]
    /// What the presenter shows, for a remote that connects meanwhile. Nil
    /// while nothing is presented.
    private var latestState: LampPresentationRemoteState?
    /// `pairingCode`, as `queue` reads it.
    private var sessionCode: String

    init(trust: LampPresentationRemoteTrustStore = LampPresentationRemoteTrustStore()) {
        let code = LampPresentationRemotePairing.generateCode()
        pairingCode = code
        sessionCode = code
        self.trust = trust
    }

    func start() {
        guard listener == nil else { return }
        status = .starting
        refreshRememberedRemotes()

        do {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let listener = try NWListener(using: parameters)
            listener.service = NWListener.Service(
                name: "Lamp Bible on \(Host.current().localizedName ?? "Mac")",
                type: LampPresentationRemoteProtocol.bonjourServiceType,
                domain: nil,
                txtRecord: nil
            )
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener else { return }
                self.handleListenerState(state, listener: listener)
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            status = .failed("Remote unavailable: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [weak self] in
            guard let self else { return }
            self.peers.values.forEach { $0.close() }
            self.peers.removeAll()
            DispatchQueue.main.async {
                self.connectedClientNames = []
                self.status = .stopped
            }
        }
    }

    func broadcast(_ state: LampPresentationRemoteState) {
        queue.async { [weak self] in
            guard let self else { return }
            self.latestState = state
            for peer in self.peers.values where peer.isAuthorized {
                self.send(.state(state), to: peer)
            }
        }
    }

    /// The presenter's window has gone: nothing takes a remote's commands,
    /// and one that connects from now on is not sent the slide and notes that
    /// were last up.
    func presentationEnded() {
        commandHandler = nil
        queue.async { [weak self] in self?.latestState = nil }
    }

    /// Calls `tell` after each `pause` until the presenter's task is
    /// cancelled, and not once more then: that would put back the state
    /// `presentationEnded` has cleared.
    @MainActor static func keepTelling(
        _ tell: () -> Void, pause: () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }
    ) async {
        // Cancelled as a pause ends, the pause doesn't say so.
        while (try? await pause()) != nil, !Task.isCancelled { tell() }
    }

    private func handleListenerState(_ state: NWListener.State, listener: NWListener) {
        switch state {
        case .ready:
            DispatchQueue.main.async { [weak self] in
                guard let self, self.listener === listener else { return }
                self.status = self.connectedClientNames.isEmpty ? .waiting : .connected
            }
        case let .failed(error):
            DispatchQueue.main.async { [weak self] in
                self?.status = .failed("Remote unavailable: \(error.localizedDescription)")
            }
        case .cancelled:
            break
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        let peer = Peer(
            write: { connection.send(content: $0, completion: .contentProcessed { _ in }) },
            close: { connection.cancel() }
        )
        connection.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .failed, .cancelled:
                self.remove(peer)
            default:
                break
            }
        }
        connection.start(queue: queue)
        join(peer)
        receive(on: connection, from: peer)
    }

    /// Takes a connection in, and greets it with the challenge its pairing
    /// must answer.
    func join(_ peer: Peer) {
        peers[ObjectIdentifier(peer)] = peer
        sendPlaintext(
            .hello(
                pairingChallenge: peer.pairingChallenge,
                presenterHint: trust.presenterHint(challenge: peer.pairingChallenge)
            ),
            to: peer
        )
    }

    private func receive(on connection: NWConnection, from peer: Peer) {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 64 * 1_024
        ) { [weak self, weak peer] data, _, isComplete, error in
            guard let self, let peer else { return }

            if let data, !data.isEmpty, !self.take(data, from: peer) { return }

            if isComplete || error != nil {
                self.remove(peer)
            } else {
                self.receive(on: connection, from: peer)
            }
        }
    }

    /// What a connection has sent. False once it is not to be read again.
    @discardableResult
    func take(_ data: Data, from peer: Peer) -> Bool {
        peer.buffer.append(data)
        do {
            let messages = try decodeFrames(from: peer)
            messages.forEach { handle($0, from: peer) }
            return true
        } catch {
            peer.close()
            return false
        }
    }

    /// This peer's frames, opened under whichever code it is using, with the
    /// rules in `LampPresentationRemoteFrameOpener`.
    private func decodeFrames(from peer: Peer) throws -> [LampPresentationRemoteMessage] {
        let opened = try LampPresentationRemoteFrameOpener.open(
            buffer: &peer.buffer,
            settled: peer.code,
            candidates: [sessionCode] + trust.trustedCodes()
        )
        if peer.code == nil { peer.code = opened.code }
        return opened.messages
    }

    private func handle(_ message: LampPresentationRemoteMessage, from peer: Peer) {
        guard message.protocolVersion == LampPresentationRemoteProtocol.currentVersion else {
            send(.rejected("This remote uses an incompatible protocol version."), to: peer)
            return
        }

        switch message.kind {
        case .hello:
            if let name = message.clientName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                peer.clientName = String(name.prefix(80))
            }
        case .pair:
            // The code must be the one that opened the frame, so a device
            // cannot name one code and speak under another, and the challenge
            // must be this connection's own, so a recorded pairing cannot be
            // replayed on a later one.
            // It must still let a device in, too: a remote this Mac has
            // forgotten may have opened its connection before that.
            guard let code = peer.code,
                  message.pairingCode == code,
                  message.pairingChallenge == peer.pairingChallenge,
                  code == sessionCode || trust.trustedCodes().contains(code) else {
                send(.rejected("That pairing code is not correct."), to: peer)
                return
            }
            peer.isAuthorized = true
            if code == sessionCode {
                // Paired by QR: mint this device a code of its own so it is
                // not asked again. Both go back inside `accepted`, which is
                // sealed, so neither is ever in the clear.
                let minted = trust.remember(clientName: message.clientName ?? peer.clientName)
                peer.deviceCode = minted.deviceCode
                publishRememberedRemotes()
                send(
                    .accepted(deviceCode: minted.deviceCode, presenterSecret: minted.presenterSecret),
                    to: peer
                )
            } else {
                // A device we already know, let straight in.
                peer.deviceCode = code
                send(.accepted(), to: peer)
            }
            if let latestState { send(.state(latestState), to: peer) }
            publishConnectedPeers()
        case .command:
            guard peer.isAuthorized, let command = message.command else { return }
            DispatchQueue.main.async { [weak self] in
                // Forgotten on the main queue, perhaps since this was sent.
                guard let self, queue.sync(execute: { peer.isAuthorized }) else { return }
                commandHandler?(command)
            }
        case .ping:
            send(.init(kind: .pong), to: peer)
        case .accepted, .rejected, .state, .pong:
            break
        }
    }

    private func send(_ message: LampPresentationRemoteMessage, to peer: Peer) {
        // Answered under the code this peer is speaking: a device that has
        // paired before is using its own, not the session's.
        guard let frame = try? LampPresentationRemoteSecureFrameCodec.encode(
            message,
            pairingCode: peer.code ?? sessionCode
        ) else { return }
        peer.write(frame)
    }

    private func sendPlaintext(_ message: LampPresentationRemoteMessage, to peer: Peer) {
        guard let frame = try? LampPresentationRemoteFrameCodec.encode(message) else { return }
        peer.write(frame)
    }

    private func remove(_ peer: Peer) {
        peers.removeValue(forKey: ObjectIdentifier(peer))
        peer.close()
        publishConnectedPeers()
    }

    private func publishConnectedPeers() {
        let names = peers.values
            .filter(\.isAuthorized)
            .map(\.clientName)
            .sorted()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.connectedClientNames = names
            if self.listener != nil {
                self.status = names.isEmpty ? .waiting : .connected
            }
        }
    }

}
