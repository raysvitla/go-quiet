import Foundation
import GoQuietShared

func log(_ message: String) {
    FileHandle.standardError.write(Data("\(ISO8601DateFormatter().string(from: Date())) goquiet-helper: \(message)\n".utf8))
}

struct PFError: Error, CustomStringConvertible { let description: String }

/// The only code that runs pfctl. Every call checks the exit status; nothing is assumed to have worked.
final class PFFirewall: Firewall {
    private let rulesPath = GQ.stateDir + "/rules.pf"
    /// Rules were newly loaded and connections that already had pf state have not been dropped yet.
    private var statesPending = false
    private var lastLogged = ""

    private struct Result { let code: Int32; let out: String; let err: String; var ok: Bool { code == 0 } }

    private func pfctl(_ args: [String]) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/pfctl")
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { return Result(code: -1, out: "", err: "\(error)") }
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(code: p.terminationStatus, out: String(decoding: o, as: UTF8.self), err: String(decoding: e, as: UTF8.self))
    }

    private func note(_ message: String) {
        if message != lastLogged { lastLogged = message; log(message) }   // a failing tick must not fill the log
    }

    private func writeRules() throws {
        try FileManager.default.createDirectory(atPath: GQ.stateDir, withIntermediateDirectories: true)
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

    func enforcement() -> Enforcement {
        func out(_ r: Result) -> String? { r.ok ? r.out : nil }
        let verdict = PFRules.judge(
            expected: expectedRules(),
            anchor: out(loadedRules(GQ.pfAnchor)),
            main: out(pfctl(["-sr"])),
            info: out(pfctl(["-s", "info"])),
            siblings: out(pfctl(["-a", GQ.pfParentAnchor, "-s", "Anchors"])))
        if verdict == .enforced, statesPending {
            return .unverified("connections that were already open could not be dropped")
        }
        return verdict
    }

    func apply() throws {
        try writeRules()
        let before = loadedRules(GQ.pfAnchor)
        let alreadyLoaded = before.ok && expectedRules().map { PFRules.ruleSet($0) == PFRules.ruleSet(before.out) } == true
        if !alreadyLoaded {
            let load = pfctl(["-a", GQ.pfAnchor, "-f", rulesPath])
            guard load.ok else { throw PFError(description: "pfctl could not load the rules: \(load.err)") }
            statesPending = true
            note("block rules loaded")
        }
        try holdEnableReference()
        if statesPending { try dropExistingStates() }
    }

    /// pf is reference counted on macOS. We hold exactly one reference, recorded in the
    /// token file, so we never switch off a firewall somebody else enabled, nor they ours.
    private func holdEnableReference() throws {
        let stored = (try? String(contentsOfFile: GQ.pfTokenPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let stored, !stored.isEmpty, pfEnabled, tokenIsLive(stored) != false { return }
        // No token, pf is off, or pf no longer knows our token: the old one is worthless.
        try? FileManager.default.removeItem(atPath: GQ.pfTokenPath)
        let on = pfctl(["-E"])
        guard on.ok, let token = (on.out + "\n" + on.err).split(separator: "\n").first(where: { $0.hasPrefix("Token") })?
            .split(separator: ":").last?.trimmingCharacters(in: .whitespaces), !token.isEmpty else {
            throw PFError(description: "pfctl could not enable pf: \(on.err)")
        }
        do { try token.write(toFile: GQ.pfTokenPath, atomically: true, encoding: .utf8) }
        catch {
            _ = pfctl(["-X", token])     // a reference we cannot record is one we could never release
            throw PFError(description: "could not record the pf enable token: \(error)")
        }
        note("pf enable reference taken")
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

    /// True only when every Go Quiet anchor was read back and found empty.
    func clear() -> Bool {
        statesPending = false
        for anchor in [GQ.pfAnchor] + GQ.pfLegacyAnchors {
            let flush = pfctl(["-a", anchor, "-F", "all"])
            let after = loadedRules(anchor)
            let empty = (after.ok && PFRules.ruleSet(after.out).isEmpty)
                || (after.err.contains("does not exist") && PFRules.ruleSet(after.out).isEmpty)
            guard empty else {
                note("could not clear anchor \(anchor): \(flush.err) \(after.err)")
                return false
            }
        }
        releaseEnableReference()
        note("block cleared, verified")
        return true
    }

    /// Only after the rules are confirmed gone. The token file stays until pf has let go of it.
    private func releaseEnableReference() {
        guard let token = (try? String(contentsOfFile: GQ.pfTokenPath, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else { return }
        let release = pfctl(["-X", token])
        if release.ok || tokenIsLive(token) == false {
            try? FileManager.default.removeItem(atPath: GQ.pfTokenPath)
        } else {
            log("could not release pf enable token \(token), keeping it for the next attempt: \(release.err)")
        }
    }

    /// For the command line: try a few times, then say what really happened.
    func clearWithRetries(_ attempts: Int = 5) -> Bool {
        for i in 0..<attempts {
            if clear() { return true }
            if i < attempts - 1 { usleep(400_000) }
        }
        return false
    }
}
