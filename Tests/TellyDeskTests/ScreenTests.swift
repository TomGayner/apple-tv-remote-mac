import AppKit
import CompanionCore
import CoreVideo
import Foundation
import SwiftUI
import Testing
@testable import TellyDesk

@MainActor
@Suite struct ScreenTests {
    @Test func picksOnlyTheControlledAppleTV() {
        #expect(TVScreen.pick("Den", from: ["Someone’s iPhone", "Den"], name: { $0 }) == "Den")
        #expect(TVScreen.pick("Den", from: ["Someone’s iPhone", "Den 2"], name: { $0 }) == nil)
    }

    @Test func noticesABlackPicture() throws {
        func frame(luma: UInt8, bright: Bool = false) throws -> CVPixelBuffer {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer)
            let image = try #require(buffer)
            CVPixelBufferLockBaseAddress(image, [])
            defer { CVPixelBufferUnlockBaseAddress(image, []) }
            let base = CVPixelBufferGetBaseAddressOfPlane(image, 0)!, row = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
            memset(base, Int32(luma), row * 1080)
            if bright { for y in 500..<540 { memset(base + y * row + 900, 200, 40) } } // a small logo
            return image
        }
        #expect(TVScreen.isBlack(try frame(luma: 16)))
        #expect(!TVScreen.isBlack(try frame(luma: 16, bright: true)))
        #expect(!TVScreen.isBlack(try frame(luma: 120)))
    }

    /// Set SNAPSHOT_DIR to save a picture of each message.
    @Test func messages() async throws {
        guard let folder = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"] else { return }
        let remote = RemoteController(defaults: UserDefaults(suiteName: "screen-\(UUID())")!, displayName: "Test")
        let states: [(String, TVScreen)] = [("off", TVScreen()), ("starting", TVScreen(state: .starting)), ("denied", TVScreen(state: .denied)),
                                            ("failed", TVScreen(state: .failed("The Apple TV didn’t share its screen."))), ("black", TVScreen(state: .showing, isBlack: true))]
        for (name, screen) in states {
            let host = NSHostingView(rootView: ScreenWindow(remote: remote, screen: screen))
            host.frame = NSRect(x: 0, y: 0, width: 480, height: 270)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            try await Task.sleep(for: .milliseconds(100))
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder).appendingPathComponent("screen-\(name).png"))
        }
    }
}
