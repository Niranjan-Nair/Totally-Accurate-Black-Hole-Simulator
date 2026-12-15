// The app: its window, with the picture, the toolbar and the inspector.
import AppKit
import MetalKit
import KerrPhysics

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let viewport = Viewport(renderer)
    lazy var model = AppModel(viewport)
    var window: NSWindow!, view: SceneView!, chrome: Chrome!
    private var root: RootView!, readout: Readout!

    func applicationDidFinishLaunching(_ n: Notification) {
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(savedChanged), name: Saved.changed, object: nil, suspensionBehavior: .deliverImmediately)
        FlowGrid.budgetMs = 4   // (GPU ms a frame for the gas)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 820), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Totally Accurate Black Hole Simulator"
        window.center()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = .fullScreenPrimary
        window.contentMinSize = NSSize(width: 760, height: 440)
        view = SceneView(frame: window.contentLayoutRect, device: renderer.dev)
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.preferredFramesPerSecond = preferences.fps
        view.delegate = viewport
        model.press = { [unowned self] in view.tapped.insert($0) }
        model.focus = { [unowned self] in window.makeFirstResponder(view) }
        root = RootView(view, model)
        window.contentView = root
        readout = Readout(in: view)
        chrome = Chrome(model, viewport, window, root)

        // BH_STATS=1: print the frame statistics once a second (to measure the app itself); BH_TURN=1 also keeps the camera turning,
        // so that every frame traces its rays again, as in flight
        let logStats = Env.isSet("BH_STATS"), turning = Env.isSet("BH_TURN")
        var logged = Date()

        viewport.input = { [unowned self] in
            var i = view.input()
            if turning { i.yaw += 0.5 }

            return i
        }

        viewport.onFrame = { [unowned self] in
            readout.show(model.readout ? facts($0, $1) : $1.mode == .stopped ? [Fact("End of fall", "Press R to return")] : [], hint: model.readout)
            if logStats && Date().timeIntervalSince(logged) >= 1 {
                logged = Date()
                print($2)
                fflush(stdout)
            }

            model.poll($0)
            chrome.follow()
        }

        view.onKey = { [unowned self] in chrome.key($0) }
        window.setFrameAutosaveName("Main")
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
    }

    func span(_ t: Double) -> String {
        let units: [(Double, String)] = [(31557600, "year"), (86400, "day"), (3600, "hour"), (60, "min"), (1, "s")]
        let i = units.firstIndex { t >= $0.0 } ?? 4, u = units[i]
        func name(_ n: Double, _ k: Int) -> String { String(format: "%.0f ", n) + units[k].1 + (k < 3 && n != 1 ? "s" : "") }
        if i == 4 { return String(format: t < 10 ? "%.1f s" : "%.0f s", t) }

        let low = units[i + 1], whole = floor(t / u.0), rest = floor((t - whole * u.0) / low.0)
        return rest > 0 && whole < 1000 ? name(whole, i) + " " + name(rest, i + 1) : name(whole, i)
    }

    /// The readout over the picture: where the viewer is and what they would feel there
    func facts(_ c: Cam, _ f: Flight) -> [Fact] {
        let inside = c.dist < renderer.disc.RH
        var s = [Fact("Distance", String(format: "%.2f M  ·  ", c.dist) + BlackHole.span(m: c.dist))]

        if f.mode == .free { s.append(Fact("Speed", length(f.beta) > 0 ? String(format: "%.0f%% of light", 100 * length(f.beta)) : "At rest")) }
        else { s.append(Fact("Motion", f.mode == .stopped ? "End of fall: press R to return" : inside ? "Inside the event horizon" : f.sling ? "Slingshot" : "Free fall")) }
        if c.slow > 0 { s.append(Fact("1 hour here", span(3600 * c.slow) + " far away")) }
        if let g = tide(c, renderer.disc) { s.append(Fact("Tides", sci(g) + " g, head to foot")) }

        if f.mode != .free {   // (an M is that many seconds)
            let m = 4.925e-6 * settings.mass
            s += [Fact("Time on board", span(f.ship * m))] + (c.slow > 0 ? [Fact("Time far away", span(f.home * m))] : [])
        }

        if let a = renderer.apples.last {   // (where it is now, in the chart's time; it is seen where it was when its light left)
            let r = a.radius(at: renderer.appleTime), RH = renderer.disc.RH, torn = a.strain.map { renderer.appleTime >= $0.broke } ?? false
            s.append(Fact("Apple", r.map { $0 > RH ? String(format: "%.1f M", $0) + (torn ? "  ·  torn apart" : "") : "Inside the event horizon" } ?? (a.crossed == nil ? "Gone" : "Inside the event horizon")))
        }
        if viewport.paused { s.append(Fact("Disc", "Paused")) }

        let x = viewport.rates   // (the rate smoothed over ~20 frames; the size the rays are traced at, which follows the time budget)
        s.append(Fact("Frame rate", String(format: "%.0f fps  ·  %d × %d px", x.fps, x.w, x.h)))
        return s
    }
    func application(_ a: NSApplication, open urls: [URL]) { if let u = urls.last { model.open(u) } }   // (from the Finder, the Dock or Open Recent)
    func applicationWillTerminate(_ n: Notification) { model.flush() }

    /// With the wallpaper off, its still on the desktop follows the wallpaper picked here (the wallpaper keeps its own while it runs).
    /// Only over a still of ours: a picture someone chose themselves is left alone
    private let still = DesktopStill(onlyOverOurs: true)

    @objc func savedChanged() {
        if NSRunningApplication.runningApplications(withBundleIdentifier: "local.blackhole.wallpaper").isEmpty { still.soon() }
    }
    func windowDidResignKey(_ n: Notification) { view.releaseAll() }
    func window(_ w: NSWindow, willUseFullScreenPresentationOptions o: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions { [.fullScreen, .autoHideToolbar, .autoHideMenuBar] }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
}
