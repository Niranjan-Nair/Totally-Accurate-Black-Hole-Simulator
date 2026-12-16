// ─────────────────────────── the telescope's beam ───────────────────────────
// The radio view as a telescope of finite sharpness sees it: each of Stokes I, Q and U spread by a round Gaussian beam, the EHT's being 20 µas
// wide at half its height (EHT Collaboration 2019, Paper IV). Polarisation has to be spread as Q and U: directions that differ within a
// beam cancel there, as they do in the EHT's pictures.
// A beam can be hundreds of pixels across, so the picture is first averaged over cells of at most a quarter of its σ (beamIn), spread there,
// across and then down (beamSpread), and read back smoothly (beamAt). The averaging and the reading spread the light as well, by a
// known amount, which is taken off the Gaussian's: together they are the beam asked for (--beamcheck: within 0.1% of the peak).
// Outside the picture nothing is known. The fourth channel carries how much of the beam fell inside it, and is divided out.
struct Beam {
    uint cell;       // pixels to a side of a cell; 0: no beam
    float sigma;     // the Gaussian's, in cells
    uint w, h;       // cells
    uint keep;       // 1: keep Stokes I in `map`, for the ring fitted to it (Sources.fitRing)
};

kernel void beamIn(texture2d<float, access::read> hdr [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], constant Uniforms &u [[buffer(1)]],
                   constant Beam &b [[buffer(2)]], uint2 id [[thread_position_in_grid]]) {
    uint2 lo = id * b.cell, hi = min(lo + b.cell, u.size.xy);
    float4 sum = 0.0;

    for (uint y = lo.y; y < hi.y; y++) for (uint x = lo.x; x < hi.x; x++) sum += float4(hdr.read(uint2(x, y)).xyz, 1.0);

    out.write(sum / float(b.cell * b.cell), id);
}

// way: (1, 0) across, (0, 1) down
kernel void beamSpread(texture2d<float, access::read> from [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], constant Beam &b [[buffer(2)]],
                       constant uint2 &way [[buffer(3)]], device float *map [[buffer(4)]], uint2 id [[thread_position_in_grid]]) {
    int at = int(way.x > 0 ? id.x : id.y), n = int(way.x > 0 ? b.w : b.h), reach = int(ceil(4.0 * b.sigma));
    float4 sum = 0.0;
    float all = 0.0;

    for (int i = -reach; i <= reach; i++) {
        float w = exp(-0.5 * float(i * i) / (b.sigma * b.sigma));

        all += w;
        if (at + i >= 0 && at + i < n) sum += w * from.read(way.x > 0 ? uint2(uint(at + i), id.y) : uint2(id.x, uint(at + i)));
    }

    sum /= all;
    out.write(sum, id);
    if (way.y > 0 && b.keep > 0) map[id.y * b.w + id.x] = sum.x / max(sum.w, 1e-6);
}

// The spread picture at pixel p: a cubic B-spline through the cells, which spreads them by the same ⅓ cell² everywhere (straight lines
// between them would by more or less from place to place, and show the cells)
static inline float4 beamAt(uint2 p, texture2d<float, access::read> spread, constant Beam &b) {
    if (b.cell == 1) {
        float4 c = spread.read(p);
        return float4(c.xyz / max(c.w, 1e-6), 0.0);
    }

    float2 q = (float2(p) + 0.5) / float(b.cell) - 0.5, i = floor(q), f = q - i, g = 1.0 - f;
    float2 w[4] = { g * g * g / 6.0, 2.0 / 3.0 - f * f * (1.0 - 0.5 * f), 2.0 / 3.0 - g * g * (1.0 - 0.5 * g), f * f * f / 6.0 };
    int2 top = int2(b.w, b.h) - 1;
    float4 sum = 0.0;

    for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) sum += w[x].x * w[y].y * spread.read(uint2(clamp(int2(i) + int2(x, y) - 1, 0, top)));

    return float4(sum.xyz / max(sum.w, 1e-6), 0.0);
}
