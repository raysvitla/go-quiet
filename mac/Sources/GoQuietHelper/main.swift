import Foundation
import GoQuietShared

// Go Quiet helper. Runs as root from launchd. It is the only part that touches pf,
// and it does one thing: keep pf in line with the stored end time.

func log(_ message: String) {
    FileHandle.standardError.write(Data("goquiet-helper: \(message)\n".utf8))
}

struct PFError: Error, CustomStringConvertible { let description: String }

struct PFFirewall: Firewall {
    @discardableResult
    private func pfctl(_ args: [String]) -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/pfctl")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private var anchorHasBlock: Bool { pfctl(["-a", GQ.pfAnchor, "-sr"]).out.contains("block") }

    func isEnforced() -> Bool {
        anchorHasBlock
            && pfctl(["-s", "info"]).out.contains("Status: Enabled")
            && pfctl(["-sr"]).out.contains("com.apple/*")
    }

    func apply() throws {
        let hadRules = anchorHasBlock
        let rules = GQ.stateDir + "/rules.pf"
        try FileManager.default.createDirectory(atPath: GQ.stateDir, withIntermediateDirectories: true)
        try PFRules.text.write(toFile: rules, atomically: true, encoding: .utf8)
        let load = pfctl(["-a", GQ.pfAnchor, "-f", rules])
        guard load.code == 0 else { throw PFError(description: "pfctl could not load the rules: \(load.out)") }

        // pf is reference counted on macOS. Take our own reference so we never
        // switch off a firewall somebody else enabled, and they never switch off ours.
        if !FileManager.default.fileExists(atPath: GQ.pfTokenPath) {
            let on = pfctl(["-E"])
            if let token = on.out.split(separator: "\n").first(where: { $0.hasPrefix("Token") })?
                .split(separator: ":").last?.trimmingCharacters(in: .whitespaces) {
                try? token.write(toFile: GQ.pfTokenPath, atomically: true, encoding: .utf8)
            } else {
                throw PFError(description: "pfctl could not enable pf: \(on.out)")
            }
        }
        // Connections that already have a pf state would slip past the new rules.
        if !hadRules { pfctl(["-F", "states"]) }
        log("block applied")
    }

    func clear() {
        pfctl(["-a", GQ.pfAnchor, "-F", "all"])
        if let token = try? String(contentsOfFile: GQ.pfTokenPath, encoding: .utf8) {
            pfctl(["-X", token.trimmingCharacters(in: .whitespacesAndNewlines)])
            try? FileManager.default.removeItem(atPath: GQ.pfTokenPath)
        }
        try? FileManager.default.removeItem(atPath: GQ.stateDir + "/rules.pf")
        log("block cleared")
    }
}

final class Service: NSObject, NSXPCListenerDelegate, GoQuietHelperXPC {
    private let engine = SessionEngine(firewall: PFFirewall(), store: FileStateStore())
    /// Everything that reads or changes the session goes through this one queue.
    private let queue = DispatchQueue(label: "goquiet.engine")
    private var timer: DispatchSourceTimer?

    func run() -> Never {
        queue.sync { _ = engine.reconcile() }
        // The tick is what ends a session, re-applies rules after a reboot or a
        // Wi-Fi change, and notices a state file removed by the recovery command.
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
        c.exportedInterface = NSXPCInterface(with: GoQuietHelperXPC.self)
        c.exportedObject = self
        c.resume()
        return true
    }

    private func answer(_ reply: @escaping (Data) -> Void, _ work: @escaping (SessionEngine) -> HelperStatus) {
        queue.async { [engine] in
            let status = work(engine)
            reply((try? JSONEncoder().encode(status)) ?? Data())
        }
    }

    func status(reply: @escaping (Data) -> Void) { answer(reply) { $0.reconcile() } }
    func start(seconds: Double, reply: @escaping (Data) -> Void) {
        log("start requested: \(Int(seconds)) s")
        answer(reply) { $0.start(seconds: seconds) }
    }
    func requestEarlyEnd(phrase: String, reply: @escaping (Data) -> Void) { answer(reply) { $0.requestEarlyEnd(phrase: phrase) } }
    func cancelEarlyEnd(reply: @escaping (Data) -> Void) { answer(reply) { $0.cancelEarlyEnd() } }
    func confirmEarlyEnd(reply: @escaping (Data) -> Void) {
        log("early end confirmed")
        answer(reply) { $0.confirmEarlyEnd() }
    }
}

switch CommandLine.arguments.dropFirst().first {
case "--version":
    print(GQ.helperVersion)
case "--panic":
    // Manual recovery: forget the session and take the block down, now.
    guard getuid() == 0 else { print("run with sudo"); exit(1) }
    FileStateStore().delete()
    PFFirewall().clear()
    print("Go Quiet: session cleared, connectivity restored.")
case nil:
    guard getuid() == 0 else { print("the helper runs as root from launchd; see the README"); exit(1) }
    Service().run()
default:
    print("usage: \(GQ.helperLabel) [--version | --panic]")
    exit(64)
}
