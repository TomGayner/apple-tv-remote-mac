import Foundation

public struct TouchEvent: Equatable, Sendable {
    public var phase: TouchPhase
    public var x: Int
    public var y: Int
    public init(_ phase: TouchPhase, _ x: Int, _ y: Int) { self.phase = phase; self.x = x; self.y = y }
}

/// Turns mouse drags and trackpad scrolling into a finger moving on the remote's 1000 × 1000 touch surface.
public struct VirtualFinger {
    private static let center = 500.0
    /// tvOS samples roughly this often; sending more only adds lag.
    private static let interval = 0.016

    private var x = center, y = center
    private var isDown = false
    private var lastSent = 0.0

    public init() {}

    public mutating func begin(x: Double = 500, y: Double = 500, at time: TimeInterval) -> [TouchEvent] {
        var events = end()
        self.x = min(max(x, 0), 1000)
        self.y = min(max(y, 0), 1000)
        isDown = true
        lastSent = time
        events.append(event(.began))
        return events
    }

    public mutating func move(dx: Double, dy: Double, at time: TimeInterval) -> [TouchEvent] {
        guard isDown, dx != 0 || dy != 0 else { return [] }
        x += dx
        y += dy
        if !(0...1000).contains(x) || !(0...1000).contains(y) {
            // At the edge, lift the finger and put it back in the middle so a long swipe can carry on.
            x = min(max(x, 0), 1000)
            y = min(max(y, 0), 1000)
            return begin(at: time)
        }
        guard time - lastSent >= Self.interval else { return [] }
        lastSent = time
        return [event(.moved)]
    }

    public mutating func end() -> [TouchEvent] {
        guard isDown else { return [] }
        isDown = false
        return [event(.ended)]
    }

    private func event(_ phase: TouchPhase) -> TouchEvent { TouchEvent(phase, Int(x), Int(y)) }
}
