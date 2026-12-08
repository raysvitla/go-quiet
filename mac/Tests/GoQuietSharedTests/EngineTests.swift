import XCTest
@testable import GoQuietShared

final class FakeFirewall: Firewall {
    var on = false, applies = 0, clears = 0, failApply = false, failClear = false
    var verdict: Enforcement?
    func apply() throws { if failApply { throw NSError(domain: "pf", code: 1) }; on = true; held = true; applies += 1 }
    var held = false, releases = 0, failRelease = false
    func clear() -> Bool { clears += 1; if failClear { return false }; on = false; return true }
    func releaseReference() -> Bool { releases += 1; if failRelease { return false }; held = false; return true }
    func enforcement() -> Enforcement { on ? (verdict ?? .enforced) : .off }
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
        let s = engine.start(seconds: 1500, ownerUID: 501)
        XCTAssertTrue(s.active); XCTAssertTrue(s.enforced); XCTAssertTrue(fw.on)
        clock += 1499
        XCTAssertTrue(engine.reconcile().active)
        clock += 2
        XCTAssertFalse(engine.reconcile().active)
        XCTAssertFalse(fw.on); XCTAssertEqual(store.stored, .none)
    }

    func testRebootMidSessionReapplies() {
        _ = engine.start(seconds: 3000, ownerUID: 501)
        // Reboot: pf forgets everything, the helper starts fresh, the file is still there.
        fw.on = false
        let fresh = SessionEngine(firewall: fw, store: store, now: { self.clock + 600 })
        XCTAssertTrue(fresh.reconcile().enforced); XCTAssertTrue(fw.on)
    }

    func testRebootAfterEndRestores() {
        _ = engine.start(seconds: 60, ownerUID: 501)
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
        _ = engine.start(seconds: 3000, ownerUID: 501)
        store.stored = .none
        XCTAssertFalse(engine.reconcile().active); XCTAssertFalse(fw.on)
    }

    func testRulesRemovedMidSessionComeBack() {
        _ = engine.start(seconds: 3000, ownerUID: 501)
        fw.on = false
        XCTAssertTrue(engine.reconcile().enforced)
    }

    func testCannotStartTwiceOrOutOfRange() {
        _ = engine.start(seconds: 3000, ownerUID: 501)
        let again = engine.start(seconds: 10, ownerUID: 501)
        XCTAssertNotNil(again.error)
        XCTAssertEqual(again.session?.endsAt, clock + 3000, "a second start must not shorten the session")
        store.stored = .none
        XCTAssertNotNil(engine.start(seconds: 2 * 86400, ownerUID: 501).error)
        XCTAssertNotNil(engine.start(seconds: 1, ownerUID: 501).error)
        XCTAssertFalse(engine.reconcile().active)
    }

    func testApplyFailureIsReportedAndRetried() {
        fw.failApply = true
        let s = engine.start(seconds: 600, ownerUID: 501)
        XCTAssertTrue(s.active); XCTAssertFalse(s.enforced); XCTAssertNotNil(s.error); XCTAssertNil(s.unverified)
        fw.failApply = false
        XCTAssertTrue(engine.reconcile().enforced)
    }

    func testFailedCleanupIsReportedAndRetriedUntilVerified() {
        _ = engine.start(seconds: 60, ownerUID: 501)
        fw.failClear = true
        clock += 61
        let before = fw.clears
        var s = engine.reconcile()
        XCTAssertFalse(s.active); XCTAssertTrue(s.cleanupPending); XCTAssertNotNil(s.error); XCTAssertTrue(fw.on)
        s = engine.reconcile()
        XCTAssertTrue(s.cleanupPending, "still not clear: keep saying so")
        XCTAssertEqual(fw.clears, before + 2, "and keep trying")
        XCTAssertNotNil(engine.start(seconds: 60, ownerUID: 501).error, "no new session on top of a stuck block")
        fw.failClear = false
        s = engine.reconcile()
        XCTAssertFalse(s.cleanupPending); XCTAssertNil(s.error); XCTAssertFalse(fw.on)
        let n = fw.clears
        engine.reconcile()
        XCTAssertEqual(fw.clears, n, "verified clear: stop calling pfctl")
    }

    func testReferenceReleaseIsRetriedOnItsOwn() {
        _ = engine.start(seconds: 60, ownerUID: 501)
        fw.failRelease = true
        clock += 61
        var s = engine.reconcile()
        XCTAssertFalse(s.active); XCTAssertFalse(fw.on, "the rules go regardless")
        XCTAssertFalse(s.cleanupPending, "the network is back, so this is not the stuck-block state")
        XCTAssertTrue(s.referencePending); XCTAssertNotNil(s.error); XCTAssertTrue(fw.held)
        let clears = fw.clears, releases = fw.releases
        s = engine.reconcile()
        XCTAssertTrue(s.referencePending)
        XCTAssertEqual(fw.releases, releases + 1, "keep trying the release")
        XCTAssertEqual(fw.clears, clears, "without flushing the rules again")
        fw.failRelease = false
        s = engine.reconcile()
        XCTAssertFalse(s.referencePending); XCTAssertNil(s.error); XCTAssertFalse(fw.held)
        let n = fw.releases
        engine.reconcile()
        XCTAssertEqual(fw.releases, n)
    }

    func testReferenceIsNotReleasedWhileTheBlockIsStuck() {
        _ = engine.start(seconds: 60, ownerUID: 501)
        fw.failClear = true
        let releases = fw.releases
        clock += 61
        engine.reconcile(); engine.reconcile()
        XCTAssertEqual(fw.releases, releases); XCTAssertTrue(fw.held)
    }

    func testUnverifiedIsNotReportedAsEnforced() {
        fw.verdict = .unverified("another tool owns the main ruleset")
        let s = engine.start(seconds: 600, ownerUID: 501)
        XCTAssertTrue(s.active); XCTAssertFalse(s.enforced)
        XCTAssertEqual(s.unverified, "another tool owns the main ruleset")
        fw.verdict = nil
        XCTAssertTrue(engine.reconcile().enforced); XCTAssertNil(engine.reconcile().unverified)
    }

    func testEscapeHatch() {
        _ = engine.start(seconds: 3000, ownerUID: 501)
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
        _ = engine.start(seconds: 3000, ownerUID: 501)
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

/// The service boundary: what a client can send, and who it is.
final class ServiceTests: XCTestCase {
    var fw = FakeFirewall(), store = FakeStore(), clock = 1_000_000.0
    lazy var engine = SessionEngine(firewall: fw, store: store, now: { self.clock })
    lazy var service = HelperService(engine: engine, maintenance: { false })
    let ray = Caller(uid: 501, consoleUID: 501)

    func testBadDurationsAreRefusedWithoutCrashing() {
        for bad in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude, -1, 0, 4.9, 1e300, GQ.maxSessionSeconds + 1, -.greatestFiniteMagnitude] {
            let s = service.start(seconds: bad, caller: ray)
            XCTAssertNotNil(s.error, "\(bad)"); XCTAssertFalse(s.active); XCTAssertFalse(fw.on)
        }
        XCTAssertEqual(store.stored, .none)
        XCTAssertTrue(service.start(seconds: 1500, caller: ray).enforced)
    }

    func testOnlyTheConsoleUserCanStart() {
        for stranger in [Caller(uid: 502, consoleUID: 501), Caller(uid: 501, consoleUID: nil), Caller(uid: 0, consoleUID: 0), Caller(uid: 0, consoleUID: 501)] {
            let s = service.start(seconds: 600, caller: stranger)
            XCTAssertNotNil(s.error); XCTAssertFalse(s.active)
        }
        XCTAssertEqual(service.start(seconds: 600, caller: ray).session?.ownerUID, 501)
    }

    func testEscapeHatchBelongsToTheOwner() {
        _ = service.start(seconds: 3000, caller: ray)
        // Fast user switching: someone else is at the screen now, running the genuine app.
        let other = Caller(uid: 502, consoleUID: 502)
        XCTAssertNotNil(service.requestEarlyEnd(phrase: GQ.earlyEndPhrase, caller: other).error)
        XCTAssertNil(service.status().session?.earlyUnlockAt)
        XCTAssertNotNil(service.requestEarlyEnd(phrase: GQ.earlyEndPhrase, caller: ray).session?.earlyUnlockAt)
        XCTAssertNotNil(service.cancelEarlyEnd(caller: other).session?.earlyUnlockAt, "a stranger cannot cancel the owner's wait")
        clock += 61
        XCTAssertTrue(service.confirmEarlyEnd(caller: other).active, "nor walk through the door the owner opened")
        XCTAssertTrue(service.confirmEarlyEnd(caller: Caller(uid: 501, consoleUID: 502)).active, "nor can the owner from the background")
        XCTAssertFalse(service.confirmEarlyEnd(caller: ray).active)
    }

    func testOversizedPhraseIsRefused() {
        _ = service.start(seconds: 3000, caller: ray)
        XCTAssertNotNil(service.requestEarlyEnd(phrase: String(repeating: "a", count: 1_000_000), caller: ray).error)
    }

    func testStatusFromAnOlderHelperStillDecodes() throws {
        let v1 = #"{"helperVersion":1,"now":10,"enforced":false}"#
        let status = try JSONDecoder().decode(HelperStatus.self, from: Data(v1.utf8))
        XCTAssertEqual(status.helperVersion, 1); XCTAssertFalse(status.cleanupPending); XCTAssertNil(status.session)
        let round = try JSONDecoder().decode(HelperStatus.self, from: JSONEncoder().encode(service.start(seconds: 600, caller: ray)))
        XCTAssertEqual(round.session?.ownerUID, 501); XCTAssertTrue(round.enforced)
    }

    func testNoStartDuringInstallOrUninstall() {
        var busy = true
        let guarded = HelperService(engine: engine, maintenance: { busy })
        let s = guarded.start(seconds: 600, caller: ray)
        XCTAssertNotNil(s.error); XCTAssertFalse(s.active); XCTAssertEqual(store.stored, .none)
        busy = false
        XCTAssertTrue(guarded.start(seconds: 600, caller: ray).active)
    }

    func testStatusNeedsNoIdentity() {
        _ = service.start(seconds: 3000, caller: ray)
        XCTAssertTrue(service.status().active)
    }
}

/// Reading the live pf configuration. Texts are in the form pfctl prints.
final class PFJudgeTests: XCTestCase {
    let rules = """
    pass quick inet6 proto ipv6-icmp all icmp6-type routersol no state
    pass out quick inet proto udp from any port = 68 to any port = 67 no state
    pass quick on lo0 all no state
    block return out quick all
    block drop in quick all
    """
    let main = """
    scrub-anchor "com.apple/*" all fragment reassemble
    anchor "com.apple/*" all
    """
    let info = "Status: Enabled for 0 days 00:01:02           Debug: Urgent\n\nState Table                          Total             Rate\n  current entries                        0\n"
    let siblings = "  com.apple/000.goquiet\n  com.apple/200.AirDrop\n  com.apple/250.ApplicationFirewall\n"

    let interfaces = "en0\nlo0 (skip)\nutun3\n"

    func judge(expected: String?? = .none, anchor: String?? = .none, main: String?? = .none, info: String?? = .none,
               siblings: String?? = .none, interfaces: String?? = .none) -> Enforcement {
        PFRules.judge(expected: expected ?? rules, anchor: anchor ?? rules, main: main ?? self.main, info: info ?? self.info,
                      siblings: siblings ?? self.siblings, interfaces: interfaces ?? self.interfaces)
    }
    func isUnverified(_ e: Enforcement) -> Bool { if case .unverified = e { return true }; return false }

    func testAllGood() { XCTAssertEqual(judge(), .enforced) }

    func testSpacingDoesNotMatterButOrderDoes() {
        let spaced = rules.split(separator: "\n").map { "  " + $0.replacingOccurrences(of: " ", with: "  ") }.joined(separator: "\n")
        XCTAssertEqual(judge(anchor: spaced), .enforced)
        // Reversed, the quick blocks come first and would also cut loopback and DHCP. Not what we wrote.
        let reversed = rules.split(separator: "\n").reversed().joined(separator: "\n")
        XCTAssertTrue(isUnverified(judge(anchor: reversed)))
    }

    func testOff() {
        XCTAssertEqual(judge(anchor: .some(nil)), .off, "pfctl failed")
        XCTAssertEqual(judge(anchor: ""), .off)
        XCTAssertEqual(judge(anchor: "block drop in quick all"), .off, "one direction is not a block")
        XCTAssertEqual(judge(anchor: "block return out quick all"), .off)
        XCTAssertEqual(judge(anchor: "block return out quick inet from any to 10.0.0.1\nblock drop in quick all"), .off, "a partial rule that merely contains the word block")
        XCTAssertEqual(judge(info: "Status: Disabled for 0 days 00:00:10"), .off)
    }

    func testUnverified() {
        XCTAssertTrue(isUnverified(judge(anchor: "pass quick all\n" + rules)), "an extra rule ahead of the block")
        XCTAssertTrue(isUnverified(judge(expected: .some(nil))))
        XCTAssertTrue(isUnverified(judge(info: .some(nil))))
        XCTAssertTrue(isUnverified(judge(main: .some(nil))))
        XCTAssertTrue(isUnverified(judge(main: "block drop all\npass out all keep state")), "main ruleset replaced, our anchor is not evaluated")
        XCTAssertTrue(isUnverified(judge(main: "anchor \"com.apple/*\" inet proto tcp from any to any port = 80")), "conditional parent anchor")
        XCTAssertTrue(isUnverified(judge(main: "pass out quick all keep state\n" + main)), "an earlier quick pass wins")
        XCTAssertTrue(isUnverified(judge(siblings: "  com.apple/000.aaa\n  com.apple/000.goquiet\n")), "an anchor evaluated first")
        XCTAssertTrue(isUnverified(judge(siblings: .some(nil))))
        XCTAssertTrue(isUnverified(judge(main: "anchor \"vpn\" all\n" + main)), "an earlier anchor we have not read")
        XCTAssertTrue(isUnverified(judge(interfaces: "en0 (skip)\nlo0\n")), "pf told to skip a real interface")
        XCTAssertTrue(isUnverified(judge(interfaces: .some(nil))))
    }

    func testRuleFileMatchesWhatTheTestsAssume() {
        XCTAssertTrue(PFRules.text.contains("block return out quick all"))
        XCTAssertTrue(PFRules.text.contains("block drop in quick all"))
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
