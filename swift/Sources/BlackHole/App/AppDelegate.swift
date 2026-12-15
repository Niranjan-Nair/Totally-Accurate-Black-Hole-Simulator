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
            readout.show(model.readout ? viewerFacts($0, $1, viewport) : $1.mode == .stopped ? [Fact("End of fall", "Press R to return")] : [], hint: model.readout)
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
