// How an apple comes apart on its way in. Tides break a real apple (its size, weight and strength: KerrPhysics Breakup) where they
// outdo its flesh, then its pieces, and theirs: each half as big stands four times the tide. Pieces come loose at rest to each other
// and from then on fall freely, each turned as it was.
// What is drawn is that apple, magnified as it was when whole. The pieces' drift is that of the real, tiny one (linear, so it magnifies
// as it is): at the size drawn, the stream would also bend along its orbit, which this leaves out. Pieces don't push on each other.
import Foundation
import simd
import KerrPhysics

struct AppleStrain {
    static let levels = 5, knots = 256                   // halvings: 2 × 2 × 2 pieces each time; moments along the path it is worked out at
    static let row = 2 + 3 * levels                      // what a moment takes: (magnification, reach, levels broken), the box round it all, then each level's drift

    private(set) var table: [SIMD4<Float>] = []
    private(set) var broke = 0.0                         // when it first gave way, in the chart's time

    /// nil if it holds together all the way
    init?(_ path: [Apple.Moment], pt: Double, size: Double) {
        func tide(_ m: Apple.Moment) -> simd_double3x3 {
            let t = Kerr.tidalTensorS(m.x, u: Apple.velocity(m.x, m.p, pt), e: [m.e.0, m.e.1, m.e.2], a: settings.spin, q: settings.charge, sig: 1)
            return simd_double3x3(rows: t.map { D3($0[0], $0[1], $0[2]) })
        }

        func pull(_ e: simd_double3x3) -> Double { -Kerr.sym3Eigenvalues((0..<3).map { i in (0..<3).map { e[$0][i] } }).x }

        let limit = Breakup.limit(size: Breakup.radius, mSun: settings.mass)
        guard let low = path.min(by: { rKS($0.x) < rKS($1.x) }), pull(tide(low)) > limit else { return nil }

        // the tides at most every fourth step of the path (0.06 r^{3/2}), and at each moment kept
        var drift = [Breakup.Drift](repeating: .init(), count: AppleStrain.levels), loose = 0
        var before = path[0], eBefore = tide(before), at = 0

        for k in 0..<AppleStrain.knots {
            let to = Int((Double(k) / Double(AppleStrain.knots - 1) * Double(path.count - 1)).rounded())

            while at < to {
                at = min(at + 4, to)
                let m = path[at], e = tide(m)

                for n in 0..<loose { drift[n].step(eBefore, e, m.tau - before.tau) }

                let p = pull(e)

                while loose < AppleStrain.levels && p > limit * pow(4, Double(loose)) {
                    if loose == 0 { broke = m.t }
                    loose += 1
                }

                before = m
                eBefore = e
            }

            add(drift, loose, r: rKS(before.x), size)
        }
    }

    /// One moment's row. However far it has been drawn out, it is drawn no longer than 0.5 r each way: the magnification falls instead
    private mutating func add(_ drift: [Breakup.Drift], _ loose: Int, r: Double, _ size: Double) {
        let moved = drift.map { $0.place - matrix_identity_double3x3 }
        var reach = 1.34, box = D3(repeating: 1.25)   // (in radii, BOUND for one; the box's half-widths along the axes it carries)

        for n in 0..<loose {
            let corners = [D3(1, 1, 1), D3(1, 1, -1), D3(1, -1, 1), D3(-1, 1, 1)]   // (no piece starts further from its parent's middle than these, × 0.7)
            reach += 0.7 * pow(0.5, Double(n)) * corners.map { length(moved[n] * $0) }.max()!
            box += 0.7 * pow(0.5, Double(n)) * corners.map { abs(moved[n] * $0) }.reduce(D3()) { simd_max($0, $1) }
        }

        table.append(SIMD4(Float(min(1, 0.5 * r / (reach * size))), Float(reach), Float(loose), 0))
        table.append(SIMD4<Float>(SIMD4(box, 0)))
        for m in moved { for i in 0..<3 { table.append(SIMD4<Float>(SIMD4(m[i], 0))) } }
    }
}
