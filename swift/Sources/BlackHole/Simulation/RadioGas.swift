// The radio view's simulated gas as the app runs it: which saved state it starts from, how fast it goes, and the moment shown.
import Foundation
import KerrPhysics
import Metal

/// The gas (GRMHD) is stepped a little each frame. A whole step takes many frames, so the picture is of a moment between the last two
/// whole ones, and runs on evenly from one to the next.
final class RadioGas {
    let sim: GRMHD, views: [MTLTexture]
    private var past: MTLBuffer, recent: MTLBuffer, spare: MTLBuffer
    private var tPast: Double, tRecent: Double, next: Double?   // the moments they are of; next: spare's, once it is made
    private(set) var shownAt: Double, rate = 1.0                // M; M a second
    private var worked = 0.0, density: Double                   // seconds spent on the step under way
    let settled: Double                                         // when the gas will have got used to this hole

    /// The saved state nearest to this spin, by way of the same turning sense, moved to this hole
    init?(dev: MTLDevice, spin: Double, charge: Double, states: URL = resource("GasGR").appendingPathComponent("states")) {
        let files = (try? FileManager.default.contentsOfDirectory(at: states, includingPropertiesForKeys: nil)) ?? []
        let near = files.compactMap { f in Double(f.deletingPathExtension().lastPathComponent).map { (f, abs($0 - spin)) } }.min { $0.1 < $1.1 }
        guard let near, let data = try? Data(contentsOf: near.0), let found = GRMHD.unpack(data, dev: dev) else { return nil }

        let same = abs(found.a - spin) < 1e-3 && abs(found.q - charge) < 1e-3
        guard let s = same ? found : GRMHD.adapt(found, a: spin, q: charge) else { return nil }

        s.pace(most: 6)
        guard s.timePieces() else { return nil }
        sim = s
        views = s.makeViews()
        settled = s.t + (same ? 0 : 1000)
        func room() -> MTLBuffer { dev.makeBuffer(length: s.prim.length, options: .storageModePrivate)! }
        past = room()
        recent = room()
        spare = room()
        tPast = s.t
        tRecent = s.t
        shownAt = s.t
        density = s.midDensity(5)

        let cb = s.queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!

        for x in [past, recent] { b.copy(from: s.prim, sourceOffset: 0, to: x, destinationOffset: 0, size: x.length) }
        b.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
    }

    /// A frame's worth of simulating, and the picture's clock on by dt seconds, at most `speed` M a second. False if the gas went bad
    func tick(budget: Double, dt: Double, speed: Double) -> Bool {
        shownAt = min(shownAt + dt * min(speed, rate), tRecent)

        if shownAt >= tRecent, let t = next {   // on to the next stretch
            (past, recent, spare) = (recent, spare, past)
            (tPast, tRecent, next) = (tRecent, t, nil)
        }
        guard next == nil else { return true }   // (far enough ahead)

        worked += dt

        return sim.tick(budget: budget, keep: spare) { [weak self] in
            guard let self else { return }

            let span = sim.t - tRecent

            // (a little slower than it is simulated, so the picture never has to wait)
            rate += 0.2 * (0.95 * span / max(worked, 1e-3) - rate)
            worked = 0
            next = sim.t
            density += (sim.midDensity(5) - density) * min(span / 2000, 1)   // (the torus drains slowly: the plasma's scale follows its mean)
        }
    }

    /// How the shader is to read it: n_e0 as the formulas' flow has it, n ∝ r^−1.1, met at 5 M on average over time
    func how(ne0: Double, rHigh: Double, rLow: Double) -> GRMHD.Shown {
        var h = sim.shown

        h.density = Float(ne0 * pow(5, -1.1) / density * Synchrotron.mp)
        h.rHigh = Float(rHigh)
        h.rLow = Float(rLow)
        return h
    }

    func show(_ e: MTLComputeCommandEncoder) {
        sim.show(e, from: past, to: recent, tRecent > tPast ? (shownAt - tPast) / (tRecent - tPast) : 1, into: views)
    }
}
