import Foundation
import AppKit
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
    /// Runs the bundled install script as root. macOS shows its own password prompt, once.
    static func install() async -> String? {
        guard let script = Bundle.main.path(forResource: "install-helper", ofType: "sh"),
              let helper = Bundle.main.path(forAuxiliaryExecutable: "GoQuietHelper") else {
            return "This build has no helper inside. Rebuild with mac/scripts/build.sh."
        }
        func literal(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let source = "do shell script \"/bin/bash \" & quoted form of \(literal(script)) & \" \" & quoted form of \(literal(helper)) with prompt \"Go Quiet needs to install its helper, the part that switches the internet off.\" with administrator privileges"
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
}
