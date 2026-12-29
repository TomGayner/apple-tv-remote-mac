import AppKit
import CompanionCore
import ServiceManagement
import SwiftUI

@main
struct TellyDeskApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @AppStorage("showInMenuBar") private var showInMenuBar = true

    var body: some Scene {
        MenuBarExtra("TellyDesk", systemImage: "appletvremote.gen4", isInserted: $showInMenuBar) {
            MenuBarContent(windows: delegate.windows)
        }
        // The windows are AppKit ones, looked after by `Windows`. This scene is only here to carry the menus.
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {}
                CommandGroup(replacing: .newItem) {
                    Button("Show Remote", action: delegate.windows.showMain).keyboardShortcut("0")
                    Button("Close Window") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w")
                }
                CommandMenu("Apple TVs") { AppleTVList(windows: delegate.windows) }
                CommandMenu("Remote") {
                    if let remote = delegate.windows.active { RemoteCommands(remote: remote, windows: delegate.windows, hasShortcuts: true) }
                }
                CommandMenu("Options") { Options(windows: delegate.windows) }
            }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let windows = Windows(hub: AppleTVHub(displayName: Host.current().localizedName ?? "Mac"))
    private var keyboard: KeyboardControl?

    func applicationDidFinishLaunching(_ notification: Notification) {
        DockIcon.apply()
        keyboard = KeyboardControl(remote: windows.remote(for:))
        windows.hub.start()
        windows.showMain()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [windows] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2)) // give Wi-Fi a moment to come back
                windows.hub.reconnectNow()
            }
        }
    }

    /// Clicking the Dock icon, or opening the app again.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { windows.showMain() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidResignActive(_ notification: Notification) { windows.hub.releaseAll() }
}

enum DockIcon {
    static let key = "showInDock"

    @MainActor static func apply() {
        NSApp.setActivationPolicy(UserDefaults.standard.object(forKey: key) as? Bool ?? true ? .regular : .accessory)
    }
}

// MARK: Menus

/// Every Apple TV, with the connected ones in green. Choosing one opens its remote.
struct AppleTVList: View {
    let windows: Windows

    var body: some View {
        let hub = windows.hub
        if hub.names.isEmpty { Text("Looking for Apple TVs…") }
        ForEach(hub.names, id: \.self) { name in
            let phase = hub.remote(named: name)?.phase
            Button { windows.showRemote(name) } label: {
                Image(nsImage: Self.icon(isConnected: hub.remote(named: name)?.isConnected == true))
                Text(name + (phase?.trouble.map { " (\($0))" } ?? ""))
            }
        }
    }

    static func icon(isConnected: Bool) -> NSImage {
        let image = NSImage(systemSymbolName: isConnected ? "appletv.fill" : "appletv", accessibilityDescription: isConnected ? "Connected" : "Not connected")!
        guard isConnected, let green = image.withSymbolConfiguration(.init(paletteColors: [.systemGreen])) else { return image }
        green.isTemplate = false
        return green
    }
}

/// Controls for one Apple TV.
struct RemoteCommands: View {
    let remote: RemoteController
    let windows: Windows
    /// Only the main menu has shortcuts, for the Apple TV used last.
    var hasShortcuts = false

    var body: some View {
        Group {
            Button("Play/Pause") { remote.tap(.playPause) }
            Button("Back") { remote.tap(.menu) }
            Button("TV/Home") { remote.tap(.home) }
            OpenAppMenu(remote: remote)
            Divider()
            Button("Volume Up") { remote.tap(.volumeUp) }.keyboardShortcut(hasShortcuts ? .init(.upArrow) : nil)
            Button("Volume Down") { remote.tap(.volumeDown) }.keyboardShortcut(hasShortcuts ? .init(.downArrow) : nil)
            Button(remote.isMuted ? "Unmute" : "Mute") { remote.toggleMute() }.disabled(!remote.canMute)
            Divider()
            Button("Wake") { remote.setPower(on: true) }
            Button("Sleep") { remote.setPower(on: false) }
        }
        .disabled(!remote.isConnected)
        Divider()
        if hasShortcuts { Button("Search Apps", action: windows.searchApps).keyboardShortcut("f").disabled(!remote.isConnected) }
        Button("Show Screen") { windows.showScreen(remote.name) }.keyboardShortcut(hasShortcuts ? .init("d") : nil)
    }
}

struct Options: View {
    let windows: Windows
    @AppStorage("showInMenuBar") private var showInMenuBar = true
    @AppStorage(DockIcon.key) private var showInDock = true
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Toggle("Keep Remotes on Top", isOn: Bindable(windows).keepsOnTop)
        Toggle("Open at Login", isOn: Binding { opensAtLogin } set: { on in
            do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch { NSSound.beep() }
            opensAtLogin = SMAppService.mainApp.status == .enabled
        })
        // One of these two always stays, or there would be no way back in.
        Toggle("Show in Dock", isOn: Binding { showInDock } set: { on in
            showInDock = on
            DockIcon.apply()
        }).disabled(!showInMenuBar)
        Toggle("Show in Menu Bar", isOn: $showInMenuBar).disabled(!showInDock)
    }
}

struct MenuBarContent: View {
    let windows: Windows

    var body: some View {
        AppleTVList(windows: windows)
        Divider()
        ForEach(windows.hub.remotes.filter(\.isConnected), id: \.name) { remote in
            Menu("Control \(remote.name)") { RemoteCommands(remote: remote, windows: windows) }
        }
        Divider()
        Menu("Options") { Options(windows: windows) }
        Button("Quit TellyDesk") { NSApp.terminate(nil) }
    }
}

extension RemoteController.Phase {
    /// For the menus, when an Apple TV in use isn't simply connected.
    var trouble: String? {
        switch self {
        case .connected: nil
        case .searching: "not found"
        case .connecting: "connecting"
        case .startingPairing, .enterPIN, .checkingPIN: "pairing"
        case .disconnected: "reconnecting"
        case .pairingFailed, .needsPairing: "needs pairing"
        }
    }
}
