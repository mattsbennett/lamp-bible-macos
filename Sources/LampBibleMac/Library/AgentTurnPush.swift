import CloudKit
import Foundation
import os
#if canImport(LampBibleMacSupport)
import LampBibleMacSupport
#endif
import Security

/// Tells a paired phone that a turn it asked for has ended, through a record
/// in the reader's own iCloud private database, which the phone subscribes
/// to. The phone is suspended a little while after it is left, and a reply
/// can take minutes; the connection it asked on is gone by then.
///
/// The phone owns the subscription and the alert it shows; this side only
/// writes the record, and only while a subscription names the phone: it
/// keeps one just while its notifications are on. The record's shape is
/// agreed with the phone (iOS ios-6b):
///
/// - type `AgentTurnEnded`, default zone, named `turn.<deviceID>.<chatID>`
///   and saved whole, so a chat's next turn overwrites its last; the phone
///   reads the device and chat from that name when a push leaves the
///   fields out, so the name's form is part of the agreement;
/// - `deviceID` (the pairing's, queryable), `chatID`, `kind` ("reader" or
///   "writing"), `writingID` (writing chats), `turnID`, which the phone
///   matches against a turn end it already heard;
/// - `title` and `subtitle` as the phone shows the chat, subtitle always
///   written, empty or not;
/// - `outcome` ("replied", "failed", "stopped"), `summary` (the body with
///   none of the reply's or a failure's words), `body` (those words where
///   the Mac's "Show the start of the reply" allows them, else the
///   summary), `endedAt`.
///
/// With that switch off, a reader chat's title is left out too, since it can
/// be the person's question; a writing's stays.
///
/// Inert without the iCloud entitlement: making a CloudKit container in an
/// app that is not entitled to it stops the app, so nothing here touches
/// CloudKit until the signature says it may.
@MainActor
final class AgentTurnPush {
    nonisolated static let containerIdentifier = "iCloud.com.neus.lamp-bible"
    nonisolated static let recordType = "AgentTurnEnded"
    /// Where a record not saved or not taken away says why: best effort is
    /// not silent.
    /// Read with `log show --predicate 'subsystem == "com.neus.Lamp-Bible.macOS"
    /// AND category == "turn-push"'`.
    nonisolated private static let log = Logger(subsystem: "com.neus.Lamp-Bible.macOS", category: "turn-push")

    /// What one ended turn says, worked out by the host that ran it.
    struct Ended: Equatable, Sendable {
        var deviceID: String
        var chat: LampAgentRemoteHosting.Chat
        var turnID: UUID
        var title: String
        var subtitle: String
        var outcome: AgentTurnNotifications.Outcome
        /// When the turn ended, taken as its send returned: what orders two
        /// turns of one chat whose pushes are asked for out of turn.
        var endedAt: Date
    }

    /// Whether this build may use the container: signed with CloudKit and
    /// with this container among its iCloud containers.
    static let isEntitled: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        func strings(_ key: String) -> [String] {
            SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? [String] ?? []
        }
        return strings("com.apple.developer.icloud-services").contains("CloudKit")
            && strings("com.apple.developer.icloud-container-identifiers").contains(containerIdentifier)
    }()

    /// What is asked of the private database, for a test to stand in for.
    struct Store: Sendable {
        var subscriptions: @Sendable () async throws -> [CKSubscription]
        var save: @Sendable (CKRecord) async throws -> Void
        /// Deletes at most a hundred records, saying how each went.
        var delete: @Sendable ([CKRecord.ID]) async throws -> [CKRecord.ID: Result<Void, any Error>]
        /// The records of these devices, those from before `date` alone
        /// where there is one.
        var records: @Sendable (_ devices: [String], _ date: Date?) async throws -> [CKRecord.ID]
    }

    /// This app's own, writing to iCloud where the signature allows it.
    static let shared = AgentTurnPush(store: isEntitled ? .iCloud : nil)

    private let store: Store?
    private let defaults: UserDefaults
    private let isOn: @MainActor () -> Bool
    private let showsReply: @MainActor () -> Bool

    init(
        store: Store?, defaults: UserDefaults = .standard,
        isOn: @escaping @MainActor () -> Bool = { AIFeatures.isEnabledNow && !KeptAgentChats.isQuitting },
        showsReply: @escaping @MainActor () -> Bool = { AgentTurnNotifications.showsReplyNow }
    ) {
        self.store = store
        self.defaults = defaults
        self.isOn = isOn
        self.showsReply = showsReply
    }

    private var sweptThisLaunch = false
    /// Every save and deletion in the order asked for, one after another. Two
    /// turns in one chat ending close together would otherwise race, and
    /// a whole-record save ignores change tags, so the older could land
    /// last; and a sweep could delete a record refreshed after it looked.
    private(set) var tail: Task<Void, Never>?
    /// The latest turn end asked for, by record. A writing turn's push waits
    /// on its collect, in which a later turn of the same chat can end and be
    /// pushed first; the line keeps the order asked for, not the order the
    /// turns ended in, so an older end is refused here.
    private var latestEnd: [String: Date] = [:]

    /// Puts work at the end of the line.
    private func inLine(_ work: @escaping @MainActor (Store) async -> Void) {
        guard let store else { return }
        let previous = tail
        tail = Task(priority: .utility) {
            await previous?.value
            await work(store)
        }
    }

    /// Writes the record, best effort: a Mac not signed in to iCloud, or
    /// offline, leaves the phone to find the reply when it is next opened.
    ///
    /// `stillAllowed` is asked again once the save's turn in the line comes,
    /// since a slow save ahead of it can outlast the device's trust or the
    /// remote setting.
    func tell(_ ended: Ended, stillAllowed: @escaping @MainActor () -> Bool) {
        guard store != nil, isOn() else { return }
        let name = Self.recordName(for: ended)
        if let latest = latestEnd[name], latest >= ended.endedAt { return }
        latestEnd[name] = ended.endedAt
        inLine { [self] store in
            guard await isSubscribed(ended.deviceID, store) else { return }
            // Made now, not when asked for: the setting for the reply's
            // words is read as it stands when the record is written, so one
            // turned off while this waited is honoured.
            guard stillAllowed(), isOn() else { return }
            await save(Self.record(for: ended, showsReply: showsReply()), store)
        }
        clearPending()
    }

    // MARK: - Whether the phone wants to be told

    /// Whether the phone paired as `deviceID` has notifications on, which it
    /// says by a subscription to the records that name it.
    ///
    /// Looked for just before each save and never remembered, so a phone
    /// that has turned them on or off is heard at once. Where the
    /// subscriptions can't be read, nothing is saved: a save would fail for
    /// the same reasons, and a record nobody is told of is what this avoids.
    private func isSubscribed(_ deviceID: String, _ store: Store) async -> Bool {
        do {
            if Self.names(deviceID, in: try await store.subscriptions()) { return true }
            Self.log.notice("turn push not saved: no notifications wanted by \(deviceID, privacy: .public)")
        } catch {
            Self.log.error("turn push not saved, subscriptions not read: \(error.localizedDescription, privacy: .public)")
        }
        return false
    }

    /// Whether one of these subscriptions is to records naming the device.
    /// The phone's lists the pairings it holds in its predicate.
    nonisolated static func names(_ deviceID: String, in subscriptions: [CKSubscription]) -> Bool {
        subscriptions.contains { subscription in
            guard let query = subscription as? CKQuerySubscription, query.recordType == recordType else { return false }
            return query.predicate.predicateFormat.contains("\"\(deviceID)\"")
        }
    }

    static func recordName(for ended: Ended) -> String {
        "turn.\(ended.deviceID).\(ended.chat.id)"
    }

    /// The record for one ended turn. Without the reply allowed, none of the
    /// person's or the assistant's words is written at all, not merely left
    /// unshown.
    static func record(for ended: Ended, showsReply: Bool) -> CKRecord {
        let chatID = ended.chat.id
        let record = CKRecord(
            recordType: recordType,
            recordID: CKRecord.ID(recordName: recordName(for: ended))
        )
        let summary = AgentTurnNotifications.body(for: ended.outcome, showsReply: false)
        record["deviceID"] = ended.deviceID
        record["chatID"] = chatID
        switch ended.chat {
        case .reader:
            record["kind"] = "reader"
            record["subtitle"] = showsReply ? ended.subtitle : ""
        case .writing(let id):
            record["kind"] = "writing"
            record["writingID"] = id
            record["subtitle"] = ended.subtitle
        }
        record["turnID"] = ended.turnID.uuidString
        record["title"] = ended.title
        record["outcome"] = outcomeName(ended.outcome)
        record["summary"] = summary
        record["body"] = showsReply ? AgentTurnNotifications.body(for: ended.outcome, showsReply: true) : summary
        record["endedAt"] = ended.endedAt
        return record
    }

    // MARK: - A turn waiting on the person

    /// What a turn waiting on the person tells the phone that asked for it
    /// (`decisions/0045`), on the same record type as an end, with its
    /// fields only, so no schema changes and a shipped phone alerts: named
    /// `wait.<deviceID>.<chatID>`, which is how the phone tells it from an
    /// end, with a `turnID` of its own, never the turn's, so a phone that
    /// matches it against a turn end it heard doesn't take it for one.
    struct Waiting: Equatable, Sendable {
        var deviceID: String
        var chat: LampAgentRemoteHosting.Chat
        /// As the phone shows the chat.
        var title: String
        var providerName: String
        /// When it began to wait, which the sweep reads as `endedAt`.
        var began: Date
        /// The wait's own id.
        var waitID = UUID()
    }

    static func waitRecordName(deviceID: String, chatID: String) -> String {
        "wait.\(deviceID).\(chatID)"
    }

    /// The record for a wait: who is waiting, never on what. The command,
    /// its folder and the agent's reason are left out, since an alert can
    /// show on a locked phone.
    static func record(for waiting: Waiting) -> CKRecord {
        let record = CKRecord(
            recordType: recordType,
            recordID: CKRecord.ID(recordName: waitRecordName(deviceID: waiting.deviceID, chatID: waiting.chat.id))
        )
        let words = "\(waiting.providerName) is waiting for your answer."
        record["deviceID"] = waiting.deviceID
        record["chatID"] = waiting.chat.id
        switch waiting.chat {
        case .reader:
            record["kind"] = "reader"
        case .writing(let id):
            record["kind"] = "writing"
            record["writingID"] = id
        }
        record["turnID"] = waiting.waitID.uuidString
        record["title"] = waiting.title
        record["subtitle"] = ""
        record["outcome"] = "waiting"
        record["summary"] = words
        record["body"] = words
        record["endedAt"] = waiting.began
        return record
    }

    /// What a change in whether a turn waits does to its phone: told once
    /// when it begins to wait, cleared when it stops, nothing otherwise.
    enum WaitChange: Equatable { case tell, clear, none }

    nonisolated static func change(wasWaiting: Bool, isWaiting: Bool) -> WaitChange {
        switch (wasWaiting, isWaiting) {
        case (false, true): .tell
        case (true, false): .clear
        default: .none
        }
    }

    /// Tells the phone a turn it asked for waits on the person, best effort.
    /// Saved only if it still waits when its turn in the line comes, and
    /// only while the device may still be told (`stillWaiting`).
    func tellWaiting(_ waiting: Waiting, stillWaiting: @escaping @MainActor () -> Bool) {
        guard store != nil, isOn() else { return }
        // Put on the list before it is saved, so a crash after the save
        // still has it deleted on the next launch; kept from the list's
        // retries while it lasts in this one.
        let name = Self.waitRecordName(deviceID: waiting.deviceID, chatID: waiting.chat.id)
        activeWaits[name, default: []].insert(waiting.waitID)
        inLine { [self] store in
            guard await isSubscribed(waiting.deviceID, store), stillWaiting(), isOn() else { return }
            // Listed in the line, just before it is saved: an older delete
            // ahead of it in the line can't take the entry away.
            PendingClears.add(name, in: defaults)
            await save(Self.record(for: waiting), store)
        }
        clearPending()
    }

    /// Takes the wait's record away, once nothing waits: it tells nothing,
    /// and an alert already shown stays until the phone sees the chat again.
    ///
    /// The phone takes a wait's alert away only once it finds the record gone,
    /// so a record left behind keeps an alert up for a wait long over: a
    /// delete that fails, or is cut short by a quit, is kept on a list and
    /// tried again with the next push and as remote chats start.
    ///
    /// `waitID`: the wait that ended. Another still lasting under the same
    /// name (a second turn of the phone's in the writing) keeps the record.
    func clearWaiting(deviceID: String, chatID: String, waitID: UUID?) {
        guard store != nil else { return }
        let name = Self.waitRecordName(deviceID: deviceID, chatID: chatID)
        if let waitID { activeWaits[name]?.remove(waitID) }
        if activeWaits[name]?.isEmpty == true { activeWaits[name] = nil }
        guard activeWaits[name] == nil else { return }
        PendingClears.add(name, in: defaults)
        clearPending()
    }

    /// Takes away every record of these devices, which this Mac no longer
    /// tells anything: forgotten, or chats from paired devices turned off.
    /// Kept on a list and tried again as a wait's deletion is, since nothing
    /// sweeps the records of a device this Mac has forgotten.
    func clear(devices: [String]) {
        guard store != nil, !devices.isEmpty else { return }
        for device in devices { PendingClears.add(device, in: defaults, key: PendingClears.devicesKey) }
        clearPending()
    }

    /// Deletes what is on the lists, in the line, keeping what couldn't be
    /// deleted. A record already gone is done.
    func clearPending() {
        guard store != nil, !PendingClears.names(in: defaults).isEmpty
                || !PendingClears.names(in: defaults, key: PendingClears.devicesKey).isEmpty else { return }
        inLine { [self] store in
            let names = PendingClears.names(in: defaults).filter { activeWaits[$0] == nil }
            for name in await delete(names.map { CKRecord.ID(recordName: $0) }, store) {
                PendingClears.remove(name.recordName, in: defaults)
            }
            for device in PendingClears.names(in: defaults, key: PendingClears.devicesKey) {
                do {
                    // With those saved in this launch by name: a query can
                    // answer from before the last save.
                    let saved = latestEnd.keys.filter { $0.hasPrefix("turn.\(device).") }.map { CKRecord.ID(recordName: $0) }
                    let ids = Set(try await store.records([device], nil) + saved)
                    guard await delete(Array(ids), store).count == ids.count else { continue }
                    PendingClears.remove(device, in: defaults, key: PendingClears.devicesKey)
                } catch {
                    Self.log.error("turn pushes of \(device, privacy: .public) not cleared: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// Deletes records in batches CloudKit takes, so a backlog left by a long
    /// time offline can't be refused whole on every try. Those gone now,
    /// deleted or already missing.
    private func delete(_ ids: [CKRecord.ID], _ store: Store) async -> [CKRecord.ID] {
        var gone: [CKRecord.ID] = []
        for start in stride(from: 0, to: ids.count, by: 100) {
            do {
                for (id, result) in try await store.delete(Array(ids[start..<min(start + 100, ids.count)])) {
                    switch result {
                    case .success:
                        gone.append(id)
                    case .failure(let error as CKError) where error.code == .unknownItem:
                        gone.append(id)
                    case .failure(let error):
                        Self.log.error("turn push \(id.recordName, privacy: .public) not cleared: \(error.localizedDescription, privacy: .public)")
                    }
                }
            } catch {
                Self.log.error("turn pushes not cleared: \(error.localizedDescription, privacy: .public)")
            }
        }
        return gone
    }

    /// Waits told in this launch and not over, whose records the list's
    /// retries leave alone.
    private var activeWaits: [String: Set<UUID>] = [:]

    /// What is still to delete, kept across launches: wait records by name,
    /// and under `devicesKey` the devices none of whose records is to stay.
    enum PendingClears {
        nonisolated static let key = "agent.turnPush.waitsToClear"
        nonisolated static let devicesKey = "agent.turnPush.devicesToClear"
        nonisolated private static let lock = NSLock()

        nonisolated static func names(in defaults: UserDefaults, key: String = key) -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return defaults.stringArray(forKey: key) ?? []
        }

        nonisolated static func add(_ name: String, in defaults: UserDefaults, key: String = key) {
            lock.lock()
            defer { lock.unlock() }
            var names = defaults.stringArray(forKey: key) ?? []
            if !names.contains(name) { names.append(name) }
            defaults.set(names, forKey: key)
        }

        nonisolated static func remove(_ name: String, in defaults: UserDefaults, key: String = key) {
            lock.lock()
            defer { lock.unlock() }
            var names = defaults.stringArray(forKey: key) ?? []
            names.removeAll { $0 == name }
            defaults.set(names, forKey: key)
        }
    }

    private func save(_ record: CKRecord, _ store: Store) async {
        do {
            try await store.save(record)
        } catch {
            Self.log.error("turn push \(record.recordID.recordName, privacy: .public) not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func outcomeName(_ outcome: AgentTurnNotifications.Outcome) -> String {
        switch outcome {
        case .replied: "replied"
        case .stoppedByLamp: "stopped"
        case .failed, .notice: "failed"
        }
    }

    /// Takes away records older than a day, once a launch, as this Mac first
    /// reads the devices paired with it. Overwriting keeps one per chat and
    /// phone already; this is for chats gone. Run in the line with the
    /// saves, so no save of this Mac's lands between its looking and its
    /// deleting, and only over this Mac's own phones, so no other Mac's
    /// either.
    func sweep(devices: [String]) {
        guard store != nil, !devices.isEmpty, !sweptThisLaunch else { return }
        sweptThisLaunch = true
        inLine { [self] store in
            do {
                _ = await delete(try await store.records(devices, Date().addingTimeInterval(-24 * 60 * 60)), store)
            } catch {
                Self.log.error("turn push sweep failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

extension AgentTurnPush.Store {
    static var iCloud: Self {
        let database = CKContainer(identifier: AgentTurnPush.containerIdentifier).privateCloudDatabase
        return Self(
            subscriptions: { try await database.allSubscriptions() },
            save: { record in
                // The call can succeed and still fail the record, a missing
                // schema or an account signed out among the reasons.
                let (saved, _) = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
                for result in saved.values { _ = try result.get() }
            },
            delete: { try await database.modifyRecords(saving: [], deleting: $0).deleteResults },
            records: { devices, date in
                let predicate = date.map {
                    NSPredicate(format: "endedAt < %@ AND deviceID IN %@", $0 as NSDate, devices)
                } ?? NSPredicate(format: "deviceID IN %@", devices)
                let query = CKQuery(recordType: AgentTurnPush.recordType, predicate: predicate)
                var (found, next) = try await database.records(matching: query, desiredKeys: [])
                while let cursor = next {
                    let more = try await database.records(continuingMatchFrom: cursor, desiredKeys: [])
                    found += more.matchResults
                    next = more.queryCursor
                }
                return found.map(\.0)
            }
        )
    }
}
