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
    private var held: Hold?

    /// A call kept from being made until the test lets it.
    final class Hold: Sendable {
        fileprivate let name: String
        fileprivate let arrival = AsyncStream<Void>.makeStream(), leave = AsyncStream<Void>.makeStream()

        fileprivate init(_ name: String) { self.name = name }

        /// Once the call has been asked for.
        func reached() async { for await _ in arrival.stream {} }
        func release() { leave.continuation.finish() }
    }

    /// Holds the next of these calls.
    func hold(_ call: String) -> Hold {
        let hold = Hold(call)
        lock.withLock { held = hold }
        return hold
    }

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

    private func call<T>(_ name: String, _ work: () -> T) async throws -> T {
        let hold: Hold? = lock.withLock {
            guard held?.name == name else { return nil }
            defer { held = nil }
            return held
        }
        if let hold {
            hold.arrival.continuation.finish()
            for await _ in hold.leave.stream {}
        }
        return try lock.withLock {
            called.append(name)
            if failing.contains(name) { throw Offline() }
            return work()
        }
    }

    var store: AgentTurnPush.Store {
        .init(
            subscriptions: { [self] in try await call("subscriptions") { wanted } },
            save: { [self] record in
                try await call("save") { kept[record.recordID.recordName] = record }
                if lock.withLock({ failing.contains("saved") }) { throw Offline() }
            },
            delete: { [self] ids in
                try await call("delete") {
                    Dictionary(uniqueKeysWithValues: ids.map { id in
                        (id, kept.removeValue(forKey: id.recordName) == nil ? .failure(CKError(.unknownItem)) : .success(()))
                    })
                }
            },
            records: { [self] devices in
                try await call("records") {
                    kept.values.filter { devices.contains($0["deviceID"] as? String ?? "") }.map(\.recordID)
                }
            }
        )
    }
}

extension AgentTurnPush {
    /// A turn that ended just now.
    func tell(_ ended: Ended, stillAllowed: @escaping @MainActor () -> Bool) {
        tell(ended, since: clearing(of: ended.deviceID), stillAllowed: stillAllowed)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct AgentTurnPushTests {
    private let phone = "5B0C1C6E-6B0E-4C55-9D5F-0A5B3C1D2E3F"
    private let tablet = "0D9A2F11-8B7C-4E1D-A1B2-C3D4E5F60718"

    /// A push over `database`, with settings of its own, whose pauses are
    /// what the test makes of them.
    private func push(
        _ database: FakePushStore, _ temporary: TemporaryDefaults, showsReply: @escaping @MainActor () -> Bool = { true },
        now: @escaping () -> Date = { Date(timeIntervalSince1970: 1) }, pause: @escaping @MainActor (Duration) async -> Void = { _ in },
        sleeper: Sleeper? = nil
    ) -> AgentTurnPush {
        let sleeper = sleeper ?? Sleeper()
        return AgentTurnPush(
            store: database.store, defaults: temporary.defaults, isOn: { true }, showsReply: showsReply, now: now,
            pause: pause, sleep: sleeper.sleep)
    }

    /// Sleeps until woken, or its task is cancelled.
    @MainActor private final class Sleeper {
        private(set) var lengths: [Duration] = []
        private var asleep: [AsyncStream<Void>.Continuation] = []

        func sleep(_ length: Duration) async {
            lengths.append(length)
            let (nap, end) = AsyncStream<Void>.makeStream()
            asleep.append(end)
            for await _ in nap {}
        }

        func wake() {
            for end in asleep { end.finish() }
            asleep = []
        }
    }

    /// Everything asked of the push done, what that asked for in turn
    /// included.
    private func settle(_ push: AgentTurnPush) async {
        while true {
            let tail = push.tail, retries = push.retries
            await tail?.value
            await retries?.value
            if push.tail == tail, push.retries == retries { return }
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
        await settle(push)
        #expect(database.records.isEmpty)

        // Asked for before it is turned on, saved after: looked for at the
        // last moment.
        push.tell(ended(phone, "a", at: 2)) { true }
        push.tellWaiting(waiting(phone, "a")) { true }
        database.turnOn([tablet, phone])
        await settle(push)
        #expect(database.records == ["turn.\(phone).writing:a", "wait.\(phone).writing:a"])

        // Turned off again: looked for each time, not remembered.
        database.turnOff()
        push.tell(ended(phone, "b", at: 3)) { true }
        await settle(push)
        #expect(database.records.count == 2)
    }

    /// A phone that wants no telling is asked about once more, since it can
    /// be saving that it does, and then believed.
    @Test func aPhoneTurningNotificationsOnIsLookedForAgain() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        var pauses: [Duration] = []
        var meanwhile: () -> Void = {}
        let push = push(database, temporary, pause: {
            pauses.append($0)
            meanwhile()
        })
        push.tell(ended(phone, "a")) { true }
        await settle(push)
        #expect(pauses == [.seconds(5)] && database.calls == ["subscriptions", "subscriptions"])

        meanwhile = { [phone] in database.turnOn([phone]) }
        push.tell(ended(phone, "b")) { true }
        await settle(push)
        #expect(database.records == ["turn.\(phone).writing:b"])

        // Only an answer counts: one look that failed is not one that found
        // nothing.
        for (chat, answers) in [("c", ["fails", "none", "on"]), ("d", ["none", "fails", "none", "on"])] {
            database.turnOff()
            var left = answers[...]
            meanwhile = { [phone] in
                let next = left.popFirst()
                database.fail(next == "fails" ? ["subscriptions"] : [])
                if next == "on" { database.turnOn([phone]) }
            }
            meanwhile()
            push.tell(ended(phone, chat)) { true }
            await settle(push)
            #expect(left.isEmpty == (chat == "c"))
        }
        #expect(database.records == ["turn.\(phone).writing:b", "turn.\(phone).writing:c"])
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
        await settle(push)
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
        // Not saved at all: found gone, which is as good as deleted.
        database.fail(["save"])
        push.tell(ended(phone, "never")) { true }
        await settle(push)
        // Saved, though iCloud's answer that it was didn't arrive.
        database.fail(["saved"])
        push.tell(ended(phone, "unheard")) { true }
        await settle(push)
        #expect(database.records.count == 5)

        var trusted = true
        push.tell(ended(phone, "late", at: 9)) { trusted }
        trusted = false
        // Offline: kept on the list, and tried again by the next launch.
        database.fail(["delete", "records"])
        push.clear(device: phone)
        await settle(push)
        #expect(database.records.count == 5)
        database.fail(["records"])
        let relaunched = self.push(database, temporary)
        relaunched.takeAway()
        await settle(relaunched)
        // The tablet's wait went with the last launch, as any does.
        #expect(database.records == ["turn.\(tablet).writing:a"])
        // And then no longer.
        let calls = database.calls.count
        relaunched.takeAway()
        await settle(relaunched)
        #expect(database.calls.count == calls)
    }

    /// Turned off offline and on again: a turn that ends after that is told,
    /// and what was asked to go goes without it; but not kept for a save that
    /// comes to nothing.
    @Test func aRecordSavedSinceItWasToGoStays() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        var meanwhile: () async -> Void = {}
        let push = push(database, temporary, pause: { _ in await meanwhile() })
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

        database.fail(["delete"])
        push.clear()
        await settle(push)
        database.fail(["save"])
        var left: [String]?
        meanwhile = {
            await push.tail?.value
            left = database.records
            database.fail([])
        }
        push.tell(ended(phone, "a", at: 3)) { true }
        await settle(push)
        #expect(left == [])
        #expect(database.records == ["turn.\(phone).writing:a"])
    }

    /// What was asked for before chats were turned off is not saved after
    /// it, though they are on again by the time it could be: a look at what
    /// the phone wants, a save and a pause each outlasting that.
    @Test(arguments: ["subscriptions", "save", "pause"]) func nothingIsSavedAcrossBeingTurnedOff(held: String) async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        var meanwhile: () -> Void = {}
        let push = push(database, temporary, pause: { _ in meanwhile() })
        database.turnOn([phone])
        if held == "pause" {
            database.fail(["subscriptions"])
            meanwhile = {
                database.fail([])
                push.clear()
            }
            push.tell(ended(phone, "a")) { true }
        } else {
            let hold = database.hold(held)
            push.tell(ended(phone, "a")) { true }
            await hold.reached()
            push.clear()
            hold.release()
        }
        await settle(push)
        #expect(database.records.isEmpty)
        #expect(database.calls.filter { $0 == "save" }.count == (held == "save" ? 1 : 0))
        push.tell(ended(phone, "a", at: 2)) { true }
        await settle(push)
        #expect(database.records == ["turn.\(phone).writing:a"])
    }

    /// A turn is told only if chats have been allowed since it ended, and a
    /// device forgotten meanwhile takes no other's with it.
    @Test func aDeviceForgottenAsATurnIsToldLeavesTheOthersTold() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let push = push(database, temporary)
        database.turnOn([phone, tablet])
        let endedOnPhone = push.clearing(of: phone), endedOnTablet = push.clearing(of: tablet)
        let hold = database.hold("save")
        push.tell(ended(tablet, "a"), since: endedOnTablet) { true }
        await hold.reached()
        push.clear(device: phone)
        hold.release()
        push.tell(ended(phone, "a"), since: endedOnPhone) { true }
        push.tell(ended(tablet, "b"), since: endedOnTablet) { true }
        await settle(push)
        #expect(database.records == ["turn.\(tablet).writing:a", "turn.\(tablet).writing:b"])
        push.takeAway()
        await settle(push)
        #expect(database.records.count == 2)
        push.clear()
        push.tell(ended(tablet, "c"), since: endedOnTablet) { true }
        await settle(push)
        #expect(database.records.isEmpty)
    }

    /// A deletion still being made as chats are turned on again and a turn
    /// ends: the turn is told after it.
    @Test func aTurnEndingDuringADeletionIsTold() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let push = push(database, temporary)
        database.turnOn([phone])
        push.tell(ended(phone, "a")) { true }
        await settle(push)
        let hold = database.hold("delete")
        push.clear()
        await hold.reached()
        let later = ended(phone, "a", at: 2)
        push.tell(later) { true }
        hold.release()
        await settle(push)
        #expect(database.record("turn.\(phone).writing:a")?["turnID"] as? String == later.turnID.uuidString)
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

    /// With nothing else happening, the push wakes for whatever is next due:
    /// a record's day, or the look for others; one wait at a time.
    @Test func whatIsDueGoesWithNothingElseHappening() async throws {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let day: Double = 24 * 60 * 60
        var now = Date(timeIntervalSince1970: day)
        let sleeper = Sleeper(), push = push(database, temporary, now: { now }, sleeper: sleeper)
        /// The time it waits for, come.
        func next(_ time: Double) async throws {
            let waking = try #require(push.waking)
            #expect(waking.at == time)
            now = Date(timeIntervalSince1970: time)
            var isOver = false
            Task {
                await waking.task.value
                isOver = true
            }
            while !isOver {
                try Task.checkCancellation()
                sleeper.wake()
                await Task.yield()
            }
            await settle(push)
        }
        database.turnOn([phone])
        push.know([phone])
        await settle(push)
        now += 100
        push.tell(ended(phone, "a")) { true }
        await settle(push)
        try await next(day * 2)
        #expect(sleeper.lengths.first == .seconds(day))
        #expect(database.calls.filter { $0 == "records" }.count == 2 && database.records.count == 1)
        try await next(day * 2 + 100)
        #expect(database.records.isEmpty)
        database.fail(["records"])
        try await next(day * 3)
        try await next(day * 3 + 10 * 60)

        // With nothing left to go, nothing is waited for.
        let others = TemporaryDefaults("turn-push-")
        defer { others.remove() }
        let another = self.push(database, others, now: { now })
        another.tell(ended(phone, "a")) { true }
        await settle(another)
        let waiting = try #require(another.waking)
        #expect(waiting.at == day * 4 + 10 * 60)
        another.clear()
        await settle(another)
        #expect(another.waking == nil && waiting.task.isCancelled)
        await waiting.task.value
    }

    /// The Mac slept past the time something was due, and other work ends
    /// before the push wakes for it: it still wakes.
    @Test func aWakeThatIsDueIsNotPutOff() async throws {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        var now = Date(timeIntervalSince1970: 0)
        let sleeper = Sleeper(), push = push(database, temporary, now: { now }, sleeper: sleeper)
        database.turnOn([phone])
        push.tell(ended(phone, "a")) { true }
        await settle(push)
        now += 100
        push.tell(ended(phone, "b")) { true }
        await settle(push)
        let waking = try #require(push.waking)
        database.turnOff()
        let hold = database.hold("subscriptions")
        push.tell(ended(phone, "c")) { true }
        await hold.reached()
        now = Date(timeIntervalSince1970: waking.at)
        hold.release()
        await settle(push)
        #expect(push.waking?.task == waking.task && !waking.task.isCancelled && database.records.count == 2)
        sleeper.wake()
        await waking.task.value
        await settle(push)
        #expect(database.records == ["turn.\(phone).writing:b"])
        #expect(push.waking?.at == waking.at + 100)
    }

    /// Once a day, what this Mac's devices have in iCloud and it has no list
    /// of goes: a Lamp that kept none wrote it, or one that crashed. For a
    /// forgotten device too, until a day has passed and it has nothing.
    @Test func recordsNotListedAreLookedForEachDay() async {
        let database = FakePushStore(), temporary = TemporaryDefaults("turn-push-")
        defer { temporary.remove() }
        let day: TimeInterval = 24 * 60 * 60
        var now = Date(timeIntervalSince1970: day)
        var push = push(database, temporary, now: { now })
        func looks() -> Int { database.calls.filter { $0 == "records" }.count }
        database.turnOn([phone])
        database.put("turn.\(phone).old", device: phone)
        database.put("wait.\(phone).old", device: phone)
        database.put("another Mac's", device: tablet)
        push.tell(ended(phone, "new")) { true }
        database.fail(["records"])
        push.know([phone])
        await settle(push)
        push.takeAway()
        await settle(push)
        #expect(database.records.count == 4 && looks() == 1)
        // Offline then, and looked for again a little later.
        database.fail([])
        now += 10 * 60
        push.takeAway()
        await settle(push)
        #expect(database.records == ["another Mac's", "turn.\(phone).writing:new"])
        // Not again that day, by the next launch either.
        push = self.push(database, temporary, now: { now })
        push.know([phone])
        await settle(push)
        #expect(looks() == 2)

        // Forgotten: still looked for though nothing is found within a day,
        // and while something is, and then no more.
        now += 60 * 60
        push.clear(device: phone)
        await settle(push)
        for (after, found) in [(day - 60 * 60, nil), (day, "one"), (day, nil)] {
            if let found { database.put("turn.\(phone).\(found)", device: phone) }
            now += after
            push = self.push(database, temporary, now: { now })
            push.takeAway()
            await settle(push)
            #expect(database.records == ["another Mac's"])
        }
        #expect(looks() == 5)
        now += day
        push.takeAway()
        await settle(push)
        #expect(looks() == 5)
    }
}
