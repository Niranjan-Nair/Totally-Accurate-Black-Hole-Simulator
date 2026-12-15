// Ported from src/transfer.rs.
import Foundation

/// The radiative-transfer quadrature used along each ray in trace.frag, in Swift
/// so it can be tested. The ray is followed from the camera outwards (back in
/// time), gathering radiance front to back: `glow` is what has reached the camera,
/// `clear` the transmittance to the current point.
///
/// Each segment between two samples takes the absorption coefficient as varying
/// exponentially along the path (Δτ is the logarithmic mean of the ends times the
/// length: exact in an atmosphere whose density falls off exponentially, and,
/// unlike the trapezoid rule, it does not smear opaque gas half a step towards the
/// camera at an unresolved surface) and the source function as linear in optical
/// depth, for which the formal solution is exact:
///   ∫₀^Δτ S(t) e^{−t} dt = S_a (1 − e^{−Δτ}) + (S_b − S_a) (1 − e^{−Δτ}(1 + Δτ)) / Δτ,
/// with a the near end and b the far end (Olson & Kunasz 1987; the "linear"
/// short-characteristics scheme of GRRT codes, e.g. Prather et al. 2023).
public enum Transfer {
    /// One segment: absorption α and source S at the near and far ends, and its length.
    public static func segment(glow: inout Double, clear: inout Double, a0: Double, s0: Double, a1: Double, s1: Double, len: Double) {
        let dt = logMean(a0, a1) * len

        if dt <= 0.0 {
            return
        }

        let e = exp(-dt)

        if dt > 1.0 {
            // Unresolved: one step crosses a whole optical depth, typically from empty
            // space into opaque gas. Linear interpolation would credit the empty end;
            // the light comes from where the absorption is, so weight the ends by it.
            let s = (a0 * s0 + a1 * s1) / (a0 + a1)
            glow += clear * s * (1.0 - e)
        } else {
            let lin = dt > 1e-4 ? (1.0 - e * (1.0 + dt)) / dt : 0.5 * dt
            glow += clear * (s0 * (1.0 - e) + (s1 - s0) * lin)
        }

        clear *= e
    }

    /// Logarithmic mean (b − a) / ln(b / a), zero if either is zero.
    public static func logMean(_ a: Double, _ b: Double) -> Double {
        if a <= 0.0 || b <= 0.0 {
            return 0.0
        }

        let r = b / a
        return abs(r - 1.0) < 1e-3 ? 0.5 * (a + b) : (b - a) / log(r)
    }

    /// Longest step through gas that keeps a segment's Δτ near `maxDtau`, so the
    /// surface of opaque gas is placed to within a fraction of a step.
    public static func tauLimitedStep(_ step: Double, alpha: Double, maxDtau: Double, floor: Double) -> Double {
        alpha > 0.0 ? min(step, max(maxDtau / alpha, floor)) : step
    }
}
