// The app's state behind the window: the settings shown and saved, the inspector's tab, files, presets and saved wallpapers.
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import KerrPhysics

extension HoleFile { static let type = UTType(exportedAs: "local.blackhole.file") }

final class AppModel: ObservableObject {
    @Published var saved = Saved.load() { didSet { if saved != oldValue { later() } } }
    @Published var look = Settings() { didSet { if look != look.sane { look = look.sane } else if look != oldValue { lookChanged() } } }

    enum Tab: String, CaseIterable { case hole = "Hole", disc = "Disc", gas = "Gas", camera = "Camera", render = "Render", wallpaper = "Wallpaper" }
    @Published var tab = Tab(rawValue: UserDefaults.standard.string(forKey: "ui.tab") ?? "") ?? .hole {
        didSet {
            UserDefaults.standard.set(tab.rawValue, forKey: "ui.tab")
            checked = 0
        }
    }

    @Published var inspector = UserDefaults.standard.object(forKey: "ui.inspector") as? Bool ?? true { didSet { UserDefaults.standard.set(inspector, forKey: "ui.inspector") } }

    var readout = UserDefaults.standard.object(forKey: "ui.readout") as? Bool ?? true { didSet { UserDefaults.standard.set(readout, forKey: "ui.readout") } }
    @Published private(set) var facts = [Fact]()   // what follows from the settings shown, or how fast they are drawn
    var press: (UInt16) -> Void = { _ in }, focus: () -> Void = {}   // (a key of the camera's; the keyboard back to it)

    let updates = Updates()
    @Published var running = false
    @Published var flying = true   // (not falling)
    @Published private(set) var editing: UUID?
    private let viewport: Viewport

    private var before: (Flight, Settings)?, pending: DispatchWorkItem?

    init(_ v: Viewport) {
        viewport = v
        look = saved.look.sane
        preferences = saved.prefs
        if let view = saved.view { v.flight = view.flight }

        v.show(look)
        updates.changed = { [weak self] in self?.objectWillChange.send() }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(elsewhere(_:)), name: Saved.changed, object: nil, suspensionBehavior: .deliverImmediately)
    }

    private func lookChanged() {
        viewport.show(look)
        if editing == nil { saved.look = look }
    }

    private func later() {
        if preferences != saved.prefs {
            let old = preferences
            preferences = saved.prefs
            if (old.pixels, old.gas) != (preferences.pixels, preferences.gas) { viewport.restart() }
        }

        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flush() }

        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    func flush() {
        if let p = pending {
            p.cancel()
            pending = nil
            saved.save()
        }
    }

    /// Keeps the view for the next launch, with everything else. While a wallpaper is being edited, that is the view from before; a
    /// fall can't be taken up again, so after one the camera starts from the opening view
    func quit() {
        let f = before?.0 ?? viewport.flight

        saved.view = f.mode == .free ? Viewpoint(f) : nil
        flush()
    }

    /// the wallpaper's own menu only ever changes which one is showing
    @objc private func elsewhere(_ n: Notification) {
        guard n.object as? String != "\(getpid())" else { return }

        let c = Saved.load().current
        if c != saved.current { saved.current = c }
    }

    /// A black hole of the menu's, and the view of it
    func load(_ p: Preset) {
        let (l, f) = p.make(look)

        look = l
        viewport.flight = f
    }

    // ── files ──
    private var title = "Black Hole"   // what the last file was called

    func open(_ url: URL) {
        do {
            let f = try HoleFile(url)

            look = f.look
            title = url.deletingPathExtension().lastPathComponent
            if let v = f.view { viewport.flight = v }

            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        } catch { failed("“\(url.lastPathComponent)” couldn't be opened.", error) }
    }

    func askOpen() {
        let p = NSOpenPanel()

        p.allowedContentTypes = [HoleFile.type]
        p.message = "Choose a black hole file."
        if p.runModal() == .OK, let u = p.url { open(u) }

        focus()
    }

    func askExport() {
        let l = look, v = viewport.flight   // (as they are when asked for, not when the name has been typed)
        let p = NSSavePanel()

        p.allowedContentTypes = [HoleFile.type]
        p.canCreateDirectories = true
        p.title = "Export Black Hole"
        p.prompt = "Export"

        p.nameFieldStringValue = saved.wallpapers.first { $0.id == editing }?.name ?? title

        if p.runModal() == .OK, let u = p.url {
            let n = u.deletingPathExtension().lastPathComponent

            do {
                try HoleFile(name: n, look: l, view: v).data().write(to: u, options: .atomic)
                title = n
                NSDocumentController.shared.noteNewRecentDocumentURL(u)
            }
            catch { failed("“\(n)” couldn't be exported.", error) }
        }

        focus()
    }

    private func failed(_ what: String, _ e: Error) {
        let a = NSAlert()

        a.messageText = what
        a.informativeText = e.localizedDescription
        a.runModal()
    }

    // ── wallpapers ──
    func add() {
        var n = 1
        while saved.wallpapers.contains(where: { $0.name == "My View \(n)" }) { n += 1 }

        let w = Wallpaper("My View \(n)", viewport.flight, look)

        saved.wallpapers.append(w)
        saved.current = w.id
    }

    func delete(_ w: Wallpaper) {
        if editing == w.id { stop() }

        saved.wallpapers.removeAll { $0.id == w.id }
        if saved.current == w.id { saved.current = saved.wallpapers.first?.id }
    }

    func edit(_ w: Wallpaper) {
        if before == nil { before = (viewport.flight, look) }

        editing = w.id
        look = w.look
        viewport.show(look, from: w.flight)
    }

    func keep() {
        if let i = saved.wallpapers.firstIndex(where: { $0.id == editing }) {
            let f = viewport.flight

            saved.wallpapers[i].at = f.P
            saved.wallpapers[i].yaw = f.yaw
            saved.wallpapers[i].pitch = f.pitch
            saved.wallpapers[i].look = look
        }

        stop()
    }

    /// back to how the app was before editing
    func stop() {
        guard let (f, l) = before else { return }

        before = nil
        look = l
        editing = nil
        viewport.show(l, from: f)
    }
    func restore() { for w in Wallpaper.builtIn where !saved.wallpapers.contains(where: { $0.name == w.name }) { saved.wallpapers.append(w) } }

    private static var copies: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: "local.blackhole.wallpaper") }

    func turn(_ on: Bool) {
        // (it takes a moment to start or stop)
        flush()
        running = on
        checked = CACurrentMediaTime() + 2

        if !on {
            AppModel.copies.forEach { $0.terminate() }
            return
        }

        let c = NSWorkspace.OpenConfiguration()

        c.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("TABHS Wallpaper.app"), configuration: c)
    }

    private var checked = 0.0, looked = 0.0

    /// every frame: what the panel shows of how things are, twice a second while it is up
    func poll(_ c: Cam) {
        if flying != (viewport.flight.mode == .free) { flying.toggle() }

        var last = saved.lookedForUpdate
        updates.poll(saved.checkUpdates, last: &last)
        if last != saved.lookedForUpdate { saved.lookedForUpdate = last }

        let now = CACurrentMediaTime()
        guard inspector, now - looked > 0.5 || checked == 0 else { return }

        looked = now
        let x = viewport.rates, f: [Fact]

        switch tab {
        case .hole: f = holeFacts(viewport.renderer.disc)
        case .disc: f = flowFacts(viewport.renderer.disc)
        case .camera: f = radioFacts(c, viewport.renderer)
        case .render: f = [Fact("Frame rate", String(format: "%.0f per second", x.fps)), Fact("GPU time", String(format: "%.1f ms a frame", x.gpu)), Fact("Gas simulation", String(format: "%.1f ms a frame", x.gas)), Fact("Drawn at", "\(x.w) × \(x.h)")]
        default: f = []
        }
        if f != facts { facts = f }
        guard now - checked > 1 else { return }

        checked = now
        let r = !AppModel.copies.isEmpty
        if r != running { running = r }
    }
}
