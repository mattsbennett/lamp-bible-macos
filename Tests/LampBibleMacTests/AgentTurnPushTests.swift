import CloudKit
import Foundation
import Testing
@testable import LampBibleMac
@testable import LampBibleMacSupport

/// A private database that is a list of names, for `AgentTurnPush`: nothing
/// here makes a CloudKit container.
final class FakePushStore: @unchecked Sendable {
    struct Offline: Error {}

    private let lock = NSLock()
    private var kept: [String: CKRecord] = [:]
    private var wanted: [CKSubscription] = []
    private var failing: Set<String> = []
    private var called: [String] = []

    var records: [String] { lock.withLock { kept.keys.sorted() } }
    var calls: [String] { lock.withLock { called } }
    /// The calls that fail.
    func fail(_ calls: Set<String>) { lock.withLock { failing = calls } }

    func record(_ name: String) -> CKRecord? { lock.withLock { kept[name] } }

    /// Notifications turned on by a phone, as it says so (iOS
    /// `AgentTurnPush.subscription`), for each Mac it is paired with.
    func turnOn(_ devices: [String], recordType: String = AgentTurnPush.recordType) {
        lock.withLock {
            wanted.append(CKQuerySubscription(
                recordType: recordType, predicate: NSPredicate(format: "%K IN %@", "deviceID", devices),
                subscriptionID: "agent-turn-ended.\(UUID().uuidString)", options: [.firesOnRecordCreation, .firesOnRecordUpdate]
            ))
        }
    }

    func turnOff() { lock.withLock { wanted = [] } }

    func put(_ name: String, device: String, endedAt: Date) {
        let record = CKRecord(recordType: AgentTurnPush.recordType, recordID: .init(recordName: name))
        record["deviceID"] = device
        record["endedAt"] = endedAt
        lock.withLock { kept[name] = record }
    }

    private func call<T>(_ name: String, _ work: () -> T) throws -> T {
        try lock.withLock {
            called.append(name)
            if failing.contains(name) { throw Offline() }
            return work()
        }
    }

    var store: AgentTurnPush.Store {
        .init(
            subscriptions: { [self] in try call("subscriptions") { wanted } },
            save: { [self] record in try call("save") { kept[record.recordID.recordName] = record } },
            delete: { [self] ids in
                try call("delete") {
                    Dictionary(uniqueKeysWithValues: ids.map { id in
                        (id, kept.removeValue(forKey: id.recordName) == nil ? .failure(CKError(.unknownItem)) : .success(()))
                    })
                }
            },
            records: { [self] devices, date in
                try call("records") {
                    kept.values.filter { record in
                        devices.contains(record["deviceID"] as? String ?? "")
                            && date.map { (record["endedAt"] as? Date ?? .distantPast) < $0 } ?? true
                    }.map(\.recordID)
                }
            }
        )
    }
}

@MainActor
@Suite struct AgentTurnPushTests {
    private let phone = "5B0C1C6E-6B0E-4C55-9D5F-0A5B3C1D2E3F"
    private let tablet = "0D9A2F11-8B7C-4E1D-A1B2-C3D4E5F60718"

    /// A push over `database`, with settings of its own.
    private func push(_ database: FakePushStore, _ temporary: TemporaryDefaults, showsReply: @escaping @MainActor () -> Bool = { true }) -> AgentTurnPush {
        AgentTurnPush(store: database.store, defaults: temporary.defaults, isOn: { true }, showsReply: showsReply)
    }

    private func ended(_ device: String, _ chat: String, at second: Double = 1) -> AgentTurnPush.Ended {
        .init(deviceID: device, chat: .writing(chat), turnID: UUID(), title: "Talk", subtitle: "",
              outcome: .replied("Grace."), endedAt: Date(timeIntervalSince1970: second))
    }

    private func waiting(_ device: String, _ chat: String) -> AgentTurnPush.Waiting {
        .init(deviceID: device, chat: .writing(chat), title: "Talk", providerName: "Codex", began: Date())
    }

    /// Nothing is written to iCloud for a phone whose notifications are off,
    /// and a phone that turned them on a moment ago is told.
    @Test func onlyAPhoneWithNotificationsOnIsTold() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let push = push(database, temporary)
        database.turnOn([tablet])
        // Another kind of record's subscription says nothing of these.
        database.turnOn([phone], recordType: "Other")
        push.tell(ended(phone, "a")) { true }
        push.tellWaiting(waiting(phone, "a")) { true }
        await push.tail?.value
        #expect(database.records.isEmpty)

        // Asked for before it is turned on, saved after: looked for at the
        // last moment.
        push.tell(ended(phone, "a", at: 2)) { true }
        push.tellWaiting(waiting(phone, "a")) { true }
        database.turnOn([tablet, phone])
        await push.tail?.value
        #expect(database.records == ["turn.\(phone).writing:a", "wait.\(phone).writing:a"])

        // Turned off again: looked for each time, not remembered.
        database.turnOff()
        push.tell(ended(phone, "b", at: 3)) { true }
        await push.tail?.value
        #expect(database.records.count == 2)
    }

    /// Where it can't be known whether the phone wants to be told, nothing is
    /// saved.
    @Test func nothingIsSavedWhereTheSubscriptionsCantBeRead() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let push = push(database, temporary)
        database.turnOn([phone])
        database.fail(["subscriptions"])
        push.tell(ended(phone, "a")) { true }
        await push.tail?.value
        #expect(database.calls == ["subscriptions"])
        database.fail([])
        push.tell(ended(phone, "a", at: 2)) { true }
        await push.tail?.value
        #expect(database.records == ["turn.\(phone).writing:a"])
    }

    /// Previews turned off while a save waits its turn are off for it.
    @Test func theSwitchForTheReplyIsReadAsTheRecordIsWritten() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        var shows = true
        let push = push(database, temporary, showsReply: { shows })
        database.turnOn([phone])
        push.tell(ended(phone, "a")) { true }
        shows = false
        await push.tail?.value
        #expect(database.record("turn.\(phone).writing:a")?["body"] as? String == "Replied.")
    }

    /// A device forgotten or turned off keeps none of its records, one still
    /// waiting to be saved included, and another device keeps all of its.
    @Test func aDeviceNoLongerToldKeepsNoRecords() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let push = push(database, temporary)
        database.turnOn([phone, tablet])
        for device in [phone, tablet] {
            push.tell(ended(device, "a")) { true }
            push.tellWaiting(waiting(device, "a")) { true }
        }
        await push.tail?.value
        database.put("turn.\(phone).writing:earlier", device: phone, endedAt: Date())
        #expect(database.records.count == 5)

        var trusted = true
        push.tell(ended(phone, "late", at: 9)) { trusted }
        trusted = false
        // Offline as they are looked for, then as they are deleted: kept on
        // the list, and tried again by a push made at the next launch.
        for call in ["records", "delete"] {
            database.fail([call, "delete"])
            push.clear(devices: [phone])
            await push.tail?.value
            #expect(database.records.count == 5)
        }
        database.fail([])
        let relaunched = self.push(database, temporary)
        relaunched.clearPending()
        await relaunched.tail?.value
        // The tablet's wait went with the last launch, as any does.
        #expect(database.records == ["turn.\(tablet).writing:a"])
        // And then no longer.
        let calls = database.calls.count
        relaunched.clearPending()
        await relaunched.tail?.value
        #expect(!database.calls[calls...].contains("records"))
    }

    /// Old records go once a launch, with no turn having ended, and only
    /// this Mac's devices'.
    @Test func oldRecordsAreSweptWithoutATurn() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let push = push(database, temporary)
        database.put("old", device: phone, endedAt: .distantPast)
        database.put("new", device: phone, endedAt: .distantFuture)
        database.put("another Mac's", device: tablet, endedAt: .distantPast)
        // No device read yet: not this launch's sweep.
        push.sweep(devices: [])
        push.sweep(devices: [phone])
        push.sweep(devices: [phone])
        await push.tail?.value
        #expect(database.records == ["another Mac's", "new"])
        #expect(database.calls.filter { $0 == "records" }.count == 1)
    }
}
