// Ported from src/stars.rs.
import Foundation

/// Real-sky star catalogue (HYG v4.1: Hipparcos + Yale BSC + Gliese) packed into a
/// cube-map grid the fragment shader can search in O(1).
///
/// Each cube face is split into GRID x GRID cells; each cell stores up to SLOTS
/// stars, including stars from neighbouring cells (even across face edges) that
/// lie within MARGIN of it, so the shader only ever reads one cell.
/// Texel = (u, v in cell units relative to the cell origin, ln(flux) - ln Y(T), T).
///
/// Catalogue format (stars.bin, little-endian): a u32 star count n, then n records
/// of four f32: right ascension (rad), declination (rad), visual magnitude, B−V.
public enum Stars {
    public static let grid: Int = 128

    /// Stars kept per cell, brightest first. With 8, 1.7% of the catalogue was lost in
    /// crowded cells (down to magnitude 6.5); with 16, 0.01% (fainter than 7.6).
    public static let slots: Int = 16
    static let margin: Double = 0.4
    public static let empty: Float = -100.0

    public struct StarGrid {
        public var width: Int
        public var height: Int

        /// RGBA texels, row-major, width × height × 4 (an RGBA16F/RGBA32F texture).
        public var texels: [Float]
        public var count: Int

        /// Catalogue stars missing from their own cell (crowded out by brighter ones).
        public var lost: Int
    }

    public enum CatalogError: Error {
        case truncated(expected: Int, actual: Int)
    }

    /// Builds the grid from the catalogue file (the bundled stars.bin).
    public static func build(url: URL, perLuminance: Bool = true) throws -> StarGrid {
        try build(catalog: Data(contentsOf: url), perLuminance: perLuminance)
    }

    /// Builds the grid from the catalogue's bytes.
    /// `perLuminance`: store ln flux with the star's rest-frame luminance divided out, as the Rust renderer's shader wants (the default);
    /// false stores ln flux itself (relative to a magnitude-6 star), and skips a Planck integral per star.
    public static func build(catalog: Data, perLuminance: Bool = true) throws -> StarGrid {
        let bytes = [UInt8](catalog)
        guard bytes.count >= 4 else { throw CatalogError.truncated(expected: 4, actual: bytes.count) }

        let u32 = { (o: Int) -> UInt32 in
            UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24
        }

        let n = Int(u32(0))
        guard bytes.count >= 4 + n * 16 else { throw CatalogError.truncated(expected: 4 + n * 16, actual: bytes.count) }

        let rd = { (i: Int, k: Int) -> Double in Double(Float(bitPattern: u32(4 + (i * 4 + k) * 4))) }
        let GRID = grid, SLOTS = slots
        let cells = 6 * GRID * GRID

        // (texel, magnitude, catalogue index): kept brightest first; the index keeps
        // the sort stable, as Rust's sort_by is.
        var bins = [[(SIMD4<Float>, Float, Int)]](repeating: [], count: cells)

        for i in 0..<n {
            let (ra, dec, mag, bv) = (rd(i, 0), rd(i, 1), rd(i, 2), rd(i, 3))
            let d = [cos(dec) * cos(ra), cos(dec) * sin(ra), sin(dec)]
            let t = min(Spectrum.bvToKelvin(bv), 40000.0)

            // Visual flux relative to a magnitude-6 star, stored with the rest-frame
            // luminance divided out so the shader can multiply by Y(gT) directly.
            let lnFlux = -0.4 * (mag - 6.0) * M_LN10 - (perLuminance ? Spectrum.lnLuminance(t) : 0)

            for face in 0..<6 {
                let (ax, sign) = (face / 2, face % 2 == 0 ? 1.0 : -1.0)
                let m = d[ax] * sign
                if m < 0.45 { continue }

                let fu = (d[(ax + 1) % 3] / m + 1.0) * 0.5 * Double(GRID)
                let fv = (d[(ax + 2) % 3] / m + 1.0) * 0.5 * Double(GRID)
                let range = { (f: Double) -> (Int, Int) in
                    (Int(max((f - margin).rounded(.down), 0.0)), min(Int((f + margin).rounded(.down)), GRID - 1))
                }

                let ((u0, u1), (v0, v1)) = (range(fu), range(fv))

                for cv in stride(from: v0, through: v1, by: 1) {
                    for cu in stride(from: u0, through: u1, by: 1) {
                        bins[(face * GRID + cv) * GRID + cu].append((SIMD4<Float>(
                            Float(fu - Double(cu)),
                            Float(fv - Double(cv)),
                            Float(lnFlux),
                            Float(t)), Float(mag), i))
                    }
                }
            }
        }

        let width = GRID * SLOTS
        let height = 6 * GRID
        var texels = [Float](repeating: 0, count: width * height * 4)

        for face in 0..<6 {
            for cv in 0..<GRID {
                for cu in 0..<GRID {
                    // By apparent magnitude: the stored ln(flux) − ln Y(T) is not brightness.
                    let bin = bins[(face * GRID + cv) * GRID + cu].sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2 }

                    for k in 0..<SLOTS {
                        let o = ((face * GRID + cv) * width + cu * SLOTS + k) * 4

                        if k < bin.count {
                            let s = bin[k].0

                            texels[o] = s.x
                            texels[o + 1] = s.y
                            texels[o + 2] = s.z
                            texels[o + 3] = s.w
                        } else {
                            texels[o + 2] = empty
                        }
                    }
                }
            }
        }

        var lost = 0

        for i in 0..<n {
            let (ra, dec) = (rd(i, 0), rd(i, 1))
            let d = [cos(dec) * cos(ra), cos(dec) * sin(ra), sin(dec)]

            // Largest |component|, the last of equals (as Rust's max_by).
            var ax = 0
            for p in 1..<3 where abs(d[p]) >= abs(d[ax]) { ax = p }

            let face = ax * 2 + (d[ax].sign == .plus ? 0 : 1)
            let m = abs(d[ax])
            let fu = (d[(ax + 1) % 3] / m + 1.0) * 0.5 * Double(GRID)
            let fv = (d[(ax + 2) % 3] / m + 1.0) * 0.5 * Double(GRID)
            let (cu, cv) = (min(Int(max(fu, 0)), GRID - 1), min(Int(max(fv, 0)), GRID - 1))
            let o = ((face * GRID + cv) * width + cu * SLOTS) * 4
            let (u, v) = (Float(fu - Double(cu)), Float(fv - Double(cv)))

            if !(0..<SLOTS).contains(where: { k in texels[o + k * 4] == u && texels[o + k * 4 + 1] == v }) {
                lost += 1
            }
        }

        return StarGrid(width: width, height: height, texels: texels, count: n, lost: lost)
    }
}
