// The ready-made black holes: the measured ones (KerrPhysics Sources), 3C 273 and J0529−4351, a template quasar, and Gargantua.
import Foundation
import KerrPhysics

extension Settings {
    /// What the app shows the first time it is opened, and what the panel's Reset buttons go back to: 5×10⁷ Suns turning slowly, so
    /// its shadow is round, with a thin, solid, uneven disc, seen nearly edge on (Flight.opening). The command line, the presets and
    /// .blackhole files start from the plain defaults instead, so those stay as they were.
    static let opening: Settings = {
        var l = Settings()

        l.mass = 5e7
        l.spin = 0.25
        l.light = 1e-6
        l.edge = 20
        l.height = 0.01
        l.profile = true
        l.depth = 40
        l.contrast = 0.4
        l.swell = 0.25
        l.ragged = 1
        l.shadows = 1
        l.speed = 4.3
        l.plunge = true
        l.flare = 1
        l.glare = 0.1
        l.roll = 0.1
        l.fov = 80

        // the radio view, if it is turned on: M87*'s plasma
        l.hotMass = 6.5e9
        l.ne0 = 5.45e5
        l.beta0 = 1
        l.rHigh = 160
        l.tbRef = 8e9
        return l.sane
    }()

    /// One of the real black holes, as measured: its mass, spin and tilt, and its own measured feeding (so the gas supply is turned off:
    /// left on, it would set the brightness and the hot flow's density in place of the measurements), and the camera it is seen from.
    func preset(_ src: Sources.Source) -> (Settings, Flight) {
        var l = self
        let cam = Sources.camera(src, eht: true)

        l.spin = src.spin.v
        l.charge = 0
        l.mass = src.mass.v
        l.fov = cam.fov
        l.roll = 0
        l.supply = 0

        // what the source doesn't measure goes back to the defaults, not whatever was set before (after 3C 273, a 0.3-thick disc out
        // to 1000 M, the 3-D gas and full magnetic flux carried over and buried the small holes in white)
        let d = Settings()

        l.height = d.height
        l.profile = false
        l.edge = d.edge
        l.depth = d.depth
        l.torque = d.torque
        l.flux = src.flux
        l.deep = false
        l.fieldLines = false

        if src.disk == 3 {
            l.hot = true
            l.hotMass = src.mass.v
            l.ne0 = src.ne0
            l.simNe0 = src.simNe0
            l.rHigh = src.rHigh
            l.hotSim = true
            l.simRHigh = src.simRHigh
            l.simRLow = src.simRLow
            l.beta0 = src.beta0
            l.jet = src.jet
            l.nu = 2.3e11

            // white at the ring's measured brightness temperature, T_b = S c² / (2 k ν² Ω), from the EHT's total 230 GHz flux and a ring
            // about a third as wide as it is across: M87* 0.5 Jy, 42 µas (2019 paper IV) → 8×10⁹ K; Sgr A* 2.4 Jy, 51.8 µas (2022 paper III)
            // → 2.6×10¹⁰ K
            l.tbRef = src.name == "Sgr A*" ? 2.6e10 : 8e9
            l.beam = 0
            l.fed = [src.mdot.v, src.mass.v, l.light]
        } else {
            l.fed = []
            l.hot = false
            l.light = src.mdot.v
            l.fcol = src.fcol
            l.exposure = 0.5   // (a small disc against black sky: the auto-exposure meters on the frame and would burn it white)

            if src.disk == 1 {
                // the spins of these holes come from fitting Novikov–Thorne discs, with no torque at the inner edge, to their X-ray
                // spectra (McClintock et al. 2006; Zhao et al. 2021): the same disc here, or the spin wouldn't give the measured light
                l.torque = 0

                // an X-ray binary's disc reaches out to near its Roche lobe, ~10¹¹ cm, 10⁴–10⁵ M (Frank, King & Raine 2002): as far as
                // the model goes
                l.edge = 1000

                let shape = Settings.thinShape(mdot: src.mdot.v / Kerr.efficiency(a: l.spin, q: 0, j: 0), a: l.spin, q: 0, j: 0, alpha: l.alpha)

                // (H is about constant, so H/R falls outwards)
                l.height = shape.height
                l.depth = shape.depth
                l.profile = true
            }

            if src.disk == 0 {   // (and no 3-D gas: there is none to simulate)   // nothing falling in: no gas to see (left as it was, the auto-exposure brightens a dark disc)
                l.depth = 0
                l.light = 1e-12
                l.deep = false
            }
        }

        return (l.sane, Flight(dist: cam.r, tilt: .pi / 2 - cam.incl * .pi / 180))
    }

    /// A template: a heavy, fast-spinning hole fed generously, nothing more. The inputs only (mass, spin, gas supply, how far out the
    /// gas lies, the magnetic flux the gas carries): what it becomes (the disc's temperature, thickness and edge, its brightness and
    /// blue magnitude, the jets' power) is left to the physics, as with any supply. The flux, 120, is enough that the thin disc drags
    /// φ ≈ 26 onto the hole: jets of ~8×10⁴⁶ erg/s, 1.4× the disc's light, as in the most powerful radio-loud quasars, whose jets
    /// carry as much as their discs shine or more (Ghisellini et al. 2014, Nature 515, 376), and they show above the disc's glare.
    /// Seen from 1400 M, 20° above the disc's plane, to take in its 1000 M.
    func quasarTemplate() -> (Settings, Flight) {
        var l = self

        l.mass = 1e9
        l.spin = 0.9
        l.charge = 0
        l.supply = 5
        l.fed = []
        l.flux = 120
        l.edge = 1000
        l.profile = false

        // (no diagnostic overlays)
        l.hot = false
        l.depth = 40
        l.fov = 60
        l.roll = 0
        l.fieldLines = false
        return (l.sane, Flight(dist: 1400, tilt: 20 * .pi / 180))
    }

    /// Gargantua, the black hole in Interstellar (2014), with its parameters but real physics: 10⁸ Suns (Thorne, The Science of
    /// Interstellar); spinning as fast as the story's time dilation needs (a/M ≈ 1: here 0.998, Thorne's limit for a hole fed by a
    /// disc); a thin, "anemic" disc, fed little, that "has cooled to a position-independent temperature T=4500K" (James, von
    /// Tunzelmann, Franklin & Thorne 2015, Class. Quantum Grav. 32, 065001). One temperature throughout isn't physics, and the film
    /// left out the Doppler and gravitational shifts. Here it is a Novikov–Thorne disc giving off as much light as the film's, so
    /// hottest near the hole and cooler outwards, its thickness and opacity following from how fast it is fed, and its light
    /// shifted by its motion and the hole's gravity: the side coming towards the camera brighter and bluer, the other dimmer and
    /// redder. Taking the film's disc out to 18.70 M, that is 16 000 K where it is hottest. Seen from 22 M, 8.6° above the disc: its
    /// far side lensed up over the shadow.
    func gargantua() -> (Settings, Flight) {
        var l = self, d = Settings()

        l.mass = 1e8
        l.spin = Settings.maxSpin
        l.charge = 0
        l.supply = 0
        l.fed = []
        l.flux = 0
        l.hot = false
        l.torque = d.torque

        // as much light as the film's disc gives: 4500 K throughout, both faces, from the innermost stable orbit out to 18.70 M (the
        // only disc radii the paper gives, its Fig. 13; it gives none for the film's own)
        let rg = 1.476625e5 * l.mass, rIn = Kerr.isco(a: l.spin, q: 0), rOut = 18.70

        l.light = 2 * .pi * (rOut * rOut - rIn * rIn) * rg * rg * 5.6704e-5 * pow(4500, 4) / Accretion.eddingtonLuminosity(mSun: l.mass)
        l.fcol = d.fcol
        l.returning = d.returning

        let shape = Settings.thinShape(mdot: l.light / Kerr.efficiency(a: l.spin, q: 0, j: l.torque), a: l.spin, q: 0, j: l.torque, alpha: l.alpha)

        // (about as far as the film's reaches)
        l.height = shape.height
        l.depth = shape.depth
        l.profile = true
        l.edge = 18
        l.contrast = d.contrast
        l.grain = d.grain
        l.swell = d.swell
        l.fray = d.fray
        l.deep = false
        l.fieldLines = false
        l.roll = 0.1
        l.fov = 80
        l.exposure = d.exposure
        return (l.sane, Flight(dist: 22, tilt: 0.15))
    }

    /// 3C 273, the first quasar identified (Schmidt 1963), as measured: the hole's mass from GRAVITY's resolved broad-line region,
    /// (2.6 ± 1.1)×10⁸ Suns, whose disc is seen about 12° from its axis (GRAVITY Collaboration 2018, Nature 563, 657); its disc's
    /// light, L_bol ≈ 10⁴⁷ erg/s (Landt et al. 2011), sets the gas supply as Ṁ = L / (η c²), with η the disc's own efficiency:
    /// ~10 M☉/yr, as 10 years of reverberation mapping also give (Ṁc²/L_Edd ≈ 9.6 at 4.1×10⁸ M☉: Zhang et al. 2019). That is
    /// past its Eddington limit, so the physics makes the disc slim and caps its light. Spin is not measured: 0.9 assumed (a broad
    /// iron line hints at fast spin, Türler et al. 2006). The magnetic flux is set so that the jets carry the power measured from
    /// the radio lobes they inflate, 7×10⁴³–4×10⁴⁴ erg/s, ~1.6×10⁴⁴ (Punsly & Kharb 2016).
    func quasar3C273() -> (Settings, Flight) {
        var l = self

        l.mass = 2.6e8
        l.spin = 0.9
        l.charge = 0
        l.fed = []
        l.flux = 0
        l.edge = 1000
        l.profile = false
        l.torque = Settings().torque

        let eta = Kerr.efficiency(a: l.spin, q: 0, j: l.torque)

        l.supply = 1e47 / (eta * 2.997_924_58e10 * 2.997_924_58e10) / 1.989e33 * 3.156e7   // g/s → Suns a year
        l.hot = false
        l.fov = 60
        l.roll = 0
        l.fieldLines = false
        l.deep = false
        l.exposure = 0.5
        l = l.sane   // (the disc's thickness, opacity and edge, from the supply)
        l.flux = Settings.flux(forJetPower: 1.6e44, l)
        return (l.sane, Flight(dist: 3000, tilt: (90 - 12) * .pi / 180))   // (along our line of sight: the inner disc and its fall-off)
    }

    /// J0529−4351, the most luminous quasar known (Wolf et al. 2024, Nat. Astron. 8, 520), z = 3.98, as measured: the hole's mass from
    /// GRAVITY+'s resolved broad-line region, log M = 8.90 (−0.13 +0.11), seen 33.3° (±3°) from its axis (GRAVITY+ Collaboration 2026,
    /// A&A 706, A99, table 4). That mass is a twentieth of what scaling relations gave (1.7×10¹⁰), whose lines a fast outflow
    /// broadens. Its light, log L_bol = 47.74–48.28 erg/s, is 6–19 L_Edd: fed far past its Eddington limit. The gas supply is the
    /// paper's, Ṁ = L / (0.05 c²) at the middle of that range, 361 Suns a year (the efficiency of super-Eddington discs in
    /// radiation-MHD simulations: Jiang et al. 2019). The physics here caps such a disc's light at L_Edd (1 + ln L₀/L_Edd), so it shines
    /// at ~4–5 L_Edd, under the 6–19 measured. Spin is not measured: 0.9 assumed, as for 3C 273. Its radio loudness, R ≈ 14, suggests a
    /// jet (the paper's § 5.4): 0.6 mJy at 1.4 GHz (RACS), spectral index −0.65 from 0.9 GHz, at D_L = 36.5 Gpc (Planck 2018) is
    /// νL_ν = 7.6×10⁴¹ erg/s at 1.4 GHz in its own frame, which gives jets of ~1.2×10⁴⁵ erg/s by the radio–jet-power relation of
    /// Cavagnolo et al. 2010 (P = 5.8×10⁴³ (L/10⁴⁰)^0.70; scattered by ~0.7 dex, and the radio may not all be the jets').
    func quasarJ0529() -> (Settings, Flight) {
        var l = self

        l.mass = pow(10, 8.90)
        l.spin = 0.9
        l.charge = 0
        l.fed = []
        l.flux = 0
        l.edge = 1000
        l.profile = false
        l.torque = Settings().torque
        l.supply = pow(10, 48.01) / (0.05 * 2.997_924_58e10 * 2.997_924_58e10) / 1.989e33 * 3.156e7   // g/s → Suns a year
        l.hot = false
        l.fov = 60
        l.roll = 0
        l.fieldLines = false
        l.deep = false
        l.exposure = 0.5
        l = l.sane   // (the disc's thickness, opacity and edge, from the supply)
        l.flux = Settings.flux(forJetPower: 1.2e45, l)
        return (l.sane, Flight(dist: 3000, tilt: (90 - 33.3) * .pi / 180))   // (along our line of sight)
    }

    /// The magnetic flux the gas must carry for the jets to have `power` erg/s (Blandford–Znajek, KerrPhysics Jet: P ∝ φ² below
    /// the arrested limit), given how much of it reaches the hole
    static func flux(forJetPower power: Double, _ s: Settings) -> Double {
        var one = s
        one.flux = 1
        let reach = one.holeFlux, p1 = Jet.power(supply: s.supply, a: s.spin, q: s.charge, flux: 1)
        guard reach > 0, p1 > 0 else { return 0 }

        return min((power / p1).squareRoot() / reach, 50)
    }

    /// The flux that reaches the hole, of what the gas carries (`flux`): a thin disc reaching the hole drags in only about H/R of it
    /// (KerrPhysics Jet.holeFlux)
}
