import AppKit
import CompanionCore
import Observation

/// Pictures for the apps on the Apple TV, which doesn't send its own. They come from Apple's App Store, so Apple is
/// asked about the apps' identifiers. The pictures are kept in the app's cache folder.
@MainActor
@Observable
final class AppPictures {
    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var requested: Set<String> = []
    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private let fetch: @Sendable (URL) async throws -> Data

    /// Apple's own apps, which the App Store doesn't list under these identifiers.
    static let symbols = [
        "com.apple.TVAppStore": "bag", "com.apple.Arcade": "gamecontroller.fill", "com.apple.TVHomeSharing": "rectangle.inset.filled.on.rectangle",
        "com.apple.TVMovies": "film", "com.apple.TVMusic": "music.note", "com.apple.TVPhotos": "photo.fill", "com.apple.TVSearch": "magnifyingglass",
        "com.apple.TVSettings": "gearshape.fill", "com.apple.TVWatchList": "tv.fill", "com.apple.TVShows": "tv", "com.apple.Sing": "music.mic",
        "com.apple.facetime": "video.fill", "com.apple.Fitness": "figure.run", "com.apple.podcasts": "antenna.radiowaves.left.and.right",
    ]

    init(folder: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("App Pictures"),
         fetch: @escaping @Sendable (URL) async throws -> Data = { try await AppPictures.download($0) }) {
        self.folder = folder
        self.fetch = fetch
    }

    func load(_ apps: [TVApp]) async {
        var wanted: [String] = []
        for id in apps.map(\.id) where Self.symbols[id] == nil && Self.isPlainIdentifier(id) && requested.insert(id).inserted {
            if let file = file(for: id), let image = NSImage(contentsOf: file) { images[id] = image } else { wanted.append(id) }
        }
        // Apps made for the TV have wide pictures; the rest fall back to their iPhone icon.
        for entity in ["tvSoftware", "software"] {
            for start in stride(from: 0, to: wanted.count, by: 40) {
                let batch = Array(wanted[start..<min(start + 40, wanted.count)])
                guard let url = Self.lookup(batch, entity: entity) else { continue }
                do {
                    let found = Self.pictures(in: try await fetch(url), wanted: Set(batch))
                    await withTaskGroup(of: (String, Data?).self) { group in
                        for (id, url) in found { group.addTask { [fetch] in (id, try? await fetch(url)) } }
                        for await (id, data) in group {
                            guard let data, let image = NSImage(data: data) else { continue }
                            images[id] = image
                            save(data, for: id)
                        }
                    }
                } catch {
                    batch.forEach { requested.remove($0) } // offline: try again next time
                }
            }
            wanted.removeAll { images[$0] != nil }
        }
    }

    // MARK: The App Store

    /// Identifiers come from the network, and end up in a web address and a file name.
    nonisolated static func isPlainIdentifier(_ id: String) -> Bool {
        id.count < 200 && !id.hasPrefix(".") && !id.isEmpty && id.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "." || $0 == "-" || $0 == "_")
        }
    }

    nonisolated static func lookup(_ ids: [String], entity: String, country: String? = Locale.current.region?.identifier) -> URL? {
        guard !ids.isEmpty else { return nil }
        var parts = URLComponents(string: "https://itunes.apple.com/lookup")!
        parts.queryItems = [.init(name: "bundleId", value: ids.joined(separator: ",")), .init(name: "entity", value: entity),
                            .init(name: "country", value: (country ?? "us").lowercased())]
        return parts.url
    }

    /// Only the apps asked about, and only pictures on Apple's own servers.
    nonisolated static func pictures(in reply: Data, wanted: Set<String>) -> [String: URL] {
        struct Reply: Decodable {
            struct App: Decodable { let bundleId: String?, artworkUrl512: String?, artworkUrl100: String? }
            let results: [App]
        }
        guard let apps = try? JSONDecoder().decode(Reply.self, from: reply).results else { return [:] }
        var found: [String: URL] = [:]
        for app in apps {
            guard let id = app.bundleId, wanted.contains(id), let url = (app.artworkUrl512 ?? app.artworkUrl100).flatMap(URL.init(string:)),
                  url.scheme == "https", url.host()?.hasSuffix(".mzstatic.com") == true else { continue }
            found[id] = url
        }
        return found
    }

    private nonisolated static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral // no cookies, nothing kept
        settings.timeoutIntervalForRequest = 15
        return URLSession(configuration: settings)
    }()

    nonisolated static func download(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 5_000_000 else { throw URLError(.badServerResponse) }
        return data
    }

    private func file(for id: String) -> URL? { folder?.appendingPathComponent(id + ".image") }

    private func save(_ data: Data, for id: String) {
        guard let folder, let file = file(for: id) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file)
    }
}
