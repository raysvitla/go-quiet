import Foundation

/// What is stored on disk while a session runs. Times are Unix seconds.
public struct SessionState: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var id: String
    public var startedAt: Double
    public var endsAt: Double
    /// The user who started it. Only they can open the escape hatch.
    public var ownerUID: UInt32?
    /// Set when the escape hatch was opened: the moment the early end becomes allowed.
    public var earlyUnlockAt: Double?

    public init(id: String, startedAt: Double, endsAt: Double, ownerUID: UInt32? = nil, earlyUnlockAt: Double? = nil) {
        self.id = id; self.startedAt = startedAt; self.endsAt = endsAt
        self.ownerUID = ownerUID; self.earlyUnlockAt = earlyUnlockAt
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
    /// True only when every check on the live pf configuration passed.
    public var enforced: Bool = false
    /// The rules are loaded, but something in pf means we cannot vouch for the block.
    public var unverified: String?
    /// No session, yet the block rules could not be confirmed gone. The helper keeps retrying.
    public var cleanupPending: Bool = false
    /// The rules are gone and the network is back, but pf is still held enabled by Go Quiet's reference. Retried.
    public var referencePending: Bool = false
    /// Why the last call was refused, or why the block could not be applied or removed.
    public var error: String?

    public init(now: Double, session: SessionState? = nil, enforced: Bool = false, unverified: String? = nil,
                cleanupPending: Bool = false, referencePending: Bool = false, error: String? = nil) {
        self.now = now; self.session = session; self.enforced = enforced
        self.unverified = unverified; self.cleanupPending = cleanupPending
        self.referencePending = referencePending; self.error = error
    }
    public var active: Bool { session != nil }

    /// Tolerant of older and newer helpers: an unknown shape must read as
    /// "wrong version", not as "no helper at all".
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        helperVersion = try c.decodeIfPresent(Int.self, forKey: .helperVersion) ?? 0
        now = try c.decodeIfPresent(Double.self, forKey: .now) ?? Date().timeIntervalSince1970
        session = try? c.decodeIfPresent(SessionState.self, forKey: .session)
        enforced = (try? c.decodeIfPresent(Bool.self, forKey: .enforced)) ?? false
        unverified = try? c.decodeIfPresent(String.self, forKey: .unverified)
        cleanupPending = (try? c.decodeIfPresent(Bool.self, forKey: .cleanupPending)) ?? false
        referencePending = (try? c.decodeIfPresent(Bool.self, forKey: .referencePending)) ?? false
        error = try? c.decodeIfPresent(String.self, forKey: .error)
    }
}

@objc public protocol GoQuietHelperXPC {
    /// Every reply is a JSON-encoded `HelperStatus`.
    func status(reply: @escaping (Data) -> Void)
    func start(seconds: Double, reply: @escaping (Data) -> Void)
    func requestEarlyEnd(phrase: String, reply: @escaping (Data) -> Void)
    func cancelEarlyEnd(reply: @escaping (Data) -> Void)
    func confirmEarlyEnd(reply: @escaping (Data) -> Void)
}

public enum Enforcement: Equatable, Sendable {
    /// Our rules are the ones loaded, pf is on, and nothing is evaluated ahead of them.
    case enforced
    /// Our rules are loaded and pf is on, but the surrounding configuration could not be confirmed.
    case unverified(String)
    case off
}

public protocol Firewall {
    /// Load the block rules and make sure pf is on. Safe to call repeatedly.
    func apply() throws
    /// Remove the block rules. Returns true only when their absence was confirmed.
    func clear() -> Bool
    /// Give back our "keep pf on" reference. Returns true only when pf no longer holds it.
    /// Separate from `clear`: the network is back as soon as the rules are gone.
    func releaseReference() -> Bool
    func enforcement() -> Enforcement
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
    /// True only after the firewall confirmed the rules are gone, and nothing has
    /// been applied since. While false and no session runs, every tick tries again.
    private var knownClear = false
    /// Same, for our pf enable reference.
    private var referenceReleased = false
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
            break
        case .corrupt:
            store.delete()
        case .state(let s) where !s.isValid(now: t):
            store.delete()
        case .state(var s):
            if let unlock = s.earlyUnlockAt, t > unlock + GQ.earlyEndWindowSeconds {
                s.earlyUnlockAt = nil; try? store.save(s)   // the door closed again
            }
            var state = firewall.enforcement()
            if state != .enforced {
                knownClear = false; referenceReleased = false
                do { try firewall.apply(); lastApplyError = nil; state = firewall.enforcement() }
                catch { lastApplyError = "\(error)" }
            }
            switch state {
            case .enforced: return HelperStatus(now: t, session: s, enforced: true)
            case .unverified(let why): return HelperStatus(now: t, session: s, unverified: lastApplyError ?? why)
            case .off: return HelperStatus(now: t, session: s, error: lastApplyError ?? "the block rules are not loaded")
            }
        }
        if !knownClear { knownClear = firewall.clear() }
        guard knownClear else {
            return HelperStatus(now: t, cleanupPending: true, error: "the block could not be removed yet; retrying every 2 seconds")
        }
        if !referenceReleased { referenceReleased = firewall.releaseReference() }
        return referenceReleased ? HelperStatus(now: t)
            : HelperStatus(now: t, referencePending: true, error: "the network is back, but pf could not be handed back yet; retrying every 2 seconds")
    }

    /// `seconds` must already be validated by the caller (see `HelperService`).
    public func start(seconds: Double, ownerUID: UInt32?) -> HelperStatus {
        var status = reconcile()
        guard status.session == nil else { status.error = "a session is already running"; return status }
        guard !status.cleanupPending else { return status }
        guard HelperService.validDuration(seconds) else { status.error = "duration out of range"; return status }
        let t = now()
        // State first, rules second: rules without a state file are cleared on
        // the next tick, a state file without rules is applied on the next tick.
        do { try store.save(SessionState(id: UUID().uuidString, startedAt: t, endsAt: t + seconds, ownerUID: ownerUID)) }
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

/// Who is on the other end of an XPC call. Filled in by the daemon from the
/// connection, never from anything the client says.
public struct Caller: Equatable, Sendable {
    public var uid: UInt32
    /// The user logged in at the screen right now, if any.
    public var consoleUID: UInt32?
    public init(uid: UInt32, consoleUID: UInt32?) { self.uid = uid; self.consoleUID = consoleUID }
}

/// The service boundary: everything a client sends is checked here before it
/// reaches the engine. The daemon has already verified the client's code signature.
public final class HelperService {
    private let engine: SessionEngine
    /// True while an install or uninstall of the helper is under way.
    private let maintenance: () -> Bool
    public init(engine: SessionEngine, maintenance: @escaping () -> Bool = HelperService.maintenanceFilePresent) {
        self.engine = engine; self.maintenance = maintenance
    }

    public static func maintenanceFilePresent() -> Bool {
        guard let date = (try? FileManager.default.attributesOfItem(atPath: GQ.maintenancePath))?[.modificationDate] as? Date else { return false }
        return abs(date.timeIntervalSinceNow) < GQ.maintenanceMaxAge     // a stale marker from a crashed install must not block forever
    }

    public static func validDuration(_ seconds: Double) -> Bool {
        seconds.isFinite && seconds >= GQ.minSessionSeconds && seconds <= GQ.maxSessionSeconds
    }

    /// Only the person at the screen may change anything.
    private func refusal(_ caller: Caller) -> String? {
        guard let console = caller.consoleUID, console != 0, caller.uid == console else {
            return "only the user logged in at the screen can do this"
        }
        return nil
    }

    /// The escape hatch belongs to whoever started the session.
    private func ownerRefusal(_ caller: Caller, _ status: HelperStatus) -> String? {
        if let reason = refusal(caller) { return reason }
        if let owner = status.session?.ownerUID, owner != caller.uid { return "this session was started by another user" }
        return nil
    }

    private func refused(_ reason: String) -> HelperStatus {
        var status = engine.reconcile(); status.error = reason; return status
    }

    public func status() -> HelperStatus { engine.reconcile() }

    public func start(seconds: Double, caller: Caller) -> HelperStatus {
        if let reason = refusal(caller) { return refused(reason) }
        guard Self.validDuration(seconds) else { return refused("duration out of range") }
        guard !maintenance() else { return refused("the helper is being installed or removed; try again in a moment") }
        return engine.start(seconds: seconds, ownerUID: caller.uid)
    }

    public func requestEarlyEnd(phrase: String, caller: Caller) -> HelperStatus {
        if let reason = ownerRefusal(caller, engine.reconcile()) { return refused(reason) }
        guard phrase.utf8.count <= 500 else { return refused("the sentence does not match") }
        return engine.requestEarlyEnd(phrase: phrase)
    }

    public func cancelEarlyEnd(caller: Caller) -> HelperStatus {
        if let reason = ownerRefusal(caller, engine.reconcile()) { return refused(reason) }
        return engine.cancelEarlyEnd()
    }

    public func confirmEarlyEnd(caller: Caller) -> HelperStatus {
        if let reason = ownerRefusal(caller, engine.reconcile()) { return refused(reason) }
        return engine.confirmEarlyEnd()
    }
}
