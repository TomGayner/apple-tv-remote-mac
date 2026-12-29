import FakeAppleTVKit
import Foundation
import Network
import Testing
@testable import CompanionCore

final class MemoryStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: PairingCredentials] = [:]
    func load(device: String) -> PairingCredentials? { lock.withLock { items[device] } }
    func save(_ credentials: PairingCredentials, device: String) { lock.withLock { items[device] = credentials } }
    func delete(device: String) { lock.withLock { items[device] = nil } }
}

/// The whole protocol over a real local socket.
@Suite struct ClientTests {
    private func paired() async throws -> (FakeAppleTV, NWEndpoint, PairingCredentials) {
        let tv = FakeAppleTV(pin: "0427")
        let endpoint = try await tv.start()
        let client = CompanionClient(endpoint: endpoint)
        try await client.open()
        try await client.beginPairing()
        let credentials = try await client.finishPairing(pin: "0427", displayName: "Test Mac")
        await client.close()
        return (tv, endpoint, credentials)
    }

    @Test func pairVerifyAndPressAButton() async throws {
        let (tv, endpoint, credentials) = try await paired()
        #expect(tv.pairedCount == 1)
        let client = CompanionClient(endpoint: endpoint)
        try await client.open()
        try await client.verify(credentials)
        try await client.startSession(clientID: credentials.clientID, displayName: "Test Mac")
        try await client.send(.menu, pressed: true)
        try await client.send(.menu, pressed: false)
        try await client.touch(.began, x: -5, y: 2000)
        #expect(try await client.volume() == 0.5)
        let buttons = tv.received.filter { $0.name == "_hidC" }.map(\.content)
        #expect(buttons == [["_hBtS": 1, "_hidC": 5], ["_hBtS": 2, "_hidC": 5]])
        let touch = try #require(tv.received.first { $0.name == "_hidT" }?.content)
        #expect(touch["_cx"] == 0 && touch["_cy"] == 1000 && touch["_tPh"] == 1)
        await client.endSession()
        let stop = try #require(tv.received.last { $0.name == "_sessionStop" })
        #expect(UInt64(bitPattern: stop.content["_sid"]!.intValue!) >> 32 == 4_000_000_000)
        tv.stop()
    }

    @Test func wrongPIN() async throws {
        let tv = FakeAppleTV(pin: "1234")
        let client = CompanionClient(endpoint: try await tv.start())
        try await client.open()
        try await client.beginPairing()
        await #expect(throws: CompanionError.authenticationFailed) { try await client.finishPairing(pin: "9999", displayName: "x") }
        #expect(tv.pairedCount == 0)
        tv.stop()
    }

    @Test func forgottenPairingAndImpostor() async throws {
        let (tv, endpoint, credentials) = try await paired()
        tv.forgetPairings()
        let client = CompanionClient(endpoint: endpoint)
        try await client.open()
        await #expect(throws: CompanionError.authenticationFailed) { try await client.verify(credentials) }
        tv.stop()

        let other = FakeAppleTV()
        let wrong = CompanionClient(endpoint: try await other.start())
        try await wrong.open()
        await #expect(throws: CompanionError.badSignature) { try await wrong.verify(credentials) }
        other.stop()
    }

    @Test func unreachableAndSilent() async throws {
        let (tv, endpoint, credentials) = try await paired()
        let client = CompanionClient(endpoint: endpoint, timeout: .milliseconds(300))
        try await client.open()
        try await client.verify(credentials)
        tv.setIgnoresCommands(true)
        await #expect(throws: CompanionError.timedOut) { try await client.send(.home, pressed: true) }
        tv.stop()
        // Nothing listens on port 1. The pretend TV's own port may be reused straight away by another test.
        let gone = CompanionClient(endpoint: .hostPort(host: "127.0.0.1", port: 1), timeout: .seconds(2))
        await #expect(throws: CompanionError.self) { try await gone.open() }
    }
}

@MainActor
@Suite struct ControllerTests {
    private let store = MemoryStore()
    private let defaults: UserDefaults

    init() {
        let suite = "test-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeHub() -> AppleTVHub {
        var timing = RemoteController.Timing()
        timing.retryDelays = [.milliseconds(50)]
        timing.requestTimeout = .milliseconds(800)
        timing.tapLength = .milliseconds(1)
        return AppleTVHub(store: store, defaults: defaults, displayName: "Test Mac", timing: timing)
    }

    private func wait(_ what: Comment, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            try #require(ContinuousClock.now < deadline, what)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func connect(_ hub: AppleTVHub, _ name: String) async throws -> RemoteController {
        let remote = hub.open(name)
        try await wait("PIN prompt") { remote.phase == .enterPIN(name, wasWrong: false) }
        remote.submit(pin: "1234")
        try await wait("connected") { remote.isConnected }
        return remote
    }

    private func connected(_ tv: FakeAppleTV) async throws -> (RemoteController, AppleTVHub) {
        let hub = makeHub()
        hub.found([AppleTVDevice(name: "Den", model: "AppleTV5,3", endpoint: try await tv.start())])
        return (try await connect(hub, "Den"), hub)
    }

    @Test func wrongPINThenRightOneThenRemembered() async throws {
        let tv = FakeAppleTV()
        let device = AppleTVDevice(name: "Den", model: "AppleTV5,3", endpoint: try await tv.start())
        let hub = makeHub()
        hub.found([device])
        #expect(hub.remotes.isEmpty && hub.names == ["Den"]) // nothing happens until the user picks one
        let remote = hub.open("Den")
        try await wait("PIN prompt") { remote.phase == .enterPIN("Den", wasWrong: false) }
        #expect(hub.remembered.isEmpty)
        remote.submit(pin: "0000")
        try await wait("second prompt") { remote.phase == .enterPIN("Den", wasWrong: true) }
        remote.submit(pin: "1234")
        try await wait("connected") { remote.isConnected }

        let next = makeHub() // as if the app were opened again
        next.found([device])
        try await wait("connected without a PIN") { next.remote(named: "Den")?.isConnected == true }
        tv.stop()
    }

    @Test func severalAtOnce() async throws {
        let first = FakeAppleTV(), second = FakeAppleTV()
        let devices = [AppleTVDevice(name: "Den", model: "AppleTV5,3", endpoint: try await first.start()),
                       AppleTVDevice(name: "Attic", model: "AppleTV14,1", endpoint: try await second.start())]
        let hub = makeHub()
        hub.found(devices)
        let den = try await connect(hub, "Den"), attic = try await connect(hub, "Attic")
        #expect(den.isConnected && hub.open("Den") === den)
        #expect(hub.names == ["Attic", "Den"])

        // Each remote controls its own TV only.
        den.tap(.up)
        attic.tap(.down)
        func codes(_ tv: FakeAppleTV) -> [Int64] { tv.received.filter { $0.name == "_hidC" }.map { $0.content["_hidC"]!.intValue! } }
        try await wait("both pressed") { codes(first).count == 2 && codes(second).count == 2 }
        #expect(codes(first) == [1, 1] && codes(second) == [2, 2])
        second.sendPowerState(awake: false)
        try await wait("one asleep") { attic.isAwake == false }
        #expect(den.isAwake == true)

        // Trouble with one leaves the other alone.
        first.setIgnoresCommands(true)
        den.tap(.up)
        try await wait("one lost") { !den.isConnected }
        #expect(attic.isConnected)
        first.setIgnoresCommands(false)
        try await wait("one back") { den.isConnected }

        // Both come back when the app is opened again. A closed one stays closed, but is still paired.
        let next = makeHub()
        next.found(devices)
        try await wait("both reconnected") { next.remotes.count == 2 && next.remotes.allSatisfy(\.isConnected) }
        next.close("Den")
        #expect(makeHub().remotes.map(\.name) == ["Attic"])
        let again = next.open("Den")
        try await wait("no PIN needed") { again.isConnected }
        first.stop()
        second.stop()
    }

    /// Versions up to 1.1 remembered one Apple TV under another name.
    @Test func keepsTheAppleTVFromOlderVersions() async throws {
        let tv = FakeAppleTV()
        let (_, hub) = try await connected(tv)
        defaults.removeObject(forKey: "connectedAppleTVs")
        defaults.set("Den", forKey: "lastAppleTV")
        let updated = makeHub()
        updated.found(hub.devices)
        try await wait("connected") { updated.remote(named: "Den")?.isConnected == true }
        updated.close("Den")
        #expect(makeHub().remotes.isEmpty)
        tv.stop()
    }

    /// Opening the app must never put a PIN on someone's TV by itself.
    @Test func doesNotPairByItself() async throws {
        let tv = FakeAppleTV()
        defaults.set(["Den"], forKey: "connectedAppleTVs")
        let hub = makeHub()
        hub.found([AppleTVDevice(name: "Den", model: "AppleTV5,3", endpoint: try await tv.start())])
        #expect(hub.remote(named: "Den")?.phase == .needsPairing("Den"))
        tv.stop()
    }

    @Test func controlsArriveInOrder() async throws {
        let tv = FakeAppleTV()
        let (remote, _) = try await connected(tv)
        let order: [RemoteButton] = [.up, .down, .left, .right, .select, .menu, .home, .playPause, .volumeUp, .volumeDown]
        order.forEach(remote.tap)
        remote.setPower(on: false)
        try await wait("all buttons") { tv.received.filter { $0.name == "_hidC" }.count == 21 }
        let codes = tv.received.filter { $0.name == "_hidC" }.map { [$0.content["_hidC"]!.intValue!, $0.content["_hBtS"]!.intValue!] }
        #expect(codes == order.flatMap { [[$0.rawValue, 1], [$0.rawValue, 2]] } + [[12, 2]])

        try await wait("volume control") { remote.canMute }
        remote.toggleMute()
        try await wait("muted") { remote.isMuted }
        #expect(tv.volume == 0)
        remote.toggleMute()
        try await wait("unmuted") { !remote.isMuted }
        #expect(tv.volume == 0.5)
        tv.sendPowerState(awake: false)
        try await wait("asleep") { remote.isAwake == false }
        tv.stop()
    }

    @Test func listsAndOpensApps() async throws {
        let tv = FakeAppleTV()
        let (remote, _) = try await connected(tv)
        try await wait("apps") { remote.apps != nil }
        #expect(remote.apps?.map(\.name) == ["Photos", "Settings", "Video"])
        remote.open(TVApp(id: "com.example.video", name: "Video"))
        try await wait("opened") { tv.received.last { $0.name == "_launchApp" }?.content == ["_bundleID": "com.example.video"] }
        #expect(remote.notice == nil)
        remote.open(TVApp(id: "com.example.deleted", name: "Gone"))
        try await wait("refused") { remote.notice == "Couldn’t open Gone." }
        tv.dropConnections()
        try await wait("list cleared") { remote.apps == nil }
        tv.stop()
    }

    @Test func heldButtonIsReleased() async throws {
        let tv = FakeAppleTV()
        let (remote, _) = try await connected(tv)
        remote.setPressed(.right, true)
        remote.setPressed(.right, true) // key repeat
        remote.releaseAll()
        try await wait("press and release") { tv.received.filter { $0.name == "_hidC" }.count == 2 }
        tv.stop()
    }

    @Test func typing() async throws {
        let tv = FakeAppleTV()
        let (remote, _) = try await connected(tv)
        #expect(remote.remoteText == nil)
        tv.focusTextField("old")
        try await wait("field focused") { remote.remoteText == "old" }
        remote.setText("Bj")
        remote.setText("Björk 🎬")
        try await wait("text replaced") { tv.text == "Björk 🎬" }
        #expect(tv.received.filter { $0.name == "_tiC" }.count == 2) // one clear, one insert: the first edit was superseded
        tv.focusTextField(nil)
        try await wait("field gone") { remote.remoteText == nil }
        tv.stop()
    }

    @Test func reconnectsAfterADrop() async throws {
        let tv = FakeAppleTV()
        let (remote, _) = try await connected(tv)
        tv.dropConnections()
        try await wait("noticed") { !remote.isConnected }
        try await wait("back") { remote.isConnected }
        tv.setIgnoresCommands(true) // looks alive, but nothing answers
        remote.tap(.up)
        try await wait("noticed silence") { !remote.isConnected }
        tv.setIgnoresCommands(false)
        try await wait("back again") { remote.isConnected }
        tv.stop()
    }

    @Test func forgottenByTheTV() async throws {
        let tv = FakeAppleTV()
        let (remote, hub) = try await connected(tv)
        tv.forgetPairings()
        tv.dropConnections()
        try await wait("asks to pair") { remote.phase == .needsPairing("Den") }
        remote.pairAgain()
        try await wait("PIN prompt") { remote.phase == .enterPIN("Den", wasWrong: false) }
        remote.submit(pin: "1234")
        try await wait("connected") { remote.isConnected }
        hub.forget("Den")
        #expect(store.load(device: "Den") == nil && hub.remembered.isEmpty && hub.remotes.isEmpty)
        tv.stop()
    }
}
