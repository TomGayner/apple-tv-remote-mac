import AppKit
import CompanionCore
import Observation
import SwiftUI

/// What a remote panel is showing.
@MainActor
@Observable
final class PanelState {
    enum Tab { case remote, apps }
    var tab = Tab.remote
    /// Counts requests to search, so that asking again works while the tab is already open.
    private(set) var searches = 0
    var wantsSearch = false

    func search() {
        tab = .apps
        wantsSearch = true
        searches += 1
    }
}

/// Opens and looks after the windows: a floating remote and a screen for each Apple TV, and a list to choose from.
@MainActor
@Observable
final class Windows: NSObject, NSWindowDelegate {
    enum Kind: Hashable { case chooser, remote(String), screen(String) }

    let hub: AppleTVHub
    let pictures: AppPictures
    private let defaults: UserDefaults
    /// The Apple TV that the menus act on: the one whose window was used last.
    private(set) var activeName: String?

    @ObservationIgnored private(set) var windows: [Kind: NSWindow] = [:]
    @ObservationIgnored private(set) var panels: [String: PanelState] = [:]
    @ObservationIgnored private var screens: [String: TVScreen] = [:]

    private static let activeKey = "lastAppleTV"
    private static let onTopKey = "keepOnTop"

    init(hub: AppleTVHub, pictures: AppPictures? = nil, defaults: UserDefaults = .standard) {
        self.hub = hub
        self.pictures = pictures ?? AppPictures()
        self.defaults = defaults
        activeName = defaults.string(forKey: Self.activeKey)
    }

    var active: RemoteController? { activeName.flatMap(hub.remote(named:)) ?? hub.remotes.first }

    /// The Apple TV that a window belongs to.
    func remote(for window: NSWindow?) -> RemoteController? {
        switch window.flatMap(kind) {
        case .remote(let name), .screen(let name): hub.remote(named: name)
        default: nil
        }
    }

    private func kind(of window: NSWindow) -> Kind? { windows.first { $0.value === window }?.key }

    // MARK: Opening

    /// The remote used last, or the list when there isn't one.
    func showMain() { if let active { showRemote(active.name) } else { showChooser() } }

    func showRemote(_ name: String) {
        hub.open(name)
        let state = panels[name] ?? PanelState()
        panels[name] = state
        show(.remote(name)) {
            let panel = makePanel(title: name, RemotePanel(name: name, windows: self, panel: state))
            if !panel.setFrameUsingName("remote \(name)") { placeBesideOthers(panel) }
            panel.setContentSize(Style.panel)
            panel.setFrameAutosaveName("remote \(name)")
            return panel
        }
        windows[.chooser]?.close()
    }

    func searchApps() {
        guard let name = active?.name else { return showMain() }
        showRemote(name)
        panels[name]?.search()
    }

    func showChooser() {
        show(.chooser) {
            let panel = makePanel(title: "TellyDesk", ChooserPanel(windows: self))
            placeBesideOthers(panel)
            return panel
        }
    }

    func showScreen(_ name: String) {
        let screen = screens[name] ?? TVScreen()
        screens[name] = screen
        show(.screen(name)) {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
            window.title = hub.names.count > 1 ? "\(name) Screen" : "Apple TV Screen"
            window.contentView = NSHostingView(rootView: ScreenWindow(screen: screen) { screen.start(name) })
            window.contentMinSize = NSSize(width: 480, height: 270)
            window.collectionBehavior = .fullScreenPrimary
            window.center()
            window.setFrameAutosaveName("screen \(name)")
            screen.start(name)
            return window
        }
    }

    private func show(_ kind: Kind, make: () -> NSWindow) {
        let window = windows[kind] ?? {
            let window = make()
            window.isReleasedWhenClosed = false
            window.delegate = self
            windows[kind] = window
            return window
        }()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makePanel(title: String, _ content: some View) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Style.panel),
                            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        panel.title = title
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.level = keepsOnTop ? .floating : .normal
        let host = NSHostingView(rootView: content)
        host.safeAreaRegions = [] // use the space the title bar would have taken
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    private func placeBesideOthers(_ panel: NSWindow) {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let others = windows.keys.filter { if case .remote = $0 { true } else { false } }.count
        let x = area.maxX - CGFloat(others + 1) * (Style.panel.width + 16)
        panel.setFrameTopLeftPoint(NSPoint(x: max(x, area.minX + 16), y: area.maxY - 16))
    }

    // MARK: Closing

    /// Disconnects and closes this Apple TV's windows.
    func disconnect(_ name: String) {
        hub.close(name)
        closeWindows(of: name)
    }

    func forget(_ name: String) {
        hub.forget(name)
        closeWindows(of: name)
    }

    private func closeWindows(of name: String) {
        windows[.screen(name)]?.close()
        windows[.remote(name)]?.close()
        panels[name] = nil
        if hub.remotes.isEmpty { showChooser() }
    }

    /// Hides a remote. The Apple TV stays connected, unless it was still being paired.
    func closeRemote(_ name: String) { windows[.remote(name)]?.close() }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let kind = kind(of: window) else { return }
        remote(for: window)?.releaseAll()
        windows[kind] = nil
        switch kind {
        case .chooser: break
        case .screen(let name):
            screens[name]?.stop()
            screens[name] = nil
        case .remote(let name):
            switch hub.remote(named: name)?.phase {
            case .startingPairing, .enterPIN, .checkingPIN, .pairingFailed: hub.close(name)
            default: break
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let name = remote(for: notification.object as? NSWindow)?.name else { return }
        activeName = name
        defaults.set(name, forKey: Self.activeKey)
    }

    func windowDidResignKey(_ notification: Notification) { remote(for: notification.object as? NSWindow)?.releaseAll() }

    // MARK: Settings

    var keepsOnTop: Bool {
        get {
            access(keyPath: \.keepsOnTop)
            return defaults.object(forKey: Self.onTopKey) as? Bool ?? true
        }
        set {
            withMutation(keyPath: \.keepsOnTop) { defaults.set(newValue, forKey: Self.onTopKey) }
            for case let panel as NSPanel in windows.values { panel.level = newValue ? .floating : .normal }
        }
    }
}
