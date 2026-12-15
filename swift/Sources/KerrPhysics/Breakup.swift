// An apple pulled apart by tides: the stretching it can stand, and how its pieces drift apart once they fall freely.
import Foundation
import simd

public enum Breakup {
    /// A middling apple, 8 cm across; it floats in water with about a seventh of it showing
    public static let radius = 0.04, density = 850.0   // m, kg/m³

    /// What its flesh stands before it parts, Pa: fresh Braeburns, pulled (Tu & De Baerdemaeker 1996, Int. Agrophysics 10, 97, fig. 4;
    /// other kinds, and old ones, stand half of it)
    public static let strength = 1.3e5

    /// The stretching, M⁻², that breaks a piece reaching `size` metres from its middle. Neighbours are drawn apart at λ ξ (λ the tidal
    /// tensor's strongest pull), so the pull across its middle is ∫ρ λ ξ dξ = ½ ρ λ L². (A bar's; a ball's differs by a factor of order
    /// one. Its own gravity is nothing beside this, and small pieces are taken to be no stronger than large ones)
    public static func limit(size: Double, mSun: Double) -> Double {
        let time = mSun * 4.925_490_947e-6   // (an M, in seconds)
        return 2 * strength / (density * size * size) * time * time
    }

    /// How far pieces have drifted apart since they came loose, at rest to each other: a piece that was at ξ from the middle is at
    /// `place`·ξ, along axes carried with the fall. Geodesic deviation, d²ξ/dτ² = −E ξ: exact for separations small beside the curvature
    public struct Drift {
        public var place = matrix_identity_double3x3, speed = simd_double3x3(0)

        public init() {}

        /// On by h of proper time, over which the tidal tensor goes evenly from e0 to e1 (RK4)
        public mutating func step(_ e0: simd_double3x3, _ e1: simd_double3x3, _ h: Double) {
            let em = 0.5 * (e0 + e1)
            let v1 = speed, a1 = -1 * (e0 * place)
            let v2 = speed + (h / 2) * a1, a2 = -1 * (em * (place + (h / 2) * v1))
            let v3 = speed + (h / 2) * a2, a3 = -1 * (em * (place + (h / 2) * v2))
            let v4 = speed + h * a3, a4 = -1 * (e1 * (place + h * v3))

            place += (h / 6) * (v1 + 2 * v2 + 2 * v3 + v4)
            speed += (h / 6) * (a1 + 2 * a2 + 2 * a3 + a4)
        }
    }
}
