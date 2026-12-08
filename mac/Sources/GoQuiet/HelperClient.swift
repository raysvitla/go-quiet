import Foundation
import AppKit
import CryptoKit
import Security
import GoQuietShared

/// Talks to the root helper over XPC. `nil` means the helper is not there.
final class HelperClient: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    private func current() -> NSXPCConnection {
        lock.lock(); defer { lock.unlock() }
        if let c = connection { return c }
        let c = NSXPCConnection(machServiceName: GQ.helperLabel, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: GoQuietHelperXPC.self)
        c.invalidationHandler = { [weak self] in self?.drop() }
        c.interruptionHandler = { [weak self] in self?.drop() }
        c.resume()
        connection = c
        return c
    }

    private func drop() {
        lock.lock(); let c = connection; connection = nil; lock.unlock()
        c?.invalidate()
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<HelperStatus?, Never>?
        init(_ c: CheckedContinuation<HelperStatus?, Never>) { continuation = c }
        func resume(_ value: HelperStatus?) {
            lock.lock(); let c = continuation; continuation = nil; lock.unlock()
            c?.resume(returning: value)
        }
    }

    private func call(_ body: @escaping (GoQuietHelperXPC, @escaping (Data) -> Void) -> Void) async -> HelperStatus? {
        await withCheckedContinuation { continuation in
            let once = Once(continuation)
            let proxy = current().remoteObjectProxyWithErrorHandler { _ in once.resume(nil) } as? GoQuietHelperXPC
            guard let proxy else { once.resume(nil); return }
            body(proxy) { data in once.resume(try? JSONDecoder().decode(HelperStatus.self, from: data)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { once.resume(nil) }
        }
    }

    func status() async -> HelperStatus? { await call { $0.status(reply: $1) } }
    func start(seconds: Double) async -> HelperStatus? { await call { $0.start(seconds: seconds, reply: $1) } }
    func requestEarlyEnd(phrase: String) async -> HelperStatus? { await call { $0.requestEarlyEnd(phrase: phrase, reply: $1) } }
    func cancelEarlyEnd() async -> HelperStatus? { await call { $0.cancelEarlyEnd(reply: $1) } }
    func confirmEarlyEnd() async -> HelperStatus? { await call { $0.confirmEarlyEnd(reply: $1) } }
}

enum Installer {
    /// The requirement the helper will hold every client to. A real signing identity gives
    /// one that survives rebuilds; an ad-hoc build can only be pinned to this exact binary.
    static func ownRequirement() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any] else { return nil }
        if let team = info[kSecCodeInfoTeamIdentifier as String] as? String, let id = info[kSecCodeInfoIdentifier as String] as? String,
           team.allSatisfy({ $0.isLetter || $0.isNumber }) {
            return "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
        }
        guard let cdhash = info[kSecCodeInfoUnique as String] as? Data else { return nil }
        return "cdhash H\"\(cdhash.map { String(format: "%02x", $0) }.joined())\""
    }

    /// Installs the helper behind one macOS password prompt.
    ///
    /// Nothing user-writable is run as root. The elevated command is the fixed text below,
    /// made of system tools: it copies the helper into a root-only folder, checks the copy
    /// against the hash sealed into this app's signature at build time, and only then runs it.
    static func install() async -> String? {
        let command: String
        switch rootCommand() {
        case .success(let c): command = c
        case .failure(let refusal): return refusal.message
        }
        let literal = "\"" + command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        let source = "do shell script \(literal) with prompt \"Go Quiet needs to install its helper, the part that switches the internet off.\" with administrator privileges"
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var error: NSDictionary?
                NSAppleScript(source: source)?.executeAndReturnError(&error)
                if let error {
                    let cancelled = (error[NSAppleScript.errorNumber] as? Int) == -128
                    continuation.resume(returning: cancelled ? "Not installed: the password prompt was cancelled."
                        : (error[NSAppleScript.errorMessage] as? String ?? "The helper could not be installed."))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    struct Refusal: Error { let message: String }

    /// The exact text that runs as root. `Go Quiet --print-install-command` prints it.
    static func rootCommand() -> Result<String, Refusal> {
        guard let helper = Bundle.main.path(forAuxiliaryExecutable: "GoQuietHelper"),
              let pinned = Bundle.main.object(forInfoDictionaryKey: "GQHelperSHA256") as? String,
              pinned.count == 64, pinned.allSatisfy({ $0.isHexDigit }) else {
            return .failure(Refusal(message: "This build has no pinned helper inside. Rebuild with mac/scripts/build.sh."))
        }
        guard let data = FileManager.default.contents(atPath: helper),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == pinned.lowercased() else {
            return .failure(Refusal(message: "The helper inside this app is not the one it was built with. Rebuild with mac/scripts/build.sh."))
        }
        guard let requirement = ownRequirement() else {
            return .failure(Refusal(message: "This app's code signature is not valid, so the helper could not be told whom to trust. Rebuild with mac/scripts/build.sh."))
        }
        func sh(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = [
            "set -e", "umask 077",
            "D=$(/usr/bin/mktemp -d /private/var/root/goquiet-install.XXXXXX)",
            "trap '/bin/rm -rf \"$D\"' EXIT",
            "/bin/cp \(sh(helper)) \"$D/helper\"",
            "H=$(/usr/bin/shasum -a 256 \"$D/helper\" | /usr/bin/cut -d' ' -f1)",
            "[ \"$H\" = \(sh(pinned.lowercased())) ] || { echo 'The helper changed after the app checked it. Nothing was installed.' >&2; exit 1; }",
            "/bin/chmod 755 \"$D/helper\"",
            "\"$D/helper\" --install \(sh(requirement))",
        ].joined(separator: "; ")
        return .success(command)
    }
}
