import Foundation
import Network
import os

/// Never logs payloads: they can hold keys, or whatever the user is typing.
let log = Logger(subsystem: "local.appletvremote", category: "protocol")

public enum RemoteButton: Int64, Sendable, CaseIterable {
    case up = 1, down, left, right, menu, select, home, volumeUp, volumeDown
    case sleep = 12, wake, playPause
}

public enum TouchPhase: Int64, Sendable { case began = 1, moved = 3, ended = 4, clicked = 5 }

/// An app installed on the Apple TV.
public struct TVApp: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// One network connection to an Apple TV, speaking the Companion Link protocol.
public actor CompanionClient {
    public enum Event: Sendable, Equatable {
        /// The text field focused on the TV, or nil when there is none.
        case textInput(RemoteTextInput.Session?)
        /// Whether the TV lets us read and set an exact volume.
        case volumeControl(Bool)
        case awake(Bool)
        case closed
    }

    private enum ReplyKey: Hashable { case frame(FrameType), transfer(Int64) }

    public nonisolated let events: AsyncStream<Event>
    private let emit: AsyncStream<Event>.Continuation
    private let connection: NWConnection
    private let timeout: Duration

    private var codec = FrameCodec()
    private var waiting: [ReplyKey: CheckedContinuation<OPACK, Error>] = [:]
    private var opening: CheckedContinuation<Void, Error>?
    private var isOpen = false
    private var isClosed = false
    private var nextTransfer = Int64.random(in: 1...0xFFFF)
    private var pairSetup: PairSetup?
    private var keysAfterVerify: (outgoing: Data, incoming: Data)?
    private var sessionID: Int64?
    private let started = ContinuousClock.now
    private var restartingTextInput = false

    public init(endpoint: NWEndpoint, timeout: Duration = .seconds(6)) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        connection = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: tcp))
        self.timeout = timeout
        (events, emit) = AsyncStream.makeStream()
    }

    // MARK: Connection

    public func open() async throws {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            Task { await self.stateChanged(state) }
        }
        let deadline = Task { [timeout] in
            try await Task.sleep(for: timeout)
            self.close(because: .timedOut)
        }
        defer { deadline.cancel() }
        try await withCheckedThrowingContinuation { continuation in
            opening = continuation
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    public func close() { close(because: .closed) }

    private func close(because error: CompanionError) {
        guard !isClosed else { return }
        isClosed = true
        isOpen = false
        connection.stateUpdateHandler = nil
        connection.cancel()
        opening?.resume(throwing: error)
        opening = nil
        let abandoned = waiting.values
        waiting = [:]
        abandoned.forEach { $0.resume(throwing: error) }
        emit.yield(.closed)
        emit.finish()
    }

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard !isOpen, !isClosed else { return }
            isOpen = true
            opening?.resume()
            opening = nil
            receive()
        case .waiting(let error), .failed(let error):
            // Network.framework would wait for conditions to change; we retry ourselves so the user sees progress.
            log.info("Connection problem: \(error.localizedDescription, privacy: .public)")
            close(because: error.isLocalNetworkDenial ? .localNetworkDenied : .network(error.localizedDescription))
        case .cancelled: close(because: .closed)
        default: break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            Task { await self.received(data, ended: isComplete || error != nil) }
        }
    }

    private func received(_ data: Data?, ended: Bool) {
        guard !isClosed else { return }
        if let data {
            codec.append(data)
            do {
                while let frame = try codec.next() { handle(frame) }
            } catch {
                // After a frame that doesn't decrypt or parse, the stream can't be trusted any more.
                log.error("Unreadable frame; closing connection")
                return close(because: .badResponse)
            }
        }
        if ended { close(because: .closed) } else { receive() }
    }

    private func handle(_ frame: Frame) {
        guard let type = FrameType(rawValue: frame.type), type != .noOp else { return }
        guard let message = try? OPACK(decoding: frame.payload) else {
            return log.error("Ignored a message that isn't valid OPACK (frame type \(frame.type))")
        }
        switch type {
        case .pairSetupNext: resume(.frame(type), message)
        case .pairVerifyNext:
            // Switch encryption on here, not in the waiting task: encrypted frames may directly follow this one.
            if let keys = keysAfterVerify, (try? pairingReply(message, expecting: 4)) != nil {
                codec.enableEncryption(outgoingKey: keys.outgoing, incomingKey: keys.incoming)
            }
            keysAfterVerify = nil
            resume(.frame(type), message)
        case .encryptedOPACK, .unencryptedOPACK, .privateOPACK:
            // Before sign-in, anything on the network could be sending this.
            guard codec.isEncrypted else { return log.error("Ignored a message sent before sign-in") }
            switch message["_t"]?.intValue {
            case 1: handleEvent(message["_i"]?.stringValue ?? "", message["_c"] ?? .null)
            case 3: if let id = message["_x"]?.intValue { resume(.transfer(id), message) }
            default: break
            }
        default: break
        }
    }

    private func resume(_ key: ReplyKey, _ message: OPACK) { waiting.removeValue(forKey: key)?.resume(returning: message) }

    // MARK: Requests

    private func send(_ type: FrameType, _ message: OPACK) throws {
        guard isOpen else { throw CompanionError.notConnected }
        connection.send(content: try codec.encode(Frame(type, message.encoded())), completion: .contentProcessed { _ in })
    }

    private func exchange(_ type: FrameType, _ message: OPACK, replyTo key: ReplyKey) async throws -> OPACK {
        guard isOpen else { throw CompanionError.notConnected }
        let deadline = Task { [timeout] in
            try await Task.sleep(for: timeout)
            self.waiting.removeValue(forKey: key)?.resume(throwing: CompanionError.timedOut)
        }
        defer { deadline.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            waiting.removeValue(forKey: key)?.resume(throwing: CompanionError.closed)
            waiting[key] = continuation
            do { try send(type, message) } catch { waiting.removeValue(forKey: key)?.resume(throwing: error) }
        }
    }

    private func message(_ name: String, _ content: OPACK, type: Int64) -> (OPACK, Int64) {
        nextTransfer += 1
        return (["_i": .string(name), "_t": .int(type), "_c": content, "_x": .int(nextTransfer)], nextTransfer)
    }

    @discardableResult
    private func request(_ name: String, _ content: OPACK = [:]) async throws -> OPACK {
        let (message, id) = message(name, content, type: 2)
        let reply = try await exchange(.encryptedOPACK, message, replyTo: .transfer(id))
        if let error = reply["_em"]?.stringValue {
            log.info("\(name, privacy: .public) was refused: \(error, privacy: .public)")
            throw CompanionError.commandFailed(error)
        }
        return reply["_c"] ?? .null
    }

    private func sendEvent(_ name: String, _ content: OPACK) throws {
        try send(.encryptedOPACK, message(name, content, type: 1).0)
    }

    // MARK: Pairing

    /// Asks the Apple TV to show a PIN on screen.
    public func beginPairing() async throws {
        let reply = try await exchange(.pairSetupStart, ["_pd": .data(PairSetup.start.encoded()), "_pwTy": 1], replyTo: .frame(.pairSetupNext))
        pairSetup = try PairSetup(reply: pairingReply(reply, expecting: 2))
    }

    public func finishPairing(pin: String, displayName: String) async throws -> PairingCredentials {
        guard var setup = pairSetup else { throw CompanionError.notConnected }
        pairSetup = nil
        func next(_ tlv: TLV8, _ state: UInt8) async throws -> TLV8 {
            try pairingReply(await exchange(.pairSetupNext, ["_pd": .data(tlv.encoded()), "_pwTy": 1], replyTo: .frame(.pairSetupNext)),
                             expecting: state)
        }
        let proof = try await next(setup.proof(pin: pin), 4)
        return try setup.finish(reply: await next(setup.identity(reply: proof, displayName: displayName), 6))
    }

    /// Signs in with saved credentials. Everything after this is encrypted.
    public func verify(_ credentials: PairingCredentials) async throws {
        let verify = PairVerify(credentials: credentials)
        let hello = try await exchange(.pairVerifyStart, ["_pd": .data(verify.start.encoded()), "_auTy": 4], replyTo: .frame(.pairVerifyNext))
        let answer = try verify.respond(to: pairingReply(hello, expecting: 2))
        keysAfterVerify = (answer.outgoingKey, answer.incomingKey)
        let done = try await exchange(.pairVerifyNext, ["_pd": .data(answer.message.encoded())], replyTo: .frame(.pairVerifyNext))
        _ = try pairingReply(done, expecting: 4)
    }

    // MARK: Remote session

    public func startSession(clientID: String, displayName: String) async throws {
        // pyatv's values: tvOS is known to accept them. "_i" must not be empty or it won't report power changes.
        let id = String(clientID.filter(\.isHexDigit).suffix(12)).lowercased()
        try await request("_systemInfo", [
            "_bf": 0, "_cf": 512, "_clFl": 128, "_i": .string(id), "_idsID": .data(Data(clientID.utf8)),
            "_pubID": .string(id), "_sf": 256, "_sv": "170.18", "model": "iPhone10,6", "name": .string(displayName),
        ])
        try await request("_touchStart", ["_height": 1000.0, "_tFl": 0, "_width": 1000.0])
        let local = Int64(UInt32.random(in: 1 ... .max))
        let session = try await request("_sessionStart", ["_srvT": "com.apple.tvremoteservices", "_sid": .int(local)])
        guard let remote = session["_sid"]?.intValue else { throw CompanionError.badResponse }
        sessionID = Int64(bitPattern: UInt64(truncatingIfNeeded: remote) << 32 | UInt64(local))
        _ = try? await request("TVRCSessionStart", ["ProtocolVersionKey": "1.2"]) // older tvOS doesn't have this
        emit.yield(.textInput(try await startTextInput()))
        try sendEvent("_interest", ["_regEvents": ["_iMC", "SystemStatus", "TVSystemStatus"]])
        if let state = try? await request("FetchAttentionState")["state"]?.intValue { emit.yield(.awake(state != 1)) }
    }

    /// Says goodbye politely, then closes.
    public func endSession() async {
        if let sessionID, isOpen {
            _ = try? await request("_sessionStop", ["_srvT": "com.apple.tvremoteservices", "_sid": .int(sessionID)])
        }
        close()
    }

    private func handleEvent(_ name: String, _ content: OPACK) {
        switch name {
        case "_tiStarted", "_tiStopped":
            guard !restartingTextInput else { return }
            emit.yield(.textInput(content["_tiD"]?.dataValue.flatMap(RemoteTextInput.session(from:))))
        case "_iMC": if let flags = content["_mcF"]?.intValue { emit.yield(.volumeControl(flags & 0x100 != 0)) }
        case "SystemStatus", "TVSystemStatus": if let state = content["state"]?.intValue { emit.yield(.awake(state != 1)) }
        default: break
        }
    }

    // MARK: Controls

    public func send(_ button: RemoteButton, pressed: Bool) async throws {
        try await request("_hidC", ["_hBtS": pressed ? 1 : 2, "_hidC": .int(button.rawValue)])
    }

    /// Every app that can be opened, by name.
    public func apps() async throws -> [TVApp] {
        guard case .dictionary(let pairs) = try await request("FetchLaunchableApplicationsEvent") else { throw CompanionError.badResponse }
        return pairs.compactMap { pair in
            guard let id = pair.key.stringValue, let name = pair.value.stringValue else { return nil }
            return TVApp(id: id, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func open(_ app: TVApp) async throws { try await request("_launchApp", ["_bundleID": .string(app.id)]) }

    /// Coordinates run from 0 to 1000 in both directions, from the top left.
    public func touch(_ phase: TouchPhase, x: Int, y: Int) throws {
        let (seconds, attoseconds) = started.duration(to: .now).components
        try sendEvent("_hidT", [
            "_ns": .int(seconds * 1_000_000_000 + attoseconds / 1_000_000_000), "_tFg": 1, "_tPh": .int(phase.rawValue),
            "_cx": .int(Int64(min(max(x, 0), 1000))), "_cy": .int(Int64(min(max(y, 0), 1000))),
        ])
    }

    public func volume() async throws -> Double {
        guard let level = try await request("_mcc", ["_mcc": 5])["_vol"]?.doubleValue else { throw CompanionError.badResponse }
        return level
    }

    /// From 0 to 1.
    public func setVolume(_ level: Double) async throws { try await request("_mcc", ["_mcc": 6, "_vol": .double(level)]) }

    /// Replaces the text in the focused field. Returns false if no field has focus.
    public func replaceText(_ text: String) async throws -> Bool {
        restartingTextInput = true
        defer { restartingTextInput = false }
        try await request("_tiStop") // restarting gives us the current field, which may have changed
        guard let session = try await startTextInput() else {
            emit.yield(.textInput(nil))
            return false
        }
        try sendEvent("_tiC", ["_tiV": 1, "_tiD": .data(RemoteTextInput.clear(session: session.id))])
        if !text.isEmpty { try sendEvent("_tiC", ["_tiV": 1, "_tiD": .data(RemoteTextInput.insert(text, session: session.id))]) }
        return true
    }

    private func startTextInput() async throws -> RemoteTextInput.Session? {
        try await request("_tiStart")["_tiD"]?.dataValue.flatMap(RemoteTextInput.session(from:))
    }
}

extension NWError {
    /// macOS answers this way when the user hasn't allowed the app onto the local network.
    var isLocalNetworkDenial: Bool {
        if case .dns(let code) = self { return code == -65570 } // kDNSServiceErr_PolicyDenied
        return false
    }
}
