import Foundation

/// What is stored on disk while a session runs. Times are Unix seconds.
public struct SessionState: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var id: String
    public var startedAt: Double
    public var endsAt: Double
    /// Set when the escape hatch was opened: the moment the early end becomes allowed.
    public var earlyUnlockAt: Double?

    public init(id: String, startedAt: Double, endsAt: Double, earlyUnlockAt: Double? = nil) {
        self.id = id; self.startedAt = startedAt; self.endsAt = endsAt; self.earlyUnlockAt = earlyUnlockAt
    }

    /// A state is only honoured if it is plainly sane. Anything else is treated
    /// as corrupt and connectivity is restored: fail open, never fail offline.
    public func isValid(now: Double) -> Bool {
        let length = endsAt - startedAt
        guard version == 1, !id.isEmpty else { return false }
        guard length >= 1, length <= GQ.maxSessionSeconds + 60 else { return false }
        guard startedAt <= now + 120 else { return false }   // clock jumped backwards
        return now < endsAt
    }
}

/// The helper's answer to every call.
public struct HelperStatus: Codable, Equatable, Sendable {
    public var helperVersion: Int = GQ.helperVersion
    public var now: Double
    public var session: SessionState?
    /// True when the block rules are really loaded and pf is on.
    public var enforced: Bool = false
    /// Why the last call was refused, or why the block could not be applied.
    public var error: String?

    public init(now: Double, session: SessionState? = nil, enforced: Bool = false, error: String? = nil) {
        self.now = now; self.session = session; self.enforced = enforced; self.error = error
    }
    public var active: Bool { session != nil }
}

@objc public protocol GoQuietHelperXPC {
    /// Every reply is a JSON-encoded `HelperStatus`.
    func status(reply: @escaping (Data) -> Void)
    func start(seconds: Double, reply: @escaping (Data) -> Void)
    func requestEarlyEnd(phrase: String, reply: @escaping (Data) -> Void)
    func cancelEarlyEnd(reply: @escaping (Data) -> Void)
    func confirmEarlyEnd(reply: @escaping (Data) -> Void)
}

public protocol Firewall {
    /// Load the block rules and make sure pf is on. Safe to call repeatedly.
    func apply() throws
    /// Remove the block rules. Must not throw: restoring is best effort, repeated every tick.
    func clear()
    func isEnforced() -> Bool
}

public enum StoredState: Equatable {
    case none, corrupt, state(SessionState)
}

public protocol StateStore {
    func load() -> StoredState
    func save(_ state: SessionState) throws
    func delete()
}

public struct FileStateStore: StateStore {
    let path: String
    public init(path: String = GQ.statePath) { self.path = path }

    public func load() -> StoredState {
        guard FileManager.default.fileExists(atPath: path) else { return .none }
        guard let data = FileManager.default.contents(atPath: path),
              let state = try? JSONDecoder().decode(SessionState.self, from: data) else { return .corrupt }
        return .state(state)
    }
    public func save(_ state: SessionState) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }
    public func delete() { try? FileManager.default.removeItem(atPath: path) }
}

/// The whole policy of the helper, with no root and no pf in it, so it can be tested.
/// One rule above all: the state file decides. No valid, unexpired state means no block.
public final class SessionEngine {
    private let firewall: Firewall
    private let store: StateStore
    private let now: () -> Double
    /// False until we have cleared the anchor ourselves at least once since the
    /// last time a block may have been loaded (covers a crash or a fresh boot).
    private var knownClear = false
    private var lastApplyError: String?

    public init(firewall: Firewall, store: StateStore, now: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        self.firewall = firewall; self.store = store; self.now = now
    }

    /// Bring pf in line with the stored state. Called at launch and on every tick.
    @discardableResult
    public func reconcile() -> HelperStatus {
        let t = now()
        switch store.load() {
        case .none:
            restore()
        case .corrupt:
            store.delete(); restore()
        case .state(let s) where !s.isValid(now: t):
            store.delete(); restore()
        case .state(var s):
            if let unlock = s.earlyUnlockAt, t > unlock + GQ.earlyEndWindowSeconds {
                s.earlyUnlockAt = nil; try? store.save(s)   // the door closed again
            }
            var enforced = firewall.isEnforced()
            if !enforced {
                knownClear = false
                do { try firewall.apply(); lastApplyError = nil; enforced = firewall.isEnforced() }
                catch { lastApplyError = "\(error)" }
                if !enforced && lastApplyError == nil {
                    lastApplyError = "rules are loaded but another firewall tool has replaced the main pf ruleset"
                }
            }
            return HelperStatus(now: t, session: s, enforced: enforced, error: enforced ? nil : lastApplyError)
        }
        return HelperStatus(now: t)
    }

    private func restore() {
        if !knownClear { firewall.clear(); knownClear = true }
    }

    public func start(seconds: Double) -> HelperStatus {
        var status = reconcile()
        guard status.session == nil else { status.error = "a session is already running"; return status }
        guard seconds.isFinite, seconds >= GQ.minSessionSeconds, seconds <= GQ.maxSessionSeconds else {
            status.error = "duration out of range"; return status
        }
        let t = now()
        // State first, rules second: rules without a state file are cleared on
        // the next tick, a state file without rules is applied on the next tick.
        do { try store.save(SessionState(id: UUID().uuidString, startedAt: t, endsAt: t + seconds)) }
        catch { status.error = "could not store the session: \(error)"; return status }
        return reconcile()
    }

    public func requestEarlyEnd(phrase: String) -> HelperStatus {
        var status = reconcile()
        guard var s = status.session else { return status }
        guard Self.normalise(phrase) == Self.normalise(GQ.earlyEndPhrase) else {
            status.error = "the sentence does not match"; return status
        }
        if s.earlyUnlockAt == nil {
            s.earlyUnlockAt = now() + GQ.earlyEndWaitSeconds
            do { try store.save(s) } catch { status.error = "\(error)"; return status }
        }
        return reconcile()
    }

    public func cancelEarlyEnd() -> HelperStatus {
        let status = reconcile()
        guard var s = status.session, s.earlyUnlockAt != nil else { return status }
        s.earlyUnlockAt = nil
        try? store.save(s)
        return reconcile()
    }

    public func confirmEarlyEnd() -> HelperStatus {
        var status = reconcile()
        guard let s = status.session else { return status }
        guard let unlock = s.earlyUnlockAt else { status.error = "type the sentence first"; return status }
        guard now() >= unlock else { status.error = "the 60 seconds are not over yet"; return status }
        store.delete()
        return reconcile()
    }

    static func normalise(_ s: String) -> String {
        s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }
}
