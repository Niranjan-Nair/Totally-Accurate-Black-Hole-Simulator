// Ported from the tests in src/spectrum.rs.
import XCTest
@testable import KerrPhysics

final class SpectrumTests: XCTestCase {
    /// The observing-band rule used by the shaders: the eye's responses stretched to
    /// k times the frequency see a blackbody at T exactly as the eye sees one at T/k
    /// (same chromaticity; luminance k⁴ times larger per unit of the stretched band).
    /// Integrated directly from Planck's law over the stretched responses.
    func testBandScalingIsExact() {
        let H = 6.626_070_15e-34
        let C = 2.997_924_58e8
        let KB = 1.380_649e-23

        for (t, k) in [(1.2e7, 444.0), (5.0e4, 0.25), (3.0e4, 3.6)] {
            var xyz = SIMD3<Double>(repeating: 0)
            var nm: Double = 360.0

            while nm <= 830.0 {
                // The band's wavelength for this point of the eye's response, and its width.
                let l = nm * 1e-9 / k
                let b = 2.0 * H * C * C / pow(l, 5) / (exp(H * C / (l * KB * t)) - 1.0)

                xyz += b * Spectrum.cmf(nm) * 1e-9 / k
                nm += 1.0
            }

            let (cVis, lnYVis) = Spectrum.blackbody(t / k)
            let y = xyz[1]
            let rgb = SIMD3<Double>(
                (3.2406 * xyz[0] - 1.5372 * xyz[1] - 0.4986 * xyz[2]) / y,
                (-0.9689 * xyz[0] + 1.8758 * xyz[1] + 0.0415 * xyz[2]) / y,
                (0.0557 * xyz[0] - 0.2040 * xyz[1] + 1.0570 * xyz[2]) / y)

            for i in 0..<3 {
                XCTAssertLessThan(abs(rgb[i] - cVis[i]), 1e-9 * max(abs(cVis[i]), 1.0), "T \(t) k \(k): \(rgb) vs \(cVis)")
            }

            let dl = log(y) - lnYVis - 4.0 * log(k)
            XCTAssertLessThan(abs(dl), 1e-9, "T \(t) k \(k): luminance off by e^\(dl)")
        }
    }

    /// The colour-temperature fit recovers a blackbody's temperature from its
    /// colour to within 3% from 2,500 to 30,000 K.
    func testColourTemperatureRoundTrip() {
        let fit = Spectrum.colourTemperatureTable()

        for t in [2600.0, 3000.0, 4500.0, 6000.0, 8000.0, 12000.0, 20000.0, 30000.0] {
            let c = Spectrum.blackbody(t).rgb
            let back = Spectrum.colourTemperature(c, fit)

            XCTAssertLessThan(abs(back / t - 1.0), 0.03, "\(t) K → \(back) K")
        }
    }

    func testColourCorrectionIsThermalWhenCoolAndRisesWithTemperature() {
        XCTAssertEqual(Spectrum.colourCorrection(1.4e4), 1.0)
        XCTAssertEqual(Spectrum.colourCorrection(2.9e4), 1.0)

        var last = 1.0
        var t = 3.0e4

        while t < 1.0e5 {
            let f = Spectrum.colourCorrection(t)

            XCTAssertGreaterThanOrEqual(f, last, "\(t)")
            last = f
            t *= 1.01
        }

        // The branches meet at 10⁵ K within 2%; above, f falls slowly (1.7 at 1 keV).
        let (lo, hi) = (Spectrum.colourCorrection(0.9999e5), Spectrum.colourCorrection(1.0001e5))
        XCTAssertLessThan(abs(lo / hi - 1.0), 0.02, "\(lo) \(hi)")
        let kev = Spectrum.colourCorrection(1.0 / 8.617_333e-8)
        XCTAssertLessThan(abs(kev - 1.61), 0.02, "\(kev)")
    }

    func testBlackbodyColoursAreSane() {
        let warm = Spectrum.blackbody(3000.0).rgb
        XCTAssertTrue(warm[0] > warm[1] && warm[1] > warm[2])
        let white = Spectrum.blackbody(6500.0).rgb
        XCTAssertTrue(abs(white[0] - 1.0) < 0.08 && abs(white[2] - 1.0) < 0.12, "\(white)")
        let hot = Spectrum.blackbody(30000.0).rgb

        XCTAssertTrue(hot[2] > hot[1] && hot[1] > hot[0])

        // Visible luminance rises monotonically with temperature.
        XCTAssertLessThan(Spectrum.lnLuminance(4000.0), Spectrum.lnLuminance(5000.0))

        // Rayleigh-Jeans tail: luminance ∝ T.
        let slope = (Spectrum.lnLuminance(1.0e6) - Spectrum.lnLuminance(5.0e5)) / log(2.0)

        XCTAssertLessThan(abs(slope - 1.0), 0.03, "\(slope)")
        XCTAssertLessThan(abs(Spectrum.bvToKelvin(0.656) - 5800.0), 250.0)
    }
}
