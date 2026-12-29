import AppKit
import CompanionCore
import SwiftUI

@main
struct TellyDeskApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @AppStorage("showInMenuBar") private var showInMenuBar = true

    var body: some Scene {
        Window("TellyDesk", id: "remote") {
            RemoteWindow(remote: delegate.remote)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.trailing)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Remote") {
                RemoteCommands(remote: delegate.remote)
                Divider()
                ShowScreenCommand()
                Toggle("Show in Menu Bar", isOn: $showInMenuBar)
            }
        }

        Window("Apple TV Screen", id: "screen") {
            ScreenWindow(remote: delegate.remote, screen: delegate.screen)
        }
        .defaultSize(width: 960, height: 540)

        MenuBarExtra("TellyDesk", systemImage: "appletvremote.gen4", isInserted: $showInMenuBar) {
            MenuBarContent(remote: delegate.remote)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let remote = RemoteController(displayName: Host.current().localizedName ?? "Mac")
    let screen = TVScreen()
    private var keyboard: KeyboardControl?

    func applicationDidFinishLaunching(_ notification: Notification) {
        keyboard = KeyboardControl(remote: remote)
        remote.start()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [remote] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2)) // give Wi-Fi a moment to come back
                remote.reconnectNow()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(UserDefaults.standard.object(forKey: "showInMenuBar") as? Bool ?? true)
    }

    func applicationDidResignActive(_ notification: Notification) { remote.releaseAll() }
}

/// Menu commands shared by the menu bar and the main menu.
struct RemoteCommands: View {
    let remote: RemoteController

    var body: some View {
        Group {
            Button("Play/Pause") { remote.tap(.playPause) }
            Button("Back") { remote.tap(.menu) }
            Button("TV/Home") { remote.tap(.home) }
            Divider()
            Button("Volume Up") { remote.tap(.volumeUp) }.keyboardShortcut(.upArrow)
            Button("Volume Down") { remote.tap(.volumeDown) }.keyboardShortcut(.downArrow)
            Button(remote.isMuted ? "Unmute" : "Mute") { remote.toggleMute() }.disabled(!remote.canMute)
            Divider()
            Button("Wake Apple TV") { remote.setPower(on: true) }
            Button("Put Apple TV to Sleep") { remote.setPower(on: false) }
        }
        .disabled(!remote.isConnected)
    }
}

struct MenuBarContent: View {
    let remote: RemoteController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(remote.phase.summary)
        Button("Show Remote") {
            openWindow(id: "remote")
            NSApp.activate()
        }
        ShowScreenCommand()
        Divider()
        RemoteCommands(remote: remote)
        Divider()
        Button("Quit TellyDesk") { NSApp.terminate(nil) }
    }
}

extension RemoteController.Phase {
    var summary: String {
        switch self {
        case .searching: "Looking for Apple TV…"
        case .choosing: "Choose an Apple TV"
        case .startingPairing(let name), .enterPIN(let name, _), .checkingPIN(let name): "Pairing with \(name)…"
        case .pairingFailed(let name, _): "Couldn’t pair with \(name)"
        case .connecting(let name): "Connecting to \(name)…"
        case .connected(let name): "Connected to \(name)"
        case .disconnected(let name, _): "Disconnected from \(name)"
        case .needsPairing(let name): "\(name) needs pairing again"
        }
    }
}
