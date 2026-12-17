// How dark the middle of a ring is, as the EHT measures it: by fitting a crescent to the picture, rather than from the blurred picture
// itself, whose beam spills the ring's light into the hole.
import Dispatch
import Foundation

/// The EHT's "xs-ring" (2019 Paper VI, §5.1 and appendix B): a round, evenly lit disc with a round hole, not quite centred, brighter to one
/// side, with a dim floor in the hole, all smoothed by a Gaussian; and soft elliptical blobs for the light that isn't the ring's.
/// They fit it to the telescope's visibilities; here it is blurred as the picture was, and fitted to that by least squares, which is the same
/// with the fine detail weighted down by the beam.
public enum Crescent {
    public struct Fit: Sendable {
        /// R_out + R_in, in the picture's units; the crescent's width with its smoothing, and the smoothing alone, over the diameter (eqs. 20–22)
        public var diameter = 0.0, width = 0.0, sharpness = 0.0
        /// f_c: the floor's brightness over the crescent's mean (eq. 23)
        public var floor = 0.0
        /// How lopsided it is, |∫I e^{iφ}| / ∫I round its middle (0: even); and where its brightest side is, degrees anticlockwise from up
        public var asymmetry = 0.0, angle = 0.0
        /// What is left over: rms, over the picture's brightest
        public var residual = 0.0
    }

    /// The picture on a coarse grid: n × n pixels, each `pixel` across, the hole in the middle
    private struct Grid {
        let n: Int, pixel: Double
        func at(_ i: Int) -> Double { (Double(i) + 0.5 - 0.5 * Double(n)) * pixel }
    }

    private struct Shape {
        var x, y, outer, inner, hx, hy, tilt, cosPhi, sinPhi, light, floor, smooth: Double

        // (every number is free to run from −∞ to ∞: kept in range here)
        init(_ p: [Double]) {
            x = p[0]
            y = p[1]
            outer = exp(p[2])
            inner = outer / (1 + exp(-p[3]))
            cosPhi = cos(p[5])
            sinPhi = sin(p[5])

            let off = (outer - inner) * tanh(p[4])

            hx = x + off * cosPhi
            hy = y + off * sinPhi
            tilt = tanh(p[6])
            light = exp(p[7])
            floor = light * exp(p[8])
            smooth = exp(p[9])
        }
    }

    /// The fit to `image` (row-major, y up, width × width, the hole near its middle), which a beam (full width at half its height) has already blurred. `pixel`: how wide its pixels
    /// are, in the same units as `beam` and `guess`, the ring's rough diameter; blobs: how many (the EHT used two or three)
    public static func fit(_ image: [Double], width w: Int, pixel: Double, beam: Double, guess: Double, blobs: Int = 2) -> Fit? {
        guard w > 8, image.count == w * w, pixel > 0, beam > 0, guess > 0 else { return nil }

        // coarse enough to be quick, fine enough for the beam and the ring
        let each = max(1, Int(max(beam / 6, guess / 30) / pixel)), n = min(w / each, Int(3 * guess / (Double(each) * pixel)))
        let g = Grid(n: n, pixel: Double(each) * pixel), from = (w - n * each) / 2
        var seen = [Double](repeating: 0, count: n * n)

        for j in 0..<n * each { for i in 0..<n * each {
            seen[j / each * n + i / each] += image[(j + from) * w + i + from] / Double(each * each)
        } }

        guard n > 8, let top = seen.max(), top > 0, top.isFinite else { return nil }

        for i in seen.indices { seen[i] /= top }

        let s = beam / 2.354820, goal = seen
        var found = [(p: [Double], left: Double)?](repeating: nil, count: 4)

        // Brightest to each side in turn, all of them all the way: in a clumpy picture the blobs can take the ring's place, and the start that
        // does best early on is often one of those
        found.withUnsafeMutableBufferPointer { found in
            nonisolated(unsafe) let found = found

            DispatchQueue.concurrentPerform(iterations: 4) { side in
                var p = [0, 0, log(0.6 * guess), 1, 0, Double(side) * .pi / 2, 0.3, 0, -2, log(0.1 * beam)]

                for k in 0..<blobs {
                    let a = Double(side) * .pi / 2 + Double(k) * .pi
                    p += [-2.5, 0.5 * guess * cos(a), 0.5 * guess * sin(a), log(0.4 * guess), log(0.4 * guess), 0]
                }

                found[side] = descend(p, to: goal, steps: 100) { draw($0, g, s, blobs) }
            }
        }

        guard let end = found.compactMap({ $0 }).min(by: { $0.left < $1.left }) else { return nil }

        let c = Shape(end.p), soft = 2.354820 * c.smooth
        var f = Fit()

        f.diameter = c.outer + c.inner
        f.width = (c.outer - c.inner + soft) / f.diameter
        f.sharpness = soft / f.diameter
        f.residual = (end.left / Double(n * n)).squareRoot()

        // (the slope across the crescent leaves its mean nearly as it was: summed)
        var light = 0.0, area = 0.0, re = 0.0, im = 0.0

        for j in 0..<200 { for i in 0..<200 {
            let x = (Double(i) + 0.5) / 100 - 1, y = (Double(j) + 0.5) / 100 - 1, px = c.x + x * c.outer, py = c.y + y * c.outer
            guard x * x + y * y < 1, hypot(px - c.hx, py - c.hy) > c.inner else { continue }

            let here = c.light * (1 + c.tilt * (x * c.cosPhi + y * c.sinPhi)), out = max(hypot(x, y), 1e-9)

            light += here
            area += 1
            re += here * y / out
            im -= here * x / out
        } }

        guard area > 0, light > 0 else { return nil }

        // the crescent's light over the area it is smoothed across (as eq. 24)
        let out = c.outer + 0.5 * soft, hole = max(c.inner - 0.5 * soft, 0)
        let spread = (out * out - hole * hole) / (c.outer * c.outer - c.inner * c.inner), mean = light / area / spread

        f.floor = c.floor / mean
        f.asymmetry = hypot(re, im) / light
        f.angle = (atan2(im, re) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        return f
    }

    /// The model as the beam leaves it
    private static func draw(_ p: [Double], _ g: Grid, _ beam: Double, _ blobs: Int) -> [Double] {
        let c = Shape(p), n = g.n
        var a = [Double](repeating: 0, count: n * n)

        // (a pixel the edge runs through: the part of it inside)
        func inside(_ r: Double, _ edge: Double) -> Double { min(max((edge - r) / g.pixel + 0.5, 0), 1) }

        for j in 0..<n {
            let y = g.at(j)

            for i in 0..<n {
                let x = g.at(i), o = inside(hypot(x - c.x, y - c.y), c.outer), h = min(inside(hypot(x - c.hx, y - c.hy), c.inner), o)
                a[j * n + i] = (o - h) * c.light * max(1 + c.tilt * ((x - c.x) * c.cosPhi + (y - c.y) * c.sinPhi) / c.outer, 0) + h * c.floor
            }
        }

        let s = (beam * beam + c.smooth * c.smooth).squareRoot() / g.pixel, reach = min(Int((3.5 * s).rounded(.up)), n)
        var k = (-reach...reach).map { exp(-0.5 * Double($0 * $0) / (s * s)) }
        let sum = k.reduce(0, +)

        for i in k.indices { k[i] /= sum }

        var half = a

        for along in [1, n] {
            let across = along == 1 ? n : 1

            a.withUnsafeBufferPointer { a in half.withUnsafeMutableBufferPointer { o in k.withUnsafeBufferPointer { k in
                for line in 0..<n { for i in 0..<n {
                    var v = 0.0
                    for q in max(0, i - reach)...min(n - 1, i + reach) { v += k[q - i + reach] * a[line * across + q * along] }

                    o[line * across + i * along] = v
                } }
            } } }

            swap(&a, &half)
        }

        for b in 0..<blobs {
            let q = Array(p[(10 + 6 * b)..<(16 + 6 * b)]), height = exp(q[0]), cs = cos(q[5]), sn = sin(q[5])
            let sx = (exp(2 * q[3]) + beam * beam).squareRoot(), sy = (exp(2 * q[4]) + beam * beam).squareRoot()   // (blurred as well)

            for j in 0..<n { for i in 0..<n {
                let x = g.at(i) - q[1], y = g.at(j) - q[2], u = (x * cs + y * sn) / sx, v = (y * cs - x * sn) / sy
                a[j * n + i] += height * exp(-0.5 * (u * u + v * v))
            } }
        }

        return a
    }

    /// Least squares by Levenberg and Marquardt's way (Marquardt 1963), slopes by differences
    private static func descend(_ start: [Double], to goal: [Double], steps: Int, _ model: ([Double]) -> [Double]) -> (p: [Double], left: Double) {
        let n = start.count
        func miss(_ a: [Double]) -> Double { zip(a, goal).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } }
        var p = start, now = model(p), left = miss(now), damp = 1e-2

        for _ in 0..<steps {
            let slopes: [[Double]] = (0..<n).map { k in
                var q = p
                q[k] += 1e-4
                return zip(model(q), now).map { ($0 - $1) / 1e-4 }
            }

            var m = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: n)

            for a in 0..<n {
                for b in a..<n {
                    m[a][b] = zip(slopes[a], slopes[b]).reduce(0) { $0 + $1.0 * $1.1 }
                    m[b][a] = m[a][b]
                }

                for i in goal.indices { m[a][n] += slopes[a][i] * (goal[i] - now[i]) }
            }

            var better = false, gain = 0.0

            for _ in 0..<8 {
                var t = m
                for a in 0..<n { t[a][a] += damp * (m[a][a] + 1e-9) }

                let q = zip(p, solve(t)).map { $0 + min(max($1, -1), 1) }, then = model(q), l = miss(then)

                if l < left {
                    (gain, p, now, left, better) = (left - l, q, then, l, true)
                    damp = max(0.3 * damp, 1e-9)
                    break
                }

                damp *= 5
            }

            if !better || gain < 1e-7 * left { break }
        }

        return (p, left)
    }

    /// Gaussian elimination, the largest pivot first; the last column is the right-hand side
    private static func solve(_ a: [[Double]]) -> [Double] {
        var a = a
        let n = a.count

        for c in 0..<n {
            a.swapAt(c, (c..<n).max { abs(a[$0][c]) < abs(a[$1][c]) }!)
            guard abs(a[c][c]) > 1e-300 else { return [Double](repeating: 0, count: n) }

            for r in c + 1..<n {
                let f = a[r][c] / a[c][c]
                for k in c...n { a[r][k] -= f * a[c][k] }
            }
        }

        var x = [Double](repeating: 0, count: n)

        for r in (0..<n).reversed() {
            x[r] = (a[r][n] - (r + 1..<n).reduce(0) { $0 + a[r][$1] * x[$1] }) / a[r][r]
        }

        return x
    }
}
