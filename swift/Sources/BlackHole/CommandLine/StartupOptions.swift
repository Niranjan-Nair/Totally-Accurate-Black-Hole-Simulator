// The options that set up the black hole and the view before anything runs. They start from the defaults, not from the app's saved
// settings: --look '{"spin": 0.5, "edge": 30}' (the names in Settings.swift), --preset NAME, --3c273, --quasar, --gargantua,
// --open FILE, --phi φ, --wall NAME or --wallid ID, and --export FILE.
import Foundation
import KerrPhysics

/// The view that comes with the options, if they name one: a preset's or a file's, or a saved wallpaper's.
struct StartView {
    var preset: Flight?
    var wallpaper: Wallpaper?
    var flight: Flight? { wallpaper?.flight ?? preset }
}

/// Puts the settings the command line asks for into effect, and returns the view they come with
func applyCommandLineSettings() -> StartView {
    var start = StartView()

    if let json = option("--look") {
        guard let new = try? JSONSerialization.jsonObject(with: Data(json.utf8)), let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings())),
              let d = try? JSONSerialization.data(withJSONObject: over(base, new)), let s = try? JSONDecoder().decode(Settings.self, from: d) else { fail("--look wants JSON, with the names in Settings.swift") }
        settings = s.sane
    }

    // --preset NAME: one of the real black holes, as the panel's menu sets it up (over --look)
    if let name = option("--preset") {
        guard let src = Sources.all.first(where: { $0.name == name }) else { fail("--preset: one of \(Sources.all.map(\.name))") }

        let (l, f) = settings.preset(src)

        settings = l
        start.preset = f

        // (to fit them)
        if let v = option("--ne0").flatMap(Double.init) {
            settings.ne0 = v
            settings.simNe0 = v
        }

        if let v = option("--spin").flatMap(Double.init) { settings.spin = v }
        if let v = option("--rhigh").flatMap(Double.init) {
            settings.rHigh = v
            settings.simRHigh = v
        }

        if let v = option("--rlow").flatMap(Double.init) { settings.simRLow = v }
        if let v = option("--beta0").flatMap(Double.init) { settings.beta0 = v }
        if let v = option("--jet").flatMap(Double.init) { settings.jet = v }   // (the jet sheath's strength, over the preset's)
        if arguments.contains("--visible") { settings.hot = false }   // (the preset's hole in visible light, the radio view off)
    }

    if arguments.contains("--3c273") {
        let (l, f) = settings.quasar3C273()

        settings = l
        start.preset = f
    }

    if arguments.contains("--j0529") {
        let (l, f) = settings.quasarJ0529()

        settings = l
        start.preset = f
    }

    if arguments.contains("--quasar") {   // (the panel's template quasar)
        let (l, f) = settings.quasarTemplate()

        settings = l
        start.preset = f
    }

    if arguments.contains("--gargantua") {   // (the panel's Gargantua)
        let (l, f) = settings.gargantua()

        settings = l
        start.preset = f
    }

    // --open FILE: a .blackhole file (HoleFile.swift)
    if let path = option("--open") {
        do {
            let h = try HoleFile(URL(fileURLWithPath: path))

            settings = h.look
            start.preset = h.view ?? start.preset
        } catch {
            fail("\(path): \(error.localizedDescription)")
        }
    }

    // --beam B: the radio view through a telescope's beam B µas wide (a preset's hole, whose distance is known; M for any other)
    if let v = option("--beam").flatMap(Double.init) { settings.beam = v / (radioSource()?.uas ?? 1) }

    if let v = option("--phi").flatMap(Double.init) {   // (the magnetic flux the gas carries, over a preset's)
        settings.flux = v
        settings = settings.sane
    }

    // --wall NAME: one of the saved wallpapers, as it is set up: its view and its look, and the wallpaper's gas detail; --wallid ID:
    // the same, by its id, as names can repeat
    start.wallpaper = option("--wallid").flatMap { i in Saved.load().wallpapers.first { $0.id.uuidString == i } } ?? option("--wall").flatMap { n in Saved.load().wallpapers.first { $0.name == n } }

    if let w = start.wallpaper {
        settings = w.look.sane
        preferences.gas = Saved.load().wall.gas
    }

    return start
}

/// --export FILE: writes a .blackhole file of what the other options set up, and ends the program
func exportIfAsked(_ start: StartView) {
    guard let path = option("--export") else { return }

    let url = URL(fileURLWithPath: path)

    do {
        try HoleFile(name: url.deletingPathExtension().lastPathComponent, look: settings, view: start.flight ?? Flight()).data().write(to: url)
        exit(0)
    } catch {
        fail("\(path): \(error.localizedDescription)")
    }
}
