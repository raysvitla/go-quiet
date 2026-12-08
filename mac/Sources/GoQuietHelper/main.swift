import Foundation
import Security
import SystemConfiguration
import GoQuietShared

// Go Quiet helper. Runs as root from launchd. It is the only part that touches pf,
// and it does one thing: keep pf in line with the stored end time.

struct ClientConfig: Codable {
    /// Code signing requirement a process must meet to talk to the helper. Fixed at install, by root.
    var requirement: String

    static func load() -> ClientConfig? {
        guard let data = FileManager.default.contents(atPath: GQ.clientConfigPath),
              let config = try? JSONDecoder().decode(ClientConfig.self, from: data), isValid(config.requirement) else { return nil }
        return config
    }
    static func isValid(_ requirement: String) -> Bool {
        var parsed: SecRequirement?
        return !requirement.isEmpty && SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess
    }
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
    private let engine = SessionEngine(firewall: PFFirewall(), store: FileStateStore())
    private lazy var service = HelperService(engine: engine)
    /// Everything that reads or changes the session goes through this one queue.
    private let queue = DispatchQueue(label: "goquiet.engine")
    private var timer: DispatchSourceTimer?
    private let config = ClientConfig.load()

    func run() -> Never {
        queue.sync { _ = engine.reconcile() }
        // The tick is what ends a session, re-applies rules after a reboot or a Wi-Fi change,
        // retries a cleanup that failed, and notices a state file removed by the recovery command.
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(200))
        t.setEventHandler { [engine] in engine.reconcile() }
        t.resume()
        timer = t

        if config == nil { log("no valid client requirement in \(GQ.clientConfigPath): refusing all clients. Sessions still end on time.") }
        let listener = NSXPCListener(machServiceName: GQ.helperLabel)
        listener.delegate = self
        listener.resume()
        log("running, version \(GQ.helperVersion)")
        dispatchMain()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard let config else { return false }
        // The system checks every message of this connection against the requirement (audit token based).
        c.setCodeSigningRequirement(config.requirement)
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

    static let rootFile: [FileAttributeKey: Any] = [.ownerAccountID: 0, .groupOwnerAccountID: 0, .posixPermissions: 0o644]

    /// Installs this very executable. It must already be a root-owned copy: the app stages
    /// and hash-checks it before running it, so nothing user-writable is trusted here.
    static func install(requirement: String) throws {
        let fm = FileManager.default
        guard ClientConfig.isValid(requirement) else { throw PFError(description: "the client requirement is not valid") }
        guard let me = Bundle.main.executablePath else { throw PFError(description: "cannot find my own executable") }
        let attrs = try fm.attributesOfItem(atPath: me)
        guard (attrs[.ownerAccountID] as? NSNumber)?.intValue == 0,
              ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o022 == 0 else {
            throw PFError(description: "refusing to install from a copy that is not owned by root")
        }
        let dir: [FileAttributeKey: Any] = [.ownerAccountID: 0, .groupOwnerAccountID: 0, .posixPermissions: 0o755]
        try fm.createDirectory(atPath: "/Library/PrivilegedHelperTools", withIntermediateDirectories: true, attributes: dir)
        try fm.createDirectory(atPath: GQ.stateDir, withIntermediateDirectories: true, attributes: dir)
        try fm.setAttributes(dir, ofItemAtPath: GQ.stateDir)

        launchctl(["bootout", "system/\(GQ.helperLabel)"])     // a running session survives: its state file stays

        let staged = GQ.helperPath + ".new"
        try? fm.removeItem(atPath: staged)
        try fm.copyItem(atPath: me, toPath: staged)
        try fm.setAttributes(dir, ofItemAtPath: staged)
        guard rename(staged, GQ.helperPath) == 0 else { throw PFError(description: "could not put the helper in place") }

        try JSONEncoder().encode(ClientConfig(requirement: requirement)).write(to: URL(fileURLWithPath: GQ.clientConfigPath), options: .atomic)
        try fm.setAttributes(rootFile, ofItemAtPath: GQ.clientConfigPath)

        let plist: [String: Any] = [
            "Label": GQ.helperLabel,
            "ProgramArguments": [GQ.helperPath],
            "MachServices": [GQ.helperLabel: true],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardErrorPath": GQ.logPath,
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: GQ.daemonPlistPath), options: .atomic)
        try fm.setAttributes(rootFile, ofItemAtPath: GQ.daemonPlistPath)

        for _ in 0..<12 {       // bootout is not instant
            if launchctl(["bootstrap", "system", GQ.daemonPlistPath]) == 0 { return }
            usleep(500_000)
        }
        throw PFError(description: "launchd refused to load \(GQ.daemonPlistPath)")
    }

    /// Ends any session. Reports what pf really looks like afterwards.
    static func panic() -> Bool {
        FileStateStore().delete()      // first, so the daemon stops putting the rules back
        guard !FileManager.default.fileExists(atPath: GQ.statePath) else {
            print("FAILED: could not delete \(GQ.statePath)"); return false
        }
        guard PFFirewall().clearWithRetries() else {
            print("FAILED: the session is cancelled, but the block rules are still loaded in pf.")
            print("Try again, or reboot: pf rules do not survive a restart and nothing will put them back.")
            return false
        }
        print("Go Quiet: session cancelled, block rules verified gone.")
        return true
    }

    /// Removes the helper, but only once the block is verifiably gone. Until then the
    /// daemon (which keeps retrying) and this binary (the recovery tool) stay.
    static func uninstall() -> Bool {
        guard panic() else {
            print("Nothing was uninstalled, so the helper can keep trying and you keep the recovery command.")
            return false
        }
        let fm = FileManager.default
        launchctl(["bootout", "system/\(GQ.helperLabel)"])
        var ok = true
        for path in [GQ.daemonPlistPath, GQ.stateDir, GQ.logPath, GQ.helperPath] where fm.fileExists(atPath: path) {
            do { try fm.removeItem(atPath: path) } catch { ok = false; print("FAILED to remove \(path): \(error.localizedDescription)") }
        }
        print(ok ? "Go Quiet helper removed." : "Go Quiet helper only partly removed, see above.")
        return ok
    }
}

func requireRoot() {
    guard getuid() == 0 else { print("run with sudo"); exit(1) }
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "--version":
    print(GQ.helperVersion)
case "--panic":
    requireRoot(); exit(Admin.panic() ? 0 : 1)
case "--uninstall":
    requireRoot(); exit(Admin.uninstall() ? 0 : 1)
case "--install" where args.count == 2:
    requireRoot()
    do { try Admin.install(requirement: args[1]); print("Go Quiet helper installed.") }
    catch { FileHandle.standardError.write(Data("Go Quiet helper not installed: \(error)\n".utf8)); exit(1) }
case nil:
    guard getuid() == 0 else { print("the helper runs as root from launchd; see the README"); exit(1) }
    Daemon().run()
default:
    print("usage: \(GQ.helperLabel) [--version | --panic | --uninstall | --install <client requirement>]")
    exit(64)
}
