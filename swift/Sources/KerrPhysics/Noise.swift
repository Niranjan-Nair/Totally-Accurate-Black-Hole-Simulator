// Ported from src/noise.rs.
import Foundation

/// Tileable fractal value noise for the disk's surface-brightness fluctuations.
/// Generated on the CPU and uploaded as an RG8 texture (uNoise); no shader
/// recomputes the hash, but the integer arithmetic is kept identical to the Rust
/// (wrapping u32) so the texture is the same bytes.
public enum Noise {
    static func hash(_ x: UInt32, _ y: UInt32, _ seed: UInt32) -> Double {
        var h = (x &* 0x9E37_79B1) ^ (y &* 0x85EB_CA77) ^ (seed &* 0xC2B2_AE3D)

        h ^= h >> 15
        h = h &* 0x2C1B_3C6D
        h ^= h >> 12
        h = h &* 0x297A_2D39
        h ^= h >> 15
        return Double(h) / Double(UInt32.max)
    }

    static func value(_ u: Double, _ v: Double, _ period: UInt32, _ seed: UInt32) -> Double {
        let (x, y) = (u * Double(period), v * Double(period))
        let (ix, iy) = (x.rounded(.down), y.rounded(.down))
        let (fx, fy) = (x - ix, y - iy)
        let q = { (t: Double) -> Double in t * t * t * (t * (t * 6.0 - 15.0) + 10.0) }
        let (sx, sy) = (q(fx), q(fy))
        let w = { (dx: UInt32, dy: UInt32) -> Double in
            hash((UInt32(ix) + dx) % period, (UInt32(iy) + dy) % period, seed)
        }

        let top = w(0, 0) + (w(1, 0) - w(0, 0)) * sx
        let bot = w(0, 1) + (w(1, 1) - w(0, 1)) * sx

        return top + (bot - top) * sy
    }

    /// Two independent fBm channels (RG8), periodic in both axes.
    public static func fbmTexture(size: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: size * size * 2)

        for ch in UInt32(0)..<2 {
            var field = [Double](repeating: 0, count: size * size)
            var (lo, hi) = (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)

            for y in 0..<size {
                for x in 0..<size {
                    let (u, v) = (Double(x) / Double(size), Double(y) / Double(size))
                    var (sum, amp, period) = (0.0, 1.0, UInt32(8))

                    for oct in UInt32(0)..<6 {
                        sum += amp * value(u, v, period, 17 + ch * 101 + oct)
                        amp *= 0.55
                        period *= 2
                    }

                    field[y * size + x] = sum
                    lo = min(lo, sum)
                    hi = max(hi, sum)
                }
            }

            for (i, f) in field.enumerated() {
                // Rust's saturating `as u8` (NaN → 0).
                let b = ((f - lo) / (hi - lo)) * 255.0 + 0.5
                out[i * 2 + Int(ch)] = b.isNaN ? 0 : UInt8(min(max(b, 0), 255))
            }
        }

        return out
    }
}
