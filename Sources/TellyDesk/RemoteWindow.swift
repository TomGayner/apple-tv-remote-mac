import AppKit
import CompanionCore
import SwiftUI

struct RemoteWindow: View {
    let remote: RemoteController

    var body: some View {
        Group {
            switch remote.phase {
            case .searching: SearchingView(remote: remote)
            case .choosing: ChooserView(remote: remote)
            case .startingPairing(let name): ProgressMessage(title: "Asking \(name) for a PIN…", cancel: remote.chooseAnother)
            case .enterPIN(let name, let wasWrong): PINView(name: name, wasWrong: wasWrong, isChecking: false, remote: remote)
            case .checkingPIN(let name): PINView(name: name, wasWrong: false, isChecking: true, remote: remote)
            case .pairingFailed(let name, let reason):
                ProblemView(symbol: "exclamationmark.triangle", title: "Couldn’t pair with \(name)", detail: reason, remote: remote)
            case .needsPairing(let name):
                ProblemView(symbol: "lock.slash", title: "Pair with \(name) again",
                            detail: "The Apple TV no longer recognises this Mac. That happens after a reset, or if this Mac was removed from its remotes.", remote: remote)
            case .connecting, .connected, .disconnected: RemoteView(remote: remote)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .padding(.top, 8)
        .frame(width: 252, height: 610)
        .background(.background)
    }
}

// MARK: Before connecting

private struct SearchingView: View {
    let remote: RemoteController

    var body: some View {
        if remote.localNetworkDenied {
            Message(symbol: "network.slash", title: "Local network access is off",
                    detail: "Turn on TellyDesk in System Settings › Privacy & Security › Local Network, then search again.") {
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
                }
                Button("Search Again", action: remote.searchAgain)
            }
        } else if remote.searchIsTakingLong {
            Message(symbol: "appletv", title: remote.rememberedDevice.map { "\($0) not found" } ?? "No Apple TV found",
                    detail: "Check that it’s plugged in and on the same network as this Mac. This window updates by itself when it appears.") {
                Button("Search Again", action: remote.searchAgain)
                if remote.rememberedDevice != nil { Button("Choose Another Apple TV", action: remote.chooseAnother) }
            }
        } else {
            ProgressMessage(title: remote.rememberedDevice.map { "Looking for \($0)…" } ?? "Looking for Apple TV…", cancel: nil)
        }
    }
}

private struct ChooserView: View {
    let remote: RemoteController

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("Choose an Apple TV").font(.title3.weight(.semibold))
            ForEach(remote.devices) { device in
                Button { remote.choose(device) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "appletv.fill").font(.title2)
                        VStack(alignment: .leading) {
                            Text(device.name).fontWeight(.medium)
                            Text(device.modelName).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .contentShape(.rect)
                    .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }
}

private struct PINView: View {
    let name: String
    let wasWrong: Bool
    let isChecking: Bool
    let remote: RemoteController
    @State private var pin = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "appletv").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("Enter the PIN shown on \(name)").font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            TextField("PIN", text: $pin)
                .font(.system(size: 30, weight: .medium, design: .rounded).monospacedDigit())
                .multilineTextAlignment(.center)
                .textFieldStyle(.plain)
                .padding(.vertical, 8)
                .frame(width: 140)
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
            Button("Cancel", action: remote.chooseAnother)
        }
        .onAppear { isFocused = !isChecking }
    }

    private func submit() { if pin.count == 4, !isChecking { remote.submit(pin: pin) } }
}

private struct ProblemView: View {
    let symbol: String
    let title: String
    let detail: String
    let remote: RemoteController

    var body: some View {
        Message(symbol: symbol, title: title, detail: detail) {
            Button("Pair Again", action: remote.pairAgain).keyboardShortcut(.defaultAction)
            Button("Choose Another Apple TV", action: remote.chooseAnother)
        }
    }
}

private struct ProgressMessage: View {
    let title: String
    let cancel: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView()
            Text(title).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Spacer()
            if let cancel { Button("Cancel", action: cancel) }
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
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            actions
            Spacer()
        }
        .multilineTextAlignment(.center)
    }
}

// MARK: The remote

private struct RemoteView: View {
    let remote: RemoteController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 16) {
            header
            Group {
                TouchSurface(remote: remote)
                if remote.remoteText != nil {
                    TextEntry(remote: remote)
                } else {
                    Text(remote.notice ?? " ").font(.caption).foregroundStyle(.secondary).frame(height: 22)
                }
                buttons
            }
            .disabled(!remote.isConnected)
            .opacity(remote.isConnected ? 1 : 0.35)
            .allowsHitTesting(remote.isConnected)
            Spacer(minLength: 0)
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                switch remote.phase {
                case .connected(let name):
                    Text(name).font(.headline)
                    Label(remote.isAwake == false ? "Asleep" : "Connected", systemImage: "circle.fill")
                        .labelStyle(StatusStyle(color: remote.isAwake == false ? .orange : .green))
                case .disconnected(let name, let reason):
                    Text(name).font(.headline)
                    Label("Reconnecting…", systemImage: "circle.fill").labelStyle(StatusStyle(color: .red)).help(reason)
                    Text(reason).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                case .connecting(let name):
                    Text(name).font(.headline)
                    Label("Connecting…", systemImage: "circle.fill").labelStyle(StatusStyle(color: .yellow))
                default: EmptyView()
                }
            }
            .lineLimit(1)
            Spacer()
            Button { openWindow(id: "screen") } label: { Image(systemName: "display").frame(width: 24, height: 24).contentShape(.rect) }
                .buttonStyle(.plain)
                .help("Show Screen (⌘D)")
                .accessibilityLabel("Show Screen")
            Button { remote.togglePower() } label: { Image(systemName: "power").frame(width: 24, height: 24).contentShape(.rect) }
                .buttonStyle(.plain)
                .disabled(!remote.isConnected)
                .help(remote.isAwake == false ? "Wake" : "Sleep")
                .accessibilityLabel(remote.isAwake == false ? "Wake Apple TV" : "Put Apple TV to sleep")
            Menu {
                if case .disconnected = remote.phase { Button("Reconnect Now", action: remote.reconnectNow) }
                Button("Choose Another Apple TV", action: remote.chooseAnother)
                Button("Forget This Apple TV", action: remote.forgetCurrentDevice)
            } label: { Image(systemName: "ellipsis.circle").frame(width: 24, height: 24) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More")
        }
        .frame(height: 48, alignment: .top)
    }

    private var buttons: some View {
        HStack(alignment: .top, spacing: 36) {
            VStack(spacing: 14) {
                RemoteKey(.menu, "chevron.backward", "Back (Esc)", remote)
                RemoteKey(.playPause, "playpause.fill", "Play/Pause (Space)", remote)
                Button { remote.toggleMute() } label: { Image(systemName: remote.isMuted ? "speaker.slash.fill" : "speaker.slash") }
                    .buttonStyle(KeyStyle())
                    .disabled(!remote.canMute)
                    .help(remote.canMute ? (remote.isMuted ? "Unmute (M)" : "Mute (M)") : "This Apple TV doesn’t let apps mute its sound output")
                    .accessibilityLabel(remote.isMuted ? "Unmute" : "Mute")
            }
            VStack(spacing: 14) {
                RemoteKey(.home, "tv", "TV/Home (H)", remote)
                RemoteKey(.volumeUp, "plus", "Volume up (+)", remote)
                RemoteKey(.volumeDown, "minus", "Volume down (−)", remote)
            }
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
    @State private var sentPress = false

    init(_ button: RemoteButton, _ symbol: String, _ label: String, _ remote: RemoteController) {
        self.button = button
        self.symbol = symbol
        self.label = label
        self.remote = remote
    }

    var body: some View {
        // VoiceOver and Full Keyboard Access trigger the action without a visible press, so it taps in that case.
        Button { if !sentPress { remote.tap(button) } } label: { Image(systemName: symbol) }
            .buttonStyle(KeyStyle { isPressed in
                if isPressed { sentPress = true } else { Task { sentPress = false } }
                remote.setPressed(button, isPressed)
            })
            .help(label)
            .accessibilityLabel(label)
    }
}

private struct KeyStyle: ButtonStyle {
    var onPress: (Bool) -> Void = { _ in }
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 20, weight: .medium))
            .frame(width: 64, height: 64)
            .background(.quaternary.opacity(configuration.isPressed ? 1 : 0.6), in: .circle)
            .contentShape(.circle)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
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
