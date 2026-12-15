// A 3-D magnetised gas, step one: the local patch of a disc that turbulence grows in, by itself (the shearing box). Opt-in, and for now
// only a test (--mritest): it must reproduce the published growth of the magnetorotational instability before it goes near the app.
//
// Isothermal ideal MHD in a frame turning with the orbit at Ω (Hawley, Gammie & Balbus 1995): the gas's own velocity v, with the
// Coriolis force −2Ω×v and the tide 2qΩ²x x̂, so the orbit's shear v = −qΩx ŷ is an exact steady state (q = 3/2: Keplerian).
// Units: Ω = 1, ρ₀ = 1, c_s = 1 (so H = 1), B in units where its pressure is B²/2.
// Scheme: finite volumes, MC-limited linear reconstruction, Rusanov (local Lax–Friedrichs) fluxes, Heun's second-order steps; ∇·B kept
// down by mixed GLM cleaning (Dedner et al. 2002; Mignone & Tzeferacos 2010). Boundaries: shearing-periodic in x (a copy of the box,
// slid along the orbit by qΩL_x t, its v_y offset by qΩL_x), periodic in y and z.
import Foundation
import Metal

final class MHDBox {
    struct P { var n: SIMD4<Int32>; var L: SIMD4<Float>; var dt: Float, t: Float, q: Float, cs: Float, ch: Float, alpha: Float; var stage: Int32, va2: Float }
    let dev: MTLDevice, queue: MTLCommandQueue, step: MTLComputePipelineState
    let n: (Int, Int, Int), L: (Double, Double, Double)
    var buf: [MTLBuffer], cur = 0, t = 0.0, stepsTaken = 0, gpuTime = 0.0
    let q = 1.5, cs = 1.0
    var vAmax = 10.0   // (in c_s: the floor's cap on the Alfvén speed)

    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct P { int4 n; float4 L; float dt, t, q, cs, ch, alpha; int stage; float va2; };
    struct C { float d, mx, my, mz, bx, by, bz, psi; };
    static inline int idx(int i, int j, int k, int4 n) { return (k * n.y + j) * n.x + i; }
    // a cell, with the boundaries' rules: periodic in y and z; in x, the box's neighbour along the orbit, slid by qΩL_x t
    static C at(device const C *U, int i, int j, int k, constant P &p) {
        int4 n = p.n; k = (k % n.z + n.z) % n.z;
        float shift = 0.0, dvy = 0.0;
        if (i < 0) { i += n.x; shift = p.q * p.L.x * p.t; dvy = p.q * p.L.x; }            // f(x − L_x, y) = f(x, y + qΩL_x t), v_y + qΩL_x
        else if (i >= n.x) { i -= n.x; shift = -p.q * p.L.x * p.t; dvy = -p.q * p.L.x; }
        if (shift == 0.0) { C c = U[idx(i, (j % n.y + n.y) % n.y, k, n)]; return c; }
        float s = shift / (p.L.y / float(n.y)), fl = floor(s), f = s - fl;               // (linear between the two cells it falls between)
        int j0 = ((j + int(fl)) % n.y + n.y) % n.y, j1 = (j0 + 1) % n.y;
        C a = U[idx(i, j0, k, n)], b = U[idx(i, j1, k, n)], c;
        c.d = mix(a.d, b.d, f); c.mx = mix(a.mx, b.mx, f); c.my = mix(a.my, b.my, f); c.mz = mix(a.mz, b.mz, f);
        c.bx = mix(a.bx, b.bx, f); c.by = mix(a.by, b.by, f); c.bz = mix(a.bz, b.bz, f); c.psi = mix(a.psi, b.psi, f);
        c.my += c.d * dvy;
        return c;
    }
    // primitive: (ρ, v, B, ψ) as two float4s
    struct W { float4 a, b; };   // a: ρ, vx, vy, vz; b: Bx, By, Bz, ψ
    static inline W prim(C c) { W w; float d = max(c.d, 1e-6); w.a = float4(d, c.mx / d, c.my / d, c.mz / d); w.b = float4(c.bx, c.by, c.bz, c.psi); return w; }
    static inline float4 mc(float4 l, float4 m, float4 r) {
        float4 a = m - l, b = r - m, s = min(min(2.0 * abs(a), 2.0 * abs(b)), 0.5 * abs(a + b));
        return select(float4(0.0), sign(a) * s, a * b > 0.0);
    }
    // the flux through a face whose normal is axis `ax` (0 x, 1 y, 2 z), from the two sides' primitives
    static void flux(W L, W R, int ax, constant P &p, thread float *F) {
        float cs2 = p.cs * p.cs;
        float FL[8], FR[8], UL[8], UR[8], smax = 0.0;
        for (int s = 0; s < 2; s++) {
            W w = s == 0 ? L : R; float d = w.a.x; float3 v = w.a.yzw, B = w.b.xyz;
            float vn = v[ax], Bn = B[ax], B2 = dot(B, B), pt = cs2 * d + 0.5 * B2;
            float a2 = cs2, b2 = B2 / d, cf = sqrt(0.5 * (a2 + b2 + sqrt(max((a2 + b2) * (a2 + b2) - 4.0 * a2 * Bn * Bn / d, 0.0))));
            smax = max(smax, abs(vn) + cf);
            thread float *f = s == 0 ? FL : FR; thread float *u = s == 0 ? UL : UR;
            f[0] = d * vn;
            for (int c = 0; c < 3; c++) f[1 + c] = d * v[c] * vn - B[c] * Bn + (c == ax ? pt : 0.0);
            for (int c = 0; c < 3; c++) f[4 + c] = c == ax ? 0.0 : vn * B[c] - Bn * v[c];
            f[7] = 0.0;
            u[0] = d; u[1] = d * v.x; u[2] = d * v.y; u[3] = d * v.z; u[4] = B.x; u[5] = B.y; u[6] = B.z; u[7] = w.b.w;
        }
        for (int c = 0; c < 8; c++) F[c] = 0.5 * (FL[c] + FR[c]) - 0.5 * smax * (UR[c] - UL[c]);
        // GLM: the normal field and ψ, exactly (Dedner et al. 2002, eq. 41)
        float bl = L.b[ax], br = R.b[ax], pl = L.b.w, pr = R.b.w;
        F[4 + ax] = 0.5 * (pl + pr) - 0.5 * p.ch * (br - bl);
        F[7] = p.ch * p.ch * (0.5 * (bl + br)) - 0.5 * p.ch * (pr - pl);
    }
    kernel void mhdStep(constant P &p [[buffer(0)]], device const C *U [[buffer(1)]], device const C *base [[buffer(2)]], device C *out [[buffer(3)]],
                        uint3 id [[thread_position_in_grid]]) {
        int4 n = p.n; int i = int(id.x), j = int(id.y), k = int(id.z);
        if (i >= n.x || j >= n.y || k >= n.z) return;
        float3 dx = p.L.xyz / float3(n.xyz);
        float dU[8] = {0, 0, 0, 0, 0, 0, 0, 0};
        for (int ax = 0; ax < 3; ax++) {
            int3 e = int3(ax == 0, ax == 1, ax == 2);
            W w[5];
            for (int o = -2; o <= 2; o++) w[o + 2] = prim(at(U, i + o * e.x, j + o * e.y, k + o * e.z, p));
            // faces −½ and +½
            for (int side = 0; side < 2; side++) {
                int c0 = side == 0 ? 1 : 2;   // the left cell of the face: w[c0], right w[c0+1]
                float4 sa = mc(w[c0 - 1].a, w[c0].a, w[c0 + 1].a), sb = mc(w[c0 - 1].b, w[c0].b, w[c0 + 1].b);
                float4 ta = mc(w[c0].a, w[c0 + 1].a, w[c0 + 2].a), tb = mc(w[c0].b, w[c0 + 1].b, w[c0 + 2].b);
                W L, R; L.a = w[c0].a + 0.5 * sa; L.b = w[c0].b + 0.5 * sb; R.a = w[c0 + 1].a - 0.5 * ta; R.b = w[c0 + 1].b - 0.5 * tb;
                L.a.x = max(L.a.x, 1e-6); R.a.x = max(R.a.x, 1e-6);
                float F[8]; flux(L, R, ax, p, F);
                for (int c = 0; c < 8; c++) dU[c] += (side == 0 ? 1.0 : -1.0) * F[c] / dx[ax];
            }
        }
        C u = U[idx(i, j, k, n)];
        float x = -0.5 * p.L.x + (float(i) + 0.5) * dx.x;
        // the frame's forces: Coriolis −2Ω×v and the tide 2qΩ²x (Ω = 1, along z)
        dU[1] += 2.0 * u.my + 2.0 * p.q * u.d * x;
        dU[2] += -2.0 * u.mx;
        float uu[8] = {u.d, u.mx, u.my, u.mz, u.bx, u.by, u.bz, u.psi};
        float o[8];
        for (int c = 0; c < 8; c++) o[c] = uu[c] + p.dt * dU[c];
        if (p.stage == 1) {
            C b = base[idx(i, j, k, n)];
            float bb[8] = {b.d, b.mx, b.my, b.mz, b.bx, b.by, b.bz, b.psi};
            for (int c = 0; c < 8; c++) o[c] = 0.5 * (bb[c] + o[c]);
            o[7] *= exp(-p.alpha * p.ch * p.dt / min(dx.x, min(dx.y, dx.z)));   // ψ decays (mixed GLM; once a step)
            // the magnetisation floor (as global MHD codes cap b²/ρ: McKinney & Gammie 2004): where the channel flows drain a cell, its
            // Alfvén speed would set the whole box's step; mass is added, at the gas's own velocity, to hold v_A ≤ √va2
            float b2 = o[4] * o[4] + o[5] * o[5] + o[6] * o[6], dmin = b2 / p.va2;
            if (o[0] < dmin) { float k = dmin / max(o[0], 1e-6); o[0] = dmin; o[1] *= k; o[2] *= k; o[3] *= k; }
        }
        C r; r.d = max(o[0], 1e-6); r.mx = o[1]; r.my = o[2]; r.mz = o[3]; r.bx = o[4]; r.by = o[5]; r.bz = o[6]; r.psi = o[7];
        out[idx(i, j, k, n)] = r;
    }
    """

    init(dev: MTLDevice, n: (Int, Int, Int), L: (Double, Double, Double)) throws {
        self.dev = dev; queue = dev.makeCommandQueue()!; self.n = n; self.L = L
        let lib = try dev.makeLibrary(source: MHDBox.source, options: nil)
        step = try dev.makeComputePipelineState(function: lib.makeFunction(name: "mhdStep")!)
        let bytes = n.0 * n.1 * n.2 * 32
        buf = (0..<3).map { _ in dev.makeBuffer(length: bytes, options: .storageModeShared)! }
    }
    var cells: UnsafeMutablePointer<SIMD8<Float>> { buf[cur].contents().bindMemory(to: SIMD8<Float>.self, capacity: n.0 * n.1 * n.2) }
    func x(_ i: Int) -> Double { -0.5 * L.0 + (Double(i) + 0.5) * L.0 / Double(n.0) }
    func z(_ k: Int) -> Double { -0.5 * L.2 + (Double(k) + 0.5) * L.2 / Double(n.2) }
    /// fastest signal, for the time step: the shear at the box's edge plus the fast magnetosonic speed
    func maxSpeed() -> Double {
        var m = 0.0; let c = cells
        for i in 0..<(n.0 * n.1 * n.2) {
            let u = c[i], d = Double(max(u[0], 1e-6)), v = (Double(u[1]) * Double(u[1]) + Double(u[2]) * Double(u[2]) + Double(u[3]) * Double(u[3])).squareRoot() / d
            let b2 = Double(u[4] * u[4] + u[5] * u[5] + u[6] * u[6]) / d
            m = max(m, v + (cs * cs + b2).squareRoot())
        }
        return m
    }
    /// (the time step is set again every 50 steps: while the instability grows, the speeds can double within an orbit)
    func advance(by span: Double, cfl: Double = 0.3) {
        let end = t + span
        while t < end - 1e-12 {
            let dmin = min(L.0 / Double(n.0), L.1 / Double(n.1), L.2 / Double(n.2)), left = end - t
            let dt0 = cfl * dmin / maxSpeed(), steps = min(max(Int((left / dt0).rounded(.up)), 1), 50)
            chunk(dt: min(dt0, left / Double(max(Int((left / dt0).rounded(.up)), 1))), steps: steps, cfl: cfl, dmin: dmin)
        }
    }
    @discardableResult private func chunk(dt: Double, steps: Int, cfl: Double, dmin: Double) -> Double {
        let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        e.setComputePipelineState(step)
        var p = P(n: SIMD4(Int32(n.0), Int32(n.1), Int32(n.2), 0), L: SIMD4(Float(L.0), Float(L.1), Float(L.2), 0), dt: Float(dt), t: 0, q: Float(q), cs: Float(cs),
                  ch: Float(cfl * dmin / dt), alpha: 0.4, stage: 0, va2: Float(vAmax * vAmax))
        let g = MTLSize(width: n.0, height: n.1, depth: n.2), tg = MTLSize(width: min(n.0, 8), height: min(n.1, 8), depth: 4)
        for _ in 0..<steps {
            let (a, b, c) = (cur, (cur + 1) % 3, (cur + 2) % 3)
            p.t = Float(t); p.stage = 0
            e.setBytes(&p, length: MemoryLayout<P>.stride, index: 0); e.setBuffer(buf[a], offset: 0, index: 1); e.setBuffer(buf[a], offset: 0, index: 2); e.setBuffer(buf[b], offset: 0, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
            p.t = Float(t + dt); p.stage = 1
            e.setBytes(&p, length: MemoryLayout<P>.stride, index: 0); e.setBuffer(buf[b], offset: 0, index: 1); e.setBuffer(buf[a], offset: 0, index: 2); e.setBuffer(buf[c], offset: 0, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
            cur = c; t += dt
        }
        e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        stepsTaken += steps; gpuTime += cb.gpuEndTime - cb.gpuStartTime
        return cb.gpuEndTime - cb.gpuStartTime
    }
    func rms(_ c: Int) -> Double {
        var s = 0.0; let u = cells, N = n.0 * n.1 * n.2
        for i in 0..<N { s += Double(u[i][c]) * Double(u[i][c]) }
        return (s / Double(N)).squareRoot()
    }
    /// max |∇·B| dx / |B|, central differences
    func divB() -> Double {
        let u = cells; var m = 0.0, b = 1e-30
        func at(_ i: Int, _ j: Int, _ k: Int) -> SIMD8<Float> { u[(((k + n.2) % n.2) * n.1 + (j + n.1) % n.1) * n.0 + min(max(i, 0), n.0 - 1)] }
        for k in 0..<n.2 { for j in 0..<n.1 { for i in 1..<(n.0 - 1) {
            let ry: Double = (L.0 / Double(n.0)) / (L.1 / Double(n.1)), rz: Double = (L.0 / Double(n.0)) / (L.2 / Double(n.2))
            let gx: Double = Double(at(i + 1, j, k)[4] - at(i - 1, j, k)[4]) / 2
            let gy: Double = Double(at(i, j + 1, k)[5] - at(i, j - 1, k)[5]) / 2 * ry
            let gz: Double = Double(at(i, j, k + 1)[6] - at(i, j, k - 1)[6]) / 2 * rz
            let dv = gx + gy + gz
            m = max(m, abs(dv)); let c = at(i, j, k); b = max(b, Double((c[4] * c[4] + c[5] * c[5] + c[6] * c[6]).squareRoot()))
        } } }
        return m / b
    }

    /// The linear MRI with a vertical field (Balbus & Hawley 1991): a mode e^{ikz} grows at s, s⁴ + s²(κ² + 2ω_A²) + ω_A²(ω_A² − 2qΩ²) = 0,
    /// ω_A = k v_A, κ² = 2(2 − q)Ω²: fastest, (q/2)Ω = 0.75 Ω, at ω_A² = 15/16 Ω²
    static func growth(kvA w: Double, q: Double = 1.5) -> Double {
        let k2 = 2 * (2 - q), a = k2 + 2 * w * w, c = w * w * (w * w - 2 * q)
        let s2 = (-a + (a * a - 4 * c).squareRoot()) / 2
        return s2 > 0 ? s2.squareRoot() : 0
    }
    /// --mritest: one mode, k = 2π/L_z, seeded in v_x and v_y; its growth measured from the rms of B_x
    static func test(dev: MTLDevice) {
        for (vA, nz) in [(0.154, 64), (0.10, 64), (0.154, 32)] {
            let Lz = 1.0, k = 2 * Double.pi / Lz
            guard let box = try? MHDBox(dev: dev, n: (8, 8, nz), L: (Lz / 8, Lz / 8, Lz)) else { print("mritest: could not build"); return }
            let c = box.cells
            for kk in 0..<nz { for j in 0..<8 { for i in 0..<8 {
                let x = box.x(i), z = box.z(kk), eps = 1e-4
                c[(kk * 8 + j) * 8 + i] = SIMD8<Float>(1, Float(eps * sin(k * z)), Float(-box.q * x + eps * cos(k * z)), 0, 0, 0, Float(vA), 0)
            } } }
            var ts: [Double] = [], ls: [Double] = []
            for s in 1...24 { box.advance(by: 0.5); if s >= 8 { ts.append(box.t); ls.append(log(box.rms(4))) } }
            // least squares slope of ln B_x against t
            let mt = ts.reduce(0, +) / Double(ts.count), ml = ls.reduce(0, +) / Double(ls.count)
            var sxy = 0.0, sxx = 0.0
            for (t, l) in zip(ts, ls) { let a: Double = t - mt, b: Double = l - ml; sxy += a * b; sxx += a * a }
            let slope = sxy / sxx
            let want = growth(kvA: k * vA)
            print(String(format: "mritest: v_A %.3f, %d cells a wavelength: grows at %.3f Ω, Balbus & Hawley give %.3f Ω (%+.1f%%); |∇·B| dx/|B| %.1e",
                         vA, nz, slope, want, 100 * (slope / want - 1), box.divB()))
        }
    }

    /// --mriturb: a box 1 × 4 × 1 H, 32 cells an H, a net vertical field (β = 400) and 1% velocity noise, left to go turbulent. The overall
    /// stress depends on the resolution and the box in the published runs; what they agree on are its ratios: Maxwell over Reynolds
    /// ≈ 3–4 (Hawley, Gammie & Balbus 1995), and the Maxwell stress over the magnetic pressure, α_mag = −B_xB_y/(B²/2) ≈ 0.4–0.5
    /// (Hawley, Guan & Krolik 2011)
    static func turbulence(dev: MTLDevice, orbits: Double) {
        let n = (32, 128, 32), vA = (2.0 / 400.0).squareRoot()
        guard let box = try? MHDBox(dev: dev, n: n, L: (1, 4, 1)) else { print("mriturb: could not build"); return }
        if let v = ProcessInfo.processInfo.environment["BH_VAMAX"].flatMap(Double.init) { box.vAmax = v }
        var seed: UInt64 = 12345
        func rnd() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5 }
        let c = box.cells
        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            c[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(1, 0.02 * rnd(), Float(-box.q * box.x(i)) + 0.02 * rnd(), 0.02 * rnd(), 0, 0, Float(vA), 0)
        } } }
        let N = Double(n.0 * n.1 * n.2), orbit = 2 * Double.pi
        var sums = [Double](repeating: 0, count: 4), count = 0
        print("  orbit   α_Maxwell   α_Reynolds   B²/2")
        while box.t < orbits * orbit {
            box.advance(by: 0.25 * orbit)
            let u = box.cells; var mx = 0.0, re = 0.0, pb = 0.0
            for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
                let v = u[(k * n.1 + j) * n.0 + i], d = Double(v[0]), vx = Double(v[1]) / d, dvy = Double(v[2]) / d + box.q * box.x(i)
                let bx = Double(v[4]), by = Double(v[5]), bz = Double(v[6])
                mx -= bx * by; re += d * vx * dvy; pb += 0.5 * (bx * bx + by * by + bz * bz)
            } } }
            mx /= N; re /= N; pb /= N   // (over P₀ = ρ₀c_s² = 1)
            let o = box.t / orbit
            if Int((o * 4).rounded()) % 4 == 0 {
                var dmin: Float = 1e9, vmax = 0.0
                for i in 0..<Int(N) { dmin = min(dmin, u[i][0]) }
                vmax = box.maxSpeed()
                var mass = 0.0; for i in 0..<Int(N) { mass += Double(u[i][0]) }
                print(String(format: "  %5.1f   %9.4f   %10.4f   %.4f   steps %d  gpu %.1f s  ρmin %.2e  max speed %.1f  mass %+.2f%%", o, mx, re, pb, box.stepsTaken, box.gpuTime, dmin, vmax, 100 * (mass / N - 1)))
            }
            if !mx.isFinite { print("mriturb: blew up"); return }
            if o > 10 { sums[0] += mx; sums[1] += re; sums[2] += pb; count += 1 }
        }
        guard count > 0 else { return }
        let m = sums[0] / Double(count), r = sums[1] / Double(count), b = sums[2] / Double(count)
        print(String(format: "mriturb: after 10 orbits, mean α = %.4f (Maxwell %.4f, Reynolds %.4f): Maxwell/Reynolds %.1f (published ≈ 3–4), α_mag = %.2f (≈ 0.4–0.5)", m + r, m, r, m / r, m / b))
    }

    /// --mribench: GPU time per step (two stages) on the --mriturb box, a turbulent state, in cell updates a second
    static func bench(dev: MTLDevice) {
        let n = (32, 128, 32)
        guard let box = try? MHDBox(dev: dev, n: n, L: (1, 4, 1)) else { return }
        var seed: UInt64 = 7
        func rnd() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5 }
        let c = box.cells
        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            c[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(1 + 0.2 * rnd(), 0.3 * rnd(), Float(-box.q * box.x(i)) + 0.3 * rnd(), 0.3 * rnd(), 0.3 * rnd(), 0.3 * rnd(), 0.07 + 0.3 * rnd(), 0)
        } } }
        box.chunkTimed(dt: 1e-4, steps: 20)
        var ts: [Double] = []
        for _ in 0..<5 { ts.append(box.chunkTimed(dt: 1e-4, steps: 200) / 200) }
        ts.sort(); let m = ts[2]
        print(String(format: "mribench: %.3f ms a step, %.0f M cell updates a second", 1e3 * m, Double(n.0 * n.1 * n.2) / m / 1e6))
    }
    @discardableResult func chunkTimed(dt: Double, steps: Int) -> Double {
        let dmin = min(L.0 / Double(n.0), L.1 / Double(n.1), L.2 / Double(n.2))
        return chunk(dt: dt, steps: steps, cfl: 0.3, dmin: dmin)
    }
}
