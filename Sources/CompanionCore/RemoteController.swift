import Foundation
import Observation

/// The app's brain: finds the Apple TV, pairs, stays connected, and sends what the user does in order.
@MainActor
@Observable
public final class RemoteController {
    public enum Phase: Equatable, Sendable {
        /// Looking for the Apple TV used last time, or for any at all.
        case searching
        case choosing
        case startingPairing(String)
        case enterPIN(String, wasWrong: Bool)
        case checkingPIN(String)
        case pairingFailed(String, reason: String)
        case connecting(String)
        case connected(String)
        case disconnected(String, reason: String)
        /// The Apple TV no longer accepts this Mac.
        case needsPairing(String)
    }

    public struct Timing: Sendable {
        public var searchPatience = Duration.seconds(6)
        public var retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30)]
        public var requestTimeout = Duration.seconds(6)
        public var tapLength = Duration.milliseconds(40)
        public init() {}
    }

    private enum Action {
        case button(RemoteButton, pressed: Bool), touch(TouchEvent), text(String), toggleMute
    }

    public private(set) var phase = Phase.searching
    public private(set) var devices: [AppleTVDevice] = []
    /// True once we've looked for a while without finding the Apple TV we want.
    public private(set) var searchIsTakingLong = false
    public private(set) var localNetworkDenied = false
    /// Text of the field focused on the TV; nil when no field has focus.
    public private(set) var remoteText: String?
    public private(set) var canMute = false
    public private(set) var isMuted = false
    /// nil until the Apple TV tells us.
    public private(set) var isAwake: Bool?
    public private(set) var notice: String?

    private let store: CredentialStore
    private let defaults: UserDefaults
    private let displayName: String
    private let timing: Timing
    private var browser: AppleTVBrowser?
    private var client: CompanionClient?
    private var target: AppleTVDevice?
    private var work: Task<Void, Never>?
    private var patience: Task<Void, Never>?
    private var textDebounce: Task<Void, Never>?
    private var failures = 0
    private var volumeBeforeMute: Double?
    private var pressed: Set<RemoteButton> = []
    private let actions: AsyncStream<Action>
    private let enqueue: AsyncStream<Action>.Continuation

    private static let lastDeviceKey = "lastAppleTV"

    public init(store: CredentialStore = KeychainStore(), defaults: UserDefaults = .standard, displayName: String, timing: Timing = .init()) {
        self.store = store
        self.defaults = defaults
        self.displayName = displayName
        self.timing = timing
        (actions, enqueue) = AsyncStream.makeStream()
        Task { [weak self, actions] in
            for await action in actions { await self?.perform(action) }
        }
    }

    public var isConnected: Bool { if case .connected = phase { true } else { false } }
    public var rememberedDevice: String? { defaults.string(forKey: Self.lastDeviceKey) }

    // MARK: Finding

    public func start() {
        let browser = AppleTVBrowser()
        browser.onUpdate = { [weak self] update in
            switch update {
            case .devices(let devices):
                self?.localNetworkDenied = false
                self?.found(devices)
            case .denied: self?.localNetworkDenied = true
            case .failed: self?.searchIsTakingLong = true
            }
        }
        self.browser = browser
        browser.start()
        waitPatiently()
    }

    public func searchAgain() {
        localNetworkDenied = false
        browser?.start()
        if case .choosing = phase { phase = .searching }
        waitPatiently()
    }

    private func waitPatiently() {
        searchIsTakingLong = false
        patience?.cancel()
        patience = Task { [timing] in
            try? await Task.sleep(for: timing.searchPatience)
            if !Task.isCancelled { self.searchIsTakingLong = true }
        }
    }

    /// Called with everything currently on the network.
    public func found(_ devices: [AppleTVDevice]) {
        self.devices = devices
        switch phase {
        case .searching:
            if let remembered = rememberedDevice {
                if let device = devices.first(where: { $0.name == remembered }) { choose(device) }
            } else if !devices.isEmpty {
                phase = .choosing
            }
        case .choosing where devices.isEmpty: phase = .searching
        case .disconnected(let name, _):
            // It's back: no need to sit out the rest of the retry delay.
            if let device = devices.first(where: { $0.name == name }), device != target || failures > 1 { connect(to: device) }
        default: break
        }
    }

    public func choose(_ device: AppleTVDevice) {
        do {
            if try store.load(device: device.name) != nil { connect(to: device) } else { pair(with: device) }
        } catch {
            target = device
            phase = .pairingFailed(device.name, reason: "The saved pairing couldn’t be read from the Keychain. Allow access when macOS asks, or pair again.")
        }
    }

    /// Leaves the current Apple TV and shows the list.
    public func chooseAnother() {
        disconnect()
        target = nil
        defaults.removeObject(forKey: Self.lastDeviceKey)
        phase = devices.isEmpty ? .searching : .choosing
        waitPatiently()
    }

    /// Deletes this Mac's saved pairing.
    public func forgetCurrentDevice() {
        if let name = target?.name { try? store.delete(device: name) }
        chooseAnother()
    }

    // MARK: Pairing

    public func pairAgain() { if let target { pair(with: target) } }

    private func pair(with device: AppleTVDevice, afterWrongPIN: Bool = false) {
        disconnect()
        target = device
        phase = .startingPairing(device.name)
        let client = makeClient(device)
        work = Task {
            do {
                try await client.open()
                try await client.beginPairing()
                guard !Task.isCancelled else { return }
                phase = .enterPIN(device.name, wasWrong: afterWrongPIN)
                for await event in client.events where event == .closed {
                    if case .enterPIN = phase { fail(device, "Pairing was cancelled on the Apple TV, or it stopped responding.") }
                }
            } catch {
                if !Task.isCancelled { fail(device, Self.explain(error)) }
            }
        }
    }

    public func submit(pin: String) {
        guard case .enterPIN(let name, _) = phase, let client, let device = target else { return }
        phase = .checkingPIN(name)
        work?.cancel()
        work = Task {
            do {
                let credentials = try await client.finishPairing(pin: pin, displayName: displayName)
                guard !Task.isCancelled else { return }
                await client.close()
                try store.save(credentials, device: device.name)
                connect(to: device)
            } catch CompanionError.authenticationFailed {
                // Each attempt needs a fresh PIN, so ask for one straight away.
                if !Task.isCancelled { pair(with: device, afterWrongPIN: true) }
            } catch let error as KeychainStore.Failure {
                fail(device, "Paired, but the Keychain wouldn’t save it (error \(error.status)).")
            } catch {
                if !Task.isCancelled { fail(device, Self.explain(error)) }
            }
        }
    }

    private func fail(_ device: AppleTVDevice, _ reason: String) {
        disconnect()
        phase = .pairingFailed(device.name, reason: reason)
    }

    // MARK: Connecting

    private func makeClient(_ device: AppleTVDevice) -> CompanionClient {
        let client = CompanionClient(endpoint: device.endpoint, timeout: timing.requestTimeout)
        self.client = client
        return client
    }

    private func disconnect() {
        work?.cancel()
        work = nil
        textDebounce?.cancel()
        if let client { Task { await client.endSession() } }
        client = nil
        pressed = []
        remoteText = nil
        canMute = false
        isMuted = false
        volumeBeforeMute = nil
        isAwake = nil
        notice = nil
    }

    private func connect(to device: AppleTVDevice) {
        disconnect()
        if target?.name != device.name { failures = 0 }
        target = device
        let credentials: PairingCredentials
        do {
            guard let saved = try store.load(device: device.name) else { return phase = .needsPairing(device.name) }
            credentials = saved
        } catch {
            return phase = .pairingFailed(device.name, reason: "The saved pairing couldn’t be read from the Keychain. Allow access when macOS asks, or pair again.")
        }
        defaults.set(device.name, forKey: Self.lastDeviceKey)
        phase = .connecting(device.name)
        let client = makeClient(device)
        work = Task {
            do {
                try await client.open()
                try await client.verify(credentials)
                try await client.startSession(clientID: credentials.clientID, displayName: displayName)
                guard !Task.isCancelled else { return }
                failures = 0
                phase = .connected(device.name)
                for await event in client.events {
                    guard !Task.isCancelled else { return }
                    handle(event)
                }
                if !Task.isCancelled { lost(device, "The connection was lost.") }
            } catch CompanionError.authenticationFailed {
                if !Task.isCancelled { rejected(device) }
            } catch CompanionError.badSignature {
                if !Task.isCancelled { rejected(device) }
            } catch {
                if !Task.isCancelled { lost(device, Self.explain(error)) }
            }
        }
    }

    private func rejected(_ device: AppleTVDevice) {
        disconnect()
        phase = .needsPairing(device.name)
    }

    private func lost(_ device: AppleTVDevice, _ reason: String) {
        disconnect()
        phase = .disconnected(device.name, reason: reason)
        let delay = timing.retryDelays[min(failures, timing.retryDelays.count - 1)]
        failures += 1
        work = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            connect(to: devices.first { $0.name == device.name } ?? device)
        }
    }

    /// Tries now rather than waiting, for example when the Mac wakes up.
    public func reconnectNow() {
        guard let target else { return }
        switch phase {
        case .connected, .connecting, .disconnected:
            failures = 0
            connect(to: devices.first { $0.name == target.name } ?? target)
        default: break
        }
    }

    private func handle(_ event: CompanionClient.Event) {
        switch event {
        case .textInput(let session): remoteText = session?.text
        case .volumeControl(let available): canMute = available
        case .awake(let awake): isAwake = awake
        case .closed: break
        }
    }

    static func explain(_ error: Error) -> String {
        switch error as? CompanionError {
        case .localNetworkDenied: "macOS is blocking local network access for this app."
        case .timedOut: "The Apple TV didn’t answer."
        case .tooManyRemotes: "The Apple TV has too many paired remotes. Remove one in its Settings, then try again."
        case .tryLater(let seconds?): "Too many attempts. The Apple TV asks you to wait \(seconds) seconds."
        case .tryLater(nil): "Too many attempts. Wait a few minutes, or restart the Apple TV, then try again."
        case .network(let text): text
        case .closed, .notConnected: "The connection was closed."
        case .badSignature: "The Apple TV couldn’t prove its identity."
        default: "The Apple TV sent something unexpected."
        }
    }

    // MARK: Controls

    /// Press and release, for holding a button down.
    public func setPressed(_ button: RemoteButton, _ isPressed: Bool) {
        guard isConnected else { return }
        if isPressed {
            if pressed.insert(button).inserted { enqueue.yield(.button(button, pressed: true)) }
        } else if pressed.remove(button) != nil {
            enqueue.yield(.button(button, pressed: false))
        }
    }

    public func tap(_ button: RemoteButton) {
        setPressed(button, true)
        setPressed(button, false)
    }

    /// Lets go of everything, for when the window loses the keyboard mid-press.
    public func releaseAll() { pressed.forEach { setPressed($0, false) } }

    public func touch(_ events: [TouchEvent]) { if isConnected { events.forEach { enqueue.yield(.touch($0)) } } }

    public func toggleMute() { if isConnected, canMute { enqueue.yield(.toggleMute) } }

    public func togglePower() { setPower(on: isAwake == false) }

    public func setPower(on: Bool) {
        // These two act on release and have no press.
        if isConnected { enqueue.yield(.button(on ? .wake : .sleep, pressed: false)) }
    }

    /// Replaces the TV's text, a moment after the user stops typing.
    public func setText(_ text: String, immediately: Bool = false) {
        guard isConnected, remoteText != nil else { return }
        textDebounce?.cancel()
        if immediately {
            enqueue.yield(.text(text))
            return
        }
        textDebounce = Task {
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { enqueue.yield(.text(text)) }
        }
    }

    private func perform(_ action: Action) async {
        guard let client, isConnected else { return }
        do {
            switch action {
            case .button(let button, let isPressed):
                try await client.send(button, pressed: isPressed)
                // Very short presses can be missed.
                if isPressed { try? await Task.sleep(for: timing.tapLength) }
                if button == .volumeUp || button == .volumeDown { isMuted = false }
            case .touch(let event): try await client.touch(event.phase, x: event.x, y: event.y)
            case .text(let text): _ = try await client.replaceText(text)
            case .toggleMute:
                if isMuted {
                    try await client.setVolume(volumeBeforeMute ?? 0.3)
                    isMuted = false
                } else {
                    volumeBeforeMute = try await client.volume()
                    try await client.setVolume(0)
                    isMuted = true
                }
            }
            notice = nil
        } catch CompanionError.commandFailed(_) {
            notice = "The Apple TV didn’t accept that."
        } catch CompanionError.timedOut {
            // No answer to a button press means the connection is dead even if it hasn't closed.
            await client.close()
        } catch {}
    }
}
