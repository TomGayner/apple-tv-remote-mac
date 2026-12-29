import AppKit
import CompanionCore
import SwiftUI

/// The remote's touch area. Drag or two-finger scroll to swipe, click the middle to select, click an edge for an arrow.
struct TouchSurface: View {
    let remote: RemoteController
    @State private var highlighted: RemoteButton?

    private static let edges: [(RemoteButton, Alignment)] = [(.up, .top), (.down, .bottom), (.left, .leading), (.right, .trailing)]

    var body: some View {
        ZStack {
            Circle().fill(Style.keyFill)
            Circle().fill(.white.opacity(highlighted == .select ? 0.22 : 0.08)).padding(Style.pad * 0.21)
            ForEach(Self.edges, id: \.0) { button, alignment in
                Circle()
                    .fill(Style.keySymbol)
                    .frame(width: highlighted == button ? 9 : 5, height: highlighted == button ? 9 : 5)
                    .frame(width: 10, height: 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                    .padding(9)
            }
            TouchInput(remote: remote, highlighted: $highlighted)
        }
        .frame(width: Style.pad, height: Style.pad)
        .help("Drag or scroll to swipe. Click the middle to select, or an edge to move.")
        .accessibilityElement()
        .accessibilityLabel("Touch area")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { remote.tap(.select) }
        .accessibilityAction(named: "Up") { remote.tap(.up) }
        .accessibilityAction(named: "Down") { remote.tap(.down) }
        .accessibilityAction(named: "Left") { remote.tap(.left) }
        .accessibilityAction(named: "Right") { remote.tap(.right) }
    }
}

private struct TouchInput: NSViewRepresentable {
    let remote: RemoteController
    @Binding var highlighted: RemoteButton?

    func makeNSView(context: Context) -> TouchView { TouchView() }
    func updateNSView(_ view: TouchView, context: Context) {
        view.remote = remote
        view.highlight = { highlighted = $0 }
    }
}

final class TouchView: NSView {
    var remote: RemoteController?
    var highlight: (RemoteButton?) -> Void = { _ in }

    private static let dragThreshold = 5.0
    private static let holdDelay = 0.45
    /// How far a scroll moves the finger. A full trackpad swipe should cross most of the surface.
    private static let scrollScale = 2.0

    private var finger = VirtualFinger()
    private var mouseStart: NSPoint?
    private var isSwiping = false
    private var held: RemoteButton?
    private var holdTimer: Timer?
    private var wheelDistance = 0.0

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func button(at point: NSPoint, in size: NSSize) -> RemoteButton {
        let x = (point.x / size.width - 0.5) * 2, y = (point.y / size.height - 0.5) * 2
        if hypot(x, y) < 0.6 { return .select }
        return abs(x) > abs(y) ? (x < 0 ? .left : .right) : (y < 0 ? .up : .down)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil) // back to controlling the TV after typing
        let point = convert(event.locationInWindow, from: nil)
        let button = Self.button(at: point, in: bounds.size)
        mouseStart = point
        isSwiping = false
        highlight(button)
        holdTimer = .scheduledTimer(withTimeInterval: Self.holdDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.held = button
                self?.remote?.setPressed(button, true)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseStart, held == nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        let scale = 1000 / bounds.width
        if isSwiping {
            remote?.touch(finger.move(dx: event.deltaX * scale, dy: event.deltaY * scale, at: event.timestamp))
        } else if hypot(point.x - start.x, point.y - start.y) > Self.dragThreshold {
            holdTimer?.invalidate()
            highlight(nil)
            isSwiping = true
            remote?.touch(finger.begin(x: start.x * scale, y: start.y * scale, at: event.timestamp))
        }
    }

    override func mouseUp(with event: NSEvent) {
        holdTimer?.invalidate()
        highlight(nil)
        if let held {
            remote?.setPressed(held, false)
        } else if isSwiping {
            remote?.touch(finger.end())
        } else if let start = mouseStart {
            remote?.tap(Self.button(at: start, in: bounds.size))
        }
        held = nil
        mouseStart = nil
        isSwiping = false
    }

    override func scrollWheel(with event: NSEvent) {
        guard mouseStart == nil, event.momentumPhase.isEmpty else { return } // tvOS adds its own momentum
        // Follow the fingers whichever way the user has scrolling set up.
        let direction = event.isDirectionInvertedFromDevice ? 1.0 : -1.0
        let dx = event.scrollingDeltaX * direction, dy = event.scrollingDeltaY * direction
        if event.phase.isEmpty { return wheel(event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas) }
        if event.phase.contains(.began) { remote?.touch(finger.begin(at: event.timestamp)) }
        remote?.touch(finger.move(dx: dx * Self.scrollScale, dy: dy * Self.scrollScale, at: event.timestamp))
        if !event.phase.isDisjoint(with: [.ended, .cancelled]) { remote?.touch(finger.end()) }
    }

    /// An ordinary mouse wheel has no gesture to follow, so each notch is one press of up or down.
    private func wheel(_ delta: Double, precise: Bool) {
        wheelDistance += delta
        let notch = precise ? 30.0 : 1.0
        guard abs(wheelDistance) >= notch else { return }
        remote?.tap(wheelDistance > 0 ? .up : .down)
        wheelDistance = 0
    }
}
