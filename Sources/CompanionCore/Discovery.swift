import Foundation
import Network

public struct AppleTVDevice: Identifiable, Equatable, Sendable {
    public var name: String
    public var model: String
    public var endpoint: NWEndpoint
    public var id: String { name }

    public init(name: String, model: String, endpoint: NWEndpoint) {
        self.name = name
        self.model = model
        self.endpoint = endpoint
    }

    public var modelName: String {
        switch model {
        case "AppleTV5,3": "Apple TV HD"
        case "AppleTV6,2": "Apple TV 4K"
        case "AppleTV11,1": "Apple TV 4K (2nd generation)"
        case "AppleTV14,1": "Apple TV 4K (3rd generation)"
        default: "Apple TV"
        }
    }
}

/// Finds Apple TVs with Bonjour. Macs, iPads and HomePods advertise the same service and are left out.
@MainActor
public final class AppleTVBrowser {
    public enum Update { case devices([AppleTVDevice]), denied, failed }
    public static let serviceType = "_companion-link._tcp"

    public var onUpdate: ((Update) -> Void)?
    private var browser: NWBrowser?

    public init() {}

    public func start() {
        stop()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: NWParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let devices = Self.devices(in: results)
            Task { @MainActor in self?.report(.devices(devices), from: browser) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            let update: Update
            switch state {
            case .waiting(let error), .failed(let error): update = error.isLocalNetworkDenial ? .denied : .failed
            default: return
            }
            Task { @MainActor in self?.report(update, from: browser) }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }

    private func report(_ update: Update, from source: NWBrowser) {
        if source === browser { onUpdate?(update) }
    }

    private nonisolated static func devices(in results: Set<NWBrowser.Result>) -> [AppleTVDevice] {
        var found: [String: AppleTVDevice] = [:]
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                  let model = record["rpMd"], model.hasPrefix("AppleTV") else { continue }
            found[name] = AppleTVDevice(name: name, model: model, endpoint: result.endpoint)
        }
        return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
