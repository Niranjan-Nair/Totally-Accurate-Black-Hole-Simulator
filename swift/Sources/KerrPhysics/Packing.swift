import Foundation

/// Grids of whole numbers that vary smoothly, packed small: each is told by how far it is from what its neighbours say, and those differences,
/// mostly small, written in as few bits as a block of them needs (Rice 1979; Golomb 1966)
public enum Packing {
    public struct Writer {
        public private(set) var bytes: [UInt8] = []
        private var hold: UInt64 = 0, held = 0

        public init() {}

        public mutating func put(_ v: UInt32, bits: Int) {
            hold |= UInt64(v) << UInt64(held)
            held += bits

            while held >= 8 {
                bytes.append(UInt8(truncatingIfNeeded: hold))
                hold >>= 8
                held -= 8
            }
        }

        public mutating func finish() {
            if held > 0 { bytes.append(UInt8(truncatingIfNeeded: hold)) }

            hold = 0
            held = 0
        }
    }

    public struct Reader {
        private let bytes: [UInt8]
        private var at = 0, hold: UInt64 = 0, held = 0

        public init(_ b: [UInt8]) { bytes = b }

        public mutating func get(_ bits: Int) -> UInt32 {
            while held < bits {
                hold |= UInt64(at < bytes.count ? bytes[at] : 0) << UInt64(held)
                at += 1
                held += 8
            }

            let v = UInt32(truncatingIfNeeded: hold & ((1 << UInt64(bits)) - 1))

            hold >>= UInt64(bits)
            held -= bits
            return v
        }
    }

    private static let block = 32, long = 24   // numbers a block; a run of ones this long: the number follows whole

    /// The differences along one axis after another, in place; back: undone
    static func differences(_ q: inout [Int32], _ n: (Int, Int, Int), _ way: Int, back: Bool) {
        // which axes: those that did best on the gas and its field
        let axes = [[2], [2, 1], [2, 1, 0], [1], [0]][way], step = [n.0 * n.1, n.0, 1], size = [n.2, n.1, n.0]

        for a in back ? axes.reversed() : axes {
            let s = step[a], m = size[a]

            if back { for i in 0..<q.count where i / s % m > 0 { q[i] &+= q[i - s] } } else { for i in (0..<q.count).reversed() where i / s % m > 0 { q[i] &-= q[i - s] } }
        }
    }

    /// n: how many along each axis, the first the quickest to vary
    public static func pack(_ q: [Int32], _ n: (Int, Int, Int), into w: inout Writer) {
        var best: [UInt8] = [], least = Int.max, way = 0

        for c in 0..<5 {
            var d = q, t = Writer()

            differences(&d, n, c, back: false)
            write(d, &t)
            t.finish()

            if t.bytes.count < least {
                least = t.bytes.count
                best = t.bytes
                way = c
            }
        }

        w.put(UInt32(way), bits: 8)
        w.put(UInt32(best.count), bits: 32)
        for b in best { w.put(UInt32(b), bits: 8) }
    }

    public static func unpack(_ n: (Int, Int, Int), from r: inout Reader) -> [Int32] {
        let way = min(Int(r.get(8)), 4), bytes = Int(r.get(32)), count = n.0 * n.1 * n.2
        guard bytes <= 8 * count + 64 else { return [Int32](repeating: 0, count: count) }

        var t = Reader((0..<bytes).map { _ in UInt8(r.get(8)) }), q = [Int32](repeating: 0, count: count), k = 0

        for i in 0..<count {
            if i % block == 0 { k = Int(t.get(5)) }

            var ones: UInt32 = 0
            while ones < long, t.get(1) == 1 { ones += 1 }

            let z = ones == UInt32(long) ? t.get(32) : ones << UInt32(k) | (k > 0 ? t.get(k) : 0)
            q[i] = Int32(bitPattern: z >> 1) ^ -Int32(bitPattern: z & 1)
        }

        differences(&q, n, way, back: true)
        return q
    }

    private static func write(_ d: [Int32], _ w: inout Writer) {
        for s in stride(from: 0, to: d.count, by: block) {
            let z = d[s..<min(s + block, d.count)].map { UInt32(bitPattern: $0 << 1 ^ $0 >> 31) }
            func cost(_ k: Int) -> Int { z.reduce(0) { $0 + (Int($1 >> UInt32(k)) < long ? Int($1 >> UInt32(k)) + 1 + k : long + 32) } }
            let k = (0..<28).min { cost($0) < cost($1) }!

            w.put(UInt32(k), bits: 5)

            for v in z {
                let ones = v >> UInt32(k)

                if ones < long {
                    w.put((1 << ones) - 1, bits: Int(ones) + 1)
                    if k > 0 { w.put(v & ((1 << UInt32(k)) - 1), bits: k) }
                } else {
                    w.put((1 << UInt32(long)) - 1, bits: long)
                    w.put(v, bits: 32)
                }
            }
        }
    }
}
