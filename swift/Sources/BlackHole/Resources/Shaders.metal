// The per-pixel half, as stages:
//   traceRays  follow light back from the camera and record its paths through the gas   (only when the camera moves)
//   shade      march those paths through the turbulent gas                              (every frame)
//   backdrop   the sky                                                              (only when the camera moves)
//   resolve    share the light between neighbouring pixels and put the sky behind it
//   reduce, haloMap, tone   exposure reading, lens glare, film curve, all from that picture
//   present    anti-alias and scale to the window
//   bakeGas, bakeLight   the clouds, and the light that reaches them from the centre   (every frame)
//   bakeSky    the galaxy, once, at startup
// Renderer.swift puts the constants (A, Q2, ROUT, RH, RIN, …) in front of this text before compiling it.
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float4 C;              // camera position
    float4 K;              // Kerr–Schild k there; w: f
    float4 U0, E0, E1, E2; // ray at screen position s: V = U0 + (E0 + s.x E1 + s.y E2) / √(1 + us²|s|²)
    float4 view;           // us, sin(az), cos(az), az
    float4 film;           // exposure, star scale, free fall, –
    uint4  size;           // width, height, first row of this strip, –
    uint4  pace;           // samples along each ray, –, –, –
    float4 fine[16];       // the same as below for the small eddies
    float4 gen[16];        // turbulence, two generations in each of 8 zones of radius: texture offset (xy), weight, age
    float4 stale;          // x: how much older the gas map is than this moment, M of the disc's time (it is made every other frame)
    float4 echo[16];       // the corona's light, next to its mean, at 64 moments going back from now, ECHO.y apart (M)
    float4 echoInfo;       // x: 1 if it varies; y: the spacing; z: the jets' table's spacing
    float4 jecho[16];      // the same, longer ago and coarser: for the jets, whose plasma takes thousands of M to get far
};

// The fluid grid (stepFlow): its step, and where its cells are: radius rmin e^{(j+½) dl}, j up from 0
struct Marker { float rc, phic, dr, dphi, t, p0, p1, p2; };   // an eddy the census found: centre (r, φ), extent, when
static inline float sq(float x) { return x * x; }
struct Flow { float dt, time, rmin, dl, rh, beta, isco, cs, force, alpha, field, eta, fargo, solver; int stage; float spin, epi; int row0; };   // row0: the first ring a dispatch steps (a multiple of 8: the inner rings step more often)   // epi: gravity that gives Kerr's epicycles (see flowGrav)   // fargo: orbital advection on; solver: 1 HLLC + MC, 0 Rusanov + minmod   // field: the dynamo's strength (0: no field); eta: resistivity, as α

// A ray's path through the gas, as cubic pieces (end points, momenta, affine length, how wide the pixel's beam of light is at either end:
// see beam), and the light of whatever lies beyond them. The pieces are kept together for all the rays, as many as each has (most of a
// picture can have none or one: room for a few in every pixel's record would mostly go unused).
struct Piece { short a[3], b[3]; half pa[3], pb[3]; half len; ushort foot; half ta, tb; };   // ta, tb: coordinate time at either end, M (< 0: before now)
// They are kept as the points where they begin and end: one piece's end is the next one's start, the very same numbers, wherever the
// ray goes on through the gas, so that point is kept once (18 bytes a piece instead of 32; where the ray leaves the gas and comes back,
// the two ends are both kept). from: whether a piece starts at this point; len: its length.
struct Point { short x[3]; half p[3]; half t; half len; uchar foot, from; };
struct Rec { half em[3]; half tr; uint more[3]; uint spread; half jet[3]; half pad; };   // jet: the jets' light in front of the disc (XYZ)   // spread: see spreadOf   // more: where its points are, in up to three runs of up to CHUNK (start × 16 + how many)
constant int CHUNK = 15, RUNS = 3;   // (each run starts with the last one's last point: 42 pieces at most, more than a fall through a see-through disc takes)
#define POS (32000.0 / (ROUT + 6.0))   // position units per M

constant float3x3 XYZ2RGB = float3x3(float3(3.2406, -0.9689, 0.0557), float3(-1.5372, 1.8758, -0.2040), float3(-0.4986, 0.0415, 1.0570));
static inline bool bad(float x) { return (as_type<uint>(x) & 0x7fffffffu) >= 0x7f800000u; }   // NaN or ∞, fast-math proof
// ─────────────────────────── noise ───────────────────────────
static inline uint hu(uint x) { x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16; return x; }
static inline float h21(uint2 p, uint s) { return float(hu(p.x * 1597334677u ^ hu(p.y ^ s * 3812015801u))) / 4294967295.0; }
static inline float h31(int3 p, uint s) { return float(hu(uint(p.x) * 1597334677u ^ hu(uint(p.y) * 3812015801u ^ hu(uint(p.z) ^ s * 2654435761u)))) / 4294967295.0; }
static float vnoise3(float3 x, uint s) {
    float3 i = floor(x), f = x - i, u = f * f * (3.0 - 2.0 * f); int3 c = int3(i);
    return mix(mix(mix(h31(c, s), h31(c + int3(1, 0, 0), s), u.x), mix(h31(c + int3(0, 1, 0), s), h31(c + int3(1, 1, 0), s), u.x), u.y),
               mix(mix(h31(c + int3(0, 0, 1), s), h31(c + int3(1, 0, 1), s), u.x), mix(h31(c + int3(0, 1, 1), s), h31(c + int3(1, 1, 1), s), u.x), u.y), u.z);
}

// ─────────────────────────── the gas's flow ───────────────────────────
// From the Rust renderer's hydro.frag: compressible gas dynamics of the disc, solved live. Vertically integrated Euler equations on
// a log-polar grid (φ across, r up), conservative finite volumes, MUSCL reconstruction with a minmod limiter, Rusanov fluxes, Heun
// (RK2) steps: two passes of this kernel a step.
//   state  U = (Σ, Σ v_r, Σ r v_φ): angular momentum is conserved exactly
//   gravity: the pseudo-Kerr force of Artemova, Björnsson & Novikov (1996), g(r) = 1 / (r^{2−β} (r − r₊)^β), β = r_isco / r₊ − 1,
//            which puts the horizon and the innermost stable orbit where they are, so gas orbits outside the ISCO and plunges inside
//   pressure: locally isothermal, c_s = (H/r) v_K (Shakura & Sunyaev 1973); α viscosity carries angular momentum out
//   stirring: the magnetorotational instability needs 3-D MHD; a small random acceleration that turns with the gas stands in for it.
//            The spiral shocks, shear, clumps and streams are the fluid's own response.
//   magnetic field (FIELD > 0): ideal MHD in the disc's plane, with resistivity. The field is kept as its vector potential A (B = ∇ × A ẑ,
//            the grid's fourth channel), so it has no divergence by construction, and field lines are A's contours. A is carried with the
//            gas (∂A/∂t + v·∇A = η∇²A: the field is frozen in, and the shear winds it into toroidal field); the field pushes back on the
//            gas with the Lorentz force J × B, J = −∇²A, which is its pressure and its tension, and its Maxwell stress −B_r B_φ carries
//            angular momentum out (what really drives accretion). A field in a plane can't keep itself going (Cowling's theorem):
//            the 3-D dynamo that does is stood in for by small loops of field, made where the stirring is, that turn with the gas.
// This sets where the disc is dense on the large scale; the clumps and eddies (bakeGas, eddy) are the turbulence below its cells.
// The fluid's gravity, g(r) = v_K²/r. Either a pseudo-Newtonian force with the right ISCO, 1/(r^{2−β}(r − r_h)^β) (after Paczyński &
// Wiita 1980), or (epi) the force whose orbits have Kerr's own ratio of radial epicyclic to orbital frequency, κ²/Ω² = 1 − 6/r +
// 8a r^{−3/2} − 3a²/r² (Okazaki, Kato & Fukue 1987): in a Newtonian disc κ²/Ω² = d ln(r³g)/d ln r, which integrates to
// g = e^{F(r)}/r², F = 6/r − (16/3) a r^{−3/2} + (3/2) a²/r². Same ISCO (where κ = 0), and exactly Kerr's shear, d ln Ω/d ln r, and
// its κ, the restoring force of the waves and eddies the inner disc grows; its orbits run fast near the hole (Ω e^{F/2}: 1.6× at the
// ISCO of a = 0, 2.5× at a = 0.9), where the other force's run 1.5× and 1.6× fast, with κ²/Ω² up to 5× Kerr's.
static inline float flowGrav(float r, constant Flow &h) {
    if (h.epi > 0.5) { float a = h.spin; return exp(6.0 / r - (16.0 / 3.0) * a * pow(r, -1.5) + 1.5 * a * a / (r * r)) / (r * r); }
    return 1.0 / (pow(r, 2.0 - h.beta) * pow(max(r - h.rh, 1e-4), h.beta));
}
static inline float flowRadius(float i, constant Flow &h) { return h.rmin * exp((i + 0.5) * h.dl); }
static float3 flowPrim(int2 c, int2 size, texture2d<float, access::read> U, constant Flow &h) {
    if (c.y >= size.y) {   // outer edge: a reservoir feeding the disc
        float r = flowRadius(float(c.y), h);
        return float3(pow(r / h.isco, -0.5), -0.003, sqrt(r * flowGrav(r, h) * (1.0 - 1.5 * h.cs * h.cs)));   // (in equilibrium: P ∝ r^−3/2 holds it up a little)
    }
    bool inner = c.y < 0;
    c = int2((c.x + size.x) % size.x, max(c.y, 0));
    float4 u = U.read(uint2(c));
    float r = flowRadius(float(c.y), h), sig = max(u.x, 1e-5);
    float3 w = float3(sig, u.y / sig, u.z / (sig * r));
    if (inner) w.y = min(w.y, 0.0);   // the hole only swallows
    return w;
}
static inline float3 minmod(float3 a, float3 b) { return 0.5 * (sign(a) + sign(b)) * min(abs(a), abs(b)); }
static inline float minmod1(float a, float b) { return 0.5 * (sign(a) + sign(b)) * min(abs(a), abs(b)); }
// the vector potential: round the orbit, and flat beyond the grid's edges (no field crosses them)
static inline float flowA(int2 c, int2 size, texture2d<float, access::read> U) {
    return U.read(uint2((c.x + size.x) % size.x, clamp(c.y, 0, size.y - 1))).w;
}
// ∂A along one direction, from the upwind side, with limited slopes (second order where A is smooth): v ∂A
static inline float upwind(float v, float m2, float m1, float a0, float p1, float p2) {
    float s0 = minmod1(a0 - m1, p1 - a0);
    return v > 0.0 ? (a0 + 0.5 * s0) - (m1 + 0.5 * minmod1(m1 - m2, a0 - m1)) : (p1 - 0.5 * minmod1(p1 - a0, p2 - p1)) - (a0 - 0.5 * s0);
}
// The field B = (B_r, B_φ) = ((1/r) ∂A/∂φ, −∂A/∂r) at a cell, and its current J = −∇²A (log-polar: ∇² = (∂²_{ln r} + ∂²_φ)/r²)
static float3 flowB(int2 c, int2 size, texture2d<float, access::read> U, constant Flow &h) {
    float r = flowRadius(float(c.y), h), dphi = 2.0 * M_PI_F / float(size.x), a0 = flowA(c, size, U);
    float ae = flowA(c + int2(1, 0), size, U), aw = flowA(c - int2(1, 0), size, U), an = flowA(c + int2(0, 1), size, U), as = flowA(c - int2(0, 1), size, U);
    return float3((ae - aw) / (2.0 * r * dphi), -(an - as) / (2.0 * r * h.dl), -((an + as - 2.0 * a0) / (h.dl * h.dl) + (ae + aw - 2.0 * a0) / (dphi * dphi)) / (r * r));
}
static float3 fluxR(float3 L, float3 R, float rf, float cs, float ca) {   // Rusanov flux of (Σ, Σv_r, Σ r v_φ) through a radial face at rf
    float3 fl = float3(L.x * L.y, L.x * L.y * L.y + L.x * cs * cs, rf * L.x * L.y * L.z);   // (ca: the Alfvén speed, for the fastest wave)
    float3 fr = float3(R.x * R.y, R.x * R.y * R.y + R.x * cs * cs, rf * R.x * R.y * R.z);
    float s = max(abs(L.y), abs(R.y)) + sqrt(cs * cs + ca * ca);
    float3 ul = float3(L.x, L.x * L.y, rf * L.x * L.z), ur = float3(R.x, R.x * R.y, rf * R.x * R.z);
    return 0.5 * (fl + fr) - 0.5 * s * (ur - ul);
}
static float3 fluxP(float3 L, float3 R, float r, float cs, float ca) {   // … and through an azimuthal face at r
    float3 fl = float3(L.x * L.z, L.x * L.y * L.z, r * (L.x * L.z * L.z + L.x * cs * cs));
    float3 fr = float3(R.x * R.z, R.x * R.y * R.z, r * (R.x * R.z * R.z + R.x * cs * cs));
    float s = max(abs(L.z), abs(R.z)) + sqrt(cs * cs + ca * ca);
    float3 ul = float3(L.x, L.x * L.y, r * L.x * L.z), ur = float3(R.x, R.x * R.y, r * R.x * R.z);
    return 0.5 * (fl + fr) - 0.5 * s * (ur - ul);
}
// The less diffusive solver (SOLVER 1): HLL for the mass and the normal momentum, with the tangential velocity carried upwind of
// the contact, by the sign of the mass flux: the isothermal HLLC (Toro 2009, ch. 10; it is what Mignone 2007's isothermal HLLD becomes
// without a field). Rusanov's single wave speed smears tangential jumps, the shear layers eddies are made of; this keeps them sharp.
static inline float3 mc(float3 a, float3 b) {   // monotonised-central limiter (van Leer 1977): steeper than minmod, still monotone
    float3 m = min(min(2.0 * abs(a), 2.0 * abs(b)), 0.5 * abs(a + b));
    return select(float3(0.0), sign(a) * m, a * b > 0.0);
}
static inline float2 hll(float sl, float ul, float sr, float ur, float c, float cs) {   // (Σ, Σu) flux; c: the fastest wave's speed
    float SL = min(ul, ur) - c, SR = max(ul, ur) + c;
    float2 FL = float2(sl * ul, sl * ul * ul + sl * cs * cs), FR = float2(sr * ur, sr * ur * ur + sr * cs * cs);
    if (SL >= 0.0) return FL;
    if (SR <= 0.0) return FR;
    return (SR * FL - SL * FR + SL * SR * (float2(sr, sr * ur) - float2(sl, sl * ul))) / (SR - SL);
}
static float3 hllcR(float3 L, float3 R, float rf, float cs, float ca) {   // (Σ, Σv_r, Σ r v_φ) through a radial face at rf
    float2 F = hll(L.x, L.y, R.x, R.y, sqrt(cs * cs + ca * ca), cs);
    return float3(F, rf * F.x * (F.x > 0.0 ? L.z : R.z));
}
// … through an azimuthal face at r, relative to the orbit vk that the shift carries (FARGO: vk is the mean orbit; 0 without it):
// the φ-momentum's flux there is that of the residual, F_Σu + vk F_Σ
static float3 hllcP(float3 L, float3 R, float r, float cs, float ca, float vk) {
    float2 F = hll(L.x, L.z - vk, R.x, R.z - vk, sqrt(cs * cs + ca * ca), cs);
    return float3(F.x, F.x * (F.x > 0.0 ? L.y : R.y), r * (F.y + vk * F.x));
}
kernel void stepFlow(constant Flow &h [[buffer(0)]], texture2d<float, access::read> U [[texture(0)]], texture2d<float, access::read> base [[texture(1)]],
                     texture2d<float> noise [[texture(2)]], texture2d<float, access::write> out [[texture(3)]], uint2 id0 [[thread_position_in_grid]]) {
    uint2 id = id0 + uint2(0, h.row0);
    int2 size = int2(U.get_width(), U.get_height()), c = int2(id);
    if (c.x >= size.x || c.y >= size.y) return;
    float dphi = 2.0 * M_PI_F / float(size.x), r = flowRadius(float(c.y), h), rp = r * exp(0.5 * h.dl), rm = r * exp(-0.5 * h.dl);
    float3 w0 = flowPrim(c, size, U, h);
    float3 r1 = flowPrim(c + int2(0, 1), size, U, h), r2 = flowPrim(c + int2(0, 2), size, U, h);
    float3 l1 = flowPrim(c - int2(0, 1), size, U, h), l2 = flowPrim(c - int2(0, 2), size, U, h);
    float3 e1 = flowPrim(c + int2(1, 0), size, U, h), e2 = flowPrim(c + int2(2, 0), size, U, h);
    float3 q1 = flowPrim(c - int2(1, 0), size, U, h), q2 = flowPrim(c - int2(2, 0), size, U, h);
    // limited slopes, then the states either side of each of the four faces
    bool hi = h.solver > 0.5;
    float3 s0r = hi ? mc(w0 - l1, r1 - w0) : minmod(w0 - l1, r1 - w0), s1r = hi ? mc(r1 - w0, r2 - r1) : minmod(r1 - w0, r2 - r1), sm1r = hi ? mc(l1 - l2, w0 - l1) : minmod(l1 - l2, w0 - l1);
    float3 s0p = hi ? mc(w0 - q1, e1 - w0) : minmod(w0 - q1, e1 - w0), s1p = hi ? mc(e1 - w0, e2 - e1) : minmod(e1 - w0, e2 - e1), sm1p = hi ? mc(q1 - q2, w0 - q1) : minmod(q1 - q2, w0 - q1);
    float vkp = sqrt(rp * flowGrav(rp, h)), vkm = sqrt(rm * flowGrav(rm, h)), vk = sqrt(r * flowGrav(r, h)), cs = h.cs * vk;
    // the field here, and how much it may push: where the gas is so thin that the Alfvén speed would pass 0.1 c (in the plunge's
    // near-vacuum), the field's push is scaled down to that, as GRMHD codes floor the density where the field dominates
    float3 bj = h.field != 0.0 ? flowB(c, size, U, h) : 0.0;   // (field < 0: a field, but no dynamo, for the winding test)
    float b2 = bj.x * bj.x + bj.y * bj.y, cap = min(1.0, 0.01 * w0.x / max(b2, 1e-30)), ca = sqrt(cap * b2 / w0.x);
    float3 Fp = hi ? hllcR(w0 + 0.5 * s0r, r1 - 0.5 * s1r, rp, h.cs * vkp, ca) : fluxR(w0 + 0.5 * s0r, r1 - 0.5 * s1r, rp, h.cs * vkp, ca);
    float3 Fm = hi ? hllcR(l1 + 0.5 * sm1r, w0 - 0.5 * s0r, rm, h.cs * vkm, ca) : fluxR(l1 + 0.5 * sm1r, w0 - 0.5 * s0r, rm, h.cs * vkm, ca);
    float vo = h.fargo > 0.5 ? vk : 0.0;   // the orbit the shift carries
    // α viscosity: the r–φ shear stress carries angular momentum out through each radial face, −ν Σ r² dΩ/dr per unit length,
    // ν = α c_s² / Ω (KerrPhysics Viscosity.faceFlux, tested on a spreading ring)
    float rr = r * exp(h.dl), rl = r * exp(-h.dl), csp = h.cs * vkp, csm = h.cs * vkm;
    Fp.z -= h.alpha * csp * csp / (vkp / rp) * 0.5 * (w0.x + r1.x) * rp * rp * (r1.z / rr - w0.z / r) / (rr - r);
    Fm.z -= h.alpha * csm * csm / (vkm / rm) * 0.5 * (l1.x + w0.x) * rm * rm * (w0.z / r - l1.z / rl) / (r - rl);
    float3 Gp = hi ? hllcP(w0 + 0.5 * s0p, e1 - 0.5 * s1p, r, cs, ca, vo) : fluxP(w0 + 0.5 * s0p, e1 - 0.5 * s1p, r, cs, ca);
    float3 Gm = hi ? hllcP(q1 + 0.5 * sm1p, w0 - 0.5 * s0p, r, cs, ca, vo) : fluxP(q1 + 0.5 * sm1p, w0 - 0.5 * s0p, r, cs, ca);
    float3 dU = -(rp * Fp - rm * Fm) / (r * r * h.dl) - (Gp - Gm) / (r * dphi);
    float sig = w0.x;
    dU.y += sig * (w0.z * w0.z + cs * cs) / r - sig * flowGrav(r, h);   // geometric and gravitational sources
    // stirring: a random acceleration frozen into rings that turn at the orbital rate and slowly re-randomise, about one
    // sound-crossing per orbit in strength
    constexpr sampler smp(filter::linear, mip_filter::linear, address::repeat);
    float om = vk / r, lr = log(r / h.rmin), band = floor(lr / 0.14), rb = h.rmin * exp((band + 0.5) * 0.14), omb = sqrt(flowGrav(rb, h) / rb);
    float phi = (float(c.x) + 0.5) * dphi;
    float2 uv = float2((phi - omb * h.time) / (2.0 * M_PI_F) * 5.0 + band * 0.37, lr * 3.0 + h.time * om * 0.01);
    float2 kick = noise.sample(smp, uv).rg + noise.sample(smp, uv * 3.1 + 0.5).gr - 1.0, acc = h.force * cs * om * kick;
    dU.y += sig * acc.x; dU.z += sig * acc.y * r;
    float dA = 0.0;
    if (h.field != 0.0) {
        // Lorentz force J ẑ × B = (−J B_φ, J B_r): on the radial momentum, and as a torque on the angular momentum
        dU.y -= cap * bj.z * bj.y; dU.z += cap * bj.z * bj.x * r;
        // induction: carried with the gas, from upwind
        float a0 = flowA(c, size, U);
        float dAdphi = upwind(w0.z - vo, flowA(c - int2(2, 0), size, U), flowA(c - int2(1, 0), size, U), a0, flowA(c + int2(1, 0), size, U), flowA(c + int2(2, 0), size, U)) / dphi;
        float dAdl = upwind(w0.y, flowA(c - int2(0, 2), size, U), flowA(c - int2(0, 1), size, U), a0, flowA(c + int2(0, 1), size, U), flowA(c + int2(0, 2), size, U)) / h.dl;
        // resistivity η = η_α c_s²/Ω (a magnetic Prandtl number α/η_α): lets field lines reconnect, which the winding needs to end
        dA = -(w0.y * dAdl + (w0.z - vo) * dAdphi) / r - h.eta * cs * cs / om * bj.z;
        // the dynamo: small loops of field, a scale height or so across, made as the stirring is and turning with the gas, as strong as
        // gives β ≈ 2Σc_s²/B² of order 10–100 where FIELD is 1 (what 3-D simulations of the MRI settle to)
        float2 lv = noise.sample(smp, uv * 2.3 + float2(0.21, 0.67)).rg - 0.5;
        float s0 = pow(r / h.isco, -0.5), bt = sqrt(2.0 * s0 * cs * cs / 30.0);
        dA += max(h.field, 0.0) * bt * (h.cs * r) * om * 2.0 * (lv.x + 0.5 * lv.y);
    }
    float4 un = U.read(id) + h.dt * float4(dU, dA);
    if (h.stage == 1) un = 0.5 * base.read(id) + 0.5 * un;
    // the outermost rings relax to the reservoir, so waves leave instead of reflecting
    float edge = smoothstep(float(size.y) * 0.93, float(size.y), float(c.y) + 0.5);
    float3 res = float3(pow(r / h.isco, -0.5), 0.0, 0.0); res.yz = float2(-0.003 * res.x, res.x * r * vk * sqrt(1.0 - 1.5 * h.cs * h.cs));   // (the equilibrium orbit, as the seed's: a faster one would leave a shear layer to roll up)
    un.xyz = mix(un.xyz, res, edge * min(1.0, h.dt * om * 4.0)); un.w *= 1.0 - edge * min(1.0, h.dt * om * 4.0);   // (the field leaves too)
    un.x = max(un.x, 1e-4);   // floors keep the scheme alive in the near-vacuum of the plunge
    float vr = clamp(un.y / un.x, -0.95, 0.95), vp = clamp(un.z / (un.x * r), -0.2, 0.98);
    out.write(float4(un.x, un.x * vr, un.x * r * vp, h.field != 0.0 ? un.w : 0.0), id);
}

// The same step, from a tile of cells in threadgroup memory (the same arithmetic, so the same result, faster)
kernel void stepFlowT(constant Flow &h [[buffer(0)]], texture2d<float, access::read> U [[texture(0)]], texture2d<float, access::read> base [[texture(1)]],
                     texture2d<float> noise [[texture(2)]], texture2d<float, access::write> out [[texture(3)]], constant float4 *rowT [[buffer(1)]], uint2 id0 [[thread_position_in_grid]],
                      uint2 lid [[thread_position_in_threadgroup]], uint2 gid0 [[threadgroup_position_in_grid]]) {
    uint2 id = id0 + uint2(0, h.row0), gid = gid0 + uint2(0, h.row0 / 8);
    int2 size = int2(U.get_width(), U.get_height()), c = int2(id);
    // the block's cells and two more each side, read (and made primitive, with the edges' rules) once, into threadgroup memory:
    // each cell's step reads 9 of them, and its field 9 more (threadgroups of 16 × 8, which W and H must be multiples of)
    threadgroup float4 tile[12][20];
    for (uint k = lid.y * 16 + lid.x; k < 240; k += 128) {
        int2 g = int2(int(gid.x) * 16 - 2 + int(k % 20), int(gid.y) * 8 - 2 + int(k / 20));
        float3 p;   // (flowPrim, with the ring's radius and the reservoir from the table)
        if (g.y >= size.y) p = float3(rowT[(g.y + 2) * 3 + 1].w, -0.003, rowT[(g.y + 2) * 3 + 2].x);
        else {
            int y = max(g.y, 0); float4 u = U.read(uint2((g.x + size.x) % size.x, y));
            float sg = max(u.x, 1e-5); p = float3(sg, u.y / sg, u.z / (sg * rowT[(y + 2) * 3].x));
            if (g.y < 0) p.y = min(p.y, 0.0);
        }
        tile[k / 20][k % 20] = float4(p, flowA(g, size, U));
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    auto T = [&](int dx, int dy) { return tile[int(lid.y) + 2 + dy][int(lid.x) + 2 + dx]; };
    float4 RA = rowT[(c.y + 2) * 3], RB = rowT[(c.y + 2) * 3 + 1], RC = rowT[(c.y + 2) * 3 + 2];   // the ring's constants (FlowGrid.rowTable)
    float eh = exp(0.5 * h.dl), dphi = 2.0 * M_PI_F / float(size.x), r = RA.x, rp = r * eh, rm = r / eh;
    float3 w0 = T(0, 0).xyz;
    float3 r1 = T(0, 1).xyz, r2 = T(0, 2).xyz;
    float3 l1 = T(-0, -1).xyz, l2 = T(-0, -2).xyz;
    float3 e1 = T(1, 0).xyz, e2 = T(2, 0).xyz;
    float3 q1 = T(-1, -0).xyz, q2 = T(-2, -0).xyz;
    // limited slopes, then the states either side of each of the four faces
    bool hi = h.solver > 0.5;
    float3 s0r = hi ? mc(w0 - l1, r1 - w0) : minmod(w0 - l1, r1 - w0), s1r = hi ? mc(r1 - w0, r2 - r1) : minmod(r1 - w0, r2 - r1), sm1r = hi ? mc(l1 - l2, w0 - l1) : minmod(l1 - l2, w0 - l1);
    float3 s0p = hi ? mc(w0 - q1, e1 - w0) : minmod(w0 - q1, e1 - w0), s1p = hi ? mc(e1 - w0, e2 - e1) : minmod(e1 - w0, e2 - e1), sm1p = hi ? mc(q1 - q2, w0 - q1) : minmod(q1 - q2, w0 - q1);
    float vkp = RA.z, vkm = RA.w, vk = RA.y, cs = h.cs * vk;
    // the field here, and how much it may push: where the gas is so thin that the Alfvén speed would pass 0.1 c (in the plunge's
    // near-vacuum), the field's push is scaled down to that, as GRMHD codes floor the density where the field dominates
    float3 bj = 0.0;
    if (h.field != 0.0) {   // (as flowB, from the tile)
        float a0 = T(0, 0).w, ae = T(1, 0).w, aw = T(-1, 0).w, an = T(0, 1).w, as = T(0, -1).w;
        bj = float3((ae - aw) / (2.0 * r * dphi), -(an - as) / (2.0 * r * h.dl), -((an + as - 2.0 * a0) / (h.dl * h.dl) + (ae + aw - 2.0 * a0) / (dphi * dphi)) / (r * r));
    }   // (field < 0: a field, but no dynamo, for the winding test)
    float b2 = bj.x * bj.x + bj.y * bj.y, cap = min(1.0, 0.01 * w0.x / max(b2, 1e-30)), ca = sqrt(cap * b2 / w0.x);
    float3 Fp = hi ? hllcR(w0 + 0.5 * s0r, r1 - 0.5 * s1r, rp, h.cs * vkp, ca) : fluxR(w0 + 0.5 * s0r, r1 - 0.5 * s1r, rp, h.cs * vkp, ca);
    float3 Fm = hi ? hllcR(l1 + 0.5 * sm1r, w0 - 0.5 * s0r, rm, h.cs * vkm, ca) : fluxR(l1 + 0.5 * sm1r, w0 - 0.5 * s0r, rm, h.cs * vkm, ca);
    float vo = h.fargo > 0.5 ? vk : 0.0;   // the orbit the shift carries
    // α viscosity: the r–φ shear stress carries angular momentum out through each radial face, −ν Σ r² dΩ/dr per unit length,
    // ν = α c_s² / Ω (KerrPhysics Viscosity.faceFlux, tested on a spreading ring)
    float rr = r * eh * eh, rl = r / (eh * eh), csp = h.cs * vkp, csm = h.cs * vkm;
    Fp.z -= h.alpha * csp * csp / (vkp / rp) * 0.5 * (w0.x + r1.x) * rp * rp * (r1.z / rr - w0.z / r) / (rr - r);
    Fm.z -= h.alpha * csm * csm / (vkm / rm) * 0.5 * (l1.x + w0.x) * rm * rm * (w0.z / r - l1.z / rl) / (r - rl);
    float3 Gp = hi ? hllcP(w0 + 0.5 * s0p, e1 - 0.5 * s1p, r, cs, ca, vo) : fluxP(w0 + 0.5 * s0p, e1 - 0.5 * s1p, r, cs, ca);
    float3 Gm = hi ? hllcP(q1 + 0.5 * sm1p, w0 - 0.5 * s0p, r, cs, ca, vo) : fluxP(q1 + 0.5 * sm1p, w0 - 0.5 * s0p, r, cs, ca);
    float3 dU = -(rp * Fp - rm * Fm) / (r * r * h.dl) - (Gp - Gm) / (r * dphi);
    float sig = w0.x;
    dU.y += sig * (w0.z * w0.z + cs * cs) / r - sig * vk * vk / r;   // geometric and gravitational sources
    // stirring: a random acceleration frozen into rings that turn at the orbital rate and slowly re-randomise, about one
    // sound-crossing per orbit in strength
    constexpr sampler smp(filter::linear, mip_filter::linear, address::repeat);
    float om = vk / r, lr = RB.x, band = RB.z, omb = RB.y;
    float phi = (float(c.x) + 0.5) * dphi;
    float2 uv = float2((phi - omb * h.time) / (2.0 * M_PI_F) * 5.0 + band * 0.37, lr * 3.0 + h.time * om * 0.01);
    float2 kick = noise.sample(smp, uv).rg + noise.sample(smp, uv * 3.1 + 0.5).gr - 1.0, acc = h.force * cs * om * kick;
    dU.y += sig * acc.x; dU.z += sig * acc.y * r;
    float dA = 0.0;
    if (h.field != 0.0) {
        // Lorentz force J ẑ × B = (−J B_φ, J B_r): on the radial momentum, and as a torque on the angular momentum
        dU.y -= cap * bj.z * bj.y; dU.z += cap * bj.z * bj.x * r;
        // induction: carried with the gas, from upwind
        float a0 = T(0, 0).w;
        float dAdphi = upwind(w0.z - vo, T(-2, -0).w, T(-1, -0).w, a0, T(1, 0).w, T(2, 0).w) / dphi;
        float dAdl = upwind(w0.y, T(-0, -2).w, T(-0, -1).w, a0, T(0, 1).w, T(0, 2).w) / h.dl;
        // resistivity η = η_α c_s²/Ω (a magnetic Prandtl number α/η_α): lets field lines reconnect, which the winding needs to end
        dA = -(w0.y * dAdl + (w0.z - vo) * dAdphi) / r - h.eta * cs * cs / om * bj.z;
        // the dynamo: small loops of field, a scale height or so across, made as the stirring is and turning with the gas, as strong as
        // gives β ≈ 2Σc_s²/B² of order 10–100 where FIELD is 1 (what 3-D simulations of the MRI settle to)
        float2 lv = noise.sample(smp, uv * 2.3 + float2(0.21, 0.67)).rg - 0.5;
        float s0 = RB.w, bt = sqrt(2.0 * s0 * cs * cs / 30.0);
        dA += max(h.field, 0.0) * bt * (h.cs * r) * om * 2.0 * (lv.x + 0.5 * lv.y);
    }
    if (c.x >= size.x || c.y >= size.y) return;
    float4 un = U.read(id) + h.dt * float4(dU, dA);
    if (h.stage == 1) un = 0.5 * base.read(id) + 0.5 * un;
    // the outermost rings relax to the reservoir, so waves leave instead of reflecting
    float edge = smoothstep(float(size.y) * 0.93, float(size.y), float(c.y) + 0.5);
    float3 res = float3(RB.w, 0.0, 0.0); res.yz = float2(-0.003 * res.x, res.x * r * RC.x);   // (the equilibrium orbit, as the seed's: a faster one would leave a shear layer to roll up)
    un.xyz = mix(un.xyz, res, edge * min(1.0, h.dt * om * 4.0)); un.w *= 1.0 - edge * min(1.0, h.dt * om * 4.0);   // (the field leaves too)
    un.x = max(un.x, 1e-4);   // floors keep the scheme alive in the near-vacuum of the plunge
    float vr = clamp(un.y / un.x, -0.95, 0.95), vp = clamp(un.z / (un.x * r), -0.2, 0.98);
    out.write(float4(un.x, un.x * vr, un.x * r * vp, h.field != 0.0 ? un.w : 0.0), id);
}

// FARGO (Masset 2000): each ring moved round by its orbit vk dt, exactly: a whole number of cells, then the rest as a conservative
// shift with limited slopes (second order). With that out of the solver, it sees only the flow relative to the orbit, a few per cent
// of it, so a vortex drifting with the gas is no longer smeared out by being carried across hundreds of cells an orbit.

// FARGO (Masset 2000): each ring moved round by its orbit vk dt, exactly: a whole number of cells, then the rest as a conservative
// shift with limited slopes (second order). With that out of the solver, it sees only the flow relative to the orbit, a few per cent
// of it, so a vortex drifting with the gas is no longer smeared out by being carried across hundreds of cells an orbit.
kernel void shiftFlow(constant Flow &h [[buffer(0)]], texture2d<float, access::read> U [[texture(0)]], texture2d<float, access::write> out [[texture(3)]],
                      uint2 id0 [[thread_position_in_grid]]) {
    uint2 id = id0 + uint2(0, h.row0);
    int W = int(U.get_width()), Hh = int(U.get_height());
    if (int(id.x) >= W || int(id.y) >= Hh) return;
    float r = flowRadius(float(id.y), h), dphi = 2.0 * M_PI_F / float(W), s = sqrt(r * flowGrav(r, h)) * h.dt / (r * dphi);
    float n = floor(s), f = s - n;
    int j0 = int(id.x) - int(n);
    auto q = [&](int k) { return U.read(uint2((k % W + W) % W, id.y)); };
    auto lim = [&](float4 a, float4 b) { float4 m = min(min(2.0 * abs(a), 2.0 * abs(b)), 0.5 * abs(a + b)); return select(float4(0.0), sign(a) * m, a * b > 0.0); };
    float4 qm2 = q(j0 - 2), qm1 = q(j0 - 1), q0 = q(j0), qp1 = q(j0 + 1);
    float4 flux0 = f * (q0 + 0.5 * (1.0 - f) * lim(q0 - qm1, qp1 - q0)), fluxm = f * (qm1 + 0.5 * (1.0 - f) * lim(qm1 - qm2, q0 - qm1));
    out.write(q0 - flux0 + fluxm, id);
}

// Each ring's mean surface density, round the orbit (for bakeGas)
// … and its field's mean strength (after them, in the same buffer)
// The fastest signal across a cell, per ring, in 1/M: (|v_r| + c)/Δr + (|v_φ − v_o| + c)/(r Δφ), c the sound and Alfvén speeds,
// v_o the orbit the shift carries (FARGO). The next steps' length is set from it (the CFL condition), not from a bound for the worst case.
kernel void flowRate(constant Flow &h [[buffer(0)]], texture2d<float, access::read> U [[texture(0)]], device float *out [[buffer(1)]], uint j [[thread_position_in_grid]]) {
    int W = int(U.get_width()), H = int(U.get_height());
    if (int(j) >= H) return;
    int2 size = int2(W, H);
    float r = flowRadius(float(j), h), dphi = 2.0 * M_PI_F / float(W), vk = sqrt(r * flowGrav(r, h)), cs = h.cs * vk, vo = h.fargo > 0.5 ? vk : 0.0, m = 0.0;
    for (int i = 0; i < W; i++) {
        float3 w = flowPrim(int2(i, int(j)), size, U, h);
        float ca = 0.0;
        if (h.field != 0.0) { float3 bj = flowB(int2(i, int(j)), size, U, h); float b2 = bj.x * bj.x + bj.y * bj.y; ca = sqrt(min(1.0, 0.01 * w.x / max(b2, 1e-30)) * b2 / w.x); }
        m = max(m, (abs(w.y) + cs + ca) / (r * h.dl) + (abs(w.z - vo) + cs + ca) / (r * dphi));
    }
    out[j] = m;
}
kernel void flowMeans(texture2d<float, access::read> U [[texture(0)]], device float *out [[buffer(0)]], constant Flow &h [[buffer(1)]], uint j [[thread_position_in_grid]]) {
    uint W = U.get_width(), H = U.get_height();
    if (j >= H) return;
    float m = 0.0, b = 0.0, f = 0.0, s = 0.0, o = 0.0;
    for (uint i = 0; i < W; i++) {
        m += U.read(uint2(i, j)).x; b += length(flowB(int2(i, j), int2(W, H), U, h).xy);
        float3 w = flowPrim(int2(i, j), int2(W, H), U, h); f += w.x * w.y; s += w.x; o += w.x * w.z;   // Σ v_r; Σ, Σ v_φ (as the cells hold them)
    }
    out[j] = m / float(W); out[H + j] = b / float(W); out[2 * H + j] = -2.0 * M_PI_F * flowRadius(float(j) + 0.5, h) * f / float(W);   // Ṁ inwards
    out[3 * H + j] = f / max(s, 1e-20); out[4 * H + j] = o / max(s, 1e-20);   // the ring's mean motion (by mass): v_r, v_φ
}
// The field at a point of the disc (φ in the grid's frame), from the vector potential: (B_r, B_φ) and that ring's mean |B|; zero off the grid
static float3 fieldAt(float phi, float r, texture2d<float> flow, constant Flow &fl, device const float *rowMean) {
    int H = int(flow.get_height());
    float v = log(r / fl.rmin) / (fl.dl * float(H));
    if (v < 0.01 || v > 0.93) return 0.0;   // (the outermost rings are where the field is let out)
    constexpr sampler fs(filter::linear, s_address::repeat, t_address::clamp_to_edge);
    float2 uv = float2(phi / (2.0 * M_PI_F), v), e = 1.0 / float2(flow.get_width(), H);
    float dAdphi = (flow.sample(fs, uv + float2(e.x, 0)).w - flow.sample(fs, uv - float2(e.x, 0)).w) / (2.0 * e.x * 2.0 * M_PI_F);
    float dAdl = (flow.sample(fs, uv + float2(0, e.y)).w - flow.sample(fs, uv - float2(0, e.y)).w) / (2.0 * e.y * fl.dl * float(H));
    float y = v * float(H) - 0.5; int j = clamp(int(floor(y)), 0, H - 2);
    return float3(dAdphi / r, -dAdl / r, mix(rowMean[H + j], rowMean[H + j + 1], saturate(y - float(j))));
}

// ─────────────────────────── disc and colour ───────────────────────────
static inline float3 bb(float T, constant float4 *tab) {
    float u = clamp((log(T) - BLO) / (BHI - BLO), 0.0, 0.9999) * float(NTAB - 1); int i = int(u);
    return exp(mix(tab[i].xyz, tab[i + 1].xyz, u - float(i)));
}
// The disc's temperature from the horizon out (Disc.radialTable): colour temperature f T_eff in K, and the dilution f⁻⁴ that comes
// with it (a diluted blackbody f⁻⁴ B(f T) carries the flux of B(T)). Page–Thorne with the inner edge's torque and the light that
// returns to the disc outside the ISCO; inside it, the plunging gas cooling as it expands.
static inline float2 diskT(float r, constant float *tab) {
    float u = sqrt(saturate((r - RH) / (ROUT - RH))) * float(NTAB - 1); int i = min(int(u), NTAB - 2); float f = u - float(i);
    return float2(mix(tab[2 * i], tab[2 * i + 2], f), mix(tab[2 * i + 1], tab[2 * i + 3], f));
}
static inline float2 kep(float r) {   // Ω, u^t of the circular orbit
    float sq = sqrt(r - Q2), r2 = r * r, om = sq / (r2 + A * sq), m = (2.0 * r - Q2) / r2;
    float den = 1.0 - m + 2.0 * A * m * om - (r2 + A * A + A * A * m) * om * om;
    return float2(om, rsqrt(max(den, 1e-6)));
}
// Scale height over radius at r. Set by hand: the same everywhere. Fed by a gas supply: held up by the light's pressure,
// H = (3/2)(Ṁc²/L_Edd) J(r) r_g (Shakura & Sunyaev 1973), so H/R ∝ J(r)/r, thick near the hole and thin further out, down to a floor
// where gas pressure holds it up; HPEAK is the greatest it gets, at 9/4 r_in with no torque, and HR, the most the renderer allows.
static inline float hr(float r) {
    if (HPROF == 0.0) return HR;
    float j = max(1.0 - (1.0 - HJ) * sqrt(RTR / max(r, RTR)), 0.0);
    return clamp(HPEAK * j / r * (3.0 * 2.25 * RTR), HFLOOR, HR);
}
// Vertical structure, ζ = z/H: Gaussian, then falling off more slowly, as magnetic pressure takes over above ~2 H
// (arXiv:1907.08995). Both per unit of its integral, 2.528.
static inline float fall(float z) { return exp(z < 2.0 ? -0.5 * z * z : 2.0 - 2.0 * z) / 2.528; }   // z ≥ 0
static inline float layer(float z, float e) { return z < 2.0 ? e : e * smoothstep(4.0, 2.8, z); }        // (gone by 4 H, where the model ends)
static inline float above(float z, float e) {   // the share of the column above |ζ|
    if (z > 2.0) return 0.5 * e;
    float t = 1.0 / (1.0 + 0.33267 * z);   // (Gaussian tail integral, good to 1e-5)
    return e * t * (0.4361836 + t * (-0.1201676 + t * 0.937298)) + 0.01064 / 2.528;
}
static inline float layer(float z) { z = abs(z); return layer(z, fall(z)); }
// A disc thick enough to reach up over the hole (slim, fed past Eddington's rate) leaves the axis empty: its simulations find a funnel,
// all but empty of gas, within ~30–40° of it (Sądowski et al. 2015; Sądowski & Narayan 2016). (A thin disc never gets near it.)
static inline float funnel(float3 x, float r) { return smoothstep(0.866, 0.766, abs(x.z) / max(r, 1e-3)); }
static inline float above(float z) { z = abs(z); return above(z, fall(z)); }
static inline float below(float z) { return z > 0.0 ? 1.0 - above(z) : above(z); }

// Density relative to its mean. Clumps as measured in global MRI simulations (Beckwith, Armitage & Simon 2011, table 1:
// 3 H long, 0.38 H wide, 1 H tall, trailing by 9°). They start out as blobs, and the orbital shear draws them out to that
// shape on average over their lives. Each zone of radius lives at its own orbital pace.
// All of that but the sampling is the same the whole way round, so it is worked out once for each ring of the map.
struct Ring { float4 at[8]; float amount[8]; float mean; };   // at: where in the noise (φ, r, ζ), and how blurred; big clumps and small eddies by turns
// Read along their own directions in the noise (Renderer.winding): round the orbit, a whole step a turn, the turn's (in periods);
// outwards and up, unit length. Big clumps in the even slots, small eddies in the odd.
static inline float3 turnOf(int i) { return i & 1 ? float3(STX, STY, STZ) : float3(BTX, BTY, BTZ); }
static inline float3 outOf(int i) { return i & 1 ? float3(SRX, SRY, SRZ) : float3(BRX, BRY, BRZ); }
// the noise per radian round, and per unit of ζ (the small eddies lean outwards: 0.125 out per 1/3.2 up)
static inline float3 wave(int i) { return turnOf(i) / (2.0 * M_PI_F); }
static inline float3 rise(int i) { return i & 1 ? 0.125 * float3(SRX, SRY, SRZ) + float3(SVX, SVY, SVZ) / 3.2 : float3(BVX, BVY, BVZ) / 16.0; }
kernel void bakeRings(constant Uniforms &u [[buffer(0)]], device Ring *rings [[buffer(1)]], constant uint3 &size [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    Ring c; float lr = 0.1 + (float(id) + 0.5) / float(size.x) * (log(ROUT) - 0.1), r = exp(lr), q = lr / ZONE, om = kep(max(r, RIN)).x, v = 0.0;
    float3 vox = float3((log(ROUT) - 0.1) / float(size.x) / HR, 2.0 * M_PI_F / float(size.y) / HR, 8.0 / float(size.z));   // the size of a cell, in H: (radially, along the orbit, vertically)
    int j = clamp(int(q), 0, 6); float f = saturate(2.0 * (q - float(j)) - 0.5) * 0.5 * M_PI_F;
    float base = log2(max(vox.x * 8.0 / 0.6, 1e-3));   // 8 texels to a clump
    // Small eddies are flat: 1 H long, 0.25 H wide and 0.13 H tall, and last a tenth of an orbit (Beckwith et al., table 1 and § 6.2)
    float tiny = log2(max(max3(vox.x / 0.031, vox.y / 0.109, vox.z / 0.025), 1.0));
    for (int k = 0; k < 4; k++) {
        int at = (j + (k >> 1)) * 2 + (k & 1); float zone = k < 2 ? cos(f) : sin(f);
        float4 g = u.gen[at]; float w = g.z * zone;
        float thin = 1.5 * om * g.w * length(turnOf(0)) / (2.0 * M_PI_F) * 9.6 * HR, lod = base + 0.5 * log2(1.0 + thin * thin);   // sheared clumps get thinner with age
        float turned = fmod(om * g.w, 2.0 * M_PI_F);   // (a whole turn round is a whole step through the noise)
        c.at[2 * k] = float4(float3(g.x, g.y, g.x * 7.0 + g.y * 3.0) - turned * wave(0) + lr / (9.6 * HR) * outOf(0), lod);
        c.amount[2 * k] = w > 0.04 ? w * 4.0 * sqrt(BIG) : 0.0;
        int l = clamp(int(lod), 0, 6);   // what can't be resolved must not change the mean
        if (w > 0.04) v += w * w * BIG * mix(VARS[l], VARS[l + 1], saturate(lod - float(l)));
        g = u.fine[at]; w = g.z * zone; l = clamp(int(tiny), 0, 6);
        bool on = w > 0.04 && tiny < 4.5;
        turned = fmod(om * g.w, 2.0 * M_PI_F);
        c.at[2 * k + 1] = float4(float3(g.x, g.y, g.x * 7.0 + g.y * 3.0) - turned * wave(1) + lr / HR / 4.0 * outOf(1), tiny);
        c.amount[2 * k + 1] = on ? w * 4.0 * sqrt(SMALL) : 0.0;
        if (on) v += w * w * SMALL * mix(VARS[l], VARS[l + 1], saturate(tiny - float(l)));
    }
    c.mean = 0.5 * SIGMA * SIGMA * v;
    rings[id] = c;
}
template <typename R> static float clumps(float phi, float zeta, R c, texture3d<float> noise) {
    constexpr sampler smp(filter::linear, mip_filter::linear, address::repeat);
    float s = 0.0;
    for (int i = 0; i < 8; i++) {
        if (c.amount[i] == 0.0) continue;
        float4 a = c.at[i];
        s += c.amount[i] * noise.sample(smp, a.xyz + phi * wave(i) + zeta * rise(i), level(a.w)).x;
    }
    return exp(SIGMA * s - c.mean);
}

// clumps' sum split by kind: the big ones (even slots) change slowly with height, the small eddies (odd) fast
template <typename R> static float clumpSum(float phi, float zeta, R c, texture3d<float> noise, int first) {
    constexpr sampler smp(filter::linear, mip_filter::linear, address::repeat);
    float s = 0.0;
    for (int i = first; i < 8; i += 2) {
        if (c.amount[i] == 0.0) continue;
        float4 a = c.at[i];
        s += c.amount[i] * noise.sample(smp, a.xyz + phi * wave(i) + zeta * rise(i), level(a.w)).x;
    }
    return s;
}
// The gas's density everywhere, for this moment: (ln r, φ, ζ). Worked out once a frame, so that rays can sample it cheaply.
static inline float rim(float r) { float o = saturate((ROUT - r) / 5.0); return o * o * (3.0 - 2.0 * o); }   // thins out towards the outer edge
// Structure far bigger than the clumps, which lasts for about an orbit: the disc swells and thins, and its rim is ragged.
// … and, in its other two channels, how the 2-D flow's gas moves next to its ring's mean orbit, over that orbit's speed: (δv_φ, δv_r) / ⟨v_φ⟩.
// Its spiral shocks, streams and vortices are moving gas, not just denser gas, and the light's shift g = 1/(−p·u) follows the motion (node).
// The grid's sound speed is at least 5% of the orbit's, so as to stay stable; in a thinner disc its motions are faster than the gas's
// own, which scale with the sound speed: they are scaled down to it. Faded out, as bakeGas fades its density, before the grid's edge;
// FLOW sets how much shows, of both.
kernel void bakeSwell(constant Uniforms &u [[buffer(0)]], texture3d<float> noise [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                      texture2d<float> flow [[texture(3)]], constant Flow &fl [[buffer(3)]], device const float *rowMean [[buffer(4)]],
                      uint2 id [[thread_position_in_grid]]) {
    constexpr sampler smp(filter::linear, mip_filter::linear, address::repeat);
    float2 t = (float2(id) + 0.5) / float2(out.get_width(), out.get_height());
    float lr = 0.1 + t.x * (log(ROUT) - 0.1), phi = t.y * 2.0 * M_PI_F, q = lr / ZONE; float2 s = 0.0;
    int j = clamp(int(q), 0, 6); float f = saturate(2.0 * (q - float(j)) - 0.5) * 0.5 * M_PI_F;
    for (int k = 0; k < 4; k++) {
        float4 g = u.gen[(j + (k >> 1)) * 2 + (k & 1)];
        float w = g.z * (k < 2 ? cos(f) : sin(f)), mid = kep(max(exp(float(j + (k >> 1)) * ZONE), RIN)).x;   // waves keep their shape: each zone turns as one
        float3 c = float3((phi - mid * g.w + 1.5 * lr) / (2.0 * M_PI_F) + g.x, lr / 2.6 + g.y, g.x * 5.0 + g.y * 3.0);   // 16 around, each about 8 H long and 3 H wide, trailing
        s += 4.0 * w * float2(noise.sample(smp, c, level(0)).x, noise.sample(smp, c + float3(0.31, 0.17, 0.53), level(0)).x);
    }
    float2 dv = 0.0;
    float r = exp(lr), H = float(flow.get_height()), vr = log(r / fl.rmin) / (fl.dl * H);
    if (FLOW > 0.0 && r > RIN && vr < 0.95) {
        constexpr sampler fs(filter::linear, s_address::repeat, t_address::clamp_to_edge);
        float v = clamp(vr, 0.002, 0.998), y = v * H - 0.5; int j = clamp(int(floor(y)), 0, int(H) - 2), N = int(H); float k = saturate(y - float(j));
        float mr = mix(rowMean[3 * N + j], rowMean[3 * N + j + 1], k), mp = mix(rowMean[4 * N + j], rowMean[4 * N + j + 1], k);
        float4 c = flow.sample(fs, float2(phi / (2.0 * M_PI_F), v));   // (Σ, Σ v_r, Σ r v_φ)
        float sig = max(c.x, 1e-4), rf = fl.rmin * exp(v * H * fl.dl);
        if (mp > 1e-4) dv = float2(c.z / (sig * rf) - mp, c.y / sig - mr) / mp * (FLOW * (1.0 - smoothstep(0.85, 0.95, vr)) * HR / max(HR, 0.05));
    }
    out.write(float4(exp(SWELL * clamp(s.x, -2.5, 2.5)), RIM * clamp(s.y, -2.5, 2.5), clamp(dv, -0.5, 0.5)), id);
}
#define BRIGHT 3.0
#define BASE 0.3
#define SURF 0.1
#define RLO 0.1
#define RSPAN (log(ROUT) - RLO)
// The most the disc swells (bakeSwell: e^{SWELL s}, s within ±2.5; its taper towards the rim only thins it)
#define WMAX exp(2.5 * SWELL)
// The least and the most the disc's thickness can be at r over the smooth model's, at any moment and any φ (swellAt: the swelling
// within e^{±2.5 SWELL}, thinned to 0.4 at the rim, which wanders RIM × ±2.5). The trace uses these, not swellAt: its rays are kept
// for as long as the camera holds still, while the gas, its swellings with it, goes on turning.
static inline float2 swellRange(float r) {
    float lo = smoothstep(0.0, 6.0, ROUT - r - 2.5 * RIM), hi = smoothstep(0.0, 6.0, ROUT - r + 2.5 * RIM);
    return float2(exp(-2.5 * SWELL) * mix(0.4, 1.0, lo), WMAX * mix(0.4, 1.0, hi));
}
// Where tracing stops: the optical depth so far, as the trace reckons it, the least there can be (swellRange). Taken for the smooth
// disc instead, and at a long piece's middle (h.xa to h.xb, where the disc can be much thinner than at the step), it was far more
// than the shading met in a thick disc's swollen patches: rays stopped with light still coming through, and the gas behind went
// undrawn, as dark wedges cut along the steps (GRS 1915+105). Reckoned so, 20 and no stop at all give the same picture; 40, for the
// clumps and the flow's thin streams, which the trace can't count on (they move on while its rays are kept), costs nothing measurable.
#define TAUSTOP 40.0
// The disc's own thickness at (r, φ) over the smooth model's, hr(r): its swelling, thinning towards the rim. Heights in the gas map
// and everywhere the gas is drawn (ζ) are measured in this thickness, so a swollen patch is the same gas spread over more height,
// with its column, its surface and its heat (the depth above each point) all swollen together.
static inline float swellAt(float r, float phi, texture2d<float> swell) {
    constexpr sampler smp(filter::linear, s_address::clamp_to_edge, t_address::repeat);
    float2 w = swell.sample(smp, float2((log(r) - RLO) / RSPAN, phi / (2.0 * M_PI_F))).xy;
    return w.x * mix(0.4, 1.0, smoothstep(0.0, 6.0, ROUT - r - w.y));   // tapers off towards the rim
}
// The markers, where the gas is painted green (march's paint): field lines and the eddies' rings. They are flat, so made once for each
// (r, φ) of the gas map, not for each of its heights; bakeGas copies them into its second channel.
kernel void bakeMarks(texture2d<float> flow [[texture(3)]], constant Flow &fl [[buffer(3)]], device const float *rowMean [[buffer(4)]],
                      constant Marker *marks [[buffer(5)]], constant int &nMarks [[buffer(6)]], texture2d<float, access::write> out [[texture(4)]],
                      uint2 id [[thread_position_in_grid]]) {
    if (id.x >= out.get_width() || id.y >= out.get_height()) return;
    float2 t = (float2(id) + 0.5) / float2(out.get_width(), out.get_height());
    float r = exp(RLO + t.x * RSPAN), phi = t.y * 2.0 * M_PI_F;
    float mk = 0.0;
    // LINES: the field lines drawn into the gas, as contours of A (B = ∇ × A ẑ is along them, and they crowd where it is strong):
    // a fixed spacing in A per ring, so each ring has about as many as a ring of its mean field and size would
    if (LINES > 0.0) {
        float3 b = fieldAt(phi, r, flow, fl, rowMean);
        if (b.z > 0.0) {
            constexpr sampler fs(filter::linear, s_address::repeat, t_address::clamp_to_edge);
            int H = int(flow.get_height());
            float a = flow.sample(fs, float2(phi / (2.0 * M_PI_F), log(r / fl.rmin) / (fl.dl * float(H)))).w;
            float dA = b.z * 1.5 * r / 12.0, g = max(length(b.xy), 1e-6 * b.z);   // (A changes by |B| a unit of length)
            float dist = abs(fract(a / dA + 0.5) - 0.5) * dA / g, w = 0.035 + 0.002 * r;   // M, to the nearest line
            mk = max(mk, 0.6 * LINES * exp(-dist * dist / (w * w)) * saturate(1.5 * length(b.xy) / b.z));   // (fainter than the eddies' rings)
        }
    }
    // MARKS: a ring round each of the largest eddies the census found, carried round with the orbit since then
    if (MARKS > 0.0) {
        for (int k = 0; k < nMarks; k++) {
            Marker m = marks[k];
            float om = sqrt(flowGrav(m.rc, fl) / m.rc), dp = fmod(phi - m.phic - om * (fl.time - m.t) + 5.0 * M_PI_F, 2.0 * M_PI_F) - M_PI_F;
            float ax = 0.8 * m.dr + 0.3, ay = 0.8 * m.dphi * m.rc + 0.3, e = sqrt(sq(r - m.rc) / (ax * ax) + sq(m.rc * dp) / (ay * ay));
            float gap = (e - 1.0) * min(ax, ay), w = 0.06 + 0.008 * m.rc;   // M, from the ring; its half-width
            mk = max(mk, exp(-gap * gap / (w * w)));
        }
    }
    out.write(float4(mk), id);
}
// The 3-D gas (DEEP; MHDDisc): its density over its ring's mean, averaged through the disc's height, in place of the 2-D flow's over
// the 3-D ring's radii. The ring runs in Paczyński–Wiita gravity, r 6–18 M, whose innermost stable orbit is 6 M: it's laid over the
// disc by r/r_isco (R = 6 r/r_isco), the radii that matter being so measured from the innermost stable orbit. Its damped edges
// (the wave-killing zones) fade out. Returns (the factor, how much of the 2-D flow's factor stays)
static inline float2 deepFactor(float r, float phi, float isco, texture2d<float> deep) {
    float R = 6.0 * r / isco, w = smoothstep(6.6, 7.6, R) * (1.0 - smoothstep(16.0, 17.0, R));
    if (w <= 0.0) return float2(1.0, 1.0);
    constexpr sampler ds(filter::linear, s_address::clamp_to_edge, t_address::repeat);
    float f = deep.sample(ds, float2((R - 6.0) / 12.0, phi / (2.0 * M_PI_F))).x;
    return float2(pow(clamp(f, 0.03, 30.0), w), 1.0 - w);
}
kernel void bakeGas(constant Ring *rings [[buffer(1)]], texture3d<float> noise [[texture(0)]], texture3d<float, access::write> out [[texture(1)]],
                    texture2d<float> swell [[texture(2)]], texture2d<float> flow [[texture(3)]], constant Flow &fl [[buffer(3)]], device const float *rowMean [[buffer(4)]],
                    texture2d<float> markMap [[texture(4)]], texture2d<float> deep [[texture(5)]], uint3 id [[thread_position_in_grid]]) {
    float3 dim = float3(out.get_width(), out.get_height(), out.get_depth()), t = (float3(id) + 0.5) / dim;
    float lr = RLO + t.x * RSPAN, r = exp(lr), phi = t.y * 2.0 * M_PI_F;
    if (abs(8.0 * t.z - 4.0) > 3.75) { out.write(float4(1.0), id); return; }   // (no gas there)
    constexpr sampler smp(filter::linear, s_address::clamp_to_edge, t_address::repeat);
    float2 w = swell.sample(smp, float2((lr - RLO) / RSPAN, phi / (2.0 * M_PI_F))).xy;
    // (its height, ζ, is in the swollen thickness, swellAt: the swelling spreads the gas through the march's ζ, not here)
    float z = 8.0 * t.z - 4.0, d = clumps(phi, z, rings[id.x], noise);
    d *= min(rim(r + w.y) / max(rim(r), 1e-4), 6.0);
    // The large scale, from the fluid grid: surface density over its mean round the ring, Σ / ⟨Σ⟩_φ. The disc's mean profile, and so
    // its temperature, stay the Page–Thorne one (the grid's own drains inwards and would count the inner edge twice); the flow adds
    // its spiral shocks, streams and clumps. Below the grid's inner edge (deep in the plunge) the gas carries the edge's structure in.
    // FLOW: how much of it shows (1: all; 0: none).
    if (FLOW > 0.0) {
        constexpr sampler fs(filter::linear, s_address::repeat, t_address::clamp_to_edge);
        int H = int(flow.get_height());
        float vr = log(r / fl.rmin) / (fl.dl * float(H)), v = clamp(vr, 0.002, 0.998), y = v * float(H) - 0.5;
        int j = clamp(int(floor(y)), 0, H - 2);
        float mean = mix(rowMean[j], rowMean[j + 1], saturate(y - float(j)));
        float sig = flow.sample(fs, float2(phi / (2.0 * M_PI_F), v)).x;
        float2 dp = DEEP > 0.0 ? deepFactor(r, phi, fl.isco, deep) : float2(1.0);
        d *= dp.x * pow(clamp(sig / max(mean, 1e-6), 0.03, 30.0), dp.y * FLOW * (1.0 - smoothstep(0.85, 0.95, vr)));   // (fading out before the grid's edge, if the disc goes further)
    } else if (DEEP > 0.0) d *= deepFactor(r, phi, fl.isco, deep).x;
    float mk = MARKS > 0.0 || LINES > 0.0 ? markMap.read(id.xy).x : 0.0;   // (bakeMarks: the same for every height)
    out.write(float4(d, mk, 0.0, 0.0), id);
}
// The same, a thread a column: everything but the clumps and the layer is the same at every height, and worked out once
kernel void bakeGasCol(constant Ring *rings [[buffer(1)]], texture3d<float> noise [[texture(0)]], texture3d<float, access::write> out [[texture(1)]],
                       texture2d<float> swell [[texture(2)]], texture2d<float> flow [[texture(3)]], constant Flow &fl [[buffer(3)]], device const float *rowMean [[buffer(4)]],
                       texture2d<float> markMap [[texture(4)]], texture2d<float> deep [[texture(5)]], uint2 id [[thread_position_in_grid]]) {
    float3 dim = float3(out.get_width(), out.get_height(), out.get_depth());
    float2 t = (float2(id) + 0.5) / dim.xy;
    float lr = RLO + t.x * RSPAN, r = exp(lr), phi = t.y * 2.0 * M_PI_F;
    constexpr sampler smp(filter::linear, s_address::clamp_to_edge, t_address::repeat);
    float2 w = swell.sample(smp, float2((lr - RLO) / RSPAN, phi / (2.0 * M_PI_F))).xy;   // (y: the ragged rim; x, the swelling: see bakeGas)
    float col = min(rim(r + w.y) / max(rim(r), 1e-4), 6.0);
    if (FLOW > 0.0) {
        constexpr sampler fs(filter::linear, s_address::repeat, t_address::clamp_to_edge);
        int H = int(flow.get_height());
        float vr = log(r / fl.rmin) / (fl.dl * float(H)), v = clamp(vr, 0.002, 0.998), y = v * float(H) - 0.5;
        int j = clamp(int(floor(y)), 0, H - 2);
        float mean = mix(rowMean[j], rowMean[j + 1], saturate(y - float(j)));
        float sig = flow.sample(fs, float2(phi / (2.0 * M_PI_F), v)).x;
        float2 dp = DEEP > 0.0 ? deepFactor(r, phi, fl.isco, deep) : float2(1.0);
        col *= dp.x * pow(clamp(sig / max(mean, 1e-6), 0.03, 30.0), dp.y * FLOW * (1.0 - smoothstep(0.85, 0.95, vr)));
    } else if (DEEP > 0.0) col *= deepFactor(r, phi, fl.isco, deep).x;
    float mk = MARKS > 0.0 || LINES > 0.0 ? markMap.read(id).x : 0.0;
    Ring ring = rings[id.x];
    // the big clumps change with height 5× more slowly than the small eddies (1/16 against 1/3.2 of the noise per H): looked up every
    // BIGSTEP heights and interpolated between, which is the bulk of the lookups saved
    const uint BIGSTEP = 4;
    float zk = 8.0 / dim.z, bigA = 0.0, bigB = 0.0; uint knot = ~0u;
    for (uint k = 0; k < uint(dim.z); k++) {
        float z = 8.0 * (float(k) + 0.5) / dim.z - 4.0;
        if (abs(z) > 3.75) { out.write(float4(1.0), uint3(id, k)); continue; }
        uint kn = k / BIGSTEP * BIGSTEP;
        if (kn != knot) {
            float za = 8.0 * (float(kn) + 0.5) / dim.z - 4.0;
            bigA = knot == kn - BIGSTEP ? bigB : clumpSum(phi, za, ring, noise, 0);
            bigB = clumpSum(phi, za + float(BIGSTEP) * zk, ring, noise, 0); knot = kn;
        }
        float big = mix(bigA, bigB, float(k - kn) / float(BIGSTEP));
        float d = exp(SIGMA * (big + clumpSum(phi, z, ring, noise, 1)) - ring.mean) * col;
        out.write(float4(d, mk, 0.0, 0.0), uint3(id, k));
    }
}
static inline float density(float phi, float r, float zeta, float foot, texture3d<float> gasMap) {
    constexpr sampler smp(filter::linear, mip_filter::linear, s_address::clamp_to_edge, t_address::repeat, r_address::clamp_to_edge);
    return gasMap.sample(smp, float3((log(r) - RLO) / RSPAN, phi / (2.0 * M_PI_F), (zeta + 4.0) / 8.0), level(log2(max(foot * float(gasMap.get_width()) / (1.6 * RSPAN * r), 1e-3)))).x;
}
static inline float2 densityMark(float phi, float r, float zeta, float foot, texture3d<float> gasMap) {   // (the density, and the markers, in one read)
    constexpr sampler smp(filter::linear, mip_filter::linear, s_address::clamp_to_edge, t_address::repeat, r_address::clamp_to_edge);
    return gasMap.sample(smp, float3((log(r) - RLO) / RSPAN, phi / (2.0 * M_PI_F), (zeta + 4.0) / 8.0), level(log2(max(foot * float(gasMap.get_width()) / (1.6 * RSPAN * r), 1e-3)))).xy;
}
// marked gas shows bright green (sRGB 0.1, 1, 0.15, in XYZ), as bright on screen whatever the exposure
static inline float3 paint(float3 c, float mk, constant Uniforms &u) {
    if (MARKS == 0.0 && LINES == 0.0) return c;
    return mix(c, float3(0.426, 0.747, 0.264) * (1.6 / max(u.film.x, 1e-30)), saturate(mk));
}
static inline float lamp(float phi, float r, float zeta, texture3d<float> light) {
    constexpr sampler smp(filter::linear, s_address::clamp_to_edge, t_address::repeat, r_address::clamp_to_edge);
    float3 t = float3((log(r) - RLO) / RSPAN, phi / (2.0 * M_PI_F), (zeta + 4.0) / 8.0), o = float3(0.35, 0.5, 0.0) / float3(light.get_width(), light.get_height(), 1);
    return 0.5 * (light.sample(smp, t - o).x + light.sample(smp, t + o).x);   // (soft-edged: one sample would show the map's cells)
}

// ─────────────────────────── light ───────────────────────────
struct Geo { float3 v, a; float r, dt; };   // dt: dt/dλ, the coordinate time (negative going back along the ray)
// null geodesics of H = ½ g^μν p_μ p_ν in ingoing Kerr–Schild coordinates: v = dx/dλ, a = dp/dλ
static inline Geo geo(float3 x, float3 p, float pt) {
    float q = dot(x, x) - A * A, S = sqrt(q * q + 4.0 * A * A * x.z * x.z), r2 = 0.5 * (q + S), r = sqrt(r2);
    float ir = 1.0 / r, id = 1.0 / (r2 + A * A), iS = 1.0 / S, zr = x.z * ir, zz = A * A * zr * zr;
    float3 k = float3((r * x.x + A * x.y) * id, (r * x.y - A * x.x) * id, zr);
    float f = (2.0 * r - Q2) * iS, s = dot(k, p) - pt, fs = f * s;
    float3 ds = float3((p.x * r - p.y * A) * id, (p.y * r + p.x * A) * id, p.z * ir);
    float dsr = (dot(p.xy, x.xy) - 2.0 * r * dot(k.xy, p.xy)) * id - p.z * zr * ir;
    float dF = s * (s * (1.0 - f * (r - zz * ir)) * iS + f * dsr);   // half of d(f s²)/dr
    Geo g;
    g.a = fs * ds + dF * iS * float3(x.xy * r, zr * (r2 + A * A));
    g.a.z -= fs * s * iS * A * A * zr * ir;
    g.v = p - fs * k; g.r = r; g.dt = fs - pt;
    return g;
}

// the gas's shift g at sp, and its temperature (x: g, y: colour temperature, z: dilution; g = 0 if there is no such gas)
static float3 gas(float3 sp, float rs, float3 p, float pt, constant float *rad) {
    float2 T = diskT(rs, rad);
    if (rs > RIN) {
        float2 K = kep(rs);
        return float3(1.0 / abs(K.y * (pt + K.x * (p.y * sp.x - p.x * sp.y))), T);
    }
    // plunging: u_t = −E, u_φ = L, u_z = 0; radial part from u·u = −1 (infalling root)
    float rh2 = dot(sp.xy, sp.xy), dd = rs * rs + A * A, ff = (2.0 * rs - Q2) * rs * rs / (rs * rs * rs * rs + A * A * sp.z * sp.z);
    float3 kk = float3((rs * sp.x + A * sp.y) / dd, (rs * sp.y - A * sp.x) / dd, sp.z / rs);
    float mu = LI / rh2, c1 = rs * rh2 / dd, c0 = EI - LI * A / dd;
    float qa = rh2 - ff * c1 * c1, qb = -2.0 * ff * c0 * c1, qc = 1.0 - EI * EI + LI * LI / rh2 - ff * c0 * c0;
    float sq = sqrt(max(0.0, qb * qb - 4.0 * qa * qc)), best = 1e9, g = 0.0;
    for (int j = 0; j < 2; j++) {
        float l = (-qb + (j == 0 ? sq : -sq)) / (2.0 * qa), sg = c0 + c1 * l;
        float2 w = l * sp.xy + mu * float2(-sp.y, sp.x) - ff * sg * kk.xy;
        float dr = dot(sp.xy, w);
        if (dr < best) { best = dr; g = 1.0 / abs(pt * (EI + ff * sg) + dot(p.xy, w) - p.z * ff * sg * kk.z); }
    }
    return float3(bad(g) ? 0.0 : g, T);
}
// How a ray's velocity and force change, when its position, momentum and p_t change by dx, dp, dq: the equations of geodesic deviation,
// as a difference (a thousandth of the way along the change: well within float's precision, and true to the slope to about as much).
static inline void dgeo(float3 x, float3 p, float pt, thread const Geo &g, float3 dx, float3 dp, float dq, thread float3 &dv, thread float3 &da) {
    float e = 1e-3 / max(max(length(dx) / max(g.r, 0.5), length(dp) / max(length(p), 1e-6)), max(abs(dq) / max(abs(pt), 1e-6), 1e-20));
    Geo h = geo(x + e * dx, p + e * dp, pt + e * dq);
    dv = (h.v - g.v) / e; da = (h.a - g.a) / e;
}
// ln of how wide a pixel's beam is at x, next to pixel angle × distance (what it would be in flat space): the narrower way of the
// ellipse that the changes in position from one pixel to the next, across (a) and down (b), span across the ray (going along v).
// (The gas can only be blurred the same every way. Tested against many rays a pixel, the narrow way comes out closest: lensing
// stretches the beam along the arcs it draws the gas into, which blurring by the wide way, or even by its area, would smear across.)
static inline float beamOf(float3 a, float3 b, float3 v, float3 x, float3 C, float pixa) {
    float3 w = normalize(v); a -= dot(a, w) * w; b -= dot(b, w) * w;
    float aa = dot(a, a), bb = dot(b, b), ab = dot(a, b), wide = 0.5 * (aa + bb - sqrt((aa - bb) * (aa - bb) + 4.0 * ab * ab)), flat = pixa * length(x - C);
    return flat > 1e-5 && wide > 0.0 ? 0.5 * log(wide) - log(flat) : 0.0;
}
// Where an escaping ray goes, and how that changes from pixel to pixel, in 16 bytes: the direction as two floats (octahedral: the
// same precision everywhere), and its change across and down a pixel, in pixel angles, as two half2s in a basis round it
static inline float2 octIn(float3 d) {
    float2 o = d.xy / (abs(d.x) + abs(d.y) + abs(d.z));
    return d.z >= 0.0 ? o : (1.0 - abs(o.yx)) * select(float2(-1.0), float2(1.0), o >= 0.0);
}
static inline float3 octOut(float2 o) {
    float3 d = float3(o, 1.0 - abs(o.x) - abs(o.y)); float t = saturate(-d.z);
    d.xy += select(float2(t), float2(-t), d.xy >= 0.0);
    return normalize(d);
}
static inline float3 skyE1(float3 d) { return normalize(cross(d, float3(0.31, 0.2, 0.93))); }
// Whether a piece of a ray's path, from (xa, pa, velocity va) to (x, p, v), r out, has gone too far or bent too much for one cubic: in
// momentum, and in velocity, which near the horizons can turn and change speed much faster (the cubic is made from both, and is wrong
// by an amount that grows fast past this). In a fall, inside, it comes to that sooner. (Ended exactly at these limits, as traceRays
// does, its error changes smoothly from pixel to pixel; tested against rays traced in far shorter steps and pieces, the first three give
// fewer pieces than ending them a step later at tighter ones did, and closer pictures. The fall's can't be let out so: its gas goes blotchy.)
static inline bool tooLong(float3 xa, float3 pa, float3 va, float3 x, float3 p, float3 v, float r, bool fall) {
    return distance(xa, x) > 0.65 * r || dot(normalize(pa), normalize(p)) < 0.84 || dot(p, p) > 2.0 * dot(pa, pa)
        || (fall && (dot(normalize(va), normalize(v)) < 0.96 || abs(log(dot(v, v) / dot(va, va))) > 0.3));
}

// Where an escaping ray ends up in the sky: its direction at x, plus the bending still to come on the way out to infinity, added
// analytically, exact to second order in M (from the Rust renderer's trace.frag; checked in KerrPhysicsTests against rays traced out
// to 10⁶ M). Without it the sky sits up to ~(M/r) sin χ cos χ off, several pixels at r = 80.
//  1. Kerr–Newman space far out is Reissner–Nordström space, r = ρ + M + (M² − Q²)/4ρ with ρ the isotropic radius: convert the
//     ratio of tangential to radial velocity.
//  2. Frame dragging still turns the ray by about 2aM cos χ / r².
//  3. In isotropic coordinates light bends as in a medium of index n = r² / (ρ √Δ), n²ρ² = ρ² + 4Mρ + (15/2 M² − 3/2 Q²) + O(1/ρ),
//     with b = nρ sin χ conserved; the polar angle still to sweep is then an arcsine.
static float3 farField(float3 x, float3 dx) {
    float R = length(x); float3 xh = x / R, v = normalize(dx);
    float c0 = dot(xh, v), D = max(R * R - 2.0 * R + Q2, 1e-6);
    float rho = 0.5 * (R - 1.0 + sqrt(D)), q = (rho / R) * (1.0 - 0.25 * (1.0 - Q2) / (rho * rho));
    float3 ephi = float3(-xh.y, xh.x, 0.0);
    v = normalize(c0 * xh + q * (v - c0 * xh) + (2.0 * A * c0 / (R * R)) * ephi);
    float cx = dot(xh, v), sx = sqrt(max(1.0 - cx * cx, 0.0));
    if (sx < 1e-7) return v;
    float n = R * R / (rho * sqrt(D)), b = n * rho * sx, k = 7.5 - 1.5 * Q2, delta;
    if (b > 4.0) {
        float C = b * b - k, sc = sqrt(C);
        // asin((2C/ρ − 4)/Q) as an atan2 (its cosine is 2√C n cos χ / Q), for float accuracy at closest approach
        float dphi = b / sc * (atan2(2.0 * C / rho - 4.0, 2.0 * sc * n * cx) + asin(4.0 / sqrt(16.0 + 4.0 * C)));
        delta = dphi - atan2(sx, cx);
    } else delta = (2.0 / b) * (1.0 - cx);   // nearly radial: first order
    float3 perp = (xh - cx * v) / sx;
    return normalize(cos(delta) * v - sin(delta) * perp);
}

// ─────────────────────────── the hot flow ───────────────────────────
// (HOT = 1) Instead of the thin disc: a hot, thick, two-temperature flow seen at a radio frequency NU, as the Event Horizon Telescope
// sees M87* and Sgr A*: thermal synchrotron from an analytic model (KerrPhysics Synchrotron carries the same), a jet sheath, an orbiting
// hotspot, and the light's linear polarisation, carried to the camera by the Walker–Penrose constant. From the Rust renderer's
// trace.frag, rewritten for this chart (ingoing Kerr–Schild, t forwards) and for a charged hole:
//   BL → chart: dt = dt_BL + (2r − Q²)/Δ dr, dφ = dφ_BL + a/Δ dr, x + iy = (r + ia) e^{iφ} sin θ, z = r cos θ;
//   so ∂_r is K (Metric's), ∂_φ is (−y, x, 0), ∂_θ is (x cot θ, y cot θ, −r sin θ).
constant float E_ESU = 4.8032047e-10, C_CGS = 2.99792458e10, ME_G = 9.1093837e-28, MP_ME = 1836.15267, KB_CGS = 1.380649e-16;
static float besselK2(float x) {   // K₂ = K₀ + 2K₁/x (Abramowitz & Stegun 9.8.1–9.8.8), as Synchrotron.k2
    float k0, k1;
    if (x <= 2.0) {
        float t = (x / 3.75) * (x / 3.75);
        float i0 = 1.0 + t * (3.5156229 + t * (3.0899424 + t * (1.2067492 + t * (0.2659732 + t * (0.0360768 + t * 0.0045813)))));
        float i1 = x * (0.5 + t * (0.87890594 + t * (0.51498869 + t * (0.15084934 + t * (0.02658733 + t * (0.00301532 + t * 0.00032411))))));
        float y = x * x / 4.0;
        k0 = -log(x / 2.0) * i0 + (-0.57721566 + y * (0.42278420 + y * (0.23069756 + y * (0.03488590 + y * (0.00262698 + y * (0.00010750 + y * 0.0000074))))));
        k1 = log(x / 2.0) * i1 + (1.0 / x) * (1.0 + y * (0.15443144 + y * (-0.67278579 + y * (-0.18156897 + y * (-0.01919402 + y * (-0.00110404 + y * (-0.00004686)))))));
    } else {
        float y = 2.0 / x, e = exp(-x) / sqrt(x);
        k0 = e * (1.25331414 + y * (-0.07832358 + y * (0.02189568 + y * (-0.01062446 + y * (0.00587872 + y * (-0.00251540 + y * 0.00053208))))));
        k1 = e * (1.25331414 + y * (0.23498619 + y * (-0.03655620 + y * (0.01504268 + y * (-0.00780353 + y * (0.00325614 + y * (-0.00068245)))))));
    }
    return k0 + 2.0 * k1 / x;
}
// Absorption coefficient (cm⁻¹) of thermal synchrotron at fluid-frame frequency nu, angle-averaged (Mahadevan, Narayan & Yi 1996),
// by Kirchhoff's law in the Rayleigh–Jeans limit: α = j c² / (2 ν² k T_e) = n e² M / (2√3 c ν Θ m_e K₂(1/Θ))
static float synchAlpha(float n, float B, float th, float nu) {
    if (th < 0.08 || n <= 0.0 || B <= 0.0) return 0.0;
    float nuc = E_ESU * B / (2.0 * M_PI_F * ME_G * C_CGS), x = 2.0 * nu / (3.0 * nuc * th * th);
    if (x > 1.0e4) return 0.0;   // (by then exp(−1.89 x^⅓) < 10⁻¹⁷: nothing, and the Bessel function costs)
    float m = 4.0505 * pow(x, -1.0 / 6.0) * (1.0 + 0.40 * pow(x, -0.25) + 0.5316 * rsqrt(x)) * exp(-1.8899 * pow(x, 1.0 / 3.0));
    return n * (E_ESU * E_ESU) * m / (3.46410162 * C_CGS * nu * th * ME_G * besselK2(1.0 / th));
}
// A chart vector from Boyer–Lindquist components (t, r, θ, φ) at x (r its radius)
static float4 fromBL(float3 x, float4 b, float r) {
    float d = r * r + A * A, D = max(r * r - 2.0 * r + A * A + Q2, 1e-6), ct = clamp(x.z / r, -1.0, 1.0), st = max(sqrt(1.0 - ct * ct), 1e-6);
    float3 K = float3((r * x.x + A * x.y) / d, (r * x.y - A * x.x) / d, ct), ephi = float3(-x.y, x.x, 0.0), eth = float3(x.x * ct / st, x.y * ct / st, -r * st);
    float vphi = b.w + A / D * b.y;
    return float4(b.x + (2.0 * r - Q2) / D * b.y, b.y * K + b.z * eth + vphi * ephi);
}
// … and back (th: the polar angle)
static float4 toBL(float3 x, float4 v, float r, thread float &th) {
    float rho2 = dot(x, x), ct = clamp(x.z / r, -1.0, 1.0), st = max(sqrt(1.0 - ct * ct), 1e-6); th = acos(ct);
    float vr = (r * r * dot(x, v.yzw) + A * A * x.z * v.w) / (r * (2.0 * r * r - rho2 + A * A));
    float vth = (ct * vr - v.w) / (r * st);
    // x + iy = (r + iA) sin θ e^{iφ}: what is left of (v_x + i v_y) after the r and θ parts, over i(r + iA) sin θ e^{iφ}, is v^φ
    float2 rest = v.yz - vr * float2(x.x, x.y) * (r / (r * r + A * A)) - vr * float2(A * x.y, -A * x.x) / (r * r + A * A) - vth * float2(x.x, x.y) * ct / st;
    float vphi = dot(rest, float2(-x.y, x.x)) / max(dot(x.xy, x.xy), 1e-9);
    float D = max(r * r - 2.0 * r + A * A + Q2, 1e-6);
    return float4(v.x - (2.0 * r - Q2) / D * vr, vr, vth, vphi - A / D * vr);
}
static float4 lowerChart(float3 x, float4 v, float r) {   // with g = η + f l⊗l, l = (1, K)
    float d = r * r + A * A, f = (2.0 * r - Q2) * r * r / (r * r * r * r + A * A * x.z * x.z);
    float3 K = float3((r * x.x + A * x.y) / d, (r * x.y - A * x.x) / d, x.z / r);
    float s = f * (v.x + dot(K, v.yzw));
    return float4(-v.x + s, v.yzw + s * K);
}
// Walker–Penrose constant of chart vectors k and f at x: κ = (A − iB)(r − i a cos θ), the same for a charged hole (neutral photons)
static float2 kappaWP(float3 x, float r, float4 k, float4 f) {
    float th; float4 kb = toBL(x, k, r, th), fb = toBL(x, f, r, th);
    float s = sin(th), c = cos(th);
    float Ak = (kb.x * fb.y - kb.y * fb.x) + A * s * s * (kb.y * fb.w - kb.w * fb.y);
    float Bk = ((r * r + A * A) * (kb.w * fb.z - kb.z * fb.w) - A * (kb.x * fb.z - kb.z * fb.x)) * s;
    return float2(Ak * r - Bk * A * c, -Ak * A * c - Bk * r);
}
static inline float det3(float3 a, float3 b, float3 c) { return dot(a, cross(b, c)); }
// ε^{μνρσ} u_ν k_ρ b_σ (√−g = 1 in Kerr–Schild): the synchrotron E-vector, ⊥ k and b in the gas's frame
static float4 epsilon3(float4 u, float4 k, float4 b) {
    return float4(-det3(u.yzw, k.yzw, b.yzw), det3(u.xzw, k.xzw, b.xzw), -det3(u.xyw, k.xyw, b.xyw), det3(u.xyz, k.xyz, b.xyz));
}
// u^t of a flow with dr/dt = vr, dφ/dt = om at (r, cos θ), Boyer–Lindquist; 0 if that isn't timelike
static float hotUt(float r, float ct, float vr, float om) {
    float a2 = A * A, s2 = 1.0 - ct * ct, sig = r * r + a2 * ct * ct, D = r * r - 2.0 * r + a2 + Q2, m = 2.0 * r - Q2;
    float gtt = -(1.0 - m / sig), gtp = -A * m * s2 / sig, gpp = (r * r + a2 + a2 * m * s2 / sig) * s2, grr = sig / D;
    float nn = -(gtt + 2.0 * gtp * om + gpp * om * om + grr * vr * vr);
    return nn > 1e-4 ? rsqrt(nn) : 0.0;
}
// photon energy in the frame of a flow with BL velocity (ut, ur, 0, uphi), for the ray (p, pt): what the camera sees is g = 1/that
static inline float flowEnergy(float3 x, float3 p, float pt, float r, float ut, float ur, float uphi) {
    float4 u = fromBL(x, float4(ut, ur, 0.0, uphi), r);
    return abs(pt * u.x + dot(p, u.yzw));
}
// The jets' flow (KerrPhysics Jet): inside the paraboloid of field lines on the horizon, running out along them with Lorentz factor
// Ω_F R up to GMAX. Returns its 4-velocity (chart, unit timelike) and (Γ, wall radius, weight: how far inside the jet and its
// radiating stretch the point is); weight 0 outside.
static inline float jetWall(float z) { return 1.6 * RH * sqrt(1.0 + z / RH); }
static float4 jetFlow(float3 x, float r, thread float3 &info) {
    float z = abs(x.z), Rc = length(x.xy), Rw = jetWall(z);
    float w = smoothstep(1.1 * Rw, 0.9 * Rw, Rc) * smoothstep(0.5 * JZ0, JZ0, z) * smoothstep(JZ1, 0.8 * JZ1, z);
    info = float3(1.0, Rw, 0.0);
    if (w <= 0.0) return float4(1, 0, 0, 0);
    float G = min(sqrt(1.0 + OMF * OMF * Rc * Rc), GMAX), beta = sqrt(max(1.0 - 1.0 / (G * G), 0.0));
    float2 out = Rc > 1e-4 ? x.xy / Rc : float2(0.0);
    float3 along = normalize(float3(out * (Rc / (2.0 * (z + RH))), sign(x.z)));   // (the paraboloid R² ∝ z + r₊ through here)
    float4 u = float4(G, G * beta * along);
    float nn = -dot(lowerChart(x, u, r), u);   // (made a unit timelike vector in this metric)
    if (nn <= 1e-6) return float4(1, 0, 0, 0);
    info = float3(G, Rw, w);
    return u * rsqrt(nn);
}

struct HotOut { float alpha, tb; float2 qu; float rv; };
static inline float2 turn(float2 q, float a) { return float2(cos(a) * q.x - sin(a) * q.y, sin(a) * q.x + cos(a) * q.y); }   // rv: Faraday rotation of (Q, U), radians per λ   // dτ/dλ; source as brightness temperature at the camera, 10⁹ K; (Q, U)/I
// Faraday rotation of (Q, U) per λ by thermal electrons (n cm⁻³, B G, Θ) in a flow uc with field bc (chart), for light kl (lowered):
// ρ_V = 4.73×10⁴ n B∥ f(Θ) / ν'² per cm in the flow's frame (RM = 0.81 rad m⁻² per cm⁻³ μG pc, cold electrons); relativistic ones
// turn it less, by f = K₀(1/Θ)/K₂(1/Θ) ≈ ln(1.12Θ)/2Θ² (Shcherbakov 2008; Dexter 2016). B∥: the field along the light there.
static inline float faradayRate(float3 x, float r, float4 uc, float4 bc, float4 ul, float4 kl, float n, float B, float the, float Eem) {
    float4 bp = bc + dot(bc, ul) * uc;   // (the field in the flow's own frame)
    float bb = dot(bp, lowerChart(x, bp, r)), ek = abs(dot(uc, kl));   // (the rays run backwards: only B∥'s sign depends on it)
    if (bb <= 1e-12 || ek <= 1e-12) return 0.0;
    float cosB = clamp(dot(bp, kl) / (sqrt(bb) * ek), -1.0, 1.0), nuF = NU * Eem;
    float f = 1.0 / (1.0 + 2.0 * the * the / max(log(1.0 + 1.123 * the), 1e-4));
    return 4.73e4 * n * B * cosB * f / (nuF * nuF) * Eem * RG;
}
// The hot flow at x for the ray (p, pt, chart velocity k4), at time T (M, before now: < 0). kc1, kc2: κ of the screen's axes.
static HotOut hot(float3 x, float3 p, float pt, float4 k4, float r, float T, float now, float2 kc1, float2 kc2, texture3d<float> noise,
                  texture2d<float> flow, constant Flow &fl, device const float *rowMean, float view, texture2d<float> deepB, texture2d<float> deepD) {
    HotOut o; o.alpha = 0.0; o.tb = 0.0; o.qu = 0.0; o.rv = 0.0; float rv = 0.0;
    if (r < max(RH * 1.01, HOTRMIN) || r > HOTRMAX) return o;   // (HOTRMIN: diagnostics only)
    float ct = clamp(x.z / r, -1.0, 1.0), s = x.z / (HOTH * r), az = atan2(x.y, x.x);
    // turbulent clumps, turning with the gas, as they were when the light left
    constexpr sampler rep(filter::linear, mip_filter::linear, address::repeat);
    float om0 = kep(max(r, RIN)).x, ph = az - om0 * (now + T);
    float nz = noise.sample(rep, float3(ph / (2.0 * M_PI_F) * 3.0, log(r) * 0.7, s * 0.25), level(0)).x;
    float clump = exp(HTURB * 4.0 * 1.4 * nz);   // (the texture holds ±4σ in ±1)
    float aSum = 0.0, sSum = 0.0; float2 qu = 0.0;
    // the field: a trailing spiral in the disc's plane (PITCH from the toroidal direction), with a vertical share
    float th0 = acos(ct);
    float4 bBL = float4(0.0, -sin(PITCH), -VERT / r, cos(PITCH) / (r * max(sin(th0), 0.05)));
    // with a magnetised fluid: its field instead, at the cylindrical radius, as the gas there was when this light left it (the same
    // in every height of the flow); its strength next to the ring's mean scales the flow's field there
    float bScale = 1.0;
    if (MAGNET > 0.0) {
        float R = length(x.xy), phiF = az + view - kep(max(R, RIN)).x * T;
        float3 b = fieldAt(phiF, R, flow, fl, rowMean);
        if (b.z > 0.0 && length(b.xy) > 1e-3 * b.z) {
            float2 n = normalize(b.xy);
            bBL = float4(0.0, n.x, -VERT / r, n.y / (r * max(sin(th0), 0.05)));
            bScale = clamp(length(b.xy) / b.z, 0.2, 5.0);
        }
    }
    // with the 3-D gas: its field there instead, all three components (the MRI's tangling, and a vertical share of its own in place of
    // VERT), averaged through its height, laid over the flow as in deepFactor (R = 6 R_cyl / r_isco) and faded in over its edges.
    // (The 3-D ring is a thin disc, h = 0.1; the flow here is thick: above the midplane it takes the field of the disc's upper half,
    // below, the lower's, the same at every height on its side)
    if (DEEP > 0.0) {
        float Rc = length(x.xy), Rm = 6.0 * Rc / RIN, w = smoothstep(6.6, 7.6, Rm) * (1.0 - smoothstep(16.0, 17.0, Rm));
        if (w > 0.0) {
            constexpr sampler ds(filter::linear, s_address::clamp_to_edge, t_address::repeat);
            float phiF = az + view - kep(max(Rc, RIN)).x * T;
            // (the map: the disc's lower half's field in its left half, the upper's in its right; kept half a texel from the seam)
            float W2 = float(deepB.get_width()), u0 = clamp((Rm - 6.0) / 12.0, 0.5 / (0.5 * W2), 1.0 - 0.5 / (0.5 * W2));
            float4 b4 = deepB.sample(ds, float2(0.5 * u0 + (x.z > 0.0 ? 0.5 : 0.0), phiF / (2.0 * M_PI_F)));
            float3 b = b4.xyz; float bl = length(b);   // (direction from the mean, strength from the rms, b4.w)
            if (bl > 1e-3) {
                float3 d0 = normalize(float3(bBL.y, bBL.w * r * max(sin(th0), 0.05), -bBL.z * r)), d = normalize(mix(d0, b / bl, w));   // (r, φ, z)
                bBL = float4(0.0, d.x, -d.z / r, d.y / (r * max(sin(th0), 0.05)));
                bScale = mix(bScale, clamp(b4.w, 0.2, 5.0), w);
            }
            // and its density: the column's over its ring's mean, in place of the noise's clumps (as deepFactor does for the thin
            // disc): the radio view's lumps are then the simulated MRI turbulence's own
            float f = deepD.sample(ds, float2(u0, phiF / (2.0 * M_PI_F))).x;
            if (f > 0.0) clump = pow(clump, 1.0 - w) * pow(clamp(f, 0.03, 30.0), w);
        }
    }
    {   // the flow: Keplerian on shells outside the ISCO, plunging inside. The funnel inside the jet's wall is nearly empty
        float Rw = 1.6 * RH * sqrt(1.0 + abs(x.z) / RH);
        float n = NE0 * pow(r, -1.1) * exp(-0.5 * s * s) * clump * smoothstep(0.8 * Rw, 1.2 * Rw, sqrt(max(r * r - x.z * x.z, 0.0)));
        n *= HOTOUT > 0.0 ? 1.0 - smoothstep(0.8 * HOTOUT, 1.2 * HOTOUT, r) : 0.0;   // (fed by a supply: only inside the thin disc, if it has one; none if the thin disc reaches the ISCO)
        float beta = max(BETA0 * exp(-s * s), min(0.3, BETA0)), thp = HOTH * HOTH / r;
        float R = (RHIGH * beta * beta + RLOW) / (1.0 + beta * beta), the = thp * MP_ME / R;
        // Hotspot: a blob of heated, denser plasma on a Keplerian orbit (the flares of Sgr A*, GRAVITY Collaboration 2018, 2020),
        // seen where it was when this light left it
        if (SPOT > 0.0) {
            float omS = kep(SPOTR).x, d = fmod(az - omS * (now + T) + 3.0 * M_PI_F, 2.0 * M_PI_F) - M_PI_F;
            float q = ((r - SPOTR) * (r - SPOTR) + SPOTR * SPOTR * d * d + x.z * x.z) / (2.0 * 1.5 * 1.5), bump = SPOT * exp(-q);
            n *= 1.0 + 4.0 * bump; the *= 1.0 + 2.0 * bump;
        }
        float B = bScale * sqrt(25.1327412 * n * ME_G * MP_ME * C_CGS * C_CGS * thp * (1.0 + 1.0 / R) / beta);
        float ut, ur, uphi;
        if (r >= RIN) { float om = kep(r).x; ut = hotUt(r, ct, 0.0, om); ur = 0.0; uphi = ut * om; }
        else {   // free fall with the ISCO's energy and angular momentum (Cunningham 1975)
            float r2 = r * r, D = r2 - 2.0 * r + A * A + Q2, P = EI * (r2 + A * A) - A * LI;
            ur = -sqrt(max(P * P - D * (r2 + (LI - A * EI) * (LI - A * EI)), 0.0)) / r2;
            ut = ((r2 + A * A) * P / D + A * (LI - A * EI)) / r2;
            uphi = (A * P / D + (LI - A * EI)) / r2;
            n *= 0.5 / (0.5 - ur);   // mass flux: the density thins as the plunge speeds up
        }
        if (ut > 0.0) {
            float Eem = flowEnergy(x, p, pt, r, ut, ur, uphi);
            if (Eem > 1e-4 && Eem < 200.0) {
                float g = 1.0 / Eem, al = synchAlpha(n, B, the, NU / g) * Eem * RG, w = al * g * the * (ME_G * C_CGS * C_CGS / KB_CGS) * 1e-9;
                aSum += al; sSum += w;
                if (POL > 0.0 && w > 0.0) {   // (the polarisation's transport is the costly part: only where there is light)
                    float4 uc = fromBL(x, float4(ut, ur, 0.0, uphi), r), bc = fromBL(x, bBL, r);
                    float4 ul = lowerChart(x, uc, r), kl = lowerChart(x, k4, r);
                    float2 ke = kappaWP(x, r, k4, epsilon3(ul, kl, lowerChart(x, bc, r)));
                    // Faraday rotation: the thermal electrons turn (Q, U) by ρ_V = 4.73×10⁴ n B∥ / ν'² f(Θ) per cm in the flow's frame
                    // (RM = 0.81 rad m⁻² per cm⁻³ μG pc, cold; relativistic electrons turn it less, by f = K₀(1/Θ)/K₂(1/Θ) ≈ ln(1.12Θ)/2Θ²:
                    // Shcherbakov 2008; Dexter 2016), with B∥ the field along the light there. Nothing set: it follows from n, B and Θ.
                    if (FARADAY) rv += faradayRate(x, r, uc, bc, ul, kl, n, B, the, Eem);
                    // of the screen's directions, the one whose κ is a real multiple of the emitted κ
                    float i1 = kc1.y * ke.x - kc1.x * ke.y, i2 = kc2.y * ke.x - kc2.x * ke.y, chi = atan2(-i1, i2);
                    qu += w * float2(cos(2.0 * chi), sin(2.0 * chi));
                }
            }
        }
    }
    // Jet sheath: a parabolic wall of field lines anchored on the horizon, lit by hot magnetically dominated plasma (β ≪ 1, T_e ≈ T_p),
    // turning at half the horizon's angular velocity and speeding up outwards. JET scales with the Blandford–Znajek power, ∝ Ω_H².
    if (JET > 0.0 && abs(x.z) > max(RH, SHEATHZ)) {   // (SHEATHZ: diagnostics only, the wall's emission cut below that height)
        float Rc = length(x.xy), Rw = 1.6 * RH * sqrt(1.0 + abs(x.z) / RH), w = (Rc - Rw) / (0.3 * Rw);
        float n = abs(w) < SHEATHW ? JET * 0.02 * NE0 * pow(r, -2.0) * exp(-0.5 * w * w) * clump : 0.0;   // (beyond 5σ of the wall, exp(−w²/2) < 4×10⁻⁶: skipped)
        if (HOTOUT <= RIN) n = 0.0;   // (fed by a supply, a thin disc all the way in has no hot flow to hold the field on the hole that launches it)
        if (n > 0.0) {
            float beta = 0.1, thp = HOTH * HOTH / r, R = (RHIGH * beta * beta + RLOW) / (1.0 + beta * beta), the = thp * MP_ME / R;
            float B = sqrt(25.1327412 * n * ME_G * MP_ME * C_CGS * C_CGS * thp * (1.0 + 1.0 / R) / beta);
            // σ = B²/4πρc²: where the wall is magnetically dominated (σ > SIGCUT) its plasma is set by the floors in GRMHD and its
            // emission is left out (EHT 2019 Paper V, σ_cut = 1; Chael et al. 2019). Here σ = 2θ_p(1 + 1/R)/β, so the base is cut.
            if (SIGCUT > 0.0 && B * B / (12.5663706 * n * ME_G * MP_ME * C_CGS * C_CGS) > SIGCUT) n = 0.0;
            float vr = clamp((r - RH) / 25.0, 0.0, 0.8), om = 0.5 * OMH * min(1.0, RH * RH / (Rc * Rc + 1e-3)), ut = hotUt(r, ct, vr, om);
            if (ut > 0.0) {
                float Eem = flowEnergy(x, p, pt, r, ut, ut * vr, ut * om);
                if (Eem > 1e-4 && Eem < 200.0) {
                    float g = 1.0 / Eem, al = synchAlpha(n, B, the, NU / g) * Eem * RG, ww = al * g * the * (ME_G * C_CGS * C_CGS / KB_CGS) * 1e-9;
                    aSum += al; sSum += ww;
                    if (POL > 0.0 && ww > 0.0) {
                        float4 uc = fromBL(x, float4(ut, ut * vr, 0.0, ut * om), r), bc = fromBL(x, bBL, r), ul = lowerChart(x, uc, r), kl = lowerChart(x, k4, r);
                        float2 ke = kappaWP(x, r, k4, epsilon3(ul, kl, lowerChart(x, bc, r)));
                        if (FARADAY) rv += faradayRate(x, r, uc, bc, ul, kl, n, B, the, Eem);
                        float i1 = kc1.y * ke.x - kc1.x * ke.y, i2 = kc2.y * ke.x - kc2.x * ke.y, chi = atan2(-i1, i2);
                        qu += ww * float2(cos(2.0 * chi), sin(2.0 * chi));
                    }
                }
            }
        }
    }
    // Fed by a supply: the jets the flux on the spinning hole drives (KerrPhysics Jet), as in the visible view, at NU. Their cooled
    // electrons, N(γ) = K γ^−3, emit j'_ν = CJ K B'² / ν' and absorb α'_ν = CA K B'^2.5 ν'^−3.5 in the flow's frame; K follows from
    // the share of the jet's power radiated there. Where that is opaque, the source is the electrons' own temperature.
    if (RJET > 0.0 && abs(x.z) > 0.5 * JZ0) {
        float3 info; float4 uj = jetFlow(x, r, info);
        if (info.z > 0.0) {
            float Eem = abs(pt * uj.x + dot(p, uj.yzw));
            if (Eem > 1e-4 && Eem < 200.0) {
                float g = 1.0 / Eem, lnNu = log(NU / g), lnR = log(info.y * RG), lnG = log(info.x);
                float lnB = 0.5 * LNB0 - lnR - lnG;
                float lnJ = LNJ0 - log(abs(x.z) * RG) - 2.0 * lnR - lnG - lnNu + log(info.z);
                float lnK = lnJ - LNCJ - 2.0 * lnB + lnNu;
                float lnA = LNCA + lnK + 2.5 * lnB - 3.5 * lnNu;
                float al = exp(min(lnA + log(Eem * RG), 23.0));   // dτ per unit of the ray's parameter, as the hot flow's (capped at 10¹⁰:
                                                                    // opaque in any step, and al × T_b must stay a float)
                float tb = exp(lnJ - lnA + 84.0733 - 2.0 * lnNu);   // j/α · c²/2kν² (ln c²/2k = 84.0733), K
                float ww = al * g * tb * 1e-9;
                aSum += al; sSum += ww;
                if (POL > 0.0 && ww > 0.0) {
                    // The field: along the jet, wound into a helix by the turning field lines, B_φ / B_p = −Ω_F R (Blandford & Znajek
                    // 1977; it trails the rotation). Electrons N(γ) ∝ γ^−3 give (s+1)/(s+7/3) = 75% where the jet is thin to its own
                    // light, and ~10% at right angles to that where it is opaque (Pacholczyk 1970): here by its depth across its width.
                    float Rc = length(x.xy); float2 out = Rc > 1e-4 ? x.xy / Rc : float2(1.0, 0.0);
                    float3 along = normalize(float3(out * (Rc / (2.0 * (abs(x.z) + RH))), sign(x.z))), phi = float3(-out.y, out.x, 0.0);
                    float4 bc = float4(0.0, along - OMF * Rc * sign(x.z) * phi);
                    float2 ke = kappaWP(x, r, k4, epsilon3(lowerChart(x, uj, r), lowerChart(x, k4, r), lowerChart(x, bc, r)));
                    float i1 = kc1.y * ke.x - kc1.x * ke.y, i2 = kc2.y * ke.x - kc2.x * ke.y, chi = atan2(-i1, i2);
                    float tw = exp(min(lnA, 30.0)) * info.y * RG, frac = mix(0.75, -0.10, 1.0 - exp(-tw));
                    qu += ww * (frac / 0.7) * float2(cos(2.0 * chi), sin(2.0 * chi));   // (all of it is scaled by 0.7 below)
                }
            }
        }
    }
    o.alpha = aSum; o.rv = rv;
    if (aSum > 0.0) o.tb = sSum / aSum;
    if (sSum > 0.0) o.qu = qu * (0.7 / sSum);   // thermal synchrotron is ~70% polarised where thin; the parts add incoherently
    return o;
}
static inline float rKS(float3 p) { float q = dot(p, p) - A * A; return sqrt(0.5 * (q + sqrt(q * q + 4.0 * A * A * p.z * p.z))); }
static inline float depth(float r) {   // optical depth through the disc, top to bottom: thins out at both ends
    float t = mix(TAUP * min(TAU, 1.0), TAU, exp(-max(RIN - r, 0.0) / 0.3)) * rim(r);   // (no disc, no plunging gas either)
    if (RTR > RIN * 1.0001) {   // inside the thin disc: a hot flow, thin to electron scattering, τ ≈ 12 ṁ/α (r/R_S)^−½ (Narayan & Yi 1995), α = 0.3
        float hot = 40.0 * MDOT * rsqrt(max(0.5 * r, 1.0));
        t = mix(min(t, hot), t, smoothstep(0.9 * RTR, RTR, r));
    }
    return t;
}

// The corona, very hot gas above and below the hole, sends part of the disc's heat back down at it, and clouds cast shadows in
// that. (An approximation: as much comes back at each radius as left it, but all from the direction of the hole, in straight lines.)
// Going outwards, a ray comes down by LAMP/(HR r) in ζ for every unit of ln r, so one sweep carries the light over the whole
// map, each cell handing on what it lets through. out: the share that gets there. id: (φ, side of the disc)
#define LAMP 10.0   // the corona's height, M
kernel void bakeLight(constant uint &level [[buffer(1)]], texture3d<float, access::read> gasMap [[texture(0)]], texture3d<float, access::write> out [[texture(1)]], texture2d<float> swell [[texture(2)]],
                      uint2 tid [[thread_position_in_threadgroup]], uint2 tg [[threadgroup_position_in_grid]], uint2 tpg [[threads_per_threadgroup]]) {
    // One thread a height, side by side: each height takes only what the last column (radius) left at the heights above it, so all of
    // them can be worked out at once (where the light comes straight down, the one below too, but with no weight). A few rows a group.
    threadgroup float Ls[8][33];   // L[0] is the highest
    int W = int(out.get_width()), D = int(out.get_depth()), N = D / 2, k = int(tid.x); uint H = out.get_height(), row = tg.x * tpg.y + tid.y, side = tg.y;
    bool live = k < N && row < H;
    threadgroup float *L = Ls[tid.y];
    if (live) { L[k] = 1.0; if (k == N - 1) L[N] = 1.0; }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    float dl = RSPAN / float(W), dz = 8.0 / float(D);
    for (int x = 0; x < W; x++) {
        float next = 1.0;
        if (live) {
            float r = exp(RLO + (float(x) + 0.5) * dl), Hs = hr(r) * swellAt(r, (float(row) + 0.5) / float(H) * 2.0 * M_PI_F, swell) * r;   // (its own thickness: swellAt)
            float down = min(dl * LAMP / Hs / dz, 8.0), full = r > RIN ? 0.5 * depth(r) / Hs * dl : 0.0;
            float at = float(k) - down, z = 4.0 - (float(k) + 0.5) * dz, h = LAMP - z * Hs; int a = int(floor(at));
            float from = mix(a < 0 ? 1.0 : L[a], a + 1 < 0 ? 1.0 : L[a + 1], at - float(a));
            uint3 c = uint3(x, row, side == 0 ? D - 1 - k : k);
            float n = 0.5 * gasMap.read(c, level).x + 0.25 * (gasMap.read(uint3(x, (row + 1) % H, c.z), level).x + gasMap.read(uint3(x, (row + H - 1) % H, c.z), level).x), pass = full > 0.0 ? exp(-full * layer(z) * n * sqrt(r * r + h * h)) : 1.0;
            out.write(float4(0.3 * from * pass + 0.7 * pow(from * pass, 0.3)), c);   // (what the surface soaks up, it passes on: that gets much deeper)
            next = from * pass * pass;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (live) L[k] = next;
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
}

// ─────────────────────────── the jets' light ───────────────────────────
// (KerrPhysics Jet) Synchrotron light from the flow inside the paraboloid of field lines anchored on the horizon, when the gas has
// brought flux onto a spinning hole. The flow runs out along the field lines, its Lorentz factor growing as Ω_F R until GMAX; it
// radiates a share of the jet's power evenly in ln z from JZ0 to JZ1, spread over its width, isotropically in its own frame with
// L'_ν ∝ ν^−1, so what a ray picks up over ds is k g³ ds / (z R² Γ) times that spectrum's colour (JETX…: k included). Only the
// Doppler factor g, from the flow's velocity and the ray's momentum here, depends on the direction: that is all of the beaming.
static float3 jetLight(float3 x0, float3 x1, float3 p0, float3 p1, float pt, float T0, float T1, thread float2 &age) {   // age: Σ w·(how long ago its plasma left the hole), Σ w
    float za = abs(x0.z), zb = abs(x1.z), zlo = min(za, zb), zhi = max(za, zb);
    bool across = x0.z * x1.z < 0.0;   // (through the midplane: no jet there)
    if ((!across && zhi < 0.5 * JZ0) || zlo > JZ1) return 0.0;
    float3 d = x1 - x0; float len = length(d), dd = dot(d.xy, d.xy);
    float t = dd > 1e-12 ? saturate(-dot(x0.xy, d.xy) / dd) : 0.0;
    if (length(x0.xy + t * d.xy) > 1.15 * jetWall(zhi)) return 0.0;   // (never comes near the axis)
    int n = clamp(int(ceil(len / (0.3 * jetWall(max(across ? 0.0 : zlo, 0.5 * JZ0))))), 1, 48);
    float3 sum = 0.0;
    for (int k = 0; k < n; k++) {
        float s = (float(k) + 0.5) / float(n); float3 x = x0 + s * d, p = mix(p0, p1, s);
        float z = abs(x.z);
        if (length(x.xy) > 1.1 * jetWall(z)) continue;
        float3 info; float4 u = jetFlow(x, rKS(x), info);
        if (info.z <= 0.0) continue;
        float E = abs(pt * u.x + dot(p, u.yzw));
        if (E < 1e-4) continue;
        float g = 1.0 / E, w = info.z * g * g * g / (z * info.y * info.y * info.x);
        sum += w;
        // the plasma here left the hole z/β before its light left it, and that light left −T ago: the jet's power then (P = η Ṁc²)
        float beta = sqrt(max(1.0 - 1.0 / (info.x * info.x), 0.01));
        age += float2(w * (-mix(T0, T1, s) + z / beta), w);
    }
    return sum * (len / float(n)) * float3(JETX, JETY, JETZ);
}

struct Path { float3 xa, xb, pa, pb; float len, fa, fb, ta, tb; };   // fa, fb: ln of the beam's width at either end, next to what it would be in flat space
// (8 bits each, in steps of 5%: the same at the end of one piece and the start of the next, as both are the same number)
static inline uint packFoot(float f) { return uint(clamp((f + 4.0) * (255.0 / 12.0) + 0.5, 0.0, 255.0)); }
static inline float unpackFoot(uint q) { return float(q) * (12.0 / 255.0) - 4.0; }
// The points at either end of a piece (positions in POS units, momenta and times as halves, the beam in 5% steps)
static Point startOf(Path h) {
    Point a; for (int i = 0; i < 3; i++) { a.x[i] = short(clamp(h.xa[i] * POS, -32767.0, 32767.0)); a.p[i] = half(h.pa[i]); }
    a.t = half(clamp(h.ta, -6e4, 6e4)); a.len = half(h.len); a.foot = uchar(packFoot(h.fa)); a.from = 1;
    return a;
}
static Point endOf(Path h) {
    Point b; for (int i = 0; i < 3; i++) { b.x[i] = short(clamp(h.xb[i] * POS, -32767.0, 32767.0)); b.p[i] = half(h.pb[i]); }
    b.t = half(clamp(h.tb, -6e4, 6e4)); b.len = 0.0h; b.foot = uchar(packFoot(h.fb)); b.from = 0;
    return b;
}
// whether two points are the same place, momentum, time and beam, bit for bit (then a piece can start where another ended)
static inline bool same(thread const Point &a, thread const Point &b) {
    bool e = a.foot == b.foot && as_type<ushort>(a.t) == as_type<ushort>(b.t);
    for (int i = 0; i < 3; i++) e = e && a.x[i] == b.x[i] && as_type<ushort>(a.p[i]) == as_type<ushort>(b.p[i]);
    return e;
}
static inline Piece join(Point a, Point b) {
    Piece s;
    for (int i = 0; i < 3; i++) { s.a[i] = a.x[i]; s.b[i] = b.x[i]; s.pa[i] = a.p[i]; s.pb[i] = b.p[i]; }
    s.len = a.len; s.foot = ushort(a.foot) | ushort(b.foot) << 8; s.ta = a.t; s.tb = b.t;
    return s;
}
static Path unpack(thread const Piece &s) {
    return { float3(s.a[0], s.a[1], s.a[2]) / POS, float3(s.b[0], s.b[1], s.b[2]) / POS, float3(s.pa[0], s.pa[1], s.pa[2]), float3(s.pb[0], s.pb[1], s.pb[2]), float(s.len), unpackFoot(s.foot & 255u), unpackFoot(s.foot >> 8), float(s.ta), float(s.tb) };
}

constant float GAP = 0.05;
// The beam of light a pixel sees: how wide it is, next to how wide it would be in flat space (pixel angle × distance). Lensing squeezes
// and stretches it; light that has looped around the hole comes from an ever more squeezed image, so a wider stretch of gas. Worked
// out exactly as the rays are traced (see traceRays), and followed along each piece from one end's value to the other's.
struct Curve {   // position and momentum along a piece, both cubic in t = 0…1
    float3 x, v, c2, c3, p, a, e2, e3; float len, foot, fs, fd, ta, td;   // foot: the beam at the start; fs + fd t: ln of it, along the piece; ta + td t: time
    float footAt(float t) const thread { return exp(fs + fd * t); }
    float3 at(float t) const thread { return x + t * (v + t * (c2 + t * c3)); }
    float3 dir(float t) const thread { return p + t * (a + t * (e2 + t * e3)); }
};
static Curve curve(Path h, float pt) {
    Geo a = geo(h.xa, h.pa, pt), b = geo(h.xb, h.pb, pt); Curve c;
    float3 va = a.v * h.len, vb = b.v * h.len, D = h.xb - h.xa, aa = a.a * h.len, ab = b.a * h.len, E = h.pb - h.pa;
    c.x = h.xa; c.v = va; c.c2 = 3.0 * D - 2.0 * va - vb; c.c3 = va + vb - 2.0 * D;
    c.p = h.pa; c.a = aa; c.e2 = 3.0 * E - 2.0 * aa - ab; c.e3 = aa + ab - 2.0 * E;
    c.len = h.len; c.fs = h.fa; c.fd = h.fb - h.fa; c.foot = exp(c.fs); c.ta = h.ta; c.td = h.tb - h.ta;
    return c;
}

// Radiative transfer along a ray's pieces of path: the gas absorbs and glows as a grey atmosphere heated from within in
// proportion to its density, T⁴ = ¾ T_eff⁴ (τ(1 − τ/τ₀) + ⅔), with τ the optical depth to the surface above.
// Everything but the clouds varies smoothly, so it is worked out at a few nodes and interpolated. In between, the clouds are
// sampled as closely as their size calls for, at a spacing that runs on smoothly from piece to piece.
// (a see-through disc seen from within can take ~25 pieces; past RUNS × CHUNK, they are lit as the rays are traced)
// A ray's pieces, wherever they are kept: points in hand, or in the runs a record points to. Read in order, with next.
struct Pieces { thread const Point *hand; int nh; device const Point *pool; uint more[RUNS]; };
static inline Pieces just(thread const Point *p, int n) { Pieces q; q.hand = p; q.nh = n; q.pool = nullptr; for (int c = 0; c < RUNS; c++) q.more[c] = 0; return q; }
static inline Pieces of(device const Rec &rec, device const Point *pool) {
    Pieces q; q.hand = nullptr; q.nh = 0; q.pool = pool; for (int c = 0; c < RUNS; c++) q.more[c] = rec.more[c]; return q;
}
static inline Pieces of(thread const Rec &rec, device const Point *pool) {
    Pieces q; q.hand = nullptr; q.nh = 0; q.pool = pool; for (int c = 0; c < RUNS; c++) q.more[c] = rec.more[c]; return q;
}
// The piece after the one at k (run, point; start at 0): false when there are no more
static bool nextPiece(thread const Pieces &ps, thread int2 &k, thread Piece &out) {
    while (k.x < RUNS) {
        int m = ps.hand ? (k.x == 0 ? ps.nh : 0) : int(ps.more[k.x] & 15u);
        if (k.y + 1 < m) {
            Point a = ps.hand ? ps.hand[k.y] : ps.pool[(ps.more[k.x] >> 4) + uint(k.y)]; k.y++;
            if (a.from != 0) { out = join(a, ps.hand ? ps.hand[k.y] : ps.pool[(ps.more[k.x] >> 4) + uint(k.y)]); return true; }
        } else { k.x++; k.y = 0; }
    }
    return false;
}
// the light's shift g and the gas's temperature at t along a piece, as node has them: all that choosing how many nodes needs
static inline float2 shiftAt(thread const Curve &c, float t, float pt, constant float *rad) {
    float3 x = c.at(t); float3 g = gas(x, rKS(x), c.dir(t), pt, rad);
    return float2(max(g.x, 1e-3), g.x * g.y);
}
struct Node { float3 q; float thick, rate, heat, T, g, foot, back, dil, when; };   // back: how far the gas has turned since the light left it   // q: (φ, r, ζ); thick: optical depth per λ; rate: samples per λ
static Node node(thread const Curve &c, float t, float pt, float fine, float pixa, constant Uniforms &u, constant float *rad, texture2d<float> deep, texture2d<float> swell) {
    float3 x = c.at(t), p = c.dir(t); Node n;
    float r = rKS(x);
    // Light-travel delay: the gas map holds the disc now; this light left it a time T < 0 ago, when the gas now at φ − Ω T was at φ
    // (Cunningham & Bardeen 1973). The clumps, the eddies and the corona's shadows all turn with it.
    float when = c.ta + c.td * t, om = kep(max(r, RIN)).x;
    n.back = om * when; n.when = when;
    float phi = atan2(x.y, x.x) + u.view.w - n.back, sw = swellAt(r, phi + STALESIGN * om * u.stale.x, swell);   // (the disc's own thickness here: swellAt; baked with the gas map, so as stale)
    float H = hr(r) * sw * r, z = x.z / H, az = abs(z), e = fall(az), whole = depth(r), up = whole * above(az, e);
    float3 g = gas(x, r, p, pt, rad); n.dil = g.z;
    n.q = float3(phi, r, z);
    if (DEEP > 0.0 && r > RIN && g.x > 0.0) {
        // The 3-D gas's orbits: its speed round the orbit, averaged through the height, differs from its ring's mean by a fraction ε;
        // the gas there turns at Ω(1 + ε). Its shift, g = 1/|u^t (p_t + Ω L)|, then changes in both u^t and the Doppler term; u^t for
        // both rates from the same formula (hotUt), so its approximations cancel in the ratio. Laid over the disc as in deepFactor
        float R = 6.0 * r / RIN, w = smoothstep(6.6, 7.6, R) * (1.0 - smoothstep(16.0, 17.0, R));
        if (w > 0.0) {
            constexpr sampler ds(filter::linear, s_address::clamp_to_edge, t_address::repeat);
            float ep = w * deep.sample(ds, float2((R - 6.0) / 12.0, n.q.x / (2.0 * M_PI_F))).y, om1 = om * (1.0 + ep), ct = x.z / r, L = p.y * x.x - p.x * x.y;
            float e0 = abs(hotUt(r, ct, 0.0, om) * (pt + om * L)), e1 = abs(hotUt(r, ct, 0.0, om1) * (pt + om1 * L));
            if (e1 > 1e-6 && e0 > 1e-6) g.x *= e0 / e1;
        }
    }
    if (FLOW > 0.0 && r > RIN && g.x > 0.0) {
        // The 2-D flow's own motions (bakeSwell): round the orbit at Ω(1 + ε_φ), and in or out at ε_r of the orbit's speed. The shift,
        // g = 1/(−p·u), for this motion over the mean orbit's, the same way worked out for both so that its approximations cancel.
        // Where the 3-D gas lies over the flow (DEEP, above), as much of it as of the flow's density is left (deepFactor).
        constexpr sampler smp(filter::linear, s_address::clamp_to_edge, t_address::repeat);
        float2 e = swell.sample(smp, float2((log(r) - RLO) / RSPAN, (phi + STALESIGN * om * u.stale.x) / (2.0 * M_PI_F))).zw;
        if (DEEP > 0.0) { float R = 6.0 * r / RIN; e *= 1.0 - smoothstep(6.6, 7.6, R) * (1.0 - smoothstep(16.0, 17.0, R)); }
        if (any(e != 0.0)) {
            float ct = x.z / r, om1 = om * (1.0 + e.x), vr = e.y * om * r;   // (dr/dt)
            float t0 = hotUt(r, ct, 0.0, om), t1 = hotUt(r, ct, vr, om1);
            float e0 = flowEnergy(x, p, pt, r, t0, 0.0, t0 * om), e1 = flowEnergy(x, p, pt, r, t1, t1 * vr, t1 * om1);
            if (t0 > 0.0 && t1 > 0.0 && e0 > 1e-6 && e1 > 1e-6) g.x *= e0 / e1;
        }
    }
    n.g = max(g.x, 1e-3); n.T = g.x * g.y;
    n.thick = r < ROUT && g.x > 0.0 ? whole * layer(az, e) * funnel(x, r) / H : 0.0;
    n.heat = up * (1.0 - up / max(whole, 1e-3)) + 2.0 / 3.0;
    float foot = c.footAt(t);
    n.foot = pixa * length(x - u.C.xyz) * foot;
    n.rate = fine * BASE * length(c.v) / (c.len * max(hr(r) * min(sw, 1.0), 0.25 * HR) * sqrt(r * r + 9.0) * max(foot, 1.0));   // (thinned: finer)
    return n;
}
// how long the finest eddies are along direction w (x, y, z), at q: they are 0.61 × 0.125 × 0.065 H round, out and up
static inline float along(float3 q, float3 w, constant Uniforms &u) {
    float a = q.x - u.view.w, cp, sp = sincos(a, cp), wr = w.y * sp + w.x * cp, wp = w.y * cp - w.x * sp;
    float3 e = float3(wp * HR / 0.049, wr / 0.125, w.z / 0.065);
    return HR * q.y * rsqrt(max(dot(e, e), 1e-12));
}
// Fine detail: the turbulence below what the gas map holds, everywhere in the gas.
// · Statistics. MHD turbulence keeps cascading to smaller scales, and its density stays log-normal all the way down (Kowal, Lazarian &
//   Beresnyak 2007; Beckwith et al. 2008), so the scales the map can't hold multiply its density by one more log-normal factor, of mean 1.
//   For a Kolmogorov-like spectrum, the scales below a tenth of the largest hold (1/10)^(2/3) ≈ 21% of the variance in ln ρ: at full
//   strength (WISP = 1) that is what it gets, no more.
// · Shape. Eddies are flat and drawn out along the orbit: the map's smallest are 1 × 0.25 × 0.13 H (Beckwith et al., table 1). These are
//   about half that, 0.61 × 0.125 × 0.065 H, and the field carries the spectrum on down from there, to what the pixel can show.
// · Life. They turn with the gas, are sheared by it and replaced as they wind up, as the map's small eddies are (the same generations:
//   two at a time, half a life apart, as sin and cos of age, so that together they always have the same strength).
// · The field (FineField) is a Gaussian random field with a Kolmogorov spectrum. It repeats only once round the orbit, 8 H out and 2 H
//   up, and is turned so that it repeats straight up nowhere; each zone and generation of eddies sees a different part of it. So it
//   shows no pattern. 3D, worked out at every sample, blurred to the pixel's size, as the light summed over that much gas would be.
// · Light summed along a stretch of ray many eddies long sees their average, which varies less: by 2ℓ/stretch, ℓ the eddies' length
//   along the ray. stretch: (direction, length).
// q: (φ, r, ζ). Returns the change in ln ρ, and its variance.
static float2 eddy(float3 q, float back, float size, float4 stretch, constant Uniforms &u, texture3d<float> field) {   // back: as Node's
    // Stochastic texture filtering (Pharr, Wronski, Salvi & Fajardo 2024): each sample reads one mip level, the lower or the higher, chosen
    // at random in proportion to how near it is, instead of both blended. The average over the many samples a pixel takes is the same;
    // the reads are halved, and they were most of this function's cost (the field is 16 MB, read all over).
    constexpr sampler rep(filter::linear, mip_filter::nearest, address::repeat);
    float r = q.y, H = HR * r, lr = log(r), x = lr / HR, zeta = q.z;   // x: radial distance, in H (locally)
    float la = log2(max(size / (0.0163 * H), 1.0));   // blur, in mip levels (of the finest cells: 2.08 H / 128)
    float h1 = fract(sin(dot(q, float3(12.9898, 78.233, 37.719)) + 0.5 * back) * 43758.5453);
    float pick = floor(la) + step(h1, fract(la));
    if (la >= 5.0 || r <= 1.0 || abs(zeta) > 4.5) return 0.0;   // (by then the blur leaves under 2% of them)
    float g0 = lr / ZONE, rk = max(r, RIN), sq = sqrt(rk - Q2), om = sq / (rk * rk + A * sq);   // (Ω, as kep)
    int j = clamp(int(g0), 0, 6); float f = saturate(5.0 * (g0 - float(j)) - 2.0) * 0.5 * M_PI_F;   // (zones blend over a fifth of their width, ~1 H)
    float cf, sf = sincos(f, cf);
    // The generations add as independent fields, Σ w_k F_k, of variance Σ w_k². Stochastically again: one of them, k with chance
    // w_k² / Σ w², scaled by √(Σ w²), has the same mean (0) and variance, and the samples a pixel averages blend them as the sum did.
    // One read instead of two to four.
    float w4[4], ww = 0.0;
    for (int k = 0; k < 4; k++) {
        float w = u.fine[(j + (k >> 1)) * 2 + (k & 1)].z * (k < 2 ? cf : sf);
        w *= smoothstep(0.05, 0.25, w);   // (the faintest left out, smoothly)
        w4[k] = max(w, 0.0); ww += w4[k] * w4[k];
    }
    if (ww <= 0.0) return 0.0;
    float h2 = fract(h1 * 97.31 + 0.137) * ww; int kk = 0;
    for (int k = 0; k < 3; k++) { if (h2 < w4[k] * w4[k]) break; h2 -= w4[k] * w4[k]; kk = k + 1; }
    while (kk > 0 && w4[kk] <= 0.0) kk--;   // (rounding past the last one)
    float n;
    {
        float4 g = u.fine[(j + (kk >> 1)) * 2 + (kk & 1)];
        float turn = (q.x - om * g.w) / (2.0 * M_PI_F);   // round the orbit, in the eddies' own frame
        // in cells: the field is the same every way in them, so turning it there leaves the eddies' shape be, but means it repeats
        // straight up nowhere (only up and out together, where the shear has carried the copy elsewhere on the orbit)
        float3 t = float3(512.0 * turn, 32.0 * x, 61.54 * zeta) + float3(512.0 * g.y, 256.0 * g.x, 128.0 * (5.0 * g.x + 3.0 * g.y));
        n = sqrt(ww) * field.sample(rep, float3(t.x, 0.852 * t.y - 0.525 * t.z, 0.525 * t.y + 0.852 * t.z) * (1.0 / float3(512, 256, 128)), level(pick)).x;
    }
    float v = 0.21 * SIGMA * SIGMA * WISP / (1.0 + stretch.w / (2.0 * along(q + float3(back, 0, 0), stretch.xyz, u))) * (smoothstep(5.0, 4.0, la) * smoothstep(5.0, 4.0, la));   // 21% of the map's variance
    int l = min(int(la), 6);
    return float2(4.0 * sqrt(v / ww) * n, v * mix(FVARS[l], FVARS[l + 1], la - float(l)));   // (the texture holds ±4σ; independent generations, back to unit strength)
}

// The corona's light where it reaches the gas at q (φ, r, ζ), next to its mean, as it was when it left: the light from here left
// the gas `when` (< 0) ago, and took the way from the corona (LAMP above the hole, on this side) to here before that. The corona is
// powered by the gas reaching the hole (u.echo: the simulated flow's inflow at its inner edge, as it varied), so the disc echoes the
// inflow's flicker, the far side later than the near: reverberation (Blandford & McKee 1982), with nothing put in but light's speed.
static inline float corona(float3 q, float when, constant Uniforms &u) {
    if (u.echoInfo.x == 0.0) return 1.0;
    float z = q.z * hr(q.y) * q.y, t = -(when - sqrt(q.y * q.y + (LAMP - abs(z)) * (LAMP - abs(z)))) / u.echoInfo.y;   // in slots, back from now
    t = clamp(t, 0.0, 63.0); int i = min(int(t), 62); float f = t - float(i);
    float a = u.echo[i >> 2][i & 3], b = u.echo[(i + 1) >> 2][(i + 1) & 3];
    return mix(a, b, f);
}
// The jets' power when the plasma whose light a pixel shows left the hole, `age` M ago, next to its mean: P = η Ṁc² with the flux
// held, so the jet carries the simulated inflow's flicker outward as brighter and fainter stretches, moving at its speed, seen with
// light's delays (the internal-shock picture of knots: Rees 1978; Spada et al. 2001). Before the record's start: the mean.
static inline float jetFlicker(float age, constant Uniforms &u) {
    if (u.echoInfo.x == 0.0 || age <= 0.0) return 1.0;
    float t = age / u.echoInfo.z;
    if (t >= 63.0) return 1.0;
    int i = min(int(t), 62); float f = t - float(i);
    float a = u.jecho[i >> 2][i & 3], b = u.jecho[(i + 1) >> 2][(i + 1) & 3];
    return mix(mix(a, b, f), 1.0, smoothstep(48.0, 63.0, t));
}
// how much gets through: nearly blocked is blocked, as the gas behind can be very bright
static inline float seen(float tr) { return max(tr - 0.015, 0.0) / 0.985; }
// Samples further apart where little of the light gets through any more: what lies there changes the pixel by at most what still
// gets through, so its clouds needn't be followed as finely (twice as far apart below 30%, four times below 10%)
static inline float spacing(float tr) { return tr < 0.1 ? 4.0 : tr < 0.3 ? 2.0 : 1.0; }
// Lights the gas between fa and fb of the bit of path from node a to node b (optical depth tau, at the last sample's density d and
// heating dc). The light given off is taken as varying linearly in optical depth from one end to the other, which is exact for such
// a source, thin or thick (∫ S e^−τ dτ): where the stretch is thick, it is its near end's light that is seen, as from a photosphere,
// and not its middle's, deeper and hotter. (Lit at its middle, a thick stretch's brightness hung on where the samples happened to
// fall: on the angle the ray came in at, so in rings round the point below the camera.)
static inline void lightBit(thread const Node &a, thread const Node &b, float fa, float fb, float tau, float d, float dc, float mk,
                            constant float4 *col, constant Uniforms &u, thread float3 &em, thread float &tr) {
    float x = tau * d / mix(a.g, b.g, 0.5 * (fa + fb));   // the gas sees a path length dλ/g
    if (!(x > 0.0)) return;
    float e = exp(-x), w = x < 0.05 ? 0.5 - x / 12.0 : (1.0 - e * (1.0 + x)) / (x * (1.0 - e));   // w: the far end's share
    float h = sqrt(sqrt(dc));
    float3 s0 = mix(a.dil, b.dil, fa) * bb(mix(a.T, b.T, fa) * h * sqrt(sqrt(mix(a.heat, b.heat, fa))), col);
    float3 s1 = mix(a.dil, b.dil, fb) * bb(mix(a.T, b.T, fb) * h * sqrt(sqrt(mix(a.heat, b.heat, fb))), col);
    em += (seen(tr) - seen(tr * e)) * paint(mix(s0, s1, w), mk, u); tr *= e;
}
template <bool KEEP> static void march(thread const Pieces &ps, float pt, float jit, float count, float pixa, constant Uniforms &u, constant float *rad, constant float4 *col,
                  texture3d<float> noise, texture3d<float> light, texture3d<float> eddies, texture2d<float> deep, texture2d<float> swell, bool fine, float strata, thread float3 &em, thread float &tr) {   // strata: how many depths a pixel's samples are spread over, with its neighbours'
    float S = 0.0, tau = 0.0, d = 1.0, next = 0.0;   // S: samples' worth of path so far
    float mk = 0.0;   // … and how much of it is marked
    float dc = 0.0; bool got = false, empty = false;   // the last sample's density, times what the corona adds to its heating; whether there is one yet; whether it fell above all the gas
    float3 end = 1e9; bool beyond = false;
    int2 at = 0; Piece pc;
    while (tr > 0.015 && nextPiece(ps, at, pc)) {
        Path h = unpack(pc); Curve c = curve(h, pt);
        float3 w = normalize(c.v); float along = dot(h.xa, w); bool past = along > 0.0;   // beyond the hole
        bool gap = distance(h.xa, end) > 0.02 * length(h.xa);
        if (gap || past != beyond) {
            beyond = past;
            // Entering gas. Samples sit at fixed places in space, not at fixed distances from here: seen at a shallow angle the
            // way in shifts a lot from pixel to pixel, and the samples shifting along with it would show up as ripples.
            tau = 0.0; got = false;
            float b = sqrt(dot(h.xa, h.xa) - along * along + 9.0);
            // = ∫ rate along a straight line, from a fixed place near this gas, so that it hardly changes from pixel to pixel
            float from = past ? 0.0 : -14.0;
            S = (asinh(along / b) - asinh(from / b)) * count * BASE / (HR * max(c.foot, 1.0));
            if (distance(h.xa, u.C.xyz) < 0.01 * length(h.xa)) S = 0.0;   // from inside the gas, every ray starts at the same place
            next = floor(S) + jit; if (next < S) next += 1.0;
        }
        end = h.xb;
        Node a = node(c, 0.0, pt, count, pixa, u, rad, deep, swell);
        // Nodes: as many as the light's shift and the gas's heat need to be followed in straight lines between them, to well
        // within 1% in brightness. Ten nearly everywhere; near the horizons they can change many times faster, and too few would show
        // as steps wherever a ray's pieces are cut differently from its neighbour's. (Samples are for the clouds: the shift and the
        // heat are taken from the nodes for each bit of path, whatever stretch of it a sample stands for.)
        // (always even: the middle and the end are where the choice is made)
        // (KEEP: the middle and end nodes worked out whole and kept for when they're reached, as lighting while tracing wants; shading
        // works out just the shift and temperature there to choose, and the nodes again when reached: kept, they held so many registers
        // that fewer rays could run at once, and waiting on the field's texture reads, shading took 17% longer)
        Node last, mid;
        if (KEEP) { last = node(c, 1.0, pt, count, pixa, u, rad, deep, swell); mid = node(c, 0.5, pt, count, pixa, u, rad, deep, swell); }
        int M;
        {
            float2 lastS = KEEP ? float2(last.g, last.T) : shiftAt(c, 1.0, pt, rad), midS = KEEP ? float2(mid.g, mid.T) : shiftAt(c, 0.5, pt, rad);
            float lt = log(max(midS.y, 1.0)) - 0.5 * (log(max(a.T, 1.0)) + log(max(lastS.y, 1.0))), lg = log(midS.x) - 0.5 * (log(a.g) + log(lastS.x));
            M = 2 * clamp(int(ceil(40.0 * sqrt(abs(lt) + abs(lg)))), 5, 48);
            // … and as many as the swellings need (SWELL): the disc's thickness changes from patch to patch, a few H across, and the
            // gas's height in it (ζ) and its depth per M are followed in straight lines between nodes too. Too few, and the gas is drawn
            // in flat facets across the swellings, and its depth undercounted, so the trace (which reckons it right) stops rays with
            // light still coming through: dark slivers along the orbit. 4 × SWELL nodes per H (the smooth disc's) of path: as 192
            // nodes everywhere to within 1/255 on average
            float rm = rKS(c.at(0.5)), hs = hr(rm) * rm;
            M = max(M, 2 * min(int(ceil(2.0 * SWELL * distance(h.xa, h.xb) / hs)), 64));
        }
        bool sharp = fine && WISP > 0.0;
        for (int i = 1; i <= M && tr > 0.015; i++) {
            Node b = KEEP && i == M ? last : KEEP && 2 * i == M ? mid : node(c, float(i) / float(M), pt, count, pixa, u, rad, deep, swell);
            float L = c.len / float(M), dS = max(0.5 * L * (a.rate + b.rate), 1e-6), f0 = 0.0;
            float turnBy = b.q.x - a.q.x; turnBy -= 2.0 * M_PI_F * round(turnBy / (2.0 * M_PI_F));
            // A sample stands for the path from it to the next. One more is taken where the ray comes into the gas, for the path up to
            // the first, and where it comes back down into it after a sample above it all (which would otherwise leave the gas it
            // passes before the next unlit)
            bool now = !got || (empty && abs(a.q.z) < 4.0);
            for (int guard = 0; guard < 2000 && (now || next <= S + dS); guard++) {
                float f = now ? 0.0 : saturate((next - S) / dS);
                tau += L * (f - f0) * mix(a.thick, b.thick, 0.5 * (f + f0));
                if (got) lightBit(a, b, f0, f, tau, d, dc, mk, col, u, em, tr);   // (the path since the last sample, or node)
                tau = 0.0; f0 = f;
                if (abs(mix(a.q.z, b.q.z, f)) >= 4.0) {   // (above all the gas, layer: none to sample. The trace keeps room
                    d = 0.0; mk = 0.0; dc = 0.0; empty = true;   // for the most the disc can swell, so many fall here)
                } else {   // take a sample
                    float3 q = float3(a.q.x + f * turnBy, mix(a.q.yz, b.q.yz, f));
                    float size = max(mix(a.foot, b.foot, f), GAP * length(c.v) / float(M) / dS);
                    // (spread over 3 × 3 pixels, the picture is averaged over them again, so the eddies needn't be sharper than that)
                    float2 fray = sharp ? eddy(q, mix(a.back, b.back, f), size * (1.0 + (strata - 1.0) / 8.0), float4(w, length(c.v) / float(M) / dS / strata), u, eddies) : 0.0;
                    // the eddies carry the gas about, so the clouds' edges billow: by a quarter of their size (rms, at full strength). Much more
                    // and the mapping would fold the gas over on itself in places, which a flow can't do; seen edge on, the folds show as bright webs ...
                    float k = 0.25 / max(0.458 * SIGMA, 1e-3);   // (fray.x is 0.458 σ √WISP, rms)
                    q += float3(0.5 * HR, 0.125 * HR * q.y, 0.065) * (fray.x * k);
                    q.x += STALESIGN * kep(max(q.y, RIN)).x * u.stale.x;   // (a map made a frame ago: where the gas was then)
                    if (MARKS > 0.0 || LINES > 0.0) { float2 dm = densityMark(q.x, q.y, q.z, size, noise); d = dm.x; mk = dm.y; }
                    else d = density(q.x, q.y, q.z, size, noise);
                    // ... and make it lumpier, by a log-normal factor of mean 1. Where the gas is thin, at the clouds' edges, that tears it up
                    d *= exp(fray.x - 0.5 * fray.y);
                    dc = 0.75 * d * (1.0 - CORONA + 1.5 * CORONA * lamp(q.x, q.y, q.z, light) * corona(q, mix(a.when, b.when, f), u));
                    empty = false;
                }
                got = true;
                if (now) now = false; else next += spacing(tr);
            }
            tau += L * (1.0 - f0) * mix(a.thick, b.thick, 0.5 * (1.0 + f0));
            if (got && tr > 0.015) { lightBit(a, b, f0, 1.0, tau, d, dc, mk, col, u, em, tr); tau = 0.0; }   // (the rest of this bit of path)
            S += dS; a = b;
        }
    }
    tr = seen(tr);
}

// the ray through a pixel: position is the camera's; returns (p, p_t)
static inline float4 startRay(float2 px, float2 size, constant Uniforms &u) {   // px: in pixels, from the corner
    float2 scr = (px - 0.5 * size) / (0.5 * size.x); scr.y = -scr.y;
    float4 V = u.U0 + (u.E0 + scr.x * u.E1 + scr.y * u.E2) / sqrt(1.0 + u.view.x * u.view.x * dot(scr, scr));
    float L = u.K.w * (V.x + dot(u.K.xyz, V.yzw));
    return float4(V.yzw + L * u.K.xyz, L - V.x);
}

// Puts a piece in the record, or in the run for the overflow buffer; with no room left, lights it now, in front of what lies
// beyond (a frozen, coarser picture, that the renderer makes room to avoid)
// Neighbouring pixels sample different depths, and every TILE × TILE block of them covers the gas that much more finely.
#define TILE 3
#define NEAR0 1.5
#define NEAR1 3.5
#define SK0 1.2
#define SK1 2.0

static inline float depthOf(uint2 id) {
    const int order[9] = { 0, 5, 7, 4, 8, 2, 6, 1, 3 }, four[4] = { 0, 2, 3, 1 };
    uint k = id.y % TILE * TILE + id.x % TILE;
    return (float(TILE == 3 ? order[k] : TILE == 2 ? four[k] : 0) + 0.5) / float(TILE * TILE);
}
// how far the samples are spread over 3 × 3 pixels (above ½; the averaging that hides it reaches full by then)
static inline float sparse(constant Uniforms &u) { return smoothstep(24.0, 14.0, float(u.pace.x) / 16.0); }   // few samples a ray?
// 0 where a ray cuts straight through the disc, which a few samples do justice to, and 1 where it skims along
static inline float skims(thread const Pieces &ps, constant Uniforms &u) {
    float l = 0.0, near = 0.0;
    int2 at = 0; Piece s;
    for (int k = 0; k < 3 && nextPiece(ps, at, s); k++) {
        float3 a = float3(s.a[0], s.a[1], s.a[2]) / POS, b = float3(s.b[0], s.b[1], s.b[2]) / POS;
        l = max(l, distance(a, b) / max(abs(a.z - b.z), 1e-3));
        // … and 1 for gas so near that its finest detail (0.4 % of r) spans many pixels: sharing costs no sharpness there
        float za = a.z / (hr(length(a)) * length(a)), zb = b.z / (hr(length(b)) * length(b)), low = za * zb < 0.0 ? 0.0 : min(abs(za), abs(zb));
        near = max(near, smoothstep(3.2, 2.4, low) * smoothstep(NEAR0, NEAR1, 0.004 * length(a) * float(u.size.x) / (2.0 * u.view.x * max(distance(0.5 * (a + b), u.C.xyz), 0.01))));
        if (k == 0 && distance(a, b) < 2.0 * HR * length(a)) l = 0.0;
    }
    return max(near, smoothstep(SK0, SK1, l));
}
// The finest eddies, too, need the samples spread: with them further apart along the ray than the eddies are long, the light would add
// up a few unrelated slices through them (and through these flat eddies, cut at a slant, the slices show, as rows of scales). Spread over
// 3 × 3 pixels, nine times as many depths are seen, at the cost of a pixel's sharpness. q.v.: the samples' spacing (see node's rate)
// What of that depends on the ray alone (how it skims along the disc, and how fine the eddies are along it, for one sample per M of
// path) is worked out as it is traced, and kept in its record: every frame, then, needs only that, and not its pieces
static inline uint spreadOf(thread const Pieces &ps, constant Uniforms &u) {
    float c = 0.0;
    int2 at = 0; Piece s;
    if (WISP > 0.0) for (int k = 0; k < 3 && nextPiece(ps, at, s); k++) {
        float3 a = float3(s.a[0], s.a[1], s.a[2]) / POS, b = float3(s.b[0], s.b[1], s.b[2]) / POS, m = 0.5 * (a + b);
        float r = length(m), zeta = m.z / (hr(r) * r);
        if (abs(zeta) > 3.0 * swellRange(r).y || r < 1.0 || r > ROUT) continue;
        float gap = HR * sqrt(r * r + 9.0) * max(exp(0.5 * (unpackFoot(s.foot & 255u) + unpackFoot(s.foot >> 8))), 1.0) / BASE;   // M between samples, at one an M
        c = max(c, gap / along(float3(atan2(m.y, m.x) + u.view.w, r, zeta), normalize(b - a), u));
    }
    return uint(saturate(skims(ps, u)) * 65535.0 + 0.5) | uint(as_type<ushort>(half(min(c, 6e4)))) << 16;
}
static inline float spread(device const Rec &rec, constant Uniforms &u) {
    float sk = float(rec.spread & 65535u) / 65535.0, c = float(as_type<half>(ushort(rec.spread >> 16)));
    return max(sparse(u) * sk, WISP > 0.0 ? smoothstep(0.7, 1.4, c / (float(u.pace.x) / 16.0)) : 0.0);
}
// Lights pieces now, as the rays are traced: those that find no room left (out of line: it is seldom needed, and inlined it would
// be most of the trace's code, which slowed every ray by half)
__attribute__((noinline)) static void lightNow(thread const Point *p, int n, float pt, float jit, float pixa, constant Uniforms &u, constant float *rad, constant float4 *col,
                                               texture3d<float> noise, texture3d<float> light, texture3d<float> eddies, texture2d<float> deep, texture2d<float> swell, thread float3 &em, thread float &tr) {
    march<true>(just(p, n), pt, jit, 12, pixa, u, rad, col, noise, light, eddies, deep, swell, false, 1.0, em, tr);
}
// Puts a run of points in the overflow buffer, keeping its last in hand for the next run to start from (the next piece may begin there).
// With no room left, lights its pieces now, in front of what lies beyond (a frozen, coarser picture, that the renderer makes room to avoid)
static void flush(thread Rec &rec, thread Point *buf, thread int &nb, thread int &chunks, thread bool &full, thread bool &fresh, device Point *pool, device atomic_uint &used, uint room,
                  float pt, float jit, float pixa, constant Uniforms &u, constant float *rad, constant float4 *col, texture3d<float> noise, texture3d<float> light, texture3d<float> eddies, texture2d<float> deep, texture2d<float> swell, thread float3 &em, thread float &tr) {
    fresh = false;
    uint at0 = atomic_fetch_add_explicit(&used, uint(nb), memory_order_relaxed);
    if (!full && at0 + uint(nb) <= room) { for (int i = 0; i < nb; i++) pool[at0 + uint(i)] = buf[i]; rec.more[chunks++] = at0 * 16u + uint(nb); buf[0] = buf[nb - 1]; nb = 1; }
    else { full = true; lightNow(buf, nb, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr); nb = 0; }
}
static void keep(Path h, thread Rec &rec, thread Point *buf, thread int &nb, thread int &chunks, thread bool &full, thread bool &fresh, device Point *pool, device atomic_uint &used, uint room,
                 float pt, float jit, float pixa, constant Uniforms &u, constant float *rad, constant float4 *col, texture3d<float> noise, texture3d<float> light, texture3d<float> eddies, texture2d<float> deep, texture2d<float> swell, thread float3 &em, thread float &tr) {
    Point a = startOf(h), b = endOf(h);
    bool joins = false;
    if (!full && chunks < RUNS) {
        joins = nb > 0 && same(buf[nb - 1], a);
        if (nb + (joins ? 1 : 2) > CHUNK) {
            flush(rec, buf, nb, chunks, full, fresh, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);
            joins = nb > 0 && same(buf[nb - 1], a);
        }
    }
    if (full || chunks == RUNS) { Point two[2] = { a, b }; lightNow(two, 2, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr); return; }
    if (joins) { buf[nb - 1].len = a.len; buf[nb - 1].from = 1; } else buf[nb++] = a;
    buf[nb++] = b; fresh = true;
}

// The least gas there can be at each height, the disc as thin (lo) or as swollen (hi) as it can get there, whichever leaves less at
// that height: the swollen profile near the midplane, the thin one above the height zs where they cross. Taken whole, as one or the
// other, a ray could pass both a swollen patch low down and a thin one higher up, and meet less than either: in a strongly swollen
// disc (SWELL 0.5), rays stopped there with light still coming through, as dark bands and slivers along the orbit. Counted only
// below 2.8 thicknesses, where the gas the shading draws (layer) is the profile itself; above that it fades out by 4.
static inline float crossover(float lo, float hi) {   // zs, in H, where the two profiles cross (fall: Gaussian, then exponential past 2)
    float L = log(hi / lo);
    if (L < 1e-4) return 1e9;   // (the same)
    float zs = sqrt(2.0 * L / (1.0 / (lo * lo) - 1.0 / (hi * hi)));
    if (zs > 2.0 * lo) {   // past 2 thin thicknesses: exp(2 − 2z/lo)/lo = exp(−z²/2hi²)/hi
        float k = 0.5 / (hi * hi), q = 4.0 / (lo * lo) - 4.0 * k * (2.0 + L);
        zs = q > 0.0 ? (2.0 / lo - sqrt(q)) / (2.0 * k) : 2.8 * lo;
    }
    return min(zs, 2.8 * lo);
}
static inline float leastBelow(float z, float lo, float hi, float zs) {   // the column of the least profile between 0 and z, signed
    float a = abs(z), c = below(min(min(a, zs) / hi, 2.8)) - 0.5;
    if (a > zs) c += below(min(a / lo, 2.8)) - below(min(zs / lo, 2.8));
    return z < 0.0 ? -c : c;
}
// The share of the column a step meets per unit of its length, its height going from z0 to z1 and on to z2 in two equal stretches:
// that times the length and the depth top to bottom is the optical depth it meets, at the least. Each stretch's share is the column
// between its ends' heights over the height it climbs; one that hardly climbs meets the profile where it is. H: the smooth disc's.
static inline float crossing(float z0, float z1, float z2, float H, float2 wr) {
    float zs = crossover(wr.x, wr.y);
    float2 a = float2(z0, z1) / H, b = float2(z1, z2) / H, d = b - a, s;
    for (int i = 0; i < 2; i++) {
        float m = 0.5 * (a[i] + b[i]);
        s[i] = abs(d[i]) > 1e-3 ? abs(leastBelow(b[i], wr.x, wr.y, zs) - leastBelow(a[i], wr.x, wr.y, zs)) / abs(d[i])
                                : min(layer(m / wr.x) / wr.x, layer(m / wr.y) / wr.y);
    }
    return 0.5 * (s.x + s.y) / H;
}
kernel void traceRays(constant Uniforms &u [[buffer(0)]], device Rec *recs [[buffer(1)]], device float4 *dirs [[buffer(2)]],
                      constant float *rad [[buffer(3)]], constant float4 *col [[buffer(4)]], texture3d<float> noise [[texture(0)]], texture3d<float> eddies [[texture(1)]], texture3d<float> light [[texture(2)]], texture2d<float> deep [[texture(6)]], texture2d<float> swell [[texture(8)]],
                      device Point *pool [[buffer(5)]], device atomic_uint &used [[buffer(6)]], constant uint &room [[buffer(7)]],
                      uint2 gid [[thread_position_in_grid]]) {
    uint2 px = gid + uint2(0, u.size.z);
    uint at = px.y * u.size.x + px.x;
    float2 size = float2(u.size.xy);
    float2 c0 = float2(px) + 0.5;
    float4 P = startRay(c0, size, u);
    float3 x = u.C.xyz, p = P.xyz; float pt = P.w, pixa = 2.0 * u.view.x / size.x, jit = 0.5;
    // The pixel's beam of light, as in the film's renderer (James, von Tunzelmann, Franklin & Thorne 2015): how the ray changes from one
    // pixel to the next, across (1) and down (2), in position, momentum and p_t, carried along with it (Heun's method, on the steps the
    // ray itself takes). From it, how wide a stretch of gas each pixel sees, wherever it is.
    float4 P1 = 2.0 * (startRay(c0 + float2(0.25, 0.0), size, u) - startRay(c0 - float2(0.25, 0.0), size, u));
    float4 P2 = 2.0 * (startRay(c0 + float2(0.0, 0.25), size, u) - startRay(c0 - float2(0.0, 0.25), size, u));
    float3 dx1 = 0.0, dp1 = P1.xyz, dx2 = 0.0, dp2 = P2.xyz; float dq1 = P1.w, dq2 = P2.w;

    Rec rec;
    float3 em = 0.0; float tr = 1.0;       // light from beyond the recorded pieces
    Point buf[CHUNK]; int nb = 0, chunks = 0; bool full = false, fresh = false;   // the next run for the overflow buffer; no more room there; pieces in it not yet kept
    for (int c = 0; c < RUNS; c++) rec.more[c] = 0;
    Path h; bool open = false; float3 vo = 0.0;   // vo: the velocity where the piece began
    float2 jetAge = 0.0;   // (the jets' light's mean age: see jetFlicker)
    float tau = 0.0, rPrev = 0.0, T = 0.0;   // T: coordinate time since the camera's moment (negative: earlier)
    float3 jet = 0.0;
    bool esc = false, fall = u.film.z > 0.5;
    Geo g = geo(x, p, pt);
    // Rays winding round a fast-spinning hole only get faster. By this speed the gas they pass is too redshifted to see; any
    // sooner, and the disc would end in a jagged edge there.
    float vmax = g.r > RH ? 800.0 : 30.0;
    if (fall) vmax = max(vmax, 30.0 * max(1.0, dot(g.v, g.v)));

    for (int i = 0; i < 500; i++) {
        float r = g.r, v2 = dot(g.v, g.v);
        // Traced back in time, light only approaches the horizon from outside; from a camera inside every ray heads out,
        // and those that creep up to the horizon without crossing it lead nowhere we can see.
        if ((r < RH * 1.04 && r < rPrev) || v2 > vmax) break;
        if (r < RH && RH - r < 0.01) {
            float zr = x.z / r, rdot = (r * dot(x, g.v) + A * A * zr * g.v.z) / (r * r + A * A * zr * zr);
            if (rdot < 3.3 * (RH - r) * clamp(sqrt(v2), 0.05, 1.0)) break;
        }
        if (r > RESC && r > rPrev && i > 0) { esc = true; break; }   // (heading out: a camera can be further than that)
        rPrev = r;

        bool far = r > ROUT + 2.0;
        float dt;
        if (far) dt = min(0.3 * r, r - (ROUT + 1.0)) / max(sqrt(v2), 1e-3);
        else {
            // (far out, where the bending is slight, steps a fixed fraction of r: a ray crossing a disc 1000 M across took hundreds of 3 M steps)
            dt = min(max(STEPMAX, 0.08 * r), max(r < RH ? 0.1 : 0.025, NSTEP * abs(r - RH)));
            if (g.r > RH) dt = max(dt, 0.2 * smoothstep(20.0, 60.0, v2));   // (by then they go round in near-circles, which takes no care)
            dt /= max(sqrt(v2), fall ? 0.05 : 1.0);   // those are distances, and rays speed up as they plunge
            if (fall) dt = min(dt, 0.2 * length(p) / max(length(g.a), 1e-6));   // a slow ray can still be bending hard
        }

        // 4th-order Runge–Kutta; the derivative at the end is the next step's first
        Geo g2 = geo(x + 0.5 * dt * g.v, p + 0.5 * dt * g.a, pt);
        Geo g3 = geo(x + 0.5 * dt * g2.v, p + 0.5 * dt * g2.a, pt);
        Geo g4 = geo(x + dt * g3.v, p + dt * g3.a, pt);
        float3 x1 = x + dt / 6.0 * (g.v + 2.0 * (g2.v + g3.v) + g4.v), p1 = p + dt / 6.0 * (g.a + 2.0 * (g2.a + g3.a) + g4.a);
        Geo g1 = geo(x1, p1, pt);
        float T1 = T + dt / 6.0 * (g.dt + 2.0 * (g2.dt + g3.dt) + g4.dt);
        if (JETON > 0.0) { float dim = exp(-min(tau, 30.0)); float2 a = 0.0; jet += dim * jetLight(x, x1, p, p1, pt, T, T1, a); jetAge += dim * a; }   // (dimmed by the gas the ray has gone through)
        float3 ex1 = dx1, ex2 = dx2;   // (the beam where the step began)
        {   // (all the way out: where it ends up in the sky, too, depends on it)
            float3 ax, ap, bx, bp;
            dgeo(x, p, pt, g, dx1, dp1, dq1, ax, ap); dgeo(x1, p1, pt, g1, dx1 + dt * ax, dp1 + dt * ap, dq1, bx, bp);
            dx1 += 0.5 * dt * (ax + bx); dp1 += 0.5 * dt * (ap + bp);
            dgeo(x, p, pt, g, dx2, dp2, dq2, ax, ap); dgeo(x1, p1, pt, g1, dx2 + dt * ax, dp2 + dt * ap, dq2, bx, bp);
            dx2 += 0.5 * dt * (ax + bx); dp2 += 0.5 * dt * (ap + bp);
        }

        // the part of this step, ta to tb, within 4 H of the midplane (H as swollen as the disc can get there, swellRange, over 1.15:
        // above 4/1.15 of its thickness lies under 0.1% of a patch's gas, and a thin disc's swellings, under 1.15×, need no more room
        // than it had. All of it, 1.15× more, cost 15% more tracing and 10% more shading, for the same picture)
        float ba = 4.0 / 1.15 * swellRange(r).y * hr(r) * r, bz = 4.0 / 1.15 * swellRange(g1.r).y * hr(g1.r) * g1.r,
              qa = abs(x.z) - ba, qb = abs(x1.z) - bz, ta = 0.0, tb = 1.0;
        bool crossed = x.z * x1.z < 0.0, in = !far && (qa < 0.0 || qb < 0.0 || crossed) && min(r, g1.r) < ROUT;
        if (in) {
            if (qa > 0.0) ta = qa / (qa - (sign(x.z) * x1.z - bz));
            if (qb > 0.0) tb = 1.0 - qb / (qb - (sign(x1.z) * x.z - ba));
            float3 D = x1 - x, E = p1 - p;
            float3 c2 = 3.0 * D - dt * (2.0 * g.v + g1.v), c3 = dt * (g.v + g1.v) - 2.0 * D;
            float3 e2 = 3.0 * E - dt * (2.0 * g.a + g1.a), e3 = dt * (g.a + g1.a) - 2.0 * E;
            tb = max(ta, tb);
            if (!open) {
                open = true; h.len = 0.0; vo = g.v + ta * (g1.v - g.v);
                h.xa = x + ta * (dt * g.v + ta * (c2 + ta * c3)); h.pa = p + ta * (dt * g.a + ta * (e2 + ta * e3));
                h.fa = beamOf(mix(ex1, dx1, ta), mix(ex2, dx2, ta), vo, h.xa, u.C.xyz, pixa); h.ta = mix(T, T1, ta);
            }
            h.len += (tb - ta) * dt;
            h.xb = x + tb * (dt * g.v + tb * (c2 + tb * c3)); h.pb = p + tb * (dt * g.a + tb * (e2 + tb * e3));
            h.fb = beamOf(mix(ex1, dx1, tb), mix(ex2, dx2, tb), mix(g.v, g1.v, tb), h.xb, u.C.xyz, pixa); h.tb = mix(T, T1, tb);
            // (taken at this step's own middle, in the gas: the piece's middle, h.xa to h.xb, can lie far inwards of it on a long piece,
            // where the disc is thinner, and its depth per M much greater)
            float tm = 0.5 * (ta + tb); float3 m = x + tm * (dt * g.v + tm * (c2 + tm * c3)); float rm = max(length(m), 0.5);
            // (as little as there can be: the disc as thin or as swollen as it can get there, whichever leaves less here. Where it
            // swells its gas is spread higher and thinner, and taken as the smooth disc, the light would seem used up early, leaving
            // the gas behind undrawn: dark wedges cut along the steps)
            // The gas's profile is followed across the step, not taken at its middle: through the step's two halves, its height going
            // straight from end to end of each, the depth they pass is the share of the column between those heights. Taken at the
            // middle, a step across the midplane counted the densest gas all the way through, ~1.6× what is there, and in a thick,
            // swollen disc rays stopped with light still coming through: dark specks where the gas behind went undrawn.
            float hm = hr(rm) * rm; float2 wr = swellRange(rm);
            float za = x.z + ta * (dt * g.v.z + ta * (c2.z + ta * c3.z)), zb = x.z + tb * (dt * g.v.z + tb * (c2.z + tb * c3.z));
            float len = (tb - ta) * dt, share = crossing(za, m.z, zb, hm, wr);
            tau += depth(rm) * share * funnel(m, rm) * min(len, 4.0 * wr.y * hm);
            // Too long now: end the piece exactly where it got too long (found by halving), and go on with a new one from there. Ended at
            // the end of the step instead, the next pixel's ray, a step's length different, would be cut into pieces somewhere else,
            // and the small errors of the cubics change where that changes: sharp-edged arcs across the gas, fixed on the screen.
            float3 vb = mix(g.v, g1.v, tb); float rb = mix(r, g1.r, tb);
            if (tooLong(h.xa, h.pa, vo, h.xb, h.pb, vb, rb, fall)) {   // (also in the step it leaves the gas in)
                float lo = ta, hi = tb;
                for (int k = 0; k < 10; k++) {
                    float t = 0.5 * (lo + hi);
                    if (tooLong(h.xa, h.pa, vo, x + t * (dt * g.v + t * (c2 + t * c3)), p + t * (dt * g.a + t * (e2 + t * e3)), mix(g.v, g1.v, t), mix(r, g1.r, t), fall)) hi = t; else lo = t;
                }
                float sc = hi; float3 xs = x + sc * (dt * g.v + sc * (c2 + sc * c3)), ps = p + sc * (dt * g.a + sc * (e2 + sc * e3)), vs = mix(g.v, g1.v, sc);
                float fs = beamOf(mix(ex1, dx1, sc), mix(ex2, dx2, sc), vs, xs, u.C.xyz, pixa);
                float ts = mix(T, T1, sc);
                Path q = h; q.xb = xs; q.pb = ps; q.fb = fs; q.tb = ts; q.len = h.len - (tb - sc) * dt;
                if (q.len >= 1e-3) keep(q, rec, buf, nb, chunks, full, fresh, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);
                if (tau > TAUSTOP || tr < 0.005) { open = false; break; }
                h.xa = xs; h.pa = ps; h.fa = fs; h.ta = ts; vo = vs; h.len = (tb - sc) * dt;
            }
        }
        // close the piece when it leaves the gas (or, in one long step, has got too long again)
        if (open && (!in || tb < 1.0 || tooLong(h.xa, h.pa, vo, h.xb, h.pb, mix(g.v, g1.v, tb), mix(r, g1.r, tb), fall))) {
            if (h.len >= 1e-3) keep(h, rec, buf, nb, chunks, full, fresh, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);
            open = false;
            if (tau > TAUSTOP || tr < 0.005) break;   // (even a thin patch of cloud stops all the light by then)
        }
        x = x1; p = p1; g = g1; T = T1;
    }
    if (open) keep(h, rec, buf, nb, chunks, full, fresh, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);
    if (fresh) flush(rec, buf, nb, chunks, full, fresh, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);
    rec.spread = spreadOf(of(rec, pool), u);
    for (int i = 0; i < 3; i++) rec.em[i] = half(min(em[i], 6e4));
    rec.tr = half(tr);
    for (int i = 0; i < 3; i++) rec.jet[i] = half(min(jet[i], 6e4));
    rec.pad = half(jetAge.y > 0.0 ? min(jetAge.x / jetAge.y, 6e4) : 0.0);
    recs[at] = rec;
    if (esc) {
        // the direction, and how it changes a pixel across and down: exact, from the beam (where the neighbours' rays end up says
        // the same only where they end up nearby, which near the shadow's edge and the rings round it they don't)
        float lp = length(p); float3 d = farField(x, g.v), j1 = (dp1 - dot(dp1, d) * d) / lp, j2 = (dp2 - dot(dp2, d) * d) / lp;
        float3x3 R = float3x3(float3(u.view.z, u.view.y, 0.0), float3(-u.view.y, u.view.z, 0.0), float3(0.0, 0.0, 1.0));   // (turned with the sky)
        d = R * d; j1 = R * j1; j2 = R * j2;
        float3 e1 = skyE1(d), e2 = cross(d, e1);
        half4 J = half4(clamp(float4(dot(j1, e1), dot(j1, e2), dot(j2, e1), dot(j2, e2)) / pixa, -6e4, 6e4));
        dirs[at] = float4(octIn(d), as_type<float>(J.xy), as_type<float>(J.zw));
    } else dirs[at] = float4(9.0, 0.0, 0.0, 0.0);   // (none)
}


// The hot flow's rays (HOT = 1): transfer of Stokes I, Q, U, as brightness temperatures (10⁹ K), along the whole ray, done again every
// frame (the flow turns, and the hotspot orbits). Each step between samples: α exponential along it (log-mean Δτ), S linear in τ,
// integrated exactly (KerrPhysics Transfer). The record's light is the result; no pieces, and no sky behind it.
kernel void traceHot(constant Uniforms &u [[buffer(0)]], device Rec *recs [[buffer(1)]], device float4 *dirs [[buffer(2)]],
                     texture3d<float> noise [[texture(1)]], texture2d<float> flow [[texture(3)]], constant Flow &fl [[buffer(8)]], device const float *rowMean [[buffer(9)]],
                     texture2d<float> deepD [[texture(6)]], texture2d<float> deepB [[texture(7)]], uint2 gid [[thread_position_in_grid]]) {
    uint2 px = gid + uint2(0, u.size.z);
    uint at = px.y * u.size.x + px.x;
    float2 size = float2(u.size.xy), c0 = float2(px) + 0.5;
    float4 P = startRay(c0, size, u);
    float3 x = u.C.xyz, p = P.xyz; float pt = P.w;
    Geo g = geo(x, p, pt);
    // κ of the screen's right and up axes, ⊥ this ray in the camera's frame
    float2 kc1 = 0.0, kc2 = 0.0;
    if (POL > 0.0) {
        float2 scr = (c0 - 0.5 * size) / (0.5 * size.x); scr.y = -scr.y;
        float us = u.view.x, nn = sqrt(1.0 + us * us * dot(scr, scr));
        float4 n = (u.E0 + scr.x * u.E1 + scr.y * u.E2) / nn, k = u.U0 + n;
        float4 f1 = u.E1 / us - (scr.x * us / nn) * n, f2 = u.E2 / us - (scr.y * us / nn) * n;
        f2 -= dot(f1, f2) == 0.0 ? 0.0 : 0.0;   // (Minkowski-orthogonal in the camera frame already, up to the pixel's own tilt)
        float l1 = sqrt(max(1.0 - scr.x * scr.x * us * us / (nn * nn), 1e-6)), l2 = sqrt(max(1.0 - scr.y * scr.y * us * us / (nn * nn), 1e-6));
        kc1 = kappaWP(x, g.r, k, f1 / l1); kc2 = kappaWP(x, g.r, k, f2 / l2);
    }
    float3 I = 0.0; float clear = 1.0, aPrev = -1.0, hPrev = 0.0, T = 0.0, rPrev = 0.0, tPrev = 0.0; float3 sPrev = 0.0, xPrev = x, pPrev = p;
    float rot = 0.0, rvPrev = 0.0;   // (Q, U)'s Faraday turn from the camera to here
    float nHot = 0.0, nEnter = 0.0, nStep = 0.0;   // (HOTCOUNT: calls of hot(), entries from empty space, steps)
    for (int i = 0; i < 1500; i++) {
        float r = g.r, v2 = dot(g.v, g.v);
        if ((r < RH * 1.02 && r < rPrev) || v2 > 800.0 || (r > RESC && r > rPrev && i > 0)) break;
        nStep += 1.0;
        rPrev = r;
        float dt = r > HOTRMAX + 2.0 ? min(0.3 * r, max(r - HOTRMAX - 1.0, 0.5)) / max(sqrt(v2), 1e-3) : min(HOTSTEP * r + 0.02, max(0.025, NSTEP * abs(r - RH))) / max(sqrt(v2), 1.0);
        if (aPrev > 0.0) dt = min(dt, max(1.0 / aPrev, 0.01));   // each step's optical depth near one where the flow is dense
        if (RJET > 0.0 && r < HOTRMAX + 2.0 && abs(x.z) > 0.4 * JZ0 && length(x.xy) < 1.5 * jetWall(abs(x.z)))
            dt = min(dt, 0.15 * jetWall(abs(x.z)) / max(sqrt(v2), 1.0));   // (in the jets: steps a fraction of their width, or their edge shows the steps)
        if (r < HOTRMAX + 2.0 && NOHOT == 0.0) {
            HotOut h = hot(x, p, pt, float4(g.dt, g.v), r, T, u.film.w, kc1, kc2, noise, flow, fl, rowMean, u.view.w, deepB, deepD); nHot += 1.0;
            // light from here is turned by all the plasma between here and the camera; and within one step, by a turn of more than a
            // radian or so, its own parts cancel (Burn 1966): depolarised by sin(Δ/2)/(Δ/2)
            float dRot = 0.5 * (rvPrev + h.rv) * hPrev; rot += dRot; rvPrev = h.rv;
            float burn = abs(dRot) > 1e-3 ? abs(sin(0.5 * dRot) / (0.5 * dRot)) : 1.0;
            float2 quT = burn * float2(cos(rot) * h.qu.x - sin(rot) * h.qu.y, sin(rot) * h.qu.x + cos(rot) * h.qu.y);
            float3 src = float3(h.tb, h.tb * quT);
            float dtau = 0.0; bool entering = false;
            if (aPrev > 0.0 && h.alpha > 0.0) {
                float q = h.alpha / aPrev;
                dtau = hPrev * (abs(q - 1.0) < 1e-3 ? 0.5 * (aPrev + h.alpha) : (h.alpha - aPrev) / log(q));
            } else if (aPrev == 0.0 && h.alpha > 0.0 && 0.5 * hPrev * h.alpha < 0.02) {
                // Coming in from nothing, but thin across the step (Δτ < 0.02): where the edge falls within it can't show, so one step,
                // α rising linearly from 0 and S the sample's (∫ S α dλ = S Δτ): the 13 extra samples below only for opaque edges
                float d = 0.5 * hPrev * h.alpha, e = exp(-d);
                I += clear * src * (1.0 - e); clear *= e;
                entering = true;
            } else if (aPrev == 0.0 && h.alpha > 0.0) {
                // Coming in from nothing: where it starts (by halving), and rising from 0 there across the rest of the step. Light from an
                // opaque edge is the surface's, not wherever this sample fell inside it (that drew a sawtooth along the jets).
                float lo = 0.0, hi = 1.0; float3 edge = src;
                for (int b = 0; b < 6; b++) {
                    float sm = 0.5 * (lo + hi); float3 xm = mix(xPrev, x, sm);
                    HotOut hm = hot(xm, mix(pPrev, p, sm), pt, float4(g.dt, g.v), rKS(xm), mix(tPrev, T, sm), u.film.w, kc1, kc2, noise, flow, fl, rowMean, u.view.w, deepB, deepD);
                    if (hm.alpha > 0.0) { hi = sm; edge = float3(hm.tb, hm.tb * turn(hm.qu, rot)); } else lo = sm;
                }
                // … then across the layer from there to this sample in 8 steps: where the medium turns opaque within a fraction of a step,
                // one straight line from 0 put the surface in the wrong place
                float aP = 0.0; float3 sP = edge;
                for (int b = 1; b <= 8 && clear > 0.004; b++) {
                    float sm = hi + (1.0 - hi) * float(b) / 8.0; float3 xm = mix(xPrev, x, sm);
                    HotOut hm = b == 8 ? h : hot(xm, mix(pPrev, p, sm), pt, float4(g.dt, g.v), rKS(xm), mix(tPrev, T, sm), u.film.w, kc1, kc2, noise, flow, fl, rowMean, u.view.w, deepB, deepD);
                    float3 sm3 = float3(hm.tb, hm.tb * turn(hm.qu, rot));
                    float d = (1.0 - hi) / 8.0 * hPrev * 0.5 * (aP + hm.alpha), e = exp(-d);
                    I += clear * 0.5 * (sP + sm3) * (1.0 - e); clear *= e;
                    aP = hm.alpha; sP = sm3;
                }
                entering = true; nEnter += 1.0;   // (done: nothing more for this step)
            }
            if (clear < 0.004) { clear = 0.0; break; }
            if (dtau > 0.0 && !entering) {
                float e = exp(-dtau);
                // S linear in τ across the step, exactly, thin or thick (∫ S e^−τ dτ): thick, it is the near end's S that is seen.
                // (An average weighted by α leant on the far end, the deeper sample, wherever α grows inwards: the jets' edges.)
                float lin = dtau > 1e-4 ? (1.0 - e * (1.0 + dtau)) / dtau : 0.5 * dtau; I += clear * (sPrev * (1.0 - e) + (src - sPrev) * lin);
                clear *= e;
                if (clear < 0.004) { clear = 0.0; break; }
            }
            aPrev = h.alpha; sPrev = src; hPrev = dt; xPrev = x; pPrev = p; tPrev = T;
        }
        Geo g2 = geo(x + 0.5 * dt * g.v, p + 0.5 * dt * g.a, pt);
        Geo g3 = geo(x + 0.5 * dt * g2.v, p + 0.5 * dt * g2.a, pt);
        Geo g4 = geo(x + dt * g3.v, p + dt * g3.a, pt);
        T += dt / 6.0 * (g.dt + 2.0 * (g2.dt + g3.dt) + g4.dt);
        x += dt / 6.0 * (g.v + 2.0 * (g2.v + g3.v) + g4.v); p += dt / 6.0 * (g.a + 2.0 * (g2.a + g3.a) + g4.a);
        g = geo(x, p, pt);
    }
    Rec rec;
    for (int c = 0; c < RUNS; c++) rec.more[c] = 0;
    rec.spread = 0;
    if (HOTCOUNT > 0.0) I = float3(nStep, nHot, nEnter);
    if (NOHOT > 0.0) I = float3(T + x.x + x.y + x.z, nStep, 0.0) * 1e-6;   // (keeps the geodesics live when timing them alone)
    for (int c = 0; c < 3; c++) rec.em[c] = half(clamp(I[c], -6e4, 6e4));
    rec.tr = half(0.0); rec.jet[0] = rec.jet[1] = rec.jet[2] = rec.pad = 0;
    recs[at] = rec;
    dirs[at] = float4(9.0, 0.0, 0.0, 0.0);
}

// ─────────────────────────── the sky ───────────────────────────
// The real sky (from the Rust renderer's shade.frag): the Milky Way from NASA's Deep Star Maps, and 112,787 stars of the HYG
// catalogue as true points. The simulation's axes are turned to equatorial (ICRS) ones so the galactic centre sits beside the hole.
struct SkyParams {
    float4 rot[3];        // simulation axes → equatorial, as rows
    float ct[64];         // colour temperature of a Milky Way texel from ln(b/r): ln T at ctx.x … ctx.y
    float2 ctx;
    float starGain, galGain;
};
constant int GRID = 128, SLOTS = 16;   // as KerrPhysics Stars
static inline float3 cubeDir(int face, float2 uv) {
    float s = (face & 1) == 0 ? 1.0 : -1.0; int ax = face >> 1;
    float3 v = ax == 0 ? float3(s, uv) : ax == 1 ? float3(uv.y, s, uv.x) : float3(uv, s);
    return normalize(v);
}
static inline float2 equirect(float3 d) { return float2(0.5 - atan2(d.y, d.x) / (2.0 * M_PI_F), 0.5 - asin(clamp(d.z, -1.0, 1.0)) / M_PI_F); }
static inline float colourTemperature(float3 c, constant SkyParams &k) {
    float x = log(max(c.b, 1e-6) / max(c.r, 1e-6)), f = clamp((x - k.ctx.x) / (k.ctx.y - k.ctx.x), 0.0, 1.0) * 63.0;
    int i = min(int(f), 62);
    return exp(mix(k.ct[i], k.ct[i + 1], f - float(i)));
}
// jx, jy: how the direction changes per pixel; g: the camera's shift; star: pixels per reference pixel
static float3 sky(float3 d0, float3 jx0, float3 jy0, float g, float pixa, float star, texture2d<float> galaxy, texture2d<float> stars,
                  constant float4 *col, constant SkyParams &k) {
    float3x3 M = transpose(float3x3(k.rot[0].xyz, k.rot[1].xyz, k.rot[2].xyz));
    float3 d = normalize(M * d0), dX = M * jx0, dY = M * jy0;
    float gxx = dot(dX, dX), gyy = dot(dY, dY), gxy = dot(dX, dY);
    // Solid angle of sky per pixel; its inverse is the lensing magnification. On a fold (each Einstein ring) the point magnification
    // diverges, but averaged over a pixel it stays finite, growing as pixel^−½: the floor caps it at 80, in that range.
    float det = max(gxx * gyy - gxy * gxy, pixa * pixa * pixa * pixa / 6400.0);
    // Unresolved Milky Way: surface brightness is conserved, and each texel shifts as a blackbody of its own colour temperature
    constexpr sampler gs(filter::linear, mip_filter::linear, s_address::repeat, t_address::clamp_to_edge);
    float2 uv = equirect(d), ux = equirect(d + dX) - uv, uy = equirect(d + dY) - uv;
    ux.x = fract(ux.x + 0.5) - 0.5; uy.x = fract(uy.x + 0.5) - 0.5;
    float3 gal = galaxy.sample(gs, uv, gradient2d(ux, uy)).rgb;
    float T = colourTemperature(gal, k);
    float3 rgb = max(gal * k.galGain * (XYZ2RGB * bb(g * T, col)) / max(XYZ2RGB * bb(T, col), 1e-30), 0.0);
    // Catalogue stars are points: lensing magnifies their flux, not their size
    float3 ad = abs(d); int face; float2 fuv;
    if (ad.x >= ad.y && ad.x >= ad.z) { face = d.x > 0.0 ? 0 : 1; fuv = d.yz / ad.x; }
    else if (ad.y >= ad.z)            { face = d.y > 0.0 ? 2 : 3; fuv = d.zx / ad.y; }
    else                              { face = d.z > 0.0 ? 4 : 5; fuv = d.xy / ad.z; }
    int2 cell = clamp(int2(floor((fuv + 1.0) * 0.5 * float(GRID))), int2(0), int2(GRID - 1));
    float s2 = 0.72 * 0.72 * star * star + 1.0 / 12.0;   // point spread, in pixels², with the pixel's own footprint
    float3 xyz = 0.0;
    for (int i = 0; i < SLOTS; i++) {
        float4 s = stars.read(uint2(cell.x * SLOTS + i, face * GRID + cell.y));
        if (s.z < -90.0) break;
        float3 dl = cubeDir(face, (float2(cell) + s.xy) / float(GRID) * 2.0 - 1.0) - d;
        float ex = dot(dl, dX), ey = dot(dl, dY), px = (ex * gyy - ey * gxy) / det, py = (ey * gxx - ex * gxy) / det;   // offset, in pixels
        float q = (px * px + py * py) / (2.0 * s2);
        if (q < 9.0) xyz += exp(s.z - q) * bb(g * s.w, col) / bb(s.w, col).y;   // s.z: ln flux; s.w: temperature
    }
    return rgb + max(XYZ2RGB * xyz, 0.0) * k.starGain / (2.0 * M_PI_F * s2 * sqrt(det));
}

// ─────────────────────────── the picture ───────────────────────────
// The picture boiled down to a small map of the gas's light, and per cell the sums the exposure meter needs.
kernel void reduce(texture2d<float> hdr [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], device float2 *sums [[buffer(0)]],
                   constant Uniforms &u [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    uint2 dim = uint2(out.get_width(), out.get_height()), lo = id * u.size.xy / dim, hi = max((id + 1) * u.size.xy / dim, lo + 1);
    float3 c = 0.0; float2 s = 0.0;
    for (uint y = lo.y; y < hi.y; y++) for (uint x = lo.x; x < hi.x; x++) {
        float4 t = hdr.read(uint2(x, y)); float Y = t.w / u.film.x;
        c += t.xyz; s += HOT > 0.0 ? float2(t.x, 0.0) : float2(Y * Y, Y);   // (the radio view: T_b's sum for its flux; no exposure to meter)
    }
    float n = float((hi.x - lo.x) * (hi.y - lo.y));
    out.write(float4(c / n, 1), id); sums[id.y * dim.x + id.x] = s / n;
}
// Lens glare: every bit of light spread over two lobes falling as 1/d³. Very smooth, so a small map will do.
kernel void haloMap(texture2d<float> src [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], constant Uniforms &u [[buffer(1)]],
                    uint2 id [[thread_position_in_grid]]) {
    uint2 dim = uint2(src.get_width(), src.get_height());
    float2 cell = 2.0 / float2(dim) * float2(1.0, float(u.size.y) / float(u.size.x));   // in half-widths of the frame
    float3 h = 0.0;
    for (uint y = 0; y < dim.y; y++) for (uint x = 0; x < dim.x; x++) {
        float2 d = (float2(x, y) - float2(id)) * cell; float d2 = dot(d, d), a = d2 + 0.0169, b = d2 + 0.1225;
        h += src.read(uint2(x, y)).xyz * (0.104 / (a * sqrt(a)) + 0.07 / (b * sqrt(b)));
    }
    out.write(float4(h * cell.x * cell.y / (2.0 * M_PI_F), 1), id);
}

// the sky direction's change to the neighbouring pixel on whichever side it is smoother

// (576 threads: the compiler then keeps fewer registers a thread, and more rays run at once to hide the field's texture reads. 384 by
// default; 576 shades 5% faster, 640 and above spill and are slower)
[[max_total_threads_per_threadgroup(576)]] kernel void shade(constant Uniforms &u [[buffer(0)]], device const Rec *recs [[buffer(1)]], constant float *rad [[buffer(3)]], constant float4 *col [[buffer(4)]],
                  texture3d<float> noise [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], texture3d<float> eddies [[texture(2)]], texture3d<float> light [[texture(3)]], texture2d<float> deep [[texture(6)]], texture2d<float> swell [[texture(8)]],
                  device const Point *pool [[buffer(5)]], uint2 id [[thread_position_in_grid]]) {
    uint W = u.size.x, H = u.size.y;
    device const Rec &rec = recs[id.y * W + id.x];
    Pieces ps = of(rec, pool);
    float sp = saturate(2.0 * spread(rec, u) - 1.0), pixa = 2.0 * u.view.x / float(W), jit = mix(0.5, depthOf(id), sp), pt = startRay(float2(id) + 0.5, float2(W, H), u).w;
    float3 xyz = 0.0; float Tr = 1.0;
    if ((rec.more[0] & 15u) != 0) march<false>(ps, pt, jit, float(u.pace.x) / 16.0, pixa, u, rad, col, noise, light, eddies, deep, swell, true, 1.0 + float(TILE * TILE - 1) * sp, xyz, Tr);
    xyz += Tr * float3(rec.em[0], rec.em[1], rec.em[2]) + jetFlicker(float(rec.pad), u) * float3(rec.jet[0], rec.jet[1], rec.jet[2]); Tr *= float(rec.tr);
    float3 rgb = min(max(XYZ2RGB * (xyz * u.film.x), 0.0), 6e4);
    if (HOT > 0.0) { out.write(float4(float3(rec.em[0], rec.em[1], rec.em[2]), 0.0), id); return; }   // (Stokes I, Q, U, 10⁹ K)
    out.write(bad(rgb.r + rgb.g + rgb.b + Tr) ? float4(0) : float4(rgb, Tr), id);
}

kernel void backdrop(constant Uniforms &u [[buffer(0)]], device const float4 *dirs [[buffer(2)]], constant float4 *col [[buffer(4)]], constant SkyParams &k [[buffer(6)]],
                     texture2d<float> galaxy [[texture(0)]], texture2d<float, access::write> back [[texture(1)]], texture2d<float> stars [[texture(2)]], uint2 id [[thread_position_in_grid]]) {
    uint W = u.size.x, H = u.size.y, at = id.y * W + id.x;
    float pixa = 2.0 * u.view.x / float(W); float4 o = dirs[at]; float3 sk = 0.0;
    if (o.x < 2.0) {
        float3 d = octOut(o.xy), e1 = skyE1(d), e2 = cross(d, e1);
        float4 J = float4(float2(as_type<half2>(o.z)), float2(as_type<half2>(o.w))) * pixa;
        float g = 1.0 / abs(startRay(float2(id) + 0.5, float2(W, H), u).w);   // (p_t: the same all along the ray)
        sk = SKY * sky(d, J.x * e1 + J.y * e2, J.z * e1 + J.w * e2, g, pixa, u.film.y, galaxy, stars, col, k);
    }
    back.write(bad(sk.r + sk.g + sk.b) ? float4(0) : float4(min(sk, 6e4), 1), id);
}

kernel void resolve(constant Uniforms &u [[buffer(0)]], device const Rec *recs [[buffer(1)]], texture2d<float, access::read> lit [[texture(0)]], texture2d<float, access::read> back [[texture(1)]],
                    texture2d<float, access::write> hdr [[texture(2)]], device const Point *pool [[buffer(5)]], uint2 id [[thread_position_in_grid]]) {
    int2 top = int2(u.size.xy) - 1, p = int2(id); float4 px = lit.read(id);
    // (all of it, wherever the samples are spread at all: a share of the pattern left in would show, wherever the gas is fine-grained)
    float s = saturate(2.0 * spread(recs[id.y * u.size.x + id.x], u));
    if (s > 0.0) {   // a 3 × 3 block, averaged once more with its neighbours
        float4 sum = 0.0;
        const float w[5] = { 1, 3, 4, 3, 1 };   // averages out the 3 × 3 pattern exactly, and a little more
        for (int b = 0; b < 5; b++) for (int a = 0; a < 5; a++) sum += w[a] * w[b] * lit.read(uint2(clamp(p + int2(a, b) - 2, 0, top)));
        px = mix(px, sum / 144.0, s);
    }
    hdr.write(float4(px.xyz + px.w * back.read(id).xyz, dot(px.xyz, float3(0.2126, 0.7152, 0.0722))), id);
}

// ─────────────────────────── the apple ───────────────────────────
// An apple in free fall (Apple.swift), drawn over the finished picture, in the pixels where it is seen. A ray going back in time meets
// it where it was when the light left it, so light's delays, the lensing (every image of it), its slowing and reddening to nothing at the
// horizon all come of themselves. Close by, the ray is taken into the apple's own rest frame, where the apple has its own shape and
// the ray is a straight line: its contraction, and the turn its motion gives it to the eye (Terrell 1959), come with that.
struct AppleMoment { float4 x, v, u, e1, e2, e3; };   // place and light-table slot; velocity dx/dt and own time; 4-velocity; its axes, covariant (t, x, y, z)
struct AppleInfo { float4 when, what, axis; };         // table start, spacing, when let go, when its path ends (M from now); radius, spin, its lamp's temperature, furthest out; spin's axis
constant int APPLES = 1024, KNOTS = 96;
constant float BOUND = 1.34;   // all of it, stalk and leaf, is within this many radii
static inline AppleMoment appleAt(device const AppleMoment *tab, constant AppleInfo &a, float T) {
    float t = clamp((T - a.when.x) / a.when.y, 0.0, float(APPLES) - 1.001); int i = int(t); float f = t - float(i), f2 = f * f, f3 = f2 * f, h = a.when.y;
    AppleMoment p = tab[i], q = tab[i + 1], o;
    o.x = float4((2.0 * f3 - 3.0 * f2 + 1.0) * p.x.xyz + (f3 - 2.0 * f2 + f) * h * p.v.xyz + (3.0 * f2 - 2.0 * f3) * q.x.xyz + (f3 - f2) * h * q.v.xyz, mix(p.x.w, q.x.w, f));
    o.v = mix(p.v, q.v, f); o.u = mix(p.u, q.u, f); o.e1 = mix(p.e1, q.e1, f); o.e2 = mix(p.e2, q.e2, f); o.e3 = mix(p.e3, q.e3, f);
    return o;
}
static inline float3 turned(float3 v, float3 k, float a) { float c = cos(a), s = sin(a); return c * v + s * cross(k, v) + (1.0 - c) * dot(k, v) * k; }
// its shape, in radii, y up the stalk: a circle swept round an axis it overlaps, which leaves a hollow at each end; narrower below
static inline float appleBody(float3 q) {
    q.y *= 0.80;   // (a little taller than the circle makes it)
    float s = 1.0 - 0.17 * smoothstep(0.45, -0.75, q.y), l = length(q.xz) / s;
    float b = 1.0 + 0.02 * cos(5.0 * atan2(q.z, q.x)) * smoothstep(0.1, -0.6, q.y);   // (five faint lobes round its base)
    return (length(float2(l / b - 0.36, q.y)) - 0.64) * 0.80;
}
static inline float appleStalk(float3 q) {
    float h = saturate((q.y - 0.5) / 0.62); float3 m = float3(0.16 * h * h, 0.5 + 0.62 * h, 0.0);
    return (length(q - m) - 0.03 - 0.02 * h * h) * 0.9;
}
static inline float appleLeaf(float3 q) {
    float3 p = q - float3(0.37, 0.98, 0.06); p = float3(0.94 * p.x - 0.34 * p.y, 0.34 * p.x + 0.94 * p.y, p.z);
    p.y += 0.5 * p.x * p.x - 0.35 * abs(p.z);
    float w = 0.15 * sqrt(max(1.0 - sq(p.x / 0.31), 0.0));
    return max(max(abs(p.z) - w, abs(p.x) - 0.31), abs(p.y) - 0.012) * 0.6;
}
static inline float appleShape(float3 q) { return min(appleBody(q), min(appleStalk(q), appleLeaf(q))); }
static float3 appleSkin(float3 q) {   // its colour: the share of each of red, green and blue it gives back
    float b = appleBody(q), s = appleStalk(q), l = appleLeaf(q);
    if (l < b && l < s) return float3(0.10, 0.30, 0.05) * (0.8 + 0.4 * smoothstep(0.0, 0.02, abs(q.z - 0.06)));
    if (s < b) return float3(0.16, 0.09, 0.04);
    float a = atan2(q.z, q.x), n = vnoise3(float3(9.0 * cos(a), 1.3 * q.y, 9.0 * sin(a)), 7u), m = vnoise3(float3(2.0 * q), 11u), f = vnoise3(40.0 * q, 5u);
    float green = saturate(0.75 * smoothstep(0.45, 0.08, length(q.xz)) * step(0.0, q.y) + 0.22 * smoothstep(0.5, 0.9, 0.6 * n + 0.5 * m));
    float3 c = mix(float3(0.56, 0.022, 0.018), float3(0.62, 0.42, 0.06), green) * (0.8 + 0.35 * n);
    return mix(c, float3(0.75, 0.55, 0.28), 0.35 * smoothstep(0.78, 0.95, f));   // (its pale specks)
}
// light of colour temperature T, shifted by g, over what it was (as the Milky Way's texels are shifted: sky)
static inline float3 shifted(float T, float g, constant float4 *col) { return max(XYZ2RGB * bb(g * T, col), 0.0) / max(XYZ2RGB * bb(T, col), 1e-30); }

struct AppleHit { float T, g, knot; float3 n, q, d; };   // when, by how much its light is shifted; where its light table is; normal (its own axes), place and ray (turned with it)
static inline void appleStep(float r, thread const Geo &g, float3 p, bool fall, thread float &dt) {   // as traceRays steps
    float v2 = dot(g.v, g.v);
    if (r > ROUT + 2.0) { dt = 0.3 * r / max(sqrt(v2), 1e-3); return; }
    dt = min(max(STEPMAX, 0.08 * r), max(r < RH ? 0.1 : 0.025, NSTEP * abs(r - RH)));
    if (r > RH) dt = max(dt, 0.2 * smoothstep(20.0, 60.0, v2));
    dt /= max(sqrt(v2), fall ? 0.05 : 1.0);
    if (fall) dt = min(dt, 0.2 * length(p) / max(length(g.a), 1e-6));
}
// Follows a ray to the first apple it meets. BEAM: follows the beam of a whole tile of pixels, `reach` pixels from its middle to its
// corners, and says only whether it may come to one.
template <bool BEAM> static bool appleRay(float2 c0, float2 size, constant Uniforms &u, device const AppleMoment *tab, constant AppleInfo *info, int count, float reach,
                                          thread AppleHit &hit, thread int &which, thread float3 &jet, thread float2 &age) {
    float4 P = startRay(c0, size, u);
    float3 x = u.C.xyz, p = P.xyz; float pt = P.w, T = 0.0, rPrev = 0.0, first = 0.0, top = 0.0;
    float3 dx1 = 0.0, dp1 = 0.0, dx2 = 0.0, dp2 = 0.0; float dq1 = 0.0, dq2 = 0.0;
    if (BEAM) {
        float4 P1 = 2.0 * (startRay(c0 + float2(0.25, 0.0), size, u) - startRay(c0 - float2(0.25, 0.0), size, u));
        float4 P2 = 2.0 * (startRay(c0 + float2(0.0, 0.25), size, u) - startRay(c0 - float2(0.0, 0.25), size, u));
        dp1 = P1.xyz; dp2 = P2.xyz; dq1 = P1.w; dq2 = P2.w;
    }
    for (int k = 0; k < count; k++) { first = min(first, info[k].when.z); top = max(top, info[k].what.w); }
    bool fall = u.film.z > 0.5;
    Geo g = geo(x, p, pt);
    float vmax = g.r > RH ? 800.0 : 30.0;
    if (fall) vmax = max(vmax, 30.0 * max(1.0, dot(g.v, g.v)));
    for (int i = 0; i < 600; i++) {
        float r = g.r, v2 = dot(g.v, g.v);
        if (T < first || (r < RH * 1.01 && r < rPrev && rPrev > RH) || v2 > vmax) break;   // (before any was let go)
        if (r > top + 3.0 && r > rPrev && i > 0) break;                                    // (heading out, past them all)
        rPrev = r;
        float dt; appleStep(r, g, p, fall, dt);
        float wide = BEAM ? reach * (length(dx1) + length(dx2)) : 0.0;
        for (int k = 0; k < count; k++) {
            constant AppleInfo &a = info[k];
            if (T < a.when.z) continue;
            AppleMoment m = appleAt(tab + k * APPLES, a, min(T, a.when.w));
            float R = a.what.x, B = BOUND * R; float3 D = x - m.x.xyz; float d = length(D);   // (lengths in this chart are never more than those in its rest frame: B holds all of it)
            if (BEAM && d < B + wide) return true;
            if (!BEAM && d < 1.6 * B) {
                // into its rest frame: the components along its three axes
                float4 D4_ = float4(0.0, D), K = float4(g.dt, g.v);
                float3 q = float3(dot(m.e1, D4_), dot(m.e2, D4_), dot(m.e3, D4_)) / R, w = float3(dot(m.e1, K), dot(m.e2, K), dot(m.e3, K));
                float l = length(w); w /= l;
                float turn = -a.what.y * m.v.w; q = turned(q, a.axis.xyz, turn); w = turned(w, a.axis.xyz, turn);
                // to the sphere round it, then on to its surface
                float b = dot(q, w), c = dot(q, q) - BOUND * BOUND, disc = b * b - c;
                if (disc > 0.0 && -b + sqrt(disc) > 0.0) {
                    float s = max(-b - sqrt(disc), 0.0), far = -b + sqrt(disc); bool on = false;
                    for (int j = 0; j < 96 && s < far; j++) { float e = appleShape(q + s * w); if (e < 4e-4) { on = true; break; } s += max(e, 4e-4); }
                    float Th = T + s * R / l * g.dt;
                    if (on && Th >= a.when.z && Th <= a.when.w) {
                        float3 y = q + s * w; const float2 o = float2(1.0, -1.0) * 0.004;
                        float3 n = normalize(o.xyy * appleShape(y + o.xyy) + o.yyx * appleShape(y + o.yyx) + o.yxy * appleShape(y + o.yxy) + o.xxx * appleShape(y + o.xxx));
                        hit.T = Th; hit.g = 1.0 / max(abs(pt * m.u.x + dot(p, m.u.yzw)), 1e-6); hit.knot = m.x.w;
                        hit.n = turned(n, a.axis.xyz, -turn); hit.q = y; hit.d = float3(dot(n, w), 0.0, 0.0); which = k;
                        return true;
                    }
                }
            }
            // no further than to where it could first be met, both of them moving
            dt = min(dt, max(d - B - wide, 0.35 * R) / (sqrt(v2) + (1.3 * length(m.v.xyz) + 0.1) * abs(g.dt)));
        }
        Geo g2 = geo(x + 0.5 * dt * g.v, p + 0.5 * dt * g.a, pt);
        Geo g3 = geo(x + 0.5 * dt * g2.v, p + 0.5 * dt * g2.a, pt);
        Geo g4 = geo(x + dt * g3.v, p + dt * g3.a, pt);
        float3 x1 = x + dt / 6.0 * (g.v + 2.0 * (g2.v + g3.v) + g4.v), p1 = p + dt / 6.0 * (g.a + 2.0 * (g2.a + g3.a) + g4.a);
        float T1 = T + dt / 6.0 * (g.dt + 2.0 * (g2.dt + g3.dt) + g4.dt);
        Geo g1 = geo(x1, p1, pt);
        if (BEAM) {
            float3 ax, ap, bx, bp;
            dgeo(x, p, pt, g, dx1, dp1, dq1, ax, ap); dgeo(x1, p1, pt, g1, dx1 + dt * ax, dp1 + dt * ap, dq1, bx, bp);
            dx1 += 0.5 * dt * (ax + bx); dp1 += 0.5 * dt * (ap + bp);
            dgeo(x, p, pt, g, dx2, dp2, dq2, ax, ap); dgeo(x1, p1, pt, g1, dx2 + dt * ax, dp2 + dt * ap, dq2, bx, bp);
            dx2 += 0.5 * dt * (ax + bx); dp2 += 0.5 * dt * (ap + bp);
        } else if (JETON > 0.0) jet += jetLight(x, x1, p, p1, pt, T, T1, age);   // (the jets' light in front of it)
        x = x1; p = p1; g = g1; T = T1;
    }
    return false;
}
// The disc's light on it, at moments along its fall: what falls on a surface facing each way along its three axes (XYZ, and in w the
// light's temperature, weighted by brightness). Rays go out from it every way to the disc, taken as a smooth, flat sheet.
kernel void appleLight(device const AppleMoment *tab [[buffer(0)]], device float4 *out [[buffer(1)]], constant float *rad [[buffer(3)]], constant float4 *col [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    AppleMoment m = tab[id]; float4 sum[6] = { 0, 0, 0, 0, 0, 0 };
    float r0 = rKS(m.x.xyz), dd = r0 * r0 + A * A, f0 = (2.0 * r0 - Q2) * r0 * r0 / (r0 * r0 * r0 * r0 + A * A * m.x.z * m.x.z);
    float4 l0 = float4(1.0, (r0 * m.x.x + A * m.x.y) / dd, (r0 * m.x.y - A * m.x.x) / dd, m.x.z / r0), ul = float4(-m.u.x, m.u.yzw) + f0 * dot(l0, m.u) * l0;
    const int N = 1024;
    for (int i = 0; i < N; i++) {
        float y = 1.0 - (2.0 * float(i) + 1.0) / float(N), s = sqrt(1.0 - y * y), a = 2.3999632 * float(i); float3 n = float3(s * cos(a), y, s * sin(a));
        float4 k = -ul + n.x * m.e1 + n.y * m.e2 + n.z * m.e3;   // (back in time, out along n, of unit energy to the apple)
        float3 x = m.x.xyz, p = k.yzw, I = 0.0; float pt = k.x, rPrev = 0.0, clear = 1.0, IT = 0.0;
        Geo g = geo(x, p, pt);
        for (int j = 0; j < 200 && clear > 0.02; j++) {
            float r = g.r, v2 = dot(g.v, g.v);
            if ((r < RH * 1.02 && r < rPrev) || v2 > 2000.0 || (r > ROUT && r > rPrev && j > 0)) break;
            rPrev = r;
            float dt = min(max(2.0, 0.15 * r), max(0.03, 0.3 * abs(r - RH))) / max(sqrt(v2), 0.05);
            dt = min(dt, 0.25 * length(p) / max(length(g.a), 1e-6));
            Geo g2 = geo(x + 0.5 * dt * g.v, p + 0.5 * dt * g.a, pt), g3 = geo(x + 0.5 * dt * g2.v, p + 0.5 * dt * g2.a, pt), g4 = geo(x + dt * g3.v, p + dt * g3.a, pt);
            float3 x1 = x + dt / 6.0 * (g.v + 2.0 * (g2.v + g3.v) + g4.v), p1 = p + dt / 6.0 * (g.a + 2.0 * (g2.a + g3.a) + g4.a);
            if (x.z * x1.z < 0.0) {
                float t = x.z / (x.z - x1.z); float3 c = mix(x, x1, t); float rc = rKS(c);
                if (rc < ROUT && rc > RH * 1.02) {
                    float3 w = gas(c, rc, mix(p, p1, t), pt, rad); float stop = 1.0 - exp(-depth(rc) / max(abs(g.v.z) / max(sqrt(v2), 1e-6), 0.1));
                    if (w.x > 0.0) { float3 b = clear * stop * w.z * bb(w.x * w.y, col); if (!bad(b.x + b.y + b.z)) { I += b; IT += b.y * w.x * w.y; } }
                    clear *= 1.0 - stop;
                }
            }
            x = x1; p = p1; g = geo(x, p, pt);
        }
        float4 L = float4(I, IT) * (4.0 * M_PI_F / float(N));
        for (int c = 0; c < 3; c++) { sum[2 * c] += L * max(n[c], 0.0); sum[2 * c + 1] += L * max(-n[c], 0.0); }
    }
    for (int c = 0; c < 6; c++) out[id * 6 + uint(c)] = sum[c];
}
// Which 8 × 8 tiles of the picture an apple may be seen in, its lensed images too
kernel void appleTiles(constant Uniforms &u [[buffer(0)]], device uchar *tiles [[buffer(7)]], constant AppleInfo *info [[buffer(8)]], device const AppleMoment *tab [[buffer(9)]], constant int &count [[buffer(11)]],
                       uint2 id [[thread_position_in_grid]], uint2 dim [[threads_per_grid]]) {
    AppleHit h; int k; float3 jet = 0.0; float2 age = 0.0;
    tiles[id.y * dim.x + id.x] = appleRay<true>(float2(id) * 8.0 + 4.0, float2(u.size.xy), u, tab, info, count, 6.0, h, k, jet, age) ? 1 : 0;   // (4 pixels to its sides, and half as much again to spare)
}
// Draws it: four rays a pixel, each lit as the apple's surface is where it meets it, behind whatever gas and jet is in front
kernel void apples(constant Uniforms &u [[buffer(0)]], device const Rec *recs [[buffer(1)]], constant float *rad [[buffer(3)]], constant float4 *col [[buffer(4)]], device const Point *pool [[buffer(5)]],
                   device const uchar *tiles [[buffer(7)]], constant AppleInfo *info [[buffer(8)]], device const AppleMoment *tab [[buffer(9)]], device const float4 *lit [[buffer(10)]], constant int &count [[buffer(11)]],
                   texture3d<float> noise [[texture(0)]], texture2d<float, access::read_write> hdr [[texture(1)]], texture3d<float> eddies [[texture(2)]], texture3d<float> light [[texture(3)]], texture2d<float, access::read> back [[texture(4)]],
                   texture2d<float> deep [[texture(6)]], texture2d<float> swell [[texture(8)]], uint2 id [[thread_position_in_grid]]) {
    uint W = u.size.x, H = u.size.y;
    if (tiles[id.y / 8 * ((W + 7) / 8) + id.x / 8] == 0) return;
    const float2 at[4] = { float2(0.125, 0.625), float2(0.375, 0.125), float2(0.625, 0.875), float2(0.875, 0.375) };
    float3 sum = 0.0, jet = 0.0; float cover = 0.0, when = 0.0; float2 age = 0.0;
    for (int s = 0; s < 4; s++) {
        AppleHit h; int k = 0; float3 j = 0.0; float2 a = 0.0;
        if (!appleRay<false>(float2(id) + at[s], float2(W, H), u, tab, info, count, 0.0, h, k, j, a)) continue;
        float3 skin = appleSkin(h.q), n2 = h.n * h.n; float4 E = 0.0;
        float t = clamp(h.knot, 0.0, float(KNOTS) - 1.001); int i = int(t);
        for (int c = 0; c < 3; c++) { int o = 2 * c + (h.n[c] < 0.0 ? 1 : 0); E += n2[c] * mix(lit[(k * KNOTS + i) * 6 + o], lit[(k * KNOTS + i + 1) * 6 + o], t - float(i)); }
        float3 c = 0.0;
        if (E.y > 1e-30) c = max(XYZ2RGB * E.xyz, 0.0) * (u.film.x / M_PI_F) * shifted(clamp(E.w / E.y, 400.0, 9e5), h.g, col);
        // … and a lamp's that goes with it, shining from the viewer's side, or the side it shows would be black against black, the disc's
        // light falling on the other: 5500 K (as it would look in whatever band this is), as bright on screen whatever the exposure, in the
        // apple's own frame. What it takes on, from there to here, is real: the shift reddens and dims it like any light
        float facing = saturate(-h.d.x);
        float3 lamp = 0.8 * (0.22 + 0.78 * facing) * shifted(info[k].what.z, h.g, col);
        sum += skin * (c + lamp) + 0.25 * pow(facing, 60.0) * lamp;
        cover += 0.25; when += h.T; jet += j; age += a;
    }
    if (cover == 0.0) return;
    float hits = 4.0 * cover, Th = when / hits; sum /= hits; jet /= hits;
    if (bad(sum.r + sum.g + sum.b)) return;
    float4 px = hdr.read(id);
    // What is in front of it: the ray's pieces of path through the gas, as far as the apple
    device const Rec &rec = recs[id.y * W + id.x]; Pieces ps = of(rec, pool);
    float pt = startRay(float2(id) + 0.5, float2(W, H), u).w, pixa = 2.0 * u.view.x / float(W), samples = float(u.pace.x) / 16.0;
    Point hand[2 * CHUNK * RUNS]; int nh = 0; int2 k = 0; Piece pc;
    while (nh + 2 <= 2 * CHUNK * RUNS && nextPiece(ps, k, pc)) {
        Path h = unpack(pc);
        if (h.ta <= Th) break;
        bool ends = h.tb < Th;
        if (ends) { float t = (h.ta - Th) / (h.ta - h.tb); Curve c = curve(h, pt); h.xb = c.at(t); h.pb = c.dir(t); h.fb = mix(h.fa, h.fb, t); h.tb = Th; h.len *= t; }
        hand[nh++] = startOf(h); hand[nh++] = endOf(h);
        if (ends) break;
    }
    float3 over = 0.0; float clear = 1.0;
    if (nh > 0 || any(jet > 0.0)) {
        // the picture's own light, less what comes from behind the apple: taken as a share of it, so that where the gas in front hides
        // the apple altogether the picture is left just as it was
        float3 e0 = 0.0, e1 = 0.0; float t0 = 1.0;
        if ((rec.more[0] & 15u) != 0) march<false>(ps, pt, 0.5, samples, pixa, u, rad, col, noise, light, eddies, deep, swell, true, 1.0, e0, t0);
        if (nh > 0) march<false>(just(hand, nh), pt, 0.5, samples, pixa, u, rad, col, noise, light, eddies, deep, swell, true, 1.0, e1, clear);
        e0 += t0 * float3(rec.em[0], rec.em[1], rec.em[2]) + jetFlicker(float(rec.pad), u) * float3(rec.jet[0], rec.jet[1], rec.jet[2]); t0 *= float(rec.tr);
        if (age.y > 0.0) e1 += jetFlicker(age.x / age.y, u) * jet;
        float3 whole = max(XYZ2RGB * (e0 * u.film.x), 0.0) + t0 * back.read(id).xyz, front = max(XYZ2RGB * (e1 * u.film.x), 0.0);
        over = px.xyz * saturate(front / max(whole, 1e-9));
        if (bad(over.r + over.g + over.b + clear)) return;
    }
    hdr.write(float4(mix(px.xyz, over + clear * min(sum, 6e4), cover), px.w), id);   // (w, the gas's own brightness, as it was: it sets the exposure)
}

// Widescreen film was shot through cylindrical lenses, which smear bright light out sideways. First the picture in small, then the smear.
kernel void streakIn(texture2d<float> hdr [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], constant Uniforms &u [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    uint2 dim = uint2(out.get_width(), out.get_height()), lo = id * u.size.xy / dim, hi = max((id + 1) * u.size.xy / dim, lo + 1); float3 c = 0.0;
    for (uint y = lo.y; y < hi.y; y++) for (uint x = lo.x; x < hi.x; x += 2) { float3 p = min(hdr.read(uint2(x, y)).xyz, 60.0); c += p * smoothstep(1.0, 4.0, p.y); }
    out.write(float4(c / float((hi.y - lo.y) * ((hi.x - lo.x + 1) / 2)), 1), id);
}
kernel void streak(texture2d<float> src [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], uint2 id [[thread_position_in_grid]]) {
    float3 s = 0.0; int W = int(src.get_width());
    for (int y = -5; y <= 5; y++) {   // (and a little up and down, or every bright cloud would draw a line)
        uint row = uint(clamp(int(id.y) + y, 0, int(src.get_height()) - 1)); float w = exp(-0.12 * float(y * y)) / 5.1;
        for (int x = 0; x < W; x++) s += w * src.read(uint2(x, row)).xyz * exp(-6.0 * float(abs(x - int(id.x))) / float(W));
    }
    out.write(float4(s / float(W) * float3(0.35, 0.6, 1.0), 1), id);
}

kernel void tone(texture2d<float> smear [[texture(3)]], texture2d<float> hdr [[texture(0)]], texture2d<float> halo [[texture(1)]], texture2d<float, access::write> out [[texture(2)]],
                 constant Uniforms &u [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float2 size = float2(u.size.xy), scr = (float2(id) + 0.5 - 0.5 * size) / (0.5 * size.x);
    float4 px = hdr.read(id);
    if (HOT > 0.0) {   // a radio picture: brightness temperature in false colour (afmhot), as the EHT shows it, with polarisation ticks
        float v = saturate(px.x / TBREF);
        float3 c = saturate(float3(2.0 * v, 2.0 * v - 0.5, 2.0 * v - 1.0));
        if (POL > 0.0) {   // the electric vector's direction, a tick per 16 × 16 pixels, as long as the light is polarised
            const float S = 16.0;
            float2 cell = floor(float2(id) / S), mid = (cell + 0.5) * S;
            float4 m = hdr.read(uint2(min(mid, size - 1.0)));
            float pf = length(m.yz) / max(m.x, 1e-6), chi = 0.5 * atan2(m.z, m.y);
            if (m.x > 0.05 * TBREF && pf > 0.02) {
                float2 d = float2(id) + 0.5 - mid, t = float2(cos(chi), -sin(chi));   // (screen y runs down)
                float along = dot(d, t), across = abs(d.x * t.y - d.y * t.x), half_ = 0.45 * S * min(pf / 0.4, 1.0);
                float ink = (1.0 - smoothstep(0.6, 1.3, across)) * (1.0 - smoothstep(half_ - 0.5, half_ + 0.5, abs(along)));
                c = mix(c, float3(0.55, 0.95, 1.0), ink);
            }
        }
        c = select(1.055 * pow(c, 1.0 / 2.4) - 0.055, 12.92 * c, c < 0.0031308);
        out.write(float4(c, 1.0), id); return;
    }
    float3 rgb = mix(px.xyz, halo.sample(lin, (float2(id) + 0.5) / size).xyz, GLARE);
    if (FLARE > 0.0) rgb += 0.06 * FLARE * smear.sample(lin, (float2(id) + 0.5) / size).xyz;
    rgb *= pow(1.0 + 0.35 * dot(scr, scr), -2.0);   // lens vignetting, cos⁴
    // the edge filter's guide leaves the sky out: stars are drawn anti-aliased already, and it would eat them
    float guide = sqrt(px.w / (0.6 + px.w));

    // filmic curve (ACES fit) on luminance, so colours keep their chromaticity; what is still out of range goes to white
    float Y = dot(rgb, float3(0.2126, 0.7152, 0.0722)), Yt = saturate(Y * (2.51 * Y + 0.03) / (Y * (2.43 * Y + 0.59) + 0.14));
    rgb *= Yt / max(Y, 1e-6);
    float mx = max3(rgb.r, rgb.g, rgb.b);
    if (mx > 1.0) rgb = Yt + (rgb - Yt) * (1.0 - Yt) / (mx - Yt);
    rgb = saturate(rgb);
    rgb = select(1.055 * pow(rgb, 1.0 / 2.4) - 0.055, 12.92 * rgb, rgb < 0.0031308);   // sRGB
    out.write(float4(rgb, guide), id);
}

struct VOut { float4 pos [[position]]; float2 uv; };
vertex VOut fullscreen(uint i [[vertex_id]]) {
    float2 p = float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1);
    return { float4(p, 0, 1), float2(0.5 + 0.5 * p.x, 0.5 - 0.5 * p.y) };
}
// FXAA, which also does the scaling up. used: the part of the texture the picture fills, in pixels
fragment float4 present(VOut in [[stage_in]], texture2d<float> img [[texture(0)]], constant float2 &used [[buffer(0)]], constant float4 &film [[buffer(1)]]) {   // film: grain, its seed, bars, width / height
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 px = 1.0 / float2(img.get_width(), img.get_height()), lo = 0.5 * px, hi = (used - 0.5) * px, uv = in.uv * used * px;
    #define TAP(o) img.sample(s, clamp(uv + (o) * px, lo, hi), level(0))
    float4 c = TAP(float2(0));
    float nw = TAP(float2(-0.75, -0.75)).w, ne = TAP(float2(0.75, -0.75)).w, sw = TAP(float2(-0.75, 0.75)).w, se = TAP(float2(0.75, 0.75)).w;
    float mn = min(c.w, min(min(nw, ne), min(sw, se))), mx = max(c.w, max(max(nw, ne), max(sw, se)));
    float3 rgb = c.xyz;
    if (mx - mn > max(0.04, 0.1 * mx)) {
        float2 dir = float2((sw + se) - (nw + ne), (nw + sw) - (ne + se));
        dir = clamp(dir / (min(abs(dir.x), abs(dir.y)) + max((nw + ne + sw + se) * 0.03125, 1.0 / 128.0)), -8.0, 8.0);
        float4 a = 0.5 * (TAP(dir * (1.0 / 3.0 - 0.5)) + TAP(dir * (2.0 / 3.0 - 0.5)));
        float4 b = 0.5 * a + 0.25 * (TAP(dir * -0.5) + TAP(dir * 0.5));
        rgb = b.w < mn || b.w > mx ? a.xyz : b.xyz;
    }
    if (film.x > 0.0) {   // grain: most in the mid-tones
        uint s = uint(film.y); uint2 q = uint2(in.pos.xy);
        float n = h21(q, s) + h21(q / 2, s + 1u) + h21((q + 1) / 2, s + 2u) - 1.5, Y = dot(rgb, float3(0.3, 0.6, 0.1));
        rgb += film.x * 0.12 * n * sqrt(saturate(Y)) * (1.0 - 0.8 * saturate(Y));
    }
    if (abs(in.uv.y - 0.5) > mix(0.5, min(0.5, 0.5 * film.w / 2.39), film.z)) return float4(0, 0, 0, 1);   // (2.39 : 1)
    return float4(rgb + (h21(uint2(in.pos.xy), 99u) - 0.5) / 255.0, 1.0);   // dithered, so the halo doesn't band
}

