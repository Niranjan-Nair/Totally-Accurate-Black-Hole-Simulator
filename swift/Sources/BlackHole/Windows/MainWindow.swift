// The app on Windows: its window, with the picture, the buttons and the readout over it, the panel beside it, and its frames.
import Foundation
import GPU
import MetalOnVulkan
import KerrPhysics

/// The window as what the live picture is drawn on
private final class WindowCanvas: Canvas, MTLDrawable {
    var preferredFramesPerSecond = 60
    private(set) var drawn = false   // whether this frame got as far as being shown
    var seen: Bool { true }          // (a frame isn't begun while the window is minimised)
    private var size: (Int, Int, Double) {
        var w: Int32 = 0, h: Int32 = 0, scale = 1.0
        window_size(&w, &h, &scale)
        return (Int(w), Int(h), scale)
    }
    var pixels: (Int, Int) { (size.0, size.1) }
    var points: Double { Double(size.0) / size.2 }

    func begin() { drawn = false }
    func next() -> (MTLRenderPassDescriptor, MTLDrawable)? { window_acquire() ? (MTLRenderPassDescriptor(), self) : nil }

    func present(_ commands: OpaquePointer) {
        window_draw_ui(commands)
        window_present(commands)
        drawn = true
    }
}

private var opened: URL?   // (a file dropped on the window)

final class MainWindow {
    private let viewport = Viewport(renderer), canvas = WindowCanvas()
    private lazy var state = PanelState(viewport)
    private lazy var panel = Panel(state)
    private var camera = Cam(), input = Input(), keysShown = false, pressed = Set<Action>(), readout: [Fact] = []
    private static let width = 336.0   // the panel's, points

    // GLFW's numbers for the keys that aren't letters
    private enum Key { static let space: Int32 = 32, slash: Int32 = 47, escape: Int32 = 256, f11: Int32 = 300 }

    func run() -> Never {
        #if os(Windows)
        let fonts = (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\Fonts\\", font = fonts + "segoeui.ttf", symbols = fonts + "seguisym.ttf"
        #else
        let font = "/System/Library/Fonts/SFNS.ttf", symbols = "/System/Library/Fonts/Apple Symbols.ttf"
        #endif

        guard window_open("Totally Accurate Black Hole Simulator", 1440, 820, font, symbols) else {
            failed("The window couldn't open.", String(cString: gpu_error()))
            exit(1)
        }

        FlowGrid.budgetMs = 4   // (GPU ms a frame for the gas)
        window_set_file_drop { if let p = $0 { opened = URL(fileURLWithPath: String(cString: p)) } }

        // (started by opening a file: its path is the first argument)
        if arguments.count > 1, arguments[1].hasSuffix(".blackhole"), FileManager.default.fileExists(atPath: arguments[1]) { opened = URL(fileURLWithPath: arguments[1]) }

        // BH_STATS=1: print the frame statistics once a second (to measure the app itself); BH_TURN=1 also keeps the camera turning,
        // so that every frame traces its rays again, as in flight. BH_SHOT=file: the whole window as a PNG after BH_FRAMES frames, then out
        let logStats = Env.isSet("BH_STATS"), turning = Env.isSet("BH_TURN"), shot = Env.string("BH_SHOT"), last = Env.int("BH_FRAMES") ?? 200
        var logged = Date(), frames = 0, size = (0, 0), begun = window_time()

        viewport.input = { [unowned self] in
            var i = input
            if turning { i.yaw += 0.5 }

            return i
        }

        viewport.onFrame = { [unowned self] c, f, stats in
            camera = c
            readout = state.shown.readout ? viewerFacts(c, f, viewport) : f.mode == .stopped ? [Fact("End of fall", "Press R to return")] : []
            if logStats && Date().timeIntervalSince(logged) >= 1 {
                logged = Date()
                print(stats)
                fflush(stdout)
            }

            state.poll(c)
        }

        while !window_closing() && !state.leaving {
            RunLoop.main.run(until: Date())   // (what other threads have handed to this one)

            if let u = opened {
                opened = nil
                state.open(u)
            }

            var typed = GpuInput()
            let side = state.shown.inspector ? MainWindow.width : 0

            window_panel(side)
            guard window_begin(&typed) else { continue }

            if canvas.pixels != size {
                if size != (0, 0) { viewport.restart() }

                size = canvas.pixels
            }

            keys(typed)
            interface(side)
            take(typed)

            canvas.begin()
            viewport.draw(on: canvas)
            if !canvas.drawn { window_skip() }

            frames += 1
            if let s = shot, frames == last { window_capture(s) }
            if shot != nil && frames > last { break }

            // in step with the display, or slower if the app asks for fewer frames than it shows
            let until = begun + 1 / Double(canvas.preferredFramesPerSecond) - 0.002
            while window_time() < until && !window_closing() { window_sleep(until - window_time()) }

            begun = window_time()
        }

        state.quit()
        window_close()
        exit(0)
    }

    // ── the keys and the mouse ──
    private func run(_ a: Action) {
        switch a {
        case .pause: viewport.paused.toggle()
        case .apple: if !settings.hot { viewport.dropApple() }
        default: pressed.insert(a)   // (the camera takes these with its own keys)
        }
    }

    private func keys(_ i: GpuInput) {
        let all = withUnsafeBytes(of: i.pressed) { Array($0.bindMemory(to: Int32.self).prefix(Int(i.count))) }
        let control = withUnsafeBytes(of: i.control) { Array($0.bindMemory(to: Bool.self).prefix(Int(i.count))) }

        for (k, ctrl) in zip(all, control) {
            let letter = k >= 65 && k <= 90 ? Character(UnicodeScalar(UInt8(k))) : " "

            if ctrl {
                if letter == "O" { state.askOpen() }
                if letter == "E" { state.askExport() }

                continue
            }

            switch k {
            case Key.space: run(.pause)
            case Key.slash: keysShown.toggle()
            case Key.escape: if keysShown { keysShown = false } else { window_set_full_screen(false) }
            case Key.f11: window_set_full_screen(!window_full_screen())
            default:
                if letter == "I" { state.shown.inspector.toggle() }
                if letter == "H" { state.shown.readout.toggle() }
                if let a = Action.allCases.first(where: { $0.key == String(letter) }) { run(a) }
            }
        }
    }

    /// What the camera is asked to do this frame
    private func take(_ i: GpuInput) {
        func k(_ on: Bool) -> Double { on ? 1 : 0 }

        input = Input(fwd: k(i.w) - k(i.s), side: k(i.d) - k(i.a), yaw: k(i.left) - k(i.right), pitch: k(i.up) - k(i.down), drag: D2(i.dragX, i.dragY) * 0.003,
                      boost: i.shift, fall: pressed.contains(.fall), reset: pressed.contains(.reset), sling: pressed.contains(.sling))
        pressed = []
    }

    // ── what is drawn over and beside the picture ──
    private static let shortcuts: [(String, [(String, String)])] = [
        ("Move", [("W A S D", "Fly"), ("Arrows", "Look around"), ("Drag", "Look around"), ("Shift", "Fly faster")]),
        ("Simulation", Action.allCases.map { ($0.key, $0.label) }),
        ("Window", [("I", "Show or hide the inspector"), ("H", "Show or hide the readout"), ("?", "Show or hide this list"), ("Ctrl+O  E", "Open or export a black hole"), ("F11", "Full screen")])]

    private func interface(_ side: Double) {
        ui_panel_width(side)
        ui_bar_begin()

        for a in Action.allCases {
            let name = a == .pause && viewport.paused ? "Resume Disc" : a.label
            if ui_bar_button(name, "\(a.help) (\(a.key))", a != .apple || !settings.hot) { run(a) }
        }

        if ui_bar_button("Shortcuts", "Every key (?)", true) { keysShown.toggle() }
        if ui_bar_button("Inspector", "Shows or hides the settings (I)", true) { state.shown.inspector.toggle() }

        ui_bar_end()

        if !readout.isEmpty {
            ui_readout_begin()
            for f in readout { ui_readout_row(f.name, f.value) }

            ui_readout_end(state.shown.readout ? "H  hide      ?  shortcuts" : "")
        }

        if keysShown {
            _ = ui_list_begin("Keyboard Shortcuts")

            for (title, rows) in MainWindow.shortcuts {
                ui_list_title(title)
                for r in rows { ui_list_row(r.0, r.1) }
            }

            keysShown = ui_list_end()
        }

        if side > 0 {
            ui_panel_begin()
            panel.show()
            ui_panel_end()
        }
    }
}
