// Everything about the black hole, its disc and the picture that can be changed while the program runs, and the physics that ties them together.
import Foundation
import KerrPhysics

/// What the black hole, its disc and the picture are like. Every wallpaper has its own.
struct Settings: Codable, Equatable {
    // the black hole
    // The defaults look a little like Gargantua in Interstellar (James, von Tunzelmann, Franklin & Thorne 2015): a thin, smooth, warm
    // disc seen nearly edge on. Unlike the film's, it keeps the physics the film left out, so the side coming towards you is brighter.
    var spin = 0.6                // a/M (the film's pictures used 0.6, so the shadow stays round); negative: turning against the disc
    var charge = 0.0              // Q/M; spin² + charge² < 1 (real black holes are neutral: plasma shorts out any charge)
    var mass = 1e8                // M☉ (Gargantua: 100 million Suns)
    var light = 2.5e-6            // luminosity / Eddington (with the mass, this sets the disc's temperature: here a warm golden white)
    var supply = 0.0              // gas reaching the hole, M☉ per year: with it, KerrPhysics Accretion sets the brightness and the flow; 0: set by hand

    // a hot-flow preset's measured feeding (ṁ, Eddington units), with the mass and brightness it was set with: while those are
    // unchanged and the supply is off, it sets the flow's state (where the thin disc starts, if anywhere), as a supply would
    var fed = [Double]()
    var flux = 0.0                // magnetic flux that gas carries onto the hole, φ = Φ/√(Ṁ r_g² c): with spin, KerrPhysics Jet sets the jets

    // the disc
    var edge = 30.0               // outer edge, M (the most the model allows)
    var height = 0.02             // scale height / radius of the gas (as thin as the model allows)
    var profile = false           // with no supply: `height` is the most H/R, at 9/4 r_in, falling outwards as a radiation-pressure disc's does (the thin-disc presets)
    var depth = 10.0              // mean optical depth, top to bottom (opaque, as the film's disc looks)
    var contrast = 0.35           // spread of ln(density) (0 = smooth disc; this is smooth, with streaks)
    var grain = 0.7               // how much of that is in small eddies rather than big clumps
    var fray = 1.0                // the turbulence finer than the gas map: 1 = as much as MHD turbulence has (21% of ln ρ's variance), 0 = none
    var swell = 0.05              // spread of ln(thickness)
    var ragged = 0.6              // how far the outer edge wanders in and out, M
    var speed = 12.0              // simulated time, M per second
    var shadows = 0.6             // how deep the shadows are that clouds cast in the corona's light, 0–1

    // the gas dynamics (from the Rust simulator): the large scale of the disc, under the turbulence above
    var flow = 1.0                // how much of the simulated flow's over-density shows (0: none, 1: all of it)
    var stir = 1.0                // strength of the stirring that stands in for the magnetorotational instability
    var alpha = 0.1               // Shakura–Sunyaev viscosity
    var magnet = 1.0              // the gas's magnetic field, next to what 3-D simulations of the MRI settle to (β ~ 10–100); 0: none
    var resist = 0.02             // resistivity, as η/(c_s²/Ω): lets field lines reconnect
    var fieldLines = false        // draw the field lines into the gas
    var deep = false              // the 3-D gas (MHDDisc) shapes the inner disc's density (experimental)
    var solver = 1.0              // the fluid's Riemann solver: 1 HLLC with the MC limiter; 0 Rusanov with minmod (the first version)
    var epicycles = false         // true: the fluid's gravity gives Kerr's epicyclic frequencies and shear exactly (flowGrav), at the cost of steps up to 2.5× shorter round a fast-spinning hole
    var fargo = true              // orbital advection (Masset 2000): steps set by the gas's motion relative to its orbit, not by the orbit
    var plunge = false            // simulate the gas inside the innermost stable orbit too (its fast fall sets a step ~2.5× shorter)

    // the disc's temperature (from the Rust simulator)
    var torque = 0.1              // stress at the inner edge (Agol & Krolik 2000), in units of the ISCO's; 0: Novikov–Thorne's zero-torque edge
    var returning = true          // heat the disc with its own light that the hole bends back onto it

    // ── the hot flow: a radio picture of a hot, thick flow, as the Event Horizon Telescope sees M87* and Sgr A* ──
    var hot = false
    var hotSim = false       // the flow simulated (GRMHD) rather than by formulas
    var hotMass = 6.6e10     // M☉: the scale of the flow (its density and field, in physical units)
    var nu = 2.3e11          // Hz: the observing frequency (230 GHz, the EHT's)
    var ne0 = 3.0e5          // cm⁻³: electron density at r = 1 M
    var simNe0 = 3.0e5       // … of the simulated flow, on average over time
    var hotH = 0.5           // scale height over radius
    var beta0 = 10.0         // plasma β (gas over field pressure) at the midplane
    var rHigh = 10.0         // ion-to-electron temperature ratio where β is high (Mościbrodzka et al. 2016)
    var simRHigh = 40.0      // … in the simulated flow (as Sgr A*'s fits best)
    var simRLow = 10.0       // … and there where β is low
    var jet = 1.0            // the jet sheath, next to its Blandford–Znajek power
    var spot = 0.0           // an orbiting hotspot, next to its surroundings
    var spotR = 9.0          // M: its orbit
    var pol = false          // polarisation ticks
    var pitch = 45.0         // degrees: the field's spiral, from the toroidal
    var vert = 0.5           // the field's vertical share
    var hotTurb = 0.3        // clumpiness
    var tbRef = 1.0e11       // K: the brightness temperature shown as white
    var beam = 0.0           // M: how wide the telescope's beam is at half its height, at the hole's distance (0: perfectly sharp)
    var fcol = 0.0                // colour correction f = T_colour / T_eff; 0: from each ring's temperature (Done et al. 2012)
    var band = 1.0                // observing band, as its frequency over the visible's (Planck depends on ν/T only)

    // the picture
    var tint = 0.0                // colours stretched to tell temperatures apart, where they would all look blue (0 = as the eye would see it)
    var flare = 0.7               // bright light smeared sideways, as widescreen lenses do
    var grain35 = 0.25            // film grain
    var wide = false              // widescreen bars
    var exposure = 6.0
    var glare = 0.05              // fraction of the light scattered into the halo
    var sky = 0.2                 // background exposure
    var roll = 0.16               // camera roll, radians
    var fov = 77.32               // degrees across

    static let maxSpin = 0.998
    private static var sgCache: (key: [Double], r: Double)?
    static func selfGravity(_ supply: Double, _ mass: Double, _ a: Double, _ q: Double) -> Double {   // (a tenth of a second: kept)
        let key = [supply, mass, a, q]
        if let c = sgCache, c.key == key { return c.r }

        let r = Accretion.selfGravityRadius(supply: supply, mSun: mass, a: a, q: q)

        sgCache = (key, r)
        return r
    }

    /// A thin disc's thickness and opacity at accretion rate `mdot` (Ṁc²/L_Edd), from Shakura & Sunyaev's radiation-pressure
    /// region (KerrPhysics Kerr.ssThickness, ssOpticalDepth): the most H/R, and the least optical depth top to bottom, over the inner
    /// 100 M, each within what the model draws (H/R 0.005–0.3, opacity 1–40: beyond 40 the disc looks the same, solid).
    static func thinShape(mdot: Double, a: Double, q: Double, j: Double, alpha: Double) -> (height: Double, depth: Double) {
        let ri = Kerr.isco(a: a, q: q), eta = Kerr.efficiency(a: a, q: q, j: j), l = mdot * eta   // (they take L/L_Edd = η Ṁc²/L_Edd)
        var hr = 0.0, tau = Double.infinity, r = ri * 1.01

        while r < 100 {
            hr = max(hr, Kerr.ssThickness(r, a: a, q: q, mdotEdd: l, j: j))
            tau = min(tau, 2 * Kerr.ssOpticalDepth(r, a: a, q: q, mdotEdd: l, alpha: alpha, j: j))
            r *= 1.02
        }

        return (min(max(hr, 0.005), 0.3), min(max(tau, 1), 40))
    }

    var holeFlux: Double {
        guard supply > 0 else { return Jet.holeFlux(carried: flux, thinHR: nil) }

        let st = Accretion.state(supply: supply, mSun: mass, a: spin, q: charge, j: torque, rOut: edge)
        let reaches = st.thinDisc && st.truncation <= Kerr.isco(a: spin, q: charge) * 1.0001

        return Jet.holeFlux(carried: flux, thinHR: reaches ? Accretion.thickness(st, a: spin, q: charge, cap: 1) : nil)
    }

    /// The same, with nothing the physics can't cope with
    var sane: Settings {
        var s = self

        // (negative spin: the hole turns against the disc)
        s.spin = min(max(spin, -Settings.maxSpin), Settings.maxSpin)
        s.charge = min(max(charge, 0), 0.999 * sqrt(1 - s.spin * s.spin))

        if supply > 0 {   // the light follows from how much gas arrives (Ṁ = light · L_Edd / η c², as Kerr.diskPeakTemperature takes it)
            let st = Accretion.state(supply: supply, mSun: mass, a: s.spin, q: s.charge, j: torque, rOut: edge)

            s.light = min(st.mdot * Kerr.efficiency(a: s.spin, q: s.charge, j: torque) / 0.1, st.hotFlow ? 10 : st.eddington)   // (past Eddington: as bright as it gets)
            s.height = Accretion.thickness(st, a: s.spin, q: s.charge, cap: 0.3)   // (slim discs, up to H/R ≈ 0.3: Abramowicz et al. 1988)
            if st.thinDisc { s.depth = Settings.thinShape(mdot: st.mdot / 0.1, a: s.spin, q: s.charge, j: torque, alpha: alpha).depth }   // (its opacity too)

            // the hot flow, if there is one, as dense as the gas falling in makes it: the renderer's profile goes as r^−1.1 (as GRMHD fits
            // do), so it is matched to the self-similar ADAF's at 10 M
            s.hotMass = mass
            s.ne0 = Accretion.hotDensity(mdot: st.mdot, mSun: mass, r: 10) * pow(10, 1.1)
            s.simNe0 = s.ne0

            // the disc ends where its own gravity takes over (Toomre Q < 1) and it breaks up into stars, if that is nearer than its edge
            if st.thinDisc { s.edge = min(edge, max(Settings.selfGravity(supply, mass, s.spin, s.charge), 12)) }
        }

        // (s.: what the supply set above, not the slider's)
        s.edge = min(max(s.edge, 12), 1000)
        s.height = min(max(s.height, 0.005), 0.3)
        s.fov = min(max(fov, hot ? 0.5 : 15), 120)   // (a radio telescope's view of a hole far away is narrow)
        return s
    }
}
