#include <metal_stdlib>
using namespace metal;
struct D {
    int4 n;
    float4 g;
    float dt, cs, ch, alpha;
    int stage;
    float va2, bz0, zone;
    float fargo, pad0, pad1, pad2;
};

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
    float R = sqrt(r * r + z * z);
    return rho0(r, p) * exp(-(1.0 / (r - 2.0) - 1.0 / (R - 2.0)) / (p.cs * p.cs));
}
static inline float vphi(float r, constant D &p) { return p.pad2 > 0.0 ? sqrt(max(r / ((r - 2.0) * (r - 2.0)) - 3.0 * p.cs * p.cs, 1e-12)) : sqrt(r) / (r - 2.0); }
static inline float bzOf(float r, constant D &p) { return p.pad2 > 0.0 ? p.bz0 * pow(r / 10.0, -1.5) : p.bz0; }
static inline C at(device const C *U, int i, int j, int k, constant D &p) {
    int4 n = p.n;

    j = (j % n.y + n.y) % n.y;
    k = (k % n.z + n.z) % n.z;

    if ((i < 0 || i >= n.x) && p.zone > 0.0) {
        float r = p.g.x + (float(i) + 0.5) * p.g.y;
        C c;

        c.d = eqd(r, zOf(k, p), p);
        c.mr = 0.0;
        c.mp = c.d * vphi(r, p);
        c.mz = 0.0;
        c.br = 0.0;
        c.bp = 0.0;
        c.bz = bzOf(r, p);
        c.psi = 0.0;
        return c;
    }

    return U[idx(clamp(i, 0, n.x - 1), j, k, n)];
}

static inline W prim(C c) {
    W w;
    float d = max(c.d, 1e-6);

    w.a = float4(d, c.mr / d, c.mp / d, c.mz / d);
    w.b = float4(c.br, c.bp, c.bz, c.psi);
    return w;
}

static inline float4 mc(float4 l, float4 m, float4 r) {
    float4 a = m - l, b = r - m, s = min(min(2.0 * abs(a), 2.0 * abs(b)), 0.5 * abs(a + b));
    return select(float4(0.0), sign(a) * s, a * b > 0.0);
}

static void flux(W L, W R, int ax, float cs, float ch, float vf, thread float *F) {   // vf: the frame's speed along the face normal (orbital advection)
    float cs2 = cs * cs, FL[8], FR[8], UL[8], UR[8], smax = 0.0;

    for (int s = 0; s < 2; s++) {
        W w = s == 0 ? L : R;
        float d = w.a.x;
        float3 v = w.a.yzw, B = w.b.xyz;
        float vn = v[ax] - vf, Bn = B[ax], B2 = dot(B, B), pt = cs2 * d + 0.5 * B2;
        float a2 = cs2, b2 = B2 / d, cf = sqrt(0.5 * (a2 + b2 + sqrt(max((a2 + b2) * (a2 + b2) - 4.0 * a2 * Bn * Bn / d, 0.0))));

        smax = max(smax, abs(vn) + cf);
        thread float *f = s == 0 ? FL : FR;
        thread float *u = s == 0 ? UL : UR;
        f[0] = d * vn;
        for (int c = 0; c < 3; c++) f[1 + c] = d * v[c] * vn - B[c] * Bn + (c == ax ? pt : 0.0);
        for (int c = 0; c < 3; c++) f[4 + c] = c == ax ? 0.0 : vn * B[c] - Bn * v[c];
        f[7] = 0.0;
        u[0] = d;
        u[1] = d * v.x;
        u[2] = d * v.y;
        u[3] = d * v.z;
        u[4] = B.x;
        u[5] = B.y;
        u[6] = B.z;
        u[7] = w.b.w;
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
    float a = cs2 + B2 / d;
    return sqrt(0.5 * (a + sqrt(max(a * a - 4.0 * cs2 * Bn * Bn / d, 0.0))));
}

static inline void state(float d, float3 v, float3 B, int ax, float cs2, thread float *U, thread float *F) {
    float u = v[ax], Bn = B[ax], pt = cs2 * d + 0.5 * dot(B, B);

    U[0] = d;
    F[0] = d * u;

    for (int c = 0; c < 3; c++) {
        U[1 + c] = d * v[c];
        F[1 + c] = d * v[c] * u - B[c] * Bn + (c == ax ? pt : 0.0);
        U[4 + c] = B[c];
        F[4 + c] = c == ax ? 0.0 : u * B[c] - Bn * v[c];
    }
}

static void hlld(W L, W R, int ax, float cs, float Bn, thread float *F) {
    float cs2 = cs * cs, dL = L.a.x, dR = R.a.x;
    float3 vL = L.a.yzw, vR = R.a.yzw, BL = L.b.xyz, BR = R.b.xyz;

    BL[ax] = Bn;
    BR[ax] = Bn;

    float uL = vL[ax], uR = vR[ax], cfL = fastSpeed(dL, dot(BL, BL), Bn, cs2), cfR = fastSpeed(dR, dot(BR, BR), Bn, cs2);
    float SL = min(uL - cfL, uR - cfR), SR = max(uL + cfL, uR + cfR);
    float UL[7], UR[7], FL[7], FR[7];

    state(dL, vL, BL, ax, cs2, UL, FL);
    state(dR, vR, BR, ax, cs2, UR, FR);

    if (SL >= 0.0) {
        for (int c = 0; c < 7; c++) F[c] = FL[c];
        return;
    }

    if (SR <= 0.0) {
        for (int c = 0; c < 7; c++) F[c] = FR[c];
        return;
    }

    float iS = 1.0 / (SR - SL), ds = max((SR * dR - SL * dL - (FR[0] - FL[0])) * iS, 1e-6), us = (SR * FL[0] - SL * FR[0] + SL * SR * (dR - dL)) * iS / ds;
    float sq = sqrt(ds), SsL = us - abs(Bn) / sq, SsR = us + abs(Bn) / sq;

    // the outer states' tangential velocity and field
    float3 vsL = vL, vsR = vR, BsL = BL, BsR = BR;

    for (int side = 0; side < 2; side++) {
        float S = side == 0 ? SL : SR, d = side == 0 ? dL : dR, u = side == 0 ? uL : uR;
        float3 v = side == 0 ? vL : vR, B = side == 0 ? BL : BR, vs = v, Bs = B;
        float den = d * (S - u) * (S - us) - Bn * Bn, num = d * (S - u) * (S - u) - Bn * Bn;

        if (abs(den) > 1e-8 * max(num, 1e-20)) {   // (else degenerate, S ≈ S*: the outer state is the side's own)
            for (int c = 0; c < 3; c++) if (c != ax) {
                vs[c] = v[c] - Bn * B[c] * (us - u) / den;
                Bs[c] = B[c] * num / den;
            }
        }

        vs[ax] = us;

        if (side == 0) {
            vsL = vs;
            BsL = Bs;
        } else {
            vsR = vs;
            BsR = Bs;
        }
    }

    float UsL[7], UsR[7], Uc[7], dummy[7];

    state(ds, vsL, BsL, ax, cs2, UsL, dummy);
    state(ds, vsR, BsR, ax, cs2, UsR, dummy);

    if (SsL >= 0.0) {
        for (int c = 0; c < 7; c++) F[c] = FL[c] + SL * (UsL[c] - UL[c]);
        return;
    }

    if (SsR <= 0.0) {
        for (int c = 0; c < 7; c++) F[c] = FR[c] + SR * (UsR[c] - UR[c]);
        return;
    }

    float sg = Bn > 0.0 ? 1.0 : (Bn < 0.0 ? -1.0 : 0.0);
    float3 vc = 0.5 * (vsL + vsR) + 0.5 * sg * (BsR - BsL) / sq, Bc = 0.5 * (BsL + BsR) + 0.5 * sg * sq * (vsR - vsL);

    vc[ax] = us;
    Bc[ax] = Bn;
    state(ds, vc, Bc, ax, cs2, Uc, dummy);
    for (int c = 0; c < 7; c++) F[c] = FL[c] + SL * (UsL[c] - UL[c]) + SsL * (Uc[c] - UsL[c]);
}

// The same interface as flux: GLM's face values first (Dedner et al. 2002), then HLLD in the frame moving at vf along the normal,
// then back: the momentum along the normal gains vf × the mass flux
static void fluxHLLD(W L, W R, int ax, float cs, float ch, float vf, thread float *F) {
    float bl = L.b[ax], br = R.b[ax], pl = L.b.w, pr = R.b.w;
    float Bm = 0.5 * (bl + br) - 0.5 * (pr - pl) / ch, pm = 0.5 * (pl + pr) - 0.5 * ch * (br - bl);
    W Lf = L, Rf = R;

    Lf.a[1 + ax] -= vf;
    Rf.a[1 + ax] -= vf;

    float G[7];
    hlld(Lf, Rf, ax, cs, Bm, G);
    for (int c = 0; c < 7; c++) F[c] = G[c];
    F[1 + ax] += vf * G[0];
    F[4 + ax] = pm;
    F[7] = ch * ch * Bm;
}

// For the picture: each ring's mean density over φ and z (discRowMean), then each column's density averaged over z, over that mean
// (discMap; and the speed round the orbit likewise, as a fraction off the mean), into a map n_r wide and 2π/wedge × n_φ round (the wedge repeated)
kernel void discRowMean(constant D &p [[buffer(0)]], device const C *U [[buffer(1)]], device float *mean [[buffer(4)]], uint i [[thread_position_in_grid]]) {
    int4 n = p.n;
    if (int(i) >= n.x) return;
    float s = 0.0, v = 0.0, b2 = 0.0;

    for (int k = 0; k < n.z; k++) for (int j = 0; j < n.y; j++) {
        C c = U[idx(int(i), j, k, n)];

        s += c.d;
        v += c.mp;
        b2 += c.br * c.br + c.bp * c.bp + c.bz * c.bz;
    }

    // (density-weighted: the thin layers above count for their mass)
    mean[i] = s / float(n.y * n.z);
    mean[n.x + int(i)] = v / max(s, 1e-6);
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
    int4 n = p.n;
    if (int(id.x) >= n.x || id.y >= out.get_height()) return;
    int j = int(id.y) % n.y;
    float s = 0.0, v = 0.0, ql = 0.0, qu = 0.0;
    float3 bl = 0.0, bu = 0.0;

    for (int k = 0; k < n.z; k++) {
        C c = U[idx(int(id.x), j, k, n)];

        s += c.d;
        v += c.mp;

        float b2 = c.br * c.br + c.bp * c.bp + c.bz * c.bz;

        if (2 * k < n.z) {
            bl += float3(c.br, c.bp, c.bz);
            ql += b2;
        } else {
            bu += float3(c.br, c.bp, c.bz);
            qu += b2;
        }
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
    int4 n = p.n;
    int i = int(id.x), j = int(id.y), k = int(id.z);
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
            W L, R;

            L.a = w[c0].a + 0.5 * sa;
            L.b = w[c0].b + 0.5 * sb;
            R.a = w[c0 + 1].a - 0.5 * ta;
            R.b = w[c0 + 1].b - 0.5 * tb;

            L.a.x = max(L.a.x, 1e-6);
            R.a.x = max(R.a.x, 1e-6);

            float F[8], vfr = ax == 1 ? p.fargo * sqrt(rc) / (rc - 2.0) : 0.0;

            // (φ faces: relative to the circular orbit)
            if (p.pad0 > 0.0) fluxHLLD(L, R, ax, p.cs, p.ch, vfr, F);
            else flux(L, R, ax, p.cs, p.ch, vfr, F);
            float sg = side == 0 ? 1.0 : -1.0;

            if (ax == 0) {
                float rf = rc + (side == 0 ? -0.5 : 0.5) * dr, a1 = rf / rc, a2 = a1 * a1;

                dU[0] += sg * F[0] * a1 / dr;
                dU[1] += sg * F[1] * a1 / dr;
                dU[2] += sg * F[2] * a2 / dr;
                dU[3] += sg * F[3] * a1 / dr;
                dU[4] += sg * F[4] / dr;
                dU[5] += sg * F[5] / dr;
                dU[6] += sg * F[6] * a1 / dr;
                dU[7] += sg * F[7] * a1 / dr;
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

        dU[1] += (u.mp * vp - u.bp * u.bp + pt) / rc - gg * rc;
        dU[3] -= gg * z;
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

        if (p.zone > 0.0 && rc < rin + p.zone) {
            float x = (rin + p.zone - rc) / p.zone;

            R = x * x;
            tau = 2.0 * M_PI_F * sqrt(rin) * (rin - 2.0);
        }

        if (p.zone > 0.0 && rc > rout - p.zone) {
            float x = (rc - rout + p.zone) / p.zone;

            R = x * x;
            tau = 2.0 * M_PI_F * sqrt(rout) * (rout - 2.0);
        }

        // the Alfvén-speed ceiling (a density floor where the field is strong); in the zones, which only absorb, it tightens towards
        // c_s at the edge (step 37): their thin corona over the inner edge set the step, and nothing there is meant to be physics
        float va2 = mix(p.va2, min(p.va2, p.cs * p.cs), R);
        float b2 = o[4] * o[4] + o[5] * o[5] + o[6] * o[6], dmin = b2 / va2;

        if (o[0] < dmin) {
            float kk = dmin / max(o[0], 1e-6);

            o[0] = dmin;
            o[1] *= kk;
            o[2] *= kk;
            o[3] *= kk;
        }

        if (R > 0.0) {
            float lam = p.dt * R / tau, e0 = eqd(rc, zOf(k, p), p), x0[8] = {e0, 0.0, e0 * vphi(rc, p), 0.0, 0.0, 0.0, bzOf(rc, p), 0.0};
            for (int c = 0; c < 8; c++) o[c] = (o[c] + lam * x0[c]) / (1.0 + lam);
        }
    }

    C r;

    r.d = max(o[0], 1e-6);
    r.mr = o[1];
    r.mp = o[2];
    r.mz = o[3];
    r.br = o[4];
    r.bp = o[5];
    r.bz = o[6];
    r.psi = o[7];
    out[idx(i, j, k, n)] = r;
}

// The fastest signal crossing a cell, per unit time (the three directions' Courant rates added, as for an unsplit scheme), its
// maximum over the grid kept by an atomic max on the float's bits (positive floats order as their bits do; NaN sorts above ∞, so a
// bad cell shows)
kernel void discRate(constant D &p [[buffer(0)]], device const C *U [[buffer(1)]], device atomic_uint *best [[buffer(4)]], uint3 id [[thread_position_in_grid]]) {
    int4 n = p.n;
    int i = int(id.x), j = int(id.y), k = int(id.z);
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
    int4 n = p.n;
    int i = int(id.x), j = int(id.y), k = int(id.z);
    if (i >= n.x || j >= n.y || k >= n.z) return;
    float rc = p.g.x + (float(i) + 0.5) * p.g.y, s = p.dt / (sqrt(rc) * (rc - 2.0)) / p.g.z, N = floor(s), f = s - N;
    int jn = j - int(N);
    float q[4][8];

    for (int o = 0; o < 4; o++) {   // cells jn − 2 … jn + 1
        C c = at(U, i, jn - 2 + o, k, p);
        float v[8] = {c.d, c.mr, c.mp, c.mz, c.br, c.bp, c.bz, c.psi};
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
    C c;

    c.d = max(r[0], 1e-6);
    c.mr = r[1];
    c.mp = r[2];
    c.mz = r[3];
    c.br = r[4];
    c.bp = own.bp;
    c.bz = r[6];
    c.psi = own.psi;

    out[idx(i, j, k, n)] = c;
}
