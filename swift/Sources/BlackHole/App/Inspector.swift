// The inspector beside the picture: every setting, in six tabs (Hole, Disc, Gas, Camera, Render, Wallpaper).
import SwiftUI
import AppKit
import KerrPhysics

/// One setting: its name, a slider, and its value, which can be typed over
struct ParamRow: View {
    let name: String, help: String
    @Binding var value: Double

    let range: ClosedRange<Double>, usual: Double
    var log = false, scale = 1.0   // (a slider in powers of ten; what the value shown is, next to the one kept)
    var least: Double?             // the least that can be typed, where that is below the slider's
    let show: (Double) -> String, done: () -> Void

    @State private var editing = false
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(name).lineLimit(1).minimumScaleFactor(0.85).frame(width: 116, alignment: .leading).contentShape(Rectangle()).onTapGesture(count: 2) { value = usual }
            Slider(value: Binding(get: {
                let v = min(max(value, range.lowerBound), range.upperBound)
                return log ? log10(v) : v
            }, set: { value = log ? pow(10, $0) : $0 }),
                   in: log ? log10(range.lowerBound)...log10(range.upperBound) : range).controlSize(.small).labelsHidden().accessibilityLabel(name).accessibilityValue(show(value))

            if editing {
                TextField("", text: $text).textFieldStyle(.roundedBorder).controlSize(.small).multilineTextAlignment(.trailing).frame(width: 82).focused($typing)
                    .onSubmit {
                        finish(true)
                        done()
                    }.onExitCommand {
                        finish(false)
                        done()
                    }
                    .onChange(of: typing) { if !typing { finish(true) } }
                    .onAppear { DispatchQueue.main.async { typing = true } }
            } else {
                Button {
                    text = String(format: "%.4g", value * scale)
                    editing = true
                } label: {
                    Text(show(value)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).foregroundColor(.secondary).frame(width: 74, alignment: .trailing)
                        .padding(.horizontal, 4).padding(.vertical, 2).background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.06))).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Type a value for \(name)")
            }
        }.frame(height: 22).help((help.isEmpty ? "" : help + "\n\n") + "Click the value to type one. Double-click the name for the default.")
            .contextMenu { Button("Reset to Default") { value = usual } }
    }

    private func finish(_ keep: Bool) {
        guard editing else { return }

        editing = false

        if keep, let x = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.eE+-").inverted)), x.isFinite {
            value = min(max(x / scale, least ?? range.lowerBound), range.upperBound)
        }
    }
}

struct InspectorView: View {
    @ObservedObject var m: AppModel
    @State private var doomed: UUID?
    private let d = Settings.opening

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) { ForEach(AppModel.Tab.allCases, id: \.self) { tabButton($0) } }.padding(.horizontal, 8).padding(.vertical, 8)

            if let w = m.saved.wallpapers.first(where: { $0.id == m.editing }) {
                HStack {
                    Text("Editing “\(w.name)”").lineLimit(1)
                    Spacer()
                    Button("Cancel") { m.stop() }
                    Button("Save") { m.keep() }.buttonStyle(.borderedProminent).disabled(!m.flying)
                }.controlSize(.small).padding(.horizontal, 14).padding(.vertical, 8).background(Color.accentColor.opacity(0.25))
            }

            if m.updates.found || m.updates.fetching {
                HStack {
                    Text(m.updates.text)
                    Spacer()
                    Button("Update") { m.updates.update() }.buttonStyle(.borderedProminent).disabled(m.updates.busy)
                }.controlSize(.small).padding(.horizontal, 14).padding(.vertical, 8).background(Color.accentColor.opacity(0.25))
            }

            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch m.tab {
                    case .hole: hole
                    case .disc: disc
                    case .gas: gas
                    case .camera: camera
                    case .render: render
                    case .wallpaper: wallpaper
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }.id(m.tab)   // (each part starts at its top)
        }
        .font(.system(size: 12)).background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .leading) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1) }.environment(\.colorScheme, .dark)
    }

    // ── parts ──
    private static let symbols: [AppModel.Tab: String] = [.hole: "circle.circle.fill", .disc: "hurricane", .gas: "wind", .camera: "camera", .render: "gauge.with.dots.needle.67percent", .wallpaper: "desktopcomputer"]

    private func tabButton(_ t: AppModel.Tab) -> some View {
        let on = m.tab == t
        return Button { m.tab = t } label: {
            VStack(spacing: 3) {
                Image(systemName: InspectorView.symbols[t]!).font(.system(size: 15)).frame(height: 18)
                Text(t.rawValue).font(.system(size: 10, weight: on ? .medium : .regular)).lineLimit(1).fixedSize()
            }.foregroundColor(on ? .accentColor : .secondary).frame(maxWidth: .infinity).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(on ? 0.09 : 0))).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    /// A titled group; Reset shows once something in it has been changed
    private func group<C: View>(_ title: String, changed: Bool = false, reset: @escaping () -> Void = {}, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if changed { Button("Reset", action: reset).buttonStyle(.link).font(.system(size: 11)).accessibilityLabel("Reset \(title)") }
            }.frame(height: 16)

            content()
        }
    }

    private func group<C: View>(_ title: String, _ reset: (inout Settings, Settings) -> Void, @ViewBuilder _ content: () -> C) -> some View {
        var l = m.look
        reset(&l, d)
        let to = l
        return group(title, changed: to != m.look, reset: { m.look = to }, content)
    }

    private func row(_ name: String, _ k: WritableKeyPath<Settings, Double>, _ range: ClosedRange<Double>, log: Bool = false, scale: Double = 1, least: Double? = nil, _ help: String, _ show: @escaping (Double) -> String) -> some View {
        ParamRow(name: name, help: help, value: Binding(get: { m.look[keyPath: k] }, set: { m.look[keyPath: k] = $0 }), range: range, usual: d[keyPath: k], log: log, scale: scale, least: least, show: show, done: m.focus)
    }

    private func pref(_ name: String, _ on: WritableKeyPath<Saved, Preferences>, _ k: WritableKeyPath<Preferences, Double>, _ range: ClosedRange<Double>, scale: Double = 1, _ help: String, _ show: @escaping (Double) -> String) -> some View {
        let p = on.appending(path: k)
        return ParamRow(name: name, help: help, value: Binding(get: { m.saved[keyPath: p] }, set: { m.saved[keyPath: p] = $0 }), range: range, usual: Saved()[keyPath: p], scale: scale, show: show, done: m.focus)
    }

    private func toggle(_ name: String, _ v: Binding<Bool>, _ help: String) -> some View {
        HStack {
            Text(name)
            Spacer()
            Toggle(name, isOn: v).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }.frame(height: 22).help(help)
    }

    private func choice<T: Hashable>(_ name: String, _ v: Binding<T>, _ options: [(String, T)], _ help: String = "") -> some View {
        HStack(spacing: 8) {
            if !name.isEmpty { Text(name).frame(width: 116, alignment: .leading) }

            Picker(name, selection: v) { ForEach(options.indices, id: \.self) { Text(options[$0].0).tag(options[$0].1) } }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
        }.frame(height: 22).help(help)
    }

    private func facts(_ title: String) -> some View {
        group(title) {
            VStack(spacing: 6) { ForEach(m.facts.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline) {
                    Text(m.facts[i].name).foregroundColor(.secondary)
                    Spacer(minLength: 8)
                    Text(m.facts[i].value).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
                }
            } }
        }
    }
    private func note(_ s: String) -> some View { Text(s).font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func f(_ s: String) -> (Double) -> String { { String(format: s, $0) } }
    private func percent(_ x: Double) -> String { String(format: "%.0f%%", x * 100) }

    // ── the hole ──
    @ViewBuilder private var hole: some View {
        Menu("Load a Black Hole") {
            ForEach(AppModel.presets.indices, id: \.self) { g in
                Section(AppModel.presets[g].title) { ForEach(AppModel.presets[g].items, id: \.name) { p in Button(p.name) { p.run(m) }.help(p.help) } }
            }
        }.help("Real ones, with their measured mass, spin, tilt and feeding (M87* and Sgr A*: as the EHT saw them), template quasars, and Interstellar's Gargantua")

        HStack(spacing: 8) {
            Button { m.askOpen() } label: { Label("Open…", systemImage: "folder").frame(maxWidth: .infinity) }.help("Loads a black hole from a file (⌘O)")
            Button { m.askExport() } label: { Label("Export…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }.help("Saves this one, its disc and the view of it to a small file (⌘E)")
        }.padding(.top, -10)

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
    private var thin: Bool { m.look.supply > 0 && Accretion.state(supply: settings.supply, mSun: settings.mass, a: settings.spin, q: settings.charge, j: settings.torque, rOut: settings.edge).thinDisc }
    @ViewBuilder private var disc: some View {
        let fed = m.look.supply > 0, hot = m.look.hot
        group("Accretion", {
            $0.supply = $1.supply
            $0.flux = $1.flux
            $0.light = $1.light
        }) {
            choice("Driven by", Binding(get: { fed }, set: { m.look.supply = $0 ? 1 : 0 }), [(hot ? "Density" : "Brightness", false), ("Gas supply", true)], "Set the brightness by hand; or how much gas reaches the hole, and the physics of accretion decides how bright it is and what kind of flow forms")

            if fed {
                row("Gas supply", \.supply, 1e-9...100, log: true, "Mass reaching the hole, in Suns a year. Accretion physics sets the rest: brightness, temperature, thin disc or hot flow") { sci($0, 2) + " M☉/yr" }
                row("Magnetic flux", \.flux, 0...50, "Field the infalling gas carries, as φ = Φ/√(Ṁ r_g² c). A thick, hot flow brings all of it onto the hole, a thin disc only about H/R of it (Lubow, Papaloizou & Pringle 1994); with spin, what reaches the hole powers jets (Blandford–Znajek), up to 47, all a hole can hold") { $0 < 0.05 ? "None" : String(format: $0 < 10 ? "φ = %.1f" : "φ = %.0f", $0) }   // (a hole fed hard needs little: φ² Ṁc² sets the jets)
            } else if !hot {
                row("Brightness", \.light, 1e-6...1, log: true, scale: 100, "Percent of the most it could shine (the Eddington limit). Brighter is hotter and bluer") { sci($0 * 100, 2) + "%" }
            }
        }

        if hot {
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
                choice("", $m.look.hotSim, [("Formulas", false), ("Simulated", true)], "Simulated: the gas and its magnetic field are worked out as they move round the hole (general-relativistic magnetohydrodynamics), from a flow already holding all the field it can. Formulas: a smooth flow set by the rows below")

                if !fed {
                    let help = m.look.hotSim
                        ? "n_e, the scale of the simulated gas, whose equations hold at any density: its mean in the midplane at r = 5 M, over time, is n_e × 5^−1.1, as for the formulas' flow. Sets how bright and how opaque the flow is; the presets set it to give the measured flux"
                        : "n_e, the density of electrons at r = 1 M, falling outwards as r^−1.1. Sets how bright and how opaque the flow is; the presets set it to give the measured flux"

                    row("Electron density", m.look.hotSim ? \.simNe0 : \.ne0, 1e4...1e8, log: true, help) { sci($0, 2) + " cm⁻³" }
                }

                if !m.look.hotSim { row("Plasma β", \.beta0, 0.1...100, log: true, "Gas pressure over field pressure at the midplane", f("%.2g")) }

                row("T ratio, high β", m.look.hotSim ? \.simRHigh : \.rHigh, 1...160, "R_high = T_i/T_e, the ions' temperature over the electrons' (a ratio: no units) where β, the gas's pressure over the field's, is high (β ≫ 1: the disc). Higher: cooler electrons, a dimmer disc, more light from near the poles. Between this and the low-β ratio, R_low (1 in the formulas' flow), T_i/T_e = (R_high β² + R_low)/(1 + β²) (Mościbrodzka et al. 2016); the EHT's simulations try 1 to 160", f("%.0f"))
                if m.look.hotSim { row("T ratio, low β", \.simRLow, 1...20, "R_low = T_i/T_e (a ratio: no units) where β is low, the field's pressure outweighing the gas's (β ≪ 1: above and below the disc, by the jet's base)", f("%.1f")) }
                if !m.look.hotSim { row("Jet", \.jet, 0...3, scale: 100, "Next to the power the hole's spin can give it", percent) }
            }

            if !m.look.hotSim {   // (the simulated flow has its own jet and flares)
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
                toggle("Returning radiation", $m.look.returning, "The hole bends some of the disc's own light back onto it, which heats the inner parts. Strongest for fast spin")
            }
        }
        if fed && !m.facts.isEmpty { facts("Derived Values") }
    }

    // ── how the gas moves ──
    @ViewBuilder private var gas: some View {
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
            toggle("Simulate the plunge", $m.look.plunge, "Also simulate the gas falling in from the innermost stable orbit. Its fast fall makes the gas simulation about 2.5× slower")
        }

        group("Magnetic Field", {
            $0.magnet = $1.magnet
            $0.resist = $1.resist
            $0.fieldLines = $1.fieldLines
        }) {
            row("Strength", \.magnet, 0...3, scale: 100, "The gas carries a magnetic field: the disc's shear winds it up, it pushes back on the gas, and its stress carries spin outwards. 100% is as strong as 3-D simulations of discs settle to. Also sets the polarisation in the radio view", percent)

            if m.look.magnet > 0 {
                row("Resistivity", \.resist, 0...0.1, "How easily field lines break and reconnect", f("%.3f"))
                toggle("Show field lines", $m.look.fieldLines, "Draws the gas's magnetic field lines into it, in green")
            }
        }

        group("3-D Turbulence", { $0.deep = $1.deep }) {
            toggle("Simulate in 3-D", $m.look.deep, "A 3-D magnetised gas simulation of the inner disc (r 6–18 M, scaled by the innermost stable orbit) shapes its density: its turbulence grows by itself, from the magnetorotational instability, rather than being stirred in")
            note("Experimental. The inner disc only; takes about a minute to grow, and about 4 ms of GPU time a frame.")
        }
    }

    // ── how it is seen ──
    @ViewBuilder private var camera: some View {
        let hot = m.look.hot
        group("Observe In", {
            $0.band = $1.band
            $0.nu = $1.nu
            $0.tbRef = $1.tbRef
            $0.beam = $1.beam
            $0.pol = $1.pol
            $0.pitch = $1.pitch
        }) {
            choice("", $m.look.hot, [("Visible", false), ("Radio", true)], "Radio: a thick, faint, two-temperature flow seen at 230 GHz, as the Event Horizon Telescope sees M87* and Sgr A*")

            if hot {
                row("Frequency", \.nu, 1e10...1e12, log: true, scale: 1e-9, "The frequency observed; the EHT's is 230 GHz") { String(format: "%.0f GHz", $0 / 1e9) }
                row("White point", \.tbRef, 1e9...1e12, log: true, "Brightness temperature shown as white") { sci($0, 2) + " K" }
                row("Telescope beam", \.beam, 0...15, scale: radioSource()?.uas ?? 1, "How blurred the telescope leaves it: the beam's width at half its height. The EHT's is 20 µas. With it on, the ring is measured as the EHT measures it") { x in
                    x == 0 ? "None" : String(format: radioSource() == nil ? "%.1f M" : "%.1f µas", x * (radioSource()?.uas ?? 1))
                }
                toggle("Polarisation", $m.look.pol, "Ticks along the light's electric field, as long as the light is polarised")
                if m.look.pol { row("Field pitch", \.pitch, 0...90, "How tightly the magnetic field winds, from the toroidal", f("%.0f°")) }
            } else {
                row("Frequency", \.band, 0.01...100, log: true, "The frequency the camera sees, next to visible light's: ×1 is the eye") { String(format: "×%.3g", $0) }
            }
        }
        if !m.facts.isEmpty { facts("Measured") }

        group("Lens", {
            $0.fov = $1.fov
            $0.roll = $1.roll
        }) {
            row("Field of view", \.fov, (hot ? 0.5 : 15)...120, "Degrees across", f(m.look.fov < 10 ? "%.1f°" : "%.0f°"))
            row("Roll", \.roll, -Double.pi / 2...Double.pi / 2, scale: 180 / .pi, "Tilts the camera sideways") { String(format: "%.0f°", $0 * 180 / .pi) }
        }

        let p = m.saved.prefs, q = Preferences()
        group("Movement", changed: p.fly != q.fly || p.turn != q.turn || p.aberration != q.aberration, reset: {
            m.saved.prefs.fly = q.fly
            m.saved.prefs.turn = q.turn
            m.saved.prefs.aberration = q.aberration
        }) {
            pref("Flying speed", \.prefs, \.fly, 1...20, "How fast W A S D fly. Shift flies faster still", f("%.0f"))
            pref("Turning speed", \.prefs, \.turn, 0.3...3, "How fast the arrow keys turn the camera", f("%.1f"))
            pref("Aberration", \.prefs, \.aberration, 0...2, scale: 100, "How much your own motion bends, tints and brightens the view. 100% is real", percent)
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
            toggle("Widescreen bars", $m.look.wide, "Black bars above and below, as a film has")
        }
    }

    // ── how hard to work ──
    private static let levels: [(String, Preferences)] = [
        ("Fast", Preferences(pixels: 2, budget: 11, samples: 4, gas: 0)), ("Balanced", Preferences()), ("Best", Preferences(pixels: 6, budget: 32, samples: 9, gas: 2))]
    private var level: Binding<Int> {   // (−1: set by hand)
        func like(_ p: Preferences) -> [Double] { [p.pixels, p.budget, p.samples, Double(p.gas)] }
        return Binding(get: { InspectorView.levels.firstIndex { like($0.1) == like(m.saved.prefs) } ?? -1 }, set: {
            guard InspectorView.levels.indices.contains($0) else { return }
            let l = InspectorView.levels[$0].1
            var p = m.saved.prefs
            p.pixels = l.pixels
            p.budget = l.budget
            p.samples = l.samples
            p.gas = l.gas
            m.saved.prefs = p
        })
    }

    private static let detail = [("Low", 0), ("Med", 1), ("High", 2), ("Ultra", 3)]
    @ViewBuilder private var render: some View {
        group("Quality") {
            choice("", level, InspectorView.levels.indices.map { (InspectorView.levels[$0].0, $0) }, "Sets everything under Detail at once")
            if level.wrappedValue < 0 { note("Custom: set by hand below.") }
        }

        group("Detail") {
            pref("Resolution limit", \.prefs, \.pixels, 0.5...8, "Most megapixels in the picture; beyond that it is scaled up to the window", f("%.1f MP"))
            pref("GPU time a frame", \.prefs, \.budget, 6...60, "More is sharper but less smooth. Below 12 ms it can run at 60 frames per second", f("%.0f ms"))
            pref("Samples a ray", \.prefs, \.samples, 3...20, "The fewest samples of the gas along each ray. More is smoother", f("%.0f"))
            choice("Cloud detail", $m.saved.prefs.gas, InspectorView.detail, "How finely the gas is mapped")
        }

        group("Display") { choice("Frame rate limit", $m.saved.prefs.fps, [("30", 30), ("60", 60)], "Frames per second") }
        facts("Performance")

        if let version = Updates.version {
            group("Updates") {
                toggle("Check once a day", $m.saved.checkUpdates, "Asks GitHub for the latest version's number. Nothing is installed unless you say so")
                note("Version \(version). \(m.updates.text)")
                if !m.updates.found { Button("Check Now") { m.updates.look() }.controlSize(.small).disabled(m.updates.busy) }
            }
        }
    }

    // ── the desktop ──
    @ViewBuilder private var wallpaper: some View {
        group("Desktop") { toggle("Show on the desktop", Binding(get: { m.running }, set: { m.turn($0) }), "Runs the selected wallpaper behind the desktop icons") }
        group("Wallpapers") {
            VStack(spacing: 2) { ForEach($m.saved.wallpapers) { $w in
                let on = m.saved.wallpaper.id == w.id
                HStack(spacing: 9) {
                    Button { m.saved.current = w.id } label: { Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundColor(on ? .accentColor : .secondary) }.help("Use this one").accessibilityLabel("Use \(w.name)")
                    TextField("Name", text: $w.name).textFieldStyle(.plain).onSubmit { m.focus() }

                    if doomed == w.id {
                        Button("Delete") {
                            doomed = nil
                            m.delete(w)
                        }.foregroundColor(.red)

                        Button("Keep") { doomed = nil }
                    } else {
                        Button { m.edit(w) } label: { Image(systemName: "pencil") }.help("Edit its view and settings").accessibilityLabel("Edit \(w.name)")
                        Button { doomed = w.id } label: { Image(systemName: "trash") }.help("Delete").accessibilityLabel("Delete \(w.name)").disabled(m.saved.wallpapers.count < 2)
                    }
                }.buttonStyle(.borderless).padding(.horizontal, 8).padding(.vertical, 5).background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(on ? 0.1 : 0.03)))
            } }

            HStack {
                Button { m.add() } label: { Label("Save This View", systemImage: "plus") }.disabled(!m.flying || m.editing != nil).help("Saves what you see now, with its settings, and selects it")
                Spacer()
                if Wallpaper.builtIn.contains(where: { w in !m.saved.wallpapers.contains { $0.name == w.name } }) { Button("Restore Originals") { m.restore() }.help("Brings back the views the app came with") }
            }.controlSize(.small)
        }

        let s = Saved()
        group("Playback", changed: m.saved.wall != s.wall || m.saved.wallSpeed != s.wallSpeed || m.saved.onBattery != s.onBattery, reset: {
            m.saved.wall = s.wall
            m.saved.wallSpeed = s.wallSpeed
            m.saved.onBattery = s.onBattery
        }) {
            ParamRow(name: "Disc speed", help: "Next to the speed it has in the app", value: $m.saved.wallSpeed, range: 0...1, usual: s.wallSpeed, scale: 100, show: percent, done: m.focus)
            ParamRow(name: "Frame rate", help: "Frames per second. Fewer use less power", value: Binding(get: { Double(m.saved.wall.fps) }, set: { m.saved.wall.fps = Int($0.rounded()) }), range: 5...30, usual: Double(s.wall.fps), show: f("%.0f fps"), done: m.focus)
            pref("Resolution limit", \.wall, \.pixels, 0.5...6, "Most megapixels in the picture", f("%.1f MP"))
            choice("Cloud detail", $m.saved.wall.gas, InspectorView.detail, "How finely the gas is mapped")
            toggle("Run on battery", $m.saved.onBattery, "Off: it holds still while the Mac is on battery")
        }
    }
}
