// A 3-D magnetised gas, step 4: a global ring of the inner disc, in cylinders (r, φ, z), around the hole (Paczyński–Wiita gravity,
// Φ = −M/(r − 2M), whose orbits have the Kerr a = 0 ISCO at 6 M). Unstratified (z periodic, no vertical gravity) and isothermal, the
// standard global set-up for the MRI (Hawley 2001; Sorathia et al. 2012). Opt-in, a test (--mridisc) for now.
//
// The same scheme as MHDBox (MC-limited finite volumes, Rusanov fluxes, Heun's steps, mixed GLM cleaning, the magnetisation floor), in
// cylinders. The fluxes through r faces are weighted by the faces' areas: r for ρ, ρv_r, ρv_z, B_z and ψ; r² for ρv_φ, so angular
// momentum is kept to rounding; 1 for B_r (ψ's gradient) and B_φ (∂E_z/∂r has no r in it). Sources: the radial momentum's
// (ρv_φ² − B_φ² + P)/r and gravity. Units: G = M = c = 1.
import Foundation
import Metal

final class MHDDisc {
    struct D { var n: SIMD4<Int32>; var g: SIMD4<Float>; var dt: Float, cs: Float, ch: Float, alpha: Float; var stage: Int32, va2: Float, bz0: Float, zone: Float; var fargo: Float = 0, pad0: Float = 0, pad1: Float = 0, pad2: Float = 0 }
    let queue: MTLCommandQueue, rowMeanK: MTLComputePipelineState, mapK: MTLComputePipelineState, means: MTLBuffer, step: MTLComputePipelineState, shift: MTLComputePipelineState, rateK: MTLComputePipelineState, best: MTLBuffer
    var lastRate = 0.0, wall = 0.0, gpu = 0.0, stepTime = 0.0, inFlight = false, lastMs = 0.0, lastK = 10   // lastMs: the latest batch's GPU time (the app's frame budget counts it)
    static let cpuRate = ProcessInfo.processInfo.environment["BH_CPURATE"] != nil
    static let hlldOn = ProcessInfo.processInfo.environment["BH_HLLD"] != nil   // (the Riemann solver: HLLD, or Rusanov)
    var fargo = ProcessInfo.processInfo.environment["BH_NOFARGO"] == nil
    var strat = false   // vertical gravity (a stratified disc)
    var thick = false   // the radio view's thick flow (forApp), not the thin ring
    var steady = false  // (stratified) the steady accretion disc's profile, ρ₀ ∝ r^−3, not a flat one (step 32)
    let n: (Int, Int, Int), r0: Double, dr: Double, dphi: Double, dz: Double, cs: Double
    var buf: [MTLBuffer], cur = 0, t = 0.0, steps = 0, vAmax = 10.0, bz0 = 0.0, zone = 1.0   // (zone: the damping zones' width, M)

    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct D { int4 n; float4 g; float dt, cs, ch, alpha; int stage; float va2, bz0, zone; float fargo, pad0, pad1, pad2; };
    struct C { float d, mr, mp, mz, br, bp, bz, psi; };
    struct W { float4 a, b; };
    static inline int idx(int i, int j, int k, int4 n) { return (k * n.y + j) * n.x + i; }
    // r: past the edges, the equilibrium disc at that radius (what the damping zones relax towards: de Val-Borro et al. 2006); with
    // the zones off, the edge cells repeated. φ (a wedge) and z: periodic
    // the equilibrium density: 1, or with vertical gravity (pad1: stratified; Davis, Stone & Pessah 2010) the isothermal Gaussian
    // ρ = exp(−z²/2H²), H = c_s/Ω(r) (for Paczyński–Wiita the vertical frequency is the orbital one, Ω² = 1/(r(r − 2)²))
    static inline float zOf(int k, constant D &p) { return (float(k) + 0.5) * p.g.w - 0.5 * float(p.n.z) * p.g.w; }
    // With the full Paczyński–Wiita potential Φ = −1/(R − 2), R = √(r² + z²), and rotation on cylinders at the midplane's rate
    // (Ω²r = 1/(r − 2)²), the isothermal disc ρ = exp(−(Φ(R) − Φ(r))/c_s²) is in exact balance at every height (radially:
    // c_s² ∂ln ρ/∂r = −∂Φ/∂r(r, z) + Ω²r), thin or thick; for z ≪ r it is the Gaussian
    // pad2 (stratified only): the steady accretion disc's profile instead of a flat one: νΣ constant with α and c_s constant
    // (Shakura & Sunyaev 1973; Lynden-Bell & Pringle 1974) is Σ ∝ r^−3/2, so the midplane ρ₀ ∝ Σ/H ∝ r^−3 (normalised at r = 10);
    // its pressure gradient makes the rotation slightly sub-Keplerian on every cylinder, v_φ² = r/(r − 2)² − 3c_s², and B_z ∝ r^−3/2
    // keeps β the same at every radius (a B_z depending on r alone is divergence-free)
    static inline float rho0(float r, constant D &p) { return p.pad2 > 0.0 ? pow(r / 10.0, -3.0) : 1.0; }
    static inline float eqd(float r, float z, constant D &p) {
        if (p.pad1 <= 0.0) return 1.0;
        float R = sqrt(r * r + z * z); return rho0(r, p) * exp(-(1.0 / (r - 2.0) - 1.0 / (R - 2.0)) / (p.cs * p.cs));
    }
    static inline float vphi(float r, constant D &p) { return p.pad2 > 0.0 ? sqrt(max(r / ((r - 2.0) * (r - 2.0)) - 3.0 * p.cs * p.cs, 1e-12)) : sqrt(r) / (r - 2.0); }
    static inline float bzOf(float r, constant D &p) { return p.pad2 > 0.0 ? p.bz0 * pow(r / 10.0, -1.5) : p.bz0; }
    static inline C at(device const C *U, int i, int j, int k, constant D &p) {
        int4 n = p.n; j = (j % n.y + n.y) % n.y; k = (k % n.z + n.z) % n.z;
        if ((i < 0 || i >= n.x) && p.zone > 0.0) {
            float r = p.g.x + (float(i) + 0.5) * p.g.y; C c;
            c.d = eqd(r, zOf(k, p), p); c.mr = 0.0; c.mp = c.d * vphi(r, p); c.mz = 0.0; c.br = 0.0; c.bp = 0.0; c.bz = bzOf(r, p); c.psi = 0.0;
            return c;
        }
        return U[idx(clamp(i, 0, n.x - 1), j, k, n)];
    }
    static inline W prim(C c) { W w; float d = max(c.d, 1e-6); w.a = float4(d, c.mr / d, c.mp / d, c.mz / d); w.b = float4(c.br, c.bp, c.bz, c.psi); return w; }
    static inline float4 mc(float4 l, float4 m, float4 r) {
        float4 a = m - l, b = r - m, s = min(min(2.0 * abs(a), 2.0 * abs(b)), 0.5 * abs(a + b));
        return select(float4(0.0), sign(a) * s, a * b > 0.0);
    }
    static void flux(W L, W R, int ax, float cs, float ch, float vf, thread float *F) {   // vf: the frame's speed along the face normal (orbital advection)
        float cs2 = cs * cs, FL[8], FR[8], UL[8], UR[8], smax = 0.0;
        for (int s = 0; s < 2; s++) {
            W w = s == 0 ? L : R; float d = w.a.x; float3 v = w.a.yzw, B = w.b.xyz;
            float vn = v[ax] - vf, Bn = B[ax], B2 = dot(B, B), pt = cs2 * d + 0.5 * B2;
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
        float bl = L.b[ax], br = R.b[ax], pl = L.b.w, pr = R.b.w;
        F[4 + ax] = 0.5 * (pl + pr) - 0.5 * ch * (br - bl);
        F[7] = ch * ch * (0.5 * (bl + br)) - 0.5 * ch * (pr - pl);
    }
    // HLLD for isothermal MHD (Mignone 2007, after Miyoshi & Kusano 2005): the fast waves S_L, S_R bound an HLL state, whose density ρ*
    // and normal velocity u* hold across the Alfvén waves S*_{L,R} = u* ∓ |B_n|/√ρ*; outside them, from the jump conditions,
    // v*_t = v_t − B_n B_t (u* − u)/[ρ(S − u)(S − u*) − B_n²], B*_t = B_t [ρ(S − u)² − B_n²]/[ρ(S − u)(S − u*) − B_n²]; between them the
    // Alfvén-wave average. B_n is the face's own (GLM's). Components: 0 ρ, 1–3 ρv, 4–6 B (the normal one's flux left 0)
    static inline float fastSpeed(float d, float B2, float Bn, float cs2) {
        float a = cs2 + B2 / d; return sqrt(0.5 * (a + sqrt(max(a * a - 4.0 * cs2 * Bn * Bn / d, 0.0))));
    }
    static inline void state(float d, float3 v, float3 B, int ax, float cs2, thread float *U, thread float *F) {
        float u = v[ax], Bn = B[ax], pt = cs2 * d + 0.5 * dot(B, B);
        U[0] = d; F[0] = d * u;
        for (int c = 0; c < 3; c++) {
            U[1 + c] = d * v[c]; F[1 + c] = d * v[c] * u - B[c] * Bn + (c == ax ? pt : 0.0);
            U[4 + c] = B[c];     F[4 + c] = c == ax ? 0.0 : u * B[c] - Bn * v[c];
        }
    }
    static void hlld(W L, W R, int ax, float cs, float Bn, thread float *F) {
        float cs2 = cs * cs, dL = L.a.x, dR = R.a.x;
        float3 vL = L.a.yzw, vR = R.a.yzw, BL = L.b.xyz, BR = R.b.xyz; BL[ax] = Bn; BR[ax] = Bn;
        float uL = vL[ax], uR = vR[ax], cfL = fastSpeed(dL, dot(BL, BL), Bn, cs2), cfR = fastSpeed(dR, dot(BR, BR), Bn, cs2);
        float SL = min(uL - cfL, uR - cfR), SR = max(uL + cfL, uR + cfR);
        float UL[7], UR[7], FL[7], FR[7];
        state(dL, vL, BL, ax, cs2, UL, FL); state(dR, vR, BR, ax, cs2, UR, FR);
        if (SL >= 0.0) { for (int c = 0; c < 7; c++) F[c] = FL[c]; return; }
        if (SR <= 0.0) { for (int c = 0; c < 7; c++) F[c] = FR[c]; return; }
        float iS = 1.0 / (SR - SL), ds = max((SR * dR - SL * dL - (FR[0] - FL[0])) * iS, 1e-6), us = (SR * FL[0] - SL * FR[0] + SL * SR * (dR - dL)) * iS / ds;
        float sq = sqrt(ds), SsL = us - abs(Bn) / sq, SsR = us + abs(Bn) / sq;
        // the outer states' tangential velocity and field
        float3 vsL = vL, vsR = vR, BsL = BL, BsR = BR;
        for (int side = 0; side < 2; side++) {
            float S = side == 0 ? SL : SR, d = side == 0 ? dL : dR, u = side == 0 ? uL : uR;
            float3 v = side == 0 ? vL : vR, B = side == 0 ? BL : BR, vs = v, Bs = B;
            float den = d * (S - u) * (S - us) - Bn * Bn, num = d * (S - u) * (S - u) - Bn * Bn;
            if (abs(den) > 1e-8 * max(num, 1e-20)) {   // (else degenerate, S ≈ S*: the outer state is the side's own)
                for (int c = 0; c < 3; c++) if (c != ax) { vs[c] = v[c] - Bn * B[c] * (us - u) / den; Bs[c] = B[c] * num / den; }
            }
            vs[ax] = us;
            if (side == 0) { vsL = vs; BsL = Bs; } else { vsR = vs; BsR = Bs; }
        }
        float UsL[7], UsR[7], Uc[7], dummy[7];
        state(ds, vsL, BsL, ax, cs2, UsL, dummy); state(ds, vsR, BsR, ax, cs2, UsR, dummy);
        if (SsL >= 0.0) { for (int c = 0; c < 7; c++) F[c] = FL[c] + SL * (UsL[c] - UL[c]); return; }
        if (SsR <= 0.0) { for (int c = 0; c < 7; c++) F[c] = FR[c] + SR * (UsR[c] - UR[c]); return; }
        float sg = Bn > 0.0 ? 1.0 : (Bn < 0.0 ? -1.0 : 0.0);
        float3 vc = 0.5 * (vsL + vsR) + 0.5 * sg * (BsR - BsL) / sq, Bc = 0.5 * (BsL + BsR) + 0.5 * sg * sq * (vsR - vsL);
        vc[ax] = us; Bc[ax] = Bn;
        state(ds, vc, Bc, ax, cs2, Uc, dummy);
        for (int c = 0; c < 7; c++) F[c] = FL[c] + SL * (UsL[c] - UL[c]) + SsL * (Uc[c] - UsL[c]);
    }
    // The same interface as flux: GLM's face values first (Dedner et al. 2002), then HLLD in the frame moving at vf along the normal,
    // then back: the momentum along the normal gains vf × the mass flux
    static void fluxHLLD(W L, W R, int ax, float cs, float ch, float vf, thread float *F) {
        float bl = L.b[ax], br = R.b[ax], pl = L.b.w, pr = R.b.w;
        float Bm = 0.5 * (bl + br) - 0.5 * (pr - pl) / ch, pm = 0.5 * (pl + pr) - 0.5 * ch * (br - bl);
        W Lf = L, Rf = R; Lf.a[1 + ax] -= vf; Rf.a[1 + ax] -= vf;
        float G[7]; hlld(Lf, Rf, ax, cs, Bm, G);
        for (int c = 0; c < 7; c++) F[c] = G[c];
        F[1 + ax] += vf * G[0];
        F[4 + ax] = pm; F[7] = ch * ch * Bm;
    }
    // For the picture: each ring's mean density over φ and z (discRowMean), then each column's density averaged over z, over that mean
    // (discMap; and the speed round the orbit likewise, as a fraction off the mean), into a map n_r wide and 2π/wedge × n_φ round (the wedge repeated)
    kernel void discRowMean(constant D &p [[buffer(0)]], device const C *U [[buffer(1)]], device float *mean [[buffer(4)]], uint i [[thread_position_in_grid]]) {
        int4 n = p.n; if (int(i) >= n.x) return;
        float s = 0.0, v = 0.0, b2 = 0.0;
        for (int k = 0; k < n.z; k++) for (int j = 0; j < n.y; j++) {
            C c = U[idx(int(i), j, k, n)]; s += c.d; v += c.mp; b2 += c.br * c.br + c.bp * c.bp + c.bz * c.bz;
        }
        mean[i] = s / float(n.y * n.z); mean[n.x + int(i)] = v / max(s, 1e-6);   // (density-weighted: the thin layers above count for their mass)
        mean[2 * n.x + int(i)] = sqrt(b2 / float(n.y * n.z));   // (the field's rms: it was in the comment above until step 46, so never set)
        // ρ's long-run mean, an exponential average with weight p.alpha (the time since the last map over τ; 1 the first time): the
        // map's density is over this, so the ring's own swings in how much gas it holds (the accretion rate's) reach the picture
        float m = mean[i], lr = mean[3 * n.x + int(i)];
        mean[3 * n.x + int(i)] = (p.alpha >= 1.0 || !(lr > 0.0)) ? m : lr + p.alpha * (m - lr);
        float bm = mean[2 * n.x + int(i)], lb = mean[4 * n.x + int(i)];   // (and the field's: its strength's swings show too)
        mean[4 * n.x + int(i)] = (p.alpha >= 1.0 || !(lb > 0.0)) ? bm : lb + p.alpha * (bm - lb);
    }
    kernel void discMap(constant D &p [[buffer(0)]], device const C *U [[buffer(1)]], device const float *mean [[buffer(4)]],
                        texture2d<float, access::write> out [[texture(0)]], texture2d<float, access::write> fieldOut [[texture(1)]], uint2 id [[thread_position_in_grid]]) {
        int4 n = p.n; if (int(id.x) >= n.x || id.y >= out.get_height()) return;
        int j = int(id.y) % n.y; float s = 0.0, v = 0.0, ql = 0.0, qu = 0.0; float3 bl = 0.0, bu = 0.0;
        for (int k = 0; k < n.z; k++) {
            C c = U[idx(int(id.x), j, k, n)]; s += c.d; v += c.mp; float b2 = c.br * c.br + c.bp * c.bp + c.bz * c.bz;
            if (2 * k < n.z) { bl += float3(c.br, c.bp, c.bz); ql += b2; } else { bu += float3(c.br, c.bp, c.bz); qu += b2; }
        }
        // the field averaged through each half of the height (r, φ, z) over the ring's rms strength, the lower half in the left
        // n_r columns, the upper in the right: a stratified disc's toroidal field reverses across the midplane (the MRI dynamo), and
        // averaged through the whole height would mostly cancel; each half of the flow above and below takes its own side's
        float rms = max(mean[4 * n.x + int(id.x)], 1e-12), hz = float(n.z / 2);   // (over the ring's long-run rms)
        // (w: each half-column's own rms over the ring's, the field's strength there; xyz's length is only how coherent it is through
        // the height, a turbulent field's mean mostly cancelling)
        fieldOut.write(float4(bl / hz / rms, sqrt(ql / hz) / rms), id);
        fieldOut.write(float4(bu / hz / rms, sqrt(qu / hz) / rms), uint2(id.x + uint(n.x), id.y));
        float vm = mean[n.x + int(id.x)];   // (y: the speed round the orbit, over its ring's mean, less 1: the node's ε)
        out.write(float4(s / float(n.z) / max(mean[3 * n.x + int(id.x)], 1e-6), v / max(s, 1e-6) / vm - 1.0, 0.0, 0.0), id);
    }
    kernel void discStep(constant D &p [[buffer(0)]], device const C *U [[buffer(1)]], device const C *base [[buffer(2)]], device C *out [[buffer(3)]],
                         uint3 id [[thread_position_in_grid]]) {
        int4 n = p.n; int i = int(id.x), j = int(id.y), k = int(id.z);
        if (i >= n.x || j >= n.y || k >= n.z) return;
        float dr = p.g.y, dphi = p.g.z, dz = p.g.w, rc = p.g.x + (float(i) + 0.5) * dr;
        float dU[8] = {0, 0, 0, 0, 0, 0, 0, 0};
        for (int ax = 0; ax < 3; ax++) {
            int3 e = int3(ax == 0, ax == 1, ax == 2);
            W w[5];
            for (int o = -2; o <= 2; o++) w[o + 2] = prim(at(U, i + o * e.x, j + o * e.y, k + o * e.z, p));
            for (int side = 0; side < 2; side++) {
                int c0 = side == 0 ? 1 : 2;
                float4 sa = mc(w[c0 - 1].a, w[c0].a, w[c0 + 1].a), sb = mc(w[c0 - 1].b, w[c0].b, w[c0 + 1].b);
                float4 ta = mc(w[c0].a, w[c0 + 1].a, w[c0 + 2].a), tb = mc(w[c0].b, w[c0 + 1].b, w[c0 + 2].b);
                W L, R; L.a = w[c0].a + 0.5 * sa; L.b = w[c0].b + 0.5 * sb; R.a = w[c0 + 1].a - 0.5 * ta; R.b = w[c0 + 1].b - 0.5 * tb;
                L.a.x = max(L.a.x, 1e-6); R.a.x = max(R.a.x, 1e-6);
                float F[8], vfr = ax == 1 ? p.fargo * sqrt(rc) / (rc - 2.0) : 0.0;
                if (p.pad0 > 0.0) fluxHLLD(L, R, ax, p.cs, p.ch, vfr, F); else flux(L, R, ax, p.cs, p.ch, vfr, F);   // (φ faces: relative to the circular orbit)
                float sg = side == 0 ? 1.0 : -1.0;
                if (ax == 0) {
                    float rf = rc + (side == 0 ? -0.5 : 0.5) * dr, a1 = rf / rc, a2 = a1 * a1;
                    dU[0] += sg * F[0] * a1 / dr; dU[1] += sg * F[1] * a1 / dr; dU[2] += sg * F[2] * a2 / dr; dU[3] += sg * F[3] * a1 / dr;
                    dU[4] += sg * F[4] / dr;      dU[5] += sg * F[5] / dr;      dU[6] += sg * F[6] * a1 / dr; dU[7] += sg * F[7] * a1 / dr;
                } else {
                    float h = ax == 1 ? rc * dphi : dz;
                    for (int c = 0; c < 8; c++) dU[c] += sg * F[c] / h;
                }
            }
        }
        C u = U[idx(i, j, k, n)];
        float d = max(u.d, 1e-6), vp = u.mp / d, pt = p.cs * p.cs * d + 0.5 * (u.br * u.br + u.bp * u.bp + u.bz * u.bz);
        if (p.pad1 > 0.0) {   // (stratified: the full Paczyński–Wiita pull, −R̂/(R − 2)², towards the hole from where the cell is)
            float z = zOf(k, p), R = sqrt(rc * rc + z * z), gg = d / (R * (R - 2.0) * (R - 2.0));
            dU[1] += (u.mp * vp - u.bp * u.bp + pt) / rc - gg * rc; dU[3] -= gg * z;
        } else dU[1] += (u.mp * vp - u.bp * u.bp + pt) / rc - d / ((rc - 2.0) * (rc - 2.0));   // (Paczyński–Wiita: g = M/(r − 2M)²)
        float uu[8] = {u.d, u.mr, u.mp, u.mz, u.br, u.bp, u.bz, u.psi}, o[8];
        for (int c = 0; c < 8; c++) o[c] = uu[c] + p.dt * dU[c];
        if (p.stage == 1) {
            C b = base[idx(i, j, k, n)];
            float bb[8] = {b.d, b.mr, b.mp, b.mz, b.br, b.bp, b.bz, b.psi};
            for (int c = 0; c < 8; c++) o[c] = 0.5 * (bb[c] + o[c]);
            o[7] *= exp(-p.alpha * p.ch * p.dt / min(dr, min(p.g.x * dphi, dz)));
            // wave-damping zones at the two radial edges (de Val-Borro et al. 2006; for MHD, Fromang & Nelson 2006): relaxed towards
            // the equilibrium disc, dx/dt = −(x − x₀) R(r)/τ, R rising as a parabola from 0 at the zone's start to 1 at the edge,
            // τ the orbit at that edge. Implicit, so as stable as the step is long
            float rin = p.g.x, rout = p.g.x + float(n.x) * dr, R = 0.0, tau = 1.0;
            if (p.zone > 0.0 && rc < rin + p.zone) { float x = (rin + p.zone - rc) / p.zone; R = x * x; tau = 2.0 * M_PI_F * sqrt(rin) * (rin - 2.0); }
            if (p.zone > 0.0 && rc > rout - p.zone) { float x = (rc - rout + p.zone) / p.zone; R = x * x; tau = 2.0 * M_PI_F * sqrt(rout) * (rout - 2.0); }
            // the Alfvén-speed ceiling (a density floor where the field is strong); in the zones, which only absorb, it tightens towards
            // c_s at the edge (step 37): their thin corona over the inner edge set the step, and nothing there is meant to be physics
            float va2 = mix(p.va2, min(p.va2, p.cs * p.cs), R);
            float b2 = o[4] * o[4] + o[5] * o[5] + o[6] * o[6], dmin = b2 / va2;
            if (o[0] < dmin) { float kk = dmin / max(o[0], 1e-6); o[0] = dmin; o[1] *= kk; o[2] *= kk; o[3] *= kk; }
            if (R > 0.0) {
                float lam = p.dt * R / tau, e0 = eqd(rc, zOf(k, p), p), x0[8] = {e0, 0.0, e0 * vphi(rc, p), 0.0, 0.0, 0.0, bzOf(rc, p), 0.0};
                for (int c = 0; c < 8; c++) o[c] = (o[c] + lam * x0[c]) / (1.0 + lam);
            }
        }
        C r; r.d = max(o[0], 1e-6); r.mr = o[1]; r.mp = o[2]; r.mz = o[3]; r.br = o[4]; r.bp = o[5]; r.bz = o[6]; r.psi = o[7];
        out[idx(i, j, k, n)] = r;
    }
    // The fastest signal crossing a cell, per unit time (the three directions' Courant rates added, as for an unsplit scheme), its
    // maximum over the grid kept by an atomic max on the float's bits (positive floats order as their bits do; NaN sorts above ∞, so a
    // bad cell shows)
    kernel void discRate(constant D &p [[buffer(0)]], device const C *U [[buffer(1)]], device atomic_uint *best [[buffer(4)]], uint3 id [[thread_position_in_grid]]) {
        int4 n = p.n; int i = int(id.x), j = int(id.y), k = int(id.z);
        if (i >= n.x || j >= n.y || k >= n.z) return;
        C c = U[idx(i, j, k, n)];
        float d = max(c.d, 1e-6), rc = p.g.x + (float(i) + 0.5) * p.g.y, f = sqrt(p.cs * p.cs + (c.br * c.br + c.bp * c.bp + c.bz * c.bz) / d);
        float vk = p.fargo * sqrt(rc) / (rc - 2.0);
        float rate = (abs(c.mr) / d + f) / p.g.y + (abs(c.mp / d - vk) + f) / (rc * p.g.z) + (abs(c.mz) / d + f) / p.g.w;
        atomic_fetch_max_explicit(best, as_type<uint>(rate), memory_order_relaxed);
    }
    // Orbital advection's shift (Masset 2000; for MHD, Stone & Gardiner 2010): each ring moved along its orbit by Ω(r) dt, whole cells
    // exactly, the fraction left by a conservative MC-limited remap (all but B_φ and ψ: below)
    kernel void discShift(constant D &p [[buffer(0)]], device const C *U [[buffer(1)]], device C *out [[buffer(3)]], uint3 id [[thread_position_in_grid]]) {
        int4 n = p.n; int i = int(id.x), j = int(id.y), k = int(id.z);
        if (i >= n.x || j >= n.y || k >= n.z) return;
        float rc = p.g.x + (float(i) + 0.5) * p.g.y, s = p.dt / (sqrt(rc) * (rc - 2.0)) / p.g.z, N = floor(s), f = s - N;
        int jn = j - int(N);
        float q[4][8];
        for (int o = 0; o < 4; o++) {   // cells jn − 2 … jn + 1
            C c = at(U, i, jn - 2 + o, k, p); float v[8] = {c.d, c.mr, c.mp, c.mz, c.br, c.bp, c.bz, c.psi};
            for (int m = 0; m < 8; m++) q[o][m] = v[m];
        }
        float r[8];
        for (int m = 0; m < 8; m++) {   // what crosses face jn + ½ (from cell jn) and jn − ½ (from jn − 1), moving +φ by f of a cell
            float a1 = q[1][m] - q[0][m], b1 = q[2][m] - q[1][m], a2 = q[2][m] - q[1][m], b2 = q[3][m] - q[2][m];
            float s1 = a1 * b1 > 0.0 ? sign(a1) * min(min(2.0 * abs(a1), 2.0 * abs(b1)), 0.5 * abs(a1 + b1)) : 0.0;
            float s2 = a2 * b2 > 0.0 ? sign(a2) * min(min(2.0 * abs(a2), 2.0 * abs(b2)), 0.5 * abs(a2 + b2)) : 0.0;
            r[m] = q[2][m] + f * (q[1][m] + 0.5 * (1.0 - f) * s1) - f * (q[2][m] + 0.5 * (1.0 - f) * s2);
        }
        // B_φ and ψ stay: ψ isn't carried by the flow at all (GLM), and B_φ's carriage along the orbit already comes in through the r and z
        // fluxes, which hold the full v_φ (by ∇·B = 0: v_K(∂_r B_r + ∂_z B_z) = −(v_K/r)(B_r + ∂_φ B_φ)). Shifting them too would count it
        // twice; cancelling that with a flux −v_K B_φ along φ (steps 5–11) was a central difference under Heun's steps, which grows the
        // grid-scale ripples by 1 + θ⁴/4 a step (θ ≈ 0.65 at the inner ring), and HLLD, less damped, showed it
        C own = U[idx(i, j, k, n)];
        C c; c.d = max(r[0], 1e-6); c.mr = r[1]; c.mp = r[2]; c.mz = r[3]; c.br = r[4]; c.bp = own.bp; c.bz = r[6]; c.psi = own.psi;
        out[idx(i, j, k, n)] = c;
    }
    """

    init(dev: MTLDevice, n: (Int, Int, Int), r: (Double, Double), wedge: Double, Lz: Double, cs: Double) throws {
        queue = dev.makeCommandQueue()!; self.n = n; self.cs = cs
        r0 = r.0; dr = (r.1 - r.0) / Double(n.0); dphi = wedge / Double(n.1); dz = Lz / Double(n.2)
        let lib = try dev.makeLibrary(source: MHDDisc.source, options: nil)
        step = try dev.makeComputePipelineState(function: lib.makeFunction(name: "discStep")!)
        shift = try dev.makeComputePipelineState(function: lib.makeFunction(name: "discShift")!)
        rateK = try dev.makeComputePipelineState(function: lib.makeFunction(name: "discRate")!)
        rowMeanK = try dev.makeComputePipelineState(function: lib.makeFunction(name: "discRowMean")!)
        mapK = try dev.makeComputePipelineState(function: lib.makeFunction(name: "discMap")!)
        means = dev.makeBuffer(length: n.0 * 20, options: .storageModePrivate)!   // (per ring: ρ, v_φ, |B| rms, and ρ's and |B| rms's long-run means)
        best = dev.makeBuffer(length: 4, options: .storageModeShared)!
        buf = (0..<3).map { _ in dev.makeBuffer(length: n.0 * n.1 * n.2 * 32, options: .storageModeShared)! }
    }
    var cells: UnsafeMutablePointer<SIMD8<Float>> { buf[cur].contents().bindMemory(to: SIMD8<Float>.self, capacity: n.0 * n.1 * n.2) }
    func r(_ i: Int) -> Double { r0 + (Double(i) + 0.5) * dr }
    static let warmOrbitsThick = 8.0   // (β = 1600: the MRI peaks at orbits 5–9, step 30)
    static let warmOrbits = 3.5   // (β = 400: the MRI peaks an orbit later than at 80)   // the app gives it twice the budget until it's this many orbits (at r = 10) in
    // The warmed-up state on disk (step 50): the ring is the same from its seed every time, so the app keeps it once past its
    // warm-up and starts from it after, not from the quiet disc (the thick ring's 8 orbits took ~5 minutes of the app's budget).
    // Keyed by thin/thick, the grid and this version: bump it whenever the ring's physics or set-up changes. BH_NOSTATE: off
    static let stateVersion = 50
    var saved = false
    var stateURL: URL? {
        guard ProcessInfo.processInfo.environment["BH_NOSTATE"] == nil,
              let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Black Hole") else { return nil }
        let beta = ProcessInfo.processInfo.environment["BH_THICKBETA"].map { "-b\($0)" } ?? ""   // (a ring started with another field is another ring)
        return dir.appendingPathComponent("gas3d-\(thick ? "thick" : "thin")\(thick ? beta : "")-\(n.0)x\(n.1)x\(n.2)-v\(MHDDisc.stateVersion).bin")
    }
    func saveState() {
        guard !inFlight, !saved, let url = stateURL else { return }
        saved = true
        var tt = t, d = Data(bytes: &tt, count: 8)
        d.append(Data(bytes: buf[cur].contents(), count: buf[cur].length))
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
    }
    @discardableResult func loadState() -> Bool {
        guard !inFlight, let url = stateURL, let d = try? Data(contentsOf: url), d.count == 8 + buf[cur].length else { return false }
        d.withUnsafeBytes { raw in
            t = raw.load(as: Double.self)
            buf[cur].contents().copyMemory(from: raw.baseAddress! + 8, byteCount: buf[cur].length)
        }
        saved = true; lastRate = 0
        return t.isFinite
    }
    var warm: Bool { t >= (thick ? MHDDisc.warmOrbitsThick : MHDDisc.warmOrbits) * 2 * Double.pi / MHDDisc.omega(10) }
    static func omega(_ r: Double) -> Double { 1 / (r.squareRoot() * (r - 2)) }   // (Paczyński–Wiita: v_φ² = r/(r − 2)²)

    /// the fastest signal crossing a cell, per unit time, over the grid
    func maxRate() -> Double {
        var m = 0.0; let u = cells
        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let c = u[(k * n.1 + j) * n.0 + i], d = Double(max(c[0], 1e-6))
            let b2: Double = Double(c[4] * c[4] + c[5] * c[5] + c[6] * c[6]) / d, f = (cs * cs + b2).squareRoot()
            let vk: Double = fargo ? r(i) * MHDDisc.omega(r(i)) : 0
            let a: Double = (abs(Double(c[1])) / d + f) / dr, b: Double = (abs(Double(c[2]) / d - vk) + f) / (r(i) * dphi), e: Double = (abs(Double(c[3])) / d + f) / dz
            m = max(m, a + b + e)   // (an unsplit scheme: the three directions' Courant numbers add)
        } } }
        return m
    }
    /// count steps of dt, then (unless BH_CPURATE) the GPU's scan for the next step's rate into `best`
    // the step kernels' threadgroup (BH_TG "x,y,z" to try others; x runs along r, the cells' fastest index)
    static let group: MTLSize = {
        let v = ProcessInfo.processInfo.environment["BH_TG"]?.split(separator: ",").compactMap { Int($0) } ?? []
        return v.count == 3 ? MTLSize(width: v[0], height: v[1], depth: v[2]) : MTLSize(width: 8, height: 8, depth: 4)
    }()
    func encode(_ e: MTLComputeCommandEncoder, count: Int, dt: Double, cfl: Double, hmin: Double) {
        e.setComputePipelineState(step)
        var p = D(n: SIMD4(Int32(n.0), Int32(n.1), Int32(n.2), 0), g: SIMD4(Float(r0), Float(dr), Float(dphi), Float(dz)), dt: Float(dt), cs: Float(cs),
                  ch: Float(cfl * hmin / dt), alpha: 0.4, stage: 0, va2: Float(vAmax * vAmax * cs * cs), bz0: Float(bz0), zone: Float(zone), fargo: fargo ? 1 : 0, pad0: MHDDisc.hlldOn ? 1 : 0, pad1: strat ? 1 : 0, pad2: steady && strat ? 1 : 0)
        let g = MTLSize(width: n.0, height: n.1, depth: n.2), tg = MHDDisc.group
        for _ in 0..<count {
            let (a, b, c) = (cur, (cur + 1) % 3, (cur + 2) % 3)
            p.stage = 0
            e.setBytes(&p, length: MemoryLayout<D>.stride, index: 0); e.setBuffer(buf[a], offset: 0, index: 1); e.setBuffer(buf[a], offset: 0, index: 2); e.setBuffer(buf[b], offset: 0, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
            p.stage = 1
            e.setBytes(&p, length: MemoryLayout<D>.stride, index: 0); e.setBuffer(buf[b], offset: 0, index: 1); e.setBuffer(buf[a], offset: 0, index: 2); e.setBuffer(buf[c], offset: 0, index: 3)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
            cur = c
            if fargo {   // (into a, free now: it was only the stages' base)
                e.setComputePipelineState(shift)
                e.setBytes(&p, length: MemoryLayout<D>.stride, index: 0); e.setBuffer(buf[c], offset: 0, index: 1); e.setBuffer(buf[a], offset: 0, index: 3)
                e.dispatchThreads(g, threadsPerThreadgroup: tg)
                e.setComputePipelineState(step)
                cur = a
            }
            t += dt; steps += 1
        }
        if !MHDDisc.cpuRate {   // (the next chunk's rate, worked out on the GPU as this one's last pass)
            best.contents().storeBytes(of: UInt32(0), as: UInt32.self)
            e.setComputePipelineState(rateK)
            e.setBytes(&p, length: MemoryLayout<D>.stride, index: 0); e.setBuffer(buf[cur], offset: 0, index: 1); e.setBuffer(best, offset: 0, index: 4)
            e.dispatchThreads(g, threadsPerThreadgroup: tg)
        }
    }
    /// For the app: queue one batch of steps without waiting, sized to about `budget` seconds of GPU time from the last finished
    /// batch's own time per step (10 steps the first time), the step from the last finished batch's rate scan. Returns false while the
    /// previous batch is still running (nothing queued: the gas then runs slower, the frame isn't held)
    var lastMapT = -Double.infinity   // (the disc time of the last map: for the long-run mean's weight)
    @discardableResult func tick(budget: Double, cfl: Double = 0.3, map: MTLTexture? = nil, fieldMap: MTLTexture? = nil) -> Bool {
        guard !inFlight, t.isFinite else { return false }
        if let map {   // (the finished state, into the picture's map, first: the steps then overwrite the buffers)
            let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
            var p = D(n: SIMD4(Int32(n.0), Int32(n.1), Int32(n.2), 0), g: SIMD4(Float(r0), Float(dr), Float(dphi), Float(dz)), dt: 0, cs: Float(cs), ch: 0, alpha: 0, stage: 0, va2: 0, bz0: 0, zone: 0, fargo: 0, pad0: 0)
            // (the long-run mean's weight: τ = 5 orbits at R = 10; 1 on the first map)
            p.alpha = lastMapT.isFinite ? Float(min(1, max(0, t - lastMapT) / (5 * 2 * Double.pi / MHDDisc.omega(10)))) : 1; lastMapT = t
            e.setBytes(&p, length: MemoryLayout<D>.stride, index: 0); e.setBuffer(buf[cur], offset: 0, index: 1); e.setBuffer(means, offset: 0, index: 4)
            e.setComputePipelineState(rowMeanK); e.dispatchThreads(MTLSize(width: n.0, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
            e.setComputePipelineState(mapK); e.setTexture(map, index: 0); e.setTexture(fieldMap ?? map, index: 1)
            e.dispatchThreads(MTLSize(width: map.width, height: map.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            e.endEncoding(); cb.commit()
        }
        let rate = lastRate == 0 ? maxRate() : lastRate
        guard rate.isFinite, rate > 0 else { t = .infinity; return false }
        // (the time a step smoothed over batches, and a batch at most twice the last: the GPU is shared, and one batch that ran
        // unusually fast would otherwise size the next far past the budget)
        let k = stepTime > 0 ? min(max(Int(budget / stepTime), 1), 64, 2 * lastK) : 10, dt = cfl / rate
        lastK = k
        let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        encode(e, count: k, dt: dt, cfl: cfl, hmin: min(dr, r0 * dphi, dz))
        e.endEncoding()
        inFlight = true
        cb.addCompletedHandler { [self] cb in
            let g = cb.gpuEndTime - cb.gpuStartTime
            DispatchQueue.main.async { [self] in
                stepTime = stepTime > 0 ? 0.7 * stepTime + 0.3 * g / Double(k) : g / Double(k); gpu += g; lastMs = g * 1e3
                lastRate = Double(Float(bitPattern: best.contents().load(as: UInt32.self)))
                inFlight = false
            }
        }
        cb.commit()
        return true
    }
    func advance(by span: Double, cfl: Double = 0.3) {
        let end = t + span, hmin = min(dr, r0 * dphi, dz)
        while t < end - 1e-9 {
            let rate = MHDDisc.cpuRate || lastRate == 0 ? maxRate() : lastRate
            if ProcessInfo.processInfo.environment["BH_DBG"] != nil {
                let u = cells; var best = [Float](repeating: 0, count: 8), wh = [(Int, Int, Int)](repeating: (0, 0, 0), count: 8)
                for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 { let c = u[(k * n.1 + j) * n.0 + i]
                    for m in 0..<8 { var v = abs(c[m]); if m == 2 { v = abs(c[2] / c[0] - Float(r(i) * MHDDisc.omega(r(i)))) }; if m == 0 { v = abs(c[0] - 1) }
                        if !(v <= best[m]) { best[m] = v.isFinite ? v : .infinity; wh[m] = (i, j, k) } } } } }
                print("dbg t \(t) steps \(steps) rate \(rate):", (0..<8).map { String(format: "%.2e@%d,%d,%d", best[$0], wh[$0].0, wh[$0].1, wh[$0].2) }.joined(separator: " "))
            }
            guard rate.isFinite, rate > 0 else { print(String(format: "mridisc: the gas went bad at t = %.1f (after %d steps)", t, steps)); t = .infinity; return }
            let dt0 = cfl / rate, left = end - t, k = max(Int((left / dt0).rounded(.up)), 1), dt = left / Double(k)
            let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
            encode(e, count: min(k, ProcessInfo.processInfo.environment["BH_CHUNK"].flatMap(Int.init) ?? 10), dt: dt, cfl: cfl, hmin: hmin)   // (the step rechecked every 10: as the MRI saturates the speeds jump ~10% within 20 steps)
            let w0 = Date()
            e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
            wall += Date().timeIntervalSince(w0)
            gpu += cb.gpuEndTime - cb.gpuStartTime
            if !MHDDisc.cpuRate { lastRate = Double(Float(bitPattern: best.contents().load(as: UInt32.self))) }
        }
    }
    /// rms of component c over the cells with r in [a, b]
    func rms(_ c: Int, _ a: Double, _ b: Double) -> Double {
        var s = 0.0, m = 0; let u = cells
        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 where r(i) >= a && r(i) <= b { let v = Double(u[(k * n.1 + j) * n.0 + i][c]); s += v * v; m += 1 } } }
        return (s / Double(max(m, 1))).squareRoot()
    }

    /// --mridisc: r 6–18 M, a quarter of the orbit, 1 H high at r = 10 (h = H/r = 0.1), 96 × 64 × 32; uniform density on circular
    /// orbits (an exact equilibrium: no pressure gradient), a uniform vertical field (v_A = 0.158 c_s: the fastest mode at r = 10 spans
    /// the height, 32 cells), velocity noise of 10⁻⁶ c_s. The MRI's growth in
    /// B_r at r = 10 against Balbus & Hawley's rate for this gravity's shear, q = −dlnΩ/dlnr = 1/2 + r/(r − 2) = 1.75 there
    static func test(dev: MTLDevice) {
        let rT = 10.0, om = omega(rT), cs = 0.1 * rT * om, Lz = cs / om, vA = ProcessInfo.processInfo.environment["BH_DISCVA"].flatMap(Double.init).map { $0 * cs } ?? 0.158 * cs, q = 0.5 + rT / (rT - 2)
        let n = (96, 64, 32)
        guard let disc = try? MHDDisc(dev: dev, n: n, r: (6, 18), wedge: Double.pi / 2, Lz: Lz, cs: cs) else { print("mridisc: could not build"); return }
        var seed: UInt64 = 99
        func rnd() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5 }
        disc.bz0 = vA; if let z = ProcessInfo.processInfo.environment["BH_ZONE"].flatMap(Double.init) { disc.zone = z }
        let u = disc.cells, eps = 1e-4 * cs, kz = 2 * Double.pi / Lz   // (well above float32's rounding of B_z, ~10⁻⁷ of it)
        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let r = disc.r(i)
            // one mode, k = 2π/L_z (as in the box test: v_r ∝ sin kz, δv_φ ∝ cos kz), so each radius grows at its own rate from the start
            let z = (Double(k) + 0.5) * Lz / Double(n.2); _ = rnd()
            u[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(1, Float(eps * sin(kz * z)), Float(r * omega(r) + eps * cos(kz * z)), 0, 0, 0, Float(vA), 0)
        } } }
        let orbit = 2 * Double.pi / om; _ = q
        let rs = [8.0, 10.0, 12.0, 14.0], clock = Date()
        var ts: [Double] = [], bs: [[Double]] = [], firstOrbit = 0
        while disc.t < 2.5 * orbit {
            disc.advance(by: orbit / 32)
            let b = ([rs[0] - 1.5] + rs).map { disc.rms(4, $0 - 0.2, $0 + 0.2) }
            if !b[2].isFinite { print("mridisc: blew up"); return }
            ts.append(disc.t); bs.append(b)
            if firstOrbit == 0 && disc.t >= orbit - 1e-6 { firstOrbit = disc.steps }
        }
        // each radius in its own linear stage: from 3× its first value to 5% of B_z, and before the turbulence from further in
        // (B_r > 10% of B_z one band inside) reaches it
        for (n, r) in rs.enumerated() {
            let o = omega(r), qr = 0.5 + r / (r - 2)
            let want = MHDBox.growth(kvA: kz * vA / o, q: qr)   // (the seeded mode's own rate, at this radius's Ω and shear)
            var xs: [Double] = [], ys: [Double] = []
            for (t, b) in zip(ts, bs) {
                if b[n] > 0.1 * vA { break }
                if b[n + 1] > 3 * bs[0][n + 1] && b[n + 1] < 0.05 * vA { xs.append(t); ys.append(log(b[n + 1])) }
            }
            guard xs.count >= 3 else { print(String(format: "mridisc: r = %.1f: no clean linear stage", r)); continue }
            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            var sxy = 0.0, sxx = 0.0
            for (x, y) in zip(xs, ys) { let a: Double = x - mx, c: Double = y - my; sxy += a * c; sxx += a * a }
            let got = sxy / sxx / o
            print(String(format: "mridisc: r = %4.1f (q %.2f): B_r grows at %.3f Ω over %d points; Balbus & Hawley for this mode: %.3f Ω (%+.1f%%)",
                         r, qr, got, xs.count, want, 100 * (got / want - 1)))
        }
        print(String(format: "mridisc: %d steps (%d in the first orbit, quiet; %d after), %.1f s", disc.steps, firstOrbit, disc.steps - firstOrbit, Date().timeIntervalSince(clock)))
    }

    /// --mridiscturb [--orbits N]: the --mridisc ring seeded with 10⁻³ c_s noise and left to go turbulent; then, in radial bands clear
    /// of the damping zones, averaged over φ, z and time (after orbit 3 of r = 10): the Maxwell stress −B_rB_φ and the Reynolds stress
    /// ρv_r δv_φ (δv_φ from the ring's own mean at that r and z), each over the pressure, and α_mag = −B_rB_φ/(B²/2). Global
    /// unstratified net-flux runs give α_mag ≈ 0.4 once resolved and Maxwell/Reynolds ≈ 3–4 (Sorathia et al. 2012; Hawley, Guan &
    /// Krolik 2011)
    static func turbulence(dev: MTLDevice, orbits: Double) {
        // (BH_STRAT: vertical gravity, ±2H high, as Davis, Stone & Pessah 2010 (periodic in z); 64 heights unless BH_GRID says)
        // (BH_THICK h: a thick flow, H/r = h at r = 10, stratified, the full gravity; as for the hot flows of the radio view)
        let thick = ProcessInfo.processInfo.environment["BH_THICK"].flatMap(Double.init)
        let strat = ProcessInfo.processInfo.environment["BH_STRAT"] != nil || thick != nil
        let rT = 10.0, om = omega(rT), cs = (thick ?? 0.1) * rT * om, Lz = (strat ? 4 : 1) * cs / om
        let beta = ProcessInfo.processInfo.environment["BH_BETA"].flatMap(Double.init) ?? 80, vA = (2 / beta).squareRoot() * cs   // (β = 2c_s²/v_A²; 80 by default)
        // (BH_GRID "nr,nφ,nz": the cells' shape; the default, 96 × 64 × 32, is H/8 × ~H/4 × H/32 at r = 10)
        // (BH_WEDGE: how much of the orbit, in quarters (1 by default); the cells around it scale with it, so their shape stays)
        let wq = ProcessInfo.processInfo.environment["BH_WEDGE"].flatMap(Int.init) ?? 1
        let g = (ProcessInfo.processInfo.environment["BH_GRID"] ?? (strat ? "96,64,64" : "96,64,32")).split(separator: ",").compactMap { Int($0) }, n = (g[0], g[1] * wq, g[2])
        print("mridiscturb: grid \(n.0) × \(n.1) × \(n.2), β = \(beta)")
        guard let disc = try? MHDDisc(dev: dev, n: n, r: (ProcessInfo.processInfo.environment["BH_RIN"].flatMap(Double.init) ?? 6, 18), wedge: Double.pi / 2 * Double(wq), Lz: Lz, cs: cs) else { return }
        let steady = strat && ProcessInfo.processInfo.environment["BH_STEADY"] != nil
        if let v = ProcessInfo.processInfo.environment["BH_VAMAX"].flatMap(Double.init) { disc.vAmax = v }
        disc.bz0 = vA; disc.strat = strat; disc.steady = steady; if let z = ProcessInfo.processInfo.environment["BH_ZONE"].flatMap(Double.init) { disc.zone = z }
        var seed: UInt64 = 5
        func rnd() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5 }
        let u = disc.cells, eps = Float((ProcessInfo.processInfo.environment["BH_SEED"].flatMap(Double.init) ?? 1e-3) * cs)
        func zc(_ k: Int) -> Double { (Double(k) + 0.5) * Lz / Double(n.2) - 0.5 * Lz }
        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let r = disc.r(i), z = zc(k), d = (steady ? pow(r / 10, -3) : 1) * (strat ? exp(-(1 / (r - 2) - 1 / ((r * r + z * z).squareRoot() - 2)) / (cs * cs)) : 1)
            let vp = steady ? max(r / ((r - 2) * (r - 2)) - 3 * cs * cs, 1e-12).squareRoot() : r * omega(r), bz = steady ? vA * pow(r / 10, -1.5) : vA
            u[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(Float(d), Float(d) * eps * rnd(), Float(d * vp) + Float(d) * eps * rnd(), Float(d) * eps * rnd(), 0, 0, Float(bz), 0)
        } } }
        var strictSum = [0.0, 0.0, 0.0]
        var midB = 0.0, midP = 0.0, topB = 0.0, topP = 0.0   // (stratified: magnetic against gas pressure, |z| < H and |z| > 1.5H, r 9.5–12)
        let bands: [(Double, Double)] = [(7.5, 9.5), (9.5, 12), (12, 15.5)], orbit = 2 * Double.pi / om
        var prof0: [Double] = []   // (BH_MASSPROF: bins r 6–7 | 7–7.5 | 7.5–9.5 | 9.5–12 | 12–15.5 | 15.5–17 | 17–18)
        var sums = [[Double]](repeating: [0, 0, 0, 0], count: 3), samples = 0, clock = Date(), mass0 = 0.0   // (mass: r 9.5–12, against its first sample; ⟨B_z⟩ there, over the start's)
        print("  orbit    α_Maxwell (3 bands: r 7.5–9.5, 9.5–12, 12–15.5)     α_Reynolds")
        while disc.t < orbits * orbit {
            disc.advance(by: orbit / 8)
            if disc.t > 1e300 { print("mridiscturb: went bad"); return }
            let c = disc.cells; var now = [[Double]](repeating: [0, 0, 0, 0], count: 3), strict = [0.0, 0.0, 0.0], bzSum = 0.0, cnt = 0.0
            for i in 0..<n.0 {
                let r = disc.r(i); guard let b = bands.firstIndex(where: { r >= $0.0 && r < $0.1 }) else { continue }
                for k in 0..<n.2 {
                    var mv = 0.0, mr = 0.0
                    for j in 0..<n.1 { let x = c[(k * n.1 + j) * n.0 + i]; mv += Double(x[2] / x[0]); mr += Double(x[1] / x[0]) }
                    mv /= Double(n.1); mr /= Double(n.1)
                    for j in 0..<n.1 {
                        let x = c[(k * n.1 + j) * n.0 + i], d = Double(x[0]), br = Double(x[4]), bp = Double(x[5]), bz = Double(x[6])
                        now[b][0] -= br * bp; now[b][1] += d * Double(x[1]) / d * (Double(x[2]) / d - mv)
                        strict[b] += d * (Double(x[1]) / d - mr) * (Double(x[2]) / d - mv)   // (ρ δv_r δv_φ: both means taken out)
                        now[b][2] += cs * cs * d; now[b][3] += 0.5 * (br * br + bp * bp + bz * bz)
                        if b == 1 { bzSum += bz; cnt += 1 }
                        if strat && b == 1 && disc.t / orbit > 3 { let z = abs(zc(k)) * om / cs; if z < 1 { midB += 0.5 * (br * br + bp * bp + bz * bz); midP += cs * cs * d } else if z > 1.5 { topB += 0.5 * (br * br + bp * bp + bz * bz); topP += cs * cs * d } }
                    }
                }
            }
            let o = disc.t / orbit
            if mass0 == 0 { mass0 = now[1][2] }
            if ProcessInfo.processInfo.environment["BH_MASSPROF"] != nil, Int((o * 8).rounded()) % 32 == 0 || prof0.isEmpty {
                // (the gas mass by radius, each bin over its own at the start, and the whole ring's: where the gas goes)
                let edges = [6.0, 7.0, 7.5, 9.5, 12, 15.5, 17, 18.01]; var m = [Double](repeating: 0, count: edges.count - 1)
                for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 { let r = disc.r(i); if let b = (0..<m.count).first(where: { r >= edges[$0] && r < edges[$0 + 1] }) { m[b] += Double(c[(k * n.1 + j) * n.0 + i][0]) * r } } } }
                if prof0.isEmpty { prof0 = m }
                print(String(format: "  mass %5.1f orbits:", o), zip(m, prof0).map { String(format: "%.2f", $0 / $1) }.joined(separator: " "), String(format: " total %.2f", m.reduce(0, +) / prof0.reduce(0, +)))
            }
            if Int((o * 8).rounded()) % 8 == 0 {
                print(String(format: "  %5.1f    %7.4f %7.4f %7.4f        %7.4f %7.4f %7.4f     mass %.2f  β %.1f  ⟨B_z⟩ %.2f", o, now[0][0] / now[0][2], now[1][0] / now[1][2], now[2][0] / now[2][2],
                             now[0][1] / now[0][2], now[1][1] / now[1][2], now[2][1] / now[2][2], now[1][2] / mass0, now[1][2] / max(now[1][3], 1e-30), bzSum / max(cnt, 1) / vA))
            }
            if o > ProcessInfo.processInfo.environment["BH_AVGFROM"].flatMap(Double.init) ?? 3 { for b in 0..<3 { for m in 0..<4 { sums[b][m] += now[b][m] }; strictSum[b] += strict[b] }; samples += 1 }
        }
        guard samples > 0 else { return }
        print("mridiscturb: Maxwell/Reynolds with ρ δv_r δv_φ (both means out):", (0..<3).map { String(format: "%.1f", sums[$0][0] / max(strictSum[$0], 1e-30)) }.joined(separator: ", "))
        if strat && midB > 0 && topB > 0 { print(String(format: "mridiscturb: β (gas over magnetic pressure), r 9.5–12, orbits 3+: |z| < H %.1f, |z| > 1.5H %.2f", midP / midB, topP / topB)) }
        for (b, band) in bands.enumerated() {
            let m = sums[b][0] / sums[b][2], r = sums[b][1] / sums[b][2]
            print(String(format: "mridiscturb: r %.1f–%.1f: α = %.3f (Maxwell %.3f, Reynolds %.3f): Maxwell/Reynolds %.1f (≈ 3–4), α_mag = %.2f (≈ 0.4)",
                         band.0, band.1, m + r, m, r, m / r, sums[b][0] / sums[b][3]))
        }
        print(String(format: "mridiscturb: %d steps, %.1f s (%.1f s waiting on the GPU)", disc.steps, Date().timeIntervalSince(clock), disc.wall)); clock = Date()
    }

    /// --mridiscbench: GPU time a step on the turbulent ring's grid (a few orbits in, so the field and flow are turbulent), 5 runs of
    /// 100 steps at a fixed dt, median
    static func bench(dev: MTLDevice) {
        let rT = 10.0, om = omega(rT), cs = 0.1 * rT * om, Lz = cs / om, vA = 0.158 * cs, n = (96, 64, 32)
        guard let disc = try? MHDDisc(dev: dev, n: n, r: (6, 18), wedge: Double.pi / 2, Lz: Lz, cs: cs) else { return }
        disc.bz0 = vA
        var seed: UInt64 = 5
        func rnd() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5 }
        let u = disc.cells
        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let r = disc.r(i); u[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(1, Float(1e-3 * cs) * rnd(), Float(r * omega(r)) + Float(1e-3 * cs) * rnd(), Float(1e-3 * cs) * rnd(), 0, 0, Float(vA), 0)
        } } }
        disc.advance(by: 3 * 2 * Double.pi / om)
        var ts: [Double] = []
        for _ in 0..<5 { let g0 = disc.gpu; let t0 = disc.t; disc.advance(by: 0.05 * 100); _ = t0; ts.append((disc.gpu - g0)) }
        ts.sort()
        print(String(format: "mridiscbench: %.3f ms of GPU an M of simulated time (median of 5), %d steps in all", ts[2] / 5 * 1e3, disc.steps))
    }

    /// --mriticks: the app's way, 60 frames a second, each queuing about 4 ms of GPU (BH_BUDGET ms) without waiting: simulated M per
    /// second of wall time and GPU per frame, on the turbulent ring (3 orbits in first, the blocking way)
    static func ticks(dev: MTLDevice) {
        // (the app's own ring, MHDDisc.forApp: stratified unless BH_DEEPFLAT; advanced 4 orbits first, so past its growth)
        let om = omega(10.0)
        guard let disc = forApp(dev: dev, thick: ProcessInfo.processInfo.environment["BH_THICKTICK"] != nil) else { return }   // (BH_THICKTICK: the radio view's thick ring)
        let s0 = disc.steps
        disc.advance(by: 4 * 2 * Double.pi / om)
        do {   // what sets the step: the largest Courant rate in each direction, and which speed it comes from (in units of c_s)
            let c = disc.cells, n = disc.n, cs = disc.cs, dr = disc.dr, dphi = disc.dphi, dz = disc.dz
            var best = [(0.0, ""), (0.0, ""), (0.0, "")]
            for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
                let x = c[(k * n.1 + j) * n.0 + i], d = Double(max(x[0], 1e-6)), r = disc.r(i), b2 = Double(x[4] * x[4] + x[5] * x[5] + x[6] * x[6])
                let va = (b2 / d).squareRoot(), f = (cs * cs + b2 / d).squareRoot(), vk = r.squareRoot() / (r - 2)
                let v = [Double(x[1]) / d, Double(x[2]) / d - vk, Double(x[3]) / d], h = [dr, r * dphi, dz]
                for a in 0..<3 { let rate = (abs(v[a]) + f) / h[a]; if rate > best[a].0 { best[a] = (rate, String(format: "|v| %.1f, v_A %.1f, ρ %.2g, z/H %.1f at r %.1f", abs(v[a]) / cs, va / cs, d, (Double(k) + 0.5 - Double(n.2) / 2) * dz * omega(r) / cs, r)) } }
            } } }
            for (a, nm) in ["r", "φ", "z"].enumerated() { print(String(format: "mriticks: fastest %@ rate %.3g (%@)", nm, best[a].0, best[a].1)) }
        }
        let budget = (ProcessInfo.processInfo.environment["BH_BUDGET"].flatMap(Double.init) ?? 4) / 1000
        let t0 = disc.t, g0 = disc.gpu, w0 = Date(), st0 = disc.steps; var frames = 0, queued = 0
        _ = s0
        while Date().timeIntervalSince(w0) < 10 {
            if disc.tick(budget: budget) { queued += 1 }
            frames += 1
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0 / 60))
        }
        while disc.inFlight { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        let wall = Date().timeIntervalSince(w0)
        guard disc.t.isFinite else { print("mriticks: went bad"); return }
        print(String(format: "mriticks: %.1f M a second (%.2f orbits at r = 10 a minute), %.2f ms of GPU a frame, %d of %d frames queued a batch, %.0f steps a batch",
                     (disc.t - t0) / wall, (disc.t - t0) / wall * 60 / (2 * Double.pi / om), (disc.gpu - g0) / Double(frames) * 1e3, queued, frames,
                     disc.stepTime > 0 ? budget / disc.stepTime : 0))
        print(String(format: "mriticks: %d cells, %.3f ms of GPU a step, %.2f M a step (%d steps a frame on average)", disc.n.0 * disc.n.1 * disc.n.2,
                     (disc.gpu - g0) / Double(max(disc.steps - st0, 1)) * 1e3, (disc.t - t0) / Double(max(disc.steps - st0, 1)), (disc.steps - st0) / max(frames, 1)))
    }

    /// The app's 3-D gas (Settings.deep): the turbulent ring of --mridiscturb (r 6–18 M in Paczyński–Wiita gravity, a quarter of the
    /// orbit, h = 0.1, β = 80), started from weak noise (1% of c_s): turbulent by ~2 orbits at r = 10
    static func forApp(dev: MTLDevice, thick: Bool = false) -> MHDDisc? {
        // stratified (vertical gravity, ±2H, 32 heights: 8 per H; step 25), unless BH_DEEPFLAT: the unstratified slab, 16 heights.
        // thick (step 34, for the radio view's hot flow): H/r = 0.2 at r = 10, β = 1600, 64 heights (16 per H): step 30's thick flow,
        // whose turbulence lasts, where β = 80 or 400 decays
        let flat = !thick && ProcessInfo.processInfo.environment["BH_DEEPFLAT"] != nil
        let rT = 10.0, om = omega(rT), h = thick ? 0.2 : 0.1, cs = h * rT * om, Lz = (flat ? 1 : 4) * cs / om
        let beta0 = thick ? (ProcessInfo.processInfo.environment["BH_THICKBETA"].flatMap(Double.init) ?? 1600) : 400   // (BH_THICKBETA: the thick ring's start)
        let vA = (2.0 / beta0).squareRoot() * cs   /* β = 400 at the start (step 31): β = 80 blew out 80% of the ring in its first burst */
        let n = (96, 64, ProcessInfo.processInfo.environment["BH_DEEPNZ"].flatMap(Int.init) ?? (flat ? 16 : thick ? 64 : 32))
        guard let disc = try? MHDDisc(dev: dev, n: n, r: (6, 18), wedge: Double.pi / 2, Lz: Lz, cs: cs) else { return nil }
        disc.bz0 = vA; disc.strat = !flat; disc.thick = thick
        // (the Alfvén-speed ceiling, 3 c_s rather than 10 (step 33): the thin corona above the inner edge, where it binds, set the
        // step; at 3 the ring takes half the steps for the same orbits, its stresses within run-to-run scatter)
        disc.vAmax = 3
        if let v = ProcessInfo.processInfo.environment["BH_VAMAX"].flatMap(Double.init) { disc.vAmax = v }
        var seed: UInt64 = 5
        func rnd() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(Double(seed >> 11) / Double(1 << 53)) - 0.5 }
        let u = disc.cells, eps = Float((ProcessInfo.processInfo.environment["BH_SEED"].flatMap(Double.init) ?? 1e-2) * cs)   // (1% of c_s: still linear)
        for k in 0..<n.2 { for j in 0..<n.1 { for i in 0..<n.0 {
            let r = disc.r(i), z = (Double(k) + 0.5) * Lz / Double(n.2) - 0.5 * Lz, d = flat ? 1 : exp(-(1 / (r - 2) - 1 / ((r * r + z * z).squareRoot() - 2)) / (cs * cs))
            u[(k * n.1 + j) * n.0 + i] = SIMD8<Float>(Float(d), Float(d) * eps * rnd(), Float(d * r * omega(r)) + Float(d) * eps * rnd(), Float(d) * eps * rnd(), 0, 0, Float(vA), 0)
        } } }
        return disc
    }
}
