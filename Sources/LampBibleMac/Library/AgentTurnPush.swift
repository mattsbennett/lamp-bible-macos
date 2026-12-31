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
        /// The records of these devices.
        var records: @Sendable (_ devices: [String]) async throws -> [CKRecord.ID]
    }

    /// This app's own, writing to iCloud where the signature allows it.
    static let shared = AgentTurnPush(store: isEntitled ? .iCloud : nil)

    private let store: Store?
    private let defaults: UserDefaults
    private let isOn: @MainActor () -> Bool
    private let showsReply: @MainActor () -> Bool
    private let now: () -> Date
    private let pause: @MainActor (Duration) async -> Void

    init(
        store: Store?, defaults: UserDefaults = .standard,
        isOn: @escaping @MainActor () -> Bool = { AIFeatures.isEnabledNow && !KeptAgentChats.isQuitting },
        showsReply: @escaping @MainActor () -> Bool = { AgentTurnNotifications.showsReplyNow },
        now: @escaping () -> Date = { Date() },
        pause: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.store = store
        self.defaults = defaults
        self.isOn = isOn
        self.showsReply = showsReply
        self.now = now
        self.pause = pause
    }

    /// Every save and deletion in the order asked for, one after another. Two
    /// turns in one chat ending close together would otherwise race, and
    /// a whole-record save ignores change tags, so the older could land
    /// last; and a deletion could take a record saved after it was asked for.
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
        // Made as it is saved, not when asked for: the setting for the
        // reply's words is read as it stands when the record is written, so
        // one turned off while this waited is honoured.
        write(name, for: ended.deviceID, keptFor: 24 * 60 * 60, while: { [self] in
            latestEnd[name] == ended.endedAt && stillAllowed()
        }) { [self] in Self.record(for: ended, showsReply: showsReply()) }
        takeAway()
    }

    /// Saves a record in the line, if the phone wants to be told and it is
    /// still `allowed`. A look or a save that fails is tried again after each
    /// of `pauses`, out of the line meanwhile, and then given up.
    ///
    /// The phone paired as `device` says that it wants telling by a
    /// subscription to the records that name it, kept while its notifications
    /// are on. That is looked for just before each save and never remembered,
    /// so a phone that has turned them on or off is heard at once.
    private func write(
        _ name: String, for device: String, keptFor kept: TimeInterval,
        pauses: ArraySlice<Duration> = [.seconds(5), .seconds(15), .seconds(40)],
        while allowed: @escaping @MainActor () -> Bool, _ record: @escaping @MainActor () -> CKRecord
    ) {
        inLine { [self] store in
            guard isOn(), allowed() else { return }
            do {
                guard Self.names(device, in: try await store.subscriptions()) else {
                    Self.log.notice("turn push not saved: no notifications wanted by \(device, privacy: .public)")
                    return
                }
                guard isOn(), allowed() else { return }
                // Listed first, so that one saved as Lamp quits is taken away.
                due[name] = now().timeIntervalSince1970 + kept
                try await store.save(record())
            } catch {
                Self.log.error("turn push \(name, privacy: .public) not saved: \(error.localizedDescription, privacy: .public)")
                guard let next = pauses.first else { return }
                Task {
                    await pause(next)
                    write(name, for: device, keptFor: kept, pauses: pauses.dropFirst(), while: allowed, record)
                }
            }
        }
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
        /// When it began to wait, saved as `endedAt`.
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
        // Due to go from the start, so a crash after the save still has it
        // deleted on the next launch; `activeWaits` keeps it while it lasts
        // in this one.
        let name = Self.waitRecordName(deviceID: waiting.deviceID, chatID: waiting.chat.id)
        activeWaits[name, default: []].insert(waiting.waitID)
        write(name, for: waiting.deviceID, keptFor: 0, while: { [self] in
            activeWaits[name]?.contains(waiting.waitID) == true && stillWaiting()
        }) { Self.record(for: waiting) }
        takeAway()
    }

    /// Takes the wait's record away, once nothing waits: it tells nothing,
    /// and an alert already shown stays until the phone sees the chat again.
    ///
    /// The phone takes a wait's alert away only once it finds the record gone,
    /// so a record left behind keeps an alert up for a wait long over.
    ///
    /// `waitID`: the wait that ended. Another still lasting under the same
    /// name (a second turn of the phone's in the writing) keeps the record.
    func clearWaiting(deviceID: String, chatID: String, waitID: UUID?) {
        let name = Self.waitRecordName(deviceID: deviceID, chatID: chatID)
        if let waitID { activeWaits[name]?.remove(waitID) }
        if activeWaits[name]?.isEmpty == true { activeWaits[name] = nil }
        takeAway()
    }

    // MARK: - Taking records away

    /// The records this Mac has written and not yet taken away, by name, each
    /// with the time from which it is to go: a day after a turn's end, at
    /// once for a wait. A name is put here before its record is saved, and
    /// taken off once a delete by that name has succeeded, so what to delete
    /// is known with no query, across launches, whatever the paired devices.
    private var due: [String: Double] {
        get { defaults.dictionary(forKey: "agent.turnPush.written") as? [String: Double] ?? [:] }
        set { if newValue != due { defaults.set(newValue, forKey: "agent.turnPush.written") } }
    }

    /// Those to go now. Not a wait told in this launch and not over.
    private var dueNow: [String] {
        let now = now().timeIntervalSince1970
        return due.filter { $0.value <= now && activeWaits[$0.key] == nil }.keys.sorted()
    }

    /// Waits told in this launch and not over.
    private var activeWaits: [String: Set<UUID>] = [:]

    /// Takes away every record written for this device, or for any: it is
    /// forgotten, or chats from paired devices are turned off.
    func clear(device: String? = nil) {
        var listed = due
        for name in listed.keys where device.map({ name.hasPrefix("turn.\($0).") || name.hasPrefix("wait.\($0).") }) ?? true {
            listed[name] = 0
            activeWaits[name] = nil
        }
        due = listed
        takeAway()
    }

    /// Deletes, in the line, what is to go by then: a name saved again
    /// meanwhile has a new time and stays. What couldn't be deleted stays
    /// listed, and is tried again with the next push, a change of settings
    /// and the next launch.
    func takeAway() {
        guard !dueNow.isEmpty else { return }
        inLine { [self] store in
            for id in await delete(dueNow.map { CKRecord.ID(recordName: $0) }, store) { due[id.recordName] = nil }
        }
    }

    /// Lists, to go now, what an earlier Lamp wrote for these devices without
    /// listing it. Looked for by a query, until one has succeeded, and never
    /// again.
    func listEarlier(devices: [String]) {
        let listed = "agent.turnPush.earlierListed"
        guard !devices.isEmpty, !defaults.bool(forKey: listed) else { return }
        inLine { [self] store in
            guard !defaults.bool(forKey: listed) else { return }
            do {
                for id in try await store.records(devices) where due[id.recordName] == nil { due[id.recordName] = 0 }
                defaults.set(true, forKey: listed)
                // That Lamp's own list, of waits: all among those found.
                defaults.removeObject(forKey: "agent.turnPush.waitsToClear")
                takeAway()
            } catch {
                Self.log.error("earlier turn pushes not looked for: \(error.localizedDescription, privacy: .public)")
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

    static func outcomeName(_ outcome: AgentTurnNotifications.Outcome) -> String {
        switch outcome {
        case .replied: "replied"
        case .stoppedByLamp: "stopped"
        case .failed, .notice: "failed"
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
            records: { devices in
                let query = CKQuery(
                    recordType: AgentTurnPush.recordType, predicate: NSPredicate(format: "deviceID IN %@", devices))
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
