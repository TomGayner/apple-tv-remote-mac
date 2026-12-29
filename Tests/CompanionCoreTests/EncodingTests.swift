import Foundation
import Testing
@testable import CompanionCore

private func hex(_ value: OPACK) -> String { value.encoded().hexString }

@Suite struct OPACKTests {
    /// Expected bytes were produced by macOS's own OPACK encoder.
    @Test(arguments: [(39, "2f"), (40, "3028"), (127, "307f"), (128, "318000"), (255, "31ff00"), (256, "310001"), (32768, "3200800000"),
                      (65535, "32ffff0000"), (2_147_483_648, "330000008000000000"), (-1, "07"), (-2, "30fe"), (-10, "30f6"),
                      (6_200_959_630_324_130_368, "3340e20100ee3b0e56")] as [(Int64, String)])
    func integersMatchApple(value: Int64, expected: String) throws {
        #expect(hex(.int(value)) == expected)
        #expect(try OPACK(decoding: Data(hex: expected)!) == .int(value))
    }

    @Test func simpleValues() {
        #expect(hex(true) == "01")
        #expect(hex(false) == "02")
        #expect(hex(.null) == "04")
        #expect(hex(1.0) == "36000000000000f03f")
        #expect(hex("abc") == "43616263")
        #expect(hex(.string(String(repeating: "a", count: 33))) == "6121" + String(repeating: "61", count: 33))
        #expect(hex(.data(Data(repeating: 0x61, count: 256))) == "920001" + String(repeating: "61", count: 256))
        #expect(hex(.data(Data(repeating: 0, count: 70_000))).hasPrefix("9370110100"))
        #expect(hex(.uuid(UUID(uuidString: "12345678-1234-5678-1234-567812345678")!)) == "0512345678123456781234567812345678")
    }

    @Test func collectionsAndReferences() throws {
        let cases: [(OPACK, String)] = [
            ([1, "test", false], "d309447465737402"),
            (["a", "a", "b", "b"], "d44161a04162a1"),
            ([300, 300], "d2312c01a0"),
            (["", "", .data(Data()), .data(Data())], "d440407070"),
            (["a": "b", "c": ["d": "a"], "d": true], "e3416141624163e14164a0a301"),
            (.array(Array(repeating: ["a"], count: 15)), "df" + "d14161" + String(repeating: "d1a0", count: 14) + "03"),
        ]
        for (value, expected) in cases {
            #expect(hex(value) == expected)
            #expect(try OPACK(decoding: Data(hex: expected)!) == value)
        }
    }

    @Test func manyReferences() throws {
        let items = (0..<300).map { OPACK.string("item \($0)") }
        let value = OPACK.array(items + items)
        #expect(try OPACK(decoding: value.encoded()) == value)
    }

    @Test func decodesForms() throws {
        #expect(try OPACK(decoding: Data(hex: "350000803f")!) == 1.0)
        #expect(try OPACK(decoding: Data(hex: "e3416102416244746573744163a2")!) == ["a": false, "b": "test", "c": "test"])
    }

    @Test func rejectsRubbish() {
        for text in ["", "00", "44", "a0", "d3", "ef4161", "62ffff", "94ffffffffffffffff", "41ff"] {
            #expect(throws: OPACK.DecodingError.self) { try OPACK(decoding: Data(hex: text)!) }
        }
        #expect(throws: OPACK.DecodingError.tooDeep) { try OPACK(decoding: Data(repeating: 0xD1, count: 10_000)) }
        for _ in 0..<5_000 { _ = try? OPACK(decoding: .random(Int.random(in: 0...80))) } // must not crash
    }

    @Test func documentedMessages() throws {
        // Pair-setup and pair-verify openings from pyatv's protocol documentation, without the four-byte frame header.
        let setup: OPACK = ["_pd": .data(PairSetup.start.encoded()), "_pwTy": 1]
        #expect(hex(setup) == "e2435f706476000100060101455f7077547909")
        let verify = try OPACK(decoding: Data(hex: "e2435f7064912506010103206665d845056f6d32584c8d213eb2e8b365f569084d5006268fdd9b818028fb23455f617554790c")!)
        #expect(verify["_auTy"] == 4)
        #expect(try TLV8(decoding: verify["_pd"]!.dataValue!)[.publicKey]?.count == 32)
    }
}

@Suite struct TLV8Tests {
    @Test func encodes() throws {
        #expect(TLV8([.signature: Data("123".utf8)]).encoded().hexString == "0a03313233")
        #expect(TLV8([.identifier: Data("111".utf8), .proof: Data("222".utf8)]).encoded().hexString == "01033131310403323232")
        #expect(TLV8([.identifier: Data()]).encoded().hexString == "0100")
    }

    @Test(arguments: [1, 254, 255, 256, 384, 510, 511]) func splitsLongValues(count: Int) throws {
        let value = Data(repeating: 0x31, count: count)
        let encoded = TLV8([.salt: value]).encoded()
        #expect(encoded.count == count + 2 * ((count + 254) / 255))
        #expect(try TLV8(decoding: encoded)[.salt] == value)
    }

    @Test func rejectsTruncated() {
        #expect(throws: (any Error).self) { try TLV8(decoding: Data([1])) }
        #expect(throws: (any Error).self) { try TLV8(decoding: Data([1, 5, 0])) }
    }
}

@Suite struct FrameTests {
    @Test func plainFramesSurviveSplitting() throws {
        var sender = FrameCodec(), receiver = FrameCodec()
        let frames = [Frame(.pairSetupStart, Data("hello".utf8)), Frame(.noOp, Data()), Frame(.pairSetupNext, Data(repeating: 7, count: 65_000))]
        let stream = try frames.reduce(into: Data()) { $0 += try sender.encode($1) }
        #expect(stream.prefix(4) == Data([3, 0, 0, 5]))
        var received: [Frame] = []
        for start in stride(from: 0, to: stream.count, by: 999) {
            receiver.append(stream[start..<min(start + 999, stream.count)])
            while let frame = try receiver.next() { received.append(frame) }
        }
        #expect(received == frames)
    }

    @Test func encryptedFrames() throws {
        let a = Data(repeating: 1, count: 32), b = Data(repeating: 2, count: 32)
        var client = FrameCodec(), server = FrameCodec()
        client.enableEncryption(outgoingKey: a, incomingKey: b)
        server.enableEncryption(outgoingKey: b, incomingKey: a)
        let frame = Frame(.encryptedOPACK, Data("abc".utf8))
        let first = try client.encode(frame), second = try client.encode(frame)
        #expect(first.prefix(4) == Data([8, 0, 0, 0x13])) // the documented header for three bytes of data
        #expect(first != second)
        server.append(first + second)
        #expect(try server.next() == frame)
        #expect(try server.next() == frame)
        #expect(try server.next() == nil)
        let large = Frame(.encryptedOPACK, Data(repeating: 7, count: 70_000))
        server.append(try client.encode(large))
        #expect(try server.next() == large)

        var tampered = try client.encode(frame)
        tampered[tampered.count - 1] ^= 1
        server.append(tampered)
        #expect(throws: (any Error).self) { try server.next() }
    }

    @Test func refusesHugeFrames() {
        var codec = FrameCodec()
        codec.enableEncryption(outgoingKey: .random(32), incomingKey: .random(32))
        codec.append(Data([8, 0xFF, 0xFF, 0xFF]))
        #expect(throws: FrameCodec.TooLarge.self) { try codec.next() }
    }
}

@Suite struct TextInputTests {
    private let id = Data("0123456789abcdef".utf8)

    /// Foundation must be able to read what we write, including text outside ASCII and lengths over 14.
    @Test(arguments: ["hi", "", "a longer search phrase than fifteen", "Björk 🎬"]) func foundationReadsOurArchives(text: String) throws {
        let data = RemoteTextInput.insert(text, session: id)
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["$archiver"] as? String == "RTIKeyedArchiver")
        #expect(plist["$version"] as? Int == 100_000)
        let objects = try #require(plist["$objects"] as? [Any])
        #expect(objects[4] as? String == text)
        #expect((objects[5] as? [String: Any])?["NS.uuidbytes"] as? Data == id)
        let change = try #require(RemoteTextInput.operation(from: data))
        #expect(change.session == id && change.inserted == text && !change.clears)
    }

    @Test func clearing() throws {
        let change = try #require(RemoteTextInput.operation(from: RemoteTextInput.clear(session: id)))
        #expect(change.session == id && change.clears && change.inserted == nil)
    }

    @Test func readsSessions() {
        #expect(RemoteTextInput.session(from: RemoteTextInput.sessionArchive(id: id, text: "so far")) == .init(id: id, text: "so far"))
        #expect(RemoteTextInput.session(from: Data("nonsense".utf8)) == nil)
    }

    @Test func readsFoundationArchives() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.encode(NSUUID(uuidString: "30313233-3435-3637-3839-616263646566")!, forKey: "sessionUUID")
        archiver.finishEncoding()
        #expect(RemoteTextInput.session(from: archiver.encodedData) == .init(id: id, text: ""))
    }

    @Test func survivesCorruption() {
        let good = RemoteTextInput.sessionArchive(id: id, text: "text")
        for _ in 0..<5_000 {
            var bad = good
            for _ in 0..<3 { bad[Int.random(in: 0..<bad.count)] = .random(in: .min ... .max) }
            _ = RemoteTextInput.session(from: bad)
        }
    }
}

@Suite struct VirtualFingerTests {
    @Test func swipe() {
        var finger = VirtualFinger()
        #expect(finger.begin(at: 0) == [TouchEvent(.began, 500, 500)])
        #expect(finger.move(dx: 10, dy: 0, at: 0.005) == []) // too soon, remembered for later
        #expect(finger.move(dx: 10, dy: -5, at: 0.020) == [TouchEvent(.moved, 520, 495)])
        #expect(finger.end() == [TouchEvent(.ended, 520, 495)])
        #expect(finger.end() == [])
        #expect(finger.move(dx: 1, dy: 1, at: 1) == [])
    }

    @Test func liftsAtTheEdge() {
        var finger = VirtualFinger()
        _ = finger.begin(at: 0)
        #expect(finger.move(dx: 600, dy: 0, at: 0.02) == [TouchEvent(.ended, 1000, 500), TouchEvent(.began, 500, 500)])
    }
}
