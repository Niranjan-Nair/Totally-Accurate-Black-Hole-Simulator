// The wallpaper: the same picture, in a window behind the desktop icons, with a menu in the menu bar.
import AppKit
import MetalKit
import IOKit.ps

// ── the wallpaper: the same view in a window behind the desktop icons ──
final class WallpaperApp: NSObject, NSApplicationDelegate {
    let viewport = Viewport(renderer, wallpaper: true)
    var window: NSWindow!, view: MTKView!, item: NSStatusItem!

    func applicationDidFinishLaunching(_ n: Notification) {
        // (made at full size: what is drawn in a window that started out empty never reaches the screen)
        let frame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        view = MTKView(frame: NSRect(origin: .zero, size: frame.size), device: renderer.dev)
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.preferredFramesPerSecond = preferences.fps
        view.delegate = viewport
        window.contentView = view
        (view.layer as? CAMetalLayer)?.maximumDrawableCount = 2   // (at a dozen frames a second, two are plenty)
        fit()
        window.orderFront(nil)
        NotificationCenter.default.addObserver(self, selector: #selector(fit), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(shown), name: NSWindow.didChangeOcclusionStateNotification, object: window)

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "circle.circle.fill", accessibilityDescription: "Black Hole Wallpaper")
        item.menu = NSMenu()
        reload()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(reload), name: Saved.changed, object: nil, suspensionBehavior: .deliverImmediately)
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [unowned self] _ in rest() }
        NSApp.deactivate()   // leave the keyboard with whatever was in use
        malloc_zone_pressure_relief(nil, 0)   // give back what working out the turbulence took: freed, but otherwise kept on hand
    }

    @objc func shown() {
        if window.occlusionState.contains(.visible) {
            viewport.refresh()
            go()
        }
    }

    /// Paused by hand: the picture stays as it is, and the memory behind it is given back until it carries on
    private var stopped = false

    @objc func pause() {
        stopped.toggle()

        if stopped {
            view.isPaused = true
            viewport.release()
            malloc_zone_pressure_relief(nil, 0)
        } else {
            viewport.refresh()
            go()
        }

        reload()
    }
    private func go() { if !stopped { view.isPaused = false } }

    @objc func pick(_ m: NSMenuItem) {
        var s = Saved.load()

        s.current = m.representedObject as? UUID
        s.save()
        reload()
    }

    /// takes over whatever the settings file says now
    @objc func reload() {
        let s = Saved.load(), w = s.wallpaper, menu = item.menu!
        menu.removeAllItems()

        for v in s.wallpapers {
            let m = menu.addItem(withTitle: v.name, action: #selector(pick(_:)), keyEquivalent: "")

            m.target = self
            m.representedObject = v.id
            m.state = v.id == w.id ? .on : .off
        }

        menu.addItem(.separator())
        menu.addItem(withTitle: stopped ? "Resume" : "Pause", action: #selector(pause), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Turn Off Black Hole Wallpaper", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        viewport.pace = s.wallSpeed
        onBattery = s.onBattery

        // (a new name is no reason to draw it again)
        var new = w
        new.name = ""

        if preferences != s.wall {
            preferences = s.wall
            viewport.restart()
            go()
        }

        if new != current {
            current = new
            viewport.show(w.look, from: w.flight)
            go()
        }

        stillSoon()
    }

    private let still = DesktopStill()
    private func stillSoon() { still.soon() }
    private var current: Wallpaper?, onBattery = false

    @objc func fit() {
        if let s = NSScreen.screens.first {
            window.setFrame(s.frame, display: true)
            go()
        }
        if item != nil { stillSoon() }
    }

    /// Holds still on battery, and while the app itself is in use and needs the GPU.
    private var ticks = 0

    func rest() {
        // give back what has been freed since (starting up, a new view or look): kept on hand otherwise, it can be hundreds of MB.
        // (Every half minute: when there is nothing to give back, it costs next to nothing.)
        ticks += 1
        if ticks % 30 == 0 { malloc_zone_pressure_relief(nil, 0) }

        let source = IOPSGetProvidingPowerSourceType(IOPSCopyPowerSourcesInfo().takeRetainedValue()).takeUnretainedValue() as String
        let busy = NSRunningApplication.runningApplications(withBundleIdentifier: "local.blackhole").contains { $0.isActive }
        if stopped { return }

        let hold = (source == kIOPMBatteryPowerKey && !onBattery || busy) && viewport.ready   // (never before there is a finished picture to hold)
        if view.isPaused != hold { view.isPaused = hold }
    }
}
