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

    private func makeRemote() -> RemoteController {
        var timing = RemoteController.Timing()
        timing.retryDelays = [.seconds(60)]
        return RemoteController(store: MemoryStore(), defaults: UserDefaults(suiteName: "ui-\(UUID())")!, displayName: "Test", timing: timing)
    }

    /// Set SNAPSHOT_DIR to save a picture of each state.
    private func snapshot(_ name: String, _ remote: RemoteController) async throws {
        guard let folder = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"] else { return }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let host = NSHostingView(rootView: RemoteWindow(remote: remote))
            host.appearance = NSAppearance(named: appearance)
            host.frame = NSRect(x: 0, y: 0, width: 252, height: 610)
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
        let remote = makeRemote()
        try await snapshot("1-searching", remote)
        let device = AppleTVDevice(name: "Living Room", model: "AppleTV5,3", endpoint: try await tv.start())
        remote.found([device])
        try await snapshot("2-choosing", remote)
        remote.choose(device)
        try await wait("PIN") { remote.phase == .enterPIN("Living Room", wasWrong: false) }
        remote.submit(pin: "0000")
        try await wait("wrong PIN") { remote.phase == .enterPIN("Living Room", wasWrong: true) }
        try await snapshot("3-wrong-pin", remote)
        remote.submit(pin: "1234")
        try await wait("connected") { remote.isConnected && remote.canMute }
        try await snapshot("4-connected", remote)
        tv.focusTextField("search")
        try await wait("typing") { remote.remoteText != nil }
        try await snapshot("5-typing", remote)
        tv.dropConnections()
        try await wait("lost") { !remote.isConnected }
        try await snapshot("6-disconnected", remote)
        tv.stop()
    }

    @Test func touchZones() {
        let size = NSSize(width: 200, height: 200)
        let expected: [(CGFloat, CGFloat, RemoteButton)] = [(100, 100, .select), (100, 8, .up), (100, 192, .down), (8, 100, .left), (192, 100, .right)]
        for (x, y, button) in expected { #expect(TouchView.button(at: NSPoint(x: x, y: y), in: size) == button) }
    }

    /// Clicks, a long press and a swipe, given straight to the touch view.
    @Test func mouse() async throws {
        let remote = makeRemote()
        let device = AppleTVDevice(name: "Den", model: "AppleTV5,3", endpoint: try await tv.start())
        remote.choose(device)
        try await wait("PIN") { remote.phase == .enterPIN("Den", wasWrong: false) }
        remote.submit(pin: "1234")
        try await wait("connected") { remote.isConnected }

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
