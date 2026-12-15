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
    float s = (face & 1) == 0 ? 1.0 : -1.0;
    int ax = face >> 1;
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

    ux.x = fract(ux.x + 0.5) - 0.5;
    uy.x = fract(uy.x + 0.5) - 0.5;

    float3 gal = galaxy.sample(gs, uv, gradient2d(ux, uy)).rgb;
    float T = colourTemperature(gal, k);
    float3 rgb = max(gal * k.galGain * (XYZ2RGB * bb(g * T, col)) / max(XYZ2RGB * bb(T, col), 1e-30), 0.0);

    // Catalogue stars are points: lensing magnifies their flux, not their size
    float3 ad = abs(d);
    int face;
    float2 fuv;

    if (ad.x >= ad.y && ad.x >= ad.z) {
        face = d.x > 0.0 ? 0 : 1;
        fuv = d.yz / ad.x;
    } else if (ad.y >= ad.z) {
        face = d.y > 0.0 ? 2 : 3;
        fuv = d.zx / ad.y;
    } else {
        face = d.z > 0.0 ? 4 : 5;
        fuv = d.xy / ad.z;
    }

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

