// The inspector: every setting, in six parts, beside the picture.
import SwiftUI
import AppKit
import KerrPhysics

final class Control: ObservableObject {
    @Published var saved = Saved.load() { didSet { if saved != oldValue { later() } } }
    @Published var look = Settings() { didSet { if look != look.sane { look = look.sane } else if look != oldValue { lookChanged() } } }
    enum Tab: String, CaseIterable { case hole = "Hole", disc = "Disc", gas = "Gas", camera = "Camera", render = "Render", wallpaper = "Wallpaper" }
    @Published var tab = Tab(rawValue: UserDefaults.standard.string(forKey: "ui.tab") ?? "") ?? .hole { didSet { UserDefaults.standard.set(tab.rawValue, forKey: "ui.tab"); checked = 0 } }
    @Published var inspector = UserDefaults.standard.object(forKey: "ui.inspector") as? Bool ?? true { didSet { UserDefaults.standard.set(inspector, forKey: "ui.inspector") } }
    var readout = UserDefaults.standard.object(forKey: "ui.readout") as? Bool ?? true { didSet { UserDefaults.standard.set(readout, forKey: "ui.readout") } }
    @Published private(set) var facts = [Fact]()   // what follows from the settings shown, or how fast they are drawn
    var press: (UInt16) -> Void = { _ in }, focus: () -> Void = {}   // (a key of the camera's; the keyboard back to it)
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

    struct Preset { let name: String, help: String, run: (Control) -> Void }
    static let presets: [(title: String, items: [Preset])] = [
        ("As Measured", Sources.all.map { src in Preset(name: src.name, help: src.blurb) { $0.preset(src) } }
            + [Preset(name: "3C 273", help: "The first quasar found: 2.6×10⁸ Suns (GRAVITY 2018), fed as its measured light requires, seen 12° from its axis") { $0.quasar3C273() }]),
        ("Models", [Preset(name: "Template Quasar", help: "A 10⁹-Sun hole spinning at 0.9, fed 5 Suns a year, gas out to 1000 M, with magnetic flux: its jets and its disc") { $0.quasar() },
                    Preset(name: "Gargantua (Interstellar)", help: "A real black hole with Gargantua's parameters: 10⁸ Suns, spinning near the limit, an anemic thin disc, 4500 K at its hottest, with the Doppler and gravitational shifts the film left out") { $0.gargantua() }])]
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

    // ── files ──
    private var title = "Black Hole"   // what the last file was called
    func open(_ url: URL) {
        do {
            let f = try HoleFile(url)
            look = f.look; title = url.deletingPathExtension().lastPathComponent
            if let v = f.view { viewport.flight = v }
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        } catch { failed("“\(url.lastPathComponent)” couldn't be opened.", error) }
    }
    func askOpen() {
        let p = NSOpenPanel(); p.allowedContentTypes = [HoleFile.type]; p.message = "Choose a black hole file."
        if p.runModal() == .OK, let u = p.url { open(u) }
        focus()
    }
    func askExport() {
        let l = look, v = viewport.flight   // (as they are when asked for, not when the name has been typed)
        let p = NSSavePanel(); p.allowedContentTypes = [HoleFile.type]; p.canCreateDirectories = true; p.title = "Export Black Hole"; p.prompt = "Export"
        p.nameFieldStringValue = saved.wallpapers.first { $0.id == editing }?.name ?? title
        if p.runModal() == .OK, let u = p.url {
            let n = u.deletingPathExtension().lastPathComponent
            do { try HoleFile(name: n, look: l, view: v).data().write(to: u, options: .atomic); title = n; NSDocumentController.shared.noteNewRecentDocumentURL(u) }
            catch { failed("“\(n)” couldn't be exported.", error) }
        }
        focus()
    }
    private func failed(_ what: String, _ e: Error) { let a = NSAlert(); a.messageText = what; a.informativeText = e.localizedDescription; a.runModal() }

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
    private var checked = 0.0, looked = 0.0
    /// every frame: what the panel shows of how things are, twice a second while it is up
    func poll(_ c: Cam) {
        if flying != (viewport.flight.mode == .free) { flying.toggle() }
        let now = CACurrentMediaTime()
        guard inspector, now - looked > 0.5 || checked == 0 else { return }
        looked = now
        let x = viewport.rates, f: [Fact]
        switch tab {
        case .hole: f = holeFacts(viewport.r.disc)
        case .disc: f = flowFacts(viewport.r.disc)
        case .camera: f = radioFacts(c, viewport.r)
        case .render: f = [Fact("Frame rate", String(format: "%.0f per second", x.fps)), Fact("GPU time", String(format: "%.1f ms a frame", x.gpu)), Fact("Gas simulation", String(format: "%.1f ms a frame", x.gas)), Fact("Drawn at", "\(x.w) × \(x.h)")]
        default: f = []
        }
        if f != facts { facts = f }
        guard now - checked > 1 else { return }
        checked = now
        let r = !Control.copies.isEmpty; if r != running { running = r }
    }
}

/// One setting: its name, a slider, and its value, which can be typed over
struct ParamRow: View {
    let name: String, help: String
    @Binding var value: Double
    let range: ClosedRange<Double>, usual: Double
    var log = false, scale = 1.0   // (a slider in powers of ten; what the value shown is, next to the one kept)
    let show: (Double) -> String, done: () -> Void
    @State private var editing = false
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(name).lineLimit(1).minimumScaleFactor(0.85).frame(width: 116, alignment: .leading).contentShape(Rectangle()).onTapGesture(count: 2) { value = usual }
            Slider(value: Binding(get: { let v = min(max(value, range.lowerBound), range.upperBound); return log ? log10(v) : v }, set: { value = log ? pow(10, $0) : $0 }),
                   in: log ? log10(range.lowerBound)...log10(range.upperBound) : range).controlSize(.small).labelsHidden().accessibilityLabel(name).accessibilityValue(show(value))
            if editing {
                TextField("", text: $text).textFieldStyle(.roundedBorder).controlSize(.small).multilineTextAlignment(.trailing).frame(width: 82).focused($typing)
                    .onSubmit { finish(true); done() }.onExitCommand { finish(false); done() }
                    .onChange(of: typing) { if !typing { finish(true) } }
                    .onAppear { DispatchQueue.main.async { typing = true } }
            } else {
                Button { text = String(format: "%.4g", value * scale); editing = true } label: {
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
            value = min(max(x / scale, range.lowerBound), range.upperBound)
        }
    }
}

struct PanelView: View {
    @ObservedObject var m: Control
    @State private var doomed: UUID?
    private let d = Settings()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) { ForEach(Control.Tab.allCases, id: \.self) { tabButton($0) } }.padding(.horizontal, 8).padding(.vertical, 8)
            if let w = m.saved.wallpapers.first(where: { $0.id == m.editing }) {
                HStack {
                    Text("Editing “\(w.name)”").lineLimit(1); Spacer()
                    Button("Cancel") { m.stop() }
                    Button("Save") { m.keep() }.buttonStyle(.borderedProminent).disabled(!m.flying)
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
    private static let symbols: [Control.Tab: String] = [.hole: "circle.circle.fill", .disc: "hurricane", .gas: "wind", .camera: "camera", .render: "gauge.with.dots.needle.67percent", .wallpaper: "desktopcomputer"]
    private func tabButton(_ t: Control.Tab) -> some View {
        let on = m.tab == t
        return Button { m.tab = t } label: {
            VStack(spacing: 3) {
                Image(systemName: PanelView.symbols[t]!).font(.system(size: 15)).frame(height: 18)
                Text(t.rawValue).font(.system(size: 10, weight: on ? .medium : .regular)).lineLimit(1).fixedSize()
            }.foregroundColor(on ? .accentColor : .secondary).frame(maxWidth: .infinity).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(on ? 0.09 : 0))).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    /// A titled group; Reset shows once something in it has been changed
    private func group<C: View>(_ title: String, changed: Bool = false, reset: @escaping () -> Void = {}, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold)).accessibilityAddTraits(.isHeader); Spacer()
                if changed { Button("Reset", action: reset).buttonStyle(.link).font(.system(size: 11)).accessibilityLabel("Reset \(title)") }
            }.frame(height: 16)
            content()
        }
    }
    private func group<C: View>(_ title: String, _ reset: (inout Settings, Settings) -> Void, @ViewBuilder _ content: () -> C) -> some View {
        var l = m.look; reset(&l, d); let to = l
        return group(title, changed: to != m.look, reset: { m.look = to }, content)
    }
    private func row(_ name: String, _ k: WritableKeyPath<Settings, Double>, _ range: ClosedRange<Double>, log: Bool = false, scale: Double = 1, _ help: String, _ show: @escaping (Double) -> String) -> some View {
        ParamRow(name: name, help: help, value: Binding(get: { m.look[keyPath: k] }, set: { m.look[keyPath: k] = $0 }), range: range, usual: d[keyPath: k], log: log, scale: scale, show: show, done: m.focus)
    }
    private func pref(_ name: String, _ on: WritableKeyPath<Saved, Prefs>, _ k: WritableKeyPath<Prefs, Double>, _ range: ClosedRange<Double>, scale: Double = 1, _ help: String, _ show: @escaping (Double) -> String) -> some View {
        let p = on.appending(path: k)
        return ParamRow(name: name, help: help, value: Binding(get: { m.saved[keyPath: p] }, set: { m.saved[keyPath: p] = $0 }), range: range, usual: Saved()[keyPath: p], scale: scale, show: show, done: m.focus)
    }
    private func toggle(_ name: String, _ v: Binding<Bool>, _ help: String) -> some View {
        HStack { Text(name); Spacer(); Toggle(name, isOn: v).toggleStyle(.switch).controlSize(.mini).labelsHidden() }.frame(height: 22).help(help)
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
                HStack(alignment: .firstTextBaseline) { Text(m.facts[i].name).foregroundColor(.secondary); Spacer(minLength: 8); Text(m.facts[i].value).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled) }
            } }
        }
    }
    private func note(_ s: String) -> some View { Text(s).font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func f(_ s: String) -> (Double) -> String { { String(format: s, $0) } }
    private func percent(_ x: Double) -> String { String(format: "%.0f%%", x * 100) }

    // ── the hole ──
    @ViewBuilder private var hole: some View {
        Menu("Load a Black Hole") {
            ForEach(Control.presets.indices, id: \.self) { g in
                Section(Control.presets[g].title) { ForEach(Control.presets[g].items, id: \.name) { p in Button(p.name) { p.run(m) }.help(p.help) } }
            }
        }.help("Real ones, with their measured mass, spin, tilt and feeding (M87* and Sgr A*: as the EHT saw them), template quasars, and Interstellar's Gargantua")
        HStack(spacing: 8) {
            Button { m.askOpen() } label: { Label("Open…", systemImage: "folder").frame(maxWidth: .infinity) }.help("Loads a black hole from a file (⌘O)")
            Button { m.askExport() } label: { Label("Export…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }.help("Saves this one, its disc and the view of it to a small file (⌘E)")
        }.padding(.top, -10)
        group("Properties", { $0.spin = $1.spin; $0.charge = $1.charge; $0.mass = $1.mass }) {
            row("Mass", \.mass, 1e6...1e10, log: true, "In Suns. Heavier black holes have cooler, redder discs") { sci($0, 2) + " M☉" }
            row("Spin", \.spin, -Settings.maxSpin...Settings.maxSpin, "0 doesn't rotate; ±1 would be the fastest possible. Negative: the hole turns against the disc", f("%.3f"))
            row("Electric charge", \.charge, 0...0.99, "Spin and charge share a limit, so raising one can lower the other. Real black holes are neutral", f("%.2f"))
        }
        facts("Derived Values")
    }

    // ── what surrounds it ──
    private var thin: Bool { m.look.supply > 0 && Accretion.state(supply: cfg.supply, mSun: cfg.mass, a: cfg.spin, q: cfg.charge, j: cfg.torque, rOut: cfg.edge).thinDisc }
    @ViewBuilder private var disc: some View {
        let fed = m.look.supply > 0, hot = m.look.hot
        group("Accretion", { $0.supply = $1.supply; $0.flux = $1.flux; $0.light = $1.light }) {
            choice("Driven by", Binding(get: { fed }, set: { m.look.supply = $0 ? 1 : 0 }), [(hot ? "Density" : "Brightness", false), ("Gas supply", true)], "Set the brightness by hand; or how much gas reaches the hole, and the physics of accretion decides how bright it is and what kind of flow forms")
            if fed {
                row("Gas supply", \.supply, 1e-9...100, log: true, "Mass reaching the hole, in Suns a year. Accretion physics sets the rest: brightness, temperature, thin disc or hot flow") { sci($0, 2) + " M☉/yr" }
                row("Magnetic flux", \.flux, 0...50, "Field the infalling gas carries, as φ = Φ/√(Ṁ r_g² c). A thick, hot flow brings all of it onto the hole, a thin disc only about H/R of it (Lubow, Papaloizou & Pringle 1994); with spin, what reaches the hole powers jets (Blandford–Znajek), up to 47, all a hole can hold") { $0 < 0.5 ? "None" : String(format: "φ = %.0f", $0) }
            } else if !hot {
                row("Brightness", \.light, 1e-6...1, log: true, scale: 100, "Percent of the most it could shine (the Eddington limit). Brighter is hotter and bluer") { sci($0 * 100, 2) + "%" }
            }
        }
        if hot {
            group("Hot Flow", { if !fed { $0.ne0 = $1.ne0 }; $0.beta0 = $1.beta0; $0.rHigh = $1.rHigh; $0.jet = $1.jet }) {
                if !fed { row("Electron density", \.ne0, 1e4...1e8, log: true, "Electrons per cm³ at r = 1 M") { sci($0, 2) + " /cm³" } }
                row("Plasma β", \.beta0, 0.1...100, log: true, "Gas pressure over field pressure at the midplane", f("%.2g"))
                row("Electron cooling", \.rHigh, 1...160, "Ion over electron temperature where the field is weak (R_high)", f("%.0f"))
                row("Jet", \.jet, 0...3, scale: 100, "Next to the power the hole's spin can give it", percent)
            }
            group("Hotspot", { $0.spot = $1.spot; $0.spotR = $1.spotR }) {
                row("Strength", \.spot, 0...3, "A flare orbiting the hole, next to its surroundings", f("%.1f"))
                row("Orbit", \.spotR, 3...20, "Radius of the flare's orbit", f("%.1f M"))
            }
            note("The radio view shows a hot, thick flow in place of the thin disc. To go back, choose Visible in Camera.")
        } else {
            group("Shape", { $0.edge = $1.edge; if !fed { $0.height = $1.height; $0.profile = $1.profile }; if !thin { $0.depth = $1.depth }; $0.swell = $1.swell; $0.ragged = $1.ragged }) {
                row("Outer edge", \.edge, 12...1000, log: true, "In units of the black hole's mass. Real discs go on for hundreds to thousands; the gas flow is simulated out to 60", f("%.0f M"))
                if !fed { row("Thickness", \.height, 0.005...0.3, log: true, "Scale height over radius. Thin discs: about 0.01–0.05 (Shakura & Sunyaev 1973); slim discs, fed near or past Eddington’s rate, up to ~0.3 (Abramowicz et al. 1988)", f("%.3f")) }
                if !thin { row("Optical depth", \.depth, 1...40, "Opacity through the disc, top to bottom: how much of what lies behind its thinner clouds shows through. Real discs fed this fast are far past 40, which looks the same", f("%.0f")) }
                row("Uneven surface", \.swell, 0...0.5, "How much the disc's thickness varies from place to place", f("%.2f"))
                row("Ragged edge", \.ragged, 0...2.5, "How far the outer edge wanders in and out", f("%.1f M"))
            }
            group("Clouds", { $0.contrast = $1.contrast; $0.grain = $1.grain; $0.fray = $1.fray; if !fed { $0.shadows = $1.shadows } }) {
                row("Contrast", \.contrast, 0...1.5, "How much denser clouds are than the gaps between them. 0 is a smooth disc", f("%.2f"))
                row("Small clouds", \.grain, 0...1, scale: 100, "The share in small clouds, as opposed to big clumps", percent)
                row("Fine turbulence", \.fray, 0...1, scale: 100, "Turbulence finer than the clouds, through all the gas: 100% is as much as real disc turbulence has. Costs GPU time; 0% costs none", percent)
                if !fed { row("Shadows", \.shadows, 0...1, scale: 100, "How deep the shadows are that clouds cast on each other", percent) }
            }
            group("Light", { $0.torque = $1.torque; $0.returning = $1.returning; $0.fcol = $1.fcol }) {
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
        group("Flow", { $0.flow = $1.flow; $0.stir = $1.stir; $0.alpha = $1.alpha; $0.plunge = $1.plunge }) {
            row("Effect on clouds", \.flow, 0...1.5, scale: 100, "How much the fluid simulation's spiral waves and streams shape the clouds: 0 is none", percent)
            row("Stirring", \.stir, 0...3, "Stands in for the magnetic turbulence that drives the disc's flow", f("%.2f"))
            row("Viscosity α", \.alpha, 0.01...0.3, "Shakura–Sunyaev α: how fast the gas loses its spin and falls in. With a magnetic field, its own stress does part of this", f("%.2f"))
            toggle("Simulate the plunge", $m.look.plunge, "Also simulate the gas falling in from the innermost stable orbit. Its fast fall makes the gas simulation about 2.5× slower")
        }
        group("Magnetic Field", { $0.magnet = $1.magnet; $0.resist = $1.resist; $0.fieldLines = $1.fieldLines }) {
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
        group("Observe In", { $0.band = $1.band; $0.nu = $1.nu; $0.tbRef = $1.tbRef; $0.pol = $1.pol; $0.pitch = $1.pitch }) {
            choice("", $m.look.hot, [("Visible", false), ("Radio", true)], "Radio: a thick, faint, two-temperature flow seen at 230 GHz, as the Event Horizon Telescope sees M87* and Sgr A*")
            if hot {
                row("Frequency", \.nu, 1e10...1e12, log: true, scale: 1e-9, "The frequency observed; the EHT's is 230 GHz") { String(format: "%.0f GHz", $0 / 1e9) }
                row("White point", \.tbRef, 1e9...1e12, log: true, "Brightness temperature shown as white") { sci($0, 2) + " K" }
                toggle("Polarisation", $m.look.pol, "Ticks along the light's electric field, as long as the light is polarised")
                if m.look.pol { row("Field pitch", \.pitch, 0...90, "How tightly the magnetic field winds, from the toroidal", f("%.0f°")) }
            } else {
                row("Frequency", \.band, 0.01...100, log: true, "The frequency the camera sees, next to visible light's: ×1 is the eye") { String(format: "×%.3g", $0) }
            }
        }
        if !m.facts.isEmpty { facts("Measured") }
        group("Lens", { $0.fov = $1.fov; $0.roll = $1.roll }) {
            row("Field of view", \.fov, (hot ? 0.5 : 15)...120, "Degrees across", f(m.look.fov < 10 ? "%.1f°" : "%.0f°"))
            row("Roll", \.roll, -Double.pi / 2...Double.pi / 2, scale: 180 / .pi, "Tilts the camera sideways") { String(format: "%.0f°", $0 * 180 / .pi) }
        }
        let p = m.saved.prefs, q = Prefs()
        group("Movement", changed: p.fly != q.fly || p.turn != q.turn || p.aberration != q.aberration, reset: { m.saved.prefs.fly = q.fly; m.saved.prefs.turn = q.turn; m.saved.prefs.aberration = q.aberration }) {
            pref("Flying speed", \.prefs, \.fly, 1...20, "How fast W A S D fly. Shift flies faster still", f("%.0f"))
            pref("Turning speed", \.prefs, \.turn, 0.3...3, "How fast the arrow keys turn the camera", f("%.1f"))
            pref("Aberration", \.prefs, \.aberration, 0...2, scale: 100, "How much your own motion bends, tints and brightens the view. 100% is real", percent)
        }
        group("Image", { $0.exposure = $1.exposure; $0.sky = $1.sky; $0.tint = $1.tint }) {
            row("Exposure", \.exposure, 1...63, log: true, "How bright the picture is made", f("%.1f"))
            row("Star brightness", \.sky, 0...1, scale: 100, "Brightness of the sky behind", percent)
            row("Exaggerate colour", \.tint, 0...1, scale: 100, "Very hot discs look blue all over. This shows cooler gas as redder. 0% is what your eyes would see", percent)
        }
        group("Effects", { $0.glare = $1.glare; $0.flare = $1.flare; $0.grain35 = $1.grain35; $0.wide = $1.wide }) {
            row("Glow", \.glare, 0...0.2, scale: 100, "Share of the light scattered into a halo, as in an eye or a lens") { String(format: "%.1f%%", $0 * 100) }
            row("Lens streaks", \.flare, 0...3, scale: 100, "Bright light smeared sideways, as widescreen lenses do", percent)
            row("Film grain", \.grain35, 0...1, scale: 100, "", percent)
            toggle("Widescreen bars", $m.look.wide, "Black bars above and below, as a film has")
        }
    }

    // ── how hard to work ──
    private static let levels: [(String, Prefs)] = [
        ("Fast", Prefs(pixels: 2, budget: 11, samples: 4, gas: 0)), ("Balanced", Prefs()), ("Best", Prefs(pixels: 6, budget: 32, samples: 9, gas: 2))]
    private var level: Binding<Int> {   // (−1: set by hand)
        func like(_ p: Prefs) -> [Double] { [p.pixels, p.budget, p.samples, Double(p.gas)] }
        return Binding(get: { PanelView.levels.firstIndex { like($0.1) == like(m.saved.prefs) } ?? -1 }, set: {
            guard PanelView.levels.indices.contains($0) else { return }
            let l = PanelView.levels[$0].1; var p = m.saved.prefs
            p.pixels = l.pixels; p.budget = l.budget; p.samples = l.samples; p.gas = l.gas; m.saved.prefs = p
        })
    }
    private static let detail = [("Low", 0), ("Med", 1), ("High", 2), ("Ultra", 3)]
    @ViewBuilder private var render: some View {
        group("Quality") {
            choice("", level, PanelView.levels.indices.map { (PanelView.levels[$0].0, $0) }, "Sets everything under Detail at once")
            if level.wrappedValue < 0 { note("Custom: set by hand below.") }
        }
        group("Detail") {
            pref("Resolution limit", \.prefs, \.pixels, 0.5...8, "Most megapixels in the picture; beyond that it is scaled up to the window", f("%.1f MP"))
            pref("GPU time a frame", \.prefs, \.budget, 6...60, "More is sharper but less smooth. Below 12 ms it can run at 60 frames per second", f("%.0f ms"))
            pref("Samples a ray", \.prefs, \.samples, 3...20, "The fewest samples of the gas along each ray. More is smoother", f("%.0f"))
            choice("Cloud detail", $m.saved.prefs.gas, PanelView.detail, "How finely the gas is mapped")
        }
        group("Display") { choice("Frame rate limit", $m.saved.prefs.fps, [("30", 30), ("60", 60)], "Frames per second") }
        facts("Performance")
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
                        Button("Delete") { doomed = nil; m.delete(w) }.foregroundColor(.red)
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
        group("Playback", changed: m.saved.wall != s.wall || m.saved.wallSpeed != s.wallSpeed || m.saved.onBattery != s.onBattery, reset: { m.saved.wall = s.wall; m.saved.wallSpeed = s.wallSpeed; m.saved.onBattery = s.onBattery }) {
            ParamRow(name: "Disc speed", help: "Next to the speed it has in the app", value: $m.saved.wallSpeed, range: 0...1, usual: s.wallSpeed, scale: 100, show: percent, done: m.focus)
            ParamRow(name: "Frame rate", help: "Frames per second. Fewer use less power", value: Binding(get: { Double(m.saved.wall.fps) }, set: { m.saved.wall.fps = Int($0.rounded()) }), range: 5...30, usual: Double(s.wall.fps), show: f("%.0f fps"), done: m.focus)
            pref("Resolution limit", \.wall, \.pixels, 0.5...6, "Most megapixels in the picture", f("%.1f MP"))
            choice("Cloud detail", $m.saved.wall.gas, PanelView.detail, "How finely the gas is mapped")
            toggle("Run on battery", $m.saved.onBattery, "Off: it holds still while the Mac is on battery")
        }
    }
}
