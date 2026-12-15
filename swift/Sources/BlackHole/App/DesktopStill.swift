// A still of the wallpaper set as the desktop picture, so the desktop shows the black hole while the wallpaper isn't running.
import AppKit

/// The desktop picture: a still of the chosen wallpaper, so that a black hole still shows with the wallpaper paused or off
final class DesktopStill {
    // Made by this app's own still renderer (--render), in a process of its own at low priority, at the largest screen's size in
    // pixels and the still renderer's full quality; set as every screen's desktop picture, under the wallpaper's window. Kept in
    // Stills, named for what it shows, so a wallpaper picked again is set at once; the others are cleared out.
    private var stillJob: Process?, stillTimer: Timer?, stillWanted = ""

    // Each Space has its own desktop picture, and only the one in use can be set: so it is set again on coming to another (applied).
    // onlyOverOurs: only over a still of ours, never a picture someone chose themselves (the app, with the wallpaper off); otherwise
    // over any (the wallpaper itself, which shows on every Space while it runs)
    private let onlyOverOurs: Bool, dir = Saved.folder.appendingPathComponent("Stills")
    private var shown: URL?
    init(onlyOverOurs: Bool = false) {
        self.onlyOverOurs = onlyOverOurs
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.apply() }
    }
    private func ours(_ u: URL) -> Bool { u.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path }

    /// the still on this Space's desktop, on each screen, where it may go
    private func apply() {
        guard let url = shown else { return }

        for screen in NSScreen.screens {
            let now = NSWorkspace.shared.desktopImageURL(for: screen)
            if now?.standardizedFileURL == url.standardizedFileURL { continue }
            if onlyOverOurs, !(now.map(ours) ?? false) { continue }

            try? NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [.imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, .allowClipping: true])
        }
    }

    func soon() {   // (after the settings have held still for a moment: a slider being dragged changes them many times)
        stillTimer?.invalidate()
        stillTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.make() }
    }

    private func make() {
        let s = Saved.load(), w = s.wallpaper

        guard let screen = NSScreen.screens.max(by: { $0.frame.width * $0.backingScaleFactor < $1.frame.width * $1.backingScaleFactor }),
              let exe = Bundle.main.executablePath else { return }
        let W = Int(screen.frame.width * screen.backingScaleFactor), H = Int(screen.frame.height * screen.backingScaleFactor)

        // what the picture depends on: the look, the view, the gas detail, the size and this build of the renderer
        var what = Data()
        let e = JSONEncoder()

        e.outputFormatting = .sortedKeys

        what += (try? e.encode(w.look)) ?? Data()
        what += (try? e.encode([w.at.x, w.at.y, w.at.z, w.yaw, w.pitch, Double(s.wall.gas), Double(W), Double(H)])) ?? Data()
        what += Data(((try? FileManager.default.attributesOfItem(atPath: exe)[.modificationDate] as? Date)?.description ?? "").utf8)

        // (FNV-1a: the same every run)
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in what { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }

        let key = String(h, radix: 16), out = dir.appendingPathComponent("\(key).png")

        // (a still's half-made file, left by an app that quit while it was being made)
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where f.lastPathComponent.hasPrefix(".") && f.pathExtension == "png" && ((try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()).timeIntervalSinceNow < -600 {
            try? FileManager.default.removeItem(at: f)
        }
        if key == stillWanted { return }

        stillWanted = key

        if FileManager.default.fileExists(atPath: out.path) {
            setDesktop(out, keep: out)
            return
        }

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stillJob?.terminate()

        let tmp = dir.appendingPathComponent(".\(key)-\(getpid()).png"), p = Process()

        p.executableURL = URL(fileURLWithPath: exe)
        p.qualityOfService = .utility
        p.arguments = ["--render", tmp.path, "--size", "\(W)x\(H)", "--ss", "1", "--wallid", w.id.uuidString]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] q in
            DispatchQueue.main.async {
                guard let self, self.stillJob === q else {
                    try? FileManager.default.removeItem(at: tmp)
                    return
                }

                self.stillJob = nil

                guard q.terminationStatus == 0, key == self.stillWanted, (try? FileManager.default.moveItem(at: tmp, to: out)) != nil else {
                    try? FileManager.default.removeItem(at: tmp)
                    if key == self.stillWanted { self.stillWanted = "" }

                    return
                }

                self.setDesktop(out, keep: out)
            }
        }

        stillJob = p

        do {
            try p.run()
        } catch {
            stillJob = nil
            stillWanted = ""
        }
    }

    private func setDesktop(_ url: URL, keep: URL) {
        shown = url
        apply()

        // the older stills: other Spaces may show them until they are next visited, so the last few are kept
        let fm = FileManager.default, k: URLResourceKey = .contentModificationDateKey
        let old = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [k])) ?? [])
            .filter { $0.pathExtension == "png" && !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != keep.lastPathComponent }
            .sorted { ((try? $0.resourceValues(forKeys: [k]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [k]).contentModificationDate) ?? .distantPast) }
        for f in old.dropFirst(3) { try? fm.removeItem(at: f) }
    }
}
