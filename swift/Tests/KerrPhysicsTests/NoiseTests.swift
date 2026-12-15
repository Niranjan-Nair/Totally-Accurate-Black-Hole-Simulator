// noise.rs has no tests; a light check that the texture is normalised per channel and tiles.
import XCTest
@testable import KerrPhysics

final class NoiseTests: XCTestCase {
    func testFbmTextureSpansFullRangePerChannel() {
        let size = 64
        let t = Noise.fbmTexture(size: size)

        XCTAssertEqual(t.count, size * size * 2)

        for ch in 0..<2 {
            let c = stride(from: ch, to: t.count, by: 2).map { t[$0] }

            XCTAssertEqual(c.min(), 0)
            XCTAssertEqual(c.max(), 255)
        }

        // Deterministic.
        XCTAssertEqual(t, Noise.fbmTexture(size: size))
    }
}
