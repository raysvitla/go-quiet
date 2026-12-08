import SwiftUI
import GoQuietShared

struct RootView: View {
    @EnvironmentObject var model: Model
    private var dark: Bool { model.screen == .quiet || model.screen == .back || model.screen == .recovery }

    var body: some View {
        ZStack {
            T.paper
            // The ink ripple that swallows the window when the session starts.
            Circle().fill(T.ink).frame(width: 100, height: 100)
                .scaleEffect(dark ? 30 : 0.001)
                .animation(dark ? .timingCurve(0.3, 0, 0.1, 1, duration: 1.3) : T.ease(0.9), value: dark)

            switch model.screen {
            case .idle, .choosing, .setup: HomeView().transition(.opacity)
            case .quiet: QuietView().transition(.opacity.animation(T.ease(1.2).delay(0.5)))
            case .back: BackView().transition(.opacity.animation(T.out(0.9).delay(0.2)))
            case .recovery: RecoveryView().transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .frame(width: 760, height: 772)     // plus the 28 pt of hidden title bar: 760 × 800
        .preferredColorScheme(dark ? .dark : .light)
    }
}

// MARK: - idle, choosing, setup

struct HomeView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        let small = model.screen != .idle
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Logo()
                Text("Go Quiet").font(.sans(16, weight: 800, width: 85))
                Spacer()
                if model.streak > 0 {
                    Text(model.streak == 1 ? "1 day in a row" : "\(model.streak) days in a row")
                        .font(.sans(14, weight: 700, width: 85))
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .modifier(Sticker(shape: RoundedRectangle(cornerRadius: 12), fill: T.lime))
                        .rotationEffect(.degrees(-2))
                }
            }
            .foregroundStyle(T.ink)
            .padding(.horizontal, 28).padding(.top, 46)

            ZStack {
                BigButton(title: "go quiet", sub: "the rest switches off") { model.pressBig() }
                    .scaleEffect(small ? 0.56 : 1)
                    .offset(y: small ? -150 : -6)
                    .allowsHitTesting(model.screen == .idle)

                if model.screen == .choosing { ChooseView().offset(y: 92).transition(.opacity.combined(with: .offset(y: 16))) }
                if model.screen == .setup { SetupView().offset(y: 110).transition(.opacity.combined(with: .offset(y: 16))) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HistoryStrip().opacity(model.screen == .idle ? 1 : 0.25)

            HStack(spacing: 0) { T.see; T.hear; T.feel }.frame(height: 10)
                .overlay(alignment: .top) { T.ink.frame(height: 2) }
        }
    }
}

struct ChooseView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(spacing: 20) {
            Text("how long?").font(.serif(30)).foregroundStyle(T.ink)
            HStack(spacing: 14) {
                ForEach(model.durations.prefix(3)) { d in Button(d.label) { model.choose(d) } }
            }
            HStack(spacing: 14) {
                ForEach(model.durations.dropFirst(3)) { d in Button(d.label) { model.choose(d) } }
            }
            Text(model.message ?? "No early exit without a sentence and a 60 second wait.")
                .font(.sans(13, weight: 500)).foregroundStyle(model.message == nil ? T.inkSoft : T.feel)
                .padding(.top, 4)
            Button("not now") { model.cancelChoosing() }.buttonStyle(QuietLinkStyle(color: T.ink))
        }
        .buttonStyle(PillStyle())
    }
}

struct SetupView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        let update = model.status != nil
        VStack(spacing: 14) {
            Text(update ? "The helper needs an update" : "One step before the first time")
                .font(.heavy(26)).tracking(-0.6)
            Text("To switch the internet off for real, Go Quiet installs a small helper. macOS asks for your password once. After that the button just works.")
                .font(.sans(15, weight: 500)).lineSpacing(3)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let message = model.message {
                Text(message).font(.sans(13, weight: 600)).foregroundStyle(T.feel)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 18) {
                Button(model.installing ? "waiting for password…" : "install the helper") { model.install() }
                    .buttonStyle(PillStyle(fill: T.pink, hoverFill: T.lime, gap: .white))
                    .disabled(model.installing)
                Button("not now") { model.cancelChoosing() }.buttonStyle(QuietLinkStyle(color: T.ink))
            }
            .padding(.top, 6)
        }
        .foregroundStyle(T.ink)
        .padding(28)
        .frame(width: 470)
        .modifier(Sticker(shape: RoundedRectangle(cornerRadius: 14), fill: .white, offset: 6))
    }
}

struct HistoryStrip: View {
    @EnvironmentObject var model: Model

    var body: some View {
        let done = model.history.filter { $0.endedAt != nil }
        VStack(spacing: 8) {
            if done.isEmpty {
                Text("nothing here yet. the first one counts.").font(.serif(20)).foregroundStyle(T.inkSoft)
            } else {
                Text("\(done.count) \(done.count == 1 ? "session" : "sessions") · \(Format.length(Stats.totalMinutes(done))) offline")
                    .font(.serif(22)).foregroundStyle(T.ink.opacity(0.8))
                ForEach(done.suffix(3).reversed()) { e in
                    HStack(spacing: 8) {
                        Circle().fill(e.endedEarly ? T.paper2 : T.see).frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(T.ink, lineWidth: 1.5))
                        Text("\(Format.day(e.startedAt)) \(Format.time(e.startedAt))").font(.sans(13, weight: 700))
                        Text(Format.length(e.minutes) + (e.endedEarly ? ", came back early" : "")).font(.sans(13, weight: 500))
                    }
                    .foregroundStyle(T.inkSoft)
                }
            }
        }
        .frame(height: 112, alignment: .top)
        .padding(.bottom, 14)
    }
}

// MARK: - quiet

struct QuietView: View {
    @EnvironmentObject var model: Model
    @State private var breathe = false
    private static let bands: [(name: String, orb: Color, word: Color)] = [("see", T.see, T.paper), ("hear", T.hear, T.ink), ("feel", T.feel, T.paper)]

    var body: some View {
        let session = model.session
        let left = (session?.endsAt ?? 0) - model.now.timeIntervalSince1970
        ZStack {
            VStack(spacing: 6) {
                Text(Format.clock(left)).font(.serif(46)).monospacedDigit().opacity(0.8)
                if let session {
                    // Only claim "offline" when the helper has verified the block.
                    Text("\(model.status?.enforced == true ? "OFFLINE" : "SESSION RUNS") UNTIL \(Format.time(session.endsAt))").font(.sans(13, weight: 700, width: 80)).tracking(0.6).opacity(0.4)
                }
                if session != nil, let status = model.status, !status.enforced {
                    Text(status.unverified.map { "the block could not be verified. \($0)." }
                         ?? "the block is not active. \(status.error ?? "")")
                        .font(.sans(13, weight: 600)).foregroundStyle(T.ink)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 10).fill(T.lime))
                        .frame(maxWidth: 520).padding(.top, 6)
                }
                Spacer()
            }
            .padding(.top, 70)

            // One breath is 8 seconds; the word changes with each breath.
            TimelineView(.periodic(from: Date(timeIntervalSince1970: session?.startedAt ?? 0), by: 8)) { context in
                let i = Int(max(0, context.date.timeIntervalSince1970 - (session?.startedAt ?? 0)) / 8) % 3
                ZStack {
                    Circle().strokeBorder(T.paper.opacity(0.2), lineWidth: 2).frame(width: 380, height: 380)
                        .scaleEffect(breathe ? 1 : 0.62)
                    Circle().fill(Self.bands[i].orb).frame(width: 340, height: 340)
                        .scaleEffect(breathe ? 1 : 0.62)
                    ForEach(0..<3, id: \.self) { k in
                        Text(Self.bands[k].name.uppercased())
                            .font(.heavy(70)).tracking(k == i ? -2 : 8)
                            .foregroundStyle(Self.bands[i].word)
                            .opacity(k == i ? 1 : 0).blur(radius: k == i ? 0 : 4)
                    }
                    HStack(spacing: 10) {
                        ForEach(0..<3, id: \.self) { k in
                            if k > 0 { Text("·").opacity(0.25) }
                            Text(Self.bands[k].name.uppercased()).opacity(k == i ? 0.95 : 0.3)
                        }
                    }
                    .font(.sans(18, weight: 700, width: 80)).tracking(0.4)
                    .offset(y: 250)
                }
                .animation(T.ease(1.4), value: i)
            }
            .offset(y: 10)

            VStack {
                Spacer()
                Button("come back early") { model.escapeOpen = true }.buttonStyle(QuietLinkStyle(color: T.paper))
                    .padding(.bottom, 34)
            }

            if model.escapeOpen {
                T.ink.opacity(0.7).transition(.opacity)
                EscapeView().transition(.opacity.combined(with: .offset(y: 16)))
            }
        }
        .foregroundStyle(T.paper)
        .animation(T.out(0.5), value: model.escapeOpen)
        .onAppear { withAnimation(T.ease(4).repeatForever(autoreverses: true)) { breathe = true } }
    }
}

/// The only way out before the end: type a sentence, wait 60 seconds, confirm.
struct EscapeView: View {
    @EnvironmentObject var model: Model
    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        let unlock = model.session?.earlyUnlockAt
        let wait = (unlock ?? 0) - model.now.timeIntervalSince1970
        VStack(spacing: 14) {
            Text("Come back early?").font(.heavy(28)).tracking(-0.7)
            if unlock == nil {
                Text("Type this sentence. Then there is a 60 second wait.").font(.sans(15, weight: 500))
                Text(GQ.earlyEndPhrase).font(.serif(26))
                TextField("", text: $typed)
                    .textFieldStyle(.plain).font(.sans(16, weight: 600)).multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Capsule().fill(T.paper)).overlay(Capsule().strokeBorder(T.ink, lineWidth: 2))
                    .focused($focused)
                    .onSubmit { if matches { model.requestEarlyEnd(phrase: typed) } }
                if let error = model.escapeError {
                    Text(error).font(.sans(13, weight: 600)).foregroundStyle(T.feel)
                }
                HStack(spacing: 18) {
                    Button("start the wait") { model.requestEarlyEnd(phrase: typed) }
                        .buttonStyle(PillStyle(fill: matches ? T.pink : T.paper2, gap: .white)).disabled(!matches)
                    Button("stay quiet") { model.cancelEarlyEnd() }.buttonStyle(QuietLinkStyle(color: T.ink))
                }
                .padding(.top, 4)
            } else if wait > 0 {
                Text("Still sure in a minute?").font(.sans(15, weight: 500))
                Text("\(Int(wait.rounded(.up)))").font(.heavy(84)).monospacedDigit().tracking(-3)
                Button("stay quiet") { model.cancelEarlyEnd() }.buttonStyle(PillStyle(fill: T.lime, gap: .white))
            } else {
                Text("The wait is over. It is your call.").font(.sans(15, weight: 500))
                HStack(spacing: 18) {
                    Button("go back online") { model.confirmEarlyEnd() }.buttonStyle(PillStyle(fill: T.paper, hoverFill: T.paper2, gap: .white))
                    Button("stay quiet") { model.cancelEarlyEnd() }.buttonStyle(PillStyle(fill: T.lime, gap: .white))
                }
                .padding(.top, 4)
            }
        }
        .foregroundStyle(T.ink)
        .multilineTextAlignment(.center)
        .padding(30)
        .frame(width: 500)
        .modifier(Sticker(shape: RoundedRectangle(cornerRadius: 14), fill: .white, line: T.ink, gap: T.paper, offset: 6))
        .onAppear { focused = true }
    }

    private var matches: Bool {
        func norm(_ s: String) -> String {
            s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                .split(separator: " ").joined(separator: " ")
        }
        return norm(typed) == norm(GQ.earlyEndPhrase)
    }
}

// MARK: - recovery

/// The session is over but the helper could not confirm the block is gone. Shown until it can.
struct RecoveryView: View {
    @EnvironmentObject var model: Model
    static let command = "sudo \(GQ.helperPath) --panic"

    var body: some View {
        VStack(spacing: 18) {
            Text("still offline").font(.serif(34)).opacity(0.85).padding(.top, 110)
            Text("THE BLOCK IS STUCK").font(.heavy(56)).tracking(-2)
            Text("The session is over, but the firewall rules could not be removed. Go Quiet is trying again every 2 seconds, and this screen closes by itself when it works.")
                .font(.sans(16, weight: 500)).lineSpacing(3).opacity(0.85)
                .multilineTextAlignment(.center).frame(maxWidth: 540)
            Text("If it does not, open Terminal and run:").font(.sans(15, weight: 600)).padding(.top, 14)
            Text(Self.command)
                .font(.system(size: 14, design: .monospaced)).foregroundStyle(T.ink).textSelection(.enabled)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 12).fill(T.lime))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(T.paper, lineWidth: 2))
            Button("copy the command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Self.command, forType: .string)
            }
            .buttonStyle(PillStyle(fill: T.pink, hoverFill: T.lime, line: T.paper, gap: T.ink))
            Text("A restart also clears it.").font(.serif(19)).opacity(0.5).padding(.top, 6)
            Spacer()
        }
        .foregroundStyle(T.paper)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - back

struct BackView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        let entry = model.backEntry
        let early = entry?.endedEarly ?? false
        let minutes = entry?.minutes ?? 0
        VStack(spacing: 0) {
            Text("you were offline").font(.serif(34)).opacity(0.85).padding(.top, 96)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if minutes >= 60 {
                    Text("\(minutes / 60)").font(.heavy(120)).tracking(-6)
                    Text("H").font(.heavy(48)).tracking(-1)
                    if minutes % 60 > 0 {
                        Text("\(minutes % 60)").font(.heavy(120)).tracking(-6)
                        Text("MIN").font(.heavy(48)).tracking(-1)
                    }
                } else {
                    Text("\(minutes)").font(.heavy(120)).tracking(-6)
                    Text("MIN").font(.heavy(48)).tracking(-1)
                }
            }
            .padding(.top, -6)
            Text(early ? "you came back early. the internet is on again." : "the internet is back. everything waited, none of it needed you more.")
                .font(.sans(16, weight: 600)).foregroundStyle(T.ink)
                .padding(.horizontal, 18).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 14).fill(T.lime))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(T.paper, lineWidth: 2))
                .rotationEffect(.degrees(-2))
                .padding(.top, 6)
            if model.streak > 0 {
                Text(model.streak == 1 ? "1 day in a row" : "\(model.streak) days in a row")
                    .font(.sans(14, weight: 700, width: 80)).tracking(0.5).textCase(.uppercase).opacity(0.45).padding(.top, 22)
            }
            Spacer()
            BigButton(title: "again", sub: "go quiet once more", size: 200, onDark: true) { model.dismissBack(again: true) }
            Button("or step back in") { model.dismissBack(again: false) }.buttonStyle(QuietLinkStyle(color: T.paper))
                .padding(.top, 30).padding(.bottom, 44)
        }
        .foregroundStyle(T.paper)
        .frame(maxWidth: .infinity)
    }
}
