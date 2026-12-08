import SwiftUI
import AppKit
import GoQuietShared

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Closing the window leaves the menu-bar icon. A running session does not need the app at all.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct GoQuietApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Model()

    init() {
        if CommandLine.arguments.contains("--print-install-command") {
            // For anyone who wants to read what will run as root before typing a password.
            switch Installer.rootCommand() {
            case .success(let command): print(command); exit(0)
            case .failure(let refusal): print(refusal.message); exit(1)
            }
        }
        Fonts.register()
    }

    var body: some Scene {
        Window("Go Quiet", id: "main") {
            RootView().environmentObject(model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }

        MenuBarExtra {
            MenuContent().environmentObject(model)
        } label: {
            MenuBarLabel().environmentObject(model)
        }
    }
}

struct MenuBarLabel: View {
    @EnvironmentObject var model: Model

    var body: some View {
        if let s = model.session {
            Image(nsImage: Self.icon(filled: true))
            Text((model.status?.enforced == true ? "" : "? ") + Format.menuBar(s.endsAt - model.now.timeIntervalSince1970))
        } else {
            Image(nsImage: Self.icon(filled: false))
        }
    }

    /// The logo: a ring with a dot. Filled while a session runs.
    static func icon(filled: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSColor.black.set()
            if filled {
                NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 14, height: 14)).fill()
            } else {
                let ring = NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 12, height: 12))
                ring.lineWidth = 2; ring.stroke()
                NSBezierPath(ovalIn: NSRect(x: 5.5, y: 5.5, width: 5, height: 5)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct MenuContent: View {
    @EnvironmentObject var model: Model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let s = model.session {
            Text(model.status?.enforced == true ? "Offline until \(Format.time(s.endsAt))"
                 : "Session until \(Format.time(s.endsAt)), block not verified")
        } else if model.status?.cleanupPending == true {
            Text("Still offline: the block is stuck")
        } else if model.helperReady {
            ForEach(model.durations) { d in
                Button("Go quiet: \(d.label)") { model.choose(d); show() }
            }
        }
        Divider()
        Button("Open Go Quiet") { show() }
        Button(model.session == nil ? "Quit" : "Quit (the session keeps running)") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
