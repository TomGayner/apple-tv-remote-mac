import Foundation

/// Arithmetic modulo a fixed odd number, using Montgomery multiplication. It does only what SRP needs.
struct Modulus: Sendable {
    /// Little-endian 64-bit limbs, always exactly `count` of them and less than the modulus.
    typealias Number = [UInt64]

    let count: Int
    private let n: Number
    private let nInverse: UInt64 // -n⁻¹ mod 2⁶⁴
    private let rSquared: Number // (2^(64·count))² mod n

    init(bigEndian data: Data) {
        precondition(data.count % 8 == 0 && data.last! & 1 == 1 && data.first! >= 0x80)
        n = Self.limbs(data, count: data.count / 8)
        count = n.count
        var inverse: UInt64 = 1
        for _ in 0..<6 { inverse = inverse &* (2 &- n[0] &* inverse) }
        nInverse = 0 &- inverse
        // Start from 1 and double, which needs only modular addition.
        var value = Number(repeating: 0, count: n.count)
        value[0] = 1
        for _ in 0..<(2 * 64 * n.count) { value = Self.add(value, value, n) }
        rSquared = value
    }

    var bigEndian: Data { data(n) }

    /// Reads a big-endian number no wider than the modulus, reducing it if needed.
    func number(_ data: Data) -> Number {
        let trimmed = data.droppingLeadingZeros
        precondition(trimmed.count <= count * 8)
        return Self.subtractIfNeeded(Self.limbs(trimmed, count: count), carry: 0, n)
    }

    /// Big-endian bytes, padded to the width of the modulus.
    func data(_ number: Number) -> Data {
        Data(number.reversed().flatMap { limb in (0..<8).map { UInt8(truncatingIfNeeded: limb >> (56 - 8 * UInt64($0))) } })
    }

    func add(_ a: Number, _ b: Number) -> Number { Self.add(a, b, n) }

    func subtract(_ a: Number, _ b: Number) -> Number {
        // a - b = a + (n - b); n - b may equal n when b is zero, which the final reduction handles.
        add(a, Self.subtractIfNeeded(Self.difference(n, b).value, carry: 0, n))
    }

    func multiply(_ a: Number, _ b: Number) -> Number { montgomery(montgomery(a, b), rSquared) }

    /// `base` to the power of a big-endian exponent. The same operations run whatever the exponent's bits are.
    func power(_ base: Number, _ exponent: Data) -> Number {
        var one = Number(repeating: 0, count: count)
        one[0] = 1
        let base = montgomery(base, rSquared)
        var result = montgomery(one, rSquared)
        for byte in exponent {
            for bit in (0..<8).reversed() {
                result = montgomery(result, result)
                let product = montgomery(result, base)
                let mask = 0 &- UInt64(byte >> UInt8(bit) & 1)
                for i in 0..<count { result[i] = (product[i] & mask) | (result[i] & ~mask) }
            }
        }
        return montgomery(result, one)
    }

    /// a·b·2^(-64·count) mod n
    private func montgomery(_ a: Number, _ b: Number) -> Number {
        let count = count, nInverse = nInverse
        var t = Number(repeating: 0, count: count + 2)
        t.withUnsafeMutableBufferPointer { t in
            a.withUnsafeBufferPointer { a in
                b.withUnsafeBufferPointer { b in
                    n.withUnsafeBufferPointer { n in
                        for i in 0..<count {
                            var carry: UInt64 = 0
                            for j in 0..<count { (carry, t[j]) = Self.multiplyAdd(a[i], b[j], t[j], carry) }
                            var overflow = false
                            (t[count], overflow) = t[count].addingReportingOverflow(carry)
                            t[count + 1] = overflow ? 1 : 0

                            let m = t[0] &* nInverse
                            carry = Self.multiplyAdd(m, n[0], t[0], 0).high
                            for j in 1..<count { (carry, t[j - 1]) = Self.multiplyAdd(m, n[j], t[j], carry) }
                            (t[count - 1], overflow) = t[count].addingReportingOverflow(carry)
                            t[count] = t[count + 1] &+ (overflow ? 1 : 0)
                        }
                    }
                }
            }
        }
        return Self.subtractIfNeeded(Array(t[0..<count]), carry: t[count], n)
    }

    /// x·y + a + b, which always fits in 128 bits.
    @inline(__always)
    private static func multiplyAdd(_ x: UInt64, _ y: UInt64, _ a: UInt64, _ b: UInt64) -> (high: UInt64, low: UInt64) {
        var (high, low) = x.multipliedFullWidth(by: y)
        var overflow: Bool
        (low, overflow) = low.addingReportingOverflow(a)
        if overflow { high &+= 1 }
        (low, overflow) = low.addingReportingOverflow(b)
        if overflow { high &+= 1 }
        return (high, low)
    }

    private static func add(_ a: Number, _ b: Number, _ n: Number) -> Number {
        var sum = a
        var carry: UInt64 = 0
        for i in 0..<n.count {
            let (first, o1) = a[i].addingReportingOverflow(b[i])
            let (second, o2) = first.addingReportingOverflow(carry)
            sum[i] = second
            carry = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        return subtractIfNeeded(sum, carry: carry, n)
    }

    private static func difference(_ a: Number, _ b: Number) -> (value: Number, borrow: UInt64) {
        var out = a
        var borrow: UInt64 = 0
        for i in 0..<a.count {
            let (first, o1) = a[i].subtractingReportingOverflow(b[i])
            let (second, o2) = first.subtractingReportingOverflow(borrow)
            out[i] = second
            borrow = (o1 ? 1 : 0) + (o2 ? 1 : 0)
        }
        return (out, borrow)
    }

    private static func subtractIfNeeded(_ a: Number, carry: UInt64, _ n: Number) -> Number {
        let (value, borrow) = difference(a, n)
        return carry >= borrow ? value : a
    }

    private static func limbs(_ data: Data, count: Int) -> Number {
        var limbs = Number(repeating: 0, count: count)
        for (i, byte) in data.reversed().enumerated() { limbs[i / 8] |= UInt64(byte) << (8 * UInt64(i % 8)) }
        return limbs
    }
}
