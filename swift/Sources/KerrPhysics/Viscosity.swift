// Ported from src/viscosity.rs.
import Foundation

/// Shakura–Sunyaev α viscosity in the gas simulation (hydro.frag), in Swift so it
/// can be tested. Only the r–φ shear stress is kept, as in thin-disk theory: it
/// carries angular momentum outwards through each radial face at the rate
///   T = −ν Σ r³ dΩ/dr  (per radian), with ν = α c_s H = α c_s² / Ω,
/// which lets gas spiral inwards while the angular momentum spreads out (Shakura &
/// Sunyaev 1973; Lynden-Bell & Pringle 1974). hydro.frag adds the same flux, per
/// unit length of face, to its angular-momentum flux.
public enum Viscosity {
    /// Viscous angular-momentum flux through a face at `rf`, per unit length of face
    /// (that is, T / rf): −ν Σ rf² dΩ/dr, from the two neighbouring cells.
    public static func faceFlux(alpha: Double, cs: Double, omF: Double, sigL: Double, sigR: Double,
                                omL: Double, omR: Double, rL: Double, rR: Double, rf: Double) -> Double {
        let nu = alpha * cs * cs / omF
        let dom = (omR - omL) / (rR - rL)

        return -nu * 0.5 * (sigL + sigR) * rf * rf * dom
    }
}
