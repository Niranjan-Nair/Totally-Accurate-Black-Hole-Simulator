// The installing itself: which version, unpacking it, and putting the apps in place. No interface.
import AppKit

struct Install {
    enum App: CaseIterable {
        case simulator, wallpaper

        var file: String { self == .simulator ? "Totally Accurate Black Hole Simulator.app" : "TABHS Wallpaper.app" }
        var id: String { self == .simulator ? "local.blackhole" : "local.blackhole.wallpaper" }
    }

    let apps: [App]
    let folder: URL       // where they go. Side by side: the simulator starts the wallpaper from its own folder
    let carried: URL      // the apps this installer carries, and their version: for when the latest can't be fetched
    let version: String
    let feed: URL

    /// /Applications, or the user's own Applications where they may not write there
    static var usualFolder: URL {
        let shared = URL(fileURLWithPath: "/Applications")
        if FileManager.default.isWritableFile(atPath: shared.path) { return shared }

        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    }

    /// Returns the version installed, and whether the latest could be looked up.
    func run(_ say: @MainActor (String) -> Void) async throws -> (version: String, checked: Bool) {
        let files = FileManager.default, work = files.temporaryDirectory.appendingPathComponent("TABHS-\(UUID().uuidString)")
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }

        var zip = carried, installed = version, checked = false
        await say("Looking for the latest version…")

        do {
            let latest = try await Release.latest(feed)

            if latest.isNewer(than: version) {
                await say("Downloading version \(latest.version)…")
                zip = try await latest.download(into: work)
                installed = latest.version
            }

            checked = true
        } catch { NSLog("Installing the version carried: \(error.localizedDescription)") }

        await say("Installing version \(installed)…")

        let unpacked = work.appendingPathComponent("apps")
        try Install.tool("/usr/bin/ditto", "-x", "-k", zip.path, unpacked.path)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)

        // (all checked before any is put in place)
        for app in apps {
            let new = unpacked.appendingPathComponent(app.file)
            guard Bundle(url: new)?.bundleIdentifier == app.id else { throw Failure("\(app.file) is missing from the download.") }

            try Install.tool("/usr/bin/codesign", "--verify", "--deep", "--strict", new.path)
        }

        for app in apps {
            let new = unpacked.appendingPathComponent(app.file), place = folder.appendingPathComponent(app.file)
            try await quit(app, at: place)

            // What this installer carries has the mark macOS puts on its download. Opening the installer was the user's approval of all of
            // it, as with Apple's own Installer, whose files never carry the mark: without this each app would ask again.
            _ = try? Install.tool("/usr/bin/xattr", "-r", "-d", "com.apple.quarantine", new.path)

            do {
                if files.fileExists(atPath: place.path) { _ = try files.replaceItemAt(place, withItemAt: new) }
                else { try files.moveItem(at: new, to: place) }
            } catch {
                throw Failure("\(app.file) couldn't be put in \(folder.path). If macOS blocked it, allow TABHS Installer in System Settings > Privacy & Security > App Management, then try again.\n\n\(error.localizedDescription)")
            }
        }

        return (installed, checked)
    }

    /// Asks the copy about to be replaced to quit, if it is running. Copies elsewhere are left alone.
    private func quit(_ app: App, at place: URL) async throws {
        func running() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: app.id)
                .filter { $0.bundleURL?.resolvingSymlinksInPath().path == place.resolvingSymlinksInPath().path }
        }

        running().forEach { $0.terminate() }

        for _ in 0..<50 where !running().isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        if !running().isEmpty { throw Failure("\(app.file) is open. Quit it, then try again.") }
    }

    /// Runs one of the system's tools, and returns what it printed.
    @discardableResult static func tool(_ path: String, _ arguments: String...) throws -> Data {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()

        let said = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure("\(URL(fileURLWithPath: path).lastPathComponent) failed (\(p.terminationStatus)).") }

        return said
    }
}
