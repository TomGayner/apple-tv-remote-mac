import CompanionCore
import CryptoKit
import Foundation
import Network

/// A pretend Apple TV reachable only from this Mac (loopback). It follows the same pairing and encryption steps as
/// the real one, written from the server's side, so the app can be tested without touching anyone's television.
public final class FakeAppleTV: @unchecked Sendable {
    public struct Command: Equatable, Sendable {
        public var name: String
        public var content: OPACK
    }

    private let queue = DispatchQueue(label: "fake-apple-tv")
    private var listener: NWListener!
    private var links: [ObjectIdentifier: Link] = [:]
    fileprivate let identity = Curve25519.Signing.PrivateKey()
    fileprivate let deviceID = Data(UUID().uuidString.utf8)
    fileprivate var paired: [Data: Data] = [:]
    fileprivate var commands: [Command] = []
    fileprivate var field: RemoteTextInput.Session?
    fileprivate var level = 0.5
    fileprivate var pinCode = "1234"
    fileprivate var ignoresCommands = false
    /// Bundle identifier, then name.
    public static let apps: KeyValuePairs = ["com.example.video": "Video", "com.example.photos": "Photos", "com.apple.TVSettings": "Settings"]
    public var onCommand: (@Sendable (Command) -> Void)?
    public var onPIN: (@Sendable (String) -> Void)?

    public init(pin: String = "1234") { pinCode = pin }

    /// Starts listening and returns the port. Give a name to advertise it with Bonjour, on this Mac only.
    @discardableResult
    public func start(advertisedAs name: String? = nil, port: UInt16 = 0) async throws -> NWEndpoint {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        if let name {
            var record = NWTXTRecord()
            record["rpMd"] = "AppleTV5,3"
            record["rpFl"] = "0x36782"
            listener.service = .init(name: name, type: "_companion-link._tcp", txtRecord: record)
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            let link = Link(connection, self)
            links[ObjectIdentifier(link)] = link
            link.onEnd = { [weak self, weak link] in if let link { self?.links[ObjectIdentifier(link)] = nil } }
            connection.start(queue: queue)
            link.receive()
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [unowned self] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: .hostPort(host: "127.0.0.1", port: listener.port!))
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        dropConnections()
        listener.cancel()
    }

    // MARK: Things tests look at or change

    public var received: [Command] { queue.sync { commands } }
    public var text: String? { queue.sync { field?.text } }
    public var volume: Double { queue.sync { level } }
    public var pairedCount: Int { queue.sync { paired.count } }
    public func forgetPairings() { queue.sync { paired = [:] } }
    public func setIgnoresCommands(_ ignores: Bool) { queue.sync { ignoresCommands = ignores } }
    public func dropConnections() { queue.sync { links.values.forEach { $0.connection.cancel() }; links = [:] } }
    public func focusTextField(_ text: String?) {
        queue.sync {
            field = text.map { .init(id: .random(16), text: $0) }
            broadcast(text == nil ? "_tiStopped" : "_tiStarted", fieldContent)
        }
    }
    public func sendPowerState(awake: Bool) { queue.sync { broadcast("SystemStatus", ["state": awake ? 3 : 1]) } }

    private func broadcast(_ name: String, _ content: OPACK) {
        links.values.filter(\.encrypted).forEach { $0.send(.encryptedOPACK, ["_i": .string(name), "_x": 1, "_t": 1, "_c": content]) }
    }

    fileprivate var fieldContent: OPACK {
        field.map { ["_tiD": .data(RemoteTextInput.sessionArchive(id: $0.id, text: $0.text))] } ?? [:]
    }

    /// Returns the reply's content, or nil to refuse.
    fileprivate func handle(_ command: Command, isRequest: Bool, from link: Link) -> OPACK? {
        commands.append(command)
        onCommand?(command)
        let content = command.content
        switch command.name {
        case "_systemInfo", "_touchStart", "_hidC", "_hidT", "_sessionStop", "_tiStop": return [:]
        case "_sessionStart": return ["_sid": 4_000_000_000]
        case "TVRCSessionStart": return content
        case "FetchAttentionState": return ["state": 3]
        case "_tiStart": return fieldContent
        case "FetchLaunchableApplicationsEvent": return .dictionary(Self.apps.map { .init(.string($0.key), .string($0.value)) })
        case "_launchApp": return Self.apps.contains { .string($0.key) == content["_bundleID"] } ? [:] : nil
        case "_interest":
            link.send(.encryptedOPACK, ["_i": "_iMC", "_x": 1, "_t": 1, "_c": ["_mcF": 0x103]])
            return [:]
        case "_mcc":
            if content["_mcc"] == 5 { return ["_vol": .double(level)] }
            if content["_mcc"] == 6 { level = content["_vol"]?.doubleValue ?? level }
            return [:]
        case "_tiC":
            guard let data = content["_tiD"]?.dataValue, let change = RemoteTextInput.operation(from: data),
                  change.session == field?.id else { return [:] }
            if change.clears { field?.text = "" }
            field?.text += change.inserted ?? ""
            return [:]
        default: return nil
        }
    }

    /// One client's connection.
    fileprivate final class Link: @unchecked Sendable {
        let connection: NWConnection
        private let tv: FakeAppleTV
        private var codec = FrameCodec()
        private(set) var encrypted = false
        private var srp: SRPServer?
        private var setupKey = Data()
        private var verifyKey = Data(), sharedSecret = Data(), clientKey = Data(), ourKey = Data()
        var onEnd: (() -> Void)?

        init(_ connection: NWConnection, _ tv: FakeAppleTV) {
            self.connection = connection
            self.tv = tv
        }

        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, ended, error in
                if let data { codec.append(data) }
                do { while let frame = try codec.next() { try handle(frame) } } catch { connection.cancel() }
                if ended || error != nil { onEnd?() } else { receive() }
            }
        }

        func send(_ type: FrameType, _ message: OPACK) {
            guard let data = try? codec.encode(Frame(type, message.encoded())) else { return }
            connection.send(content: data, completion: .contentProcessed { _ in })
        }

        private func reply(_ type: FrameType, _ tlv: TLV8) { send(type, ["_pd": .data(tlv.encoded())]) }

        private func handle(_ frame: Frame) throws {
            let message = try OPACK(decoding: frame.payload)
            switch FrameType(rawValue: frame.type) {
            case .pairSetupStart, .pairSetupNext: try pairSetup(TLV8(decoding: message["_pd"]?.dataValue ?? Data()))
            case .pairVerifyStart, .pairVerifyNext: try pairVerify(TLV8(decoding: message["_pd"]?.dataValue ?? Data()))
            case .encryptedOPACK where encrypted && !tv.ignoresCommands:
                let isRequest = message["_t"] == 2
                let command = Command(name: message["_i"]?.stringValue ?? "", content: message["_c"] ?? .null)
                let content = tv.handle(command, isRequest: isRequest, from: self)
                guard isRequest else { return }
                var pairs: [OPACK.Pair] = [.init("_t", 3), .init("_x", message["_x"] ?? 0)]
                if let content { pairs.append(.init("_c", content)) } else { pairs.append(.init("_em", "No request handler")) }
                send(.encryptedOPACK, .dictionary(pairs))
            default: break
            }
        }

        private func pairSetup(_ tlv: TLV8) throws {
            switch tlv[.state]?.first {
            case 1:
                let srp = SRPServer(password: tv.pinCode)
                self.srp = srp
                tv.onPIN?(tv.pinCode)
                reply(.pairSetupNext, TLV8([.state: Data([2]), .salt: srp.salt, .publicKey: srp.publicKey]))
            case 3:
                guard let result = srp?.finish(clientPublicKey: tlv[.publicKey] ?? Data(), clientProof: tlv[.proof] ?? Data()) else {
                    return reply(.pairSetupNext, TLV8([.state: Data([4]), .error: Data([2])]))
                }
                sharedSecret = result.sessionKey
                setupKey = HAPCrypto.setupKey(result.sessionKey)
                reply(.pairSetupNext, TLV8([.state: Data([4]), .proof: result.proof]))
            case 5:
                let inner = try TLV8(decoding: HAPCrypto.open(tlv[.encryptedData] ?? Data(), key: setupKey, nonce: "PS-Msg05"))
                let id = inner[.identifier] ?? Data(), key = inner[.publicKey] ?? Data()
                guard try Curve25519.Signing.PublicKey(rawRepresentation: key).isValidSignature(
                    inner[.signature] ?? Data(), for: HAPCrypto.controllerSignKey(sharedSecret) + id + key) else {
                    return reply(.pairSetupNext, TLV8([.state: Data([6]), .error: Data([2])]))
                }
                tv.paired[id] = key
                let ours = tv.identity.publicKey.rawRepresentation
                let signature = try tv.identity.signature(for: HAPCrypto.accessorySignKey(sharedSecret) + tv.deviceID + ours)
                let answer = TLV8([.identifier: tv.deviceID, .publicKey: ours, .signature: signature])
                reply(.pairSetupNext, TLV8([.encryptedData: try HAPCrypto.seal(answer.encoded(), key: setupKey, nonce: "PS-Msg06"),
                                            .state: Data([6])]))
            default: break
            }
        }

        private func pairVerify(_ tlv: TLV8) throws {
            switch tlv[.state]?.first {
            case 1:
                clientKey = tlv[.publicKey] ?? Data()
                let ephemeral = Curve25519.KeyAgreement.PrivateKey()
                ourKey = ephemeral.publicKey.rawRepresentation
                sharedSecret = try ephemeral.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: clientKey)).withUnsafeBytes { Data($0) }
                verifyKey = HAPCrypto.verifyKey(sharedSecret)
                let inner = TLV8([.identifier: tv.deviceID, .signature: try tv.identity.signature(for: ourKey + tv.deviceID + clientKey)])
                reply(.pairVerifyNext, TLV8([.encryptedData: try HAPCrypto.seal(inner.encoded(), key: verifyKey, nonce: "PV-Msg02"),
                                             .state: Data([2]), .publicKey: ourKey]))
            case 3:
                let inner = try TLV8(decoding: HAPCrypto.open(tlv[.encryptedData] ?? Data(), key: verifyKey, nonce: "PV-Msg03"))
                let id = inner[.identifier] ?? Data()
                guard let key = tv.paired[id], try Curve25519.Signing.PublicKey(rawRepresentation: key)
                    .isValidSignature(inner[.signature] ?? Data(), for: clientKey + id + ourKey) else {
                    return reply(.pairVerifyNext, TLV8([.state: Data([4]), .error: Data([2])]))
                }
                reply(.pairVerifyNext, TLV8([.state: Data([4])]))
                codec.enableEncryption(outgoingKey: HAPCrypto.serverTrafficKey(sharedSecret), incomingKey: HAPCrypto.clientTrafficKey(sharedSecret))
                encrypted = true
                // Sent back to back with the reply above, to check the client switches to encryption in time.
                send(.encryptedOPACK, ["_i": "SystemStatus", "_x": 1, "_t": 1, "_c": ["state": 3]])
            default: break
            }
        }
    }
}
