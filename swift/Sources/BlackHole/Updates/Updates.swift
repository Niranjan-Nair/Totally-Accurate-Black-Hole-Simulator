// Looks for a newer version about once a day, and installs it when asked to: it fetches that version's installer and starts it on this copy
// of the app. Nothing is installed unasked.
import Foundation
#if os(macOS) && !VULKAN
import AppKit
#endif

/// Used from the main thread only.
final class Updates {
    enum State: Equatable { case idle, looking, latest, found(String), fetching(String), failed(String) }

    private(set) var state = State.idle { didSet { if state != oldValue { changed() } } }
    var changed: () -> Void = {}
    var quit: () -> Void = {}   // (Windows: the installer needs the app closed. On the Mac it asks for that itself)
    private var release: Release?
    private var glanced = 0.0

    /// This copy's version (none: a program not put together by build.sh or build.ps1, which can't be updated either)
    static let version: String? = {
        #if os(macOS) && !VULKAN
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        #else
        return (try? String(contentsOf: folder.appendingPathComponent("VERSION"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        #endif
    }()

    /// (BH_FEED: another description of the latest release, to try updating)
    private static let feed = URL(string: Env.string("BH_FEED") ?? Release.feed)!

    var busy: Bool {
        switch state {
        case .looking, .fetching: return true
        default: return false
        }
    }

    /// Every frame: looks if it is wanted and a day has passed. `last`: when it last did, in seconds since 1970
    func poll(_ wanted: Bool, last: inout Double) {
        let now = Date().timeIntervalSince1970
        guard wanted, Updates.version != nil, now - glanced > 60 else { return }

        glanced = now
        guard !busy, abs(now - last) > 86400 else { return }

        last = now
        look(quietly: true)
    }

    /// quietly: says nothing if it can't be looked up
    func look(quietly: Bool = false) {
        guard !busy, let version = Updates.version else { return }

        state = .looking

        Task { @MainActor in
            do {
                let r = try await Release.latest(Updates.feed)

                release = r
                state = Release.isNewer(r.version, than: version) ? .found(r.version) : .latest
            } catch { state = quietly ? .idle : .failed("The latest version couldn't be looked up.") }
        }
    }

    /// Fetches the version found and starts its installer.
    func update() {
        guard !busy, let r = release else { return }

        state = .fetching(r.version)

        Task { @MainActor in
            do {
                try await Updates.install(r)
                state = .found(r.version)   // (should the installer fail, it can be tried again)
                quit()
            } catch { state = .failed(error.localizedDescription) }
        }
    }

    // ── for the interface ──
    /// What to say of it
    var text: String {
        switch state {
        case .idle: return ""
        case .looking: return "Looking for a newer version…"
        case .latest: return "This is the latest version."
        case .found(let v): return "Version \(v) is available."
        case .fetching(let v): return "Downloading version \(v)…"
        case .failed(let why): return why
        }
    }

    var found: Bool { if case .found = state { return true } else { return false } }
    var fetching: Bool { if case .fetching = state { return true } else { return false } }

    // ── the installing ──
    private static func install(_ r: Release) async throws {
        let files = FileManager.default, work = files.temporaryDirectory.appendingPathComponent("TABHS-update-\(UUID().uuidString)")
        try files.createDirectory(at: work, withIntermediateDirectories: true)

        do { try await start(r, in: work) } catch {
            try? files.removeItem(at: work)
            throw error
        }
    }

    #if os(Windows)
    private static var folder: URL { Bundle.main.executableURL!.deletingLastPathComponent() }

    private static func start(_ r: Release, in work: URL) async throws {
        let installer = try await r.fetch("TABHS-Installer-Windows.exe", into: work), p = Process()

        p.executableURL = installer

        // (a copy that wasn't installed, but unpacked or built somewhere, is left as it is: the installer then asks its usual questions)
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("unins000.exe").path) {
            p.arguments = ["/SILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/DIR=" + folder.path.replacingOccurrences(of: "/", with: "\\"), "/MERGETASKS=deleteinstaller", "/RELAUNCH"]
        }

        try p.run()
    }
    #elseif VULKAN
    private static var folder: URL { Bundle.main.executableURL!.deletingLastPathComponent() }
    private static func start(_ r: Release, in work: URL) async throws { throw Failure("This build can't be updated.") }
    #else
    private static func start(_ r: Release, in work: URL) async throws {
        let image = try await r.fetch("TABHS-Installer-macOS.dmg", into: work)
        let mounted = work.appendingPathComponent("image"), installer = work.appendingPathComponent("TABHS Installer.app")

        // (copied out, so that no disk image is left to eject)
        try tool("/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-readonly", "-mountpoint", mounted.path, image.path)
        defer { _ = try? tool("/usr/bin/hdiutil", "detach", "-quiet", "-force", mounted.path) }
        try tool("/usr/bin/ditto", mounted.appendingPathComponent("TABHS Installer.app").path, installer.path)
        try tool("/usr/bin/codesign", "--verify", "--deep", "--strict", installer.path)
        try FileManager.default.removeItem(at: image)

        // macOS may run a downloaded app from a hidden copy, which can't be replaced: the installer then asks its usual questions
        let folder = Bundle.main.bundleURL.deletingLastPathComponent(), hidden = folder.path.contains("/AppTranslocation/")
        let c = NSWorkspace.OpenConfiguration()

        c.arguments = hidden ? [] : ["--update", folder.path]
        c.createsNewApplicationInstance = true
        _ = try await NSWorkspace.shared.openApplication(at: installer, configuration: c)
    }
    #endif
}
