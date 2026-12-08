import Foundation

public struct PFError: Error, CustomStringConvertible {
    public let description: String
    public init(description: String) { self.description = description }
}

/// The only code that runs pfctl. Every call has a deadline and checks the exit status;
/// nothing is assumed to have worked, and nothing is allowed to hang.
public final class PFFirewall: Firewall {
    /// Longest any single pfctl call may take before it is killed.
    public static let defaultTimeout: TimeInterval = 10

    private let pfctlPath: String
    private let timeout: TimeInterval
    private let rulesPath: String
    private let statesPendingPath: String
    private let tokenPath: String
    private let log: (String) -> Void

    /// The defaults are the real thing. Tests pass a fake pfctl and a scratch folder.
    public init(pfctlPath: String = "/sbin/pfctl", timeout: TimeInterval = PFFirewall.defaultTimeout,
                stateDir: String = GQ.stateDir, statesPendingPath: String = GQ.statesPendingPath,
                tokenPath: String = GQ.pfTokenPath, log: @escaping (String) -> Void = { _ in }) {
        self.pfctlPath = pfctlPath; self.timeout = timeout
        self.rulesPath = stateDir + "/rules.pf"
        self.statesPendingPath = statesPendingPath; self.tokenPath = tokenPath; self.log = log
    }

    /// Rules are (about to be) loaded and connections that already had pf state are not confirmed
    /// dropped yet. Kept on disk, so a daemon restart in between cannot forget it.
    private var statesPending: Bool {
        get { FileManager.default.fileExists(atPath: statesPendingPath) }
        set {
            if newValue { FileManager.default.createFile(atPath: statesPendingPath, contents: nil) }
            else { try? FileManager.default.removeItem(atPath: statesPendingPath) }
        }
    }
    private var lastLogged = ""

    private typealias Result = Subprocess.Result

    private func pfctl(_ args: [String]) -> Result {
        let result = Subprocess.run(pfctlPath, args, timeout: timeout)
        if result.timedOut { note("pfctl \(args.joined(separator: " ")) timed out after \(Int(timeout)) s and was killed") }
        return result
    }

    private func note(_ message: String) {
        if message != lastLogged { lastLogged = message; log(message) }   // a failing tick must not fill the log
    }

    private func writeRules() throws {
        try FileManager.default.createDirectory(atPath: (rulesPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if (try? String(contentsOfFile: rulesPath, encoding: .utf8)) != PFRules.text {
            try PFRules.text.write(toFile: rulesPath, atomically: true, encoding: .utf8)
        }
    }

    /// Our rules as pfctl itself prints them, so they can be compared with what is loaded.
    private func expectedRules() -> String? {
        guard (try? writeRules()) != nil else { return nil }
        let r = pfctl(["-n", "-v", "-f", rulesPath])
        return r.ok ? r.out : nil
    }

    private func loadedRules(_ anchor: String) -> Result { pfctl(["-a", anchor, "-sr"]) }

    private var pfEnabled: Bool {
        let info = pfctl(["-s", "info"])
        return info.ok && info.out.split(separator: "\n").contains { $0.hasPrefix("Status: Enabled") }
    }

    public func enforcement() -> Enforcement {
        func out(_ r: Result) -> String? { r.ok ? r.out : nil }
        let verdict = PFRules.judge(
            expected: expectedRules(),
            anchor: out(loadedRules(GQ.pfAnchor)),
            main: out(pfctl(["-sr"])),
            info: out(pfctl(["-s", "info"])),
            siblings: out(pfctl(["-a", GQ.pfParentAnchor, "-s", "Anchors"])),
            interfaces: out(pfctl(["-s", "Interfaces", "-v"])))
        guard verdict == .enforced else { return verdict }
        if statesPending { return .unverified("connections that were already open could not be dropped") }
        // Not `enforced` until we hold our own reference: otherwise whoever enabled pf could switch it off under us.
        if storedToken.map({ tokenIsLive($0) != false }) != true { return .unverified("Go Quiet does not hold its own pf enable reference") }
        return .enforced
    }

    public func apply() throws {
        try writeRules()
        let before = loadedRules(GQ.pfAnchor)
        let alreadyLoaded = before.ok && expectedRules().map { PFRules.ruleList($0) == PFRules.ruleList(before.out) } == true
        if !alreadyLoaded {
            statesPending = true        // on disk before the rules go in
            guard statesPending else { throw PFError(description: "could not record the pending connection cleanup") }
            let load = pfctl(["-a", GQ.pfAnchor, "-f", rulesPath])
            guard load.ok else { throw PFError(description: "pfctl could not load the rules: \(load.err)") }
            note("block rules loaded")
        }
        try holdEnableReference()
        if statesPending { try dropExistingStates() }
    }

    /// pf is reference counted on macOS. We hold exactly one reference, recorded in the
    /// token file, so we never switch off a firewall somebody else enabled, nor they ours.
    private func holdEnableReference() throws {
        if let stored = storedToken, pfEnabled, tokenIsLive(stored) != false { return }
        // No token, pf is off, or pf no longer knows our token: the old one is worthless.
        try? FileManager.default.removeItem(atPath: tokenPath)
        let on = pfctl(["-E"])
        guard on.ok, let token = (on.out + "\n" + on.err).split(separator: "\n").first(where: { $0.hasPrefix("Token") })?
            .split(separator: ":").last?.trimmingCharacters(in: .whitespaces), !token.isEmpty else {
            throw PFError(description: "pfctl could not enable pf: \(on.err)")
        }
        do { try token.write(toFile: tokenPath, atomically: true, encoding: .utf8) }
        catch {
            _ = pfctl(["-X", token])     // a reference we cannot record is one we could never release
            throw PFError(description: "could not record the pf enable token: \(error)")
        }
        note("pf enable reference taken")
    }

    private var storedToken: String? {
        let t = (try? String(contentsOfFile: tokenPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return t?.isEmpty == false ? t : nil
    }

    /// nil when pf would not say.
    private func tokenIsLive(_ token: String) -> Bool? {
        let refs = pfctl(["-s", "References"])
        guard refs.ok else { return nil }
        return refs.out.split(whereSeparator: { !$0.isNumber }).contains { $0 == token }
    }

    /// Our rules keep no state, but a connection opened earlier under another tool's
    /// `keep state` rule would bypass them. This pfctl cannot remove state per anchor,
    /// so the whole table goes, and only if there is anything in it.
    private func dropExistingStates() throws {
        let info = pfctl(["-s", "info"])
        let entries = info.out.split(separator: "\n").first { $0.contains("current entries") }?
            .split(separator: " ").compactMap { Int($0) }.first
        if info.ok, entries == 0 { statesPending = false; return }
        let flush = pfctl(["-F", "states"])
        guard flush.ok else { throw PFError(description: "connections that were already open could not be dropped: \(flush.err)") }
        statesPending = false
        note("dropped \(entries.map(String.init) ?? "existing") pf states")
    }

    private func anchorEmpty(_ anchor: String) -> Bool {
        let rules = loadedRules(anchor)
        return PFRules.ruleList(rules.out).isEmpty && (rules.ok || rules.err.contains("does not exist"))
    }

    /// Read-only: is every Go Quiet anchor empty right now?
    public func rulesGone() -> Bool { ([GQ.pfAnchor] + GQ.pfLegacyAnchors).allSatisfy(anchorEmpty) }

    /// True only when every Go Quiet anchor was read back and found empty.
    public func clear() -> Bool {
        for anchor in [GQ.pfAnchor] + GQ.pfLegacyAnchors {
            let flush = pfctl(["-a", anchor, "-F", "all"])
            guard anchorEmpty(anchor) else {
                note("could not clear anchor \(anchor): \(flush.err)")
                return false
            }
        }
        statesPending = false
        note("block cleared, verified")
        return true
    }

    /// True only when pf no longer holds our reference. The token file stays until then.
    public func releaseReference() -> Bool {
        guard let token = storedToken else {
            try? FileManager.default.removeItem(atPath: tokenPath)
            return !FileManager.default.fileExists(atPath: tokenPath)
        }
        let release = pfctl(["-X", token])
        guard release.ok || tokenIsLive(token) == false else {
            note("could not release pf enable token \(token), will retry: \(release.err)")
            return false
        }
        try? FileManager.default.removeItem(atPath: tokenPath)
        note("pf enable reference released")
        return !FileManager.default.fileExists(atPath: tokenPath)
    }

    /// For the command line: try a few times, then say what really happened.
    public func retrying(_ step: () -> Bool) -> Bool {
        let attempts = 5
        for i in 0..<attempts {
            if step() { return true }
            if i < attempts - 1 { usleep(400_000) }
        }
        return false
    }
}
