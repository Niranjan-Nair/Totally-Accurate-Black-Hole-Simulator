// ─────────────────────────── the picture ───────────────────────────
// The picture boiled down to a small map of the gas's light, and per cell the sums the exposure meter needs.
kernel void reduce(texture2d<float> hdr [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], device float2 *sums [[buffer(0)]],
                   constant Uniforms &u [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    uint2 dim = uint2(out.get_width(), out.get_height()), lo = id * u.size.xy / dim, hi = max((id + 1) * u.size.xy / dim, lo + 1);
    float3 c = 0.0;
    float2 s = 0.0;

    for (uint y = lo.y; y < hi.y; y++) for (uint x = lo.x; x < hi.x; x++) {
        float4 t = hdr.read(uint2(x, y));
        float Y = t.w / u.film.x;

        // (the radio view: T_b's sum for its flux; no exposure to meter)
        c += t.xyz;
        s += HOT > 0.0 ? float2(t.x, 0.0) : float2(Y * Y, Y);
    }

    float n = float((hi.x - lo.x) * (hi.y - lo.y));

    out.write(float4(c / n, 1), id);
    sums[id.y * dim.x + id.x] = s / n;
}

// Lens glare: every bit of light spread over two lobes falling as 1/d³. Very smooth, so a small map will do.
kernel void haloMap(texture2d<float> src [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], constant Uniforms &u [[buffer(1)]],
                    uint2 id [[thread_position_in_grid]]) {
    uint2 dim = uint2(src.get_width(), src.get_height());
    float2 cell = 2.0 / float2(dim) * float2(1.0, float(u.size.y) / float(u.size.x));   // in half-widths of the frame
    float3 h = 0.0;

    for (uint y = 0; y < dim.y; y++) for (uint x = 0; x < dim.x; x++) {
        float2 d = (float2(x, y) - float2(id)) * cell;
        float d2 = dot(d, d), a = d2 + 0.0169, b = d2 + 0.1225;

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
    float3 xyz = 0.0;
    float Tr = 1.0;
    if ((rec.more[0] & 15u) != 0) march<false>(ps, pt, jit, float(u.pace.x) / 16.0, pixa, u, rad, col, noise, light, eddies, deep, swell, true, 1.0 + float(TILE * TILE - 1) * sp, xyz, Tr);
    xyz += Tr * float3(rec.em[0], rec.em[1], rec.em[2]) + jetFlicker(float(rec.pad), u) * float3(rec.jet[0], rec.jet[1], rec.jet[2]);
    Tr *= float(rec.tr);

    float3 rgb = min(max(XYZ2RGB * (xyz * u.film.x), 0.0), 6e4);

    if (HOT > 0.0) {   // (Stokes I, Q, U, 10⁹ K)
        out.write(float4(float3(rec.em[0], rec.em[1], rec.em[2]), 0.0), id);
        return;
    }

    out.write(bad(rgb.r + rgb.g + rgb.b + Tr) ? float4(0) : float4(rgb, Tr), id);
}

kernel void backdrop(constant Uniforms &u [[buffer(0)]], device const float4 *dirs [[buffer(2)]], constant float4 *col [[buffer(4)]], constant SkyParams &k [[buffer(6)]],
                     texture2d<float> galaxy [[texture(0)]], texture2d<float, access::write> back [[texture(1)]], texture2d<float> stars [[texture(2)]], uint2 id [[thread_position_in_grid]]) {
    uint W = u.size.x, H = u.size.y, at = id.y * W + id.x;
    float pixa = 2.0 * u.view.x / float(W);
    float4 o = dirs[at];
    float3 sk = 0.0;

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
    int2 top = int2(u.size.xy) - 1, p = int2(id);
    float4 px = lit.read(id);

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

