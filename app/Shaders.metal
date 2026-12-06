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
};

// A ray's path through the gas, as cubic pieces (end points, momenta, affine length, how wide the pixel's beam of light is at either end:
// see beam), and the light of whatever lies beyond them. The pieces are kept together for all the rays, as many as each has (most of a
// picture can have none or one: room for a few in every pixel's record would mostly go unused).
struct Piece { short a[3], b[3]; half pa[3], pb[3]; half len; ushort foot; };
struct Rec { half em[3]; half tr; uint more[3]; uint spread; };   // spread: see spreadOf   // more: where its pieces are, in up to three runs of up to CHUNK (start × 16 + how many)
constant int CHUNK = 9, RUNS = 3;   // (27 at most, as many as a pool of EXTRA_PIECES a pixel can hold for a fall through a see-through disc)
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

// ─────────────────────────── disc and colour ───────────────────────────
static inline float3 bb(float T, constant float4 *tab) {
    float u = clamp((log(T) - BLO) / (BHI - BLO), 0.0, 0.9999) * float(NTAB - 1); int i = int(u);
    return exp(mix(tab[i].xyz, tab[i + 1].xyz, u - float(i)));
}
static inline float teff(float r, constant float *tab) {
    float u = sqrt(saturate((r - RIN) / (ROUT - RIN))) * float(NTAB - 1); int i = min(int(u), NTAB - 2);
    return mix(tab[i], tab[i + 1], u - float(i));
}
static inline float2 kep(float r) {   // Ω, u^t of the circular orbit
    float sq = sqrt(r - Q2), r2 = r * r, om = sq / (r2 + A * sq), m = (2.0 * r - Q2) / r2;
    float den = 1.0 - m + 2.0 * A * m * om - (r2 + A * A + A * A * m) * om * om;
    return float2(om, rsqrt(max(den, 1e-6)));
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
static inline float above(float z) { z = abs(z); return above(z, fall(z)); }
static inline float below(float z) { return z > 0.0 ? 1.0 - above(z) : above(z); }

// Density relative to its mean. Clumps as measured in global MRI simulations (Beckwith, Armitage & Simon 2011, table 1:
// 3 H long, 0.38 H wide, 1 H tall, trailing by 9°). They start out as blobs, and the orbital shear draws them out to that
// shape on average over their lives. Each zone of radius lives at its own orbital pace.
// All of that but the sampling is the same the whole way round, so it is worked out once for each ring of the map.
struct Ring { float4 at[8]; float amount[8]; float mean; };   // at: where in the noise (φ, r, ζ), and how blurred; big clumps and small eddies by turns
static inline float3 wave(int i) { return i & 1 ? float3(NSMALL / (2.0 * M_PI_F), 0.125, 1.0 / 3.2) : float3(NPHI / (2.0 * M_PI_F), 0.0, 1.0 / 16.0); }   // repeats per unit of (φ, –, –), and per unit of ζ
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
        float thin = 1.5 * om * g.w * NPHI / (2.0 * M_PI_F) * 9.6 * HR, lod = base + 0.5 * log2(1.0 + thin * thin);   // sheared clumps get thinner with age
        c.at[2 * k] = float4(fract(g.x - om * g.w * (NPHI / (2.0 * M_PI_F))), lr / (9.6 * HR) + g.y, g.x * 7.0 + g.y * 3.0, lod);
        c.amount[2 * k] = w > 0.04 ? w * 4.0 * sqrt(BIG) : 0.0;
        int l = clamp(int(lod), 0, 6);   // what can't be resolved must not change the mean
        if (w > 0.04) v += w * w * BIG * mix(VARS[l], VARS[l + 1], saturate(lod - float(l)));
        g = u.fine[at]; w = g.z * zone; l = clamp(int(tiny), 0, 6);
        bool on = w > 0.04 && tiny < 4.5;
        c.at[2 * k + 1] = float4(fract(g.x - om * g.w * (NSMALL / (2.0 * M_PI_F))), lr / HR / 4.0 + g.y, g.x * 7.0 + g.y * 3.0, tiny);
        c.amount[2 * k + 1] = on ? w * 4.0 * sqrt(SMALL) : 0.0;
        if (on) v += w * w * SMALL * mix(VARS[l], VARS[l + 1], saturate(tiny - float(l)));
    }
    c.mean = 0.5 * SIGMA * SIGMA * v;
    rings[id] = c;
}
static float clumps(float phi, float zeta, constant Ring &c, texture3d<float> noise) {
    constexpr sampler smp(filter::linear, mip_filter::linear, address::repeat);
    float s = 0.0;
    for (int i = 0; i < 8; i++) {
        if (c.amount[i] == 0.0) continue;
        float4 a = c.at[i]; float3 w = wave(i);
        s += c.amount[i] * noise.sample(smp, a.xyz + float3(phi * w.x, zeta * w.yz), level(a.w)).x;
    }
    return exp(SIGMA * s - c.mean);
}

// The gas's density everywhere, for this moment: (ln r, φ, ζ). Worked out once a frame, so that rays can sample it cheaply.
static inline float rim(float r) { float o = saturate((ROUT - r) / 5.0); return o * o * (3.0 - 2.0 * o); }   // thins out towards the outer edge
// Structure far bigger than the clumps, which lasts for about an orbit: the disc swells and thins, and its rim is ragged.
kernel void bakeSwell(constant Uniforms &u [[buffer(0)]], texture3d<float> noise [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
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
    out.write(float4(exp(SWELL * clamp(s.x, -2.5, 2.5)), RIM * clamp(s.y, -2.5, 2.5), 0, 0), id);
}
#define BRIGHT 3.0
#define BASE 0.3
#define SURF 0.1
#define RLO 0.1
#define RSPAN (log(ROUT) - RLO)
kernel void bakeGas(constant Ring *rings [[buffer(1)]], texture3d<float> noise [[texture(0)]], texture3d<float, access::write> out [[texture(1)]],
                    texture2d<float> swell [[texture(2)]], uint3 id [[thread_position_in_grid]]) {
    float3 dim = float3(out.get_width(), out.get_height(), out.get_depth()), t = (float3(id) + 0.5) / dim;
    float lr = RLO + t.x * RSPAN, r = exp(lr), phi = t.y * 2.0 * M_PI_F;
    if (abs(8.0 * t.z - 4.0) > 3.75) { out.write(float4(1.0), id); return; }   // (no gas there)
    constexpr sampler smp(filter::linear, s_address::clamp_to_edge, t_address::repeat);
    float2 w = swell.sample(smp, float2((lr - RLO) / RSPAN, phi / (2.0 * M_PI_F))).xy;
    w.x *= mix(0.4, 1.0, smoothstep(0.0, 6.0, ROUT - r - w.y));   // tapers off towards the rim
    float z = 8.0 * t.z - 4.0, d = clumps(phi, z, rings[id.x], noise);
    d *= min(layer(z / w.x) / (w.x * max(layer(z), 1e-5)), 6.0);              // same gas, spread over another height
    d *= min(rim(r + w.y) / max(rim(r), 1e-4), 6.0);
    out.write(float4(d), id);
}
static inline float density(float phi, float r, float zeta, float foot, texture3d<float> gasMap) {
    constexpr sampler smp(filter::linear, mip_filter::linear, s_address::clamp_to_edge, t_address::repeat, r_address::clamp_to_edge);
    return gasMap.sample(smp, float3((log(r) - RLO) / RSPAN, phi / (2.0 * M_PI_F), (zeta + 4.0) / 8.0), level(log2(max(foot * float(gasMap.get_width()) / (1.6 * RSPAN * r), 1e-3)))).x;
}
static inline float lamp(float phi, float r, float zeta, texture3d<float> light) {
    constexpr sampler smp(filter::linear, s_address::clamp_to_edge, t_address::repeat, r_address::clamp_to_edge);
    float3 t = float3((log(r) - RLO) / RSPAN, phi / (2.0 * M_PI_F), (zeta + 4.0) / 8.0), o = float3(0.35, 0.5, 0.0) / float3(light.get_width(), light.get_height(), 1);
    return 0.5 * (light.sample(smp, t - o).x + light.sample(smp, t + o).x);   // (soft-edged: one sample would show the map's cells)
}

// ─────────────────────────── light ───────────────────────────
struct Geo { float3 v, a; float r; };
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
    g.v = p - fs * k; g.r = r;
    return g;
}

// the gas's shift g at sp, and its temperature (x: g, y: T_eff; g = 0 if there is no such gas)
static float2 gas(float3 sp, float rs, float3 p, float pt, constant float *rad) {
    if (rs > RIN) {
        float2 K = kep(rs);
        return float2(1.0 / abs(K.y * (pt + K.x * (p.y * sp.x - p.x * sp.y))), teff(rs, rad));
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
    return float2(bad(g) ? 0.0 : g, TPEAK * pow(SLEAK, 0.25));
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
static inline float rKS(float3 p) { float q = dot(p, p) - A * A; return sqrt(0.5 * (q + sqrt(q * q + 4.0 * A * A * p.z * p.z))); }
static inline float depth(float r) {   // optical depth through the disc, top to bottom: thins out at both ends
    return mix(TAUP, TAU, exp(-max(RIN - r, 0.0) / 0.3)) * rim(r);
}

// The corona, very hot gas above and below the hole, sends part of the disc's heat back down at it, and clouds cast shadows in
// that. (An approximation: as much comes back at each radius as left it, but all from the direction of the hole, in straight lines.)
// Going outwards, a ray comes down by LAMP/(HR r) in ζ for every unit of ln r, so one sweep carries the light over the whole
// map, each cell handing on what it lets through. out: the share that gets there. id: (φ, side of the disc)
#define LAMP 10.0   // the corona's height, M
kernel void bakeLight(constant uint &level [[buffer(1)]], texture3d<float, access::read> gasMap [[texture(0)]], texture3d<float, access::write> out [[texture(1)]],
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
            float r = exp(RLO + (float(x) + 0.5) * dl), down = min(dl * LAMP / (HR * r) / dz, 8.0), full = r > RIN ? 0.5 * depth(r) / (HR * r) * dl : 0.0;
            float at = float(k) - down, z = 4.0 - (float(k) + 0.5) * dz, h = LAMP - z * HR * r; int a = int(floor(at));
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

struct Path { float3 xa, xb, pa, pb; float len, fa, fb; };   // fa, fb: ln of the beam's width at either end, next to what it would be in flat space
// (8 bits each, in steps of 5%: the same at the end of one piece and the start of the next, as both are the same number)
static inline uint packFoot(float f) { return uint(clamp((f + 4.0) * (255.0 / 12.0) + 0.5, 0.0, 255.0)); }
static inline float unpackFoot(uint q) { return float(q) * (12.0 / 255.0) - 4.0; }
static Piece pack(Path h) {
    Piece s;
    for (int i = 0; i < 3; i++) {
        s.a[i] = short(clamp(h.xa[i] * POS, -32767.0, 32767.0)); s.b[i] = short(clamp(h.xb[i] * POS, -32767.0, 32767.0));
        s.pa[i] = half(h.pa[i]); s.pb[i] = half(h.pb[i]);
    }
    s.len = half(h.len); s.foot = ushort(packFoot(h.fa) | packFoot(h.fb) << 8);
    return s;
}
static Path unpack(thread const Piece &s) {
    return { float3(s.a[0], s.a[1], s.a[2]) / POS, float3(s.b[0], s.b[1], s.b[2]) / POS, float3(s.pa[0], s.pa[1], s.pa[2]), float3(s.pb[0], s.pb[1], s.pb[2]), float(s.len), unpackFoot(s.foot & 255u), unpackFoot(s.foot >> 8) };
}

constant float GAP = 0.05;
// The beam of light a pixel sees: how wide it is, next to how wide it would be in flat space (pixel angle × distance). Lensing squeezes
// and stretches it; light that has looped around the hole comes from an ever more squeezed image, so a wider stretch of gas. Worked
// out exactly as the rays are traced (see traceRays), and followed along each piece from one end's value to the other's.
struct Curve {   // position and momentum along a piece, both cubic in t = 0…1
    float3 x, v, c2, c3, p, a, e2, e3; float len, foot, fs, fd;   // foot: the beam at the start; fs + fd t: ln of it, along the piece
    float footAt(float t) const thread { return exp(fs + fd * t); }
    float3 at(float t) const thread { return x + t * (v + t * (c2 + t * c3)); }
    float3 dir(float t) const thread { return p + t * (a + t * (e2 + t * e3)); }
};
static Curve curve(Path h, float pt) {
    Geo a = geo(h.xa, h.pa, pt), b = geo(h.xb, h.pb, pt); Curve c;
    float3 va = a.v * h.len, vb = b.v * h.len, D = h.xb - h.xa, aa = a.a * h.len, ab = b.a * h.len, E = h.pb - h.pa;
    c.x = h.xa; c.v = va; c.c2 = 3.0 * D - 2.0 * va - vb; c.c3 = va + vb - 2.0 * D;
    c.p = h.pa; c.a = aa; c.e2 = 3.0 * E - 2.0 * aa - ab; c.e3 = aa + ab - 2.0 * E;
    c.len = h.len; c.fs = h.fa; c.fd = h.fb - h.fa; c.foot = exp(c.fs);
    return c;
}

// Radiative transfer along a ray's pieces of path: the gas absorbs and glows as a grey atmosphere heated from within in
// proportion to its density, T⁴ = ¾ T_eff⁴ (τ(1 − τ/τ₀) + ⅔), with τ the optical depth to the surface above.
// Everything but the clouds varies smoothly, so it is worked out at a few nodes and interpolated. In between, the clouds are
// sampled as closely as their size calls for, at a spacing that runs on smoothly from piece to piece.
// (a see-through disc seen from within can take ~25 pieces; past RUNS × CHUNK, they are lit as the rays are traced)
// A ray's pieces, wherever they are kept: a few in hand, or in the runs a record points to
struct Pieces {
    thread const Piece *first; int nf; device const Piece *pool; uint more[RUNS]; int K;
    Piece operator[](int k) const thread {
        if (k < nf) return first[k];
        k -= nf;
        for (int c = 0; c < RUNS; c++) { int m = int(more[c] & 15u); if (k < m) return pool[(more[c] >> 4) + uint(k)]; k -= m; }
        return pool[0];
    }
};
static inline Pieces just(thread const Piece *p, int n) { Pieces q; q.first = p; q.nf = n; q.pool = nullptr; for (int c = 0; c < RUNS; c++) q.more[c] = 0; q.K = n; return q; }
static inline Pieces of(device const Rec &rec, device const Piece *pool) {
    Pieces q; q.first = nullptr; q.nf = 0; q.pool = pool; q.K = 0;
    for (int c = 0; c < RUNS; c++) { q.more[c] = rec.more[c]; q.K += int(rec.more[c] & 15u); }
    return q;
}
static inline Pieces of(thread const Rec &rec, device const Piece *pool) {
    Pieces q; q.first = nullptr; q.nf = 0; q.pool = pool; q.K = 0;
    for (int c = 0; c < RUNS; c++) { q.more[c] = rec.more[c]; q.K += int(rec.more[c] & 15u); }
    return q;
}
struct Node { float3 q; float thick, rate, heat, T, g, foot; };   // q: (φ, r, ζ); thick: optical depth per λ; rate: samples per λ
static Node node(thread const Curve &c, float t, float pt, float fine, float pixa, constant Uniforms &u, constant float *rad) {
    float3 x = c.at(t), p = c.dir(t); Node n;
    float r = rKS(x), H = HR * r, z = x.z / H, az = abs(z), e = fall(az), whole = depth(r), up = whole * above(az, e);
    float2 g = gas(x, r, p, pt, rad);
    n.q = float3(atan2(x.y, x.x) + u.view.w, r, z); n.g = max(g.x, 1e-3); n.T = g.x * g.y;
    n.thick = r < ROUT && g.x > 0.0 ? whole * layer(az, e) / H : 0.0;
    n.heat = up * (1.0 - up / max(whole, 1e-3)) + 2.0 / 3.0;
    float foot = c.footAt(t);
    n.foot = pixa * length(x - u.C.xyz) * foot;
    n.rate = fine * BASE * length(c.v) / (c.len * HR * sqrt(r * r + 9.0) * max(foot, 1.0));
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
static float2 eddy(float3 q, float size, float4 stretch, constant Uniforms &u, texture3d<float> field) {
    constexpr sampler rep(filter::linear, mip_filter::linear, address::repeat);
    float r = q.y, H = HR * r, lr = log(r), x = lr / HR, zeta = q.z;   // x: radial distance, in H (locally)
    float la = log2(max(size / (0.0163 * H), 1.0));   // blur, in mip levels (of the finest cells: 2.08 H / 128)
    if (la >= 5.0 || r <= 1.0 || abs(zeta) > 4.5) return 0.0;   // (by then the blur leaves under 2% of them)
    float g0 = lr / ZONE, rk = max(r, RIN), sq = sqrt(rk - Q2), om = sq / (rk * rk + A * sq);   // (Ω, as kep)
    int j = clamp(int(g0), 0, 6); float f = saturate(5.0 * (g0 - float(j)) - 2.0) * 0.5 * M_PI_F;   // (zones blend over a fifth of their width, ~1 H)
    float cf, sf = sincos(f, cf);
    float n = 0.0, ww = 0.0;
    for (int k = 0; k < 4; k++) {
        float4 g = u.fine[(j + (k >> 1)) * 2 + (k & 1)]; float w = g.z * (k < 2 ? cf : sf);
        w *= smoothstep(0.05, 0.25, w);   // (the faintest left out, smoothly)
        if (w <= 0.0) continue;
        float turn = (q.x - om * g.w) / (2.0 * M_PI_F);   // round the orbit, in the eddies' own frame
        // in cells: the field is the same every way in them, so turning it there leaves the eddies' shape be, but means it repeats
        // straight up nowhere (only up and out together, where the shear has carried the copy elsewhere on the orbit)
        float3 t = float3(512.0 * turn, 32.0 * x, 61.54 * zeta) + float3(512.0 * g.y, 256.0 * g.x, 128.0 * (5.0 * g.x + 3.0 * g.y));
        n += w * field.sample(rep, float3(t.x, 0.852 * t.y - 0.525 * t.z, 0.525 * t.y + 0.852 * t.z) * (1.0 / float3(512, 256, 128)), level(la)).x;
        ww += w * w;
    }
    if (ww <= 0.0) return 0.0;
    float v = 0.21 * SIGMA * SIGMA * WISP / (1.0 + stretch.w / (2.0 * along(q, stretch.xyz, u))) * (smoothstep(5.0, 4.0, la) * smoothstep(5.0, 4.0, la));   // 21% of the map's variance
    int l = min(int(la), 6);
    return float2(4.0 * sqrt(v / ww) * n, v * mix(FVARS[l], FVARS[l + 1], la - float(l)));   // (the texture holds ±4σ; independent generations, back to unit strength)
}

// how much gets through: nearly blocked is blocked, as the gas behind can be very bright
static inline float seen(float tr) { return max(tr - 0.015, 0.0) / 0.985; }
static void march(thread const Pieces &ps, float pt, float jit, float count, float pixa, constant Uniforms &u, constant float *rad, constant float4 *col,
                  texture3d<float> noise, texture3d<float> light, texture3d<float> eddies, bool fine, float strata, thread float3 &em, thread float &tr) {   // strata: how many depths a pixel's samples are spread over, with its neighbours'
    float S = 0.0, tau = 0.0, d = 1.0, T = 0.0, g = 1.0, next = 0.0; bool have = false;   // S: samples' worth of path so far
    float dc = 0.0; bool got = false;   // the last sample's density, times what the corona adds to its heating; whether there is one yet
    float3 end = 1e9; bool beyond = false;
    for (int k = 0; k < ps.K && tr > 0.015; k++) {
        Piece pc = ps[k]; Path h = unpack(pc); Curve c = curve(h, pt);
        float3 w = normalize(c.v); float along = dot(h.xa, w); bool past = along > 0.0;   // beyond the hole
        bool gap = distance(h.xa, end) > 0.02 * length(h.xa);
        if (gap || past != beyond) {
            beyond = past;
            // Entering gas. Samples sit at fixed places in space, not at fixed distances from here: seen at a shallow angle the
            // way in shifts a lot from pixel to pixel, and the samples shifting along with it would show up as ripples.
            if (T > 0.0) { float ab = 1.0 - exp(-tau * d / g); em += (seen(tr) - seen(tr * (1.0 - ab))) * bb(T, col); tr *= 1.0 - ab; }
            tau = 0.0; T = 0.0; have = false; got = false;
            float b = sqrt(dot(h.xa, h.xa) - along * along + 9.0);
            // = ∫ rate along a straight line, from a fixed place near this gas, so that it hardly changes from pixel to pixel
            float from = past ? 0.0 : -14.0;
            S = (asinh(along / b) - asinh(from / b)) * count * BASE / (HR * max(c.foot, 1.0));
            if (distance(h.xa, u.C.xyz) < 0.01 * length(h.xa)) S = 0.0;   // from inside the gas, every ray starts at the same place
            next = floor(S) + jit; if (next < S) next += 1.0;
        }
        end = h.xb;
        Node a = node(c, 0.0, pt, count, pixa, u, rad);
        // Nodes: as many as the light's shift and the gas's heat need to be followed in straight lines between them, to well
        // within 1% in brightness. Ten nearly everywhere; near the horizons they can change many times faster, and too few would show
        // as steps wherever a ray's pieces are cut differently from its neighbour's. (Samples are for the clouds: the shift and the
        // heat are taken from the nodes for each bit of path, whatever stretch of it a sample stands for.)
        // (always even, so that the middle and the end, needed to choose, are nodes too, and aren't worked out twice)
        Node last = node(c, 1.0, pt, count, pixa, u, rad), mid = node(c, 0.5, pt, count, pixa, u, rad);
        int M;
        {
            float lt = log(max(mid.T, 1.0)) - 0.5 * (log(max(a.T, 1.0)) + log(max(last.T, 1.0))), lg = log(mid.g) - 0.5 * (log(a.g) + log(last.g));
            M = 2 * clamp(int(ceil(40.0 * sqrt(abs(lt) + abs(lg)))), 5, 48);
        }
        bool sharp = fine && WISP > 0.0;
        for (int i = 1; i <= M && tr > 0.015; i++) {
            Node b = i == M ? last : 2 * i == M ? mid : node(c, float(i) / float(M), pt, count, pixa, u, rad);
            float L = c.len / float(M), dS = max(0.5 * L * (a.rate + b.rate), 1e-6), f0 = 0.0;
            float turnBy = b.q.x - a.q.x; turnBy -= 2.0 * M_PI_F * round(turnBy / (2.0 * M_PI_F));
            for (int guard = 0; guard < 2000 && next <= S + dS; guard++) {
                float f = saturate((next - S) / dS);
                if (!have) {   // take a sample
                    float3 q = float3(a.q.x + f * turnBy, mix(a.q.yz, b.q.yz, f));
                    float size = max(mix(a.foot, b.foot, f), GAP * length(c.v) / float(M) / dS);
                    // (spread over 3 × 3 pixels, the picture is averaged over them again, so the eddies needn't be sharper than that)
                    float2 fray = sharp ? eddy(q, size * (1.0 + (strata - 1.0) / 8.0), float4(w, length(c.v) / float(M) / dS / strata), u, eddies) : 0.0;
                    // the eddies carry the gas about, so the clouds' edges billow: by a quarter of their size (rms, at full strength). Much more
                    // and the mapping would fold the gas over on itself in places, which a flow can't do; seen edge on, the folds show as bright webs ...
                    float k = 0.25 / max(0.458 * SIGMA, 1e-3);   // (fray.x is 0.458 σ √WISP, rms)
                    q += float3(0.5 * HR, 0.125 * HR * q.y, 0.065) * (fray.x * k);
                    d = density(q.x, q.y, q.z, size, noise);
                    // ... and make it lumpier, by a log-normal factor of mean 1. Where the gas is thin, at the clouds' edges, that tears it up
                    d *= exp(fray.x - 0.5 * fray.y);
                    dc = 0.75 * d * (1.0 - CORONA + 1.5 * CORONA * lamp(q.x, q.y, q.z, light)); got = true;
                    have = true; next += 0.5;
                } else {       // the end of the stretch it stands for
                    float fm = 0.5 * (f + f0);
                    tau += L * (f - f0) * mix(a.thick, b.thick, fm); f0 = f;
                    T = mix(a.T, b.T, fm) * sqrt(sqrt(dc * mix(a.heat, b.heat, fm))); g = mix(a.g, b.g, fm);
                    float ab = 1.0 - exp(-tau * d / g);   // the gas sees a path length dλ/g
                    em += (seen(tr) - seen(tr * (1.0 - ab))) * bb(T, col); tr *= 1.0 - ab;
                    tau = 0.0; have = false; next += 0.5;
                }
            }
            tau += L * (1.0 - f0) * mix(a.thick, b.thick, 0.5 * (1.0 + f0));
            if (got && tr > 0.015 && dS < 2.0) {   // the rest of this bit of path, lit by the nodes either side of it (where samples are
                                                    // further apart than nodes: closer together, they follow the heat and the shift anyway)
                float fm = 0.5 * (1.0 + f0);
                T = mix(a.T, b.T, fm) * sqrt(sqrt(dc * mix(a.heat, b.heat, fm))); g = mix(a.g, b.g, fm);
                float ab = 1.0 - exp(-tau * d / g);
                em += (seen(tr) - seen(tr * (1.0 - ab))) * bb(T, col); tr *= 1.0 - ab; tau = 0.0;
            }
            S += dS; a = b;
        }
    }
    if (T > 0.0) { float ab = 1.0 - exp(-tau * d / g); em += (seen(tr) - seen(tr * (1.0 - ab))) * bb(T, col); tr *= 1.0 - ab; }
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
    for (int k = 0; k < min(ps.K, 3); k++) {
        Piece s = ps[k]; float3 a = float3(s.a[0], s.a[1], s.a[2]) / POS, b = float3(s.b[0], s.b[1], s.b[2]) / POS;
        l = max(l, distance(a, b) / max(abs(a.z - b.z), 1e-3));
        // … and 1 for gas so near that its finest detail (0.4 % of r) spans many pixels: sharing costs no sharpness there
        float za = a.z / (HR * length(a)), zb = b.z / (HR * length(b)), low = za * zb < 0.0 ? 0.0 : min(abs(za), abs(zb));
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
    if (WISP > 0.0) for (int k = 0; k < min(ps.K, 3); k++) {
        Piece s = ps[k]; float3 a = float3(s.a[0], s.a[1], s.a[2]) / POS, b = float3(s.b[0], s.b[1], s.b[2]) / POS, m = 0.5 * (a + b);
        float r = length(m), zeta = m.z / (HR * r);
        if (abs(zeta) > 3.0 || r < 1.0 || r > ROUT) continue;
        float gap = HR * sqrt(r * r + 9.0) * max(exp(0.5 * (unpackFoot(s.foot & 255u) + unpackFoot(s.foot >> 8))), 1.0) / BASE;   // M between samples, at one an M
        c = max(c, gap / along(float3(atan2(m.y, m.x) + u.view.w, r, zeta), normalize(b - a), u));
    }
    return uint(saturate(skims(ps, u)) * 65535.0 + 0.5) | uint(as_type<ushort>(half(min(c, 6e4)))) << 16;
}
static inline float spread(device const Rec &rec, constant Uniforms &u) {
    float sk = float(rec.spread & 65535u) / 65535.0, c = float(as_type<half>(ushort(rec.spread >> 16)));
    return max(sparse(u) * sk, WISP > 0.0 ? smoothstep(0.7, 1.4, c / (float(u.pace.x) / 16.0)) : 0.0);
}
static void flush(thread Rec &rec, thread Piece *buf, thread int &nb, thread int &chunks, thread bool &full, device Piece *pool, device atomic_uint &used, uint room,
                  float pt, float jit, float pixa, constant Uniforms &u, constant float *rad, constant float4 *col, texture3d<float> noise, texture3d<float> light, texture3d<float> eddies, thread float3 &em, thread float &tr) {
    uint at0 = atomic_fetch_add_explicit(&used, uint(nb), memory_order_relaxed);
    if (!full && at0 + uint(nb) <= room) { for (int i = 0; i < nb; i++) pool[at0 + uint(i)] = buf[i]; rec.more[chunks++] = at0 * 16u + uint(nb); }
    else { full = true; Pieces q = just(buf, nb); march(q, pt, jit, 12, pixa, u, rad, col, noise, light, eddies, false, 1.0, em, tr); }
    nb = 0;
}
static void keep(Piece p, thread Rec &rec, thread int &n, thread Piece *buf, thread int &nb, thread int &chunks, thread bool &full, device Piece *pool, device atomic_uint &used, uint room,
                 float pt, float jit, float pixa, constant Uniforms &u, constant float *rad, constant float4 *col, texture3d<float> noise, texture3d<float> light, texture3d<float> eddies, thread float3 &em, thread float &tr) {
    if (full || chunks == RUNS) { Pieces q = just(&p, 1); march(q, pt, jit, 12, pixa, u, rad, col, noise, light, eddies, false, 1.0, em, tr); return; }
    buf[nb++] = p; n++;
    if (nb == CHUNK) flush(rec, buf, nb, chunks, full, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, em, tr);
}

kernel void traceRays(constant Uniforms &u [[buffer(0)]], device Rec *recs [[buffer(1)]], device float4 *dirs [[buffer(2)]],
                      constant float *rad [[buffer(3)]], constant float4 *col [[buffer(4)]], texture3d<float> noise [[texture(0)]], texture3d<float> eddies [[texture(1)]], texture3d<float> light [[texture(2)]],
                      device Piece *pool [[buffer(5)]], device atomic_uint &used [[buffer(6)]], constant uint &room [[buffer(7)]],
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
    Piece buf[CHUNK]; int nb = 0, chunks = 0; bool full = false;   // the next run for the overflow buffer; no more room there
    for (int c = 0; c < RUNS; c++) rec.more[c] = 0;
    Path h; bool open = false; int n = 0; float3 vo = 0.0;   // vo: the velocity where the piece began
    float tau = 0.0, rPrev = 0.0;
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
        if (r > RESC) { esc = true; break; }
        rPrev = r;

        bool far = r > ROUT + 2.0;
        float dt;
        if (far) dt = min(0.3 * r, r - (ROUT + 1.0)) / max(sqrt(v2), 1e-3);
        else {
            dt = min(STEPMAX, max(r < RH ? 0.1 : 0.025, NSTEP * abs(r - RH)));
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
        float3 ex1 = dx1, ex2 = dx2;   // (the beam where the step began)
        {   // (all the way out: where it ends up in the sky, too, depends on it)
            float3 ax, ap, bx, bp;
            dgeo(x, p, pt, g, dx1, dp1, dq1, ax, ap); dgeo(x1, p1, pt, g1, dx1 + dt * ax, dp1 + dt * ap, dq1, bx, bp);
            dx1 += 0.5 * dt * (ax + bx); dp1 += 0.5 * dt * (ap + bp);
            dgeo(x, p, pt, g, dx2, dp2, dq2, ax, ap); dgeo(x1, p1, pt, g1, dx2 + dt * ax, dp2 + dt * ap, dq2, bx, bp);
            dx2 += 0.5 * dt * (ax + bx); dp2 += 0.5 * dt * (ap + bp);
        }

        // the part of this step, ta to tb, within 4 H of the midplane
        float ba = 4.0 * HR * r, bz = 4.0 * HR * g1.r, qa = abs(x.z) - ba, qb = abs(x1.z) - bz, ta = 0.0, tb = 1.0;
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
                h.fa = beamOf(mix(ex1, dx1, ta), mix(ex2, dx2, ta), vo, h.xa, u.C.xyz, pixa);
            }
            h.len += (tb - ta) * dt;
            h.xb = x + tb * (dt * g.v + tb * (c2 + tb * c3)); h.pb = p + tb * (dt * g.a + tb * (e2 + tb * e3));
            h.fb = beamOf(mix(ex1, dx1, tb), mix(ex2, dx2, tb), mix(g.v, g1.v, tb), h.xb, u.C.xyz, pixa);
            float3 m = 0.5 * (h.xa + h.xb); float rm = max(length(m), 0.5);
            tau += depth(rm) * layer(0.5 * (x.z + x1.z) / (HR * rm)) / (HR * rm) * min((tb - ta) * dt, 4.0 * HR * rm);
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
                Path q = h; q.xb = xs; q.pb = ps; q.fb = fs; q.len = h.len - (tb - sc) * dt;
                if (q.len >= 1e-3) keep(pack(q), rec, n, buf, nb, chunks, full, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, em, tr);
                if (tau > 20.0 || tr < 0.005) { open = false; break; }
                h.xa = xs; h.pa = ps; h.fa = fs; vo = vs; h.len = (tb - sc) * dt;
            }
        }
        // close the piece when it leaves the gas (or, in one long step, has got too long again)
        if (open && (!in || tb < 1.0 || tooLong(h.xa, h.pa, vo, h.xb, h.pb, mix(g.v, g1.v, tb), mix(r, g1.r, tb), fall))) {
            if (h.len >= 1e-3) keep(pack(h), rec, n, buf, nb, chunks, full, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, em, tr);
            open = false;
            if (tau > 20.0 || tr < 0.005) break;   // (even a thin patch of cloud stops all the light by then)
        }
        x = x1; p = p1; g = g1;
    }
    if (open) keep(pack(h), rec, n, buf, nb, chunks, full, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, em, tr);
    if (nb > 0) flush(rec, buf, nb, chunks, full, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, em, tr);
    rec.spread = spreadOf(of(rec, pool), u);
    for (int i = 0; i < 3; i++) rec.em[i] = half(min(em[i], 6e4));
    rec.tr = half(tr);
    recs[at] = rec;
    if (esc) {
        // the direction, and how it changes a pixel across and down: exact, from the beam (where the neighbours' rays end up says
        // the same only where they end up nearby, which near the shadow's edge and the rings round it they don't)
        float lp = length(p); float3 d = p / lp, j1 = (dp1 - dot(dp1, d) * d) / lp, j2 = (dp2 - dot(dp2, d) * d) / lp;
        float3x3 R = float3x3(float3(u.view.z, u.view.y, 0.0), float3(-u.view.y, u.view.z, 0.0), float3(0.0, 0.0, 1.0));   // (turned with the sky)
        d = R * d; j1 = R * j1; j2 = R * j2;
        float3 e1 = skyE1(d), e2 = cross(d, e1);
        half4 J = half4(clamp(float4(dot(j1, e1), dot(j1, e2), dot(j2, e1), dot(j2, e2)) / pixa, -6e4, 6e4));
        dirs[at] = float4(octIn(d), as_type<float>(J.xy), as_type<float>(J.zw));
    } else dirs[at] = float4(9.0, 0.0, 0.0, 0.0);   // (none)
}

// ─────────────────────────── the sky ───────────────────────────
// The galaxy from inside: a band of starlight, a warm bulge, and dust. Baked into a cube map as (light, dust, T, band).
static float fbm3(float3 x, uint s) { float v = 0.0, a = 0.5; for (int o = 0; o < 4; o++) { v += a * vnoise3(x, s + uint(o)); x *= 2.03; a *= 0.5; } return v / 0.9375; }
static float fbm(float3 x, uint s) { float v = 0.0, a = 0.5; for (int o = 0; o < 6; o++) { v += a * vnoise3(x, s + uint(o)); x = x.yzx * 2.07 + 1.7; a *= 0.55; } return v / 1.08; }
kernel void bakeSky(texturecube<float, access::write> out [[texture(0)]], uint3 id [[thread_position_in_grid]]) {
    float2 q = (float2(id.xy) + 0.5) / float(out.get_width()) * 2.0 - 1.0;
    float3 f[6] = { float3(1, -q.y, -q.x), float3(-1, -q.y, q.x), float3(q.x, 1, q.y), float3(q.x, -1, -q.y), float3(q.x, -q.y, 1), float3(-q.x, -q.y, -1) };
    float3 d = normalize(f[id.z]), gc = normalize(float3(-1.0, 0.40, 0.30)), n = normalize(cross(gc, float3(0.25, 0.75, 0.62)));
    float l = acos(clamp(dot(normalize(d - n * dot(d, n) + 1e-6), gc), -1.0, 1.0));
    float3 wp = float3(fbm3(d * 3.0, 5u), fbm3(d * 3.0 + 7.0, 6u), fbm3(d * 3.0 + 13.0, 7u)) - 0.5;
    float b0 = asin(clamp(dot(d, n), -1.0, 1.0)), b = b0 + 0.06 * wp.x, wid = 0.085 + 0.06 * exp(-l * l / 0.12);
    float band = exp(-b * b / (2.0 * wid * wid)) * (0.30 + 0.70 * exp(-l * l / 1.1)), bulge = exp(-(b0 * b0 * 2.0 + l * l) / 0.030);
    float cloud = fbm(d * 22.0 + 2.0 * wp, 11u), dust = fbm(d * 15.0 + 3.0 * wp, 29u);
    float tau = 3.5 * smoothstep(0.40, 0.70, dust) * exp(-b * b / 0.0035) + 1.3 * smoothstep(0.46, 0.75, dust) * exp(-b * b / 0.025);
    float young = smoothstep(0.50, 0.75, cloud) * (1.0 - bulge), T = mix(mix(5200.0, 4300.0, bulge), 7000.0, young);
    out.write(float4(0.075 * band * (0.35 + 2.6 * cloud * cloud * cloud) + 0.11 * bulge, tau, T * 1e-3, band), id.xy, id.z);
}
// jx, jy: how the direction changes per pixel; g: the camera's shift; star: pixels per reference pixel
static float3 sky(float3 d, float3 jx, float3 jy, float g, float pixa, float star, texturecube<float> cube, constant float4 *col) {
    constexpr sampler s(filter::linear, mip_filter::linear);
    float4 gal = cube.sample(s, d, gradientcube(jx, jy));
    float3 ext = exp(-gal.y * float3(0.75, 1.0, 1.32)); float T = gal.z * 1e3;
    float3 rgb = max(XYZ2RGB * (gal.x * bb(g * T, col) / bb(T, col).y), 0.0) * ext, xyz = 0.0;
    // stars are true points: lensing magnifies their brightness but not their size
    float xx = dot(jx, jx), xy = dot(jx, jy), yy = dot(jy, jy), det = max(xx * yy - xy * xy, 1e-20), mag = min(pixa * pixa / sqrt(det), 6.0);
    for (int k = 0; k < 3; k++) {
        float S = k == 0 ? 34.0 : k == 1 ? 80.0 : 170.0; uint h = uint(k) * 7919u + 17u;
        float3 c = floor(d * S); int3 ic = int3(c);
        if (h31(ic, h) >= (k == 0 ? 0.05 : 0.04 + 0.6 * gal.w)) continue;
        float3 del = normalize((c + 0.3 + 0.4 * float3(h31(ic, h + 1u), h31(ic, h + 2u), h31(ic, h + 3u))) / S) - d;
        float a = dot(del, jx), b = dot(del, jy), px = (a * yy - b * xy) / det, py = (b * xx - a * xy) / det;
        float m = (k == 2 ? 0.4 : 1.0) * (0.04 + 2.5 * pow(h31(ic, h + 5u), 12.0)), s0 = (0.6 + 0.35 * m) * star;
        float s2 = s0 * s0 + 1.0 / 12.0 + 0.25 * saturate(1.0 - star);   // the pixel's own footprint
        float Ts = 3300.0 * pow(10.0, 0.9 * pow(h31(ic, h + 4u), 1.6));
        xyz += m * s0 * s0 / s2 * mag * exp(-(px * px + py * py) / (2.0 * s2)) * smoothstep(0.28, 0.14, length(del) * S) * bb(g * Ts, col) / bb(Ts, col).y;
    }
    return rgb + max(XYZ2RGB * xyz, 0.0) * mix(ext, float3(1), 0.4);   // some stars lie in front of the dust
}

// ─────────────────────────── the picture ───────────────────────────
// The picture boiled down to a small map of the gas's light, and per cell the sums the exposure meter needs.
kernel void reduce(texture2d<float> hdr [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], device float2 *sums [[buffer(0)]],
                   constant Uniforms &u [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    uint2 dim = uint2(out.get_width(), out.get_height()), lo = id * u.size.xy / dim, hi = max((id + 1) * u.size.xy / dim, lo + 1);
    float3 c = 0.0; float2 s = 0.0;
    for (uint y = lo.y; y < hi.y; y++) for (uint x = lo.x; x < hi.x; x++) {
        float4 t = hdr.read(uint2(x, y)); float Y = t.w / u.film.x;
        c += t.xyz; s += float2(Y * Y, Y);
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

kernel void shade(constant Uniforms &u [[buffer(0)]], device const Rec *recs [[buffer(1)]], constant float *rad [[buffer(3)]], constant float4 *col [[buffer(4)]],
                  texture3d<float> noise [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], texture3d<float> eddies [[texture(2)]], texture3d<float> light [[texture(3)]],
                  device const Piece *pool [[buffer(5)]], uint2 id [[thread_position_in_grid]]) {
    uint W = u.size.x, H = u.size.y;
    device const Rec &rec = recs[id.y * W + id.x];
    Pieces ps = of(rec, pool);
    float sp = saturate(2.0 * spread(rec, u) - 1.0), pixa = 2.0 * u.view.x / float(W), jit = mix(0.5, depthOf(id), sp), pt = startRay(float2(id) + 0.5, float2(W, H), u).w;
    float3 xyz = 0.0; float Tr = 1.0;
    if (ps.K > 0) march(ps, pt, jit, float(u.pace.x) / 16.0, pixa, u, rad, col, noise, light, eddies, true, 1.0 + float(TILE * TILE - 1) * sp, xyz, Tr);
    xyz += Tr * float3(rec.em[0], rec.em[1], rec.em[2]); Tr *= float(rec.tr);
    float3 rgb = min(max(XYZ2RGB * (xyz * u.film.x), 0.0), 6e4);
    out.write(bad(rgb.r + rgb.g + rgb.b + Tr) ? float4(0) : float4(rgb, Tr), id);
}

kernel void backdrop(constant Uniforms &u [[buffer(0)]], device const float4 *dirs [[buffer(2)]], constant float4 *col [[buffer(4)]],
                     texturecube<float> cube [[texture(0)]], texture2d<float, access::write> back [[texture(1)]], uint2 id [[thread_position_in_grid]]) {
    uint W = u.size.x, H = u.size.y, at = id.y * W + id.x;
    float pixa = 2.0 * u.view.x / float(W); float4 o = dirs[at]; float3 sk = 0.0;
    if (o.x < 2.0) {
        float3 d = octOut(o.xy), e1 = skyE1(d), e2 = cross(d, e1);
        float4 J = float4(float2(as_type<half2>(o.z)), float2(as_type<half2>(o.w))) * pixa;
        float g = 1.0 / abs(startRay(float2(id) + 0.5, float2(W, H), u).w);   // (p_t: the same all along the ray)
        sk = SKY * sky(d, J.x * e1 + J.y * e2, J.z * e1 + J.w * e2, g, pixa, u.film.y, cube, col);
    }
    back.write(bad(sk.r + sk.g + sk.b) ? float4(0) : float4(min(sk, 6e4), 1), id);
}

kernel void resolve(constant Uniforms &u [[buffer(0)]], device const Rec *recs [[buffer(1)]], texture2d<float, access::read> lit [[texture(0)]], texture2d<float, access::read> back [[texture(1)]],
                    texture2d<float, access::write> hdr [[texture(2)]], device const Piece *pool [[buffer(5)]], uint2 id [[thread_position_in_grid]]) {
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
