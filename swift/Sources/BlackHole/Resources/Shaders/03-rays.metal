// ─────────────────────────── light rays: their geodesics, the beam a pixel sees, the gas's shift ───────────────────────────
struct Geo {   // dt: dt/dλ, the coordinate time (negative going back along the ray)
    float3 v, a;
    float r, dt;
};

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
    g.v = p - fs * k;
    g.r = r;
    g.dt = fs - pt;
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

        if (dr < best) {
            best = dr;
            g = 1.0 / abs(pt * (EI + ff * sg) + dot(p.xy, w) - p.z * ff * sg * kk.z);
        }
    }

    return float3(bad(g) ? 0.0 : g, T);
}

// How a ray's velocity and force change, when its position, momentum and p_t change by dx, dp, dq: the equations of geodesic deviation,
// as a difference (a thousandth of the way along the change: well within float's precision, and true to the slope to about as much).
static inline void dgeo(float3 x, float3 p, float pt, thread const Geo &g, float3 dx, float3 dp, float dq, thread float3 &dv, thread float3 &da) {
    float e = 1e-3 / max(max(length(dx) / max(g.r, 0.5), length(dp) / max(length(p), 1e-6)), max(abs(dq) / max(abs(pt), 1e-6), 1e-20));
    Geo h = geo(x + e * dx, p + e * dp, pt + e * dq);

    dv = (h.v - g.v) / e;
    da = (h.a - g.a) / e;
}

// ln of how wide a pixel's beam is at x, next to pixel angle × distance (what it would be in flat space): the narrower way of the
// ellipse that the changes in position from one pixel to the next, across (a) and down (b), span across the ray (going along v).
// (The gas can only be blurred the same every way. Tested against many rays a pixel, the narrow way comes out closest: lensing
// stretches the beam along the arcs it draws the gas into, which blurring by the wide way, or even by its area, would smear across.)
static inline float beamOf(float3 a, float3 b, float3 v, float3 x, float3 C, float pixa) {
    float3 w = normalize(v);

    a -= dot(a, w) * w;
    b -= dot(b, w) * w;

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
    float3 d = float3(o, 1.0 - abs(o.x) - abs(o.y));
    float t = saturate(-d.z);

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
    float R = length(x);
    float3 xh = x / R, v = normalize(dx);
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

