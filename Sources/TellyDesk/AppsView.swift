import CompanionCore
import SwiftUI

/// The apps on the Apple TV, as tiles. Return opens the first match.
struct AppsView: View {
    let remote: RemoteController
    let pictures: AppPictures
    let panel: PanelState
    @State private var search = ""
    @FocusState private var isSearching: Bool

    static func matches(_ search: String, in apps: [TVApp]) -> [TVApp] {
        let words = search.split(separator: " ")
        return apps.filter { app in words.allSatisfy { app.name.localizedStandardContains($0) } }
    }

    var body: some View {
        VStack(spacing: 8) {
            TextField("Search", text: $search)
                .textFieldStyle(.plain)
                .font(.callout)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.quaternary.opacity(0.6), in: .capsule)
                .focused($isSearching)
                .onSubmit { if !search.isEmpty, let first = found.first { open(first) } }
                .onExitCommand {
                    search = ""
                    isSearching = false
                }
                .help("Search apps (⌘F)")
            if remote.apps == nil {
                Group {
                    if remote.appsUnavailable { Text("The Apple TV didn’t share its list of apps.") } else { ProgressView() }
                }
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if found.isEmpty {
                Text("No matching apps").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 10) {
                        ForEach(found) { app in
                            Button { open(app) } label: { AppTile(app: app, picture: pictures.images[app.id]) }
                                .buttonStyle(.plain)
                                .help(app.name)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.never)
            }
        }
        .onAppear { remote.loadApps() } // there may be new ones
        .onChange(of: panel.searches, initial: true) {
            if panel.wantsSearch {
                panel.wantsSearch = false
                isSearching = true
            }
        }
        .task(id: remote.apps) { if let apps = remote.apps { await pictures.load(apps) } }
    }

    private var found: [TVApp] { Self.matches(search, in: remote.apps ?? []) }

    private func open(_ app: TVApp) {
        remote.open(app)
        search = ""
        isSearching = false
        panel.tab = .remote
    }
}

private struct AppTile: View {
    let app: TVApp
    let picture: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            Color.clear
                .frame(height: 46)
                .overlay {
                    if let picture {
                        Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.quaternary)
                        Image(systemName: AppPictures.symbols[app.id] ?? "app.fill").font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary)
                    }
                }
                .clipShape(.rect(cornerRadius: 10))
            Text(app.name).font(.caption2).lineLimit(1)
        }
        .contentShape(.rect)
    }
}

/// "Open App", for the menus.
struct OpenAppMenu: View {
    let remote: RemoteController

    var body: some View {
        Menu("Open App") {
            ForEach(remote.apps ?? []) { app in Button(app.name) { remote.open(app) } }
        }
        .disabled(remote.apps?.isEmpty != false)
    }
}
