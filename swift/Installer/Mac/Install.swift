// The installing itself: what is there already, which version to put there, unpacking it, and putting the apps in place. No interface.
import AppKit

enum App: CaseIterable {
    case simulator, wallpaper

    var file: String { self == .simulator ? "Totally Accurate Black Hole Simulator.app" : "TABHS Wallpaper.app" }
    var id: String { self == .simulator ? "local.blackhole" : "local.blackhole.wallpaper" }

    /// the version in `folder` (nil: it isn't there)
    func version(in folder: URL) -> String? {
        let info = NSDictionary(contentsOf: folder.appendingPathComponent(file).appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == id else { return nil }

        return info?["CFBundleShortVersionString"] as? String ?? "0"
    }

    fileprivate func running(at place: URL) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.bundleURL?.resolvingSymlinksInPath().path == place.resolvingSymlinksInPath().path }
    }
}

struct Install {
    let folder: URL       // where the apps go. Side by side: the simulator starts the wallpaper from its own folder
    let carried: URL      // the apps this installer carries, and their version
    let version: String

    static let asset = "TABHS-macOS.zip"

    /// Where the simulator is, if it is in one of the usual places; or else where it should go: /Applications, or the user's own
    /// Applications where they may not write there
    static func usualFolder() -> URL {
        let shared = URL(fileURLWithPath: "/Applications"), own = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        if let there = [shared, own].first(where: { App.simulator.version(in: $0) != nil }) { return there }

        return FileManager.default.isWritableFile(atPath: shared.path) ? shared : own
    }

    /// Copies of the simulator in other places, which the installer leaves as they are
    static func elsewhere(than folder: URL) -> [URL] {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: App.simulator.id).map { $0.deletingLastPathComponent() }
            .filter { $0.standardizedFileURL.path != folder.standardizedFileURL.path && !$0.path.hasPrefix("/Volumes/") && !$0.path.contains("/.Trash") && !$0.path.hasPrefix("/private/") }
    }

    /// Installs `apps` from the latest release if that is newer than what is carried, and returns the version installed. If it can't be
    /// fetched, the version carried is used, unless a later one is there already.
    func run(_ apps: [App], latest: Release?, _ say: @MainActor (String) -> Void) async throws -> String {
        let files = FileManager.default, work = files.temporaryDirectory.appendingPathComponent("TABHS-\(UUID().uuidString)")
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }

        var zip = carried, installed = version

        if let latest, Release.isNewer(latest.version, than: version) {
            await say("Downloading version \(latest.version)…")

            do {
                zip = try await latest.fetch(Install.asset, into: work)
                installed = latest.version
            } catch {
                let there = apps.compactMap { $0.version(in: folder) }
                if there.contains(where: { Release.isNewer($0, than: version) }) { throw Failure("Version \(latest.version) couldn't be downloaded. Yours is unchanged.\n\n\(error.localizedDescription)") }

                NSLog("Installing the version carried: \(error.localizedDescription)")
            }
        }

        await say("Installing version \(installed)…")

        let unpacked = work.appendingPathComponent("apps")
        try tool("/usr/bin/ditto", "-x", "-k", zip.path, unpacked.path)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)

        // (all checked before any is put in place)
        for app in apps {
            guard app.version(in: unpacked) != nil else { throw Failure("\(app.file) is missing from the download.") }

            try tool("/usr/bin/codesign", "--verify", "--deep", "--strict", unpacked.appendingPathComponent(app.file).path)
        }

        var wallpaperRan = false

        for app in apps {
            let new = unpacked.appendingPathComponent(app.file), place = folder.appendingPathComponent(app.file)
            let ran = try await quit(app, at: place)
            if app == .wallpaper { wallpaperRan = ran }

            // What this installer carries has the mark macOS puts on its download. Opening the installer was the user's approval of all of
            // it, as with Apple's own Installer, whose files never carry the mark: without this each app would ask again.
            _ = try? tool("/usr/bin/xattr", "-r", "-d", "com.apple.quarantine", new.path)

            do {
                if files.fileExists(atPath: place.path) { _ = try files.replaceItemAt(place, withItemAt: new) }
                else { try files.moveItem(at: new, to: place) }
            } catch {
                throw Failure("\(app.file) couldn't be put in \(folder.path). If macOS blocked it, allow TABHS Installer in System Settings > Privacy & Security > App Management, then try again.\n\n\(error.localizedDescription)")
            }
        }

        // the desktop gets back the wallpaper it had
        if wallpaperRan {
            let c = NSWorkspace.OpenConfiguration()
            c.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: folder.appendingPathComponent(App.wallpaper.file), configuration: c)
        }

        return installed
    }

    /// Asks the copy about to be replaced to quit, if it is running, and returns whether it was. Copies elsewhere are left alone.
    private func quit(_ app: App, at place: URL) async throws -> Bool {
        let there = app.running(at: place)
        there.forEach { $0.terminate() }

        for _ in 0..<100 where !app.running(at: place).isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        if !app.running(at: place).isEmpty { throw Failure("\(app.file) is open. Quit it, then try again.") }

        return !there.isEmpty
    }
}
