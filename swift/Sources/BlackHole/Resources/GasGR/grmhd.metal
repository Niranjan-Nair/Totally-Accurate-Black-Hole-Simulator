// General-relativistic ideal MHD round a spinning (and charged) hole: the hot gas of the radio view (Simulation/GRMHD.swift).
//
// The equations as Gammie, McKinney & Tóth 2003 (HARM, ApJ 589, 444) write them: mass, energy and momentum kept as ρu^t, T^t_t + ρu^t and
// T^t_i, on a grid in Kerr–Schild coordinates (x1 = ln r, x2 → θ, x3 = φ) that runs through the horizon. Finite volumes with HLLE fluxes
// (Einfeldt 1988) and van Leer's two steps (Stone & Gardiner 2009: a first-order half step, then a full one with slopes), as White, Stone
// & Quataert 2019 used for arrested discs. The field lives on the cells' faces and is moved by the electric field along their edges
// (constrained transport: Gardiner & Stone 2005, its E^c), so no field line ever ends. Back to densities and velocities by Kastaun,
// Kalinani & Ciolfi 2021 (Phys. Rev. D 103, 023018), which always finds the one solution. Cells round the poles share their φ
// (ring), as in H-AMR (Liska et al. 2022, ApJS 263, 26): else their width would set everyone's step.
// All in 32 bits: differences of nearly equal numbers (1 + u_t, γ − 1, 1 − α) are worked out in forms that keep their digits.
// Units G = M = c = 1, fields with 4π taken in (b²/2 is the magnetic pressure).
#include <metal_stdlib>
using namespace metal;

struct Grid {
    int n1, n2, n3, flat;             // cells in r, θ, φ; flat: no gravity, Cartesian (the tests)
    float dx1, dx2, dx3, dt;
    float a, q2, gam, sigmaMax;       // spin, charge², adiabatic index, the most b²/ρ
    float rhoMin, uMin, gammaMax, high;   // floors at r = 1; fastest; high: slopes (the full step), not steps (the half step)
    int wrap1, wrap2, hold, from;     // (the tests: periodic in x1, x2; hold: the outermost cells stay as they are); from: the first i of a dispatch
    int lo, hi, pad0, pad1;           // the shell of cells in hand, lo ≤ i < hi
};

// The conserved, times √−g: d = ρu^t, e = T^t_t + ρu^t, s = T^t_i; b: the field through the cell's lower faces
struct Cons { float d, e, s1, s2, s3, b1, b2, b3; };
// v: γ times the velocity past the observers at rest on the slices; b: B^i = *F^{it}, at the cell's centre
struct Prim { float rho, u, v1, v2, v3, b1, b2, b3; };

struct Geo {
    float z;                                  // g_tt + 1
    float t1, t3, g11, g13, g22, g33;         // the metric's other parts
    float i1t, i11, i13, i22, i33;            // its inverse's
    float al, oneMinusAl, gd;                 // lapse, √−g
};

static inline Geo metric(float r, float4 th, constant Grid &g) {   // th: sin²θ, sin θ cos θ, dθ/dx2, d²θ/dx2²
    Geo o;

    if (g.flat) {
        o.z = o.t1 = o.t3 = o.g13 = o.i1t = o.i13 = o.oneMinusAl = 0.0;
        o.g11 = o.g22 = o.g33 = o.i11 = o.i22 = o.i33 = o.al = o.gd = 1.0;
        return o;
    }

    float a = g.a, s2 = max(th.x, 1e-12), S = r * r + a * a * (1.0 - th.x), z = (2.0 * r - g.q2) / S, w = sqrt(1.0 + z);

    o.z = z;
    o.t1 = z * r;
    o.t3 = -a * z * s2;
    o.g11 = (1.0 + z) * r * r;
    o.g13 = -a * s2 * (1.0 + z) * r;
    o.g22 = S * th.z * th.z;
    o.g33 = s2 * (S + a * a * s2 * (1.0 + z));
    o.i1t = z / r;
    o.i11 = (r * r - 2.0 * r + a * a + g.q2) / (S * r * r);
    o.i13 = a / (S * r);
    o.i22 = 1.0 / o.g22;
    o.i33 = 1.0 / (S * s2);
    o.al = 1.0 / w;
    o.oneMinusAl = z / (w * (1.0 + w));
    o.gd = S * sqrt(th.x) * r * th.z;
    return o;
}

// u^μ, u_i, 1 + u_t; b² and the field's pull along the gas B·u; B_μ and B² (B^μ = (0, B^i)), 1/u^t
struct Flow { float ut, u1, u2, u3, l1, l2, l3, lt1, b2, bu, B_t, B_1, B_2, B_3, BB, i; };

static inline Flow flowOf(Prim p, Geo g) {
    Flow f;

    f.l1 = g.g11 * p.v1 + g.g13 * p.v3;
    f.l2 = g.g22 * p.v2;
    f.l3 = g.g13 * p.v1 + g.g33 * p.v3;

    float v2 = max(p.v1 * f.l1 + p.v2 * f.l2 + p.v3 * f.l3, 0.0), gam = sqrt(1.0 + v2), beta = g.al * g.al * g.i1t;

    f.ut = gam / g.al;
    f.u1 = p.v1 - gam * g.al * g.i1t;
    f.u2 = p.v2;
    f.u3 = p.v3;
    f.lt1 = g.oneMinusAl - g.al * v2 / (1.0 + gam) + beta * f.l1;
    f.i = 1.0 / f.ut;
    f.B_t = g.t1 * p.b1 + g.t3 * p.b3;
    f.B_1 = g.g11 * p.b1 + g.g13 * p.b3;
    f.B_2 = g.g22 * p.b2;
    f.B_3 = g.g13 * p.b1 + g.g33 * p.b3;
    f.BB = p.b1 * f.B_1 + p.b2 * f.B_2 + p.b3 * f.B_3;
    f.bu = p.b1 * f.l1 + p.b2 * f.l2 + p.b3 * f.l3;
    f.b2 = (f.BB + f.bu * f.bu) * f.i * f.i;
    return f;
}

// What crosses a face of direction d (1–3), or (0) is held, a cell: T^d_μ and the field's, times √−g. With b^μ = (B^μ + (B·u) u^μ)/u^t,
// b² u^d u_μ − b^d b_μ = [(B² u^d − (B·u) B^d) u_μ − (B^d + (B·u) u^d) B_μ]/u^t²: the terms in (B·u)², by far the largest in a
// fast flow along the field, cancel on paper rather than in 32 bits
static inline Cons flux(Prim p, Flow f, Geo g, float gam, int d) {
    float ud = d == 0 ? f.ut : d == 1 ? f.u1 : d == 2 ? f.u2 : f.u3, Bd = d == 0 ? 0.0 : d == 1 ? p.b1 : d == 2 ? p.b2 : p.b3;
    float hot = gam * p.u, pt = (gam - 1.0) * p.u + 0.5 * f.b2, m = p.rho * ud, i2 = f.i * f.i;
    float x = (f.BB * ud - f.bu * Bd) * i2, y = (Bd + f.bu * ud) * i2, w = (p.rho + hot) * ud + x;
    Cons c;

    c.d = g.gd * m;
    c.e = g.gd * (m * f.lt1 + (hot * ud + x) * (f.lt1 - 1.0) + (d == 0 ? pt : 0.0) - y * f.B_t);
    c.s1 = g.gd * (w * f.l1 + (d == 1 ? pt : 0.0) - y * f.B_1);
    c.s2 = g.gd * (w * f.l2 + (d == 2 ? pt : 0.0) - y * f.B_2);
    c.s3 = g.gd * (w * f.l3 + (d == 3 ? pt : 0.0) - y * f.B_3);
    c.b1 = d == 0 ? g.gd * p.b1 : g.gd * (p.b1 * ud - Bd * f.u1) * f.i;
    c.b2 = d == 0 ? g.gd * p.b2 : g.gd * (p.b2 * ud - Bd * f.u2) * f.i;
    c.b3 = d == 0 ? g.gd * p.b3 : g.gd * (p.b3 * ud - Bd * f.u3) * f.i;
    return c;
}

// The fastest signals along direction d (Gammie et al. 2003 § 3.2: the fast wave's dispersion, taken the same every way)
static inline float2 speeds(Prim p, Flow f, Geo g, float gam, int d) {
    float w = p.rho + gam * p.u, cs = gam * (gam - 1.0) * p.u / w, va = f.b2 / (f.b2 + w), c2 = min(cs + va - cs * va, 0.9999);
    float itt = -(1.0 + g.z), idt = d == 1 ? g.i1t : 0.0, idd = d == 1 ? g.i11 : d == 2 ? g.i22 : g.i33, ud = d == 1 ? f.u1 : d == 2 ? f.u2 : f.u3;
    float A = f.ut * f.ut * (1.0 - c2) - itt * c2, B = 2.0 * (f.ut * ud * (1.0 - c2) - idt * c2), C = ud * ud * (1.0 - c2) - idd * c2;
    float root = sqrt(max(B * B - 4.0 * A * C, 0.0));

    return float2(B - root, B + root) / (2.0 * A);
}

static inline int at(int i, int j, int k, constant Grid &g) { return (k * (g.n2 + 1) + j) * (g.n1 + 1) + i; }

// the slope a to carry on with, next to b before it: a itself if they are much alike, the lesser if not, none if they disagree
static inline float onward(float a, float b) { return a * b > 0.0 ? (abs(a) < 2.0 * abs(b) ? a : b) : 0.0; }

// (by its bits: the compiler takes it that no number is ever infinite or not a number)
static inline bool broken(float x) { return (as_type<uint>(x) & 0x7f800000u) == 0x7f800000u; }
static inline bool lost(Prim p) { return broken(p.rho) || broken(p.u) || broken(p.v1) || broken(p.v2) || broken(p.v3); }

// The cell at (i, j, k), off the grid too: past the outer end the last one's copy, with nothing let in from outside; past a pole the cell
// beyond it
static inline Prim cell(device const Prim *P, int i, int j, int k, constant Grid &g) {
    bool over = false;

    if (g.flat) {
        i = g.wrap1 ? (i + g.n1) % g.n1 : clamp(i, 0, g.n1 - 1);
        j = g.wrap2 ? (j + g.n2) % g.n2 : clamp(j, 0, g.n2 - 1);
    } else if (j < 0 || j >= g.n2) {
        j = j < 0 ? -1 - j : 2 * g.n2 - 1 - j;
        k += g.n3 / 2;
        over = true;
    }

    k += k < 0 ? g.n3 : k >= g.n3 ? -g.n3 : 0;

    Prim p = P[at(clamp(i, 0, g.n1 - 1), j, k, g)];

    // inside the horizon the flow goes on as it was going: a copy would put a kink in it, whose ripples, one cell long, climb out
    // through the horizon as no signal can
    // (as far as the last three cells agree on a slope: a ragged flow is carried on level)
    if (i < 0 && !g.flat) {
        Prim q = P[at(1, j, k, g)], o = P[at(2, j, k, g)];
        float n = float(-i);

        p.rho *= exp(n * onward(log(p.rho / q.rho), log(q.rho / o.rho)));
        p.u *= exp(n * onward(log(p.u / q.u), log(q.u / o.u)));
#define ONE(m) p.m += n * onward(p.m - q.m, q.m - o.m);
        ONE(v1) ONE(v2) ONE(v3) ONE(b1) ONE(b2) ONE(b3)
#undef ONE
    }

    if (over) {
        p.v2 = -p.v2;
        p.b2 = -p.b2;
    }

    return p;
}

// The value at the upper face of the middle of five cells: piecewise parabolic (Colella & Woodward 1984), or linear next to a jump
static inline float ppm(float a, float b, float c, float d, float e) {
    // the faces' values, between their neighbours
    float db = 0.5 * (c - a), dc = 0.5 * (d - b), dd = 0.5 * (e - c);
    float lb = (b - a) * (c - b) > 0.0 ? sign(db) * min3(abs(db), 2.0 * abs(b - a), 2.0 * abs(c - b)) : 0.0;
    float lc = (c - b) * (d - c) > 0.0 ? sign(dc) * min3(abs(dc), 2.0 * abs(c - b), 2.0 * abs(d - c)) : 0.0;
    float ld = (d - c) * (e - d) > 0.0 ? sign(dd) * min3(abs(dd), 2.0 * abs(d - c), 2.0 * abs(e - d)) : 0.0;
    float lo = 0.5 * (b + c) - (lc - lb) / 6.0, hi = 0.5 * (c + d) - (ld - lc) / 6.0;

    if ((hi - c) * (c - lo) <= 0.0) return c;

    float q = hi - lo, m = q * (c - 0.5 * (lo + hi));
    if (-q * q > 6.0 * m) hi = 3.0 * c - 2.0 * lo;

    return hi;
}

#define EACH(X) X(rho) X(u) X(v1) X(v2) X(v3) X(b1) X(b2) X(b3)

static inline Prim upper(Prim a, Prim b, Prim c, Prim d, Prim e, constant Grid &g) {
    Prim o;
#define ONE(m) o.m = ppm(a.m, b.m, c.m, d.m, e.m);
    EACH(ONE)
#undef ONE
    if (o.rho <= 0.0 || o.u <= 0.0) {
        o.rho = c.rho;
        o.u = c.u;
    }

    return o;
}

// Fluxes through the lower faces of direction d
static inline void faces(int d, device const Prim *P, device const Cons *S, device Cons *F, device const float *R, device const float4 *T, constant Grid &g, int3 p) {
    int i = p.x, j = p.y, k = p.z, me = at(i, j, k, g);
    int3 e = d == 1 ? int3(1, 0, 0) : d == 2 ? int3(0, 1, 0) : int3(0, 0, 1);
#define C(n) cell(P, i + (n) * e.x, j + (n) * e.y, k + (n) * e.z, g)
    Prim l = C(-1), r = C(0);

    if (g.high > 0.0) {
        Prim a = C(-3), b = C(-2), c = C(1), f = C(2), l0 = l, r0 = r;

        l = upper(a, b, l0, r0, c, g);
        r = upper(f, c, r0, l0, b, g);
    }
#undef C

    Geo G = metric(R[2 * i + (d == 1 ? 0 : 1)], T[2 * j + (d == 2 ? 0 : 1)], g);

    if (G.gd <= 0.0) {   // (a pole: nothing goes through)
        F[me] = Cons{0, 0, 0, 0, 0, 0, 0, 0};
        return;
    }

    float bn = (d == 1 ? S[me].b1 : d == 2 ? S[me].b2 : S[me].b3) / G.gd;

    if (d == 1) { l.b1 = r.b1 = bn; }
    if (d == 2) { l.b2 = r.b2 = bn; }
    if (d == 3) { l.b3 = r.b3 = bn; }

    if (!g.flat && d == 1) {   // nothing comes in from outside, nor out of the hole
        if (i == g.n1 && !g.hold) {
            float most = sqrt(1.0 + l.v1 * l.v1 * G.g11) * G.al * G.i1t;
            if (l.v1 < most) l.v1 = most;
            r = l;
        }
        if (i == 0) l = r;
    }

    Flow fl = flowOf(l, G), fr = flowOf(r, G);
    float2 cl = speeds(l, fl, G, g.gam, d), cr = speeds(r, fr, G, g.gam, d);
    float lo = min3(cl.x, cr.x, 0.0), hi = max3(cl.y, cr.y, 0.0), w = 1.0 / (hi - lo);
    Cons FL = flux(l, fl, G, g.gam, d), FR = flux(r, fr, G, g.gam, d), UL = flux(l, fl, G, g.gam, 0), UR = flux(r, fr, G, g.gam, 0), o;
#define ONE(m) o.m = (hi * FL.m - lo * FR.m + hi * lo * (UR.m - UL.m)) * w;
    ONE(d) ONE(e) ONE(s1) ONE(s2) ONE(s3) ONE(b1) ONE(b2) ONE(b3)
#undef ONE
    F[me] = o;
}

#define GIVEN device const Prim *P [[buffer(0)]], device const Cons *S [[buffer(1)]], device Cons *F [[buffer(2)]], device const float *R [[buffer(3)]], \
              device const float4 *T [[buffer(4)]], constant Grid &g [[buffer(5)]], uint3 id [[thread_position_in_grid]]

kernel void grFlux1(GIVEN) { faces(1, P, S, F, R, T, g, int3(id) + int3(g.from, 0, 0)); }
kernel void grFlux2(GIVEN) { faces(2, P, S, F, R, T, g, int3(id) + int3(g.from, 0, 0)); }
kernel void grFlux3(GIVEN) { faces(3, P, S, F, R, T, g, int3(id) + int3(g.from, 0, 0)); }

// E_i of a cell: −v × B, times √−g (grRecover keeps it)
static inline float3 electric(Prim p, Flow f, Geo G) {
    float3 v = float3(f.u1, f.u2, f.u3) / f.ut;

    return -G.gd * cross(v, float3(p.b1, p.b2, p.b3));
}

// The electric field along an edge, from the four faces and four cells round it (Gardiner & Stone 2005 eq. 43): the faces' mean, carried on to
// the edge by the slopes between cells and faces, each taken from the side the gas comes from, by the sign of the mass crossing the
// face (eq. 52: their E^c). The plain mean of both sides (eq. 41, E°) has nothing to damp a field that alternates from cell to cell: they found it
// oscillates, and here it filled the gas with a chessboard.
// x: faces across the first direction, at the edge's lower and upper cells along the second; y: the other way about; mx, my: the mass through
// them; c: the cells (lower, lower), (upper, lower), (lower, upper), (upper, upper)
static inline float corner(float2 x, float2 mx, float2 y, float2 my, float4 c) {
    float2 sx = 0.5 + 0.5 * sign(mx), sy = 0.5 + 0.5 * sign(my);   // (1: from the lower side)

    return 0.25 * (x.x + x.y + y.x + y.y + mix(y.y - c.y, y.x - c.x, sx.x) + mix(y.y - c.w, y.x - c.z, sx.y)
                   + mix(x.y - c.z, x.x - c.x, sy.x) + mix(x.y - c.w, x.x - c.y, sy.y));
}

// … along each of the cell's lower edges
kernel void grEdges(device const Cons *F1 [[buffer(1)]], device const Cons *F2 [[buffer(2)]], device const Cons *F3 [[buffer(6)]],
                    constant Grid &g [[buffer(5)]], device packed_float3 *E [[buffer(7)]],
                    device const packed_float3 *C [[buffer(8)]], uint3 id [[thread_position_in_grid]]) {
    int i = int(id.x) + g.from, j = id.y, k = id.z, i0 = min(i, g.n1 - 1), j0 = min(j, g.n2 - 1), im = max(i - 1, 0), jm = max(j - 1, 0), km = k > 0 ? k - 1 : g.n3 - 1;

    if (g.flat) {
        if (g.wrap1) {
            im = (i + g.n1 - 1) % g.n1;
            i0 = i % g.n1;
        }
        if (g.wrap2) {
            jm = (j + g.n2 - 1) % g.n2;
            j0 = j % g.n2;
        }
    }

    bool pole = !g.flat && (j == 0 || j == g.n2);
    // (cells off the ends in r: the last one's copy, at its own place)
#define EL(a, b, c) float3(C[at(a, b, c, g)])
    float3 c00 = EL(i0, j0, k), cm0 = EL(im, j0, k), c0m = EL(i0, jm, k), cmm = EL(im, jm, k), k00 = EL(i0, j0, km), km0 = EL(im, j0, km), k0m = EL(i0, jm, km);
#undef EL
    float3 e = 0.0;

    // (F^i of B^j is ∓E: F1(B2) = −E3, F1(B3) = E2, F2(B1) = E3, F2(B3) = −E1, F3(B1) = −E2, F3(B2) = E1)
#define F(n, a, b, c) F##n[at(a, b, c, g)]
    if (!pole) {
        Cons xl = F(1, i, jm, k), xu = F(1, i, j0, k), yl = F(2, im, j, k), yu = F(2, i0, j, k);
        e.z = corner(-float2(xl.b2, xu.b2), float2(xl.d, xu.d), float2(yl.b1, yu.b1), float2(yl.d, yu.d), float4(cmm.z, c0m.z, cm0.z, c00.z));

        Cons zl = F(3, i0, jm, k), zu = F(3, i0, j0, k), tl = F(2, i0, j, km);
        e.x = corner(-float2(tl.b3, yu.b3), float2(tl.d, yu.d), float2(zl.b2, zu.b2), float2(zl.d, zu.d), float4(k0m.x, k00.x, c0m.x, c00.x));
    }

    Cons pl = F(3, im, j0, k), pu = F(3, i0, j0, k), rl = F(1, i, j0, km), ru = F(1, i, j0, k);
    e.y = corner(-float2(pl.b1, pu.b1), float2(pl.d, pu.d), float2(rl.b3, ru.b3), float2(rl.d, ru.d), float4(km0.y, cm0.y, k00.y, c00.y));
#undef F
    E[at(i, j, k, g)] = e;
}

// ½ √−g T^{αβ} ∂g_αβ/∂x^ν: gravity's pull along r and θ
static inline float2 gravity(Prim p, Flow f, Geo G, float r, float4 th, constant Grid &g) {
    float a = g.a, s2 = th.x, sc = th.y, S = r * r + a * a * (1.0 - s2), z = G.z;
    float2 Sd = float2(2.0 * r, -2.0 * a * a * sc), zd = float2((2.0 - z * Sd.x) / S, -z * Sd.y / S), sd = float2(0.0, 2.0 * sc), rd = float2(1.0, 0.0);
    // T^{αβ}, the field's part as in flux
    float w = p.rho + g.gam * p.u + f.BB * f.i * f.i, pt = (g.gam - 1.0) * p.u + 0.5 * f.b2, i2 = f.i * f.i, n = f.bu * i2;
    float tt = w * f.ut * f.ut - pt * (1.0 + z), t1 = w * f.ut * f.u1 + pt * G.i1t - n * p.b1 * f.ut, t3 = w * f.ut * f.u3 - n * p.b3 * f.ut;
    float t11 = w * f.u1 * f.u1 + pt * G.i11 - 2.0 * n * p.b1 * f.u1 - p.b1 * p.b1 * i2;
    float t13 = w * f.u1 * f.u3 + pt * G.i13 - n * (p.b1 * f.u3 + p.b3 * f.u1) - p.b1 * p.b3 * i2;
    float t22 = w * f.u2 * f.u2 + pt * G.i22 - 2.0 * n * p.b2 * f.u2 - p.b2 * p.b2 * i2;
    float t33 = w * f.u3 * f.u3 + pt * G.i33 - 2.0 * n * p.b3 * f.u3 - p.b3 * p.b3 * i2;
    float2 dtt = zd, dt1 = zd * r + z * rd, dt3 = -a * (zd * s2 + z * sd), d11 = zd * r * r + (1.0 + z) * 2.0 * r * rd;
    float2 d13 = -a * (sd * (1.0 + z) * r + s2 * zd * r + s2 * (1.0 + z) * rd), d22 = Sd * th.z * th.z;
    float2 d33 = sd * (S + a * a * s2 * (1.0 + z)) + s2 * (Sd + a * a * (sd * (1.0 + z) + s2 * zd));
    float2 sum = 0.5 * (tt * dtt + t11 * d11 + t22 * d22 + t33 * d33) + t1 * dt1 + t3 * dt3 + t13 * d13;

    // (to x1 = ln r and x2; θ itself is stretched along x2)
    return G.gd * float2(sum.x * r, sum.y * th.z + t22 * S * th.z * th.w);
}

kernel void grUpdate(device const Prim *P [[buffer(0)]], device const Cons *F1 [[buffer(1)]], device const Cons *F2 [[buffer(2)]], device const Cons *F3 [[buffer(6)]],
                     device const float *R [[buffer(3)]], device const float4 *T [[buffer(4)]], constant Grid &g [[buffer(5)]], device const packed_float3 *E [[buffer(7)]],
                     device const Cons *S0 [[buffer(8)]], device Cons *S [[buffer(9)]], uint3 id [[thread_position_in_grid]]) {
    int i = int(id.x) + g.from, j = id.y, k = id.z, kp = k + 1 < g.n3 ? k + 1 : 0, me = at(i, j, k, g);
    float h1 = g.dt / g.dx1, h2 = g.dt / g.dx2, h3 = g.dt / g.dx3;
    Cons s = S0[me];
    float3 e = E[me];

    if (g.hold && i >= g.n1 - 4) {
        S[me] = s;
        return;
    }

    // the field: ∂B/∂t = −∇ × E round each face (those past the grid's end too)
    // (the face at a shell's inner end belongs to the shell inside, if there is one)
    if (j < g.n2 && (i > g.lo || g.lo == 0)) s.b1 -= h2 * (E[at(i, j + 1, k, g)][2] - e.z) - h3 * (E[at(i, j, kp, g)][1] - e.y);
    if (i < g.hi) s.b2 -= h3 * (E[at(i, j, kp, g)][0] - e.x) - h1 * (E[at(i + 1, j, k, g)][2] - e.z);

    if (i < g.hi && j < g.n2) {
        s.b3 -= h1 * (E[at(i + 1, j, k, g)][1] - e.y) - h2 * (E[at(i, j + 1, k, g)][0] - e.x);

        Cons a1 = F1[me], b1 = F1[at(i + 1, j, k, g)], a2 = F2[me], b2 = F2[at(i, j + 1, k, g)], a3 = F3[me], b3 = F3[at(i, j, kp, g)];
#define ONE(m) s.m -= h1 * (b1.m - a1.m) + h2 * (b2.m - a2.m) + h3 * (b3.m - a3.m);
        ONE(d) ONE(e) ONE(s1) ONE(s2) ONE(s3)
#undef ONE
        if (!g.flat) {
            float r = R[2 * i + 1];
            float4 th = T[2 * j + 1];
            Geo G = metric(r, th, g);
            Prim p = P[me];
            float2 pull = gravity(p, flowOf(p, G), G, r, th, g);

            s.s1 += g.dt * pull.x;
            s.s2 += g.dt * pull.y;
        }
    }

    if (i < g.hi || g.hi == g.n1) S[me] = s;
    else S[me].b1 = s.b1;
}

// Round the poles, cells share their φ in blocks of M[j]: what they hold is averaged, and the field through their faces, so that each step need
// only be as short as a block's width asks for. First the averages (a face between two rows: in the smaller of their blocks) …
kernel void grRing(device Cons *S [[buffer(0)]], device const int *M [[buffer(1)]], constant Grid &g [[buffer(5)]], uint3 id [[thread_position_in_grid]]) {
    int i = int(id.x) + g.from, j = id.y, k = id.z;

    if (j < g.n2 && M[j] > 1 && k % M[j] == 0) {
        int m = M[j];
        float d = 0, e = 0, s1 = 0, s2 = 0, s3 = 0, b1 = 0;

        for (int n = 0; n < m; n++) {
            Cons c = S[at(i, j, k + n, g)];
            d += c.d;
            e += c.e;
            s1 += c.s1;
            s2 += c.s2;
            s3 += c.s3;
            b1 += c.b1;
        }

        float w = 1.0 / float(m);

        for (int n = 0; n < m; n++) {
            device Cons &c = S[at(i, j, k + n, g)];
            c.b1 = b1 * w;
            if (i >= g.hi) continue;

            c.d = d * w;
            c.e = e * w;
            c.s1 = s1 * w;
            c.s2 = s2 * w;
            c.s3 = s3 * w;
        }
    }

    if (j == 0 || j >= g.n2 || i >= g.hi) return;

    int m = min(M[j - 1], M[j]);
    if (m < 2 || k % m != 0) return;

    float b = 0;
    for (int n = 0; n < m; n++) b += S[at(i, j, k + n, g)].b2;
    for (int n = 0; n < m; n++) S[at(i, j, k + n, g)].b2 = b / float(m);
}

// … then the field along φ inside each block, so that still no field line ends
kernel void grRingPhi(device Cons *S [[buffer(0)]], device const int *M [[buffer(1)]], constant Grid &g [[buffer(5)]], uint3 id [[thread_position_in_grid]]) {
    int i = int(id.x) + g.from, j = id.y, k = id.z, m = M[j];
    if (m < 2 || k % m != 0) return;

    float b = S[at(i, j, k, g)].b3;

    for (int n = 0; n + 1 < m; n++) {
        int c = at(i, j, k + n, g);

        b -= g.dx3 * ((S[at(i + 1, j, k + n, g)].b1 - S[c].b1) / g.dx1 + (S[at(i, j + 1, k + n, g)].b2 - S[c].b2) / g.dx2);
        S[at(i, j, k + n + 1, g)].b3 = b;
    }
}

// Back from what is conserved to the gas (Kastaun et al. 2021 §§ II–III, for an ideal gas: h₀ = 1); p: its field, already known. D = αρu^t, over 0
static inline Prim solve(Cons c, Prim p, Geo G, float D, constant Grid &g) {
    float w = 1.0 / G.gd;

    // what the observers at rest on the slices see, over D (their eqs. 20–25)
    float f = G.al * w / D, s1 = c.s1 * f, s2 = c.s2 * f, s3 = c.s3 * f, beta = G.al * G.al * G.i1t;
    float q = -c.e * w / D + G.oneMinusAl / G.al + beta * s1 / G.al;
    float r1 = (G.i11 + G.al * G.al * G.i1t * G.i1t) * s1 + G.i13 * s3, r2 = G.i22 * s2, r3 = G.i13 * s1 + G.i33 * s3;
    float rr = max(r1 * s1 + r2 * s2 + r3 * s3, 0.0), n = G.al / sqrt(D), b1 = p.b1 * n, b2 = p.b2 * n, b3 = p.b3 * n;
    float bb = b1 * (G.g11 * b1 + 2.0 * G.g13 * b3) + G.g22 * b2 * b2 + G.g33 * b3 * b3, rb = s1 * b1 + s2 * b2 + s3 * b3;
    float across = max(bb * rr - rb * rb, 0.0), v0 = rr / (1.0 + rr), lo = 0.0, hi = 1.0, flo = -1.0, fhi = 1.0, mu = 1.0, v2 = 0.0, W = 1.0, eps = 0.0, x = 1.0;
    int side = 0;

    for (int n = 0; n < 24; n++) {
        x = 1.0 / (1.0 + mu * bb);

        float rf = x * (rr * x + mu * (1.0 + x) * rb * rb), qf = q - 0.5 * bb - 0.5 * mu * mu * x * x * across;

        v2 = min(mu * mu * rf, v0);
        W = 1.0 / sqrt(1.0 - v2);
        eps = max(W * (qf - mu * rf) + v2 * W * W / (1.0 + W), 0.0);

        float a = (g.gam - 1.0) * eps / (1.0 + eps), nu = (1.0 + a) * max((1.0 + eps) / W, 1.0 + qf - mu * rf), fm = mu - 1.0 / (nu + rf * mu);

        if (abs(fm) < 2e-7 * mu || hi - lo < 1e-7 * hi) break;

        // (the secant between the two sides; a side that stays twice running has its value halved: Illinois)
        if (fm > 0.0) {
            hi = mu;
            fhi = fm;
            if (side == 1) flo *= 0.5;
            side = 1;
        } else {
            lo = mu;
            flo = fm;
            if (side == -1) fhi *= 0.5;
            side = -1;
        }

        mu = n % 6 == 5 ? 0.5 * (lo + hi) : (lo * fhi - hi * flo) / (fhi - flo);
    }

    float t = W * mu * x;

    p.rho = D / W;
    p.u = p.rho * eps;
    p.v1 = t * (r1 + mu * rb * b1);
    p.v2 = t * (r2 + mu * rb * b2);
    p.v3 = t * (r3 + mu * rb * b3);
    return p;
}

// The gas from what is conserved, and the floors: where the field outweighs the gas too far (b²/ρ over sigmaMax, in the jets) or the gas is all
// but gone, some is put in, as every such code must (Porth et al. 2019 § 3). It comes in at rest on the slices (McKinney, Tchekhovskoy &
// Blandford 2012, MNRAS 423, 3083, appendix): moving along with a flow at γ it would bring γ² its own energy
kernel void grRecover(device Prim *P [[buffer(0)]], device Cons *S [[buffer(1)]], device const float *R [[buffer(3)]], device const float4 *T [[buffer(4)]],
                      constant Grid &g [[buffer(5)]], device atomic_uint *count [[buffer(2)]], device packed_float3 *E [[buffer(6)]], uint3 id [[thread_position_in_grid]]) {
    int i = int(id.x) + g.from, j = id.y, k = id.z, me = at(i, j, k, g);
    float r = R[2 * i + 1];
    Geo G = metric(r, T[2 * j + 1], g);
    Cons c = S[me];
    float w = 1.0 / G.gd;
    Prim p;

    p.b1 = 0.5 * (c.b1 + S[at(i + 1, j, k, g)].b1) * w;
    p.b2 = 0.5 * (c.b2 + S[at(i, j + 1, k, g)].b2) * w;
    p.b3 = 0.5 * (c.b3 + S[at(i, j, k + 1 < g.n3 ? k + 1 : 0, g)].b3) * w;

    float rhoF = g.flat ? g.rhoMin : g.rhoMin * pow(r, -1.5), uF = g.flat ? g.uMin : g.uMin * pow(r, -2.5), D = G.al * c.d * w;
    bool poor = !(D > 0.1 * rhoF) || broken(D) || broken(c.e) || broken(c.s1) || broken(c.s2) || broken(c.s3);   // (the gas is gone, or its solution lost)

    if (!poor) {
        Prim found = solve(c, p, G, D, g);

        poor = lost(found);
        if (!poor) p = found;
    }

    if (poor) {
        p.rho = rhoF;
        p.u = uF;
        p.v1 = p.v2 = p.v3 = 0.0;
    }

    bool changed = poor;

    float b2 = flowOf(p, G).b2, rhoLeast = max(rhoF, b2 / g.sigmaMax), uLeast = max(uF, b2 / (30.0 * g.sigmaMax));

    if (!poor && (p.rho < rhoLeast || p.u < uLeast)) {
        Prim more = { max(rhoLeast - p.rho, 0.0), max(uLeast - p.u, 0.0), 0, 0, 0, 0, 0, 0 };
        Cons extra = flux(more, flowOf(more, G), G, g.gam, 0);

        c.d += extra.d;
        c.e += extra.e;
        c.s1 += extra.s1;
        c.s2 += extra.s2;
        c.s3 += extra.s3;

        Prim found = solve(c, p, G, G.al * c.d * w, g);

        if (!lost(found)) p = found;   // (if it is: the gas moves as it did before the top-up)
        b2 = flowOf(p, G).b2;
        rhoLeast = max(rhoF, b2 / g.sigmaMax);
        uLeast = max(uF, b2 / (30.0 * g.sigmaMax));
        changed = true;
    }

    // (what is still short, by a little, as it is)
    p.rho = max(p.rho, rhoLeast);
    p.u = max(p.u, uLeast);

    if (p.u > 50.0 * p.rho && !g.flat) {
        p.u = 50.0 * p.rho;
        changed = true;
    }

    float v2 = p.v1 * (G.g11 * p.v1 + 2.0 * G.g13 * p.v3) + G.g22 * p.v2 * p.v2 + G.g33 * p.v3 * p.v3, most = g.gammaMax * g.gammaMax - 1.0;

    if (v2 > most) {
        float s = sqrt(most / v2);

        p.v1 *= s;
        p.v2 *= s;
        p.v3 *= s;
        changed = true;
    }

    Flow f = flowOf(p, G);

    P[me] = p;
    E[me] = electric(p, f, G);

    if (changed) {
        Cons s = flux(p, f, G, g.gam, 0);

        s.b1 = c.b1;
        s.b2 = c.b2;
        s.b3 = c.b3;
        S[me] = s;
        atomic_fetch_add_explicit(count, 1, memory_order_relaxed);
    }
}

// The fastest any signal crosses a cell, per unit time (the three ways' sum), at each radius
kernel void grRate(device const Prim *P [[buffer(0)]], device const int *M [[buffer(1)]], device atomic_uint *best [[buffer(2)]], device const float *R [[buffer(3)]],
                   device const float4 *T [[buffer(4)]], constant Grid &g [[buffer(5)]], uint3 id [[thread_position_in_grid]]) {
    int i = id.x, j = id.y;
    Geo G = metric(R[2 * i + 1], T[2 * j + 1], g);
    Prim p = P[at(i, j, id.z, g)];
    Flow f = flowOf(p, G);
    float2 a = speeds(p, f, G, g.gam, 1), b = speeds(p, f, G, g.gam, 2), c = speeds(p, f, G, g.gam, 3);
    float rate = max(abs(a.x), abs(a.y)) / g.dx1 + (g.n2 > 1 ? max(abs(b.x), abs(b.y)) / g.dx2 : 0.0) + (g.n3 > 1 ? max(abs(c.x), abs(c.y)) / (g.dx3 * float(M[j])) : 0.0);

    // (positive floats are in the order of their bits. A cell that has gone bad says so, as infinity: the fast max would pass over it)
    bool bad = lost(p) || broken(p.b1) || broken(p.b2) || broken(p.b3);

    atomic_fetch_max_explicit(&best[i], bad ? 0x7f800000u : as_type<uint>(rate), memory_order_relaxed);
}

// ── Each shell of radii at its own pace ──
// Signals cross a cell in a time ∝ r, so a shell twice as far out can take steps twice as long (H-AMR's local steps, Liska et al. 2022 § 2; the
// order and the mending of fluxes as Berger & Colella 1989). The outer shell goes first, seeing the inner one as it is; then the inner one takes
// its two steps, seeing the outer one's cells between what they were and are. What crossed the face between them is then set right to what
// the inner one's two steps say, and the electric field along its edges, so nothing is made or lost there and field lines stay closed.
struct Strip { int i0, width, keep, pad; float w; };   // cells from i0; w: how far from a to b; keep: the face at i0 isn't these cells' to set
struct Both { Prim p; Cons s; };

static inline int inStrip(uint3 id, constant Strip &q, constant Grid &g) { return (id.z * (g.n2 + 1) + id.y) * q.width + id.x; }

kernel void grSave(device const Prim *P [[buffer(0)]], device const Cons *S [[buffer(1)]], device Both *a [[buffer(2)]], constant Grid &g [[buffer(5)]],
                   constant Strip &q [[buffer(6)]], uint3 id [[thread_position_in_grid]]) {
    int me = at(q.i0 + id.x, id.y, id.z, g), to = inStrip(id, q, g);

    a[to].p = P[me];
    a[to].s = S[me];
}

kernel void grPut(device Prim *P [[buffer(0)]], device Cons *S [[buffer(1)]], device const Both *a [[buffer(2)]], device const float *R [[buffer(3)]],
                  device const float4 *T [[buffer(4)]], constant Grid &g [[buffer(5)]], constant Strip &q [[buffer(6)]], device const Both *b [[buffer(7)]],
                  device packed_float3 *E [[buffer(8)]], uint3 id [[thread_position_in_grid]]) {
    int i = q.i0 + id.x, me = at(i, id.y, id.z, g), from = inStrip(id, q, g);
    Both x = a[from], y = b[from];
    Prim p;
#define ONE(m) p.m = mix(x.p.m, y.p.m, q.w);
    EACH(ONE)
#undef ONE
    if (!q.keep || id.x > 0) S[me].b1 = mix(x.s.b1, y.s.b1, q.w);
    S[me].b2 = mix(x.s.b2, y.s.b2, q.w);
    S[me].b3 = mix(x.s.b3, y.s.b3, q.w);

    if (int(id.y) < g.n2) {
        Geo G = metric(R[2 * i + 1], T[2 * id.y + 1], g);

        P[me] = p;
        E[me] = electric(p, flowOf(p, G), G);
    }
}

struct Tally { float d, e, s1, s2, s3, e2, e3; };

// What has crossed the face at i0, times w (w < 0: the outer shell's own count, which the inner one's is to replace)
kernel void grTally(device Tally *a [[buffer(0)]], device const Cons *F [[buffer(1)]], device const packed_float3 *E [[buffer(2)]], constant Grid &g [[buffer(5)]],
                    constant Strip &q [[buffer(6)]], uint2 id [[thread_position_in_grid]]) {
    int me = at(q.i0, id.x, id.y, g), n = id.y * (g.n2 + 1) + id.x;
    Tally t = { 0, 0, 0, 0, 0, 0, 0 };

    if (q.w > 0.0) t = a[n];

    if (int(id.x) < g.n2) {
        t.d += q.w * F[me].d;
        t.e += q.w * F[me].e;
        t.s1 += q.w * F[me].s1;
        t.s2 += q.w * F[me].s2;
        t.s3 += q.w * F[me].s3;
        t.e2 += q.w * E[me][1];
    }

    t.e3 += q.w * E[me][2];
    a[n] = t;
}

kernel void grMend(device const Tally *a [[buffer(0)]], device Cons *S [[buffer(1)]], constant Grid &g [[buffer(5)]], constant Strip &q [[buffer(6)]],
                   uint2 id [[thread_position_in_grid]]) {
    Tally t = a[id.y * (g.n2 + 1) + id.x];
    device Cons &c = S[at(q.i0, id.x, id.y, g)];
    float h = 1.0 / g.dx1;

    c.b2 -= h * t.e3;
    if (int(id.x) >= g.n2) return;

    c.d += h * t.d;
    c.e += h * t.e;
    c.s1 += h * t.s1;
    c.s2 += h * t.s2;
    c.s3 += h * t.s3;
    c.b3 += h * t.e2;
}

// What is conserved, from the gas, at the start; the field through the faces stays as it is
kernel void grConserve(device const Prim *P [[buffer(0)]], device Cons *S [[buffer(1)]], device const float *R [[buffer(3)]], device const float4 *T [[buffer(4)]],
                       constant Grid &g [[buffer(5)]], uint3 id [[thread_position_in_grid]]) {
    int me = at(id.x, id.y, id.z, g);
    Geo G = metric(R[2 * id.x + 1], T[2 * id.y + 1], g);
    Prim p = P[me];
    Cons c = S[me], s = flux(p, flowOf(p, G), G, g.gam, 0);

    s.b1 = c.b1;
    s.b2 = c.b2;
    s.b3 = c.b3;
    S[me] = s;
}

// For the pictures (Shaders/08-trace-gas.metal): ln ρ, ln u/ρ, and the motion and field along r, θ and φ in lengths rather than coordinates, the field
// over r^−1.25 × 100; w of the way from one moment, A, to the next, B
kernel void grShow(device const Prim *A [[buffer(0)]], device const Prim *B [[buffer(1)]], constant float &w [[buffer(2)]], device const float *R [[buffer(3)]],
                   device const float4 *T [[buffer(4)]], constant Grid &g [[buffer(5)]], texture3d<float, access::write> a [[texture(0)]],
                   texture3d<float, access::write> b [[texture(1)]], uint3 id [[thread_position_in_grid]]) {
    Prim x = A[at(id.x, id.y, id.z, g)], y = B[at(id.x, id.y, id.z, g)], p;
#define ONE(m) p.m = mix(x.m, y.m, w);
    EACH(ONE)
#undef ONE
    float r = R[2 * id.x + 1];
    float4 th = T[2 * id.y + 1];
    float3 size = float3(r, r * th.z, r * sqrt(th.x)), v = float3(p.v1, p.v2, p.v3) * size, f = float3(p.b1, p.b2, p.b3) * size * 100.0 * pow(r, 1.25);

    a.write(float4(log(p.rho), log(p.u / p.rho), v.xy), id);
    b.write(float4(v.z, f), id);
}
