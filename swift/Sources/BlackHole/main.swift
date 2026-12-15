// Where the program starts. The command line can set up the black hole (StartupOptions.swift), ask for a report (Reports.swift) or
// for a still picture (Still.swift); with none of those it runs the app, or (macOS) the wallpaper if it was started as that.
#if VULKAN
import GPU
#else
import AppKit
#endif

#if VULKAN
console_attach()   // (a program with a window has no terminal of its own to print to)
let isWallpaper = false
#else
let isWallpaper = Bundle.main.bundleIdentifier == "local.blackhole.wallpaper" && option("--render") == nil
#endif

let start = applyCommandLineSettings()
exportIfAsked(start)

if isWallpaper {
    let saved = Saved.load()

    settings = saved.wallpaper.look.sane
    preferences = saved.wall
}

runReportIfAsked()

let renderer: Renderer

#if VULKAN
do { renderer = try Renderer(shaders: resource("Vulkan")) }
catch {
    failed("The renderer couldn't start.", error.localizedDescription)
    exit(1)
}

if let path = option("--render") { Still(path: path, start: start).run() }

MainWindow().run()
#else
do { renderer = try Renderer(shaders: resource("Shaders")) } catch { fail("Could not start the renderer: \(error)") }
if let path = option("--render") { Still(path: path, start: start).run() }

let app = NSApplication.shared

if isWallpaper {
    let wallpaper = WallpaperApp()

    app.setActivationPolicy(.accessory)
    app.delegate = wallpaper
    withExtendedLifetime(wallpaper) { app.run() }
    exit(0)
}

let delegate = AppDelegate()

app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
#endif
