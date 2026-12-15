// Where the program starts. The command line can set up the black hole (StartupOptions.swift), ask for a report (Reports.swift) or
// for a still picture (Still.swift); with none of those it runs the app, or the wallpaper if it was started as that.
import AppKit

let start = applyCommandLineSettings()
exportIfAsked(start)
let isWallpaper = Bundle.main.bundleIdentifier == "local.blackhole.wallpaper" && option("--render") == nil

if isWallpaper {
    let saved = Saved.load()

    settings = saved.wallpaper.look.sane
    preferences = saved.wall
}

runReportIfAsked()

let renderer: Renderer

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
