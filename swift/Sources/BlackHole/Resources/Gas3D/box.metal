#include <metal_stdlib>
using namespace metal;
struct P {
    int4 n;
    float4 L;
    float dt, t, q, cs, ch, alpha;
    int stage;
    float va2;
};

struct C { float d, mx, my, mz, bx, by, bz, psi; };
static inline int idx(int i, int j, int k, int4 n) { return (k * n.y + j) * n.x + i; }

// a cell, with the boundaries' rules: periodic in y and z; in x, the box's neighbour along the orbit, slid by qΩL_x t
static C at(device const C *U, int i, int j, int k, constant P &p) {
    int4 n = p.n;
    k = (k % n.z + n.z) % n.z;
    float shift = 0.0, dvy = 0.0;

    if (i < 0) {   // f(x − L_x, y) = f(x, y + qΩL_x t), v_y + qΩL_x
        i += n.x;
        shift = p.q * p.L.x * p.t;
        dvy = p.q * p.L.x;
    } else if (i >= n.x) {
        i -= n.x;
        shift = -p.q * p.L.x * p.t;
        dvy = -p.q * p.L.x;
    }

    if (shift == 0.0) {
        C c = U[idx(i, (j % n.y + n.y) % n.y, k, n)];
        return c;
    }

    float s = shift / (p.L.y / float(n.y)), fl = floor(s), f = s - fl;               // (linear between the two cells it falls between)
    int j0 = ((j + int(fl)) % n.y + n.y) % n.y, j1 = (j0 + 1) % n.y;
    C a = U[idx(i, j0, k, n)], b = U[idx(i, j1, k, n)], c;

    c.d = mix(a.d, b.d, f);
    c.mx = mix(a.mx, b.mx, f);
    c.my = mix(a.my, b.my, f);
    c.mz = mix(a.mz, b.mz, f);
    c.bx = mix(a.bx, b.bx, f);
    c.by = mix(a.by, b.by, f);
    c.bz = mix(a.bz, b.bz, f);
    c.psi = mix(a.psi, b.psi, f);
    c.my += c.d * dvy;
    return c;
}

// primitive: (ρ, v, B, ψ) as two float4s
struct W { float4 a, b; };   // a: ρ, vx, vy, vz; b: Bx, By, Bz, ψ
static inline W prim(C c) {
    W w;
    float d = max(c.d, 1e-6);

    w.a = float4(d, c.mx / d, c.my / d, c.mz / d);
    w.b = float4(c.bx, c.by, c.bz, c.psi);
    return w;
}

static inline float4 mc(float4 l, float4 m, float4 r) {
    float4 a = m - l, b = r - m, s = min(min(2.0 * abs(a), 2.0 * abs(b)), 0.5 * abs(a + b));
    return select(float4(0.0), sign(a) * s, a * b > 0.0);
}

// the flux through a face whose normal is axis `ax` (0 x, 1 y, 2 z), from the two sides' primitives
static void flux(W L, W R, int ax, constant P &p, thread float *F) {
    float cs2 = p.cs * p.cs;
    float FL[8], FR[8], UL[8], UR[8], smax = 0.0;

    for (int s = 0; s < 2; s++) {
        W w = s == 0 ? L : R;
        float d = w.a.x;
        float3 v = w.a.yzw, B = w.b.xyz;
        float vn = v[ax], Bn = B[ax], B2 = dot(B, B), pt = cs2 * d + 0.5 * B2;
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

    // GLM: the normal field and ψ, exactly (Dedner et al. 2002, eq. 41)
    float bl = L.b[ax], br = R.b[ax], pl = L.b.w, pr = R.b.w;

    F[4 + ax] = 0.5 * (pl + pr) - 0.5 * p.ch * (br - bl);
    F[7] = p.ch * p.ch * (0.5 * (bl + br)) - 0.5 * p.ch * (pr - pl);
}

kernel void mhdStep(constant P &p [[buffer(0)]], device const C *U [[buffer(1)]], device const C *base [[buffer(2)]], device C *out [[buffer(3)]],
                    uint3 id [[thread_position_in_grid]]) {
    int4 n = p.n;
    int i = int(id.x), j = int(id.y), k = int(id.z);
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
            W L, R;

            L.a = w[c0].a + 0.5 * sa;
            L.b = w[c0].b + 0.5 * sb;
            R.a = w[c0 + 1].a - 0.5 * ta;
            R.b = w[c0 + 1].b - 0.5 * tb;

            L.a.x = max(L.a.x, 1e-6);
            R.a.x = max(R.a.x, 1e-6);

            float F[8];
            flux(L, R, ax, p, F);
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

        if (o[0] < dmin) {
            float k = dmin / max(o[0], 1e-6);

            o[0] = dmin;
            o[1] *= k;
            o[2] *= k;
            o[3] *= k;
        }
    }

    C r;

    r.d = max(o[0], 1e-6);
    r.mx = o[1];
    r.my = o[2];
    r.mz = o[3];
    r.bx = o[4];
    r.by = o[5];
    r.bz = o[6];
    r.psi = o[7];
    out[idx(i, j, k, n)] = r;
}
