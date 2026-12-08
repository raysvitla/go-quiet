import Foundation
import SystemConfiguration
import GoQuietShared

// Go Quiet helper. Runs as root from launchd. It is the only part that touches pf,
// and it does one thing: keep pf in line with the stored end time.

func log(_ message: String) {
    FileHandle.standardError.write(Data("\(ISO8601DateFormatter().string(from: Date())) goquiet-helper: \(message)\n".utf8))
}

/// The user logged in at the screen, or nil at the login window.
func consoleUID() -> UInt32? {
    var uid: uid_t = 0
    guard let name = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) as String?, name != "loginwindow", uid != 0 else { return nil }
    return uid
}

/// One per connection. The caller's identity comes from the connection, never from a message.
final class Session: NSObject, GoQuietHelperXPC {
    private let daemon: Daemon
    private let uid: UInt32
    init(daemon: Daemon, uid: UInt32) { self.daemon = daemon; self.uid = uid }

    private var caller: Caller { Caller(uid: uid, consoleUID: consoleUID()) }

    func status(reply: @escaping (Data) -> Void) { daemon.answer(reply) { $0.status() } }
    func start(seconds: Double, reply: @escaping (Data) -> Void) {
        let caller = caller
        daemon.answer(reply) { service in
            let status = service.start(seconds: seconds, caller: caller)
            log("start \(seconds) s from uid \(caller.uid): \(status.session != nil && status.error == nil ? "accepted" : status.error ?? "refused")")
            return status
        }
    }
    func requestEarlyEnd(phrase: String, reply: @escaping (Data) -> Void) {
        let caller = caller
        daemon.answer(reply) { $0.requestEarlyEnd(phrase: phrase, caller: caller) }
    }
    func cancelEarlyEnd(reply: @escaping (Data) -> Void) {
        let caller = caller
        daemon.answer(reply) { $0.cancelEarlyEnd(caller: caller) }
    }
    func confirmEarlyEnd(reply: @escaping (Data) -> Void) {
        let caller = caller
        daemon.answer(reply) { service in
            let status = service.confirmEarlyEnd(caller: caller)
            log("early end from uid \(caller.uid): \(status.session == nil ? "done" : status.error ?? "refused")")
            return status
        }
    }
}

final class Daemon: NSObject, NSXPCListenerDelegate {
    private let engine = SessionEngine(firewall: PFFirewall(log: log), store: FileStateStore())
    private lazy var service = HelperService(engine: engine)
    /// Everything that reads or changes the session goes through this one queue.
    private let queue = DispatchQueue(label: "goquiet.engine")
    private var timer: DispatchSourceTimer?

    func run() -> Never {
        queue.sync { _ = engine.reconcile() }
        // The tick is what ends a session, re-applies rules after a reboot or a Wi-Fi change,
        // retries a cleanup that failed, and notices a state file removed by the recovery command.
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(200))
        t.setEventHandler { [engine] in engine.reconcile() }
        t.resume()
        timer = t

        let listener = NSXPCListener(machServiceName: GQ.helperLabel)
        listener.delegate = self
        listener.resume()
        log("running, version \(GQ.helperVersion)")
        dispatchMain()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        // The system checks every message of this connection against the requirement (audit token based).
        // The requirement is a constant in this binary: one bundle ID, one Developer ID team.
        c.setCodeSigningRequirement(GQ.clientRequirement)
        c.exportedInterface = NSXPCInterface(with: GoQuietHelperXPC.self)
        c.exportedObject = Session(daemon: self, uid: c.effectiveUserIdentifier)
        c.resume()
        return true
    }

    func answer(_ reply: @escaping (Data) -> Void, _ work: @escaping (HelperService) -> HelperStatus) {
        queue.async { [service] in
            reply((try? JSONEncoder().encode(work(service))) ?? Data())
        }
    }
}

// MARK: - commands run by hand, as root

enum Admin {
    @discardableResult
    static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    static var daemonLoaded: Bool { launchctl(["print", "system/\(GQ.helperLabel)"]) == 0 }

    /// Stop the daemon and confirm launchd no longer has it. The exit status of `bootout`
    /// alone proves little (it also fails when nothing was loaded), so we look.
    static func stopDaemon() -> Bool {
        launchctl(["bootout", "system/\(GQ.helperLabel)"])
        for _ in 0..<20 {
            if !daemonLoaded { return true }
            usleep(250_000)
        }
        return false
    }

    static func startDaemon() -> Bool {
        for _ in 0..<12 {       // bootout is not instant
            if launchctl(["bootstrap", "system", GQ.daemonPlistPath]) == 0 || daemonLoaded { return true }
            usleep(500_000)
        }
        return false
    }

    static let fm = FileManager.default
    static let rootFile: [FileAttributeKey: Any] = [.ownerAccountID: 0, .groupOwnerAccountID: 0, .posixPermissions: 0o644]
    static let rootDir: [FileAttributeKey: Any] = [.ownerAccountID: 0, .groupOwnerAccountID: 0, .posixPermissions: 0o755]

    /// Install and uninstall hold this marker. While it is fresh the daemon refuses to start a
    /// session, so nothing can slip in between "no session is running" and "the daemon is stopped".
    static func underMaintenance<T>(_ work: () throws -> T) throws -> T {
        try fm.createDirectory(atPath: GQ.stateDir, withIntermediateDirectories: true, attributes: rootDir)
        guard fm.createFile(atPath: GQ.maintenancePath, contents: nil, attributes: rootFile) else {
            throw PFError(description: "could not take the maintenance lock")
        }
        defer { try? fm.removeItem(atPath: GQ.maintenancePath) }
        usleep(700_000)     // let a start that was already past the check finish and show up
        return try work()
    }

    /// No session on disk and no block rule in pf, read back just now.
    static func quiet(_ firewall: PFFirewall) -> String? {
        if FileStateStore().load() != .none { return "a session is running. Wait for it to end, or end it with --panic." }
        if !firewall.rulesGone() { return "block rules are still loaded in pf. Run --panic first." }
        return nil
    }

    /// Installs this very executable. It must be a root-owned copy carrying the pinned
    /// Developer ID signature: nothing user-writable and nothing unsigned gets installed.
    static func install() throws {
        guard let me = Bundle.main.executablePath else { throw PFError(description: "cannot find my own executable") }
        let attrs = try fm.attributesOfItem(atPath: me)
        guard (attrs[.ownerAccountID] as? NSNumber)?.intValue == 0,
              ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o022 == 0 else {
            throw PFError(description: "refusing to install from a copy that is not owned by root")
        }
        guard CodeIdentity.satisfies(path: me, requirement: GQ.helperRequirement) else {
            throw PFError(description: "refusing to install: this binary is not signed as the Go Quiet helper of team \(GQ.teamID)")
        }
        try fm.createDirectory(atPath: "/Library/PrivilegedHelperTools", withIntermediateDirectories: true, attributes: rootDir)
        let firewall = PFFirewall(log: log)

        try underMaintenance {
            if let reason = quiet(firewall) { throw PFError(description: "not now: \(reason)") }

            // 1. Stage everything that can fail, while the old daemon is still running.
            let newBinary = GQ.helperPath + ".new", newPlist = GQ.daemonPlistPath + ".new"
            let oldBinary = GQ.helperPath + ".old", oldPlist = GQ.daemonPlistPath + ".old"
            for path in [newBinary, newPlist, oldBinary, oldPlist] { try? fm.removeItem(atPath: path) }
            defer { for path in [newBinary, newPlist, oldBinary, oldPlist] { try? fm.removeItem(atPath: path) } }
            try fm.copyItem(atPath: me, toPath: newBinary)
            try fm.setAttributes(rootDir, ofItemAtPath: newBinary)
            let plist: [String: Any] = [
                "Label": GQ.helperLabel,
                "ProgramArguments": [GQ.helperPath],
                "MachServices": [GQ.helperLabel: true],
                "RunAtLoad": true,
                "KeepAlive": true,
                "StandardErrorPath": GQ.logPath,
            ]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: newPlist), options: .atomic)
            try fm.setAttributes(rootFile, ofItemAtPath: newPlist)
            guard CodeIdentity.satisfies(path: newBinary, requirement: GQ.helperRequirement) else {
                throw PFError(description: "the staged helper did not survive the copy intact")
            }

            // 2. Cutover. From here on every failure puts the previous daemon back.
            let hadPrevious = fm.fileExists(atPath: GQ.helperPath) && fm.fileExists(atPath: GQ.daemonPlistPath)
            guard stopDaemon() else { throw PFError(description: "launchd would not stop the running helper; nothing was changed") }
            func rollback(_ why: String) -> PFError {
                if hadPrevious {
                    if fm.fileExists(atPath: oldBinary) { _ = try? fm.replaceItemAt(URL(fileURLWithPath: GQ.helperPath), withItemAt: URL(fileURLWithPath: oldBinary)) }
                    if fm.fileExists(atPath: oldPlist) { _ = try? fm.replaceItemAt(URL(fileURLWithPath: GQ.daemonPlistPath), withItemAt: URL(fileURLWithPath: oldPlist)) }
                    let back = startDaemon()
                    return PFError(description: "\(why). The previous helper was \(back ? "restarted" : "NOT restarted; reboot, or run this install again").")
                }
                return PFError(description: why)
            }
            // The daemon is stopped: look again. An older helper does not know the maintenance lock.
            if let reason = quiet(firewall) { throw rollback("not now: \(reason)") }
            if hadPrevious {
                guard rename(GQ.helperPath, oldBinary) == 0, rename(GQ.daemonPlistPath, oldPlist) == 0 else { throw rollback("could not set the previous helper aside") }
            }
            guard rename(newBinary, GQ.helperPath) == 0, rename(newPlist, GQ.daemonPlistPath) == 0 else { throw rollback("could not put the new helper in place") }
            guard startDaemon() else { throw rollback("launchd refused to load the new helper") }
            try? fm.removeItem(atPath: GQ.stateDir + "/client.json")      // left by helper version 2
        }
    }

    /// Ends any session. Reports what pf really looks like afterwards.
    static func panic() -> Bool {
        FileStateStore().delete()      // first, so the daemon stops putting the rules back
        guard !fm.fileExists(atPath: GQ.statePath) else {
            print("FAILED: could not delete \(GQ.statePath)"); return false
        }
        let firewall = PFFirewall(log: log)
        guard firewall.retrying({ firewall.clear() }) else {
            print("FAILED: the session is cancelled, but the block rules are still loaded in pf.")
            print("Try again, or reboot: pf rules do not survive a restart and nothing will put them back.")
            return false
        }
        print("Go Quiet: session cancelled, block rules verified gone. The network is back.")
        guard firewall.retrying({ firewall.releaseReference() }) else {
            print("FAILED to hand pf back: Go Quiet's enable reference is still held, so pf stays switched on (with no Go Quiet rules).")
            print("This does not block anything. Run this command again to retry.")
            return false
        }
        print("pf enable reference released.")
        return true
    }

    /// Removes the helper, but only once nothing is left for it to do. Until then the daemon
    /// (which keeps retrying) and this binary (the recovery tool) stay where they are.
    static func uninstall() -> Bool {
        let firewall = PFFirewall(log: log)
        do {
            return try underMaintenance {
                if FileStateStore().load() != .none {
                    print("Not uninstalled: a session is running. Wait for it to end, or end it with --panic, then run this again.")
                    return false
                }
                guard firewall.retrying({ firewall.clear() }), firewall.retrying({ firewall.releaseReference() }) else {
                    print("Not uninstalled: pf could not be cleaned up. The helper stays and keeps trying; --panic stays available.")
                    return false
                }
                guard stopDaemon() else {
                    print("Not uninstalled: launchd would not stop the helper. Nothing was removed.")
                    return false
                }
                // The daemon is gone and can no longer react. Look once more before removing the recovery tool.
                guard FileStateStore().load() == .none, firewall.retrying({ firewall.clear() }), firewall.retrying({ firewall.releaseReference() }) else {
                    let back = startDaemon()
                    print("Not uninstalled: something changed while the helper was stopping. The helper was \(back ? "restarted" : "NOT restarted; run --panic") and nothing was removed.")
                    return false
                }
                var ok = true
                for path in [GQ.daemonPlistPath, GQ.logPath, GQ.stateDir, GQ.helperPath] where fm.fileExists(atPath: path) {
                    do { try fm.removeItem(atPath: path) } catch { ok = false; print("FAILED to remove \(path): \(error.localizedDescription)") }
                }
                print(ok ? "Go Quiet helper removed. pf verified clean." : "Go Quiet helper stopped and pf verified clean, but some files remain, see above.")
                return ok
            }
        } catch {
            print("Not uninstalled: \(error)")
            return false
        }
    }
}

func requireRoot() {
    guard getuid() == 0 else { print("run with sudo"); exit(1) }
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "--version":
    print(GQ.helperVersion)
case "--print-requirement" where args.count == 2:
    // Used by the build script to check a fresh build against the pinned identities.
    FileHandle.standardOutput.write(Data((args[1] == "helper" ? GQ.helperRequirement : GQ.clientRequirement).utf8))
case "--panic":
    requireRoot(); exit(Admin.panic() ? 0 : 1)
case "--uninstall":
    requireRoot(); exit(Admin.uninstall() ? 0 : 1)
case "--install":
    requireRoot()
    do { try Admin.install(); print("Go Quiet helper installed.") }
    catch { FileHandle.standardError.write(Data("Go Quiet helper not installed: \(error)\n".utf8)); exit(1) }
case nil:
    guard getuid() == 0 else { print("the helper runs as root from launchd; see the README"); exit(1) }
    Daemon().run()
default:
    print("usage: \(GQ.helperLabel) [--version | --panic | --uninstall | --install]")
    exit(64)
}
