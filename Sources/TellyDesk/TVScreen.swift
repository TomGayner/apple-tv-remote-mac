import AVFoundation
import CoreMediaIO
import Observation
import os

/// Shows the Apple TV's screen, using the same macOS feature as QuickTime Player's movie recording.
/// macOS treats the screen as a camera, so it asks for camera permission. Nothing is recorded.
@MainActor
@Observable
final class TVScreen {
    enum State: Equatable {
        case off, denied, looking, notFound, starting, showing
        case failed(String)
    }

    private(set) var state: State { didSet { if state != oldValue { Self.log.notice("Screen: \(self.logName, privacy: .public)") } } }
    /// The Apple TV is sending a picture, but there's nothing in it.
    private(set) var isBlack = false
    @ObservationIgnored let session = AVCaptureSession()

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var watcher: FrameWatcher?
    private static let queue = DispatchQueue(label: "local.appletvremote.screen")
    private static let log = Logger(subsystem: "local.appletvremote", category: "screen")

    init(state: State = .off, isBlack: Bool = false) {
        self.state = state
        self.isBlack = isBlack
    }

    private var logName: String { if case .failed(let reason) = state { "failed: \(reason)" } else { "\(state)" } }

    /// Shows the named Apple TV until `stop`. Starting again retries.
    func start(_ name: String) {
        task?.cancel()
        task = Task { await run(name: name) }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func run(name: String) async {
        generation += 1
        let mine = generation
        tearDown()
        defer {
            if mine == generation {
                tearDown()
                state = .off
            }
        }
        func isCurrent() -> Bool { mine == generation && !Task.isCancelled }

        state = .looking
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            if isCurrent() { state = .denied }
            return await untilCancelled()
        }
        Self.allowScreenDevices()
        var attempts = 0
        while isCurrent() {
            guard let device = Self.pick(name, from: Self.devices(), name: \.localizedName) else {
                attempts += 1
                state = attempts > 15 ? .notFound : .looking
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            attempts = 0
            state = .starting
            isBlack = false
            do {
                try await begin(device) { [weak self] black in
                    Task { @MainActor in
                        guard let self, mine == self.generation, self.state == .starting || self.state == .showing else { return }
                        self.state = .showing
                        self.isBlack = black
                    }
                }
            } catch {
                if isCurrent() { state = .failed(error.localizedDescription) }
                return await untilCancelled()
            }
            while isCurrent(), device.isConnected, session.isRunning { try? await Task.sleep(for: .seconds(1)) }
            guard isCurrent() else { return }
            tearDown()
            // Only reconnect by itself if it had worked. Otherwise a cancelled code prompt would keep coming back.
            if state != .showing {
                state = .failed("The Apple TV didn’t share its screen.")
                return await untilCancelled()
            }
        }
    }

    private func untilCancelled() async { while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) } }

    private func begin(_ device: AVCaptureDevice, onFrame: @escaping @Sendable (Bool) -> Void) async throws {
        let watcher = FrameWatcher(onFrame: onFrame)
        self.watcher = watcher
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            Self.queue.async { [session] in
                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    let output = AVCaptureVideoDataOutput()
                    output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                    output.setSampleBufferDelegate(watcher, queue: watcher.queue)
                    session.beginConfiguration()
                    let fits = session.canAddInput(input)
                    if fits { session.addInput(input) }
                    if session.canAddOutput(output) { session.addOutput(output) }
                    session.commitConfiguration()
                    guard fits else { throw CocoaError(.featureUnsupported) }
                    session.startRunning()
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func tearDown() {
        watcher = nil
        isBlack = false
        Self.queue.async { [session] in
            session.stopRunning()
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            session.commitConfiguration()
        }
    }

    // MARK: Finding the screen

    /// macOS hides wireless screens from apps until they ask to see them.
    private static func allowScreenDevices() {
        for selector in [kCMIOHardwarePropertyAllowScreenCaptureDevices, kCMIOHardwarePropertyAllowWirelessScreenCaptureDevices] {
            var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                                    mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                    mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var on: UInt32 = 1
            CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &on)
        }
    }

    /// Screens carry sound and picture together ("muxed"), which leaves out real cameras.
    private static func devices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices
    }

    /// Only ever the Apple TV being controlled, never someone's iPhone that happens to be nearby.
    static func pick<Device>(_ wanted: String, from devices: [Device], name: (Device) -> String) -> Device? {
        devices.first { name($0) == wanted }
    }

    /// Checks a grid of points for anything brighter than video black.
    nonisolated static func isBlack(_ image: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard CVPixelBufferGetPlaneCount(image) > 0, let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return false }
        let width = CVPixelBufferGetWidthOfPlane(image, 0), height = CVPixelBufferGetHeightOfPlane(image, 0)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let luma = base.assumingMemoryBound(to: UInt8.self)
        for y in stride(from: 0, to: height, by: max(height / 60, 1)) {
            for x in stride(from: 0, to: width, by: max(width / 100, 1)) where luma[y * rowBytes + x] > 24 { return false }
        }
        return true
    }
}

/// Looks at one frame a second, to tell whether there's a picture.
private final class FrameWatcher: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "local.appletvremote.frames")
    private let onFrame: @Sendable (Bool) -> Void
    private var last = ContinuousClock.now - .seconds(10)

    init(onFrame: @escaping @Sendable (Bool) -> Void) { self.onFrame = onFrame }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard ContinuousClock.now - last > .seconds(1), let image = CMSampleBufferGetImageBuffer(buffer) else { return }
        last = .now
        onFrame(TVScreen.isBlack(image))
    }
}
