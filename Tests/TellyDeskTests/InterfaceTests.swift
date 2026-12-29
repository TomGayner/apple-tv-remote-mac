import AppKit
import CompanionCore
import FakeAppleTVKit
import Foundation
import SwiftUI
import Testing
@testable import TellyDesk

private final class MemoryStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: PairingCredentials] = [:]
    func load(device: String) -> PairingCredentials? { lock.withLock { items[device] } }
    func save(_ credentials: PairingCredentials, device: String) { lock.withLock { items[device] = credentials } }
    func delete(device: String) { lock.withLock { items[device] = nil } }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [URL] = []
    var urls: [URL] { lock.withLock { list } }
    func add(_ url: URL) { lock.withLock { list.append(url) } }
    func clear() { lock.withLock { list = [] } }
}

@MainActor
@Suite(.serialized) struct InterfaceTests {
    private let tv = FakeAppleTV()

    private func wait(_ what: Comment, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            try #require(ContinuousClock.now < deadline, what)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func makeWindows(pictures: AppPictures? = nil) -> Windows {
        var timing = RemoteController.Timing()
        timing.retryDelays = [.seconds(60)]
        let defaults = UserDefaults(suiteName: "ui-\(UUID())")!
        let hub = AppleTVHub(store: MemoryStore(), defaults: defaults, displayName: "Test", timing: timing)
        return Windows(hub: hub, pictures: pictures ?? AppPictures(folder: nil) { _ in throw URLError(.notConnectedToInternet) }, defaults: defaults)
    }

    private func connect(_ hub: AppleTVHub, _ name: String) async throws -> RemoteController {
        hub.found([AppleTVDevice(name: name, model: "AppleTV14,1", endpoint: try await tv.start())])
        let remote = hub.open(name)
        try await wait("PIN") { remote.phase == .enterPIN(name, wasWrong: false) }
        remote.submit(pin: "1234")
        try await wait("connected") { remote.isConnected && remote.apps != nil && remote.canMute }
        return remote
    }

    /// Set SNAPSHOT_DIR to save a picture of each state.
    private func snapshot(_ name: String, _ view: some View) async throws {
        guard let folder = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"] else { return }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: appearance)
            host.frame = NSRect(origin: .zero, size: Style.panel)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host // never ordered on screen
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let file = "\(name)-\(appearance == .aqua ? "light" : "dark").png"
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
        }
    }

    @Test func everyState() async throws {
        let windows = makeWindows(), hub = windows.hub, name = "Living Room", panel = PanelState()
        let view = RemotePanel(name: name, windows: windows, panel: panel)
        try await snapshot("0-looking", ChooserPanel(windows: windows))
        hub.found([AppleTVDevice(name: name, model: "AppleTV5,3", endpoint: try await tv.start())])
        try await snapshot("1-choosing", ChooserPanel(windows: windows))
        let remote = hub.open(name)
        try await wait("PIN") { remote.phase == .enterPIN(name, wasWrong: false) }
        remote.submit(pin: "0000")
        try await wait("wrong PIN") { remote.phase == .enterPIN(name, wasWrong: true) }
        try await snapshot("2-wrong-pin", view)
        remote.submit(pin: "1234")
        try await wait("connected") { remote.isConnected && remote.canMute && remote.apps != nil }
        try await snapshot("3-connected", view)
        panel.tab = .apps
        try await snapshot("4-apps", view)
        panel.tab = .remote
        tv.focusTextField("search")
        try await wait("typing") { remote.remoteText != nil }
        try await snapshot("5-typing", view)
        tv.dropConnections()
        try await wait("lost") { !remote.isConnected }
        try await snapshot("6-disconnected", view)
        tv.stop()
    }

    @Test func appSearch() {
        let apps = [TVApp(id: "a", name: "Apple Music"), TVApp(id: "b", name: "BBC iPlayer"), TVApp(id: "c", name: "Música Plus")]
        #expect(AppsView.matches("", in: apps) == apps)
        #expect(AppsView.matches("musi", in: apps).map(\.id) == ["a", "c"])
        #expect(AppsView.matches("play bbc", in: apps).map(\.id) == ["b"])
    }

    @Test func appPictures() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pictures-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }.tiffRepresentation!
        let reply = #"""
        {"results":[{"bundleId":"com.example.video","artworkUrl512":"https://is1-ssl.mzstatic.com/a.jpg"},
        {"bundleId":"com.example.elsewhere","artworkUrl512":"https://example.com/a.jpg"},
        {"bundleId":"com.example.plain","artworkUrl512":"http://is1-ssl.mzstatic.com/a.jpg"},
        {"bundleId":"com.example.uninvited","artworkUrl512":"https://is1-ssl.mzstatic.com/b.jpg"}]}
        """#
        let ids = ["com.example.video", "com.example.elsewhere", "com.example.plain", "com.apple.TVSettings", "../../escape", "a&country=x"]
        let asked = Asked()
        func pictures() -> AppPictures {
            AppPictures(folder: folder) { url in
                asked.add(url)
                return url.host() == "itunes.apple.com" ? Data(reply.utf8) : image
            }
        }
        let first = pictures()
        await first.load(ids.map { TVApp(id: $0, name: $0) })
        #expect(Set(first.images.keys) == ["com.example.video"])
        #expect(asked.urls.allSatisfy { ["itunes.apple.com", "is1-ssl.mzstatic.com"].contains($0.host()) && $0.scheme == "https" })
        let text = asked.urls.map(\.absoluteString).joined()
        #expect(!text.contains("escape") && !text.contains("TVSettings") && !text.contains("country=x"))

        asked.clear()
        let second = pictures() // as if the app were opened again
        await second.load([TVApp(id: "com.example.video", name: "Video")])
        #expect(second.images.count == 1 && asked.urls.isEmpty)
    }

    @Test func panels() async throws {
        let windows = makeWindows(), other = FakeAppleTV()
        windows.showMain()
        #expect(Set(windows.windows.keys) == [.chooser]) // nothing set up yet
        _ = try await connect(windows.hub, "Den")
        windows.hub.found(windows.hub.devices + [AppleTVDevice(name: "Attic", model: "AppleTV14,1", endpoint: try await other.start())])

        // One panel each, side by side, and the list makes way.
        windows.showRemote("Den")
        windows.showRemote("Attic")
        windows.showRemote("Den")
        #expect(Set(windows.windows.keys) == [.remote("Den"), .remote("Attic")])
        let den = try #require(windows.windows[.remote("Den")]), attic = try #require(windows.windows[.remote("Attic")])
        #expect(den.frame.size == Style.panel && den.level == .floating && den.canBecomeKey)
        #expect(!den.frame.intersects(attic.frame))
        #expect(windows.remote(for: den)?.name == "Den" && windows.remote(for: attic)?.name == "Attic")

        // ⌘F, twice in a row.
        windows.panels["Den"]?.search()
        #expect(windows.panels["Den"]?.tab == .apps && windows.panels["Den"]?.searches == 1)

        // Hiding a connected one keeps it connected. Closing one that's still being paired gives up.
        windows.closeRemote("Den")
        #expect(windows.hub.remote(named: "Den")?.isConnected == true)
        try await wait("PIN") { windows.hub.remote(named: "Attic")?.phase == .enterPIN("Attic", wasWrong: false) }
        windows.closeRemote("Attic")
        #expect(windows.windows.isEmpty && windows.hub.remotes.map(\.name) == ["Den"])

        windows.showMain()
        #expect(Set(windows.windows.keys) == [.remote("Den")])
        windows.disconnect("Den")
        #expect(Set(windows.windows.keys) == [.chooser] && windows.hub.remotes.isEmpty)
        windows.windows[.chooser]?.close()
        for name in ["Den", "Attic"] { NSWindow.removeFrame(usingName: "remote \(name)") }
        tv.stop()
        other.stop()
    }

    /// Keys and menus act on the Apple TV whose window is in use.
    @Test func windowsBelongToTheirAppleTV() async throws {
        let windows = makeWindows()
        let remote = try await connect(windows.hub, "Den")
        #expect(windows.active === remote && windows.remote(for: nil) == nil && windows.remote(for: NSWindow()) == nil)
        #expect(windows.keepsOnTop)
        windows.keepsOnTop = false
        #expect(!windows.keepsOnTop)
        tv.stop()
    }

    @Test func touchZones() {
        let size = NSSize(width: 200, height: 200)
        let expected: [(CGFloat, CGFloat, RemoteButton)] = [(100, 100, .select), (100, 8, .up), (100, 192, .down), (8, 100, .left), (192, 100, .right)]
        for (x, y, button) in expected { #expect(TouchView.button(at: NSPoint(x: x, y: y), in: size) == button) }
    }

    /// Clicks, a long press and a swipe, given straight to the touch view.
    @Test func mouse() async throws {
        let remote = try await connect(makeWindows().hub, "Den")

        let view = TouchView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.remote = remote
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, at time: TimeInterval = 0) -> NSEvent {
            // Window coordinates start at the bottom.
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 200 - y), modifierFlags: [], timestamp: time,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func buttons() -> [[Int64]] {
            tv.received.filter { $0.name == "_hidC" }.map { [$0.content["_hidC"]!.intValue!, $0.content["_hBtS"]!.intValue!] }
        }

        view.mouseDown(with: event(.leftMouseDown, 100, 100))
        view.mouseUp(with: event(.leftMouseUp, 100, 100))
        view.mouseDown(with: event(.leftMouseDown, 100, 5))
        view.mouseUp(with: event(.leftMouseUp, 100, 5))
        try await wait("select, then up") { buttons() == [[6, 1], [6, 2], [1, 1], [1, 2]] }

        view.mouseDown(with: event(.leftMouseDown, 100, 100))
        try await wait("held down") { buttons().count == 5 }
        view.mouseUp(with: event(.leftMouseUp, 100, 100))
        try await wait("let go") { buttons().suffix(2) == [[6, 1], [6, 2]] }

        view.mouseDown(with: event(.leftMouseDown, 50, 100, at: 1))
        view.mouseDragged(with: event(.leftMouseDragged, 80, 100, at: 1.02))
        view.mouseUp(with: event(.leftMouseUp, 80, 100, at: 1.1))
        try await wait("swipe") { tv.received.filter { $0.name == "_hidT" }.count == 2 }
        let phases = tv.received.filter { $0.name == "_hidT" }.map { $0.content["_tPh"]! }
        #expect(phases == [1, 4])
        #expect(buttons().count == 6) // a swipe is not a click
        tv.stop()
    }
}
