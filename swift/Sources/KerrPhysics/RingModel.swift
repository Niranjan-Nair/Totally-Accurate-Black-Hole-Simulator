import Foundation

/// The polarised ring of Narayan et al. 2021 (ApJ 912, 35; arXiv:2105.01804), by the equations of their § 2: gas at radius `R` in the plane of
/// a hole with no spin, seen from `inclination`, with the light's bending by Beloborodov's (2002) approximation. A published answer for
/// the direction of polarisation, worked out another way than the renderer's, to check its ticks against (`--ringcheck`).
public enum RingModel {
    /// Gas moving at `beta` (c) and with its field, in its own frame, at angles `chi` and `eta` in the ring's plane: radians from outwards
    /// towards anticlockwise round the ring. φ: the place round the ring, anticlockwise from screen right. Returns where it is seen (M, x
    /// right, y along the projected axis) and its electric vector's angle, radians anticlockwise from x.
    public static func tick(R: Double, inclination: Double, beta: Double, chi: Double, eta: Double, phi: Double) -> (at: SIMD2<Double>, angle: Double) {
        let (so, co) = (sin(inclination), cos(inclination))

        // the light's direction as it leaves, in the frame at rest there: (t, outwards, round, up)
        let cosPsi = -so * sin(phi), sinPsi = (1 - cosPsi * cosPsi).squareRoot()
        let cosAlpha = cosPsi + 2 / R * (1 - cosPsi), sinAlpha = (1 - cosAlpha * cosAlpha).squareRoot()
        let cosXi = co / sinPsi, sinXi = so * cos(phi) / sinPsi
        let k = SIMD4(1, cosAlpha, -sinXi * sinAlpha, cosXi * sinAlpha) / (1 - 2 / R).squareRoot()

        // E along k × B in the gas's frame
        let kGas = boost(k, -beta, chi), b = (x: cos(eta), y: sin(eta))
        let f = boost(SIMD4(0, -kGas[3] * b.y, kGas[3] * b.x, kGas[1] * b.y - kGas[2] * b.x), beta, chi)

        // … and at the observer, from the Walker–Penrose constant
        let x = -R * k[2] / so, y = R * max(k[3] * k[3] - co * co / (so * so) * k[2] * k[2], 0).squareRoot() * (sin(phi) < 0 ? -1 : 1)
        let k1 = R * (k[0] * f[1] - k[1] * f[0]), k2 = R * (k[2] * f[3] - k[3] * f[2])

        return (SIMD2(x, y), atan2(y * k1 - x * k2, y * k2 + x * k1))
    }

    private static func boost(_ v: SIMD4<Double>, _ beta: Double, _ chi: Double) -> SIMD4<Double> {
        let gamma = 1 / (1 - beta * beta).squareRoot(), n = (x: cos(chi), y: sin(chi)), along = n.x * v[1] + n.y * v[2]
        let more = (gamma - 1) * along + gamma * beta * v[0]

        return SIMD4(gamma * (v[0] + beta * along), v[1] + more * n.x, v[2] + more * n.y, v[3])
    }
}
