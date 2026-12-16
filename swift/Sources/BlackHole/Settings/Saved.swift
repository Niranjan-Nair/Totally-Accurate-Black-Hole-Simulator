// What is kept on disk (settings.json, shared by the app and the wallpaper), and the settings in effect while the program runs.
import Foundation
import KerrPhysics

/// How hard to work, and how the camera handles.
struct Preferences: Codable, Equatable {
    var pixels = 3.6              // most megapixels in the still picture (it is scaled up to the window beyond that)
    var budget = 28.0             // GPU milliseconds per frame that resolution and samples are tuned to fit
    var samples = 6.0             // fewest samples along each ray
    var gas = 1                   // detail of the gas map, 0–3
    var fps = 60                  // frame rate to aim for
    var fly = 5.0                 // flying: simulated time, M per second
    var turn = 1.2                // arrow-key turn rate, radians per second
    var aberration = 1.0          // how much motion changes the view (1 = as it should be)
}

extension Preferences {
    static let levels: [(String, Preferences)] = [
        ("Fast", Preferences(pixels: 2, budget: 11, samples: 4, gas: 0)), ("Balanced", Preferences()), ("Best", Preferences(pixels: 6, budget: 32, samples: 9, gas: 2))]

    /// Which of them the picture is made at (nil: set by hand)
    var level: Int? {
        get {
            func like(_ p: Preferences) -> [Double] { [p.pixels, p.budget, p.samples, Double(p.gas)] }
            return Preferences.levels.firstIndex { like($0.1) == like(self) }
        }
        set {
            guard let n = newValue, Preferences.levels.indices.contains(n) else { return }

            let l = Preferences.levels[n].1
            pixels = l.pixels
            budget = l.budget
            samples = l.samples
            gas = l.gas
        }
    }
}

/// Where a camera that isn't falling is, and which way it looks.
struct Viewpoint: Codable, Equatable {
    var at: D3, yaw: Double, pitch: Double

    init(_ f: Flight) {
        at = f.P
        yaw = f.yaw
        pitch = f.pitch
    }

    var flight: Flight { Flight(at: at, yaw: yaw, pitch: pitch) }
}

struct Wallpaper: Codable, Equatable, Identifiable {
    var id = UUID(), name: String, at: D3, yaw: Double, pitch: Double, look = Settings()

    init(_ name: String, _ f: Flight, _ look: Settings = Settings()) {
        self.name = name
        at = f.P
        yaw = f.yaw
        pitch = f.pitch
        self.look = look
    }

    var flight: Flight { Flight(at: at, yaw: yaw, pitch: pitch) }

    /// distance in M, height above the disc plane, and how far the camera looks to the left of the hole, in radians
    static var builtIn: [Wallpaper] {
        let v: [(String, Double, Double, Double)] = [
            ("Classic", 32, 0.06, 0), ("Angled", 40, 0.45, 0), ("From Above", 52, 1.2, 0), ("From Below", 30, -0.22, 0),
            ("Close-Up", 13, 0.3, 0.1), ("Off to the Left", 24, 0.3, -0.35), ("Distant", 60, 0.1, 0)]

        // (it would flicker at a wallpaper's frame rate)
        var look = Settings()

        look.grain35 = 0

        var opening = Settings.opening

        opening.grain35 = 0

        return v.map {
            var f = Flight(dist: $0.1, tilt: $0.2)

            f.yaw += $0.3
            return Wallpaper($0.0, f, look)
        } + [Wallpaper("App Default", .opening, opening)]
    }
}

func over(_ a: Any, _ b: Any) -> Any {
    guard let a = a as? [String: Any], let b = b as? [String: Any] else { return b }

    return a.merging(b) { over($0, $1) }
}

struct Saved: Codable, Equatable {
    var look = Settings.opening, prefs = Preferences()
    var view: Viewpoint?          // the app's camera when it was last closed (none: the opening view)
    var wallpapers = Wallpaper.builtIn, current: UUID?
    var wall = Preferences(pixels: 2, budget: 16, fps: 12), wallSpeed = 0.25   // the wallpaper leaves most of the GPU free, and its disc runs slower
    var onBattery = false         // keep the wallpaper moving on battery
    var checkUpdates = true, lookedForUpdate = 0.0   // look for a newer version once a day; when that last was, in seconds since 1970

    var wallpaper: Wallpaper { wallpapers.first { $0.id == current } ?? wallpapers.first ?? Wallpaper("Default", Flight()) }

    /// (BH_HOME: another folder, so that test runs can neither read nor overwrite the real settings)
    static let folder = Env.string("BH_HOME").map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Black Hole")
    static let file = folder.appendingPathComponent("settings.json"), changed = Notification.Name("local.blackhole.changed")

    /// What can be made again
    #if VULKAN
    static let caches = folder.appendingPathComponent("Cache")
    #else
    static let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Black Hole")
    #endif

    /// What is on disk, over the defaults, so that settings added later don't invalidate an older file.
    static func load() -> Saved {
        var fresh = Saved()

        if let d = try? Data(contentsOf: file), let old = try? JSONSerialization.jsonObject(with: d), let e = try? JSONEncoder().encode(fresh), let base = try? JSONSerialization.jsonObject(with: e) {
            var all = over(base, old) as? [String: Any] ?? [:]
            if let walls = all["wallpapers"] as? [Any], let one = (base as? [String: Any])?["wallpapers"] as? [Any], let like = one.first { all["wallpapers"] = walls.map { over(like, $0) } }
            if let m = try? JSONSerialization.data(withJSONObject: all), let s = try? JSONDecoder().decode(Saved.self, from: m) { return s }

            try? FileManager.default.copyItem(at: file, to: folder.appendingPathComponent("settings (unreadable).json"))   // never lose someone's wallpapers
        }

        #if !VULKAN
        // the first time: keep the view that was chosen in earlier versions
        let d = Bundle.main.bundleIdentifier == "local.blackhole.wallpaper" ? UserDefaults.standard : UserDefaults(suiteName: "local.blackhole.wallpaper")
        let n = d?.integer(forKey: "view") ?? 0

        fresh.current = fresh.wallpapers[fresh.wallpapers.indices.contains(n) ? n : 0].id
        #endif
        fresh.save()
        return fresh
    }

    func save() {
        try? FileManager.default.createDirectory(at: Saved.folder, withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(self) else { return }

        try? d.write(to: Saved.file, options: .atomic)
        #if !VULKAN   // (the wallpaper hears of it)
        DistributedNotificationCenter.default().postNotificationName(Saved.changed, object: "\(getpid())", userInfo: nil, deliverImmediately: true)
        #endif
    }
}

/// What is in effect right now. Only the main thread may touch these.
var settings = Settings(), preferences = Preferences()

#if VULKAN
/// A file that ships with the app: in the folder SwiftPM makes beside the program (or, put together by hand, beside it on its own)
func resource(_ name: String, _ ext: String? = nil) -> URL {
    let file = ext.map { "\(name).\($0)" } ?? name, beside = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    let here = Bundle.main.executableURL?.deletingLastPathComponent() ?? beside
    let places = ["BlackHole_BlackHole.resources", "BlackHole_BlackHole.bundle", "."].map { here.appendingPathComponent($0).appendingPathComponent(file) }

    return places.first { FileManager.default.fileExists(atPath: $0.path) } ?? places[0]
}
#else
/// A file that ships with the app: in the .app's Resources, or (run from the build folder) in SwiftPM's resource bundle
func resource(_ name: String, _ ext: String? = nil) -> URL {
    Bundle.main.url(forResource: name, withExtension: ext) ?? Bundle.module.url(forResource: name, withExtension: ext) ?? URL(fileURLWithPath: ext.map { "\(name).\($0)" } ?? name)
}
#endif
