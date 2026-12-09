// The settings panel: opens when the mouse goes to the top right corner.
import SwiftUI
import AppKit
import KerrPhysics

final class Control: ObservableObject {
    @Published var saved = Saved.load() { didSet { if saved != oldValue { later() } } }
    @Published var look = Settings() { didSet { if look != look.sane { look = look.sane } else if look != oldValue { lookChanged() } } }
    @Published var open = false
    @Published var pinned = false
    @Published var tab = 0
    @Published var running = false
    @Published var flying = true   // (not falling)
    @Published private(set) var editing: UUID?
    private let viewport: Viewport
    private var before: (Flight, Settings)?, pending: DispatchWorkItem?

    init(_ v: Viewport) {
        viewport = v; look = saved.look.sane; prefs = saved.prefs
        v.show(look)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(elsewhere(_:)), name: Saved.changed, object: nil, suspensionBehavior: .deliverImmediately)
    }
    private func lookChanged() { viewport.show(look); if editing == nil { saved.look = look } }
    private func later() {
        if prefs != saved.prefs { let old = prefs; prefs = saved.prefs; if (old.pixels, old.gas) != (prefs.pixels, prefs.gas) { viewport.restart() } }
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flush() }
        pending = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }
    func flush() { if let p = pending { p.cancel(); pending = nil; saved.save() } }
    /// the wallpaper's own menu only ever changes which one is showing
    @objc private func elsewhere(_ n: Notification) {
        guard n.object as? String != "\(getpid())" else { return }
        let c = Saved.load().current
        if c != saved.current { saved.current = c }
    }

    func sling() { viewport.flight = Flight.slingshot(viewport.r.disc) }
    /// A real black hole, with what is measured of it (KerrPhysics Sources): the two the Event Horizon Telescope imaged, as its radio
    /// picture from as far as their light comes from (seen, scaled, through a window a few hundred µas wide); the rest as discs
    func preset(_ src: Sources.Source) {
        let (l, f) = look.preset(src)
        look = l
        viewport.flight = f
    }

    /// 3C 273 (Settings.quasar3C273)
    func quasar3C273() {
        let (l, f) = look.quasar3C273()
        look = l
        viewport.flight = f
    }

    /// Interstellar's Gargantua (Settings.gargantua)
    func gargantua() {
        let (l, f) = look.gargantua()
        look = l
        viewport.flight = f
    }

    /// The template quasar (Settings.quasarTemplate)
    func quasar() {
        let (l, f) = look.quasarTemplate()
        look = l
        viewport.flight = f
    }

    // ── wallpapers ──
    func add() {
        var n = 1; while saved.wallpapers.contains(where: { $0.name == "My View \(n)" }) { n += 1 }
        let w = Wallpaper("My View \(n)", viewport.flight, look)
        saved.wallpapers.append(w); saved.current = w.id
    }
    func delete(_ w: Wallpaper) {
        if editing == w.id { stop() }
        saved.wallpapers.removeAll { $0.id == w.id }
        if saved.current == w.id { saved.current = saved.wallpapers.first?.id }
    }
    func edit(_ w: Wallpaper) {
        if before == nil { before = (viewport.flight, look) }
        editing = w.id; look = w.look; viewport.show(look, from: w.flight)
    }
    func keep() {
        if let i = saved.wallpapers.firstIndex(where: { $0.id == editing }) {
            let f = viewport.flight
            saved.wallpapers[i].at = f.P; saved.wallpapers[i].yaw = f.yaw; saved.wallpapers[i].pitch = f.pitch; saved.wallpapers[i].look = look
        }
        stop()
    }
    /// back to how the app was before editing
    func stop() {
        guard let (f, l) = before else { return }
        before = nil; look = l; editing = nil; viewport.show(l, from: f)
    }
    func restore() { for w in Wallpaper.builtIn where !saved.wallpapers.contains(where: { $0.name == w.name }) { saved.wallpapers.append(w) } }

    private static var copies: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: "local.blackhole.wallpaper") }
    func turn(_ on: Bool) {
        flush(); running = on; checked = CACurrentMediaTime() + 2   // (it takes a moment to start or stop)
        if !on { Control.copies.forEach { $0.terminate() }; return }
        let c = NSWorkspace.OpenConfiguration(); c.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Black Hole Wallpaper.app"), configuration: c)
    }
    private var checked = 0.0
    func poll() {
        if flying != (viewport.flight.mode == .free) { flying.toggle() }
        let now = CACurrentMediaTime()
        guard now - checked > 1 else { return }
        checked = now
        let r = !Control.copies.isEmpty; if r != running { running = r }
    }
}

/// Holds the panel, and opens and closes it. It takes up no more of the window than it needs, so the rest still steers the camera.
final class PanelHost: NSView {
    let control: Control
    private var left = 0.0
    init(_ c: Control) {
        control = c; super.init(frame: .zero)
        let h = NSHostingView(rootView: PanelView(m: c)); h.sizingOptions = []; h.autoresizingMask = [.width, .height]; addSubview(h)
        appearance = NSAppearance(named: .darkAqua)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with e: NSEvent) {}
    override func mouseDragged(with e: NSEvent) {}

    /// every frame
    func follow() {
        guard let w = window, let box = superview else { return }
        let p = box.convert(w.mouseLocationOutsideOfEventStream, from: nil), typing = w.firstResponder is NSText
        if control.open {
            control.poll()
            let now = CACurrentMediaTime()
            if frame.insetBy(dx: -24, dy: -24).contains(p) || control.pinned || typing || NSEvent.pressedMouseButtons != 0 { left = now }
            if now - left > 0.4 { control.open = false }
        } else if control.pinned || (NSApp.isActive && NSEvent.pressedMouseButtons == 0 && frame.contains(p)) { control.open = true; left = CACurrentMediaTime() }
        let b = box.bounds, s = control.open ? NSSize(width: 350, height: min(660, b.height - 24)) : NSSize(width: 44, height: 44)
        let f = NSRect(x: b.maxX - s.width - 12, y: b.maxY - s.height - 12, width: s.width, height: s.height)
        if f != frame { frame = f; subviews.first?.frame = bounds }
    }
}

struct PanelView: View {
    @ObservedObject var m: Control
    @State private var doomed: UUID?

    var body: some View {
        if m.open { panel } else {
            Image(systemName: "slider.horizontal.3").font(.system(size: 15)).foregroundColor(.white.opacity(0.55))
                .frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("Settings")
        }
    }
    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $m.tab) { Text("Scene").tag(0); Text("Quality").tag(1); Text("Wallpapers").tag(2) }.pickerStyle(.segmented).labelsHidden()
                Button { m.pinned.toggle() } label: { Image(systemName: m.pinned ? "pin.fill" : "pin") }.buttonStyle(.borderless).help("Keep this open")
            }.padding(12)
            if let w = m.saved.wallpapers.first(where: { $0.id == m.editing }) {
                HStack {
                    Text("Editing “\(w.name)”").lineLimit(1); Spacer()
                    Button("Cancel") { m.stop() }
                    Button("Save") { m.keep() }.buttonStyle(.borderedProminent).disabled(!m.flying)
                }.controlSize(.small).padding(.horizontal, 12).padding(.vertical, 8).background(Color.accentColor.opacity(0.25))
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if m.tab == 0 { scene } else if m.tab == 1 { quality } else { wallpapers }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 12)).background(Color(white: 0.09).opacity(0.93)).clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.12)))
    }

    // ── parts ──
    private func slider(_ name: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, _ help: String = "", _ show: @escaping (Double) -> String) -> some View {
        VStack(spacing: 2) {
            HStack { Text(name); Spacer(); Text(show(v.wrappedValue)).monospacedDigit().foregroundColor(.secondary) }
            Slider(value: v, in: range).controlSize(.small).labelsHidden().accessibilityLabel(name)
        }.help(help)
    }
    private func log(_ v: Binding<Double>) -> Binding<Double> { Binding(get: { log10(v.wrappedValue) }, set: { v.wrappedValue = pow(10, $0) }) }
    private func f(_ s: String) -> (Double) -> String { { String(format: s, $0) } }
    private func head(_ s: String, reset: (() -> Void)? = nil) -> some View {
        HStack { Text(s).font(.system(size: 13, weight: .semibold)); Spacer(); if let reset { Button("Reset", action: reset).buttonStyle(.link) } }.padding(.top, 5)
    }
    private func percent(_ x: Double) -> String { String(format: "%.0f%%", x * 100) }

    // Collapsible sections, which stay open or closed between launches
    @AppStorage("panel.open") private var openNames = "Black hole,Feeding,Disc"
    private func isOpen(_ t: String) -> Bool { openNames.split(separator: ",").contains(Substring(t)) }
    private func flip(_ t: String) {
        var v = openNames.split(separator: ",").map(String.init)
        if let i = v.firstIndex(of: t) { v.remove(at: i) } else { v.append(t) }
        openNames = v.joined(separator: ",")
    }
    private func section<C: View>(_ title: String, reset: (() -> Void)? = nil, @ViewBuilder _ content: () -> C) -> some View {
        let open = isOpen(title)
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Button { flip(title) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                        Text(title).font(.system(size: 13, weight: .semibold))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(open ? "Hide \(title)" : "Show \(title)")
                Spacer()
                if open, let reset { Button("Reset", action: reset).buttonStyle(.link) }
            }.padding(.top, 4)
            if open { content() }
        }
    }
    private func toggle(_ name: String, _ v: Binding<Bool>, _ help: String = "") -> some View {
        Toggle(name, isOn: v).toggleStyle(.switch).controlSize(.small).help(help)
    }
    private func note(_ s: String) -> some View { Text(s).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private var scene: some View {
        let d = Settings()
        // where to go: real holes, and the slingshot
        HStack {
            Menu {
                ForEach(Sources.all.indices, id: \.self) { i in Button(Sources.all[i].name) { m.preset(Sources.all[i]) } }
                Divider()
                Button("3C 273: a real quasar") { m.quasar3C273() }.help("The first quasar found: 2.6×10⁸ Suns (GRAVITY 2018), fed as its measured light requires, seen 12° from its axis")
                Button("Template: a quasar") { m.quasar() }.help("A 10⁹-Sun hole spinning at 0.9, fed 5 Suns a year, gas out to 1000 M, with magnetic flux: its jets and its disc")
                Divider()
                Button("Gargantua, from Interstellar") { m.gargantua() }.help("The film's black hole, as its makers specified it (James et al. 2015), with the physics the film left out: the light's Doppler and gravitational shifts")
            } label: { Label("Black holes", systemImage: "scope") }
                .help("Real ones, with their measured mass, spin, tilt and feeding (M87* and Sgr A*: as the EHT saw them); a template quasar; and Interstellar's Gargantua")
            Button { m.sling() } label: { Label("Slingshot", systemImage: "arrow.triangle.swap") }.help("The manoeuvre from Interstellar, as a real free fall (G)")
        }.controlSize(.regular)
        section("Black hole", reset: { var l = m.look; l.spin = d.spin; l.charge = d.charge; l.mass = d.mass; m.look = l }) {
            slider("Spin", $m.look.spin, -Settings.maxSpin...Settings.maxSpin, "0 doesn't rotate; ±1 would be the fastest possible. Negative: the hole turns against the disc", f("%.3f"))
            slider("Electric charge", $m.look.charge, 0...0.99, "Spin and charge share a limit, so raising one can lower the other", f("%.2f"))
            slider("Mass", log($m.look.mass), 6...10, "Heavier black holes have cooler, redder discs") { $0 < 9 ? String(format: "%.3g million Suns", pow(10, $0 - 6)) : String(format: "%.1f billion Suns", pow(10, $0 - 9)) }
        }
        section("Feeding", reset: { var l = m.look; l.supply = d.supply; l.flux = d.flux; l.light = d.light; m.look = l }) {
            toggle("Fed by a gas supply", Binding(get: { m.look.supply > 0 }, set: { m.look.supply = $0 ? 1 : 0 }), "Set how much gas reaches the hole; the physics of accretion then decides how bright it is and what kind of flow forms")
            if m.look.supply > 0 {
                slider("Gas falling in", log($m.look.supply), -9...2, "Mass reaching the hole each year. Accretion physics sets the rest: brightness, temperature, thin disc or hot flow") { String(format: "%.2g Suns a year", pow(10, $0)) }
                slider("Magnetic flux in the gas", $m.look.flux, 0...50, "Field the infalling gas carries, as φ = Φ/√(Ṁ r_g² c). A thick, hot flow brings all of it onto the hole, a thin disc only about H/R of it (Lubow, Papaloizou & Pringle 1994); with spin, what reaches the hole powers jets (Blandford–Znajek), up to 47, all a hole can hold") { $0 < 0.5 ? "none" : String(format: "φ = %.0f", $0) }
                note(String(format: "From the physics: thickness %.3f, corona heats the disc %.0f%%", cfg.height, 100 * Accretion.coronaHeating(eddington: cfg.light)))
            } else {
                slider("Brightness of the disc", log($m.look.light), -6...0, "Compared with the most it could shine (the Eddington limit). Brighter is hotter and bluer") { String(format: "%.2g%% of the limit", pow(10, $0 + 2)) }
            }
        }
        section("Disc", reset: {
            var l = m.look
            l.edge = d.edge; l.height = d.height; l.profile = d.profile; l.depth = d.depth; l.contrast = d.contrast; l.grain = d.grain; l.fray = d.fray; l.swell = d.swell; l.ragged = d.ragged; l.shadows = d.shadows; l.speed = d.speed
            m.look = l
        }) {
            slider("Size", log($m.look.edge), log10(12)...log10(1000), "Outer edge, in units of the black hole's mass. Real discs go on for hundreds to thousands; the gas flow is simulated out to 60") { String(format: "%.0f M", pow(10, $0)) }
            if m.look.supply == 0 {
                slider("Thickness", log($m.look.height), log10(0.005)...log10(0.3), "Scale height over radius. Thin discs: about 0.01–0.05 (Shakura & Sunyaev 1973); slim discs, fed near or past Eddington’s rate, up to ~0.3 (Abramowicz et al. 1988)") { String(format: "%.3f", pow(10, $0)) }
            }
            if m.look.supply > 0 && Accretion.state(supply: cfg.supply, mSun: cfg.mass, a: cfg.spin, q: cfg.charge, j: cfg.torque, rOut: cfg.edge).thinDisc {
                note(String(format: "Opacity %.0f, from electron scattering in the disc (Shakura & Sunyaev 1973)", cfg.depth))
            } else {
                slider("Opacity", $m.look.depth, 1...40, "Optical depth through the disc, top to bottom: how much of what lies behind its thinner clouds shows through. Real discs fed this fast are far past 40, which looks the same", f("%.0f"))
            }
            Group {
                slider("Cloudiness", $m.look.contrast, 0...1.5, "0 is a smooth disc", f("%.2f"))
                slider("Small clouds", $m.look.grain, 0...1, "Small eddies, as opposed to big clumps", percent)
                slider("Fine detail", $m.look.fray, 0...1, "Turbulent eddies finer than the clouds, through all the gas: 100% is as much as real disc turbulence has. Costs GPU time; 0% costs none", percent)
                slider("Uneven surface", $m.look.swell, 0...0.5, "How much the disc's thickness varies from place to place", f("%.2f"))
                slider("Ragged edge", $m.look.ragged, 0...2.5, "How far the outer edge wanders in and out", f("%.1f M"))
                if m.look.supply == 0 { slider("Shadows", $m.look.shadows, 0...1, "How deep the shadows are that clouds cast on each other", percent) }
                slider("Speed", $m.look.speed, 0...60, "Simulated time, M per second", f("%.0f"))
            }
        }
        section("Disc light", reset: { var l = m.look; l.isothermal = d.isothermal; l.torque = d.torque; l.returning = d.returning; l.fcol = d.fcol; l.band = d.band; m.look = l }) {
            if m.look.isothermal > 0 && m.look.supply == 0 {
                toggle(String(format: "One temperature throughout, %.0f K (the film's)", m.look.isothermal), Binding(get: { m.look.isothermal > 0 }, set: { if !$0 { m.look.isothermal = 0 } }), "Interstellar's Gargantua: its disc no longer fed, and cooled to 4500 K everywhere (James et al. 2015). Off: heated as an accretion disc is, hottest near the hole")
            }
            slider("Inner-edge torque", $m.look.torque, 0...0.5, "How much the field holds on to gas at the innermost stable orbit (0: Novikov–Thorne's free edge). More heats the inner disc", f("%.2f"))
            toggle("Light bent back onto the disc", $m.look.returning, "The hole bends some of the disc's own light back onto it, which heats the inner parts. Strongest for fast spin")
            slider("Colour correction", $m.look.fcol, 0...2.5, "How much bluer than its temperature the gas glows, scattered by electrons. 0: worked out for each ring", { $0 < 0.05 ? "auto" : String(format: "%.2f", $0) })
            slider("Observing band", log($m.look.band), -2...2, "Wavelength the camera sees, next to visible light: 1 is the eye") { String(format: "×%.3g", pow(10, $0)) }
        }
        section("Gas simulation", reset: { var l = m.look; l.flow = d.flow; l.stir = d.stir; l.alpha = d.alpha; l.magnet = d.magnet; l.resist = d.resist; l.plunge = d.plunge; l.deep = d.deep; m.look = l }) {
            slider("Simulated flow", $m.look.flow, 0...1.5, "How much the fluid simulation's spiral waves and streams shape the clouds: 0 is none", percent)
            slider("Stirring", $m.look.stir, 0...3, "Stands in for the magnetic turbulence that drives the disc's flow", f("%.2f"))
            slider("Magnetic field", $m.look.magnet, 0...3, "The gas carries a magnetic field: the disc's shear winds it up, it pushes back on the gas, and its stress carries spin outwards. 100% is as strong as 3-D simulations of discs settle to. Also sets the polarisation in the radio view", percent)
            if m.look.magnet > 0 { slider("Resistivity", $m.look.resist, 0...0.1, "How easily field lines break and reconnect", f("%.3f")) }
            slider("Viscosity", $m.look.alpha, 0.01...0.3, "Shakura–Sunyaev α: how fast the gas loses its spin and falls in. With a magnetic field, its own stress does part of this", f("%.2f"))
            toggle("Simulate the plunge", $m.look.plunge, "Also simulate the gas falling in from the innermost stable orbit. Its fast fall makes the gas simulation about 2.5× slower")
            toggle("3-D gas (experimental)", $m.look.deep, "A 3-D magnetised gas simulation of the inner disc (r 6–18 M, scaled by the innermost stable orbit) shapes its density: its turbulence grows by itself, from the magnetorotational instability, rather than being stirred in. Takes about a minute to grow; about 4 ms of GPU a frame")
        }
        section("Radio view", reset: { var l = m.look; l.hot = d.hot; l.nu = d.nu; l.ne0 = d.ne0; l.beta0 = d.beta0; l.rHigh = d.rHigh; l.jet = d.jet; l.spot = d.spot; l.spotR = d.spotR; l.pol = d.pol; l.pitch = d.pitch; l.tbRef = d.tbRef; l.hotTurb = d.hotTurb; m.look = l }) {
            toggle("Hot flow, seen in radio", $m.look.hot, "In place of the thin disc: a thick, faint, two-temperature flow seen at 230 GHz, as the Event Horizon Telescope sees M87* and Sgr A*")
            if m.look.hot {
                slider("Frequency", log($m.look.nu), 10...12, "The frequency observed; the EHT's is 230 GHz") { String(format: "%.0f GHz", pow(10, $0) / 1e9) }
                slider("Density", log($m.look.ne0), 4...8, "Electrons per cm³ at r = 1 M") { String(format: "%.2g cm⁻³", pow(10, $0)) }
                slider("Plasma β", log($m.look.beta0), -1...2, "Gas pressure over field pressure at the midplane") { String(format: "%.2g", pow(10, $0)) }
                slider("Electron cooling", $m.look.rHigh, 1...160, "Ion over electron temperature where the field is weak (R_high)", f("%.0f"))
                slider("Jet", $m.look.jet, 0...3, "Next to the power the hole's spin can give it", percent)
                Group {
                    slider("Hotspot", $m.look.spot, 0...3, "A flare orbiting the hole", f("%.1f"))
                    slider("Hotspot orbit", $m.look.spotR, 3...20, "Radius of the flare's orbit", f("%.1f M"))
                    slider("White at", log($m.look.tbRef), 9...12, "Brightness temperature shown as white") { String(format: "%.1g K", pow(10, $0)) }
                    toggle("Polarisation", $m.look.pol, "Ticks along the light's electric field, as long as the light is polarised")
                    if m.look.pol { slider("Field pitch", $m.look.pitch, 0...90, "How tightly the magnetic field winds, from the toroidal", f("%.0f°")) }
                }
            }
        }
        section("Camera", reset: { var l = m.look; l.exposure = d.exposure; l.glare = d.glare; l.sky = d.sky; l.roll = d.roll; l.fov = d.fov; m.look = l; m.saved.prefs.aberration = 1 }) {
            slider("Exposure", log($m.look.exposure), 0...1.8, "How bright the picture is made") { String(format: "%.1f", pow(10, $0)) }
            slider("Field of view", $m.look.fov, 15...120, "Degrees across", f("%.0f°"))
            slider("Camera tilt", Binding(get: { m.look.roll * 180 / .pi }, set: { m.look.roll = $0 * .pi / 180 }), -90...90, "Roll of the camera", f("%.0f°"))
            slider("Aberration", $m.saved.prefs.aberration, 0...2, "How much your own motion bends, tints and brightens the view. 100% is real", percent)
            slider("Stars", $m.look.sky, 0...1, "Brightness of the sky behind", f("%.2f"))
            slider("Glow", $m.look.glare, 0...0.2, "Share of the light scattered into a halo, as in an eye or a lens", f("%.3f"))
        }
        section("Film look", reset: { var l = m.look; l.tint = d.tint; l.flare = d.flare; l.grain35 = d.grain35; l.wide = d.wide; m.look = l }) {
            slider("Temperature colours", $m.look.tint, 0...1, "Very hot discs look blue all over. This shows cooler gas as redder. 0 is what your eyes would see", percent)
            slider("Lens streaks", $m.look.flare, 0...3, "Bright light smeared sideways, as widescreen lenses do", percent)
            slider("Film grain", $m.look.grain35, 0...1, "", percent)
            toggle("Widescreen bars", $m.look.wide)
        }
        section("Diagnostics", reset: { var l = m.look; l.ringEddies = d.ringEddies; l.fieldLines = d.fieldLines; m.look = l }) {
            toggle("Ring the eddies", $m.look.ringEddies, "Counts the eddies in the flow (shown bottom left) and rings the largest in the gas (E)")
            toggle("Show field lines", $m.look.fieldLines, "Draws the gas's magnetic field lines into it")
        }
    }

    private static let levels: [(String, Prefs)] = [
        ("Smooth", Prefs(pixels: 2, budget: 11, samples: 4, gas: 0)), ("Balanced", Prefs()), ("Sharp", Prefs(pixels: 6, budget: 32, samples: 9, gas: 2))]
    private func gas(_ g: Binding<Int>) -> some View {
        HStack { Text("Cloud detail"); Spacer(); Picker("", selection: g) { Text("Low").tag(0); Text("Medium").tag(1); Text("High").tag(2); Text("Ultra").tag(3) }.pickerStyle(.segmented).labelsHidden().frame(width: 220) }
    }
    @ViewBuilder private var quality: some View {
        head("Preset")
        HStack { ForEach(PanelView.levels, id: \.0) { l in
            Button(l.0) { var p = l.1; p.fly = m.saved.prefs.fly; p.turn = m.saved.prefs.turn; p.aberration = m.saved.prefs.aberration; m.saved.prefs = p }
        } }
        head("Details")
        slider("Resolution", $m.saved.prefs.pixels, 0.5...8, "Most pixels in the picture; beyond that it is scaled up to the window", f("%.1f megapixels"))
        slider("Effort per frame", $m.saved.prefs.budget, 6...60, "More is sharper but less smooth. Below 12 ms it can run at 60 frames per second", f("%.0f ms"))
        slider("Minimum smoothness of the gas", $m.saved.prefs.samples, 3...20, "Fewest samples along each ray", f("%.0f samples"))
        gas($m.saved.prefs.gas)
        HStack { Text("Frame rate limit"); Spacer(); Picker("", selection: $m.saved.prefs.fps) { Text("30").tag(30); Text("60").tag(60) }.pickerStyle(.segmented).labelsHidden().frame(width: 110) }
        head("Controls") { m.saved.prefs.fly = Prefs().fly; m.saved.prefs.turn = Prefs().turn }
        slider("Flying speed", $m.saved.prefs.fly, 1...20, "", f("%.0f"))
        slider("Turning speed", $m.saved.prefs.turn, 0.3...3, "", f("%.1f"))
    }

    @ViewBuilder private var wallpapers: some View {
        Toggle("Show on the desktop", isOn: Binding(get: { m.running }, set: { m.turn($0) })).toggleStyle(.switch).controlSize(.small)
        Button { m.add() } label: { Label("Add this view", systemImage: "plus").frame(maxWidth: .infinity) }
            .controlSize(.large).disabled(!m.flying || m.editing != nil).help("Saves what you see now, with its settings, and puts it on the desktop")
        VStack(spacing: 2) { ForEach($m.saved.wallpapers) { $w in
            let on = m.saved.wallpaper.id == w.id
            HStack(spacing: 9) {
                Button { m.saved.current = w.id } label: { Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundColor(on ? .accentColor : .secondary) }.help("Use this one").accessibilityLabel("Use \(w.name)")
                TextField("Name", text: $w.name).textFieldStyle(.plain).onSubmit { NSApp.keyWindow?.makeFirstResponder(nil) }
                if doomed == w.id {
                    Button("Delete") { doomed = nil; m.delete(w) }.foregroundColor(.red)
                    Button("Keep") { doomed = nil }
                } else {
                    Button { m.edit(w) } label: { Image(systemName: "pencil") }.help("Edit its view and settings").accessibilityLabel("Edit \(w.name)")
                    Button { doomed = w.id } label: { Image(systemName: "trash") }.help("Delete").accessibilityLabel("Delete \(w.name)").disabled(m.saved.wallpapers.count < 2)
                }
            }.buttonStyle(.borderless).padding(.horizontal, 8).padding(.vertical, 6).background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(on ? 0.1 : 0.03)))
        } }
        Button("Bring back the original views") { m.restore() }.buttonStyle(.link)
        head("On the desktop") { m.saved.wall = Saved().wall; m.saved.wallSpeed = Saved().wallSpeed; m.saved.onBattery = false }
        slider("Disc speed", $m.saved.wallSpeed, 0...1, "Next to the speed it has in the app", percent)
        slider("Frame rate", Binding(get: { Double(m.saved.wall.fps) }, set: { m.saved.wall.fps = Int($0.rounded()) }), 5...30, "", f("%.0f per second"))
        slider("Resolution", $m.saved.wall.pixels, 0.5...6, "", f("%.1f megapixels"))
        gas($m.saved.wall.gas)
        Toggle("Keep moving on battery", isOn: $m.saved.onBattery).toggleStyle(.switch).controlSize(.small)
    }
}
