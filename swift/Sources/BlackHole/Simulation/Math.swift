// Vector shorthands and small helpers used throughout the app.
import simd

typealias D2 = SIMD2<Double>
typealias D3 = SIMD3<Double>
typealias D4 = SIMD4<Double>   // (t, x, y, z)

/// a, moved towards b by t
func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

/// x, kept within a…b
func clamp(_ x: Double, _ a: Double, _ b: Double) -> Double { min(max(x, a), b) }
