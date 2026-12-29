import AppKit
import CompanionCore

/// Sends key presses in an Apple TV's windows to that Apple TV, unless the user is typing in a text field.
@MainActor
final class KeyboardControl {
    private let remote: (NSWindow?) -> RemoteController?
    private var monitor: Any?

    init(remote: @escaping (NSWindow?) -> RemoteController?) {
        self.remote = remote
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
    }

    private static func button(for event: NSEvent) -> RemoteButton? {
        switch event.keyCode {
        case 126: .up
        case 125: .down
        case 123: .left
        case 124: .right
        case 36, 76: .select
        case 53: .menu
        case 51: .home
        case 49: .playPause
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "+", "=": .volumeUp
            case "-": .volumeDown
            case "h": .home
            default: nil
            }
        }
    }

    /// Returns true if the key was meant for the Apple TV.
    private func handle(_ event: NSEvent) -> Bool {
        guard let remote = remote(event.window) else { return false }
        guard let button = Self.button(for: event) else {
            guard event.type == .keyDown, !event.isARepeat, accepts(event, remote), event.charactersIgnoringModifiers?.lowercased() == "m" else { return false }
            remote.toggleMute()
            return true
        }
        if event.type == .keyUp {
            remote.setPressed(button, false) // always let go, even if focus moved while the key was down
            return false
        }
        guard accepts(event, remote) else { return false }
        if !event.isARepeat { remote.setPressed(button, true) }
        return true
    }

    private func accepts(_ event: NSEvent, _ remote: RemoteController) -> Bool {
        remote.isConnected && event.modifierFlags.isDisjoint(with: [.command, .control, .option])
            && event.window?.isSheet == false && !(event.window?.firstResponder is NSText)
    }
}
