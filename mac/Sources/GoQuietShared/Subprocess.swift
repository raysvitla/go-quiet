import Foundation

/// Runs a command with a hard deadline. The helper's one queue ends sessions, so no child
/// process may ever hold it: a child that does not finish in time is killed and reaped.
public enum Subprocess {
    public struct Result: Sendable {
        public let code: Int32
        public let out: String
        public let err: String
        public let timedOut: Bool
        public var pid: Int32 = 0
        public var ok: Bool { code == 0 && !timedOut }
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
    }

    public static func run(_ path: String, _ args: [String], timeout: TimeInterval) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe; p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { return Result(code: -1, out: "", err: "\(error)", timedOut: false) }

        // Both pipes are drained at the same time, off this thread, so a child that fills
        // one pipe while we wait on the other cannot wedge us.
        let out = Collector(), err = Collector()
        let readers = DispatchGroup()
        for (pipe, sink) in [(outPipe, out), (errPipe, err)] {
            readers.enter()
            DispatchQueue.global(qos: .utility).async {
                sink.set(pipe.fileHandleForReading.readDataToEndOfFile())
                readers.leave()
            }
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()                                            // SIGTERM, politely
            if exited.wait(timeout: .now() + 1) == .timedOut {
                kill(p.processIdentifier, SIGKILL)                   // then not
                _ = exited.wait(timeout: .now() + 2)
            }
        }
        if !p.isRunning { p.waitUntilExit() }                        // reap: no zombie left behind
        // The pipes normally hit end-of-file when the child dies. If something else still
        // holds them open, stop waiting and close our end.
        if readers.wait(timeout: .now() + 1) == .timedOut {
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            _ = readers.wait(timeout: .now() + 1)
        }
        if timedOut {
            return Result(code: -2, out: out.text, err: "timed out after \(Int(timeout)) s and was killed. " + err.text, timedOut: true, pid: p.processIdentifier)
        }
        return Result(code: p.isRunning ? -3 : p.terminationStatus, out: out.text, err: err.text, timedOut: false, pid: p.processIdentifier)
    }
}
