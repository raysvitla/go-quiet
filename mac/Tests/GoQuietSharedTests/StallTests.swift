import XCTest
@testable import GoQuietShared

/// A pfctl that hangs must not be able to keep the Mac offline.
final class StallTests: XCTestCase {
    func elapsed(_ work: () -> Void) -> TimeInterval { let t = Date(); work(); return Date().timeIntervalSince(t) }

    func testStalledChildIsTerminatedAndReaped() {
        var r: Subprocess.Result!
        let took = elapsed { r = Subprocess.run("/bin/sh", ["-c", "exec /bin/sleep 60"], timeout: 0.5) }
        XCTAssertTrue(r.timedOut); XCTAssertFalse(r.ok); XCTAssertLessThan(took, 3)
        XCTAssertEqual(kill(r.pid, 0), -1, "the child is gone and reaped")
    }

    func testChildThatIgnoresSIGTERMIsKilled() {
        var r: Subprocess.Result!
        let took = elapsed { r = Subprocess.run("/bin/sh", ["-c", "trap '' TERM; exec /bin/sleep 60"], timeout: 0.5) }
        XCTAssertTrue(r.timedOut); XCTAssertLessThan(took, 5)
        XCTAssertEqual(kill(r.pid, 0), -1)
    }

    func testChildWhoseOrphanKeepsThePipesOpenDoesNotHoldUsEither() {
        // The shell dies, its background child lives on holding stdout and stderr.
        let took = elapsed { _ = Subprocess.run("/bin/sh", ["-c", "/bin/sleep 8 & wait"], timeout: 0.5) }
        XCTAssertLessThan(took, 6)
    }

    func testBothPipesAreDrainedTogether() {
        // 300 kB on stderr first, then on stdout. Reading one pipe to its end before the other would deadlock here.
        let r = Subprocess.run("/bin/sh", ["-c", "head -c 300000 /dev/zero >&2; head -c 300000 /dev/zero"], timeout: 10)
        XCTAssertTrue(r.ok); XCTAssertEqual(r.out.utf8.count, 300_000); XCTAssertEqual(r.err.utf8.count, 300_000)
    }

    func testOrdinaryResultsStillComeThrough() {
        let r = Subprocess.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"], timeout: 5)
        XCTAssertEqual(r.code, 3); XCTAssertEqual(r.out, "out\n"); XCTAssertEqual(r.err, "err\n"); XCTAssertFalse(r.timedOut)
        XCTAssertFalse(Subprocess.run("/nonexistent/pfctl", [], timeout: 1).ok)
    }

    // MARK: the real PFFirewall and engine against a fake pfctl

    var dir = ""
    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "goquiet-fakepf-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // A stand-in for /sbin/pfctl that keeps "pf" in files next to itself. If the file
        // `stall` exists, the next anchor flush hangs (once) instead of removing the rules.
        let fake = #"""
        #!/bin/sh
        D="$(dirname "$0")"
        case "$*" in
          "-n -v -f "*) cat "$D/normalized" ;;
          "-a com.apple/000.goquiet -f "*) cp "$D/normalized" "$D/loaded" ;;
          "-a com.apple/000.goquiet -sr") [ -f "$D/loaded" ] && cat "$D/loaded"; exit 0 ;;
          "-a com.apple/000.goquiet -F all")
            if [ -f "$D/stall" ]; then
              mode="$(cat "$D/stall")"; rm -f "$D/stall"
              [ "$mode" = kill ] && trap '' TERM
              exec /bin/sleep 60
            fi
            rm -f "$D/loaded" ;;
          "-a com.apple/goquiet -sr"|"-a com.apple/goquiet -F all") exit 0 ;;
          "-E") touch "$D/token-live"; echo "Token : 4242" >&2 ;;
          "-X 4242") rm -f "$D/token-live" ;;
          "-s References") [ -f "$D/token-live" ] && echo "1 helper 4242"; exit 0 ;;
          "-s info") echo "Status: Enabled for 0 days 00:00:01"; echo "  current entries                        0" ;;
          "-sr") echo 'scrub-anchor "com.apple/*" all fragment reassemble'; echo 'anchor "com.apple/*" all' ;;
          "-a com.apple -s Anchors") echo "  com.apple/000.goquiet" ;;
          "-s Interfaces -v") echo "en0"; echo "lo0 (skip)" ;;
          *) echo "fake pfctl: unexpected: $*" >&2; exit 1 ;;
        esac
        """#
        try fake.split(separator: "\n").map { $0.drop(while: { $0 == " " }) }.joined(separator: "\n")
            .write(toFile: dir + "/pfctl", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/pfctl")
        try "pass quick on lo0 all no state\nblock return out quick all\nblock drop in quick all\n"
            .write(toFile: dir + "/normalized", atomically: true, encoding: .utf8)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: dir + "/" + name) }

    func testExpiryStillClearsTheBlockWhenPfctlStalls() throws {
        for mode in ["term", "kill"] {
            var clock = 1_000_000.0
            var logged: [String] = []
            let firewall = PFFirewall(pfctlPath: dir + "/pfctl", timeout: 1, stateDir: dir,
                                      statesPendingPath: dir + "/states-pending", tokenPath: dir + "/token", log: { logged.append($0) })
            let engine = SessionEngine(firewall: firewall, store: FakeStore(), now: { clock })

            var s = engine.start(seconds: 60, ownerUID: 501)
            XCTAssertTrue(s.enforced, "the fake pf works: \(s.error ?? s.unverified ?? "")")
            XCTAssertTrue(exists("loaded")); XCTAssertTrue(exists("token-live"))

            // The session ends. The pfctl call that should remove the rules hangs.
            try mode.write(toFile: dir + "/stall", atomically: true, encoding: .utf8)
            clock += 61
            let took = elapsed { s = engine.reconcile() }
            XCTAssertLessThan(took, 8, "the expiry queue got its thread back (\(mode))")
            XCTAssertFalse(s.active); XCTAssertTrue(s.cleanupPending, "and says the truth: still blocked")
            XCTAssertTrue(exists("loaded")); XCTAssertTrue(exists("token-live"), "pf is not handed back while rules remain")
            XCTAssertTrue(logged.contains { $0.contains("timed out") })

            // Next tick: the retry goes through.
            s = engine.reconcile()
            XCTAssertFalse(s.cleanupPending); XCTAssertNil(s.error)
            XCTAssertFalse(exists("loaded"), "block cleared (\(mode))"); XCTAssertFalse(exists("token-live"))
        }
    }
}
