import AVFoundation
import CompanionCore
import SwiftUI

/// The Apple TV's picture. The remote's keyboard shortcuts work here too.
struct ScreenWindow: View {
    let remote: RemoteController
    let screen: TVScreen
    @State private var attempt = 0

    private struct Target: Equatable { let name: String?, attempt: Int }

    var body: some View {
        let _ = remote.phase // so that connecting to an Apple TV updates the remembered name below
        ZStack {
            Color.black
            ScreenPreview(session: screen.session)
            message.padding(24).frame(maxWidth: 420)
        }
        .environment(\.colorScheme, .dark)
        .frame(minWidth: 480, minHeight: 270)
        .task(id: Target(name: remote.rememberedDevice, attempt: attempt)) {
            if let name = remote.rememberedDevice { await screen.run(name: name) }
        }
    }

    @ViewBuilder private var message: some View {
        switch screen.state {
        case .off: note("Connect to your Apple TV in the remote window first.")
        case .looking: progress("Looking for the Apple TV’s screen…")
        case .starting: progress("Connecting to the screen…\nIf a code appears on the TV, type it into this Mac.")
        case .notFound:
            note("Can’t find the Apple TV’s screen yet. Check that the Apple TV is awake and that its AirPlay settings allow this Mac.")
        case .denied:
            note("macOS needs your permission to show the Apple TV’s screen, which it treats as a camera. Nothing is recorded.") {
                Button("Open Privacy Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                }
            }
        case .failed(let reason): note(reason) { Button("Try Again") { attempt += 1 } }
        case .showing:
            if screen.isBlack {
                note("The picture is black. The Apple TV may be asleep, playing protected video, or have no monitor or dummy plug attached.")
            }
        }
    }

    private func progress(_ text: String) -> some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(text)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.secondary)
    }

    private func note(_ text: String, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: 12) {
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary)
            action()
        }
    }
}

private struct ScreenPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// "Show Screen", for the menus.
struct ShowScreenCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Screen") {
            openWindow(id: "screen")
            NSApp.activate()
        }
        .keyboardShortcut("d")
    }
}
