// Deletes the installer once it has done its job: its disk image goes to the Trash, and is ejected when the installer quits.
import Foundation

struct Remover {
    let file: URL         // the disk image, or the installer itself if it was copied out of it
    let volume: String?   // where the image is mounted

    /// Finds what this program was started from. macOS may run a downloaded app from a hidden copy, so its own path doesn't always tell:
    /// the mounted images are searched for one that holds it.
    static func find(_ bundle: Bundle = .main) -> Remover? {
        let name = bundle.bundleURL.lastPathComponent

        if let said = try? tool("/usr/bin/hdiutil", "info", "-plist"),
           let info = try? PropertyListSerialization.propertyList(from: said, format: nil) as? [String: Any] {
            for image in info["images"] as? [[String: Any]] ?? [] {
                guard let path = image["image-path"] as? String else { continue }

                for part in image["system-entities"] as? [[String: Any]] ?? [] {
                    guard let volume = part["mount-point"] as? String,
                          let held = NSDictionary(contentsOfFile: "\(volume)/\(name)/Contents/Info.plist"),
                          held["CFBundleIdentifier"] as? String == bundle.bundleIdentifier else { continue }

                    return Remover(file: URL(fileURLWithPath: path), volume: volume)
                }
            }
        }

        return bundle.bundlePath.contains("/AppTranslocation/") ? nil : Remover(file: bundle.bundleURL, volume: nil)
    }

    /// The copy the app made to update itself: it alone is in its folder, which the app named
    static func deleteCopy(_ bundle: Bundle = .main) {
        let folder = bundle.bundleURL.deletingLastPathComponent()
        if folder.lastPathComponent.hasPrefix("TABHS-update-") { try? FileManager.default.removeItem(at: folder) }
    }

    func trash() throws { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }

    /// Ejects the image once this program has ended (it can't be ejected under a running one).
    func ejectAfterQuitting() {
        guard let volume else { return }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/hdiutil detach \"$2\" >/dev/null 2>&1",
                       "eject", String(ProcessInfo.processInfo.processIdentifier), volume]
        try? p.run()
    }
}
