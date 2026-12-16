// Ported from ../src/sources.rs, with the hole's charge q (Kerr–Newman) in the readouts.
import Foundation

/// Real black holes, and what the Event Horizon Telescope measures from an image.
///
/// Each source carries its parameters with a flag saying whether the value is
/// measured (with the paper) or assumed for the picture. Spins and accretion rates
/// are, for every source here, inferred from models or assumed outright. No source
/// carries a charge (astrophysical holes are expected to be very nearly neutral);
/// the readouts take one, default 0, for exploring Kerr–Newman.
public enum Sources {
    /// One parsec in cm.
    public static let parsec: Double = 3.085_677_6e18

    /// Micro-arcseconds per radian.
    public static let uasPerRad: Double = 180.0 / Double.pi * 3600.0 * 1e6

    public struct Value: Sendable {
        public var v: Double

        /// True if measured; false if assumed or model-dependent.
        public var measured: Bool
        public var note: String
        public init(v: Double, measured: Bool, note: String) { (self.v, self.measured, self.note) = (v, measured, note) }
    }
    static func m(_ v: Double, _ note: String) -> Value { Value(v: v, measured: true, note: note) }
    static func a(_ v: Double, _ note: String) -> Value { Value(v: v, measured: false, note: note) }

    public struct Source: Sendable {
        public var name: String
        public var blurb: String

        /// Mass in suns, distance in parsecs, dimensionless spin, inclination in degrees
        /// (between the spin axis and the line of sight).
        public var mass: Value
        public var distance: Value
        public var spin: Value
        public var incl: Value

        /// 1 thin disk, 3 hot flow, 0 none.
        public var disk: UInt8

        /// Thin disk: accretion rate in Eddington units and colour correction.
        public var mdot: Value
        public var fcol: Double

        /// Hot flow: electron density at r = 1 M (cm⁻³), R_high and jet strength.
        public var ne0: Double
        public var rHigh: Double
        /// With the gas simulated: R_high, and R_low, ion over electron temperature where the field is strong
        public var simRHigh: Double = 0
        public var simRLow: Double = 0
        /// The density that gives the measured flux with the gas simulated (GRMHD, whose equations hold at any density), as ne0
        public var simNe0: Double = 0
        public var jet: Double

        /// Ring diameter the EHT measured (µas) and its 1σ error, if imaged.
        public var ring: (diameter: Double, error: Double)?
        /// Hot flow: plasma β in the midplane. Magnetically arrested discs, which the EHT's polarimetry favours for M87*
        /// (2021 paper VIII), hold β of order unity near the hole (McKinney, Tchekhovskoy & Blandford 2012); 10 otherwise.
        public var beta0: Double = 10

        /// Magnetic flux the gas carries onto the hole, φ = Φ/√(Ṁ r_g² c) (KerrPhysics Jet): 47 for a magnetically arrested disc
        public var flux: Double = 0
    }

    public static let all: [Source] = [
        Source(
            name: "M87*",
            blurb: "The first black hole imaged (EHT, 2019), in the giant elliptical galaxy M87, with a jet 5,000 light years long. Fed slowly by hot gas; seen at 230 GHz.",
            mass: m(6.16e9, "EHT 2025, from the ring over two years (+0.71 −0.57); stars' motions give 6.1 (+1.1 −0.6: Gebhardt et al. 2011) and 5.38 ± 0.26 (Liepold et al. 2026), at which no flow simulated here makes a ring over 34 µas wide"),
            distance: m(16.8e6, "EHT 2019 paper VI (±0.8 Mpc)"),
            spin: a(0.5, "fitted to the EHT's polarisation with the gas simulated (docs/physics.md); not measured: published estimates run from against the gas to 0.90 ± 0.05 (Tamburini et al. 2020, contested) and more"),
            incl: m(17.0, "from the jet's angle to the line of sight (Walker et al. 2018)"),
            disk: 3,
            mdot: a(7.7e-4 / Accretion.eddingtonRate(mSun: 6.16e9), "Ṁ ≈ (3–20)×10⁻⁴ M☉/yr from the EHT's polarimetry and GRMHD models (2021 paper VIII); geometric mean, ≈ 6×10⁻⁶ Eddington"),
            fcol: 1.0,
            ne0: 1.305e6,   // set so the 230 GHz picture's total flux is the EHT's 0.5 Jy (2019 paper IV): `--preset "M87*" --flux`
            rHigh: 160.0,
            simRHigh: 160.0,   // fitted, with simRLow, to the EHT's polarisation; heating simulations give 5.4 and 3.2 (Chael 2025), and far too much of it
            simRLow: 10.0,
            simNe0: 8.06e5,   // the same flux, the middle of 21 moments over 4000 M: `--radiogas FILE --fitflux 0.5`
            jet: 1.0,
            ring: (42.0, 3.0),
            beta0: 1.0,
            flux: Jet.madFlux   // only magnetically arrested models pass the EHT's polarimetry and jet power (2021 paper VIII)
        ),
        Source(
            name: "Sgr A*",
            blurb: "The hole at the centre of the Milky Way (EHT, 2022), 1,600 times nearer than M87* and 1,500 times lighter. No jet is seen.",
            mass: m(4.297e6, "GRAVITY 2022, from the orbit of the star S2 (±0.012)"),
            distance: m(8277.0, "GRAVITY 2022 (±9 pc)"),
            spin: a(0.9, "Daly et al. 2024, from its radio and X-ray outflow (0.90 ± 0.06); the EHT's best model has 0.94 (2024 paper VIII); other methods disagree, down to below 0.1 (Fragione & Loeb 2020)"),
            incl: a(30.0, "assumed; the EHT models favour 30° or less (2022 paper V)"),
            disk: 3,
            mdot: a(7.0e-9 / Accretion.eddingtonRate(mSun: 4.297e6), "Ṁ ≈ (5.2–9.5)×10⁻⁹ M☉/yr in the EHT's best-scoring models (2022 paper V); ≈ 7×10⁻⁸ Eddington"),
            fcol: 1.0,
            ne0: 1.432e7,   // set so the 230 GHz picture's total flux is the EHT's 2.4 Jy (2022 paper II): `--preset "Sgr A*" --flux`
            rHigh: 10.0,
            simRHigh: 40.0,   // fitted, with simRLow, to the EHT's polarisation; heating simulations give about 3 (Salas et al. 2025), and too much of it
            simRLow: 10.0,
            simNe0: 1.65e7,   // … and 2.4 Jy
            jet: 0.0,
            ring: (51.8, 2.3)
        ),
        Source(
            name: "Cyg X-1",
            blurb: "The first black hole known (1971): 21 suns, orbiting a blue supergiant whose wind feeds a hot X-ray disk.",
            mass: m(21.2, "Miller-Jones et al. 2021 (±2.2)"),
            distance: m(2220.0, "Miller-Jones et al. 2021, radio parallax (+180 −170 pc)"),
            spin: a(0.998, "inferred above 0.9985 from the X-ray continuum (Zhao et al. 2021), contested (a ≈ 0.9: Zdziarski et al. 2024); capped at the sim's 0.998"),
            incl: m(27.5, "the orbit's inclination (Miller-Jones et al. 2021); the inner disk may be tilted"),
            disk: 1,
            mdot: m(0.02, "L/L_Edd ≈ 0.02 in the soft-state spectra its spin is fitted to (Gou et al. 2014)"),
            fcol: 1.7,
            ne0: 0.0,
            rHigh: 0.0,
            jet: 0.0,
            ring: nil
        ),
        Source(
            name: "GRS 1915+105",
            blurb: "A 12-sun hole fed near its Eddington limit, the first source in the Galaxy seen to throw out jets apparently faster than light.",
            mass: m(12.4, "Reid et al. 2014 (+2.0 −1.8)"),
            distance: m(8600.0, "Reid et al. 2014, radio parallax (+2000 −1600 pc)"),
            spin: a(0.98, "inferred above 0.98 from the X-ray continuum (McClintock et al. 2006)"),
            incl: m(60.0, "from the jets (Reid et al. 2014, ±5°)"),
            disk: 1,
            mdot: a(0.3, "the top of the range its spin was fitted over, L/L_Edd < 0.3 (McClintock et al. 2006); it varies widely"),
            fcol: 1.7,
            ne0: 0.0,
            rHigh: 0.0,
            jet: 0.0,
            ring: nil
        ),
        Source(
            name: "Gaia BH3",
            blurb: "A dormant 33-sun hole found in 2024 from the wobble of its companion star, 1,900 light years away. Nothing falls in: it is dark against the stars.",
            mass: m(32.7, "Gaia Collaboration 2024 (±0.82)"),
            distance: m(590.0, "Gaia Collaboration 2024, parallax"),
            spin: a(0.0, "unknown; assumed zero"),
            incl: a(80.0, "the companion's orbit is at 110.6°; the spin axis is unknown"),
            disk: 0,
            mdot: a(0.0, "nothing is falling in"),
            fcol: 1.0,
            ne0: 0.0,
            rHigh: 0.0,
            jet: 0.0,
            ring: nil
        ),
    ]

    /// Angular size of one gravitational radius, GM/(c²D), in µas.
    public static func thetaGUas(massSuns: Double, distancePc: Double) -> Double {
        Synchrotron.rgSun * massSuns / (distancePc * parsec) * uasPerRad
    }

    /// Diameter of the shadow's edge (Bardeen's critical curve), in units of M: twice
    /// its mean distance from its own centre, as an image fit would measure it.
    /// With charge the curve is the Kerr–Newman one (`Kerr.criticalCurve(a:q:…)`); at
    /// a = 0 it is the Reissner–Nordström circle of radius r_ph²/√(r_ph² − 2r_ph + q²),
    /// r_ph = (3 + √(9 − 8q²))/2 (2√27 for Schwarzschild).
    public static func shadowDiameter(spin: Double, inclDeg: Double, q: Double = 0) -> Double {
        let c = Kerr.criticalCurve(a: spin, q: q, thetaO: fmax(inclDeg * Double.pi / 180.0, 1e-3), n: 720)
        let n = Double(c.count)
        let cx = c.reduce(0.0) { $0 + $1.x } / n

        return 2.0 * c.reduce(0.0) { $0 + (($1.x - cx) * ($1.x - cx) + $1.y * $1.y).squareRoot() } / n
    }

    /// The camera for a source: (radius, inclination, field of view in degrees, beam
    /// FWHM in M). As the EHT sees it: 1000 M away, a 200 µas field and a 20 µas beam.
    public static func camera(_ src: Source, eht: Bool) -> (r: Double, incl: Double, fov: Double, beam: Double) {
        let tg = thetaGUas(massSuns: src.mass.v, distancePc: src.distance.v)

        if eht && src.disk == 3 {
            let r = 1000.0
            return (r, src.incl.v, (200.0 / tg / r) * 180.0 / Double.pi, 20.0 / tg)
        } else {
            return (src.disk == 1 ? 120.0 : 40.0, min(max(src.incl.v, 1.0), 179.0), 55.0, 0.0)
        }
    }

    /// A source's settings in the renderer's own units (render::Renderer::set in the Rust),
    /// for a hole given charge `q` (the presets have none). The disk temperature is the
    /// Kerr–Newman Novikov–Thorne peak; a ("charge", q) entry is added.
    public static func rendererSettings(_ src: Source, eht: Bool, q: Double = 0) -> [(String, Double)] {
        let cam = camera(src, eht: eht)
        var v: [(String, Double)] = [("spin", src.spin.v), ("charge", q), ("disk", Double(src.disk)), ("mass", src.mass.v), ("shift", 1.0), ("fov", cam.fov), ("beam", cam.beam)]

        switch src.disk {
        case 1:
            v.append(("fcol", src.fcol))
            v.append(("temp", fmin(Kerr.diskPeakTemperature(a: src.spin.v, q: q, mSun: src.mass.v, mdotEdd: src.mdot.v, j: Kerr.defaultTorque), 1e6)))
        case 3:
            v.append(contentsOf: [("ne0", src.ne0), ("r_high", src.rHigh), ("jet", src.jet), ("nu", 2.3e11)])
        default:
            break
        }

        return v
    }

    /// What an image-domain ring fit reports (after Chael's REx, as in EHT 2019 paper IV).
    public struct RingFit: Sendable {
        /// Centre (pixels), diameter and full width at half maximum (pixels).
        public var cx: Double = 0
        public var cy: Double = 0
        public var diameter: Double = 0
        public var width: Double = 0

        /// Brightness asymmetry |∫I e^{iφ}| / ∫I around the ring (0 = even, 1 = a point),
        /// and the angle of its brightest side, degrees anticlockwise from up.
        public var asymmetry: Double = 0
        public var angle: Double = 0
        public init() {}
    }

    static func sample(_ img: [Float], _ w: Int, _ h: Int, _ x: Double, _ y: Double) -> Double {
        if x < 0.0 || y < 0.0 || x > Double(w - 1) || y > Double(h - 1) {
            return 0.0
        }

        let (x0, y0) = (Int(x.rounded(.down)), Int(y.rounded(.down)))
        let (x1, y1) = (min(x0 + 1, w - 1), min(y0 + 1, h - 1))
        let (fx, fy) = (x - Double(x0), y - Double(y0))
        func p(_ i: Int, _ j: Int) -> Double { Double(img[j * w + i]) }
        return (p(x0, y0) * (1.0 - fx) + p(x1, y0) * fx) * (1.0 - fy) + (p(x0, y1) * (1.0 - fx) + p(x1, y1) * fx) * fy
    }

    static let angles = 90

    /// Radius of peak brightness along each of `angles` rays from (cx, cy), or nil if the
    /// image is empty there or (cx, cy) is not inside a ring: a centre must be clearly
    /// dimmer than the ring around it, or a point on the ring itself would fit
    /// perfectly. (A thin ring 2× the beam across, blurred, keeps its centre at about
    /// half its peak, so the bar sits above that.)
    static func peaks(_ img: [Float], _ w: Int, _ h: Int, _ cx: Double, _ cy: Double, _ rmax: Double) -> [Double]? {
        let n = Int(rmax.rounded(.up)) * 2
        var out: [Double] = []

        out.reserveCapacity(angles)
        var top = 0.0

        for k in 0..<angles {
            let phi = Double(k) / Double(angles) * 2.0 * Double.pi
            let (dx, dy) = (-sin(phi), cos(phi))
            var (best, at) = (0.0, 0.0)

            for i in 1..<max(n, 1) {
                let r = Double(i) * 0.5
                let v = sample(img, w, h, cx + r * dx, cy + r * dy)

                if v > best {
                    (best, at) = (v, r)
                }
            }

            if best <= 0.0 || at < 2.0 {
                return nil
            }

            top += best / Double(angles)
            out.append(at)
        }

        return sample(img, w, h, cx, cy) < 0.8 * top ? out : nil
    }

    /// Relative spread of the peak radii.
    static func spread(_ p: [Double]) -> Double {
        let n = Double(p.count)
        let mean = p.reduce(0, +) / n

        return p.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / n / (mean * mean)
    }

    /// How wide a thin ring is whose picture peaks at `seen` once a beam (full width at half its height) has blurred it. Blurring moves the
    /// peak inwards, as more of the ring is near a point inside it than one outside: for I ∝ e^{−(r² + R²)/2σ²} I₀(rR/σ²), by σ²/2R to
    /// first order, so seen = d − beam²/(4 ln 2 · d).
    public static func unblurred(diameter seen: Double, beam: Double) -> Double {
        0.5 * (seen + (seen * seen + beam * beam / log(2)).squareRoot())
    }

    /// Fit a ring to a brightness image (row-major, y up): the centre is the point
    /// from which the radial peaks are most nearly equidistant.
    public static func fitRing(_ img: [Float], width w: Int, height h: Int) -> RingFit? {
        let rmax = 0.48 * Double(min(w, h))

        // Start from the brightness centroid (inside a ring, even a lopsided one), or
        // failing that the best point of a coarse grid.
        var (sx, sy, sw) = (0.0, 0.0, 0.0)

        for j in 0..<h {
            for i in 0..<w {
                let v = Double(max(img[j * w + i], 0))
                (sx, sy, sw) = (sx + v * Double(i), sy + v * Double(j), sw + v)
            }
        }

        if sw <= 0.0 {
            return nil
        }

        var start = [(sx / sw, sy / sw)]

        for j in 1..<12 {
            for i in 1..<12 {
                start.append((Double(i) / 12.0 * Double(w), Double(j) / 12.0 * Double(h)))
            }
        }

        var found: (Double, Double, Double)?
        for (x, y) in start {
            if let p = peaks(img, w, h, x, y, rmax) {
                found = (x, y, spread(p))
                break
            }
        }
        guard var (cx, cy, best) = found else { return nil }

        var step = 0.08 * Double(min(w, h))

        while step > 0.25 {
            var moved = false

            for (dx, dy) in [(step, 0.0), (-step, 0.0), (0.0, step), (0.0, -step)] {
                if let p = peaks(img, w, h, cx + dx, cy + dy, rmax) {
                    let s = spread(p)

                    if s < best {
                        (best, cx, cy, moved) = (s, cx + dx, cy + dy, true)
                    }
                }
            }

            if !moved {
                step *= 0.5
            }
        }
        guard let p = peaks(img, w, h, cx, cy, rmax) else { return nil }

        let r0 = p.reduce(0, +) / Double(p.count)

        // Width: mean full width at half maximum of the radial profiles; asymmetry from
        // the brightness along the ring, integrated across its width.
        var (width, sum, re, im) = (0.0, 0.0, 0.0, 0.0)

        for (k, rk) in p.enumerated() {
            let phi = Double(k) / Double(angles) * 2.0 * Double.pi
            let (dx, dy) = (-sin(phi), cos(phi))
            func at(_ r: Double) -> Double { sample(img, w, h, cx + r * dx, cy + r * dy) }

            let top = at(rk)
            var (lo, hi) = (rk, rk)

            while lo > 0.5 && at(lo) > 0.5 * top {
                lo -= 0.25
            }

            while hi < rmax && at(hi) > 0.5 * top {
                hi += 0.25
            }

            width += hi - lo

            var band = 0.0
            var r = lo

            while r <= hi {
                band += at(r) * r
                r += 0.25
            }

            sum += band
            re += band * cos(phi)
            im += band * sin(phi)
        }

        var f = RingFit()

        f.cx = cx
        f.cy = cy
        f.diameter = 2.0 * r0
        f.width = width / Double(angles)
        f.asymmetry = (re * re + im * im).squareRoot() / sum

        var ang = atan2(im, re) * 180.0 / Double.pi
        ang = ang.truncatingRemainder(dividingBy: 360.0)
        if ang < 0 { ang += 360.0 }

        f.angle = ang
        return f
    }
}
