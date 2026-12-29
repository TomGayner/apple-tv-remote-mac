import Foundation
import Network
import Testing
@testable import CompanionCore

/// What a device pretending to be the Apple TV could send.
@Suite struct HostileInputTests {
    @Test func ignoresMessagesBeforeSignIn() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        let queue = DispatchQueue(label: "impostor")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            let field = RemoteTextInput.sessionArchive(id: .random(16), text: "injected")
            var codec = FrameCodec()
            for type in [FrameType.unencryptedOPACK, .encryptedOPACK, .privateOPACK] {
                for event: OPACK in [["_i": "_tiStarted", "_t": 1, "_c": ["_tiD": .data(field)]], ["_i": "_iMC", "_t": 1, "_c": ["_mcF": 256]]] {
                    connection.send(content: try! codec.encode(Frame(type, event.encoded())), completion: .idempotent)
                }
            }
            // Hanging up afterwards means everything above has been handled by the time the client reports "closed".
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        }
        let port: NWEndpoint.Port = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { if case .ready = $0 { continuation.resume(returning: listener.port!) } }
            listener.start(queue: queue)
        }
        let client = CompanionClient(endpoint: .hostPort(host: "127.0.0.1", port: port))
        try await client.open()
        var events: [CompanionClient.Event] = []
        for await event in client.events { events.append(event) }
        #expect(events == [.closed])
    }

    @Test func limitsFrameSizeUntilSignIn() throws {
        let header = Data([8, 0x02, 0, 0]) // announces 128 KB
        var codec = FrameCodec()
        codec.append(header)
        #expect(throws: FrameCodec.TooLarge.self) { try codec.next() }
        codec = FrameCodec()
        codec.enableEncryption(outgoingKey: .random(32), incomingKey: .random(32))
        codec.append(header)
        #expect(try codec.next() == nil)
    }

    /// These took minutes when every value was compared with every other.
    @Test func manyDistinctValuesAreQuick() throws {
        func measure(_ data: Data) throws -> (Int, Duration) {
            var count = 0
            let time = try ContinuousClock().measure {
                if case .array(let items) = try OPACK(decoding: data) { count = items.count }
            }
            return (count, time)
        }
        var numbers = Data([0xDF]), notNumbers = Data([0xDF])
        for i in 0..<200_000 {
            numbers.append(0x32)
            withUnsafeBytes(of: Int32(100_000 + i).littleEndian) { numbers.append(contentsOf: $0) }
            notNumbers.append(contentsOf: [0x35, 0, 0, 0xC0, 0x7F])
        }
        for data in [numbers + [3], notNumbers + [3]] {
            let (count, time) = try measure(data)
            #expect(count == 200_000 && time < .seconds(10))
        }
    }

    @Test func sharedObjectsCannotFillMemory() {
        func plist(references: Int, size: Int) -> Data {
            func number(_ value: Int, _ width: Int) -> Data { Data((0..<width).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
            let list = Data([0xAF, 0x12]) + number(references, 4) + (0..<references).reduce(into: Data()) { out, _ in out += number(1, 2) }
            let shared = Data([0x4F, 0x12]) + number(size, 4) + Data(repeating: 65, count: size)
            return Data("bplist00".utf8) + list + shared + number(8, 4) + number(8 + list.count, 4)
                + Data([0, 0, 0, 0, 0, 0, 4, 2]) + number(2, 8) + number(0, 8) + number(8 + list.count + shared.count, 8)
        }
        #expect(throws: BinaryPlist.Malformed.self) { try BinaryPlist.decode(plist(references: 4000, size: 100_000)) }
        #expect((try? BinaryPlist.decode(plist(references: 3, size: 100_000))) != nil)
    }
}
