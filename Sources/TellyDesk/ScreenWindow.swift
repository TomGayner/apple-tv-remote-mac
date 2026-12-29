import AVFoundation
import SwiftUI

/// The Apple TV's picture. The remote's keyboard shortcuts work here too.
struct ScreenWindow: View {
    let screen: TVScreen
    let retry: () -> Void

    var body: some View {
        ZStack {
            Color.black
            ScreenPreview(session: screen.session)
            message.padding(24).frame(maxWidth: 420)
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var message: some View {
        switch screen.state {
        case .off: EmptyView()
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
        case .failed(let reason): note(reason) { Button("Try Again") { retry() } }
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
