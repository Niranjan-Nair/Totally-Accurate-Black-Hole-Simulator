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

// The pixel a thread of the hot flow's tracing is for: across a strip, or (size.w > 0) half of a checkerboard; false past the right edge
static inline bool pixelOf(uint2 gid, constant uint4 &size, thread uint2 &px) {
    px = size.w == 0 ? gid + uint2(0, size.z) : uint2(2 * gid.x + ((gid.y + size.w - 1) & 1), gid.y);
    return px.x < size.x;
}

struct Uniforms {
    float4 C;              // camera position
    float4 K;              // Kerr–Schild k there; w: f
    float4 U0, E0, E1, E2; // ray at screen position s: V = U0 + (E0 + s.x E1 + s.y E2) / √(1 + us²|s|²)
    float4 view;           // us, sin(az), cos(az), az
    float4 film;           // exposure, star scale, free fall, –
    uint4  size;           // width, height, first row of this strip; w: 0, or 1 + which half of a checkerboard is traced (pixel (x, y) with x + y even: 0)
    uint4  pace;           // samples along each ray, –, –, –
    float4 fine[16];       // the same as below for the small eddies
    float4 gen[16];        // turbulence, two generations in each of 8 zones of radius: texture offset (xy), weight, age
    float4 stale;          // x: how much older the gas map is than this moment, M of the disc's time (it is made every other frame)
                           // y: how long light takes from near the hole to the camera, M
    float4 echo[16];       // the corona's light, next to its mean, at 64 moments going back from now, ECHO.y apart (M)
    float4 echoInfo;       // x: 1 if it varies; y: the spacing; z: the jets' table's spacing
    float4 jecho[16];      // the same, longer ago and coarser: for the jets, whose plasma takes thousands of M to get far
};

// The fluid grid (stepFlow): its step, and where its cells are: radius rmin e^{(j+½) dl}, j up from 0
static inline float sq(float x) { return x * x; }
struct Flow {   // row0: the first ring a dispatch steps (a multiple of 8: the inner rings step more often)   // epi: gravity that gives Kerr's epicycles (see flowGrav)   // fargo: orbital advection on; solver: 1 HLLC + MC, 0 Rusanov + minmod   // field: the dynamo's strength (0: no field); eta: resistivity, as α
    float dt, time, rmin, dl, rh, beta, isco, cs, force, alpha, field, eta, fargo, solver;
    int stage;
    float spin, epi;
    int row0;
};

// A ray's path through the gas, as cubic pieces (end points, momenta, affine length, how wide the pixel's beam of light is at either end:
// see beam), and the light of whatever lies beyond them. The pieces are kept together for all the rays, as many as each has (most of a
// picture can have none or one: room for a few in every pixel's record would mostly go unused).
struct Piece {   // ta, tb: coordinate time at either end, M (< 0: before now)
    short a[3], b[3];
    half pa[3], pb[3];
    half len;
    ushort foot;
    half ta, tb;
};

// They are kept as the points where they begin and end: one piece's end is the next one's start, the very same numbers, wherever the
// ray goes on through the gas, so that point is kept once (18 bytes a piece instead of 32; where the ray leaves the gas and comes back,
// the two ends are both kept). from: whether a piece starts at this point; len: its length.
struct Point {
    short x[3];
    half p[3];
    half t;
    half len;
    uchar foot, from;
};

struct Rec {   // jet: the jets' light in front of the disc (XYZ)   // spread: see spreadOf   // more: where its points are, in up to three runs of up to CHUNK (start × 16 + how many)
    half em[3];
    half tr;
    uint more[3];
    uint spread;
    half jet[3];
    half pad;
};

constant int CHUNK = 15, RUNS = 3;   // (each run starts with the last one's last point: 42 pieces at most, more than a fall through a see-through disc takes)
#define POS (32000.0 / (ROUT + 6.0))   // position units per M

constant float3x3 XYZ2RGB = float3x3(float3(3.2406, -0.9689, 0.0557), float3(-1.5372, 1.8758, -0.2040), float3(-0.4986, 0.0415, 1.0570));

static inline bool bad(float x) { return (as_type<uint>(x) & 0x7fffffffu) >= 0x7f800000u; }   // NaN or ∞, fast-math proof

// ─────────────────────────── noise ───────────────────────────
static inline uint hu(uint x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}
static inline float h21(uint2 p, uint s) { return float(hu(p.x * 1597334677u ^ hu(p.y ^ s * 3812015801u))) / 4294967295.0; }
static inline float h31(int3 p, uint s) { return float(hu(uint(p.x) * 1597334677u ^ hu(uint(p.y) * 3812015801u ^ hu(uint(p.z) ^ s * 2654435761u)))) / 4294967295.0; }
static float vnoise3(float3 x, uint s) {
    float3 i = floor(x), f = x - i, u = f * f * (3.0 - 2.0 * f);
    int3 c = int3(i);

    return mix(mix(mix(h31(c, s), h31(c + int3(1, 0, 0), s), u.x), mix(h31(c + int3(0, 1, 0), s), h31(c + int3(1, 1, 0), s), u.x), u.y),
               mix(mix(h31(c + int3(0, 0, 1), s), h31(c + int3(1, 0, 1), s), u.x), mix(h31(c + int3(0, 1, 1), s), h31(c + int3(1, 1, 1), s), u.x), u.y), u.z);
}

