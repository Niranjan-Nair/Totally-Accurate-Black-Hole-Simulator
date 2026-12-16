// ─────────────────────────── the film look ───────────────────────────
// Widescreen film was shot through cylindrical lenses, which smear bright light out sideways. First the picture in small, then the smear.
kernel void streakIn(texture2d<float> hdr [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], constant Uniforms &u [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    uint2 dim = uint2(out.get_width(), out.get_height()), lo = id * u.size.xy / dim, hi = max((id + 1) * u.size.xy / dim, lo + 1);
    float3 c = 0.0;

    for (uint y = lo.y; y < hi.y; y++) for (uint x = lo.x; x < hi.x; x += 2) {
        float3 p = min(hdr.read(uint2(x, y)).xyz, 60.0);
        c += p * smoothstep(1.0, 4.0, p.y);
    }

    out.write(float4(c / float((hi.y - lo.y) * ((hi.x - lo.x + 1) / 2)), 1), id);
}

kernel void streak(texture2d<float> src [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], uint2 id [[thread_position_in_grid]]) {
    float3 s = 0.0;
    int W = int(src.get_width());

    for (int y = -5; y <= 5; y++) {   // (and a little up and down, or every bright cloud would draw a line)
        uint row = uint(clamp(int(id.y) + y, 0, int(src.get_height()) - 1));
        float w = exp(-0.12 * float(y * y)) / 5.1;
        for (int x = 0; x < W; x++) s += w * src.read(uint2(x, row)).xyz * exp(-6.0 * float(abs(x - int(id.x))) / float(W));
    }

    out.write(float4(s / float(W) * float3(0.35, 0.6, 1.0), 1), id);
}

kernel void tone(texture2d<float> smear [[texture(3)]], texture2d<float> hdr [[texture(0)]], texture2d<float> halo [[texture(1)]], texture2d<float, access::write> out [[texture(2)]],
                 texture2d<float, access::read> spread [[texture(4)]], constant Beam &beam [[buffer(2)]], constant Uniforms &u [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);

    float2 size = float2(u.size.xy), scr = (float2(id) + 0.5 - 0.5 * size) / (0.5 * size.x);
    float4 px = hdr.read(id);

    if (HOT > 0.0) {   // a radio picture: brightness temperature in false colour (afmhot), as the EHT shows it, with polarisation ticks
        if (beam.cell > 0) px = beamAt(id, spread, beam);

        float v = saturate(px.x / TBREF);
        float3 c = saturate(float3(2.0 * v, 2.0 * v - 0.5, 2.0 * v - 1.0));

        if (POL > 0.0) {   // the electric vector's direction, a tick per 16 × 16 pixels, as long as the light is polarised
            const float S = 16.0;
            float2 cell = floor(float2(id) / S), mid = (cell + 0.5) * S;
            uint2 at = uint2(min(mid, size - 1.0));
            float4 m = beam.cell > 0 ? beamAt(at, spread, beam) : hdr.read(at);
            float pf = length(m.yz) / max(m.x, 1e-6), chi = 0.5 * atan2(m.z, m.y);

            if (m.x > 0.05 * TBREF && pf > 0.02) {
                float2 d = float2(id) + 0.5 - mid, t = float2(cos(chi), -sin(chi));   // (screen y runs down)
                float along = dot(d, t), across = abs(d.x * t.y - d.y * t.x), half_ = 0.45 * S * min(pf / 0.4, 1.0);
                float ink = (1.0 - smoothstep(0.6, 1.3, across)) * (1.0 - smoothstep(half_ - 0.5, half_ + 0.5, abs(along)));

                c = mix(c, float3(0.55, 0.95, 1.0), ink);
            }
        }

        c = select(1.055 * pow(c, 1.0 / 2.4) - 0.055, 12.92 * c, c < 0.0031308);
        out.write(float4(c, 1.0), id);
        return;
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

struct VOut {
    float4 pos [[position]];
    float2 uv;
};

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
        uint s = uint(film.y);
        uint2 q = uint2(in.pos.xy);
        float n = h21(q, s) + h21(q / 2, s + 1u) + h21((q + 1) / 2, s + 2u) - 1.5, Y = dot(rgb, float3(0.3, 0.6, 0.1));

        rgb += film.x * 0.12 * n * sqrt(saturate(Y)) * (1.0 - 0.8 * saturate(Y));
    }
    if (abs(in.uv.y - 0.5) > mix(0.5, min(0.5, 0.5 * film.w / 2.39), film.z)) return float4(0, 0, 0, 1);   // (2.39 : 1)
    return float4(rgb + (h21(uint2(in.pos.xy), 99u) - 0.5) / 255.0, 1.0);   // dithered, so the halo doesn't band
}

