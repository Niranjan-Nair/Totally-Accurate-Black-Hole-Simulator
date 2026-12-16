// Packed grids come back bit for bit, the awkward ones too.
import XCTest
@testable import KerrPhysics

final class PackingTests: XCTestCase {
    func testBackAgain() {
        let n = (17, 9, 6), count = 17 * 9 * 6
        let smooth = (0..<count).map { Int32(300 * sin(Double($0 % 17) / 5) + 40 * cos(Double($0 / 153))) }
        let wild = (0..<count).map { Int32(truncatingIfNeeded: $0 &* 2_654_435_761) }, flat = [Int32](repeating: -7, count: count)
        var w = Packing.Writer()

        for q in [smooth, wild, flat] { Packing.pack(q, n, into: &w) }
        w.finish()

        var r = Packing.Reader(w.bytes)
        for q in [smooth, wild, flat] { XCTAssertEqual(Packing.unpack(n, from: &r), q) }

        var s = Packing.Writer()
        Packing.pack(smooth, n, into: &s)
        s.finish()
        XCTAssertLessThan(s.bytes.count, count * 3 / 2)
    }
}
