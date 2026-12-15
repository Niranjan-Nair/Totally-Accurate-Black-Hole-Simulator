// What the fluid grid holds, measured: its eddies (for the work on making them come out of the flow by themselves; docs/gas-sim-log.md)
import Foundation
import Metal
import AppKit

/// The flow's velocity relative to its mean orbit, and where that spins: vorticity ω' = (1/r) ∂_r(r v'_φ) − (1/r) ∂_φ v'_r, and the
/// Okubo–Weiss parameter Q' = s_n² + s_s² − ω'² (Okubo 1970; Weiss 1991), in polar coordinates. Q' < 0: rotation beats strain, an eddy's
/// core. In a Keplerian disc only anticyclones (ω' < 0, turning against the orbit's shear) last (Marcus 1990; Godon & Livio 1999).
struct FlowField {
    let W: Int, H: Int, r: [Double], omega: [Double]     // per ring: radius, mean angular velocity
    var sigma: [Double], w: [Double] = [], q: [Double] = []         // per cell: Σ, ω' / Ω, Q' / Ω²

    /// (only when the GPU is done with the flow: reading a texture it is writing can corrupt it)
    init(_ flow: FlowGrid, _ d: Disc) {
        var px = [Float](repeating: 0, count: FlowGrid.W * FlowGrid.H * 4)

        flow.now.getBytes(&px, bytesPerRow: FlowGrid.W * 16, from: MTLRegionMake2D(0, 0, FlowGrid.W, FlowGrid.H), mipmapLevel: 0)
        self.init(px, d)
    }

    /// From a copy of the flow's cells (Σ, Σv_r, Σ r v_φ, A), row by row
    init(_ px: [Float], _ d: Disc) {
        W = FlowGrid.W
        H = FlowGrid.H

        let g = FlowGrid.grid(d), dphi = 2 * Double.pi / Double(W)
        let rs = (0..<H).map { g.rmin * exp((Double($0) + 0.5) * g.dl) }

        r = rs
        var vr = [Double](repeating: 0, count: W * H), vp = vr
        sigma = vr

        for j in 0..<H { for i in 0..<W {
            let o = (j * W + i) * 4, s = Double(px[o])

            sigma[j * W + i] = s
            vr[j * W + i] = Double(px[o + 1]) / s
            vp[j * W + i] = Double(px[o + 2]) / (s * rs[j])
        } }

        var mr = [Double](repeating: 0, count: H), mp = mr

        for j in 0..<H {
            for i in 0..<W {
                mr[j] += vr[j * W + i]
                mp[j] += vp[j * W + i]
            }

            mr[j] /= Double(W)
            mp[j] /= Double(W)
        }

        let oms = (0..<H).map { mp[$0] / rs[$0] }
        omega = oms

        var w = [Double](repeating: 0, count: W * H), q = w
        let rr = rs, ww = W, HH = H
        func at(_ a: [Double], _ i: Int, _ j: Int) -> Double { a[j * ww + (i + ww) % ww] }

        for j in 1..<(HH - 1) {
            let rj = rr[j], dr = rj * g.dl, om = max(abs(oms[j]), 1e-9)

            for i in 0..<ww {
                func ur(_ i: Int, _ j: Int) -> Double { at(vr, i, j) - mr[j] }
                func up(_ i: Int, _ j: Int) -> Double { at(vp, i, j) - mp[j] }

                let drUr = (ur(i, j + 1) - ur(i, j - 1)) / (2 * dr), dpUr = (ur(i + 1, j) - ur(i - 1, j)) / (2 * rj * dphi)
                let drUp = (up(i, j + 1) - up(i, j - 1)) / (2 * dr), dpUp = (up(i + 1, j) - up(i - 1, j)) / (2 * rj * dphi)
                let u = ur(i, j), v = up(i, j)
                let vort: Double = drUp + v / rj - dpUr
                let sn: Double = drUr - dpUp - u / rj
                let ss: Double = drUp - v / rj + dpUr
                let qq: Double = sn * sn + ss * ss - vort * vort

                w[j * ww + i] = vort / om
                q[j * ww + i] = qq / (om * om)
            }
        }

        self.w = w
        self.q = q
    }

    struct Vortex { var cells = 0, rMin = 1e9, rMax = 0.0, iMin = Int.max, iMax = Int.min, wMin = 0.0, rc = 0.0 }

    /// Connected anticyclonic cores (Q' < 0, ω' < −threshold Ω), at least `least` cells, round the orbit as one
    func census(threshold: Double = 0.1, least: Int = 8) -> [Vortex] {
        let dl = log(r[1] / r[0])
        var seen = [Bool](repeating: false, count: W * H), out = [Vortex]()
        let top = Int(Double(H) * 0.9)   // (not in the outermost rings, where the flow is relaxed to the reservoir)

        for j0 in 2..<top { for i0 in 0..<W {
            let k0 = j0 * W + i0
            guard !seen[k0], q[k0] < 0, w[k0] < -threshold else { continue }

            var v = Vortex(), stack = [(i0, j0, i0)], wsum = 0.0   // (i unwrapped, for the extent round the orbit)
            seen[k0] = true

            while let (iu, j, _) = stack.popLast() {
                let k = j * W + (iu % W + W) % W

                v.cells += 1
                v.rMin = min(v.rMin, r[j])
                v.rMax = max(v.rMax, r[j])
                v.iMin = min(v.iMin, iu)
                v.iMax = max(v.iMax, iu)
                v.wMin = min(v.wMin, w[k])
                v.rc += r[j]
                wsum += 1

                for (di, dj) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let ni = iu + di, nj = j + dj
                    guard nj >= 2, nj < top else { continue }

                    let nk = nj * W + (ni % W + W) % W

                    if !seen[nk], q[nk] < 0, w[nk] < -threshold {
                        seen[nk] = true
                        stack.append((ni, nj, ni))
                    }
                }
            }

            v.rc /= wsum

            // (at least 3 rings across: a one-ring sliver along a shear layer is the grid's, not a vortex)
            if v.cells >= least && (v.rMax - v.rMin) >= 2 * v.rc * dl * 0.999 { out.append(v) }
        } }

        return out.sorted { $0.cells > $1.cells }
    }

    /// A map of ω'/Ω seen from above (blue: anticyclones; red: cyclones), as a PNG; black where Q' > 0 (strain wins), dimmed
    func map(_ path: String, size: Int = 900) {
        let rect = CGRect(x: 0, y: 0, width: size, height: size), edge = r.last!
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let buf = ctx.data!.bindMemory(to: UInt8.self, capacity: size * size * 4)
        let lr0 = log(r[0]), dl = log(r[1] / r[0])

        for y in 0..<size { for x in 0..<size {
            let X = (Double(x) + 0.5) / Double(size) * 2 - 1, Y = 1 - (Double(y) + 0.5) / Double(size) * 2
            let R = sqrt(X * X + Y * Y) * edge, o = (y * size + x) * 4
            var c = (0.0, 0.0, 0.0)
            let j = Int((log(max(R, 1e-9)) - lr0) / dl)

            if j >= 0 && j < H {
                let i = (Int((atan2(Y, X) / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1) * Double(W)) + W) % W, k = j * W + i
                let s = min(abs(w[k]) / 0.5, 1), lit = q[k] < 0 ? 1.0 : 0.35

                c = w[k] < 0 ? (0.15 * s * lit, 0.45 * s * lit, s * lit) : (s * lit, 0.3 * s * lit, 0.15 * s * lit)
            }

            buf[o] = UInt8(255 * c.0)
            buf[o + 1] = UInt8(255 * c.1)
            buf[o + 2] = UInt8(255 * c.2)
            buf[o + 3] = 255
        } }

        _ = rect
        try? NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    /// The mean disc by radius: Σ, Ω, κ²/Ω² (κ² = (1/r³) d(r⁴Ω²)/dr) and the vortensity ζ = κ²/(2ΩΣ). The Rossby wave instability
    /// needs an extremum of 1/ζ (Lovelace et al. 1999, eq. 6, for an isothermal disc)
    func profile() -> String {
        var s = "   r       Σ       Ω       κ²/Ω²    ζ = κ²/(2ΩΣ)"
        let sm = (0..<H).map { j in (0..<W).reduce(0.0) { $0 + sigma[j * W + $1] } / Double(W) }
        let dl = log(r[1] / r[0])

        for j in stride(from: 2, to: H - 2, by: 8) {
            let l4 = { (k: Int) in pow(r[k], 4) * omega[k] * omega[k] }
            let k2 = (l4(j + 1) - l4(j - 1)) / (2 * dl * r[j]) / pow(r[j], 3)

            s += String(format: "\n%6.2f  %7.4f  %7.4f  %7.3f   %8.4f", r[j], sm[j], omega[j], k2 / (omega[j] * omega[j]), k2 / (2 * omega[j] * sm[j]))
        }

        return s
    }

    /// Azimuthal modes of Σ on the ring nearest r0: |Σ_m| / Σ_0 for m = 1 … 8 (the Rossby wave instability grows a few low m)
    func modes(at r0: Double) -> [Double] {
        let j = r.indices.min { abs(r[$0] - r0) < abs(r[$1] - r0) }!
        let s0 = (0..<W).reduce(0.0) { $0 + sigma[j * W + $1] } / Double(W)

        return (1...8).map { m in
            var c = 0.0, s = 0.0
            for i in 0..<W {
                let a = 2 * Double.pi * Double(m) * (Double(i) + 0.5) / Double(W)

                c += sigma[j * W + i] * cos(a)
                s += sigma[j * W + i] * sin(a)
            }

            return 2 * sqrt(c * c + s * s) / Double(W) / s0
        }
    }

    /// The census, as text: how many eddies, where, how big, how strong
    func report(time: Double) -> String {
        let vs = census()
        var s = String(format: "t = %.0f M: %d anticyclonic cores (Q' < 0, ω' < −0.1 Ω, ≥ 8 cells)", time, vs.count)
        let rms = sqrt(w.reduce(0) { $0 + $1 * $1 } / Double(w.count))

        s += String(format: "   rms ω'/Ω %.3f", rms)

        for v in vs.prefix(8) {
            let dphi = Double(v.iMax - v.iMin + 1) / Double(W) * 2 * .pi
            s += String(format: "\n   r %5.2f  Δr %.2f M  Δφ %.0f°  (aspect %.1f)  %4d cells  ω'min %.2f Ω", v.rc, v.rMax - v.rMin, dphi * 180 / .pi, v.rc * dphi / max(v.rMax - v.rMin, 1e-3), v.cells, v.wMin)
        }

        return s
    }
}

/// Follows the eddies from one census to the next: each is matched to the nearest one found where the last one's centre would have
/// gone with its ring's mean orbit, so that how long a vortex lasts is measured, not read off the counts. Its age is in its own ring's
/// orbits, 2π/Ω, the unit a vortex's lifetime is given in (the loop's goal: 10, with nothing put into the flow).
final class VortexTracker {
    struct Track {
        let id: Int
        var rc: Double, phi: Double, born: Double, last: Double, cells: Int, orbits: Double
    }

    private(set) var tracks: [Track] = []
    private var nextID = 0

    func update(_ f: FlowField, _ vs: [FlowField.Vortex], time t: Double) {
        func om(_ r: Double) -> Double { f.omega[f.r.indices.min { abs(f.r[$0] - r) < abs(f.r[$1] - r) }!] }
        var out: [Track] = [], used = Set<Int>()

        for v in vs.prefix(40) {   // (largest first)
            let phi = (Double(v.iMin + v.iMax) / 2 + 0.5) / Double(f.W) * 2 * .pi, half = Double(v.iMax - v.iMin + 1) / Double(f.W) * .pi
            var best = -1, bd = Double.infinity

            for (k, tr) in tracks.enumerated() where !used.contains(k) {
                var dp = (phi - tr.phi - om(tr.rc) * (t - tr.last)).truncatingRemainder(dividingBy: 2 * .pi)
                if dp > .pi { dp -= 2 * .pi } else if dp < -.pi { dp += 2 * .pi }

                let dr = abs(v.rc - tr.rc)

                if dr < 0.6 * (v.rMax - v.rMin) + 0.3 && abs(dp) < half + 0.4, dr + abs(dp) * v.rc < bd {
                    bd = dr + abs(dp) * v.rc
                    best = k
                }
            }

            if best >= 0 {
                used.insert(best)
                var tr = tracks[best]

                tr.orbits += (t - tr.last) * om(v.rc) / (2 * .pi)
                tr.rc = v.rc
                tr.phi = phi
                tr.last = t
                tr.cells = v.cells
                out.append(tr)
            } else {
                out.append(Track(id: nextID, rc: v.rc, phi: phi, born: t, last: t, cells: v.cells, orbits: 0))
                nextID += 1
            }
        }

        tracks = out
    }

    var oldest: Track? { tracks.max { $0.orbits < $1.orbits } }

    func report() -> String {
        guard !tracks.isEmpty else { return "   tracked: none" }

        return "   tracked, oldest first:" + tracks.sorted { $0.orbits > $1.orbits }.prefix(3).map {
            String(format: "\n     #%d  r %.2f M  %d cells  since t = %.0f M: %.1f orbits", $0.id, $0.rc, $0.cells, $0.born, $0.orbits)
        }.joined()
    }
}
