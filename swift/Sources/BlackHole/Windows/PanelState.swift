// The state behind the window on Windows: the settings shown and saved, the panel's tab, files, and what the panel says of how things are.
// (AppModel on macOS. There is no wallpaper here: what the settings file says of one is kept as it is)
import Foundation
import GPU
import KerrPhysics

/// Says in a message that something failed
func failed(_ what: String, _ why: String) { dialog_message(what, why) }

final class PanelState {
    var saved = Saved.load() { didSet { if saved != oldValue { later() } } }
    var look = Settings() { didSet { if look != look.sane { look = look.sane } else if look != oldValue { lookChanged() } } }

    enum Tab: String, CaseIterable, Codable { case hole = "Hole", disc = "Disc", gas = "Gas", camera = "Camera", render = "Render" }

    /// What of the window itself is kept (ui.json, beside the settings)
    struct Shown: Codable, Equatable { var tab = Tab.hole, inspector = true, readout = true }
    var shown = Shown() {
        didSet {
            guard shown != oldValue else { return }

            looked = 0
            later()
        }
    }

    private(set) var facts: [Fact] = []   // what follows from the settings shown, or how fast they are drawn
    let viewport: Viewport
    let updates = Updates()
    private(set) var leaving = false   // an update's installer has started, and needs the app closed
    private var changed: Double?, looked = 0.0, title = "Black Hole"   // when something last changed that isn't saved yet; what the last file was called
    private static let file = Saved.folder.appendingPathComponent("ui.json")

    init(_ v: Viewport) {
        viewport = v
        if let d = try? Data(contentsOf: PanelState.file), let s = try? JSONDecoder().decode(Shown.self, from: d) { shown = s }

        look = saved.look.sane
        preferences = saved.prefs
        if let view = saved.view { v.flight = view.flight }

        v.show(look)
        updates.quit = { [weak self] in self?.leaving = true }
    }

    private func lookChanged() {
        viewport.show(look)
        saved.look = look
    }

    private func later() {
        if preferences != saved.prefs {
            let old = preferences
            preferences = saved.prefs
            if (old.pixels, old.gas) != (preferences.pixels, preferences.gas) { viewport.restart() }
        }

        changed = CACurrentMediaTime()
    }

    func flush() {
        guard changed != nil else { return }

        changed = nil
        saved.save()
        if let d = try? JSONEncoder().encode(shown) { try? d.write(to: PanelState.file, options: .atomic) }
    }

    /// Keeps the view for the next launch, with everything else. A fall can't be taken up again, so after one the camera starts from the
    /// opening view
    func quit() {
        let f = viewport.flight

        saved.view = f.mode == .free ? Viewpoint(f) : nil
        flush()
    }

    /// A black hole of the menu's, and the view of it
    func load(_ p: Preset) {
        let (l, f) = p.make(look)

        look = l
        viewport.flight = f
    }

    // ── files ──
    func open(_ url: URL) {
        do {
            let f = try HoleFile(url)

            look = f.look
            title = url.deletingPathExtension().lastPathComponent
            if let v = f.view { viewport.flight = v }
        } catch { failed("“\(url.lastPathComponent)” couldn't be opened.", error.localizedDescription) }
    }

    /// A file chosen in one of the system's dialogs
    private func chosen(_ ask: (UnsafeMutablePointer<CChar>, Int) -> Bool) -> URL? {
        var path = [CChar](repeating: 0, count: 8192)
        return ask(&path, path.count) ? URL(fileURLWithPath: String(cString: path)) : nil
    }

    func askOpen() { if let u = chosen({ dialog_open("Open Black Hole", "Black Hole", "blackhole", $0, $1) }) { open(u) } }

    func askExport() {
        let l = look, v = viewport.flight   // (as they are when asked for, not when the name has been typed)
        guard let u = chosen({ dialog_save("Export Black Hole", "Black Hole", "blackhole", title, $0, $1) }) else { return }

        let n = u.deletingPathExtension().lastPathComponent

        do {
            try HoleFile(name: n, look: l, view: v).data().write(to: u, options: .atomic)
            title = n
        } catch { failed("“\(n)” couldn't be exported.", error.localizedDescription) }
    }

    /// Every frame: saves what changed a moment ago, and twice a second brings the panel's facts up to date
    func poll(_ c: Cam) {
        let now = CACurrentMediaTime()

        updates.poll(saved.checkUpdates, last: &saved.lookedForUpdate)
        if let t = changed, now - t > 0.3 { flush() }
        guard shown.inspector, now - looked > 0.5 else { return }

        looked = now
        let x = viewport.rates

        switch shown.tab {
        case .hole: facts = holeFacts(viewport.renderer.disc)
        case .disc: facts = flowFacts(viewport.renderer.disc)
        case .camera: facts = radioFacts(c, viewport.renderer)
        case .render: facts = [Fact("Graphics card", viewport.renderer.dev.name), Fact("Frame rate", String(format: "%.0f per second", x.fps)), Fact("GPU time", String(format: "%.1f ms a frame", x.gpu)),
                               Fact("Gas simulation", String(format: "%.1f ms a frame", x.gas)), Fact("Drawn at", "\(x.w) × \(x.h)")]
        case .gas: facts = []
        }
    }
}
