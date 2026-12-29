import Foundation
import Observation

/// Finds Apple TVs and keeps a separate connection to each one the user has opened.
@MainActor
@Observable
public final class AppleTVHub {
    /// Everything currently on the network.
    public private(set) var devices: [AppleTVDevice] = []
    /// The Apple TVs in use, in the order they were opened.
    public private(set) var remotes: [RemoteController] = []
    /// True once we've looked for a while.
    public private(set) var searchIsTakingLong = false
    public private(set) var localNetworkDenied = false

    private let store: CredentialStore
    private let defaults: UserDefaults
    private let displayName: String
    private let timing: RemoteController.Timing
    private var browser: AppleTVBrowser?
    private var patience: Task<Void, Never>?

    private static let rememberedKey = "connectedAppleTVs"
    /// Used by versions that connected to one Apple TV at a time.
    private static let oldKey = "lastAppleTV"

    public init(store: CredentialStore = KeychainStore(), defaults: UserDefaults = .standard, displayName: String,
                timing: RemoteController.Timing = .init()) {
        self.store = store
        self.defaults = defaults
        self.displayName = displayName
        self.timing = timing
        for name in remembered { _ = add(name) }
    }

    /// Apple TVs to connect to when the app opens.
    public var remembered: [String] {
        defaults.stringArray(forKey: Self.rememberedKey) ?? defaults.string(forKey: Self.oldKey).map { [$0] } ?? []
    }

    /// Everything on the network or in use, by name.
    public var names: [String] {
        Set(devices.map(\.name)).union(remotes.map(\.name)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public func remote(named name: String) -> RemoteController? { remotes.first { $0.name == name } }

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
        for device in devices { remote(named: device.name)?.found(device) }
    }

    // MARK: Using

    /// Connects to an Apple TV as well as any others in use. Pairs first if it's new.
    @discardableResult
    public func open(_ name: String) -> RemoteController {
        if let remote = remote(named: name) { return remote }
        let remote = add(name)
        remote.mayPair = true
        if let device = devices.first(where: { $0.name == name }) { remote.found(device) }
        return remote
    }

    private func add(_ name: String) -> RemoteController {
        let remote = RemoteController(name: name, store: store, displayName: displayName, timing: timing)
        remote.onConnected = { [weak self] in
            guard let self, !remembered.contains(name) || defaults.object(forKey: Self.rememberedKey) == nil else { return }
            defaults.set(remembered.filter { $0 != name } + [name], forKey: Self.rememberedKey)
        }
        remotes.append(remote)
        return remote
    }

    /// Disconnects, and stays disconnected until it's opened again. The pairing is kept.
    public func close(_ name: String) {
        remote(named: name)?.stop()
        remotes.removeAll { $0.name == name }
        defaults.set(remembered.filter { $0 != name }, forKey: Self.rememberedKey)
    }

    /// Disconnects and deletes this Mac's saved pairing.
    public func forget(_ name: String) {
        close(name)
        try? store.delete(device: name)
    }

    public func reconnectNow() { remotes.forEach { $0.reconnectNow() } }
    public func releaseAll() { remotes.forEach { $0.releaseAll() } }
}
