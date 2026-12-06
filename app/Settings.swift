// Everything you can change while the app runs, and where it is kept. Both apps read and write the same file.
import Foundation

/// What the black hole, its disc and the picture are like. Every wallpaper has its own.
struct Settings: Codable, Equatable {
    // the black hole
    // The defaults look a little like Gargantua in Interstellar (James, von Tunzelmann, Franklin & Thorne 2015): a thin, smooth, warm
    // disc seen nearly edge on. Unlike the film's, it keeps the physics the film left out, so the side coming towards you is brighter.
    var spin = 0.6                // a/M (the film's pictures used 0.6, so the shadow stays round)
    var charge = 0.0              // Q/M; spin² + charge² < 1 (real black holes are neutral: plasma shorts out any charge)
    var mass = 1e8                // M☉ (Gargantua: 100 million Suns)
    var light = 2.5e-6            // luminosity / Eddington (with the mass, this sets the disc's temperature: here a warm golden white)
    // the disc
    var edge = 30.0               // outer edge, M (the most the model allows)
    var height = 0.02             // scale height / radius of the gas (as thin as the model allows)
    var depth = 10.0              // mean optical depth, top to bottom (opaque, as the film's disc looks)
    var contrast = 0.35           // spread of ln(density) (0 = smooth disc; this is smooth, with streaks)
    var grain = 0.7               // how much of that is in small eddies rather than big clumps
    var fray = 1.0                // the turbulence finer than the gas map: 1 = as much as MHD turbulence has (21% of ln ρ's variance), 0 = none
    var swell = 0.05              // spread of ln(thickness)
    var ragged = 0.6              // how far the outer edge wanders in and out, M
    var speed = 12.0              // simulated time, M per second
    var shadows = 0.6             // how deep the shadows are that clouds cast in the corona's light, 0–1
    // the picture
    var tint = 0.0                // colours stretched to tell temperatures apart, where they would all look blue (0 = as the eye would see it)
    var flare = 0.7               // bright light smeared sideways, as widescreen lenses do
    var grain35 = 0.25            // film grain
    var wide = false              // widescreen bars
    var exposure = 6.0
    var glare = 0.05              // fraction of the light scattered into the halo
    var sky = 0.2                 // background exposure
    var roll = 0.16               // camera roll, radians
    var fov = 77.32               // degrees across

    static let maxSpin = 0.998
    /// the same, with nothing the physics can't cope with
    var sane: Settings {
        var s = self
        s.spin = min(max(spin, 0), Settings.maxSpin); s.charge = min(max(charge, 0), 0.999 * sqrt(1 - s.spin * s.spin))
        s.edge = min(max(edge, 12), 30); s.height = min(max(height, 0.02), 0.08); s.fov = min(max(fov, 15), 120)
        return s
    }
}

/// How hard to work, and how the camera handles.
struct Prefs: Codable, Equatable {
    var pixels = 3.6              // most megapixels in the still picture (it is scaled up to the window beyond that)
    var budget = 28.0             // GPU milliseconds per frame that resolution and samples are tuned to fit
    var samples = 6.0             // fewest samples along each ray
    var gas = 1                   // detail of the gas map, 0–3
    var fps = 60                  // frame rate to aim for
    var fly = 5.0                 // flying: simulated time, M per second
    var turn = 1.2                // arrow-key turn rate, radians per second
    var aberration = 1.0          // how much motion changes the view (1 = as it should be)
}

struct Wallpaper: Codable, Equatable, Identifiable {
    var id = UUID(), name: String, at: D3, yaw: Double, pitch: Double, look = Settings()
    init(_ name: String, _ f: Flight, _ look: Settings = Settings()) { self.name = name; at = f.P; yaw = f.yaw; pitch = f.pitch; self.look = look }
    var flight: Flight { var f = Flight(); f.P = at; f.yaw = yaw; f.pitch = pitch; return f }

    /// distance in M, height above the disc plane, and how far the camera looks to the left of the hole, in radians
    static var builtIn: [Wallpaper] {
        let v: [(String, Double, Double, Double)] = [
            ("Classic", 32, 0.06, 0), ("Angled", 40, 0.45, 0), ("From Above", 52, 1.2, 0), ("From Below", 30, -0.22, 0),
            ("Close-Up", 13, 0.3, 0.1), ("Off to the Left", 24, 0.3, -0.35), ("Distant", 60, 0.1, 0), ("App Default", Cfg.START, Cfg.START_TILT, 0)]
        var look = Settings(); look.grain35 = 0   // (it would flicker at a wallpaper's frame rate)
        return v.map { var f = Flight(dist: $0.1, tilt: $0.2); f.yaw += $0.3; return Wallpaper($0.0, f, look) }
    }
}

func over(_ a: Any, _ b: Any) -> Any {
    guard let a = a as? [String: Any], let b = b as? [String: Any] else { return b }
    return a.merging(b) { over($0, $1) }
}

struct Saved: Codable, Equatable {
    var look = Settings(), prefs = Prefs()
    var wallpapers = Wallpaper.builtIn, current: UUID?
    var wall = Prefs(pixels: 2, budget: 16, fps: 12), wallSpeed = 0.25   // the wallpaper leaves most of the GPU free, and its disc runs slower
    var onBattery = false         // keep the wallpaper moving on battery

    var wallpaper: Wallpaper { wallpapers.first { $0.id == current } ?? wallpapers.first ?? Wallpaper("Default", Flight()) }

    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Black Hole")
    static let file = folder.appendingPathComponent("settings.json"), changed = Notification.Name("local.blackhole.changed")

    /// What is on disk, over the defaults, so that settings added later don't invalidate an older file.
    static func load() -> Saved {
        var fresh = Saved()
        if let d = try? Data(contentsOf: file), let old = try? JSONSerialization.jsonObject(with: d), let e = try? JSONEncoder().encode(fresh), let base = try? JSONSerialization.jsonObject(with: e) {
            var all = over(base, old) as? [String: Any] ?? [:]
            if let walls = all["wallpapers"] as? [Any], let one = (base as? [String: Any])?["wallpapers"] as? [Any], let like = one.first { all["wallpapers"] = walls.map { over(like, $0) } }
            if let m = try? JSONSerialization.data(withJSONObject: all), let s = try? JSONDecoder().decode(Saved.self, from: m) { return s }
            try? FileManager.default.copyItem(at: file, to: folder.appendingPathComponent("settings (unreadable).json"))   // never lose someone's wallpapers
        }
        // the first time: keep the view that was chosen in earlier versions
        let d = Bundle.main.bundleIdentifier == "local.blackhole.wallpaper" ? UserDefaults.standard : UserDefaults(suiteName: "local.blackhole.wallpaper")
        let n = d?.integer(forKey: "view") ?? 0
        fresh.current = fresh.wallpapers[fresh.wallpapers.indices.contains(n) ? n : 0].id
        fresh.save()
        return fresh
    }
    func save() {
        try? FileManager.default.createDirectory(at: Saved.folder, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(self) else { return }
        try? d.write(to: Saved.file, options: .atomic)
        DistributedNotificationCenter.default().postNotificationName(Saved.changed, object: "\(getpid())", userInfo: nil, deliverImmediately: true)
    }
}

/// What is in effect right now. Only the main thread may touch these.
var cfg = Settings(), prefs = Prefs()
