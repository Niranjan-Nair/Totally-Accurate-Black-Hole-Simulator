// The panel beside the picture on Windows: every setting, in five tabs. The same rows as the Mac's inspector (App/Inspector.swift), which
// is to be kept in step with this; drawn anew each frame with the widgets of GPU/ui.cpp.
import Foundation
import GPU
import KerrPhysics

final class Panel {
    private let s: PanelState, d = Settings.opening

    init(_ state: PanelState) { s = state }

    func show() {
        let tabs = PanelState.Tab.allCases
        for (i, t) in tabs.enumerated() where ui_tab(t.rawValue, s.shown.tab == t, Int32(i), Int32(tabs.count)) { s.shown.tab = t }

        if s.updates.found || s.updates.fetching {
            note(s.updates.text)
            if ui_button("Update", "Fetches the new version and installs it. Your settings stay", 0, 1) { s.updates.update() }
        }

        ui_scroll_begin(Int32(tabs.firstIndex(of: s.shown.tab)!))

        switch s.shown.tab {
        case .hole: hole()
        case .disc: disc()
        case .gas: gas()
        case .camera: camera()
        case .render: render()
        }

        ui_scroll_end()
    }

    // ── parts ──
    /// A titled group; Reset shows once something in it has been changed
    private func group(_ title: String, changed: Bool = false, reset: () -> Void = {}, _ content: () -> Void) {
        if ui_group(title, changed) { reset() }

        content()
        ui_group_end()
    }

    private func group(_ title: String, _ reset: (inout Settings, Settings) -> Void, _ content: () -> Void) {
        var to = s.look
        reset(&to, d)
        group(title, changed: to != s.look, reset: { s.look = to }, content)
    }

    /// A slider and its value. scale: what the value shown is, next to the one kept. least: the least that can be typed, where that is below the slider's
    private func slider(_ name: String, _ value: Double, usual: Double, _ range: ClosedRange<Double>, log: Bool, scale: Double, least: Double?, _ help: String, _ show: (Double) -> String) -> Double? {
        var v = value, typed = 0.0

        switch ui_slider(name, help, &v, range.lowerBound, range.upperBound, log, show(value), String(format: "%.4g", value * scale), &typed) {
        case UI_MOVED: return v
        case UI_TYPED: return min(max(typed / scale, least ?? range.lowerBound), range.upperBound)
        case UI_RESET: return usual
        default: return nil
        }
    }

    private func row(_ name: String, _ k: WritableKeyPath<Settings, Double>, _ range: ClosedRange<Double>, log: Bool = false, scale: Double = 1, least: Double? = nil, _ help: String, _ show: (Double) -> String) {
        if let x = slider(name, s.look[keyPath: k], usual: d[keyPath: k], range, log: log, scale: scale, least: least, help, show) { s.look[keyPath: k] = x }
    }

    private func pref(_ name: String, _ k: WritableKeyPath<Preferences, Double>, _ range: ClosedRange<Double>, scale: Double = 1, _ help: String, _ show: (Double) -> String) {
        if let x = slider(name, s.saved.prefs[keyPath: k], usual: Preferences()[keyPath: k], range, log: false, scale: scale, least: nil, help, show) { s.saved.prefs[keyPath: k] = x }
    }

    private func toggle(_ name: String, _ k: WritableKeyPath<Settings, Bool>, _ help: String) {
        var on = s.look[keyPath: k]
        if ui_toggle(name, help, &on) { s.look[keyPath: k] = on }
    }

    private func choice<T: Equatable>(_ name: String, _ value: T, _ set: (T) -> Void, _ options: [(String, T)], _ help: String) {
        var n = Int32(options.firstIndex { $0.1 == value } ?? -1)
        if ui_choice(name, help, options.map(\.0).joined(separator: "\n"), &n) { set(options[Int(n)].1) }
    }

    private func facts(_ title: String) { group(title) { for x in s.facts { ui_fact(x.name, x.value) } } }
    private func note(_ text: String) { ui_note(text) }
    private func f(_ format: String) -> (Double) -> String { { String(format: format, $0) } }
    private func percent(_ x: Double) -> String { String(format: "%.0f%%", x * 100) }

    // ── the hole ──
    private func hole() {
        if ui_menu_begin("Load a Black Hole", "Real ones, with their measured mass, spin, tilt and feeding (M87* and Sgr A*: as the EHT saw them), template quasars, and Interstellar's Gargantua") {
            for g in Preset.all {
                ui_menu_title(g.title)
                for p in g.items where ui_menu_item(p.name, p.help) { s.load(p) }
            }

            ui_menu_end()
        }

        if ui_button("Open…", "Loads a black hole from a file (Ctrl+O)", 0, 2) { s.askOpen() }
        if ui_button("Export…", "Saves this one, its disc and the view of it to a small file (Ctrl+E)", 1, 2) { s.askExport() }

        group("Properties", {
            $0.spin = $1.spin
            $0.charge = $1.charge
            $0.mass = $1.mass
        }) {
            row("Mass", \.mass, 1e6...1e10, log: true, least: 3, "In Suns. Heavier black holes have cooler, redder discs. Type a value for a lighter one, down to 3") { sci($0, 2) + " M☉" }
            row("Spin", \.spin, -Settings.maxSpin...Settings.maxSpin, "0 doesn't rotate; ±1 would be the fastest possible. Negative: the hole turns against the disc", f("%.3f"))
            row("Electric charge", \.charge, 0...0.99, "Spin and charge share a limit, so raising one can lower the other. Real black holes are neutral", f("%.2f"))
        }

        facts("Derived Values")
    }

    // ── what surrounds it ──
    private var thin: Bool { s.look.supply > 0 && Accretion.state(supply: settings.supply, mSun: settings.mass, a: settings.spin, q: settings.charge, j: settings.torque, rOut: settings.edge).thinDisc }
    private func disc() {
        let fed = s.look.supply > 0, hot = s.look.hot
        group("Accretion", {
            $0.supply = $1.supply
            $0.flux = $1.flux
            $0.light = $1.light
        }) {
            choice("Driven by", fed, { s.look.supply = $0 ? 1 : 0 }, [(hot ? "Density" : "Brightness", false), ("Gas supply", true)], "Set the brightness by hand; or how much gas reaches the hole, and the physics of accretion decides how bright it is and what kind of flow forms")

            if fed {
                row("Gas supply", \.supply, 1e-9...100, log: true, "Mass reaching the hole, in Suns a year. Accretion physics sets the rest: brightness, temperature, thin disc or hot flow") { sci($0, 2) + " M☉/yr" }
                row("Magnetic flux", \.flux, 0...50, "Field the infalling gas carries, as φ = Φ/√(Ṁ r_g² c). A thick, hot flow brings all of it onto the hole, a thin disc only about H/R of it (Lubow, Papaloizou & Pringle 1994); with spin, what reaches the hole powers jets (Blandford–Znajek), up to 47, all a hole can hold") { $0 < 0.05 ? "None" : String(format: $0 < 10 ? "φ = %.1f" : "φ = %.0f", $0) }   // (a hole fed hard needs little: φ² Ṁc² sets the jets)
            } else if !hot {
                row("Brightness", \.light, 1e-6...1, log: true, scale: 100, "Percent of the most it could shine (the Eddington limit). Brighter is hotter and bluer") { sci($0 * 100, 2) + "%" }
            }
        }

        if hot {
            let sim = s.look.hotSim

            group("Hot Flow", {
                $0.hotSim = $1.hotSim

                if !fed {
                    $0.ne0 = $1.ne0
                    $0.simNe0 = $1.simNe0
                }

                $0.beta0 = $1.beta0
                $0.rHigh = $1.rHigh
                $0.simRHigh = $1.simRHigh
                $0.simRLow = $1.simRLow
                $0.jet = $1.jet
            }) {
                choice("", sim, { s.look.hotSim = $0 }, [("Formulas", false), ("Simulated", true)], "Simulated: the gas and its magnetic field are worked out as they move round the hole (general-relativistic magnetohydrodynamics), from a flow already holding all the field it can. Formulas: a smooth flow set by the rows below")

                if !fed {
                    let help = sim
                        ? "n_e, the scale of the simulated gas, whose equations hold at any density: its mean in the midplane at r = 5 M, over time, is n_e × 5^−1.1, as for the formulas' flow. Sets how bright and how opaque the flow is; the presets set it to give the measured flux"
                        : "n_e, the density of electrons at r = 1 M, falling outwards as r^−1.1. Sets how bright and how opaque the flow is; the presets set it to give the measured flux"

                    row("Electron density", sim ? \.simNe0 : \.ne0, 1e4...1e8, log: true, help) { sci($0, 2) + " cm⁻³" }
                }

                if !sim { row("Plasma β", \.beta0, 0.1...100, log: true, "Gas pressure over field pressure at the midplane", f("%.2g")) }

                row("T ratio, high β", sim ? \.simRHigh : \.rHigh, 1...160, "R_high = T_i/T_e, the ions' temperature over the electrons' (a ratio: no units) where β, the gas's pressure over the field's, is high (β ≫ 1: the disc). Higher: cooler electrons, a dimmer disc, more light from near the poles. Between this and the low-β ratio, R_low (1 in the formulas' flow), T_i/T_e = (R_high β² + R_low)/(1 + β²) (Mościbrodzka et al. 2016); the EHT's simulations try 1 to 160", f("%.0f"))
                if sim { row("T ratio, low β", \.simRLow, 1...20, "R_low = T_i/T_e (a ratio: no units) where β is low, the field's pressure outweighing the gas's (β ≪ 1: above and below the disc, by the jet's base)", f("%.1f")) }
                if !sim { row("Jet", \.jet, 0...3, scale: 100, "Next to the power the hole's spin can give it", percent) }
            }

            if !sim {   // (the simulated flow has its own jet and flares)
                group("Hotspot", {
                    $0.spot = $1.spot
                    $0.spotR = $1.spotR
                }) {
                    row("Strength", \.spot, 0...3, "A flare orbiting the hole, next to its surroundings", f("%.1f"))
                    row("Orbit", \.spotR, 3...20, "Radius of the flare's orbit", f("%.1f M"))
                }
            }

            note("The radio view shows a hot, thick flow in place of the thin disc. To go back, choose Visible in Camera.")
        } else {
            group("Shape", {
                $0.edge = $1.edge
                if !fed {
                    $0.height = $1.height
                    $0.profile = $1.profile
                }
                if !thin { $0.depth = $1.depth }
                $0.swell = $1.swell
                $0.ragged = $1.ragged
            }) {
                row("Outer edge", \.edge, 12...1000, log: true, "In units of the black hole's mass. Real discs go on for hundreds to thousands; the gas flow is simulated out to 60", f("%.0f M"))
                if !fed { row("Thickness", \.height, 0.005...0.3, log: true, "Scale height over radius. Thin discs: about 0.01–0.05 (Shakura & Sunyaev 1973); slim discs, fed near or past Eddington’s rate, up to ~0.3 (Abramowicz et al. 1988)", f("%.3f")) }
                if !thin { row("Optical depth", \.depth, 1...40, "Opacity through the disc, top to bottom: how much of what lies behind its thinner clouds shows through. Real discs fed this fast are far past 40, which looks the same", f("%.0f")) }

                row("Uneven surface", \.swell, 0...0.5, "How much the disc's thickness varies from place to place", f("%.2f"))
                row("Ragged edge", \.ragged, 0...2.5, "How far the outer edge wanders in and out", f("%.1f M"))
            }

            group("Clouds", {
                $0.contrast = $1.contrast
                $0.grain = $1.grain
                $0.fray = $1.fray
                if !fed { $0.shadows = $1.shadows }
            }) {
                row("Contrast", \.contrast, 0...1.5, "How much denser clouds are than the gaps between them. 0 is a smooth disc", f("%.2f"))
                row("Small clouds", \.grain, 0...1, scale: 100, "The share in small clouds, as opposed to big clumps", percent)
                row("Fine turbulence", \.fray, 0...1, scale: 100, "Turbulence finer than the clouds, through all the gas: 100% is as much as real disc turbulence has. Costs GPU time; 0% costs none", percent)
                if !fed { row("Shadows", \.shadows, 0...1, scale: 100, "How deep the shadows are that clouds cast on each other", percent) }
            }

            group("Light", {
                $0.torque = $1.torque
                $0.returning = $1.returning
                $0.fcol = $1.fcol
            }) {
                row("Inner-edge torque", \.torque, 0...0.5, "How much the field holds on to gas at the innermost stable orbit (0: Novikov–Thorne's free edge). More heats the inner disc", f("%.2f"))
                row("Colour correction", \.fcol, 0...2.5, "How much bluer than its temperature the gas glows, scattered by electrons. 0: worked out for each ring") { $0 < 0.05 ? "Auto" : String(format: "%.2f", $0) }
                toggle("Returning radiation", \.returning, "The hole bends some of the disc's own light back onto it, which heats the inner parts. Strongest for fast spin")
            }
        }
        if fed && !s.facts.isEmpty { facts("Derived Values") }
    }

    // ── how the gas moves ──
    private func gas() {
        group("Time", { $0.speed = $1.speed }) {
            row("Speed", \.speed, 0...60, "Simulated time, M per second. Space pauses it", f("%.0f M/s"))
        }

        group("Flow", {
            $0.flow = $1.flow
            $0.stir = $1.stir
            $0.alpha = $1.alpha
            $0.plunge = $1.plunge
        }) {
            row("Effect on clouds", \.flow, 0...1.5, scale: 100, "How much the fluid simulation's spiral waves and streams shape the clouds: 0 is none", percent)
            row("Stirring", \.stir, 0...3, "Stands in for the magnetic turbulence that drives the disc's flow", f("%.2f"))
            row("Viscosity α", \.alpha, 0.01...0.3, "Shakura–Sunyaev α: how fast the gas loses its spin and falls in. With a magnetic field, its own stress does part of this", f("%.2f"))
            toggle("Simulate the plunge", \.plunge, "Also simulate the gas falling in from the innermost stable orbit. Its fast fall makes the gas simulation about 2.5× slower")
        }

        group("Magnetic Field", {
            $0.magnet = $1.magnet
            $0.resist = $1.resist
            $0.fieldLines = $1.fieldLines
        }) {
            row("Strength", \.magnet, 0...3, scale: 100, "The gas carries a magnetic field: the disc's shear winds it up, it pushes back on the gas, and its stress carries spin outwards. 100% is as strong as 3-D simulations of discs settle to. Also sets the polarisation in the radio view", percent)

            if s.look.magnet > 0 {
                row("Resistivity", \.resist, 0...0.1, "How easily field lines break and reconnect", f("%.3f"))
                toggle("Show field lines", \.fieldLines, "Draws the gas's magnetic field lines into it, in green")
            }
        }

        group("3-D Turbulence", { $0.deep = $1.deep }) {
            toggle("Simulate in 3-D", \.deep, "A 3-D magnetised gas simulation of the inner disc (r 6–18 M, scaled by the innermost stable orbit) shapes its density: its turbulence grows by itself, from the magnetorotational instability, rather than being stirred in")
            note("Experimental. The inner disc only; takes about a minute to grow, and about 4 ms of GPU time a frame.")
        }
    }

    // ── how it is seen ──
    private func camera() {
        let hot = s.look.hot
        group("Observe In", {
            $0.band = $1.band
            $0.nu = $1.nu
            $0.tbRef = $1.tbRef
            $0.beam = $1.beam
            $0.pol = $1.pol
            $0.pitch = $1.pitch
        }) {
            choice("", hot, { s.look.hot = $0 }, [("Visible", false), ("Radio", true)], "Radio: a thick, faint, two-temperature flow seen at 230 GHz, as the Event Horizon Telescope sees M87* and Sgr A*")

            if hot {
                row("Frequency", \.nu, 1e10...1e12, log: true, scale: 1e-9, "The frequency observed; the EHT's is 230 GHz") { String(format: "%.0f GHz", $0 / 1e9) }
                row("White point", \.tbRef, 1e9...1e12, log: true, "Brightness temperature shown as white") { sci($0, 2) + " K" }
                row("Telescope beam", \.beam, 0...15, scale: radioSource()?.uas ?? 1, "How blurred the telescope leaves it: the beam's width at half its height. The EHT's is 20 µas. With it on, the ring is measured as the EHT measures it") { x in
                    x == 0 ? "None" : String(format: radioSource() == nil ? "%.1f M" : "%.1f µas", x * (radioSource()?.uas ?? 1))
                }
                toggle("Polarisation", \.pol, "Ticks along the light's electric field, as long as the light is polarised")
                if s.look.pol { row("Field pitch", \.pitch, 0...90, "How tightly the magnetic field winds, from the toroidal", f("%.0f°")) }
            } else {
                row("Frequency", \.band, 0.01...100, log: true, "The frequency the camera sees, next to visible light's: ×1 is the eye") { String(format: "×%.3g", $0) }
            }
        }
        if !s.facts.isEmpty { facts("Measured") }

        group("Lens", {
            $0.fov = $1.fov
            $0.roll = $1.roll
        }) {
            row("Field of view", \.fov, (hot ? 0.5 : 15)...120, "Degrees across", f(s.look.fov < 10 ? "%.1f°" : "%.0f°"))
            row("Roll", \.roll, -Double.pi / 2...Double.pi / 2, scale: 180 / .pi, "Tilts the camera sideways") { String(format: "%.0f°", $0 * 180 / .pi) }
        }

        let p = s.saved.prefs, q = Preferences()
        group("Movement", changed: p.fly != q.fly || p.turn != q.turn || p.aberration != q.aberration, reset: {
            s.saved.prefs.fly = q.fly
            s.saved.prefs.turn = q.turn
            s.saved.prefs.aberration = q.aberration
        }) {
            pref("Flying speed", \.fly, 1...20, "How fast W A S D fly. Shift flies faster still", f("%.0f"))
            pref("Turning speed", \.turn, 0.3...3, "How fast the arrow keys turn the camera", f("%.1f"))
            pref("Aberration", \.aberration, 0...2, scale: 100, "How much your own motion bends, tints and brightens the view. 100% is real", percent)
        }

        group("Image", {
            $0.exposure = $1.exposure
            $0.sky = $1.sky
            $0.tint = $1.tint
        }) {
            row("Exposure", \.exposure, 1...63, log: true, "How bright the picture is made", f("%.1f"))
            row("Star brightness", \.sky, 0...1, scale: 100, "Brightness of the sky behind", percent)
            row("Exaggerate colour", \.tint, 0...1, scale: 100, "Very hot discs look blue all over. This shows cooler gas as redder. 0% is what your eyes would see", percent)
        }

        group("Effects", {
            $0.glare = $1.glare
            $0.flare = $1.flare
            $0.grain35 = $1.grain35
            $0.wide = $1.wide
        }) {
            row("Glow", \.glare, 0...0.2, scale: 100, "Share of the light scattered into a halo, as in an eye or a lens") { String(format: "%.1f%%", $0 * 100) }
            row("Lens streaks", \.flare, 0...3, scale: 100, "Bright light smeared sideways, as widescreen lenses do", percent)
            row("Film grain", \.grain35, 0...1, scale: 100, "", percent)
            toggle("Widescreen bars", \.wide, "Black bars above and below, as a film has")
        }
    }

    // ── how hard to work ──
    private static let detail = [("Low", 0), ("Med", 1), ("High", 2), ("Ultra", 3)]
    private func render() {
        let level = s.saved.prefs.level

        group("Quality") {
            choice("", level ?? -1, { s.saved.prefs.level = $0 }, Preferences.levels.indices.map { (Preferences.levels[$0].0, $0) }, "Sets everything under Detail at once")
            if level == nil { note("Custom: set by hand below.") }
        }

        group("Detail") {
            pref("Resolution limit", \.pixels, 0.5...8, "Most megapixels in the picture; beyond that it is scaled up to the window", f("%.1f MP"))
            pref("GPU time a frame", \.budget, 6...60, "More is sharper but less smooth. Below 12 ms it can run at 60 frames per second", f("%.0f ms"))
            pref("Samples a ray", \.samples, 3...20, "The fewest samples of the gas along each ray. More is smoother", f("%.0f"))
            choice("Cloud detail", s.saved.prefs.gas, { s.saved.prefs.gas = $0 }, Panel.detail, "How finely the gas is mapped")
        }

        group("Display") { choice("Frame rate limit", s.saved.prefs.fps, { s.saved.prefs.fps = $0 }, [("30", 30), ("60", 60)], "Frames per second") }
        facts("Performance")

        if let version = Updates.version {
            group("Updates") {
                var on = s.saved.checkUpdates
                if ui_toggle("Check once a day", "Asks GitHub for the latest version's number. Nothing is installed unless you say so", &on) { s.saved.checkUpdates = on }

                note("Version \(version). \(s.updates.text)")
                if !s.updates.found && ui_button("Check Now", "Looks for a newer version", 0, 1) { s.updates.look() }
            }
        }
    }
}
