// The newest version on GitHub: which it is, and how to fetch a file of it. Used by the app, and by the Mac installer, which
// scripts/release-mac.sh compiles with this file (so it stands alone).
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

struct Release {
    struct File: Decodable {
        let name: String
        let digest: String?
        let browser_download_url: URL
    }

    let version: String
    let files: [File]

    static let feed = "https://api.github.com/repos/Niranjan-Nair/Totally-Accurate-Black-Hole-Simulator/releases/latest"

    /// `feed`: GitHub's description of the latest release
    static func latest(_ feed: URL) async throws -> Release {
        struct Answer: Decodable {
            let tag_name: String
            let assets: [File]
        }

        var ask = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        ask.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let (data, reply) = try await URLSession.shared.data(for: ask)
        try check(reply)

        let answer = try JSONDecoder().decode(Answer.self, from: data)
        return Release(version: answer.tag_name.trimmingCharacters(in: ["v"]), files: answer.assets)
    }

    /// Whether version a is later than b: 0.10.0 is later than 0.9.1
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = numbers(a), y = numbers(b)

        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }

        return false
    }

    private static func numbers(_ version: String) -> [Int] { version.split(separator: ".").map { Int($0) ?? 0 } }

    /// Downloads a file of the release into `folder`, and checks that it is the one GitHub has.
    func fetch(_ name: String, into folder: URL) async throws -> URL {
        guard let file = files.first(where: { $0.name == name }), let digest = file.digest, digest.hasPrefix("sha256:") else {
            throw Failure("The latest release has no \(name).")
        }

        let (data, reply) = try await URLSession.shared.data(from: file.browser_download_url)
        try Release.check(reply)

        let here = folder.appendingPathComponent(name)
        try data.write(to: here)

        guard try Release.sha256(here, data) == digest.dropFirst(7).lowercased() else {
            try? FileManager.default.removeItem(at: here)
            throw Failure("The download was damaged on the way.")
        }

        return here
    }

    private static func check(_ reply: URLResponse) throws {
        if let code = (reply as? HTTPURLResponse)?.statusCode, code != 200 { throw Failure("GitHub answered with \(code).") }
    }

    private static func sha256(_ file: URL, _ data: Data) throws -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        // (part of Windows. It prints a title, the hash and a closing line)
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
        let said = String(decoding: try tool(system + "\\System32\\certutil.exe", "-hashfile", file.path, "SHA256"), as: UTF8.self)
        return said.split(whereSeparator: \.isNewline).map { $0.filter { !$0.isWhitespace }.lowercased() }.first { $0.count == 64 && $0.allSatisfy(\.isHexDigit) } ?? ""
        #endif
    }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Runs one of the system's tools, and returns what it printed.
@discardableResult func tool(_ path: String, _ arguments: String...) throws -> Data {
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
