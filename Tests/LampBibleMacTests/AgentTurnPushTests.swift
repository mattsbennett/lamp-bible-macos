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
    /// The calls that fail; "saved", one whose record is saved all the same.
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

    func put(_ name: String, device: String) {
        let record = CKRecord(recordType: AgentTurnPush.recordType, recordID: .init(recordName: name))
        record["deviceID"] = device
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
            save: { [self] record in
                try call("save") { kept[record.recordID.recordName] = record }
                if lock.withLock({ failing.contains("saved") }) { throw Offline() }
            },
            delete: { [self] ids in
                try call("delete") {
                    Dictionary(uniqueKeysWithValues: ids.map { id in
                        (id, kept.removeValue(forKey: id.recordName) == nil ? .failure(CKError(.unknownItem)) : .success(()))
                    })
                }
            },
            records: { [self] devices in
                try call("records") {
                    kept.values.filter { devices.contains($0["deviceID"] as? String ?? "") }.map(\.recordID)
                }
            }
        )
    }
}

@MainActor
@Suite struct AgentTurnPushTests {
    private let phone = "5B0C1C6E-6B0E-4C55-9D5F-0A5B3C1D2E3F"
    private let tablet = "0D9A2F11-8B7C-4E1D-A1B2-C3D4E5F60718"

    /// A push over `database`, with settings of its own, whose pauses are
    /// what the test makes of them.
    private func push(
        _ database: FakePushStore, _ temporary: TemporaryDefaults, showsReply: @escaping @MainActor () -> Bool = { true },
        now: @escaping () -> Date = { Date(timeIntervalSince1970: 1) }, pause: @escaping @MainActor (Duration) async -> Void = { _ in }
    ) -> AgentTurnPush {
        AgentTurnPush(
            store: database.store, defaults: temporary.defaults, isOn: { true }, showsReply: showsReply, now: now, pause: pause)
    }

    /// Everything asked of the push done, what that asked for in turn
    /// included.
    private func settle(_ push: AgentTurnPush) async {
        var last: Task<Void, Never>?
        while push.tail != last {
            last = push.tail
            await last?.value
            for _ in 0..<20 { await Task.yield() }
        }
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

    /// A look at what the phone wants, or a save, that fails is made again:
    /// the same turn is told once iCloud answers, and so is a wait.
    @Test func aTurnICloudDidNotTakeIsToldLater() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        var pauses: [Duration] = []
        let push = push(database, temporary, pause: {
            pauses.append($0)
            database.fail(pauses.count == 1 ? ["save"] : [])
        })
        database.turnOn([phone])
        let turn = ended(phone, "a")
        database.fail(["subscriptions"])
        push.tell(turn) { true }
        await settle(push)
        #expect(database.record("turn.\(phone).writing:a")?["turnID"] as? String == turn.turnID.uuidString)
        #expect(database.calls == ["subscriptions", "subscriptions", "save", "subscriptions", "save"])
        #expect(pauses == [.seconds(5), .seconds(15)])

        pauses = []
        database.fail(["subscriptions"])
        push.tellWaiting(waiting(phone, "a")) { true }
        await settle(push)
        #expect(database.records == ["turn.\(phone).writing:a", "wait.\(phone).writing:a"])
    }

    /// Given up after about a minute; and sooner where the chat has had a
    /// later turn, or the phone may no longer be told.
    @Test func aTurnNotToldIsGivenUp() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        var pauses: [Duration] = []
        var meanwhile: () -> Void = {}
        let push = push(database, temporary, pause: {
            pauses.append($0)
            meanwhile()
        })
        database.turnOn([phone])
        database.fail(["subscriptions"])
        push.tell(ended(phone, "a")) { true }
        await settle(push)
        #expect(pauses == [.seconds(5), .seconds(15), .seconds(40)])
        #expect(database.calls == Array(repeating: "subscriptions", count: 4))

        let later = ended(phone, "a", at: 3)
        meanwhile = {
            database.fail([])
            push.tell(later) { true }
        }
        push.tell(ended(phone, "a", at: 2)) { true }
        await settle(push)
        #expect(database.record("turn.\(phone).writing:a")?["turnID"] as? String == later.turnID.uuidString)
        #expect(database.calls.filter { $0 == "save" }.count == 1)

        var trusted = true
        meanwhile = {
            database.fail([])
            trusted = false
        }
        database.fail(["subscriptions"])
        push.tell(ended(phone, "b")) { trusted }
        await settle(push)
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

    /// A device forgotten keeps none of its records, one still waiting to be
    /// saved included, and another device keeps all of its. By name alone:
    /// a query can answer from before the last save.
    @Test func aDeviceNoLongerToldKeepsNoRecords() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let push = push(database, temporary)
        database.turnOn([phone, tablet])
        for device in [phone, tablet] {
            push.tell(ended(device, "a")) { true }
            push.tellWaiting(waiting(device, "a")) { true }
        }
        await settle(push)
        // Saved, though iCloud's answer that it was didn't arrive.
        database.fail(["saved"])
        push.tell(ended(phone, "unheard")) { true }
        await settle(push)
        #expect(database.records.count == 5)
        // Not saved at all: found gone, which is as good as deleted.
        database.fail(["save"])
        push.tell(ended(phone, "never")) { true }
        await settle(push)

        var trusted = true
        push.tell(ended(phone, "late", at: 9)) { trusted }
        trusted = false
        // Offline: kept on the list, and tried again by the next launch.
        database.fail(["delete"])
        push.clear(device: phone)
        await settle(push)
        #expect(database.records.count == 5)
        database.fail([])
        let relaunched = self.push(database, temporary)
        relaunched.takeAway()
        await settle(relaunched)
        // The tablet's wait went with the last launch, as any does.
        #expect(database.records == ["turn.\(tablet).writing:a"])
        // And then no longer.
        let calls = database.calls.count
        relaunched.takeAway()
        await settle(relaunched)
        #expect(database.calls.count == calls && !database.calls.contains("records"))
    }

    /// Turned off offline and on again: a turn that ends after that is told,
    /// and what was asked to go goes without it.
    @Test func aRecordSavedSinceItWasToGoStays() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let push = push(database, temporary)
        database.turnOn([phone])
        push.tell(ended(phone, "a")) { true }
        push.tell(ended(phone, "b")) { true }
        push.tellWaiting(waiting(phone, "a")) { true }
        await settle(push)
        database.fail(["delete"])
        push.clear()
        await settle(push)
        #expect(database.records.count == 3)

        database.fail([])
        let later = ended(phone, "a", at: 2), wait = waiting(phone, "a")
        push.tell(later) { true }
        push.tellWaiting(wait) { true }
        await settle(push)
        #expect(database.records == ["turn.\(phone).writing:a", "wait.\(phone).writing:a"])
        #expect(database.record("turn.\(phone).writing:a")?["turnID"] as? String == later.turnID.uuidString)
        #expect(database.record("wait.\(phone).writing:a")?["turnID"] as? String == wait.waitID.uuidString)
        push.clearWaiting(deviceID: phone, chatID: "writing:a", waitID: wait.waitID)
        await settle(push)
        #expect(database.records == ["turn.\(phone).writing:a"])
    }

    /// A turn's record goes a day after it, with no other turn having ended.
    @Test func aRecordGoesAfterADay() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        var now = Date(timeIntervalSince1970: 0)
        let push = push(database, temporary, now: { now })
        database.turnOn([phone])
        push.tell(ended(phone, "a")) { true }
        await settle(push)
        now += 23 * 60 * 60
        push.tell(ended(phone, "b")) { true }
        await settle(push)
        #expect(database.records.count == 2)
        now += 2 * 60 * 60
        push.takeAway()
        await settle(push)
        #expect(database.records == ["turn.\(phone).writing:b"])
        #expect(!database.calls.contains("records"))
    }

    /// What an earlier Lamp wrote for this Mac's devices, and kept no list
    /// of, is looked for until it has been, and then never again.
    @Test func recordsOfAnEarlierLampAreLookedForOnce() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let push = push(database, temporary)
        database.turnOn([phone])
        database.put("turn.\(phone).old", device: phone)
        database.put("wait.\(phone).old", device: phone)
        database.put("another Mac's", device: tablet)
        push.tell(ended(phone, "new")) { true }
        push.listEarlier(devices: [])
        database.fail(["records"])
        push.listEarlier(devices: [phone])
        await settle(push)
        #expect(database.records.count == 4)
        database.fail([])
        push.listEarlier(devices: [phone])
        await settle(push)
        #expect(database.records == ["another Mac's", "turn.\(phone).writing:new"])
        for push in [push, self.push(database, temporary)] {
            push.listEarlier(devices: [phone])
            await settle(push)
        }
        #expect(database.calls.filter { $0 == "records" }.count == 2)
    }
}
