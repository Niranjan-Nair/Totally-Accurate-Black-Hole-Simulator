// The newest version on GitHub: which it is, where its apps are, and what they should hash to.
import CryptoKit
import Foundation

struct Release {
    let version: String
    let apps: URL
    let sha256: String

    static let asset = "TABHS-macOS.zip"

    /// `feed`: GitHub's description of the latest release
    static func latest(_ feed: URL) async throws -> Release {
        struct Answer: Decodable {
            struct Asset: Decodable {
                let name: String
                let digest: String?
                let browser_download_url: URL
            }

            let tag_name: String
            let assets: [Asset]
        }

        var ask = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        ask.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let (data, reply) = try await URLSession.shared.data(for: ask)
        try check(reply)

        let answer = try JSONDecoder().decode(Answer.self, from: data)
        guard let file = answer.assets.first(where: { $0.name == asset }), let digest = file.digest, digest.hasPrefix("sha256:") else {
            throw Failure("The latest release has no apps for the Mac.")
        }

        return Release(version: answer.tag_name.trimmingCharacters(in: ["v"]), apps: file.browser_download_url, sha256: String(digest.dropFirst(7)))
    }

    func isNewer(than other: String) -> Bool { version.compare(other, options: .numeric) == .orderedDescending }

    /// Downloads the apps into `folder`, and checks that they arrived whole.
    func download(into folder: URL) async throws -> URL {
        let (file, reply) = try await URLSession.shared.download(from: apps)
        try Release.check(reply)

        let hash = SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
        guard hash == sha256.lowercased() else { throw Failure("The download was damaged on the way.") }

        let zip = folder.appendingPathComponent(Release.asset)
        try FileManager.default.moveItem(at: file, to: zip)
        return zip
    }

    private static func check(_ reply: URLResponse) throws {
        if let code = (reply as? HTTPURLResponse)?.statusCode, code != 200 { throw Failure("GitHub answered with \(code).") }
    }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
