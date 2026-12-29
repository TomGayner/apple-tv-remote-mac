import Foundation

/// A property list value, including the object references that keyed archives use and Foundation keeps private.
indirect enum PlistValue: Equatable {
    case int(Int)
    case string(String)
    case data(Data)
    case reference(Int)
    case array([PlistValue])
    case dictionary([String: PlistValue])
    case other

    subscript(key: String) -> PlistValue? { if case .dictionary(let items) = self { items[key] } else { nil } }
}

/// A small binary property list reader and writer covering what Apple TV text input needs.
enum BinaryPlist {
    struct Malformed: Error {}

    static func encode(_ root: PlistValue) -> Data {
        var objects: [Data] = []
        func add(_ value: PlistValue) -> Int {
            let index = objects.count
            objects.append(Data())
            switch value {
            case .int(let number): objects[index] = Data([0x13]) + bigEndian(UInt64(bitPattern: Int64(number)), 8)
            case .string(let text):
                if text.utf8.allSatisfy({ $0 < 0x80 }) {
                    objects[index] = marker(0x50, text.utf8.count) + Data(text.utf8)
                } else {
                    objects[index] = marker(0x60, text.utf16.count) + text.utf16.reduce(into: Data()) { $0 += bigEndian(UInt64($1), 2) }
                }
            case .data(let data): objects[index] = marker(0x40, data.count) + data
            case .reference(let target): objects[index] = Data([0x81]) + bigEndian(UInt64(target), 2)
            case .array(let items):
                objects[index] = marker(0xA0, items.count) + items.map(add).reduce(into: Data()) { $0 += bigEndian(UInt64($1), 2) }
            case .dictionary(let items):
                let sorted = items.sorted { $0.key < $1.key }
                let ids = sorted.map { add(.string($0.key)) } + sorted.map { add($0.value) }
                objects[index] = marker(0xD0, items.count) + ids.reduce(into: Data()) { $0 += bigEndian(UInt64($1), 2) }
            case .other: objects[index] = Data([0x00])
            }
            return index
        }
        _ = add(root)
        var out = Data("bplist00".utf8)
        var offsets = Data()
        for object in objects {
            offsets += bigEndian(UInt64(out.count), 4)
            out += object
        }
        let table = out.count
        out += offsets
        out.append(contentsOf: [0, 0, 0, 0, 0, 0, 4, 2]) // offsets are 4 bytes wide, object numbers 2
        for value in [objects.count, 0, table] { out += bigEndian(UInt64(value), 8) }
        return out
    }

    private static func marker(_ type: UInt8, _ count: Int) -> Data {
        count < 15 ? Data([type | UInt8(count)]) : Data([type | 0x0F, 0x12]) + bigEndian(UInt64(count), 4)
    }

    private static func bigEndian(_ value: UInt64, _ count: Int) -> Data {
        Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) })
    }

    static func decode(_ data: Data) throws -> PlistValue {
        let bytes = [UInt8](data)
        guard bytes.count >= 40, bytes.starts(with: Array("bplist00".utf8)) else { throw Malformed() }
        func number(_ offset: Int, _ width: Int) throws -> Int {
            guard width > 0, width <= 8, offset >= 0, offset <= bytes.count - width else { throw Malformed() }
            return Int(truncatingIfNeeded: bytes[offset..<offset + width].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        }
        let trailer = bytes.count - 32
        let offsetWidth = Int(bytes[trailer + 6]), idWidth = Int(bytes[trailer + 7])
        let count = try number(trailer + 8, 8), root = try number(trailer + 16, 8), table = try number(trailer + 24, 8)
        guard count > 0, count <= bytes.count, table >= 0, table < bytes.count else { throw Malformed() }
        // These stop a hostile file that shares objects from expanding without limit.
        var budget = 20_000
        var byteBudget = (1 << 20) + 4 * bytes.count

        func object(_ id: Int, _ depth: Int) throws -> PlistValue {
            budget -= 1
            guard id >= 0, id < count, depth < 16, budget > 0 else { throw Malformed() }
            var offset = try number(table + id * offsetWidth, offsetWidth)
            let head = try number(offset, 1)
            offset += 1
            let low = head & 0x0F
            func length() throws -> Int {
                guard low == 0x0F else { return low }
                let kind = try number(offset, 1)
                guard kind & 0xF0 == 0x10, kind & 0x0F <= 3 else { throw Malformed() }
                let width = 1 << (kind & 0x0F)
                let value = try number(offset + 1, width)
                offset += 1 + width
                return value
            }
            func slice(_ length: Int, scale: Int = 1) throws -> Data {
                guard length >= 0, length <= (bytes.count - offset) / scale else { throw Malformed() }
                byteBudget -= length * scale
                guard byteBudget >= 0 else { throw Malformed() }
                return Data(bytes[offset..<offset + length * scale])
            }
            switch head & 0xF0 {
            case 0x10 where low <= 3: return .int(try number(offset, 1 << low))
            case 0x40: return .data(try slice(length()))
            case 0x50: return .string(String(decoding: try slice(length()), as: UTF8.self))
            case 0x60:
                let raw = [UInt8](try slice(length(), scale: 2))
                return .string(String(decoding: stride(from: 0, to: raw.count, by: 2).map { UInt16(raw[$0]) << 8 | UInt16(raw[$0 + 1]) }, as: UTF16.self))
            case 0x80: return .reference(try number(offset, low + 1))
            case 0xA0:
                let count = try length()
                _ = try slice(count, scale: max(idWidth, 1))
                return .array(try (0..<count).map { try object(number(offset + $0 * idWidth, idWidth), depth + 1) })
            case 0xD0:
                let count = try length()
                _ = try slice(count, scale: max(idWidth, 1) * 2)
                var items: [String: PlistValue] = [:]
                for i in 0..<count {
                    guard case .string(let key) = try object(number(offset + i * idWidth, idWidth), depth + 1) else { throw Malformed() }
                    items[key] = try object(number(offset + (count + i) * idWidth, idWidth), depth + 1)
                }
                return .dictionary(items)
            default: return .other
            }
        }
        return try object(root, 0)
    }
}

/// The messages the Apple TV uses for its on-screen keyboard.
public enum RemoteTextInput {
    /// The text field that currently has focus on the TV.
    public struct Session: Equatable, Sendable {
        public var id: Data
        public var text: String
        public init(id: Data, text: String) { self.id = id; self.text = text }
    }

    public static func session(from archive: Data) -> Session? {
        guard let plist = try? BinaryPlist.decode(archive), let id = value(in: plist, ["sessionUUID"]) else { return nil }
        let uuid: Data
        switch id {
        case .data(let data): uuid = data
        case .dictionary: // an archived NSUUID
            guard case .data(let data)? = value(in: plist, ["sessionUUID", "NS.uuidbytes"]) else { return nil }
            uuid = data
        default: return nil
        }
        var text = ""
        if case .string(let current)? = value(in: plist, ["documentState", "docSt", "contextBeforeInput"]), current != "$null" { text = current }
        return Session(id: uuid, text: text)
    }

    public static func clear(session: Data) -> Data {
        BinaryPlist.encode(archive(operations: ["textToAssert": .reference(4)], output: [:], value: "", session: session))
    }

    public static func insert(_ text: String, session: Data) -> Data {
        BinaryPlist.encode(archive(operations: [:], output: ["insertionText": .reference(4)], value: text, session: session))
    }

    private static func archive(operations: [String: PlistValue], output: [String: PlistValue], value: String, session: Data) -> PlistValue {
        func type(_ name: String) -> PlistValue {
            .dictionary(["$classname": .string(name), "$classes": .array([.string(name), .string("NSObject")])])
        }
        return .dictionary([
            "$version": .int(100_000),
            "$archiver": .string("RTIKeyedArchiver"),
            "$top": .dictionary(["textOperations": .reference(1)]),
            "$objects": .array([
                .string("$null"),
                .dictionary(["$class": .reference(7), "targetSessionUUID": .reference(5), "keyboardOutput": .reference(2)]
                    .merging(operations) { $1 }),
                .dictionary(["$class": .reference(3)].merging(output) { $1 }),
                type("TIKeyboardOutput"),
                .string(value),
                .dictionary(["NS.uuidbytes": .data(session), "$class": .reference(6)]),
                type("NSUUID"),
                type("RTITextOperations"),
            ]),
        ])
    }

    /// Follows a path through a keyed archive, looking up object references on the way.
    static func value(in archive: PlistValue, _ path: [String]) -> PlistValue? {
        guard case .array(let objects)? = archive["$objects"], var current = archive["$top"] else { return nil }
        for key in path {
            guard let next = current[key] else { return nil }
            current = next
            if case .reference(let index) = current {
                guard objects.indices.contains(index) else { return nil }
                current = objects[index]
            }
        }
        return current
    }

    /// For the pretend Apple TV: which session a change is aimed at, whether it clears the field, and what it types.
    public static func operation(from archive: Data) -> (session: Data, clears: Bool, inserted: String?)? {
        guard let plist = try? BinaryPlist.decode(archive),
              case .data(let id)? = value(in: plist, ["textOperations", "targetSessionUUID", "NS.uuidbytes"]) else { return nil }
        var inserted: String?
        if case .string(let text)? = value(in: plist, ["textOperations", "keyboardOutput", "insertionText"]) { inserted = text }
        return (id, value(in: plist, ["textOperations", "textToAssert"]) == .string(""), inserted)
    }

    public static func sessionArchive(id: Data, text: String) -> Data {
        BinaryPlist.encode(.dictionary([
            "$top": .dictionary(["sessionUUID": .reference(1), "documentState": .reference(2)]),
            "$objects": .array([.string("$null"), .data(id), .dictionary(["docSt": .reference(3)]),
                                .dictionary(["contextBeforeInput": .reference(4)]), .string(text)]),
        ]))
    }
}
