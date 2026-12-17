// The crescent fitted to a picture (Crescent.swift), on pictures whose rings are known.
import Foundation
import XCTest
@testable import KerrPhysics

final class CrescentTests: XCTestCase {
    private static let n = 160, pixel = 1.0

    /// A picture 160 µas wide, as a beam leaves it
    private func blurred(beam: Double, _ light: (Double, Double) -> Double) -> [Double] {
        let n = Self.n, s = beam / 2.354820, fine = 4, reach = Int(3.5 * s)
        var a = [Double](repeating: 0, count: n * n)

        for j in 0..<n * fine { for i in 0..<n * fine {
            let x = ((Double(i) + 0.5) / Double(fine) - 0.5 * Double(n)) * Self.pixel, y = ((Double(j) + 0.5) / Double(fine) - 0.5 * Double(n)) * Self.pixel
            a[j / fine * n + i / fine] += light(x, y) / Double(fine * fine)
        } }

        for along in [1, n] {
            let was = a, across = along == 1 ? n : 1

            for line in 0..<n { for i in 0..<n {
                var v = 0.0, w = 0.0

                for q in max(0, i - reach)...min(n - 1, i + reach) {
                    let k = exp(-0.5 * Double((q - i) * (q - i)) / (s * s))
                    v += k * was[line * across + q * along]
                    w += k
                }

                a[line * across + i * along] = v / w
            } }
        }

        return a
    }

    /// A ring with a black middle has a black middle, however much of it the beam fills in (0.3–0.5 of the ring's light, at these sizes)
    func testDarkMiddleIsFoundThroughTheBeam() {
        for d in [37.5, 50] {
            func light(_ x: Double, _ y: Double) -> Double {
                let r = hypot(x, y)
                return abs(r - 0.5 * d) < 2 ? 1 + 0.5 * x / r : 0
            }

            let a = blurred(beam: 20, light)
            let f = Crescent.fit(a, width: Self.n, pixel: Self.pixel, beam: 20, guess: 45)!

            print("crescent, black middle, \(d) µas: \(f)")
            XCTAssertLessThan(f.floor, 0.06, "\(d): \(f)")
            XCTAssertEqual(f.diameter, d, accuracy: 0.05 * d, "\(f)")

            // (brightest to the right; for I ∝ 1 + k cos φ the asymmetry is k/2)
            XCTAssertEqual(f.angle, 270, accuracy: 5, "\(f)")
            XCTAssertEqual(f.asymmetry, 0.25, accuracy: 0.05, "\(f)")
        }
    }

    /// … and one with light in it has that much, beside a blob that isn't the ring's: a fifth over, as the EHT's definition counts the
    /// crescent's smoothed edge in its area, which lowers its mean
    func testFloorIsRecovered() {
        for floor in [0.1, 0.5] {
            func light(_ x: Double, _ y: Double) -> Double {
                let r = hypot(x - 2, y + 1), u = (x - 30) / 12, v = (y - 20) / 18
                let blob: Double = 0.15 * exp(-0.5 * (u * u + v * v)), side: Double = 1 + 0.4 * (y + 1) / 26

                if r < 16 { return floor + blob }

                return (r < 26 ? side : 0) + blob
            }

            let a = blurred(beam: 20, light)
            let f = Crescent.fit(a, width: Self.n, pixel: Self.pixel, beam: 20, guess: 42)!

            print("crescent, floor \(floor): \(f)")
            XCTAssertEqual(f.floor, floor, accuracy: 0.25 * floor, "\(f)")
            XCTAssertEqual(f.diameter, 42, accuracy: 2, "\(f)")
            XCTAssertEqual(f.angle > 180 ? f.angle - 360 : f.angle, 0, accuracy: 15, "\(f)")   // (brightest upwards)
        }
    }
}
