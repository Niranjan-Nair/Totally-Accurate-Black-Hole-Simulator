// CBOR (RFC 8949), the binary counterpart of JSON: as much of it as JSON can say. What .blackhole files are written in.
import Foundation

public enum CBOR: Equatable {
    case int(Int64), double(Double), bool(Bool), text(String), array([CBOR]), map([String: CBOR]), null
    public struct Malformed: Error { public let why: String }

    /// The tag that says "this is CBOR" (RFC 8949 §3.4.6): the first three bytes of a file, D9 D9 F7
    public static let magic: [UInt8] = [0xD9, 0xD9, 0xF7]

    // ── writing: deterministic (§4.2: keys in order, every number in the fewest bytes that hold it exactly) ──
    public var bytes: [UInt8] {
        var o = [UInt8]()

        write(&o)
        return o
    }

    private static func head(_ major: UInt8, _ n: UInt64, _ o: inout [UInt8]) {
        func big(_ k: Int) { for i in (0..<k).reversed() { o.append(UInt8(truncatingIfNeeded: n >> UInt64(8 * i))) } }
        let m = major << 5

        if n < 24 {
            o.append(m | UInt8(n))
        } else if n <= 0xFF {
            o.append(m | 24)
            big(1)
        } else if n <= 0xFFFF {
            o.append(m | 25)
            big(2)
        } else if n <= 0xFFFF_FFFF {
            o.append(m | 26)
            big(4)
        } else {
            o.append(m | 27)
            big(8)
        }
    }

    private func write(_ o: inout [UInt8]) {
        func big<T: FixedWidthInteger>(_ lead: UInt8, _ v: T) {
            o.append(lead)
            withUnsafeBytes(of: v.bigEndian) { o.append(contentsOf: $0) }
        }

        switch self {
        case .int(let v): v >= 0 ? CBOR.head(0, UInt64(v), &o) : CBOR.head(1, UInt64(-1 - v), &o)
        case .double(let v):
            let f = Float(v)
            if Double(f) == v || v.isNaN {
                if let h = CBOR.half(f) { big(0xF9, h) } else { big(0xFA, f.bitPattern) }
            } else { big(0xFB, v.bitPattern) }
        case .bool(let b): o.append(b ? 0xF5 : 0xF4)
        case .null: o.append(0xF6)
        case .text(let s):
            CBOR.head(3, UInt64(s.utf8.count), &o)

            o.append(contentsOf: s.utf8)
        case .array(let a):
            CBOR.head(4, UInt64(a.count), &o)
            for x in a { x.write(&o) }
        case .map(let m):
            CBOR.head(5, UInt64(m.count), &o)

            for (k, v) in m.map({ (CBOR.text($0.key).bytes, $0.value) }).sorted(by: { $0.0.lexicographicallyPrecedes($1.0) }) {
                o.append(contentsOf: k)
                v.write(&o)
            }
        }
    }

    /// The 16-bit float that is exactly `f`, if there is one
    static func half(_ f: Float) -> UInt16? {
        if f.isNaN { return 0x7E00 }

        let b = f.bitPattern, sign = UInt16(b >> 16) & 0x8000, e = Int((b >> 23) & 0xFF) - 127, m = b & 0x7F_FFFF
        if f.isInfinite { return sign | 0x7C00 }
        if f == 0 { return sign }
        if e >= -14 && e <= 15 { return m & 0x1FFF == 0 ? sign | UInt16(e + 15) << 10 | UInt16(m >> 13) : nil }

        if e >= -24 && e < -14 {   // (subnormal)
            let whole = m | 0x80_0000, shift = UInt32(-e - 1)   // (value = whole·2^(e−23), in units of 2^−24)
            return whole & ((1 << shift) - 1) == 0 ? sign | UInt16(whole >> shift) : nil
        }

        return nil
    }

    static func wide(_ h: UInt16) -> Double {
        let e = Int(h >> 10) & 31, m = Double(h & 0x3FF), s = h & 0x8000 == 0 ? 1.0 : -1.0
        return s * (e == 0 ? scalbn(m, -24) : e == 31 ? (m == 0 ? Double.infinity : Double.nan) : scalbn(1024 + m, e - 25))
    }

    // ── reading: a file may come from anywhere, so every length is checked against what is left ──
    public init(_ bytes: [UInt8]) throws {
        var r = Reader(b: bytes)
        self = try r.item(0)
        guard r.i == bytes.count else { throw Malformed(why: "there is something after its end") }
    }

    private struct Reader {
        let b: [UInt8]
        var i = 0

        mutating func take(_ n: Int) throws -> UInt64 {
            guard n <= b.count - i else { throw Malformed(why: "it ends too soon") }

            var v: UInt64 = 0

            for _ in 0..<n {
                v = v << 8 | UInt64(b[i])
                i += 1
            }

            return v
        }

        mutating func item(_ depth: Int) throws -> CBOR {
            guard depth < 32 else { throw Malformed(why: "it is nested too deeply") }

            let lead = UInt8(try take(1)), major = lead >> 5, low = lead & 31

            if major == 7 {
                switch low {
                case 20: return .bool(false)
                case 21: return .bool(true)
                case 22, 23: return .null
                case 25: return .double(CBOR.wide(UInt16(try take(2))))
                case 26: return .double(Double(Float(bitPattern: UInt32(try take(4)))))
                case 27: return .double(Double(bitPattern: try take(8)))
                default: throw Malformed(why: "it has a value of an unknown kind")
                }
            }
            guard low < 28 else { throw Malformed(why: "it has an item of unstated length") }   // (streamed CBOR: not used here)

            let n = low < 24 ? UInt64(low) : try take(1 << Int(low - 24))

            func count() throws -> Int {
                guard n <= UInt64(b.count - i) else { throw Malformed(why: "it ends too soon") }

                return Int(n)
            }

            switch major {
            case 0, 1:
                guard n <= UInt64(Int64.max) else { return .double(major == 0 ? Double(n) : -1 - Double(n)) }
                return .int(major == 0 ? Int64(n) : -1 - Int64(n))
            case 3:
                let k = try count()
                defer { i += k }
                guard let s = String(validatingUTF8: b[i..<i + k].map { CChar(bitPattern: $0) } + [0]), s.utf8.count == k else { throw Malformed(why: "it has text that isn't UTF-8") }

                return .text(s)
            case 4:
                let k = try count()
                var a = [CBOR]()
                for _ in 0..<k { a.append(try item(depth + 1)) }

                return .array(a)
            case 5:
                let k = try count()
                var m = [String: CBOR]()

                for _ in 0..<k {
                    guard case .text(let key) = try item(depth + 1) else { throw Malformed(why: "it has a key that isn't text") }
                    guard m.updateValue(try item(depth + 1), forKey: key) == nil else { throw Malformed(why: "it gives “\(key)” twice") }
                }

                return .map(m)
            case 6: return try item(depth + 1)   // (a tag: what it says about the value isn't needed)
            default: throw Malformed(why: "it has raw bytes in it")
            }
        }
    }
}
