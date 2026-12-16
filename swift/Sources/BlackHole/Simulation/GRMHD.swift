// The hot gas round the hole, simulated: general-relativistic magnetohydrodynamics on the GPU (Resources/GasGR/grmhd.metal has the
// method and its sources). This drives it: the grid, the steps, and what it starts from.
import Foundation
import KerrPhysics
import Metal

final class GRMHD {
    /// As in grmhd.metal
    struct Grid {
        var n1: Int32, n2: Int32, n3: Int32, flat: Int32 = 0
        var dx1: Float, dx2: Float, dx3: Float, dt: Float = 0
        var a: Float, q2: Float, gam: Float, sigmaMax: Float = 100
        var rhoMin: Float = 1e-5, uMin: Float = 1e-7 / 3, gammaMax: Float = 20, high: Float = 0
        var wrap1: Int32 = 0, wrap2: Int32 = 0, hold: Int32 = 0, from: Int32 = 0
        var lo: Int32 = 0, hi: Int32, pad0: Int32 = 0, pad1: Int32 = 0
    }

    struct Prim { var rho: Float = 0, u: Float = 0, v1: Float = 0, v2: Float = 0, v3: Float = 0, b1: Float = 0, b2: Float = 0, b3: Float = 0 }

    let dev: MTLDevice, queue: MTLCommandQueue
    let n: (Int, Int, Int), a: Double, q: Double, gamma: Double
    var grid: Grid, cfl = 0.8
    private(set) var t = 0.0, steps = 0, gpu = 0.0, mended = 0   // mended: cells the floors stepped in for, in all
    let prim: MTLBuffer, cons: MTLBuffer
    private let half: MTLBuffer, flux: [MTLBuffer], electric: MTLBuffer, edges: MTLBuffer, radii: MTLBuffer, angles: MTLBuffer, rings: MTLBuffer, best: MTLBuffer, count: MTLBuffer
    private let stage: [String: MTLComputePipelineState]
    private let x0: Double, squeeze: Double
    var ringed: Bool { !blocks.allSatisfy { $0 == 1 } }
    private(set) var blocks: [Int], joins: [Join] = []
    private var todo: [Piece] = [], busy = false, stepping = 0.0, pieceTime = 4e-5

    /// r: from inside the horizon to the far end. squeeze: how much finer the grid is at the equator (1: the same everywhere; the h of
    /// McKinney & Gammie 2004 eq. 2). flat: a box of those sizes with no gravity, for the tests
    init(dev: MTLDevice, n: (Int, Int, Int), a: Double = 0, q: Double = 0, gamma: Double, r: (Double, Double), squeeze: Double = 1, flat: (Double, Double, Double)? = nil) throws {
        self.dev = dev
        self.n = n
        self.a = a
        self.q = q
        self.gamma = gamma
        self.squeeze = squeeze
        queue = dev.makeCommandQueue()!
        x0 = log(r.0)

        let h = flat.map { ($0.0 / Double(n.0), $0.1 / Double(n.1), $0.2 / Double(n.2)) } ?? (log(r.1 / r.0) / Double(n.0), 1 / Double(n.1), 2 * Double.pi / Double(n.2))

        grid = Grid(n1: Int32(n.0), n2: Int32(n.1), n3: Int32(n.2), flat: flat == nil ? 0 : 1, dx1: Float(h.0), dx2: Float(h.1), dx3: Float(h.2), a: Float(a), q2: Float(q * q), gam: Float(gamma), hi: Int32(n.0))

        let lib = try dev.makeLibrary(source: String(contentsOf: resource("GasGR").appendingPathComponent("grmhd.metal"), encoding: .utf8), options: nil)
        var made: [String: MTLComputePipelineState] = [:]

        for k in ["grFlux1", "grFlux2", "grFlux3", "grEdges", "grUpdate", "grRing", "grRingPhi", "grRecover", "grRate", "grConserve", "grShow", "grSave", "grPut", "grTally", "grMend"] { made[k] = try dev.makeComputePipelineState(function: lib.makeFunction(name: k)!) }

        stage = made

        let cells = (n.0 + 1) * (n.1 + 1) * n.2
        func room(_ bytes: Int, _ mode: MTLResourceOptions = .storageModePrivate) -> MTLBuffer { dev.makeBuffer(length: bytes, options: mode)! }

        prim = room(cells * 32, .storageModeShared)
        cons = room(cells * 32, .storageModeShared)
        half = room(cells * 32)
        flux = (0..<3).map { _ in room(cells * 32) }
        electric = room(cells * 12)
        edges = room(cells * 12)
        best = room(n.0 * 4, .storageModeShared)
        count = room(4, .storageModeShared)

        // where the cells' faces (even) and middles (odd) are
        radii = room((2 * n.0 + 1) * 4, .storageModeShared)
        angles = room((2 * n.1 + 1) * 16, .storageModeShared)
        rings = room((n.1 + 1) * 4, .storageModeShared)
        blocks = [Int](repeating: 1, count: n.1 + 1)

        for i in 0...(2 * n.0) { radii.contents().bindMemory(to: Float.self, capacity: 2 * n.0 + 1)[i] = flat == nil ? Float(exp(x0 + 0.5 * Double(i) * h.0)) : Float(Double(i) * 0.5 * h.0) }

        for j in 0...(2 * n.1) {
            let (th, d1, d2) = theta(0.5 * Double(j) * h.1), pole = j == 0 || j == 2 * n.1
            angles.contents().bindMemory(to: SIMD4<Float>.self, capacity: 2 * n.1 + 1)[j] = SIMD4(pole ? 0 : Float(sin(th) * sin(th)), pole ? 0 : Float(sin(th) * cos(th)), Float(d1), Float(d2))
        }

        if flat == nil {   // blocks at least as wide as the cells are high, a power of two
            for j in 0..<n.1 {
                let (th, d1, _) = theta((Double(j) + 0.5) * h.1), want = d1 * h.1 / (sin(th) * h.2)
                blocks[j] = min(1 << max(0, Int(log2(want).rounded(.up))), n.2 / 4)
            }
        }

        for j in 0...n.1 { rings.contents().bindMemory(to: Int32.self, capacity: n.1 + 1)[j] = Int32(blocks[j]) }
    }

    func index(_ i: Int, _ j: Int, _ k: Int) -> Int { (k * (n.1 + 1) + j) * (n.0 + 1) + i }
    func r(_ i: Double) -> Double { exp(x0 + i * Double(grid.dx1)) }

    /// θ at x2, and its first two slopes along x2
    func theta(_ x: Double) -> (Double, Double, Double) {
        let k = 2 * Double.pi, s = 1 - squeeze
        return (.pi * x + 0.5 * s * sin(k * x), .pi * (1 + s * cos(k * x)), -2 * .pi * .pi * s * sin(k * x))
    }

    var prims: UnsafeMutablePointer<Prim> { prim.contents().bindMemory(to: Prim.self, capacity: prim.length / 32) }
    /// what is conserved: ρu^t, energy, the momenta, then the field through the lower faces, all times √−g
    var faces: UnsafeMutablePointer<Float> { cons.contents().bindMemory(to: Float.self, capacity: cons.length / 4) }

    private func run(_ name: String, _ e: MTLComputeCommandEncoder, _ size: (Int, Int, Int)) {
        let p = stage[name]!

        e.setComputePipelineState(p)
        e.dispatchThreads(MTLSize(width: size.0, height: size.1, depth: size.2), threadsPerThreadgroup: MTLSize(width: 8, height: min(8, size.1), depth: min(4, size.2)))
    }

    private func common(_ e: MTLComputeCommandEncoder, _ g: inout Grid) {
        e.setBuffer(radii, offset: 0, index: 3)
        e.setBuffer(angles, offset: 0, index: 4)
        e.setBytes(&g, length: MemoryLayout<Grid>.stride, index: 5)
    }

    /// From the gas and the field through the faces, set by hand: the rest
    func begin() {
        let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        var g = grid

        common(e, &g)
        e.setBuffer(prim, offset: 0, index: 0)
        e.setBuffer(cons, offset: 0, index: 1)
        run("grConserve", e, n)
        recover(e, cons)
        rate(e)
        e.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        t = 0
        steps = 0
    }

    private func recover(_ e: MTLComputeCommandEncoder, _ s: MTLBuffer, _ from: Int = 0, _ to: Int? = nil) {
        var g = grid
        let to = to ?? n.0, k = (to - from, n.1, n.2)

        g.from = Int32(from)
        g.hi = Int32(to)
        common(e, &g)

        if ringed {
            e.setBuffer(s, offset: 0, index: 0)
            e.setBuffer(rings, offset: 0, index: 1)
            run("grRing", e, (k.0 + 1, n.1 + 1, n.2))
            run("grRingPhi", e, k)
        }

        e.setBuffer(prim, offset: 0, index: 0)
        e.setBuffer(s, offset: 0, index: 1)
        e.setBuffer(count, offset: 0, index: 2)
        e.setBuffer(electric, offset: 0, index: 6)
        run("grRecover", e, k)
    }

    private func rate(_ e: MTLComputeCommandEncoder) {
        e.setBuffer(prim, offset: 0, index: 0)
        e.setBuffer(rings, offset: 0, index: 1)
        e.setBuffer(best, offset: 0, index: 2)
        run("grRate", e, n)
    }

    /// The change over dt of the cells from lo up to hi, by the fluxes of the gas as `prim` has it, into `to`
    private func push(_ e: MTLComputeCommandEncoder, dt: Double, high: Bool, to: MTLBuffer, _ lo: Int = 0, _ hi: Int? = nil) {
        var g = grid
        let hi = hi ?? n.0, before = max(lo - 1, 0), across = min(hi + 1, n.0) - before   // (the edges at either end need the fluxes along them in the cells beyond)

        func from(_ i: Int) {
            g.from = Int32(i)
            common(e, &g)
        }

        g.dt = Float(dt)
        g.high = high ? 1 : 0
        g.lo = Int32(lo)
        g.hi = Int32(hi)
        e.setBuffer(prim, offset: 0, index: 0)
        e.setBuffer(high ? half : cons, offset: 0, index: 1)
        from(lo)
        e.setBuffer(flux[0], offset: 0, index: 2)
        run("grFlux1", e, (hi - lo + 1, n.1, n.2))
        from(before)
        e.setBuffer(flux[1], offset: 0, index: 2)
        run("grFlux2", e, (across, n.1 + 1, n.2))
        e.setBuffer(flux[2], offset: 0, index: 2)
        run("grFlux3", e, (across, n.1, n.2))

        from(lo)
        e.setBuffer(flux[0], offset: 0, index: 1)
        e.setBuffer(flux[1], offset: 0, index: 2)
        e.setBuffer(flux[2], offset: 0, index: 6)
        e.setBuffer(edges, offset: 0, index: 7)
        e.setBuffer(electric, offset: 0, index: 8)
        run("grEdges", e, (hi - lo + 1, n.1 + 1, n.2))
        e.setBuffer(prim, offset: 0, index: 0)
        e.setBuffer(cons, offset: 0, index: 8)
        e.setBuffer(to, offset: 0, index: 9)
        run("grUpdate", e, (hi - lo + 1, n.1 + 1, n.2))
        recover(e, to, lo, hi)
    }

    // ── each shell at its own pace (grmhd.metal says how) ──

    /// Where one shell meets the next: what the outer one's first cells were before its step and are after it, the inner one's last cells, and
    /// what crossed between them
    final class Join {
        let i: Int, old: MTLBuffer, new: MTLBuffer, inside: MTLBuffer, tally: MTLBuffer

        init(_ dev: MTLDevice, _ i: Int, _ ring: Int) {
            self.i = i
            func room(_ b: Int) -> MTLBuffer { dev.makeBuffer(length: b * ring, options: .storageModePrivate)! }
            old = room(4 * 64)
            new = room(4 * 64)
            inside = room(4 * 64)
            tally = room(28)
        }
    }

    private struct Strip { var i0: Int32, width: Int32 = 4, keep: Int32 = 0, pad: Int32 = 0, w: Float = 0 }

    private func save(_ e: MTLComputeCommandEncoder, _ i: Int, _ to: MTLBuffer) {
        var g = grid, q = Strip(i0: Int32(i))

        common(e, &g)
        e.setBytes(&q, length: MemoryLayout<Strip>.stride, index: 6)
        e.setBuffer(prim, offset: 0, index: 0)
        e.setBuffer(cons, offset: 0, index: 1)
        e.setBuffer(to, offset: 0, index: 2)
        run("grSave", e, (4, n.1 + 1, n.2))
    }

    /// Cells from i on as they were w of the way from a to b, with the field through their faces into s; keep: but not through the first
    private func put(_ e: MTLComputeCommandEncoder, _ i: Int, _ a: MTLBuffer, _ b: MTLBuffer, _ w: Double, into s: MTLBuffer, keep: Bool) {
        var g = grid, q = Strip(i0: Int32(i), keep: keep ? 1 : 0, w: Float(w))

        common(e, &g)
        e.setBytes(&q, length: MemoryLayout<Strip>.stride, index: 6)
        e.setBuffer(prim, offset: 0, index: 0)
        e.setBuffer(s, offset: 0, index: 1)
        e.setBuffer(a, offset: 0, index: 2)
        e.setBuffer(b, offset: 0, index: 7)
        e.setBuffer(electric, offset: 0, index: 8)
        run("grPut", e, (4, n.1 + 1, n.2))
    }

    private func tally(_ e: MTLComputeCommandEncoder, _ j: Join, _ w: Double) {
        var g = grid, q = Strip(i0: Int32(j.i), w: Float(w))

        common(e, &g)
        e.setBytes(&q, length: MemoryLayout<Strip>.stride, index: 6)
        e.setBuffer(j.tally, offset: 0, index: 0)
        e.setBuffer(flux[0], offset: 0, index: 1)
        e.setBuffer(edges, offset: 0, index: 2)
        run("grTally", e, (n.1 + 1, n.2, 1))
    }

    /// A piece of a step, and about how much work it is (columns of cells, each way through)
    private typealias Piece = (cost: Double, work: (MTLComputeCommandEncoder) -> Void)

    /// Shell k through dt, and all inside it, in pieces; f: how far its surroundings' own step, twice as long, has got
    private func pieces(shell k: Int, dt: Double, f: Double = 0) -> [Piece] {
        let inner = k > 0 ? joins[k - 1] : nil, outer = k < joins.count ? joins[k] : nil, lo = inner?.i ?? 0, hi = outer?.i ?? n.0, first = inner == nil ? 0 : lo - 3

        var all: [Piece] = [(Double(hi - first) + 4, { [unowned self] e in
            if let o = outer { put(e, o.i, o.old, o.new, f, into: cons, keep: true) }

            if let j = inner {
                save(e, lo, j.old)
                save(e, lo - 4, j.inside)
            }

            push(e, dt: 0.5 * dt, high: false, to: half, first, hi)
            if let o = outer { put(e, o.i, o.old, o.new, f + 0.25, into: half, keep: true) }
        }), (1.5 * Double(hi - lo) + 4, { [unowned self] e in
            push(e, dt: dt, high: true, to: cons, lo, hi)
            if let o = outer { tally(e, o, dt) }
            guard let j = inner else { return }

            tally(e, j, -dt)
            save(e, lo, j.new)
            put(e, lo - 4, j.inside, j.inside, 0, into: cons, keep: false)
        })]
        guard let j = inner else { return all }

        all += pieces(shell: k - 1, dt: 0.5 * dt) + pieces(shell: k - 1, dt: 0.5 * dt, f: 0.5)
        all.append((4, { [unowned self] e in
            put(e, lo, j.old, j.new, 1, into: cons, keep: true)

            var g = grid, q = Strip(i0: Int32(lo))

            common(e, &g)
            e.setBytes(&q, length: MemoryLayout<Strip>.stride, index: 6)
            e.setBuffer(j.tally, offset: 0, index: 0)
            e.setBuffer(cons, offset: 0, index: 1)
            run("grMend", e, (n.1 + 1, n.2, 1))
            recover(e, cons, lo, lo + 1)
        }))
        return all
    }

    /// Shells twice as far out each, from where the light's crossing time of a cell has doubled (r ≈ 2 M), as many as `most`
    func pace(most: Int) {
        joins = []

        var r = 2.2

        while joins.count < most - 1 {
            let i = Int(((log(r) - x0) / Double(grid.dx1)).rounded())

            if i >= n.0 - 8 { break }
            if i >= (joins.last?.i ?? 0) + 8 { joins.append(Join(dev, i, (n.1 + 1) * n.2)) }
            r *= 2
        }
    }

    /// The longest outermost step that suits every shell's fastest cell; nil if the gas went bad
    private func allowed() -> Double? {
        let rates = best.contents().bindMemory(to: Float.self, capacity: n.0)
        var fastest = 0.0, k = joins.count

        for i in (0..<n.0).reversed() {
            if k > 0, i < joins[k - 1].i { k -= 1 }
            guard rates[i].isFinite, rates[i] > 0 else { return nil }
            fastest = max(fastest, Double(rates[i]) * pow(0.5, Double(joins.count - k)))
        }

        return 0.95 * cfl / fastest   // (a little shorter, as the rates are those before the step)
    }

    private func measure(_ e: MTLComputeCommandEncoder) {
        var g = grid

        common(e, &g)
        rate(e)
    }

    /// On by `span`, waiting for it; false if it went bad
    @discardableResult func advance(by span: Double, most: Int = .max) -> Bool {
        let end = t + span
        var taken = 0

        while t < end - 1e-9 * max(end, 1), taken < most {
            guard let allowed = allowed() else { return false }

            let whole = max(Int(((end - t) / allowed).rounded(.up)), 1), m = min(whole, joins.isEmpty ? 8 : 1, most - taken), dt = min(allowed, (end - t) / Double(whole))
            let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!

            memset(best.contents(), 0, best.length)
            count.contents().storeBytes(of: 0, as: UInt32.self)
            for _ in 0..<m { for p in pieces(shell: joins.count, dt: dt) { p.work(e) } }

            measure(e)
            e.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            gpu += cb.gpuEndTime - cb.gpuStartTime
            mended += Int(count.contents().load(as: UInt32.self))
            t += Double(m) * dt
            steps += m
            taken += m
        }

        return true
    }

    /// How long a piece of the work takes with nothing else going on, from a few steps. False if the gas went bad
    func timePieces() -> Bool {
        guard advance(by: 1e9, most: 1) else { return false }   // (the first wakes the GPU up)

        let before = gpu, count = 4
        guard advance(by: 1e9, most: count) else { return false }

        pieceTime = (gpu - before) / (Double(count) * pieces(shell: joins.count, dt: 0).map { $0.cost }.reduce(0, +))
        return true
    }

    /// The app's way: about `budget` seconds of GPU work more, without waiting for it; nothing if the last is still under way. At the end of a whole step
    /// the gas is copied to `keep`, and then `done` called. False if the gas went bad
    func tick(budget: Double, keep: MTLBuffer, done: @escaping () -> Void) -> Bool {
        guard !busy else { return true }

        if todo.isEmpty {
            guard let dt = allowed() else { return false }

            todo = pieces(shell: joins.count, dt: dt)
            stepping = dt
            memset(best.contents(), 0, best.length)
        }

        let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        var cost = 0.0

        repeat {
            let p = todo.removeFirst()

            p.work(e)
            cost += p.cost
        } while !todo.isEmpty && (cost + todo[0].cost) * pieceTime < budget

        let last = todo.isEmpty

        if last { measure(e) }
        e.endEncoding()

        if last {
            let b = cb.makeBlitCommandEncoder()!

            b.copy(from: prim, sourceOffset: 0, to: keep, destinationOffset: 0, size: prim.length)
            b.endEncoding()
        }

        busy = true
        cb.addCompletedHandler { [weak self] cb in
            let took = cb.gpuEndTime - cb.gpuStartTime

            DispatchQueue.main.async {
                guard let self else { return }

                self.busy = false
                self.gpu += took
                self.pieceTime = min(self.pieceTime, took / cost)   // (with the picture drawn at the same time, all of it looks slower than it is)
                guard last else { return }

                self.t += self.stepping
                self.steps += 1
                done()
            }
        }
        cb.commit()
        return true
    }

    /// Between steps: all the gas is at the same moment, so can be shown or saved
    var whole: Bool { todo.isEmpty && !busy }
}

extension GRMHD {
    /// A torus of gas (KerrPhysics Torus) in a thin surrounding of the floors' gas, with a loop of field in it or none. beta: the
    /// torus's highest gas pressure over its highest magnetic pressure, as Porth et al. 2019 § 4 have it. arrested: the loop of Narayan et al. 2022 eq. 5,
    /// which brings in enough field to fill the hole; else Porth et al.'s small one
    static func torus(dev: MTLDevice, n: (Int, Int, Int), a: Double, q: Double = 0, inner: Double, peak: Double, gamma: Double, outer: Double, squeeze: Double = 1, beta: Double?,
                      arrested: Bool = false) -> GRMHD? {
        let rh = Kerr.horizon(a: a, q: q)
        // (five and a half cells inside the horizon: none of what its edge does gets out)
        let x = log(rh), span = (log(outer) - x) / (Double(n.0) - 5.5)
        guard let s = try? GRMHD(dev: dev, n: n, a: a, q: q, gamma: gamma, r: (exp(x - 5.5 * span), outer), squeeze: squeeze) else { return nil }

        let gas = Torus(a: a, q: q, inner: inner, peak: peak, gamma: gamma)
        var seed: UInt64 = 5, top = 0.0

        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53) - 0.5
        }

        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let r = s.r(Double(i) + 0.5), th = s.theta((Double(j) + 0.5) / Double(n.1)).0
            var p = Prim(rho: s.grid.rhoMin * Float(pow(r, -1.5)), u: s.grid.uMin * Float(pow(r, -2.5)))

            if let g = gas.gas(r: r, sin: sin(th)), Float(g.rho) > p.rho {
                let z = (2 * r - q * q) / (r * r + a * a * cos(th) * cos(th))

                // (4% of noise in the pressure, to start the turbulence from)
                p = Prim(rho: Float(g.rho), u: Float(g.u * (1 + (beta == nil ? 0 : 0.04) * noise())), v1: Float(g.ut * z / (1 + z) / r), v3: Float(g.uphi))
                top = max(top, (gamma - 1) * g.u)
            }

            s.prims[s.index(i, j, k)] = p
        } } }

        if let beta {
            // the field from its potential A_φ on the cells' corners: so no line ends
            func potential(_ i: Int, _ j: Int) -> Double {
                let r = s.r(Double(i)), th = s.theta(Double(j) / Double(n.1)).0
                guard let g = gas.gas(r: r, sin: sin(th)) else { return 0 }
                return max((arrested ? g.rho * pow(r / inner * sin(th), 3) * exp(-r / 400) : g.rho) - 0.2, 0)
            }

            var A = [Double](repeating: 0, count: (n.0 + 1) * (n.1 + 1)), strongest = 0.0
            for j in 0...n.1 { for i in 0...n.0 { A[j * (n.0 + 1) + i] = potential(i, j) } }

            let h = (Double(s.grid.dx1), Double(s.grid.dx2))
            func b1(_ i: Int, _ j: Int) -> Double { (A[(j + 1) * (n.0 + 1) + i] - A[j * (n.0 + 1) + i]) / h.1 }
            func b2(_ i: Int, _ j: Int) -> Double { -(A[j * (n.0 + 1) + i + 1] - A[j * (n.0 + 1) + i]) / h.0 }

            for j in 0..<n.1 { for i in 0..<n.0 {
                let r = s.r(Double(i) + 0.5), (th, d1, _) = s.theta((Double(j) + 0.5) / Double(n.1)), S = r * r + a * a * cos(th) * cos(th), z = (2 * r - q * q) / S, gd = S * sin(th) * r * d1
                let x = 0.5 * (b1(i, j) + b1(i + 1, j)) / gd, y = 0.5 * (b2(i, j) + b2(i, j + 1)) / gd
                // (its own pressure, from the gas turning with it: b² = (B² + (B·u)²)/u^t²)
                let p = s.prims[s.index(i, j, 0)], s2 = sin(th) * sin(th), g13 = -a * s2 * (1 + z) * r, l1 = (1 + z) * r * r * Double(p.v1) + g13 * Double(p.v3), l2 = S * d1 * d1 * Double(p.v2)
                let g = gas.gas(r: r, sin: sin(th)), ut = g?.ut ?? 1, bt = x * l1 + y * l2
                strongest = max(strongest, 0.5 * ((1 + z) * r * r * x * x + S * d1 * d1 * y * y + bt * bt) / (ut * ut))
            } }

            let f = (top / beta / strongest).squareRoot()

            for k in 0..<n.2 { for j in 0...n.1 { for i in 0...n.0 {
                if j < n.1 { s.faces[8 * s.index(i, j, k) + 5] = Float(f * b1(i, j)) }
                if i < n.0 { s.faces[8 * s.index(i, j, k) + 6] = Float(f * b2(i, j)) }
            } } }

            for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
                let r = s.r(Double(i) + 0.5), (th, d1, _) = s.theta((Double(j) + 0.5) / Double(n.1)), gd = (r * r + a * a * cos(th) * cos(th)) * sin(th) * r * d1, at = s.index(i, j, k)
                s.prims[at].b1 = Float(f * 0.5 * (b1(i, j) + b1(i + 1, j)) / gd)
                s.prims[at].b2 = Float(f * 0.5 * (b2(i, j) + b2(i, j + 1)) / gd)
            } } }
        }

        s.begin()
        return s
    }
}

extension GRMHD {
    struct Fall {
        var mdot = 0.0, phi = 0.0, energy = 0.0, spin = 0.0
        /// The field on the hole in units of what falls in, Φ/√Ṁ (Gaussian units, as in Tchekhovskoy et al. 2011: ~50 is arrested), and the
        /// energy that comes out for each unit of mass
        var arrest: Double { phi * (4 * .pi).squareRoot() / max(mdot, 1e-30).squareRoot() }
        var efficiency: Double { 1 - energy / max(mdot, 1e-30) }
    }

    /// What goes in through the sphere nearest r: mass, energy, angular momentum, and half the field's flux through it, ½∫|B^r|
    func fall(at radius: Double) -> Fall {
        let i = min(max(Int((log(radius) - x0) / Double(grid.dx1)), 0), n.0 - 1), r = self.r(Double(i) + 0.5), area = Double(grid.dx2 * grid.dx3)
        var f = Fall()

        for j in 0..<n.1 {
            let (th, d1, _) = theta((Double(j) + 0.5) / Double(n.1)), s2 = sin(th) * sin(th), S = r * r + a * a * cos(th) * cos(th), z = (2 * r - q * q) / S
            let gd = S * sin(th) * r * d1, g11 = (1 + z) * r * r, g13 = -a * s2 * (1 + z) * r, g22 = S * d1 * d1, g33 = s2 * (S + a * a * s2 * (1 + z)), al = 1 / (1 + z).squareRoot()

            for k in 0..<n.2 {
                let p = prims[index(i, j, k)], v = (Double(p.v1), Double(p.v2), Double(p.v3)), b = (Double(p.b1), Double(p.b2), Double(p.b3))
                let l1 = g11 * v.0 + g13 * v.2, l2 = g22 * v.1, l3 = g13 * v.0 + g33 * v.2, gam = (1 + v.0 * l1 + v.1 * l2 + v.2 * l3).squareRoot(), ut = gam / al
                let u1 = v.0 - gam * al * z / r, lt = -gam * al + al * al * z / r * l1, bt = b.0 * l1 + b.1 * l2 + b.2 * l3
                let b1 = (b.0 + bt * u1) / ut, bl = (g11 * b.0 + g13 * b.2, g22 * b.1, g13 * b.0 + g33 * b.2)
                let b2 = (b.0 * bl.0 + b.1 * bl.1 + b.2 * bl.2 + bt * bt) / (ut * ut), w = Double(p.rho) + gamma * Double(p.u) + b2
                let lbt = (z * r * b.0 - a * z * s2 * b.2 + bt * lt) / ut, lb3 = (bl.2 + bt * l3) / ut

                f.mdot -= Double(p.rho) * u1 * gd * area
                f.energy += (w * u1 * lt - b1 * lbt) * gd * area
                f.spin -= (w * u1 * l3 - b1 * lb3) * gd * area
                f.phi += 0.5 * abs(b.0) * gd * area
            }
        }

        return f
    }

    /// What the grid is: enough to make it again
    private var shape: [Double] {
        [Double(n.0), Double(n.1), Double(n.2), a, q, gamma, r(0), r(Double(n.0)), squeeze, Double(grid.rhoMin), Double(grid.uMin), t]
    }

    func save(_ url: URL) throws {
        var d = shape.withUnsafeBytes { Data($0) }

        d.append(Data(bytes: prim.contents(), count: prim.length))
        d.append(Data(bytes: cons.contents(), count: cons.length))
        try d.write(to: url, options: .atomic)
    }

    /// A saved gas, to go on from
    static func load(_ url: URL, dev: MTLDevice) -> GRMHD? {
        guard let d = try? Data(contentsOf: url), d.count > 96 else { return nil }
        if d.count < 8_000_000, let s = unpack(d, dev: dev) { return s }   // (a packed one)

        let o = d.withUnsafeBytes { b in (0..<12).map { b.loadUnaligned(fromByteOffset: 8 * $0, as: Double.self) } }
        guard o[0] >= 8, o[0] < 2000, o[1] >= 8, o[1] < 2000, o[2] >= 4, o[2] < 2000,
              let s = try? GRMHD(dev: dev, n: (Int(o[0]), Int(o[1]), Int(o[2])), a: o[3], q: o[4], gamma: o[5], r: (o[6], o[7]), squeeze: o[8]), d.count == 96 + s.prim.length + s.cons.length else { return nil }

        s.grid.rhoMin = Float(o[9])
        s.grid.uMin = Float(o[10])
        d.withUnsafeBytes {
            s.prim.contents().copyMemory(from: $0.baseAddress! + 96, byteCount: s.prim.length)
            s.cons.contents().copyMemory(from: $0.baseAddress! + 96 + s.prim.length, byteCount: s.cons.length)
        }
        s.begin()
        s.t = o[11]
        return s
    }

    /// As in 08-trace-gas.metal
    struct Shown {
        var n1: Float, n2: Float, x0: Float, dx1: Float
        var squeeze: Float, density: Float = 0, rMax: Float = 40, sigma: Float = 1
        var gam: Float, polarity: Float = 1, step: Float = 0.03, pad: Float = 0
        var rHigh: Float = 40, rLow: Float = 10, pad1: Float = 0, pad2: Float = 0
    }

    var shown: Shown { Shown(n1: Float(n.0), n2: Float(n.1), x0: Float(x0), dx1: grid.dx1, squeeze: Float(squeeze), gam: grid.gam) }

    /// The gas as textures for the picture, w of the way from one saved moment to the next (the same one twice: as it was then)
    func show(_ e: MTLComputeCommandEncoder, from a: MTLBuffer, to b: MTLBuffer, _ w: Double, into views: [MTLTexture]) {
        var g = grid, w = Float(w)

        common(e, &g)
        e.setBuffer(a, offset: 0, index: 0)
        e.setBuffer(b, offset: 0, index: 1)
        e.setBytes(&w, length: 4, index: 2)
        e.setTexture(views[0], index: 0)
        e.setTexture(views[1], index: 1)
        run("grShow", e, n)
    }

    func makeViews() -> [MTLTexture] {
        let d = MTLTextureDescriptor()

        d.textureType = .type3D
        d.pixelFormat = .rgba16Float
        (d.width, d.height, d.depth) = n
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        return (0..<2).map { _ in dev.makeTexture(descriptor: d)! }
    }

    /// The same gas round another hole: each cell's as far from the new horizon, in ln r, as it was from the old one. The field's flux through
    /// the faces is carried over as it is (through those across θ and φ, by the cells' width), so field lines still close. It then takes a while to settle
    static func adapt(_ s: GRMHD, a: Double, q: Double) -> GRMHD? {
        let x = log(Kerr.horizon(a: a, q: q)), outer = s.r(Double(s.n.0)), span = (log(outer) - x) / (Double(s.n.0) - 5.5)
        guard let o = try? GRMHD(dev: s.dev, n: s.n, a: a, q: q, gamma: s.gamma, r: (exp(x - 5.5 * span), outer), squeeze: s.squeeze) else { return nil }

        let wide = s.grid.dx1 / o.grid.dx1

        o.grid.rhoMin = s.grid.rhoMin
        o.grid.uMin = s.grid.uMin
        o.prim.contents().copyMemory(from: s.prim.contents(), byteCount: s.prim.length)
        o.cons.contents().copyMemory(from: s.cons.contents(), byteCount: s.cons.length)
        for c in stride(from: 0, to: o.cons.length / 4, by: 8) {
            o.faces[c + 6] *= wide
            o.faces[c + 7] *= wide
        }

        o.centreField()
        o.begin()
        o.t = s.t
        return o
    }

    /// The density at the equator r out, averaged round: what the picture's plasma is scaled by
    func midDensity(_ r: Double) -> Double {
        let i = min(max(Int((log(r) - x0) / Double(grid.dx1)), 0), n.0 - 1)
        return (0..<n.2).map { Double(prims[index(i, n.1 / 2, $0)].rho + prims[index(i, n.1 / 2 - 1, $0)].rho) }.reduce(0, +) / Double(2 * n.2)
    }
}

extension GRMHD {
    /// The field at the cells' middles, from that through their faces
    func centreField() {
        for j in 0..<n.1 { for i in 0..<n.0 {
            let r = self.r(Double(i) + 0.5), (th, d1, _) = theta((Double(j) + 0.5) / Double(n.1)), half = Float(0.5 / ((r * r + a * a * cos(th) * cos(th)) * sin(th) * r * d1))

            for k in 0..<n.2 {
                let c = index(i, j, k)

                prims[c].b1 = half * (faces[8 * c + 5] + faces[8 * index(i + 1, j, k) + 5])
                prims[c].b2 = half * (faces[8 * c + 6] + faces[8 * index(i, j + 1, k) + 6])
                prims[c].b3 = half * (faces[8 * c + 7] + faces[8 * index(i, j, (k + 1) % n.2) + 7])
            }
        } }
    }

    private static let fine = (rho: 0.005, heat: 0.01, v: 0.003, field: 0.01)   // how finely each is kept: ln, ln, asinh of the speed, and of the field at that radius

    /// How much coarser the potential may be rounded than at the pole, at edge x2 (the flux near the axis is small)
    private func slack(_ x: Double) -> Double { max(sin(theta(x).0), 0.5 * sin(theta(1 / Double(n.1)).0)) }

    /// The steps A₃ and A₂ are rounded to at each radius, before `slack`: a little of the change in them, from cell to cell, that is the field
    private func roundings() -> [(Double, Double)] {
        let h = (Double(grid.dx1), Double(grid.dx2), Double(grid.dx3))

        let sizes = (0..<n.0).map { i -> [Double] in
            var sum = [0.0, 0.0, 0.0]

            for k in 0..<n.2 { for j in 0..<n.1 { for c in 0..<3 { sum[c] += pow(Double(faces[8 * index(i, j, k) + 5 + c]), 2) } } }
            return sum.map { max(($0 / Double(n.1 * n.2)).squareRoot(), 1e-30) }
        }

        // (an edge at i is between cells i − 1 and i: the finer of what they need)
        return (0...n.0).map { i in
            let near = [max(i - 1, 0), min(i, n.0 - 1)].map { c in (min(sizes[c][0] * h.1, sizes[c][1] * h.0), min(sizes[c][0] * h.2, sizes[c][2] * h.0)) }
            return (GRMHD.fine.field * min(near[0].0, near[1].0), GRMHD.fine.field * min(near[0].1, near[1].1))
        }
    }

    /// Small enough to ship (~2 MB): the gas to about half a per cent, and the field by its vector potential, so that however it is rounded its lines
    /// still close: √−g B¹ = ∂₂A₃ − ∂₃A₂, √−g B² = −∂₁A₃, √−g B³ = ∂₁A₂ (A₁ = 0)
    func packed() -> Data {
        var w = Packing.Writer()
        let size = (0..<n.1).map { j -> (Double, Double) in
            let (th, d1, _) = theta((Double(j) + 0.5) / Double(n.1))
            return (d1, sin(th))
        }

        func field(_ n: (Int, Int, Int), _ f: (Int, Int, Int) -> Double) {
            var q = [Int32](repeating: 0, count: n.0 * n.1 * n.2)
            for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 { q[(k * n.1 + j) * n.0 + i] = Int32(f(i, j, k).rounded()) } } }
            Packing.pack(q, n, into: &w)
        }

        func at(_ i: Int, _ j: Int, _ k: Int) -> Prim { prims[index(i, j, k)] }

        field(n) { i, j, k in log(Double(at(i, j, k).rho)) / GRMHD.fine.rho }
        field(n) { i, j, k in log(Double(at(i, j, k).u / at(i, j, k).rho)) / GRMHD.fine.heat }
        field(n) { i, j, k in asinh(Double(at(i, j, k).v1) * self.r(Double(i) + 0.5)) / GRMHD.fine.v }
        field(n) { i, j, k in asinh(Double(at(i, j, k).v2) * self.r(Double(i) + 0.5) * size[j].0) / GRMHD.fine.v }
        field(n) { i, j, k in asinh(Double(at(i, j, k).v3) * self.r(Double(i) + 0.5) * size[j].1) / GRMHD.fine.v }

        let h = (Double(grid.dx1), Double(grid.dx2)), m = (n.0 + 1, n.1 + 1, n.2)
        var a3 = [Double](repeating: 0, count: m.0 * m.1 * m.2), a2 = a3

        for k in 0..<n.2 { for j in 0...n.1 {
            let row = (k * m.1 + j) * m.0

            if j > 0 { a3[row] = a3[row - m.0] + h.1 * Double(faces[8 * index(0, j - 1, k) + 5]) }

            for i in 0..<n.0 {
                a3[row + i + 1] = a3[row + i] - h.0 * Double(faces[8 * index(i, j, k) + 6])
                a2[row + i + 1] = j < n.1 ? a2[row + i] + h.0 * Double(faces[8 * index(i, j, k) + 7]) : 0
            }
        } }

        let unit = roundings(), s3 = (0...n.1).map { slack(Double($0) / Double(n.1)) }, s2 = (0...n.1).map { slack((Double($0) + 0.5) / Double(n.1)) }

        field(m) { i, j, k in a3[(k * m.1 + j) * m.0 + i] / (unit[i].0 * s3[j]) }
        field(m) { i, j, k in a2[(k * m.1 + j) * m.0 + i] / (unit[i].1 * s2[j]) }
        w.finish()

        var d = (shape + unit.flatMap { [$0.0, $0.1] }).withUnsafeBytes { Data($0) }
        d.append(contentsOf: w.bytes)
        return d
    }

    static func unpack(_ d: Data, dev: MTLDevice) -> GRMHD? {
        guard d.count > 96 else { return nil }

        func number(_ i: Int) -> Double { d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8 * i, as: Double.self) } }

        let o = (0..<12).map(number)
        guard o[0] >= 8, o[0] < 2000, o[1] >= 8, o[1] < 2000, o[2] >= 4, o[2] < 2000 else { return nil }

        let n = (Int(o[0]), Int(o[1]), Int(o[2])), head = 12 + 2 * (n.0 + 1)
        guard d.count > 8 * head else { return nil }

        let unit = (0...n.0).map { (number(12 + 2 * $0), number(13 + 2 * $0)) }
        guard let s = try? GRMHD(dev: dev, n: n, a: o[3], q: o[4], gamma: o[5], r: (o[6], o[7]), squeeze: o[8]) else { return nil }

        var r = Packing.Reader([UInt8](d.dropFirst(8 * head)))
        let gas = (0..<5).map { _ in Packing.unpack(n, from: &r) }, m = (n.0 + 1, n.1 + 1, n.2), q3 = Packing.unpack(m, from: &r), q2 = Packing.unpack(m, from: &r)
        let h = (1 / Double(s.grid.dx1), 1 / Double(s.grid.dx2), 1 / Double(s.grid.dx3))
        let s3 = (0...n.1).map { s.slack(Double($0) / Double(n.1)) }, s2 = (0...n.1).map { s.slack((Double($0) + 0.5) / Double(n.1)) }
        let a3 = q3.indices.map { Double(q3[$0]) * unit[$0 % m.0].0 * s3[$0 / m.0 % m.1] }, a2 = q2.indices.map { Double(q2[$0]) * unit[$0 % m.0].1 * s2[$0 / m.0 % m.1] }

        s.grid.rhoMin = Float(o[9])
        s.grid.uMin = Float(o[10])

        for k in 0..<n.2 { for j in 0...n.1 {
            let (th, d1, _) = s.theta((Double(j) + 0.5) / Double(n.1)), row = (k * m.1 + j) * m.0, next = ((k + 1) % n.2 * m.1 + j) * m.0

            for i in 0...n.0 {
                let c = s.index(i, j, k), f = s.faces + 8 * c

                if j < n.1 { f[5] = Float((a3[row + m.0 + i] - a3[row + i]) * h.1 - (a2[next + i] - a2[row + i]) * h.2) }
                if i < n.0 { f[6] = Float((a3[row + i] - a3[row + i + 1]) * h.0) }
                if i < n.0 && j < n.1 { f[7] = Float((a2[row + i + 1] - a2[row + i]) * h.0) }
                guard i < n.0, j < n.1 else { continue }

                let g = (k * n.1 + j) * n.0 + i, rr = s.r(Double(i) + 0.5), rho = exp(Double(gas[0][g]) * fine.rho)

                s.prims[c] = Prim(rho: Float(rho), u: Float(rho * exp(Double(gas[1][g]) * fine.heat)), v1: Float(sinh(Double(gas[2][g]) * fine.v) / rr),
                                  v2: Float(sinh(Double(gas[3][g]) * fine.v) / (rr * d1)), v3: Float(sinh(Double(gas[4][g]) * fine.v) / (rr * sin(th))))
            }
        } }

        s.centreField()
        s.begin()
        s.t = o[11]
        return s
    }
}
