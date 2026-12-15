// ─────────────────────────── disc and colour ───────────────────────────
static inline float3 bb(float T, constant float4 *tab) {
    float u = clamp((log(T) - BLO) / (BHI - BLO), 0.0, 0.9999) * float(NTAB - 1);
    int i = int(u);

    return exp(mix(tab[i].xyz, tab[i + 1].xyz, u - float(i)));
}

// The disc's temperature from the horizon out (Disc.radialTable): colour temperature f T_eff in K, and the dilution f⁻⁴ that comes
// with it (a diluted blackbody f⁻⁴ B(f T) carries the flux of B(T)). Page–Thorne with the inner edge's torque and the light that
// returns to the disc outside the ISCO; inside it, the plunging gas cooling as it expands.
static inline float2 diskT(float r, constant float *tab) {
    float u = sqrt(saturate((r - RH) / (ROUT - RH))) * float(NTAB - 1);
    int i = min(int(u), NTAB - 2);
    float f = u - float(i);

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

static inline float layer(float z) {
    z = abs(z);
    return layer(z, fall(z));
}

// A disc thick enough to reach up over the hole (slim, fed past Eddington's rate) leaves the axis empty: its simulations find a funnel,
// all but empty of gas, within ~30–40° of it (Sądowski et al. 2015; Sądowski & Narayan 2016). (A thin disc never gets near it.)
static inline float funnel(float3 x, float r) { return smoothstep(0.866, 0.766, abs(x.z) / max(r, 1e-3)); }
static inline float above(float z) {
    z = abs(z);
    return above(z, fall(z));
}
static inline float below(float z) { return z > 0.0 ? 1.0 - above(z) : above(z); }

// Density relative to its mean. Clumps as measured in global MRI simulations (Beckwith, Armitage & Simon 2011, table 1:
// 3 H long, 0.38 H wide, 1 H tall, trailing by 9°). They start out as blobs, and the orbital shear draws them out to that
// shape on average over their lives. Each zone of radius lives at its own orbital pace.
// All of that but the sampling is the same the whole way round, so it is worked out once for each ring of the map.
struct Ring {   // at: where in the noise (φ, r, ζ), and how blurred; big clumps and small eddies by turns
    float4 at[8];
    float amount[8];
    float mean;
};

// Read along their own directions in the noise (Renderer.winding): round the orbit, a whole step a turn, the turn's (in periods);
// outwards and up, unit length. Big clumps in the even slots, small eddies in the odd.
static inline float3 turnOf(int i) { return i & 1 ? float3(STX, STY, STZ) : float3(BTX, BTY, BTZ); }
static inline float3 outOf(int i) { return i & 1 ? float3(SRX, SRY, SRZ) : float3(BRX, BRY, BRZ); }

// the noise per radian round, and per unit of ζ (the small eddies lean outwards: 0.125 out per 1/3.2 up)
static inline float3 wave(int i) { return turnOf(i) / (2.0 * M_PI_F); }
static inline float3 rise(int i) { return i & 1 ? 0.125 * float3(SRX, SRY, SRZ) + float3(SVX, SVY, SVZ) / 3.2 : float3(BVX, BVY, BVZ) / 16.0; }
kernel void bakeRings(constant Uniforms &u [[buffer(0)]], device Ring *rings [[buffer(1)]], constant uint3 &size [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    Ring c;
    float lr = 0.1 + (float(id) + 0.5) / float(size.x) * (log(ROUT) - 0.1), r = exp(lr), q = lr / ZONE, om = kep(max(r, RIN)).x, v = 0.0;
    float3 vox = float3((log(ROUT) - 0.1) / float(size.x) / HR, 2.0 * M_PI_F / float(size.y) / HR, 8.0 / float(size.z));   // the size of a cell, in H: (radially, along the orbit, vertically)
    int j = clamp(int(q), 0, 6);
    float f = saturate(2.0 * (q - float(j)) - 0.5) * 0.5 * M_PI_F;
    float base = log2(max(vox.x * 8.0 / 0.6, 1e-3));   // 8 texels to a clump

    // Small eddies are flat: 1 H long, 0.25 H wide and 0.13 H tall, and last a tenth of an orbit (Beckwith et al., table 1 and § 6.2)
    float tiny = log2(max(max3(vox.x / 0.031, vox.y / 0.109, vox.z / 0.025), 1.0));

    for (int k = 0; k < 4; k++) {
        int at = (j + (k >> 1)) * 2 + (k & 1);
        float zone = k < 2 ? cos(f) : sin(f);
        float4 g = u.gen[at];
        float w = g.z * zone;
        float thin = 1.5 * om * g.w * length(turnOf(0)) / (2.0 * M_PI_F) * 9.6 * HR, lod = base + 0.5 * log2(1.0 + thin * thin);   // sheared clumps get thinner with age
        float turned = fmod(om * g.w, 2.0 * M_PI_F);   // (a whole turn round is a whole step through the noise)

        c.at[2 * k] = float4(float3(g.x, g.y, g.x * 7.0 + g.y * 3.0) - turned * wave(0) + lr / (9.6 * HR) * outOf(0), lod);
        c.amount[2 * k] = w > 0.04 ? w * 4.0 * sqrt(BIG) : 0.0;

        int l = clamp(int(lod), 0, 6);   // what can't be resolved must not change the mean
        if (w > 0.04) v += w * w * BIG * mix(VARS[l], VARS[l + 1], saturate(lod - float(l)));
        g = u.fine[at];
        w = g.z * zone;
        l = clamp(int(tiny), 0, 6);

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
static inline float rim(float r) {   // thins out towards the outer edge
    float o = saturate((ROUT - r) / 5.0);
    return o * o * (3.0 - 2.0 * o);
}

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
    float lr = 0.1 + t.x * (log(ROUT) - 0.1), phi = t.y * 2.0 * M_PI_F, q = lr / ZONE;
    float2 s = 0.0;
    int j = clamp(int(q), 0, 6);
    float f = saturate(2.0 * (q - float(j)) - 0.5) * 0.5 * M_PI_F;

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

        float v = clamp(vr, 0.002, 0.998), y = v * H - 0.5;
        int j = clamp(int(floor(y)), 0, int(H) - 2), N = int(H);
        float k = saturate(y - float(j));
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

// The field lines, where the gas is painted green (march's paint). They are flat, so made once for each
// (r, φ) of the gas map, not for each of its heights; bakeGas copies them into its second channel.
kernel void bakeMarks(texture2d<float> flow [[texture(3)]], constant Flow &fl [[buffer(3)]], device const float *rowMean [[buffer(4)]],
                      texture2d<float, access::write> out [[texture(4)]],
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

            mk = max(mk, 0.6 * LINES * exp(-dist * dist / (w * w)) * saturate(1.5 * length(b.xy) / b.z));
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

    if (abs(8.0 * t.z - 4.0) > 3.75) {   // (no gas there)
        out.write(float4(1.0), id);
        return;
    }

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

    float mk = LINES > 0.0 ? markMap.read(id.xy).x : 0.0;   // (bakeMarks: the same for every height)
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

    float mk = LINES > 0.0 ? markMap.read(id).x : 0.0;
    Ring ring = rings[id.x];

    // the big clumps change with height 5× more slowly than the small eddies (1/16 against 1/3.2 of the noise per H): looked up every
    // BIGSTEP heights and interpolated between, which is the bulk of the lookups saved
    const uint BIGSTEP = 4;
    float zk = 8.0 / dim.z, bigA = 0.0, bigB = 0.0;
    uint knot = ~0u;

    for (uint k = 0; k < uint(dim.z); k++) {
        float z = 8.0 * (float(k) + 0.5) / dim.z - 4.0;

        if (abs(z) > 3.75) {
            out.write(float4(1.0), uint3(id, k));
            continue;
        }

        uint kn = k / BIGSTEP * BIGSTEP;

        if (kn != knot) {
            float za = 8.0 * (float(kn) + 0.5) / dim.z - 4.0;

            bigA = knot == kn - BIGSTEP ? bigB : clumpSum(phi, za, ring, noise, 0);
            bigB = clumpSum(phi, za + float(BIGSTEP) * zk, ring, noise, 0);
            knot = kn;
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
    if (LINES == 0.0) return c;
    return mix(c, float3(0.426, 0.747, 0.264) * (1.6 / max(u.film.x, 1e-30)), saturate(mk));
}

static inline float lamp(float phi, float r, float zeta, texture3d<float> light) {
    constexpr sampler smp(filter::linear, s_address::clamp_to_edge, t_address::repeat, r_address::clamp_to_edge);
    float3 t = float3((log(r) - RLO) / RSPAN, phi / (2.0 * M_PI_F), (zeta + 4.0) / 8.0), o = float3(0.35, 0.5, 0.0) / float3(light.get_width(), light.get_height(), 1);
    return 0.5 * (light.sample(smp, t - o).x + light.sample(smp, t + o).x);   // (soft-edged: one sample would show the map's cells)
}

