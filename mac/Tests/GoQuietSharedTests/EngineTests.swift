import XCTest
@testable import GoQuietShared

final class FakeFirewall: Firewall {
    var on = false, applies = 0, clears = 0, failApply = false
    func apply() throws { if failApply { throw NSError(domain: "pf", code: 1) }; on = true; applies += 1 }
    func clear() { on = false; clears += 1 }
    func isEnforced() -> Bool { on }
}

final class FakeStore: StateStore {
    var stored: StoredState = .none
    func load() -> StoredState { stored }
    func save(_ state: SessionState) throws { stored = .state(state) }
    func delete() { stored = .none }
}

final class EngineTests: XCTestCase {
    var fw = FakeFirewall(), store = FakeStore(), clock = 1_000_000.0
    lazy var engine = SessionEngine(firewall: fw, store: store, now: { self.clock })

    func testStartBlocksAndEndRestores() {
        let s = engine.start(seconds: 1500)
        XCTAssertTrue(s.active); XCTAssertTrue(s.enforced); XCTAssertTrue(fw.on)
        clock += 1499
        XCTAssertTrue(engine.reconcile().active)
        clock += 2
        XCTAssertFalse(engine.reconcile().active)
        XCTAssertFalse(fw.on); XCTAssertEqual(store.stored, .none)
    }

    func testRebootMidSessionReapplies() {
        _ = engine.start(seconds: 3000)
        // Reboot: pf forgets everything, the helper starts fresh, the file is still there.
        fw.on = false
        let fresh = SessionEngine(firewall: fw, store: store, now: { self.clock + 600 })
        XCTAssertTrue(fresh.reconcile().enforced); XCTAssertTrue(fw.on)
    }

    func testRebootAfterEndRestores() {
        _ = engine.start(seconds: 60)
        let fresh = SessionEngine(firewall: fw, store: store, now: { self.clock + 4000 })
        XCTAssertFalse(fresh.reconcile().active)
        XCTAssertFalse(fw.on); XCTAssertEqual(store.stored, .none)
    }

    func testCorruptStateRestores() {
        fw.on = true; store.stored = .corrupt
        XCTAssertFalse(engine.reconcile().active)
        XCTAssertFalse(fw.on); XCTAssertEqual(store.stored, .none)
    }

    func testLeftoverRulesWithoutStateAreCleared() {
        fw.on = true
        engine.reconcile()
        XCTAssertFalse(fw.on)
        engine.reconcile(); engine.reconcile()
        XCTAssertEqual(fw.clears, 1, "idle ticks must not keep calling pfctl")
    }

    func testInsaneStatesAreRefused() {
        for bad in [
            SessionState(id: "a", startedAt: clock, endsAt: clock + 30 * 86400),      // far too long
            SessionState(id: "a", startedAt: clock + 9000, endsAt: clock + 9900),     // starts in the future
            SessionState(id: "a", startedAt: clock, endsAt: clock - 5),               // ends before it starts
            SessionState(id: "", startedAt: clock, endsAt: clock + 60),
        ] {
            fw.on = true; store.stored = .state(bad)
            let fresh = SessionEngine(firewall: fw, store: store, now: { self.clock })
            XCTAssertFalse(fresh.reconcile().active); XCTAssertFalse(fw.on)
        }
    }

    func testStateFileRemovedByRecoveryCommandEndsSession() {
        _ = engine.start(seconds: 3000)
        store.stored = .none
        XCTAssertFalse(engine.reconcile().active); XCTAssertFalse(fw.on)
    }

    func testRulesRemovedMidSessionComeBack() {
        _ = engine.start(seconds: 3000)
        fw.on = false
        XCTAssertTrue(engine.reconcile().enforced)
    }

    func testCannotStartTwiceOrOutOfRange() {
        _ = engine.start(seconds: 3000)
        let again = engine.start(seconds: 10)
        XCTAssertNotNil(again.error)
        XCTAssertEqual(again.session?.endsAt, clock + 3000, "a second start must not shorten the session")
        store.stored = .none
        XCTAssertNotNil(engine.start(seconds: 2 * 86400).error)
        XCTAssertNotNil(engine.start(seconds: 1).error)
        XCTAssertFalse(engine.reconcile().active)
    }

    func testApplyFailureIsReportedAndRetried() {
        fw.failApply = true
        let s = engine.start(seconds: 600)
        XCTAssertTrue(s.active); XCTAssertFalse(s.enforced); XCTAssertNotNil(s.error)
        fw.failApply = false
        XCTAssertTrue(engine.reconcile().enforced)
    }

    func testEscapeHatch() {
        _ = engine.start(seconds: 3000)
        XCTAssertNotNil(engine.confirmEarlyEnd().error, "no early end without the sentence")
        XCTAssertNotNil(engine.requestEarlyEnd(phrase: "let me out").error)
        let r = engine.requestEarlyEnd(phrase: "  i am choosing to go back  online now. ")
        XCTAssertEqual(r.session?.earlyUnlockAt, clock + 60)
        clock += 59
        XCTAssertNotNil(engine.confirmEarlyEnd().error); XCTAssertTrue(fw.on)
        clock += 1
        XCTAssertFalse(engine.confirmEarlyEnd().active); XCTAssertFalse(fw.on)
    }

    func testEscapeHatchCancelAndExpiry() {
        _ = engine.start(seconds: 3000)
        _ = engine.requestEarlyEnd(phrase: GQ.earlyEndPhrase)
        XCTAssertNil(engine.cancelEarlyEnd().session?.earlyUnlockAt)
        _ = engine.requestEarlyEnd(phrase: GQ.earlyEndPhrase)
        clock += 60 + GQ.earlyEndWindowSeconds + 1
        XCTAssertNil(engine.reconcile().session?.earlyUnlockAt, "an unused unlock closes again")
        XCTAssertNotNil(engine.confirmEarlyEnd().error)
    }

    func testFileStoreRoundTripAndCorruption() throws {
        let path = NSTemporaryDirectory() + "goquiet-test-\(UUID().uuidString)/session.json"
        let fs = FileStateStore(path: path)
        XCTAssertEqual(fs.load(), .none)
        let s = SessionState(id: "x", startedAt: 1, endsAt: 2)
        try fs.save(s)
        XCTAssertEqual(fs.load(), .state(s))
        try "{ not json".write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertEqual(fs.load(), .corrupt)
        fs.delete()
        XCTAssertEqual(fs.load(), .none)
        try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
    }
}

final class HistoryTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Lisbon")!; return c }()
    func date(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }
    func done(_ d: Int, early: Bool = false) -> HistoryEntry {
        var e = HistoryEntry(id: UUID().uuidString, startedAt: date(d, 10).timeIntervalSince1970, plannedEnd: date(d, 11).timeIntervalSince1970)
        e.endedAt = e.plannedEnd; e.endedEarly = early
        return e
    }

    func testStreak() {
        XCTAssertEqual(Stats.streak([], now: date(8, 12), calendar: cal), 0)
        XCTAssertEqual(Stats.streak([done(6), done(7), done(8)], now: date(8, 12), calendar: cal), 3)
        XCTAssertEqual(Stats.streak([done(6), done(7)], now: date(8, 12), calendar: cal), 2, "today still open")
        XCTAssertEqual(Stats.streak([done(5), done(6)], now: date(8, 12), calendar: cal), 0)
        XCTAssertEqual(Stats.streak([done(7), done(8, early: true)], now: date(8, 12), calendar: cal), 1, "early ends do not count")
    }

    func testNextEightAM() {
        XCTAssertEqual(Stats.nextEightAM(after: date(8, 22), calendar: cal), date(9, 8))
        XCTAssertEqual(Stats.nextEightAM(after: date(8, 2), calendar: cal), date(8, 8))
        XCTAssertEqual(Stats.nextEightAM(after: date(8, 7, 45), calendar: cal), date(9, 8))
        XCTAssertEqual(Stats.nextEightAM(after: date(8, 8), calendar: cal), date(9, 8))
    }

    func testMerge() {
        let s = SessionState(id: "s1", startedAt: 100, endsAt: 1600)
        var h = HistoryLogic.merge([], status: HelperStatus(now: 200, session: s))
        XCTAssertEqual(h.count, 1); XCTAssertNil(h[0].endedAt)
        h = HistoryLogic.merge(h, status: HelperStatus(now: 200, session: s))
        XCTAssertEqual(h.count, 1)
        let full = HistoryLogic.merge(h, status: HelperStatus(now: 5000))
        XCTAssertEqual(full[0].endedAt, 1600); XCTAssertTrue(full[0].completed); XCTAssertEqual(full[0].minutes, 25)
        let early = HistoryLogic.merge(h, status: HelperStatus(now: 700))
        XCTAssertTrue(early[0].endedEarly); XCTAssertEqual(early[0].minutes, 10)
    }
}
