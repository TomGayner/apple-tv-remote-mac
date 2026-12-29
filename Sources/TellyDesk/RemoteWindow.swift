import AppKit
import CompanionCore
import SwiftUI

/// The remote for one Apple TV.
struct RemotePanel: View {
    let name: String
    let windows: Windows
    let panel: PanelState

    var body: some View {
        VStack(spacing: 10) {
            PanelHeader(name: name, windows: windows)
            if let remote = windows.hub.remote(named: name) {
                content(remote).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .panelBackground()
    }

    @ViewBuilder private func content(_ remote: RemoteController) -> some View {
        switch remote.phase {
        case .searching: SearchingView(name: name, windows: windows)
        case .startingPairing: ProgressMessage(title: "Asking \(name) for a PIN…", cancel: cancel)
        case .enterPIN(_, let wasWrong): PINView(name: name, wasWrong: wasWrong, isChecking: false, remote: remote, cancel: cancel)
        case .checkingPIN: PINView(name: name, wasWrong: false, isChecking: true, remote: remote, cancel: cancel)
        case .pairingFailed(_, let reason):
            Message(symbol: "exclamationmark.triangle", title: "Couldn’t pair with \(name)", detail: reason) { pairAgain(remote) }
        case .needsPairing:
            Message(symbol: "lock.slash", title: "Pair with \(name) again",
                    detail: "It no longer recognises this Mac. That happens after a reset, or if this Mac was removed from its remotes.") { pairAgain(remote) }
        case .connecting, .connected, .disconnected: controls(remote)
        }
    }

    private func pairAgain(_ remote: RemoteController) -> some View {
        Button("Pair Again", action: remote.pairAgain).keyboardShortcut(.defaultAction)
    }

    private func cancel() { windows.disconnect(name) }

    private func controls(_ remote: RemoteController) -> some View {
        VStack(spacing: 10) {
            CapsulePicker(selection: Bindable(panel).tab, options: [(.remote, "Remote"), (.apps, "Apps")])
            Group {
                switch panel.tab {
                case .remote: RemoteTab(remote: remote) { windows.showScreen(name) }
                case .apps: AppsView(remote: remote, pictures: windows.pictures, panel: panel)
                }
            }
            .disabled(!remote.isConnected)
            .opacity(remote.isConnected ? 1 : 0.35)
            .allowsHitTesting(remote.isConnected)
        }
    }
}

/// Shown when no Apple TV has been set up, and to add another.
struct ChooserPanel: View {
    let windows: Windows

    var body: some View {
        VStack(spacing: 10) {
            PanelHeader(name: nil, windows: windows)
            if windows.hub.devices.isEmpty {
                SearchingView(name: nil, windows: windows).frame(maxHeight: .infinity)
            } else {
                Text("Choose an Apple TV").font(.callout.weight(.semibold)).padding(.top, 8)
                ScrollView { VStack(spacing: 8) { ForEach(windows.hub.devices, content: row) } }.scrollIndicators(.never)
            }
        }
        .panelBackground()
    }

    private func row(_ device: AppleTVDevice) -> some View {
        Button { windows.showRemote(device.name) } label: {
            HStack(spacing: 8) {
                Image(systemName: "appletv.fill").font(.title3)
                VStack(alignment: .leading) {
                    Text(device.name).font(.callout.weight(.medium))
                    Text(device.modelName).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    func panelBackground() -> some View {
        padding(.horizontal, 12)
            .padding(.top, 10)
            .frame(width: Style.panel.width, height: Style.panel.height, alignment: .top)
            .background(Style.background)
    }
}

private struct PanelHeader: View {
    /// nil in the list of Apple TVs.
    let name: String?
    let windows: Windows

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name ?? "TellyDesk").font(.callout.weight(.semibold)).lineLimit(1)
                if let remote = name.flatMap(windows.hub.remote(named:)) { status(remote) }
            }
            Spacer(minLength: 0)
            if let name { more(name) }
            Button { NSApp.keyWindow?.performClose(nil) } label: { Image(systemName: "xmark") }
                .buttonStyle(SmallButtonStyle())
                .help(name == nil ? "Close" : "Hide this remote. The Apple TV stays connected.")
                .accessibilityLabel("Close")
        }
        .frame(height: 34)
    }

    @ViewBuilder private func status(_ remote: RemoteController) -> some View {
        switch remote.phase {
        case .connected: label(remote.isAwake == false ? "Asleep" : "Connected", remote.isAwake == false ? .orange : .green)
        case .connecting: label("Connecting…", .yellow)
        case .disconnected(_, let reason): label("Reconnecting…", .red).help(reason)
        default: EmptyView()
        }
    }

    private func label(_ text: String, _ color: Color) -> some View {
        Label(text, systemImage: "circle.fill").labelStyle(StatusStyle(color: color)).lineLimit(1)
    }

    private func more(_ name: String) -> some View {
        Menu {
            let others = windows.hub.names.filter { $0 != name }
            if !others.isEmpty {
                Section("Other Apple TVs") { ForEach(others, id: \.self) { other in Button(other) { windows.showRemote(other) } } }
            }
            if case .disconnected = windows.hub.remote(named: name)?.phase {
                Button("Reconnect Now") { windows.hub.remote(named: name)?.reconnectNow() }
            }
            Button("Show Screen") { windows.showScreen(name) }
            Divider()
            Button("Disconnect") { windows.disconnect(name) }
            Button("Forget This Apple TV") { windows.forget(name) }
        } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(.rect) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More")
    }
}

// MARK: Before connecting

private struct SearchingView: View {
    let name: String?
    let windows: Windows

    var body: some View {
        let hub = windows.hub
        if hub.localNetworkDenied {
            Message(symbol: "network.slash", title: "Local network access is off",
                    detail: "Turn on TellyDesk in System Settings › Privacy & Security › Local Network, then search again.") {
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
                }
                Button("Search Again", action: hub.searchAgain)
            }
        } else if hub.searchIsTakingLong {
            Message(symbol: "appletv", title: name.map { "\($0) not found" } ?? "No Apple TV found",
                    detail: "Check that it’s plugged in and on the same network as this Mac. This window updates by itself when it appears.") {
                Button("Search Again", action: hub.searchAgain)
                if name != nil { Button("Choose Another", action: windows.showChooser) }
            }
        } else {
            ProgressMessage(title: name.map { "Looking for \($0)…" } ?? "Looking for Apple TVs…", cancel: nil)
        }
    }
}

private struct PINView: View {
    let name: String
    let wasWrong: Bool
    let isChecking: Bool
    let remote: RemoteController
    let cancel: () -> Void
    @State private var pin = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "appletv").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("Enter the PIN shown on \(name)").font(.headline).multilineTextAlignment(.center)
            TextField("PIN", text: $pin)
                .font(.system(size: 30, weight: .medium, design: .rounded).monospacedDigit())
                .multilineTextAlignment(.center)
                .textFieldStyle(.plain)
                .padding(.vertical, 8)
                .frame(width: 130)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 12))
                .focused($isFocused)
                .disabled(isChecking)
                .onSubmit(submit)
                .onChange(of: pin) {
                    let digits = String(pin.filter { $0.isASCII && $0.isNumber }.prefix(4))
                    if digits != pin { pin = digits } else if digits.count == 4 { submit() }
                }
            if isChecking {
                ProgressView().controlSize(.small)
            } else if wasWrong {
                Text("That PIN didn’t match. The Apple TV is showing a new one.").foregroundStyle(.red).multilineTextAlignment(.center)
            }
            Spacer()
            Button("Cancel", action: cancel).padding(.bottom, 16)
        }
        .onAppear { isFocused = !isChecking }
    }

    private func submit() { if pin.count == 4, !isChecking { remote.submit(pin: pin) } }
}

private struct ProgressMessage: View {
    let title: String
    let cancel: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView()
            Text(title).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer()
            if let cancel { Button("Cancel", action: cancel).padding(.bottom, 16) }
        }
    }
}

private struct Message<Actions: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            actions
            Spacer()
        }
        .multilineTextAlignment(.center)
    }
}

// MARK: The remote

private struct RemoteTab: View {
    let remote: RemoteController
    let showScreen: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: showScreen) { Image(systemName: "display") }
                    .help("Show this Apple TV’s screen (⌘D)").accessibilityLabel("Show screen")
                Spacer()
                Button(action: remote.togglePower) { Image(systemName: "power") }
                    .help(remote.isAwake == false ? "Wake" : "Sleep")
                    .accessibilityLabel(remote.isAwake == false ? "Wake Apple TV" : "Put Apple TV to sleep")
            }
            .buttonStyle(SmallButtonStyle())
            TouchSurface(remote: remote).padding(.top, -6)
            Group {
                if remote.remoteText != nil {
                    TextEntry(remote: remote)
                } else {
                    Text(remote.notice ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(height: 36)
            HStack(alignment: .top, spacing: Style.gap) {
                VStack(spacing: Style.gap) {
                    RemoteKey(.menu, "chevron.backward", "Back (Esc)", remote)
                    RemoteKey(.playPause, "playpause", "Play/Pause (Space)", remote)
                    Button { remote.toggleMute() } label: { Image(systemName: remote.isMuted ? "speaker.slash.fill" : "speaker.slash") }
                        .buttonStyle(KeyStyle())
                        .disabled(!remote.canMute)
                        .help(remote.canMute ? (remote.isMuted ? "Unmute (M)" : "Mute (M)") : "This Apple TV doesn’t let apps mute its sound output")
                        .accessibilityLabel(remote.isMuted ? "Unmute" : "Mute")
                }
                VStack(spacing: Style.gap) {
                    RemoteKey(.home, "tv", "TV/Home (H or Delete)", remote)
                    VStack(spacing: 0) {
                        RemoteKey(.volumeUp, "plus", "Volume up (+)", remote, height: Style.key + Style.gap / 2)
                        RemoteKey(.volumeDown, "minus", "Volume down (−)", remote, height: Style.key + Style.gap / 2)
                    }
                    .background(Style.keyFill)
                    .clipShape(.capsule)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct StatusStyle: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 7)).foregroundStyle(color)
            configuration.title.font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A round button that stays pressed on the Apple TV for as long as it's held here.
private struct RemoteKey: View {
    let button: RemoteButton
    let symbol: String
    let label: String
    let remote: RemoteController
    let height: CGFloat?
    @State private var sentPress = false

    init(_ button: RemoteButton, _ symbol: String, _ label: String, _ remote: RemoteController, height: CGFloat? = nil) {
        self.button = button
        self.symbol = symbol
        self.label = label
        self.remote = remote
        self.height = height
    }

    var body: some View {
        // VoiceOver and Full Keyboard Access trigger the action without a visible press, so it taps in that case.
        Button { if !sentPress { remote.tap(button) } } label: { Image(systemName: symbol) }
            .buttonStyle(KeyStyle(height: height) { isPressed in
                if isPressed { sentPress = true } else { Task { sentPress = false } }
                remote.setPressed(button, isPressed)
            })
            .help(label)
            .accessibilityLabel(label)
    }
}

/// `height` makes half of the volume pill instead of a round button.
private struct KeyStyle: ButtonStyle {
    var height: CGFloat?
    var onPress: (Bool) -> Void = { _ in }
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = AnyShape(height == nil ? AnyShape(.circle) : AnyShape(.rect))
        configuration.label
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(Style.keySymbol)
            .frame(width: Style.key, height: height ?? Style.key)
            .background(height == nil ? Style.keyFill : .clear, in: shape)
            .overlay(shape.fill(.white.opacity(configuration.isPressed ? 0.22 : 0)))
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && height == nil ? 0.95 : 1)
            .opacity(isEnabled ? 1 : 0.4)
            .onChange(of: configuration.isPressed) { onPress(configuration.isPressed) }
    }
}

/// Appears while a text field has focus on the TV, and keeps the two in step.
private struct TextEntry: View {
    let remote: RemoteController
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Type on Apple TV", text: $text)
            .textFieldStyle(.roundedBorder)
            .frame(height: 22)
            .focused($isFocused)
            .onAppear {
                text = remote.remoteText ?? ""
                isFocused = true
            }
            .onChange(of: remote.remoteText) { _, new in if let new { text = new } }
            .onChange(of: text) { if text != remote.remoteText { remote.setText(text) } }
            .onSubmit {
                remote.setText(text, immediately: true)
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
            .onExitCommand { NSApp.keyWindow?.makeFirstResponder(nil) }
            .help("Return or Esc goes back to controlling the TV with the keyboard")
    }
}
