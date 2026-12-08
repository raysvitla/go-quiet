import SwiftUI
import GoQuietShared

struct DurationChoice: Identifiable {
    let id: String
    let label: String
    let seconds: () -> Double
}

@MainActor
final class Model: ObservableObject {
    enum Screen: Equatable { case idle, choosing, setup, quiet, back, recovery }

    @Published var screen: Screen = .idle
    /// nil: the helper did not answer (not installed, or not running).
    @Published var status: HelperStatus?
    @Published var history: [HistoryEntry] = []
    @Published var backEntry: HistoryEntry?
    @Published var installing = false
    @Published var message: String?
    @Published var escapeOpen = false
    @Published var now = Date()

    private let client = HelperClient()
    private var timer: Timer?
    private var refreshing = false
    private var pendingDebugStart: Double?
    private var debugSeconds: Double?

    private static var historyURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("GoQuiet")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    init() {
        // Debug builds only (./scripts/build.sh debug): `--debug-seconds 90` adds a short
        // duration, `--debug-start 90` starts one at launch. A Release build ignores both,
        // so the real app cannot be launched by another program to start a session.
        #if DEBUG
        func arg(_ name: String) -> Double? {
            let a = CommandLine.arguments
            guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
            return Double(a[i + 1])
        }
        debugSeconds = arg("--debug-seconds") ?? arg("--debug-start")
        pendingDebugStart = arg("--debug-start")
        #else
        debugSeconds = nil
        #endif
        if let i = CommandLine.arguments.firstIndex(of: "--preview"), i + 1 < CommandLine.arguments.count {
            preview(CommandLine.arguments[i + 1])
            return
        }
        if let data = try? Data(contentsOf: Self.historyURL),
           let saved = try? JSONDecoder().decode([HistoryEntry].self, from: data) { history = saved }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task { await refresh() }
    }

    /// Debug only: `--preview idle|choosing|quiet|escape|back|recovery|unverified` shows one screen with made-up data.
    /// Nothing is read, saved or sent to the helper. Used for screenshots without a real session.
    private func preview(_ name: String) {
        let t = Date().timeIntervalSince1970
        for (i, minutes) in [(3, 50.0), (2, 25.0), (1, 90.0), (0, 25.0)] {
            var e = HistoryEntry(id: "preview-\(i)", startedAt: t - Double(i) * 86400 - 7200, plannedEnd: t - Double(i) * 86400 - 7200 + minutes * 60)
            e.endedAt = e.plannedEnd; e.seen = true
            history.append(e)
        }
        status = HelperStatus(now: t)
        switch name {
        case "choosing": screen = .choosing
        case "quiet", "escape":
            status = HelperStatus(now: t, session: SessionState(id: "preview", startedAt: t - 372, endsAt: t + 1128), enforced: true)
            screen = .quiet; escapeOpen = name == "escape"
        case "back": backEntry = history.last; screen = .back
        case "recovery":
            status = HelperStatus(now: t, cleanupPending: true, error: "the block could not be removed yet; retrying every 2 seconds")
            screen = .recovery
        case "unverified":
            status = HelperStatus(now: t, session: SessionState(id: "preview", startedAt: t - 372, endsAt: t + 1128),
                                  unverified: "the main pf ruleset evaluates another anchor first (anchor \"vpn\" all)")
            screen = .quiet
        default: screen = .idle
        }
    }

    var helperReady: Bool { status?.helperVersion == GQ.helperVersion }
    var session: SessionState? { status?.session }
    var streak: Int { Stats.streak(history, now: now) }

    var durations: [DurationChoice] {
        var list = [
            DurationChoice(id: "25", label: "25 min") { 25 * 60 },
            DurationChoice(id: "50", label: "50 min") { 50 * 60 },
            DurationChoice(id: "90", label: "90 min") { 90 * 60 },
        ]
        let eight = Stats.nextEightAM(after: now)
        let tomorrow = !Calendar.current.isDate(eight, inSameDayAs: now)
        list.append(DurationChoice(id: "8am", label: tomorrow ? "until tomorrow 08:00" : "until 08:00") {
            Stats.nextEightAM(after: Date()).timeIntervalSinceNow
        })
        if let d = debugSeconds { list.append(DurationChoice(id: "debug", label: "\(Int(d)) s · debug") { d }) }
        return list
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true; defer { refreshing = false }
        now = Date()
        take(await client.status())
        if let seconds = pendingDebugStart, helperReady {
            pendingDebugStart = nil
            if session == nil { await start(seconds: seconds) }
        }
    }

    private func take(_ new: HelperStatus?) {
        if status != new { status = new }
        guard let new else { return }       // helper silent: keep showing what we know
        let merged = HistoryLogic.merge(history, status: new)
        if merged != history { history = merged; save() }
        if new.session != nil {
            if screen != .quiet { go(.quiet) }
        } else if new.cleanupPending {
            // The session is over but pf still holds the block. Nothing else matters until that is fixed.
            if escapeOpen { escapeOpen = false }
            if screen != .recovery { go(.recovery) }
        } else {
            if escapeOpen { escapeOpen = false }
            if let entry = history.last(where: { $0.endedAt != nil && !$0.seen }) {
                if backEntry != entry { backEntry = entry }
                if screen != .back { go(.back) }
            } else if screen == .quiet || screen == .back || screen == .recovery {
                go(.idle)
            }
        }
    }

    private func go(_ next: Screen) {
        withAnimation(T.ease(0.9)) { screen = next }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(history) { try? data.write(to: Self.historyURL, options: .atomic) }
    }

    // MARK: actions

    func pressBig() {
        message = nil
        withAnimation(T.spring(0.7)) { screen = helperReady ? .choosing : .setup }
    }

    func cancelChoosing() {
        message = nil
        withAnimation(T.spring(0.6)) { screen = .idle }
    }

    func choose(_ choice: DurationChoice) { Task { await start(seconds: choice.seconds()) } }

    private func start(seconds: Double) async {
        let result = await client.start(seconds: seconds)
        if let error = result?.error, result?.session == nil { message = error }
        if result == nil { message = "The helper did not answer." }
        take(result)
    }

    func install() {
        guard !installing else { return }
        installing = true; message = nil
        Task {
            let error = await Installer.install()
            for _ in 0..<10 where error == nil && !helperReady {      // launchd needs a moment
                try? await Task.sleep(for: .milliseconds(400))
                status = await client.status()
            }
            installing = false
            if let error { message = error }
            else if helperReady { withAnimation(T.spring(0.7)) { screen = .choosing } }
            else { message = "Installed, but the helper is not answering yet. Try again in a moment." }
        }
    }

    func dismissBack(again: Bool) {
        for i in history.indices where history[i].endedAt != nil { history[i].seen = true }
        save()
        backEntry = nil
        withAnimation(T.ease(0.9)) { screen = !again ? .idle : (helperReady ? .choosing : .setup) }
    }

    /// Why the helper refused the last escape-hatch call (wrong sentence, not the owner, too early).
    @Published var escapeError: String?

    private func escape(_ call: @escaping () async -> HelperStatus?) {
        Task {
            let result = await call()
            escapeError = result?.session == nil ? nil : result?.error
            take(result)
        }
    }
    func requestEarlyEnd(phrase: String) { escape { await self.client.requestEarlyEnd(phrase: phrase) } }
    func cancelEarlyEnd() {
        escapeOpen = false
        escape { await self.client.cancelEarlyEnd() }
    }
    func confirmEarlyEnd() { escape { await self.client.confirmEarlyEnd() } }
}

enum Format {
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }
    static func time(_ t: Double) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return f.string(from: Date(timeIntervalSince1970: t))
    }
    static func day(_ t: Double) -> String {
        let date = Date(timeIntervalSince1970: t), cal = Calendar.current
        if cal.isDateInToday(date) { return "today" }
        if cal.isDateInYesterday(date) { return "yesterday" }
        let f = DateFormatter(); f.dateFormat = "d MMM"
        return f.string(from: date).lowercased()
    }
    static func length(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : (minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min")
    }
    static func menuBar(_ seconds: Double) -> String {
        seconds < 60 ? "<1 min" : length(Int((seconds / 60).rounded(.up)))
    }
}
