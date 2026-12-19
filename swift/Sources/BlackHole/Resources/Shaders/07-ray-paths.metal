// ─────────────────────────── the rays' paths through the gas ───────────────────────────
// How a ray's path is kept (as cubic pieces, in the ray cache), and how the gas along it is lit: radiative transfer, the turbulence
// finer than the gas map, the corona's light. Used by tracing (08-trace) and by shading.
struct Path {   // fa, fb: ln of the beam's width at either end, next to what it would be in flat space
    float3 xa, xb, pa, pb;
    float len, fa, fb, ta, tb;
};

// (8 bits each, in steps of 5%: the same at the end of one piece and the start of the next, as both are the same number)
static inline uint packFoot(float f) { return uint(clamp((f + 4.0) * (255.0 / 12.0) + 0.5, 0.0, 255.0)); }
static inline float unpackFoot(uint q) { return float(q) * (12.0 / 255.0) - 4.0; }

// The points at either end of a piece (positions in POS units, momenta and times as halves, the beam in 5% steps)
static Point startOf(Path h) {
    Point a;

    for (int i = 0; i < 3; i++) {
        a.x[i] = short(clamp(h.xa[i] * POS, -32767.0, 32767.0));
        a.p[i] = half(h.pa[i]);
    }

    a.t = half(clamp(h.ta, -6e4, 6e4));
    a.len = half(h.len);
    a.foot = uchar(packFoot(h.fa));
    a.from = 1;
    return a;
}

static Point endOf(Path h) {
    Point b;

    for (int i = 0; i < 3; i++) {
        b.x[i] = short(clamp(h.xb[i] * POS, -32767.0, 32767.0));
        b.p[i] = half(h.pb[i]);
    }

    b.t = half(clamp(h.tb, -6e4, 6e4));
    b.len = 0.0h;
    b.foot = uchar(packFoot(h.fb));
    b.from = 0;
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

    for (int i = 0; i < 3; i++) {
        s.a[i] = a.x[i];
        s.b[i] = b.x[i];
        s.pa[i] = a.p[i];
        s.pb[i] = b.p[i];
    }

    s.len = a.len;
    s.foot = ushort(a.foot) | ushort(b.foot) << 8;
    s.ta = a.t;
    s.tb = b.t;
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
    // foot: the beam at the start; fs + fd t: ln of it, along the piece; ta + td t: time
    float3 x, v, c2, c3, p, a, e2, e3;
    float len, foot, fs, fd, ta, td;

    float footAt(float t) const thread { return exp(fs + fd * t); }
    float3 at(float t) const thread { return x + t * (v + t * (c2 + t * c3)); }
    float3 dir(float t) const thread { return p + t * (a + t * (e2 + t * e3)); }
};

static Curve curve(Path h, float pt) {
    Geo a = geo(h.xa, h.pa, pt), b = geo(h.xb, h.pb, pt);
    Curve c;
    float3 va = a.v * h.len, vb = b.v * h.len, D = h.xb - h.xa, aa = a.a * h.len, ab = b.a * h.len, E = h.pb - h.pa;

    c.x = h.xa;
    c.v = va;
    c.c2 = 3.0 * D - 2.0 * va - vb;
    c.c3 = va + vb - 2.0 * D;
    c.p = h.pa;
    c.a = aa;
    c.e2 = 3.0 * E - 2.0 * aa - ab;
    c.e3 = aa + ab - 2.0 * E;
    c.len = h.len;
    c.fs = h.fa;
    c.fd = h.fb - h.fa;
    c.foot = exp(c.fs);
    c.ta = h.ta;
    c.td = h.tb - h.ta;
    return c;
}

// Radiative transfer along a ray's pieces of path: the gas absorbs and glows as a grey atmosphere heated from within in
// proportion to its density, T⁴ = ¾ T_eff⁴ (τ(1 − τ/τ₀) + ⅔), with τ the optical depth to the surface above.
// Everything but the clouds varies smoothly, so it is worked out at a few nodes and interpolated. In between, the clouds are
// sampled as closely as their size calls for, at a spacing that runs on smoothly from piece to piece.
// (a see-through disc seen from within can take ~25 pieces; past RUNS × CHUNK, they are lit as the rays are traced)
// A ray's pieces, wherever they are kept: points in hand, or in the runs a record points to. Read in order, with next.
struct Pieces {
    thread const Point *hand;
    int nh;
    device const Point *pool;
    uint more[RUNS];
};

static inline Pieces just(thread const Point *p, int n) {
    Pieces q;

    q.hand = p;
    q.nh = n;
    q.pool = nullptr;
    for (int c = 0; c < RUNS; c++) q.more[c] = 0;
    return q;
}

static inline Pieces of(device const Rec &rec, device const Point *pool) {
    Pieces q;

    q.hand = nullptr;
    q.nh = 0;
    q.pool = pool;
    for (int c = 0; c < RUNS; c++) q.more[c] = rec.more[c];
    return q;
}

static inline Pieces of(thread const Rec &rec, device const Point *pool) {
    Pieces q;

    q.hand = nullptr;
    q.nh = 0;
    q.pool = pool;
    for (int c = 0; c < RUNS; c++) q.more[c] = rec.more[c];
    return q;
}

// The piece after the one at k (run, point; start at 0): false when there are no more
static bool nextPiece(thread const Pieces &ps, thread int2 &k, thread Piece &out) {
    while (k.x < RUNS) {
        int m = ps.hand ? (k.x == 0 ? ps.nh : 0) : int(ps.more[k.x] & 15u);

        if (k.y + 1 < m) {
            Point a = ps.hand ? ps.hand[k.y] : ps.pool[(ps.more[k.x] >> 4) + uint(k.y)];
            k.y++;

            if (a.from != 0) {
                out = join(a, ps.hand ? ps.hand[k.y] : ps.pool[(ps.more[k.x] >> 4) + uint(k.y)]);
                return true;
            }
        } else {
            k.x++;
            k.y = 0;
        }
    }

    return false;
}

// the light's shift g and the gas's temperature at t along a piece, as node has them: all that choosing how many nodes needs
static inline float2 shiftAt(thread const Curve &c, float t, float pt, constant float *rad) {
    float3 x = c.at(t);
    float3 g = gas(x, rKS(x), c.dir(t), pt, rad);

    return float2(max(g.x, 1e-3), g.x * g.y);
}

struct Node {   // back: how far the gas has turned since the light left it   // q: (φ, r, ζ); thick: optical depth per λ; rate: samples per λ
    float3 q;
    float thick, rate, heat, T, g, foot, back, dil, when;
};

static Node node(thread const Curve &c, float t, float pt, float fine, float pixa, constant Uniforms &u, constant float *rad, texture2d<float> deep, texture2d<float> swell) {
    float3 x = c.at(t), p = c.dir(t);
    Node n;
    float r = rKS(x);

    // Light-travel delay: the gas map holds the disc now; this light left it a time T < 0 ago, when the gas now at φ − Ω T was at φ
    // (Cunningham & Bardeen 1973). The clumps, the eddies and the corona's shadows all turn with it.
    float when = c.ta + c.td * t, om = kep(max(r, RIN)).x;

    n.back = om * when;
    n.when = when;

    float phi = atan2(x.y, x.x) + u.view.w - n.back, sw = swellAt(r, phi + STALESIGN * om * u.stale.x, swell);   // (the disc's own thickness here: swellAt; baked with the gas map, so as stale)
    float H = hr(r) * sw * r, z = x.z / H, az = abs(z), e = fall(az), whole = depth(r), up = whole * above(az, e);
    float3 g = gas(x, r, p, pt, rad);

    n.dil = g.z;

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

        if (DEEP > 0.0) {
            float R = 6.0 * r / RIN;
            e *= 1.0 - smoothstep(6.6, 7.6, R) * (1.0 - smoothstep(16.0, 17.0, R));
        }

        if (any(e != 0.0)) {
            float ct = x.z / r, om1 = om * (1.0 + e.x), vr = e.y * om * r;   // (dr/dt)
            float t0 = hotUt(r, ct, 0.0, om), t1 = hotUt(r, ct, vr, om1);
            float e0 = flowEnergy(x, p, pt, r, t0, 0.0, t0 * om), e1 = flowEnergy(x, p, pt, r, t1, t1 * vr, t1 * om1);
            if (t0 > 0.0 && t1 > 0.0 && e0 > 1e-6 && e1 > 1e-6) g.x *= e0 / e1;
        }
    }

    n.g = max(g.x, 1e-3);
    n.T = g.x * g.y;
    n.thick = r < ROUT && g.x > 0.0 ? whole * layer(az, e) * funnel(x, r) / H : 0.0;
    n.heat = up * (1.0 - up / max(whole, 1e-3)) + 2.0 / 3.0;

    float foot = c.footAt(t);

    n.foot = pixa * length(x - u.C.xyz) * foot;
    n.rate = fine * BASE * length(c.v) / (c.len * max(hr(r) * min(sw, 1.0), 0.25 * HR) * sqrt(r * r + 9.0) * max(foot, 1.0));   // (thinned: finer)
    return n;
}

// How many times round the orbit the fine eddies' field goes: once in a disc of H/R 0.08, where its eddies are 0.61 H long, and in a
// thinner one as many more times as keeps them so (once in any disc, they came out 5 H long at H/R 0.01, and drew it as silk)
#define TURNS max(round(0.08 / HR), 1.0)

// how long the finest eddies are along direction w (x, y, z), at q: they are 0.61 × 0.125 × 0.065 H round, out and up
static inline float along(float3 q, float3 w, constant Uniforms &u) {
    float a = q.x - u.view.w, cp, sp = sincos(a, cp), wr = w.y * sp + w.x * cp, wp = w.y * cp - w.x * sp;
    float3 e = float3(wp * HR * TURNS / 0.049, wr / 0.125, w.z / 0.065);

    return HR * q.y * rsqrt(max(dot(e, e), 1e-12));
}

// The surface of an opaque disc: 1 where the mean optical depth above, tau of `whole` top to bottom, is under 1 (the photosphere), 0 in
// the disc's body, some 30 deep. A see-through disc has none. Three things are different there, the first two as stratified radiation-MHD simulations
// of discs find, held up by gas or by light alike:
// · The turbulence is stronger (rough: how many times, in ln ρ, at every scale). Deep down the gas is nearly incompressible; here
//   magnetic forces outdo its pressure and tear it into clumps and gaps. The spread of ln ρ is 0.9 at the photosphere, with tails to ten
//   times above and below the mean, and 0.55 where the light is made, several deep (Blaes, Hirose & Krolik 2007, ApJ 664, 1057, fig. 16),
//   from a few per cent in the body (fig. 17; Hirose, Krolik & Stone 2006, ApJ 640, 901, fig. 12). 0.82 for the map's share of it: the
//   finer eddies bring the other 21% of the variance.
// · The temperature hardly follows the clumps: light diffuses through them faster than they change, and keeps it "generally quite
//   uniform at any given altitude" (Hirose et al., § 3.3.3; Davis et al. 2009, ApJ 703, 569, § 4.1). Where the light is made, the
//   radiation's energy (∝ T⁴) varies by 0.2 where ln ρ varies by 0.8 (Hirose et al., fig. 12): so the heating there follows the density
//   averaged over a scale height, times the clumps' own to the power WARMTH. (Denser taken as warmer, as in a compression: the figure
//   gives only the amounts.) A clump then shows mostly by what it hides, the hotter gas below it.
// · Light gets out through the gaps more easily than through the same gas spread evenly, so the surface settles cooler, and the disc
//   gives off what heats it, no more. LEAK: by how much less T⁴, for each unit of ln ρ's variance. Fitted: with it, ten discs (thin to
//   thick, face-on to edge-on, contrast 0.2–0.7) come within −2 to +5% of their light without any clumps; without it, +2 to +16%.
#define WARMTH 0.25
#define LEAK 0.14
static inline float surface(float tau, float whole) { return smoothstep(3.4, 0.0, log(max(tau, 1.0))) * smoothstep(2.0, 10.0, whole); }
static inline float rough(float top) { return mix(1.0, max(0.82 / max(SIGMA, 0.35), 1.0), top); }   // (a disc made smoother than the usual 0.35 has a smoother surface, too)

// The share of the clouds' variance that a gas map of this size blurs away (bakeRings: the same levels of the same noise, unsheared)
static inline float lost(float3 size) {
    float3 vox = float3(RSPAN, 2.0 * M_PI_F, 8.0 * HR) / size / HR;
    float big = clamp(log2(vox.x * 8.0 / 0.6), 0.0, 6.99), tiny = clamp(log2(max3(vox.x / 0.031, vox.y / 0.109, vox.z / 0.025)), 0.0, 6.99);
    float b = mix(VARS[int(big)], VARS[int(big) + 1], fract(big)), t = tiny < 4.5 ? mix(VARS[int(tiny)], VARS[int(tiny) + 1], fract(tiny)) : 0.0;

    return saturate(BIG * (1.0 - b) + SMALL * (1.0 - t));
}

#define FINER 12.0
#define LAYERS 4

// Fine detail: the turbulence below what the gas map holds, everywhere in the gas.
// · Statistics. MHD turbulence keeps cascading to smaller scales, and its density stays log-normal all the way down (Kowal, Lazarian &
//   Beresnyak 2007; Beckwith et al. 2008), so the scales the map can't hold multiply its density by one more log-normal factor, of mean 1.
//   For a Kolmogorov-like spectrum, the scales below a tenth of the largest hold (1/10)^(2/3) ≈ 21% of the variance in ln ρ: at full
//   strength (WISP = 1) that is what it gets, and with it what the map should hold but is too coarse for (lost): in a thin disc, most
//   of the small clouds.
// · Shape. Eddies are flat and drawn out along the orbit: the map's smallest are 1 × 0.25 × 0.13 H (Beckwith et al., table 1). These are
//   about half that, 0.61 × 0.125 × 0.065 H, and the field carries the spectrum on down from there, to what the pixel can show.
// · Life. They turn with the gas, are sheared by it and replaced as they wind up, as the map's small eddies are (the same generations:
//   two at a time, half a life apart, as sin and cos of age, so that together they always have the same strength).
// · The field (FineField) is a Gaussian random field with a Kolmogorov spectrum. It repeats only TURNS times round the orbit, every
//   8 H out and 2 H up, and is turned so that it repeats straight up nowhere; each zone and generation of eddies sees a different part
//   of it. So it shows no pattern. 3D, worked out at every sample, blurred to the pixel's size, as the light summed over that much gas would be.
// · Light summed along a stretch of ray many eddies long sees their average, which varies less: by 2ℓ/stretch, ℓ the eddies' length
//   along the ray. stretch: (direction, length).
// · Closer up. The field's cells are 1.6% of H across, and the cascade goes on far below them (Kawazura & Kimura 2024, arXiv:2404.09252:
//   a constant flux of energy as far as 8192² × 4096 cells resolve). Where the pixel and the samples are finer than that, the same
//   field is laid over itself FINER times smaller, again and again: Kolmogorov's spectrum looks the same at every scale but for its
//   strength, ∝ ℓ^(1/3). Each layer fades in as the first does, and isn't read before.
//   These layers change only how deep one sees, not how much the gas is heated (see surface). Hence two results.
// most: the first layer's variance, unblurred. q: (φ, r, ζ). back: as Node's. Returns the change in ln ρ that the heating follows and
// its variance, then the whole change in ln ρ and its variance.
static float4 eddy(float3 q, float back, float size, float4 stretch, float most, constant Uniforms &u, texture3d<float> field) {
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

    // (zones blend over a fifth of their width, ~1 H)
    int j = clamp(int(g0), 0, 6);
    float f = saturate(5.0 * (g0 - float(j)) - 2.0) * 0.5 * M_PI_F;
    float cf, sf = sincos(f, cf);

    // The generations add as independent fields, Σ w_k F_k, of variance Σ w_k². Stochastically again: one of them, k with chance
    // w_k² / Σ w², scaled by √(Σ w²), has the same mean (0) and variance, and the samples a pixel averages blend them as the sum did.
    // One read instead of two to four.
    float w4[4], ww = 0.0;

    for (int k = 0; k < 4; k++) {
        float w = u.fine[(j + (k >> 1)) * 2 + (k & 1)].z * (k < 2 ? cf : sf);

        w *= smoothstep(0.05, 0.25, w);   // (the faintest left out, smoothly)
        w4[k] = max(w, 0.0);
        ww += w4[k] * w4[k];
    }
    if (ww <= 0.0) return 0.0;
    float h2 = fract(h1 * 97.31 + 0.137) * ww;
    int kk = 0;

    for (int k = 0; k < 3; k++) {
        if (h2 < w4[k] * w4[k]) break;
        h2 -= w4[k] * w4[k];
        kk = k + 1;
    }
    while (kk > 0 && w4[kk] <= 0.0) kk--;   // (rounding past the last one)
    float4 g = u.fine[(j + (kk >> 1)) * 2 + (kk & 1)];
    float turn = (q.x - om * g.w) / (2.0 * M_PI_F);   // round the orbit, in the eddies' own frame

    // in cells: the field is the same every way in them, so turning it there leaves the eddies' shape be, but means it repeats
    // straight up nowhere (only up and out together, where the shear has carried the copy elsewhere on the orbit)
    float3 cells = float3(512.0 * TURNS * turn, 32.0 * x, 61.54 * zeta), shift = float3(512.0 * g.y, 256.0 * g.x, 128.0 * (5.0 * g.x + 3.0 * g.y));

    float reach = along(q + float3(back, 0, 0), stretch.xyz, u), finer = 1.0, fine = size / (0.0163 * H);
    float4 out = 0.0;

    for (int m = 0; m < LAYERS; m++, finer *= FINER) {
        float lm = log2(max(fine * finer, 1.0));
        if (lm >= 5.0) break;

        // (ℓ^(2/3) in variance; less where the stretch averages it, and gone by the level where it would be blurred away)
        float fade = smoothstep(5.0, 4.0, lm), v = most * fade * fade * pow(finer, -2.0 / 3.0) / (1.0 + stretch.w * finer / (2.0 * reach));
        int l = min(int(lm), 6);
        float left = mix(FVARS[l], FVARS[l + 1], lm - float(l));

        if (m > 0) {   // a finer layer that would change the density by under 2% isn't read (nor are those after it, weaker still), and fades in above that
            v *= smoothstep(4e-4, 1.6e-3, v * left);
            if (v <= 0.0) break;
        }

        float at = m == 0 ? pick : floor(lm) + step(h1, fract(lm));
        float3 t = cells * finer + shift + float(m) * float3(187.0, 71.0, 41.0);
        float n = field.sample(rep, float3(t.x, 0.852 * t.y - 0.525 * t.z, 0.525 * t.y + 0.852 * t.z) * (1.0 / float3(512, 256, 128)), level(at)).x;   // (it holds ±4σ)

        out.zw += float2(4.0 * sqrt(v) * n, v * left);
        if (m == 0) out.xy = out.zw;
    }

    return out;
}

// The corona's light where it reaches the gas at q (φ, r, ζ), next to its mean, as it was when it left: the light from here left
// the gas `when` (< 0) ago, and took the way from the corona (LAMP above the hole, on this side) to here before that. The corona is
// powered by the gas reaching the hole (u.echo: the simulated flow's inflow at its inner edge, as it varied), so the disc echoes the
// inflow's flicker, the far side later than the near: reverberation (Blandford & McKee 1982), with nothing put in but light's speed.
static inline float corona(float3 q, float when, constant Uniforms &u) {
    if (u.echoInfo.x == 0.0) return 1.0;
    float z = q.z * hr(q.y) * q.y, t = -(when - sqrt(q.y * q.y + (LAMP - abs(z)) * (LAMP - abs(z)))) / u.echoInfo.y;   // in slots, back from now
    t = clamp(t, 0.0, 63.0);

    int i = min(int(t), 62);
    float f = t - float(i);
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
    int i = min(int(t), 62);
    float f = t - float(i);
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
// carry: the far end's light, when that is a node (fb = 1): the next bit starts from it, and with no sample between them, it has the
// same heating there too (has). Worked out again it is the same, but for rounding.
static inline void lightBit(thread const Node &a, thread const Node &b, float fa, float fb, float tau, float d, float dc, float mk,
                            constant float4 *col, constant Uniforms &u, thread float3 &em, thread float &tr, thread float3 &carry, thread bool &has) {
    float x = tau * d / mix(a.g, b.g, 0.5 * (fa + fb));   // the gas sees a path length dλ/g
    bool from = has && fa == 0.0;

    has = false;
    if (!(x > 0.0)) return;
    float e = exp(-x), w = x < 0.05 ? 0.5 - x / 12.0 : (1.0 - e * (1.0 + x)) / (x * (1.0 - e));   // w: the far end's share
    float h = sqrt(sqrt(dc));
    float3 s0 = from ? carry : mix(a.dil, b.dil, fa) * bb(mix(a.T, b.T, fa) * h * sqrt(sqrt(mix(a.heat, b.heat, fa))), col);
    float3 s1 = mix(a.dil, b.dil, fb) * bb(mix(a.T, b.T, fb) * h * sqrt(sqrt(mix(a.heat, b.heat, fb))), col);

    carry = s1;
    has = fb == 1.0;

    em += (seen(tr) - seen(tr * e)) * paint(mix(s0, s1, w), mk, u);
    tr *= e;
}

template <bool KEEP> static void march(thread const Pieces &ps, float pt, float jit, float count, float pixa, constant Uniforms &u, constant float *rad, constant float4 *col,
                  texture3d<float> noise, texture3d<float> light, texture3d<float> eddies, texture2d<float> deep, texture2d<float> swell, bool fine, float strata, thread float3 &em, thread float &tr) {   // strata: how many depths a pixel's samples are spread over, with its neighbours'
    float S = 0.0, tau = 0.0, d = 1.0, next = 0.0;   // S: samples' worth of path so far
    float mk = 0.0;   // … and how much of it is marked

    // the last sample's density, times what the corona adds to its heating; whether there is one yet; whether it fell above all the gas
    float dc = 0.0;
    bool got = false, empty = false, has = false;   // has: carry holds the light at the last node (lightBit)
    float3 end = 1e9, carry = 0.0;
    bool beyond = false;
    int2 at = 0;
    Piece pc;
    float gone = lost(float3(noise.get_width(), noise.get_height(), noise.get_depth())), most = SIGMA * SIGMA * WISP * (0.21 + gone);   // (eddy)

    while (tr > 0.015 && nextPiece(ps, at, pc)) {
        Path h = unpack(pc);
        Curve c = curve(h, pt);

        has = false;

        // beyond the hole
        float3 w = normalize(c.v);
        float along = dot(h.xa, w);
        bool past = along > 0.0;
        bool gap = distance(h.xa, end) > 0.02 * length(h.xa);

        if (gap || past != beyond) {
            beyond = past;

            // Entering gas. Samples sit at fixed places in space, not at fixed distances from here: seen at a shallow angle the
            // way in shifts a lot from pixel to pixel, and the samples shifting along with it would show up as ripples.
            tau = 0.0;
            got = false;

            float b = sqrt(dot(h.xa, h.xa) - along * along + 9.0);

            // = ∫ rate along a straight line, from a fixed place near this gas, so that it hardly changes from pixel to pixel
            float from = past ? 0.0 : -14.0;

            S = (asinh(along / b) - asinh(from / b)) * count * BASE / (HR * max(c.foot, 1.0));
            if (distance(h.xa, u.C.xyz) < 0.01 * length(h.xa)) S = 0.0;   // from inside the gas, every ray starts at the same place
            next = floor(S) + jit;
            if (next < S) next += 1.0;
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

        if (KEEP) {
            last = node(c, 1.0, pt, count, pixa, u, rad, deep, swell);
            mid = node(c, 0.5, pt, count, pixa, u, rad, deep, swell);
        }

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
            float turnBy = b.q.x - a.q.x;

            turnBy -= 2.0 * M_PI_F * round(turnBy / (2.0 * M_PI_F));

            // A sample stands for the path from it to the next. One more is taken where the ray comes into the gas, for the path up to
            // the first, and where it comes back down into it after a sample above it all (which would otherwise leave the gas it
            // passes before the next unlit)
            bool now = !got || (empty && abs(a.q.z) < 4.0);

            for (int guard = 0; guard < 2000 && (now || next <= S + dS); guard++) {
                float f = now ? 0.0 : saturate((next - S) / dS);
                tau += L * (f - f0) * mix(a.thick, b.thick, 0.5 * (f + f0));
                if (got) lightBit(a, b, f0, f, tau, d, dc, mk, col, u, em, tr, carry, has);   // (the path since the last sample, or node)
                tau = 0.0;
                f0 = f;

                if (abs(mix(a.q.z, b.q.z, f)) >= 4.0) {   // (above all the gas, layer: none to sample. The trace keeps room
                    // for the most the disc can swell, so many fall here)
                    d = 0.0;
                    mk = 0.0;
                    dc = 0.0;
                    empty = true;
                    has = false;
                } else {   // take a sample
                    float3 q = float3(a.q.x + f * turnBy, mix(a.q.yz, b.q.yz, f));
                    float size = max(mix(a.foot, b.foot, f), GAP * length(c.v) / float(M) / dS);

                    // (spread over 3 × 3 pixels, the picture is averaged over them again, so the eddies needn't be sharper than that)
                    float4 fray = sharp ? eddy(q, mix(a.back, b.back, f), size * (1.0 + (strata - 1.0) / 8.0), float4(w, length(c.v) / float(M) / dS / strata), most, u, eddies) : 0.0;

                    // the eddies carry the gas about, so the clouds' edges billow: by a quarter of their size (rms, at full strength). Much more
                    // and the mapping would fold the gas over on itself in places, which a flow can't do; seen edge on, the folds show as bright webs ...
                    float k = 0.25 * sqrt(WISP) / max(sqrt(most), 1e-3);   // (fray.x is √most, rms)

                    q += float3(0.5 * HR, 0.125 * HR * q.y, 0.065) * (fray.x * k);
                    q.x += STALESIGN * kep(max(q.y, RIN)).x * u.stale.x;   // (a map made a frame ago: where the gas was then)

                    if (LINES > 0.0) {
                        float2 dm = densityMark(q.x, q.y, q.z, size, noise);

                        d = dm.x;
                        mk = dm.y;
                    }
                    else d = density(q.x, q.y, q.z, size, noise);

                    // ... and make it lumpier, by a log-normal factor of mean 1. Where the gas is thin, at the clouds' edges, that tears it up
                    // (near the surface, heat − ⅔ is the depth above)
                    float top = surface(mix(a.heat, b.heat, f) - 2.0 / 3.0, depth(q.y)), more = rough(top);
                    float s0 = log(max(d, 1e-6)), hot = d * exp(fray.x - 0.5 * fray.y);

                    float var = SIGMA * SIGMA * (1.0 - gone) + fray.w;   // (ln ρ's)

                    if (top > 0.0) {
                        float even = max(density(q.x, q.y, q.z, max(size, hr(q.y) * q.y), noise), 1e-6);
                        hot = mix(hot, even * exp(WARMTH * more * (s0 - log(even) + fray.x - 0.5 * fray.y)), top) * exp(-LEAK * top * more * more * var);
                    }

                    dc = 0.75 * hot * (1.0 - CORONA + 1.5 * CORONA * lamp(q.x, q.y, q.z, light) * corona(q, mix(a.when, b.when, f), u));

                    // (a log-normal factor of mean 1, e^(s − v/2), to the power k has the mean e^(k(k−1)v/2): divided out, so that the gas
                    // is only shared out differently)
                    d = exp(more * (s0 + fray.z - 0.5 * fray.w) - 0.5 * more * (more - 1.0) * var);
                    empty = false;
                    has = false;
                }

                got = true;

                if (now) now = false;
                else next += spacing(tr);
            }

            tau += L * (1.0 - f0) * mix(a.thick, b.thick, 0.5 * (1.0 + f0));

            if (got && tr > 0.015) {   // (the rest of this bit of path)
                lightBit(a, b, f0, 1.0, tau, d, dc, mk, col, u, em, tr, carry, has);
                tau = 0.0;
            }

            S += dS;
            a = b;
        }
    }

    tr = seen(tr);
}

// the ray through a pixel: position is the camera's; returns (p, p_t)
static inline float4 startRay(float2 px, float2 size, constant Uniforms &u) {   // px: in pixels, from the corner
    float2 scr = (px - 0.5 * size) / (0.5 * size.x);
    scr.y = -scr.y;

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
    int2 at = 0;
    Piece s;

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
    int2 at = 0;
    Piece s;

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

    if (!full && at0 + uint(nb) <= room) {
        for (int i = 0; i < nb; i++) pool[at0 + uint(i)] = buf[i];
        rec.more[chunks++] = at0 * 16u + uint(nb);
        buf[0] = buf[nb - 1];
        nb = 1;
    } else {
        full = true;
        lightNow(buf, nb, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);
        nb = 0;
    }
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

    if (full || chunks == RUNS) {
        Point two[2] = { a, b };

        lightNow(two, 2, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);
        return;
    }

    if (joins) {
        buf[nb - 1].len = a.len;
        buf[nb - 1].from = 1;
    } else buf[nb++] = a;

    buf[nb++] = b;
    fresh = true;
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
