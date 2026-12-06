// The settings panel: opens when the mouse goes to the top right corner.
import SwiftUI
import AppKit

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

    @ViewBuilder private var scene: some View {
        let d = Settings()
        Group {
            head("Black hole") { var l = m.look; l.spin = d.spin; l.charge = d.charge; l.mass = d.mass; l.light = d.light; m.look = l }
            slider("Spin", $m.look.spin, 0...Settings.maxSpin, "0 doesn't rotate; 1 would be the fastest possible", f("%.3f"))
            slider("Electric charge", $m.look.charge, 0...0.99, "Spin and charge share a limit, so raising one can lower the other", f("%.2f"))
            slider("Mass", log($m.look.mass), 6...10, "Heavier black holes have cooler, redder discs") { $0 < 9 ? String(format: "%.3g million Suns", pow(10, $0 - 6)) : String(format: "%.1f billion Suns", pow(10, $0 - 9)) }
            slider("Brightness of the disc", log($m.look.light), -6...0, "Compared with the most it could shine (the Eddington limit). Brighter is hotter and bluer") { String(format: "%.2g%% of the limit", pow(10, $0 + 2)) }
        }
        Group {
            head("Disc") {
                var l = m.look
                l.edge = d.edge; l.height = d.height; l.depth = d.depth; l.contrast = d.contrast; l.grain = d.grain; l.fray = d.fray; l.swell = d.swell; l.ragged = d.ragged; l.shadows = d.shadows; l.speed = d.speed
                m.look = l
            }
            slider("Size", $m.look.edge, 12...30, "Outer edge, in units of the black hole's mass", f("%.0f M"))
            slider("Thickness", $m.look.height, 0.02...0.08, "", f("%.3f"))
            slider("Opacity", $m.look.depth, 1...40, "", f("%.0f"))
            slider("Cloudiness", $m.look.contrast, 0...1.5, "0 is a smooth disc", f("%.2f"))
            slider("Small clouds", $m.look.grain, 0...1, "Small eddies, as opposed to big clumps", percent)
            slider("Fine detail", $m.look.fray, 0...1, "Turbulent eddies finer than the clouds, through all the gas: 100% is as much as real disc turbulence has. Costs GPU time; 0% costs none", percent)
        }
        Group {
            slider("Uneven surface", $m.look.swell, 0...0.5, "", f("%.2f"))
            slider("Ragged edge", $m.look.ragged, 0...2.5, "", f("%.1f M"))
            slider("Shadows", $m.look.shadows, 0...1, "How deep the shadows are that clouds cast on each other", percent)
            slider("Speed", $m.look.speed, 0...60, "Simulated time, M per second", f("%.0f"))
        }
        Group {
            head("Film") { var l = m.look; l.tint = d.tint; l.flare = d.flare; l.grain35 = d.grain35; l.wide = d.wide; m.look = l; m.saved.prefs.aberration = 1 }
            Button { m.sling() } label: { Label("Slingshot around the black hole", systemImage: "arrow.triangle.swap").frame(maxWidth: .infinity) }.help("The manoeuvre from Interstellar, as a real free fall (G)")
            slider("Temperature colours", $m.look.tint, 0...1, "Very hot discs look blue all over. This shows cooler gas as redder. 0 is what your eyes would see", percent)
            slider("Aberration", $m.saved.prefs.aberration, 0...2, "How much your own motion bends, tints and brightens the view. 100% is real", percent)
            slider("Lens streaks", $m.look.flare, 0...3, "", percent)
            slider("Film grain", $m.look.grain35, 0...1, "", percent)
            Toggle("Widescreen bars", isOn: $m.look.wide).toggleStyle(.switch).controlSize(.small)
        }
        Group {
            head("Picture") { var l = m.look; l.exposure = d.exposure; l.glare = d.glare; l.sky = d.sky; l.roll = d.roll; l.fov = d.fov; m.look = l }
            slider("Exposure", log($m.look.exposure), 0...1.8, "") { String(format: "%.1f", pow(10, $0)) }
            slider("Glow", $m.look.glare, 0...0.2, "", f("%.3f"))
            slider("Stars", $m.look.sky, 0...1, "", f("%.2f"))
            slider("Field of view", $m.look.fov, 15...120, "", f("%.0f°"))
            slider("Camera tilt", Binding(get: { m.look.roll * 180 / .pi }, set: { m.look.roll = $0 * .pi / 180 }), -90...90, "", f("%.0f°"))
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
