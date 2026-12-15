// Ported from the tests in src/stars.rs.
import XCTest
@testable import KerrPhysics

final class StarsTests: XCTestCase {
    /// The bundled catalogue: Sources/BlackHole/Resources/stars.bin of the package.
    static var catalogURL: URL {
        let here = URL(fileURLWithPath: #filePath)
        let rel = here.deletingLastPathComponent().appendingPathComponent("../../Sources/BlackHole/Resources/stars.bin").standardized

        return rel
    }

    func testGridBuildsAndKeepsBrightStars() throws {
        let g = try Stars.build(url: Self.catalogURL)
        XCTAssertGreaterThan(g.count, 100_000)
        var filled = 0

        for i in stride(from: 0, to: g.texels.count, by: 4) where g.texels[i + 2] > Stars.empty + 1.0 { filled += 1 }

        XCTAssertGreaterThan(filled, g.count, "\(filled)")

        // Dense cells keep their brightest stars; only a handful of faint ones drop.
        XCTAssertLessThan(Double(g.lost), 1e-3 * Double(g.count), "\(g.lost) of \(g.count) lost")
        XCTAssertEqual(g.texels.count, g.width * g.height * 4)
    }
}
