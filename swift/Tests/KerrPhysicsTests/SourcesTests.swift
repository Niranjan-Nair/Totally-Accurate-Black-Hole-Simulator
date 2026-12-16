// Ported from the tests in ../src/sources.rs (all at q = 0), plus the Reissner–Nordström shadow.
import XCTest
import KerrPhysics

private func srcSynthetic(_ w: Int, _ h: Int, _ cx: Double, _ cy: Double, _ r: Double, _ sigma: Double, _ k: Double, _ phi0: Double) -> [Float] {
    var img = [Float](repeating: 0, count: w * h)

    for j in 0..<h {
        for i in 0..<w {
            let (dx, dy) = (Double(i) - cx, Double(j) - cy)
            let rr = (dx * dx + dy * dy).squareRoot()
            let phi = atan2(-dx, dy) // anticlockwise from up

            img[j * w + i] = Float(exp(-0.5 * ((rr - r) / sigma) * ((rr - r) / sigma)) * (1.0 + k * cos(phi - phi0)))
        }
    }

    return img
}

final class SourcesTests: XCTestCase {
    /// θ_g for the EHT's own numbers: M87* 6.5e9 suns at 16.8 Mpc is 3.8 µas
    /// (paper VI); Sgr A* 4.0e6 suns at 8.15 kpc is 4.8 µas (2022 paper I).
    func testThetaGMatchesTheEHTPapers() {
        let m87 = Sources.thetaGUas(massSuns: 6.5e9, distancePc: 16.8e6)
        let sgr = Sources.thetaGUas(massSuns: 4.0e6, distancePc: 8150.0)

        XCTAssertLessThan(abs(m87 - 3.8), 0.03, "\(m87)")
        XCTAssertLessThan(abs(sgr - 4.8), 0.08, "\(sgr)")
    }

    /// The presets' shadows against the measured rings. The EHT ring is the emission
    /// around the shadow, about 0–15% larger in its simulation library (paper VI),
    /// so the critical curve must sit within that band of the measured diameter.
    func testPresetShadowsFitTheEHTRings() {
        for s in Sources.all {
            guard let (ring, _) = s.ring else { continue }

            let d = Sources.shadowDiameter(spin: s.spin.v, inclDeg: s.incl.v) * Sources.thetaGUas(massSuns: s.mass.v, distancePc: s.distance.v)
            let ratio = ring / d

            XCTAssertTrue(ratio > 0.9 && ratio < 1.2, "\(s.name): \(ratio)")
        }
    }

    /// At a = 0 the shadow is a circle of diameter 2√27 M from any angle.
    func testSchwarzschildShadowDiameter() {
        for i in [5.0, 45.0, 90.0] {
            let d = Sources.shadowDiameter(spin: 0.0, inclDeg: i)
            XCTAssertLessThan(abs(d - 2.0 * 27.0.squareRoot()), 1e-3, "\(d)")
        }
    }

    /// A ring far off the image centre, so the search starts outside it and has to
    /// cross the ring itself without settling there.
    func testRingFitDoesNotSettleOnTheRing() {
        let img = srcSynthetic(300, 300, 190.0, 150.0, 40.0, 4.0, 0.5, 0.0)
        let f = Sources.fitRing(img, width: 300, height: 300)!

        XCTAssertTrue(abs(f.cx - 190.0) < 1.0 && abs(f.diameter - 80.0) < 1.5, "\(f)")
    }

    func testRingFitRecoversASyntheticCrescent() {
        let (cx, cy, r, sigma) = (163.0, 141.0, 70.0, 6.0)
        let img = srcSynthetic(320, 300, cx, cy, r, sigma, 0.6, 2.0)
        let f = Sources.fitRing(img, width: 320, height: 300)!

        XCTAssertTrue(abs(f.cx - cx) < 1.0 && abs(f.cy - cy) < 1.0, "\(f)")
        XCTAssertLessThan(abs(f.diameter - 2.0 * r), 1.5)
        XCTAssertLessThan(abs(f.width - 2.3548 * sigma), 1.0)

        // For I ∝ 1 + k cos(φ − φ₀) the asymmetry is k/2.
        XCTAssertLessThan(abs(f.asymmetry - 0.3), 0.02)
        XCTAssertLessThan(abs(f.angle - 2.0 * 180.0 / Double.pi), 2.0)
    }

    // MARK: - Charge

    /// Reissner–Nordström: a circle of diameter 2 r_ph²/√(r_ph² − 2r_ph + q²),
    /// r_ph = (3 + √(9 − 8q²))/2, from any angle (4 M at q = 1).
    func testReissnerNordstromShadowDiameter() {
        for q in [0.3, 0.7, 1.0] {
            let rph = (3.0 + (9.0 - 8.0 * q * q).squareRoot()) / 2.0
            let want = 2.0 * rph * rph / (rph * rph - 2.0 * rph + q * q).squareRoot()

            for i in [5.0, 45.0, 90.0] {
                let d = Sources.shadowDiameter(spin: 0.0, inclDeg: i, q: q)
                XCTAssertLessThan(abs(d - want), 1e-3, "q \(q) i \(i): \(d) vs \(want)")
            }
        }

        XCTAssertLessThan(abs(Sources.shadowDiameter(spin: 0.0, inclDeg: 30.0, q: 1.0) - 8.0), 1e-3)
    }

    /// Charge shrinks the shadow at fixed spin, and the settings carry it.
    func testChargeShrinksPresetShadowsAndReachesSettings() {
        for s in Sources.all where s.ring != nil {
            let d0 = Sources.shadowDiameter(spin: s.spin.v, inclDeg: s.incl.v)
            let q = 0.9 * (1.0 - s.spin.v * s.spin.v).squareRoot()
            let d1 = Sources.shadowDiameter(spin: s.spin.v, inclDeg: s.incl.v, q: q)

            XCTAssertLessThan(d1, d0, s.name)
        }

        let cyg = Sources.all.first { $0.name == "Cyg X-1" }!
        let set0 = Dictionary(uniqueKeysWithValues: Sources.rendererSettings(cyg, eht: false))
        let set1 = Dictionary(uniqueKeysWithValues: Sources.rendererSettings(cyg, eht: false, q: 0.05))

        XCTAssertEqual(set0["charge"], 0.0)
        XCTAssertEqual(set1["charge"], 0.05)
        XCTAssertEqual(set0["temp"], min(Kerr.diskPeakTemperature(a: 0.998, mSun: 21.2, mdotEdd: 0.02, j: Kerr.defaultTorque), 1e6))
        XCTAssertEqual(set1["temp"], min(Kerr.diskPeakTemperature(a: 0.998, q: 0.05, mSun: 21.2, mdotEdd: 0.02, j: Kerr.defaultTorque), 1e6))
    }

    /// A thin ring 42 across, blurred by beams up to the EHT's 20: the fit, corrected for the blur, gives its size back
    func testRingSizeThroughABeam() throws {
        let n = 121, c = 60.0, d = 42.0

        for beam in [5.0, 10, 20] {
            let s2 = pow(beam / 2.354_82, 2)
            var img = [Float](repeating: 0, count: n * n)

            for i in 0..<(n * n) {
                let x = Double(i % n) - c, y = Double(i / n) - c

                for k in 0..<180 {
                    let a = Double(k) * .pi / 90, dx = x - 0.5 * d * cos(a), dy = y - 0.5 * d * sin(a)
                    img[i] += Float(exp(-0.5 * (dx * dx + dy * dy) / s2))
                }
            }

            let f = try XCTUnwrap(Sources.fitRing(img, width: n, height: n)), back = Sources.unblurred(diameter: f.diameter, beam: beam)

            print(String(format: "ring of 42 through a beam of %.0f: seen %.1f, corrected %.1f", beam, f.diameter, back))
            XCTAssertEqual(back, d, accuracy: 1)
            if beam == 20 { XCTAssertLessThan(f.diameter, 39.5) }
        }
    }
}
