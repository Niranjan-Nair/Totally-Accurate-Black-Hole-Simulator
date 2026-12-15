// ─────────────────────────── the disc's depth, and the corona's light on it ───────────────────────────
static inline float rKS(float3 p) {
    float q = dot(p, p) - A * A;
    return sqrt(0.5 * (q + sqrt(q * q + 4.0 * A * A * p.z * p.z)));
}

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
    int W = int(out.get_width()), D = int(out.get_depth()), N = D / 2, k = int(tid.x);
    uint H = out.get_height(), row = tg.x * tpg.y + tid.y, side = tg.y;
    bool live = k < N && row < H;

    threadgroup float *L = Ls[tid.y];

    if (live) {
        L[k] = 1.0;
        if (k == N - 1) L[N] = 1.0;
    }

    threadgroup_barrier(mem_flags::mem_threadgroup);
    float dl = RSPAN / float(W), dz = 8.0 / float(D);

    for (int x = 0; x < W; x++) {
        float next = 1.0;

        if (live) {
            float r = exp(RLO + (float(x) + 0.5) * dl), Hs = hr(r) * swellAt(r, (float(row) + 0.5) / float(H) * 2.0 * M_PI_F, swell) * r;   // (its own thickness: swellAt)
            float down = min(dl * LAMP / Hs / dz, 8.0), full = r > RIN ? 0.5 * depth(r) / Hs * dl : 0.0;
            float at = float(k) - down, z = 4.0 - (float(k) + 0.5) * dz, h = LAMP - z * Hs;
            int a = int(floor(at));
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

