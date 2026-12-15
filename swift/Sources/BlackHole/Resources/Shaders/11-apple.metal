// ─────────────────────────── the apple ───────────────────────────
// An apple in free fall (Apple.swift), drawn over the finished picture, in the pixels where it is seen. A ray going back in time meets
// it where it was when the light left it, so light's delays, the lensing (every image of it), its slowing and reddening to nothing at the
// horizon all come of themselves. Close by, the ray is taken into the apple's own rest frame, where the apple has its own shape and
// the ray is a straight line: its contraction, and the turn its motion gives it to the eye (Terrell 1959), come with that.
struct AppleMoment { float4 x, v, u, e1, e2, e3; };   // place and light-table slot; velocity dx/dt and own time; 4-velocity; its axes, covariant (t, x, y, z)
struct AppleInfo { float4 when, what, axis; };         // table start, spacing, when let go, when its path ends (M from now); radius, spin, its lamp's temperature, furthest out; spin's axis

constant int APPLES = 1024, KNOTS = 96;
constant float BOUND = 1.34;   // all of it, stalk and leaf, is within this many radii

static inline AppleMoment appleAt(device const AppleMoment *tab, constant AppleInfo &a, float T) {
    float t = clamp((T - a.when.x) / a.when.y, 0.0, float(APPLES) - 1.001);
    int i = int(t);
    float f = t - float(i), f2 = f * f, f3 = f2 * f, h = a.when.y;
    AppleMoment p = tab[i], q = tab[i + 1], o;

    o.x = float4((2.0 * f3 - 3.0 * f2 + 1.0) * p.x.xyz + (f3 - 2.0 * f2 + f) * h * p.v.xyz + (3.0 * f2 - 2.0 * f3) * q.x.xyz + (f3 - f2) * h * q.v.xyz, mix(p.x.w, q.x.w, f));
    o.v = mix(p.v, q.v, f);
    o.u = mix(p.u, q.u, f);
    o.e1 = mix(p.e1, q.e1, f);
    o.e2 = mix(p.e2, q.e2, f);
    o.e3 = mix(p.e3, q.e3, f);
    return o;
}

static inline float3 turned(float3 v, float3 k, float a) {
    float c = cos(a), s = sin(a);
    return c * v + s * cross(k, v) + (1.0 - c) * dot(k, v) * k;
}

// its shape, in radii, y up the stalk: a circle swept round an axis it overlaps, which leaves a hollow at each end; narrower below
static inline float appleBody(float3 q) {
    q.y *= 0.80;   // (a little taller than the circle makes it)

    float s = 1.0 - 0.17 * smoothstep(0.45, -0.75, q.y), l = length(q.xz) / s;
    float b = 1.0 + 0.02 * cos(5.0 * atan2(q.z, q.x)) * smoothstep(0.1, -0.6, q.y);   // (five faint lobes round its base)

    return (length(float2(l / b - 0.36, q.y)) - 0.64) * 0.80;
}

static inline float appleStalk(float3 q) {
    float h = saturate((q.y - 0.5) / 0.62);
    float3 m = float3(0.16 * h * h, 0.5 + 0.62 * h, 0.0);

    return (length(q - m) - 0.03 - 0.02 * h * h) * 0.9;
}

static inline float appleLeaf(float3 q) {
    float3 p = q - float3(0.37, 0.98, 0.06);

    p = float3(0.94 * p.x - 0.34 * p.y, 0.34 * p.x + 0.94 * p.y, p.z);
    p.y += 0.5 * p.x * p.x - 0.35 * abs(p.z);

    float w = 0.15 * sqrt(max(1.0 - sq(p.x / 0.31), 0.0));
    return max(max(abs(p.z) - w, abs(p.x) - 0.31), abs(p.y) - 0.012) * 0.6;
}
static inline float appleShape(float3 q) { return min(appleBody(q), min(appleStalk(q), appleLeaf(q))); }
static float3 appleSkin(float3 q) {   // its colour: the share of each of red, green and blue it gives back
    float b = appleBody(q), s = appleStalk(q), l = appleLeaf(q);
    if (l < b && l < s) return float3(0.10, 0.30, 0.05) * (0.8 + 0.4 * smoothstep(0.0, 0.02, abs(q.z - 0.06)));
    if (s < b) return float3(0.16, 0.09, 0.04);
    float a = atan2(q.z, q.x), n = vnoise3(float3(9.0 * cos(a), 1.3 * q.y, 9.0 * sin(a)), 7u), m = vnoise3(float3(2.0 * q), 11u), f = vnoise3(40.0 * q, 5u);
    float green = saturate(0.75 * smoothstep(0.45, 0.08, length(q.xz)) * step(0.0, q.y) + 0.22 * smoothstep(0.5, 0.9, 0.6 * n + 0.5 * m));
    float3 c = mix(float3(0.56, 0.022, 0.018), float3(0.62, 0.42, 0.06), green) * (0.8 + 0.35 * n);

    return mix(c, float3(0.75, 0.55, 0.28), 0.35 * smoothstep(0.78, 0.95, f));   // (its pale specks)
}

// light of colour temperature T, shifted by g, over what it was (as the Milky Way's texels are shifted: sky)
static inline float3 shifted(float T, float g, constant float4 *col) { return max(XYZ2RGB * bb(g * T, col), 0.0) / max(XYZ2RGB * bb(T, col), 1e-30); }

struct AppleHit {   // when, by how much its light is shifted; where its light table is; normal (its own axes), place and ray (turned with it)
    float T, g, knot;
    float3 n, q, d;
};

static inline void appleStep(float r, thread const Geo &g, float3 p, bool fall, thread float &dt) {   // as traceRays steps
    float v2 = dot(g.v, g.v);

    if (r > ROUT + 2.0) {
        dt = 0.3 * r / max(sqrt(v2), 1e-3);
        return;
    }

    dt = min(max(STEPMAX, 0.08 * r), max(r < RH ? 0.1 : 0.025, NSTEP * abs(r - RH)));
    if (r > RH) dt = max(dt, 0.2 * smoothstep(20.0, 60.0, v2));
    dt /= max(sqrt(v2), fall ? 0.05 : 1.0);
    if (fall) dt = min(dt, 0.2 * length(p) / max(length(g.a), 1e-6));
}

// Follows a ray to the first apple it meets. BEAM: follows the beam of a whole tile of pixels, `reach` pixels from its middle to its
// corners, and says only whether it may come to one.
template <bool BEAM> static bool appleRay(float2 c0, float2 size, constant Uniforms &u, device const AppleMoment *tab, constant AppleInfo *info, int count, float reach,
                                          thread AppleHit &hit, thread int &which, thread float3 &jet, thread float2 &age) {
    float4 P = startRay(c0, size, u);
    float3 x = u.C.xyz, p = P.xyz;
    float pt = P.w, T = 0.0, rPrev = 0.0, first = 0.0, top = 0.0;
    float3 dx1 = 0.0, dp1 = 0.0, dx2 = 0.0, dp2 = 0.0;
    float dq1 = 0.0, dq2 = 0.0;

    if (BEAM) {
        float4 P1 = 2.0 * (startRay(c0 + float2(0.25, 0.0), size, u) - startRay(c0 - float2(0.25, 0.0), size, u));
        float4 P2 = 2.0 * (startRay(c0 + float2(0.0, 0.25), size, u) - startRay(c0 - float2(0.0, 0.25), size, u));

        dp1 = P1.xyz;
        dp2 = P2.xyz;
        dq1 = P1.w;
        dq2 = P2.w;
    }

    for (int k = 0; k < count; k++) {
        first = min(first, info[k].when.z);
        top = max(top, info[k].what.w);
    }

    bool fall = u.film.z > 0.5;
    Geo g = geo(x, p, pt);
    float vmax = g.r > RH ? 800.0 : 30.0;
    if (fall) vmax = max(vmax, 30.0 * max(1.0, dot(g.v, g.v)));

    for (int i = 0; i < 600; i++) {
        float r = g.r, v2 = dot(g.v, g.v);
        if (T < first || (r < RH * 1.01 && r < rPrev && rPrev > RH) || v2 > vmax) break;   // (before any was let go)
        if (r > top + 3.0 && r > rPrev && i > 0) break;                                    // (heading out, past them all)
        rPrev = r;

        float dt;
        appleStep(r, g, p, fall, dt);
        float wide = BEAM ? reach * (length(dx1) + length(dx2)) : 0.0;

        for (int k = 0; k < count; k++) {
            constant AppleInfo &a = info[k];
            if (T < a.when.z) continue;
            AppleMoment m = appleAt(tab + k * APPLES, a, min(T, a.when.w));

            // (lengths in this chart are never more than those in its rest frame: B holds all of it)
            float R = a.what.x, B = BOUND * R;
            float3 D = x - m.x.xyz;
            float d = length(D);
            if (BEAM && d < B + wide) return true;

            if (!BEAM && d < 1.6 * B) {
                // into its rest frame: the components along its three axes
                float4 D4_ = float4(0.0, D), K = float4(g.dt, g.v);
                float3 q = float3(dot(m.e1, D4_), dot(m.e2, D4_), dot(m.e3, D4_)) / R, w = float3(dot(m.e1, K), dot(m.e2, K), dot(m.e3, K));
                float l = length(w);

                w /= l;
                float turn = -a.what.y * m.v.w;

                q = turned(q, a.axis.xyz, turn);
                w = turned(w, a.axis.xyz, turn);

                // to the sphere round it, then on to its surface
                float b = dot(q, w), c = dot(q, q) - BOUND * BOUND, disc = b * b - c;

                if (disc > 0.0 && -b + sqrt(disc) > 0.0) {
                    float s = max(-b - sqrt(disc), 0.0), far = -b + sqrt(disc);
                    bool on = false;

                    for (int j = 0; j < 96 && s < far; j++) {
                        float e = appleShape(q + s * w);

                        if (e < 4e-4) {
                            on = true;
                            break;
                        } s += max(e, 4e-4);
                    }

                    float Th = T + s * R / l * g.dt;

                    if (on && Th >= a.when.z && Th <= a.when.w) {
                        float3 y = q + s * w;
                        const float2 o = float2(1.0, -1.0) * 0.004;
                        float3 n = normalize(o.xyy * appleShape(y + o.xyy) + o.yyx * appleShape(y + o.yyx) + o.yxy * appleShape(y + o.yxy) + o.xxx * appleShape(y + o.xxx));

                        hit.T = Th;
                        hit.g = 1.0 / max(abs(pt * m.u.x + dot(p, m.u.yzw)), 1e-6);
                        hit.knot = m.x.w;
                        hit.n = turned(n, a.axis.xyz, -turn);
                        hit.q = y;
                        hit.d = float3(dot(n, w), 0.0, 0.0);
                        which = k;
                        return true;
                    }
                }
            }

            // no further than to where it could first be met, both of them moving
            dt = min(dt, max(d - B - wide, 0.35 * R) / (sqrt(v2) + (1.3 * length(m.v.xyz) + 0.1) * abs(g.dt)));
        }

        Geo g2 = geo(x + 0.5 * dt * g.v, p + 0.5 * dt * g.a, pt);
        Geo g3 = geo(x + 0.5 * dt * g2.v, p + 0.5 * dt * g2.a, pt);
        Geo g4 = geo(x + dt * g3.v, p + dt * g3.a, pt);
        float3 x1 = x + dt / 6.0 * (g.v + 2.0 * (g2.v + g3.v) + g4.v), p1 = p + dt / 6.0 * (g.a + 2.0 * (g2.a + g3.a) + g4.a);
        float T1 = T + dt / 6.0 * (g.dt + 2.0 * (g2.dt + g3.dt) + g4.dt);
        Geo g1 = geo(x1, p1, pt);

        if (BEAM) {
            float3 ax, ap, bx, bp;

            dgeo(x, p, pt, g, dx1, dp1, dq1, ax, ap);
            dgeo(x1, p1, pt, g1, dx1 + dt * ax, dp1 + dt * ap, dq1, bx, bp);
            dx1 += 0.5 * dt * (ax + bx);
            dp1 += 0.5 * dt * (ap + bp);
            dgeo(x, p, pt, g, dx2, dp2, dq2, ax, ap);
            dgeo(x1, p1, pt, g1, dx2 + dt * ax, dp2 + dt * ap, dq2, bx, bp);
            dx2 += 0.5 * dt * (ax + bx);
            dp2 += 0.5 * dt * (ap + bp);
        } else if (JETON > 0.0) jet += jetLight(x, x1, p, p1, pt, T, T1, age);   // (the jets' light in front of it)

        x = x1;
        p = p1;
        g = g1;
        T = T1;
    }

    return false;
}

// The disc's light on it, at moments along its fall: what falls on a surface facing each way along its three axes (XYZ, and in w the
// light's temperature, weighted by brightness). Rays go out from it every way to the disc, taken as a smooth, flat sheet.
kernel void appleLight(device const AppleMoment *tab [[buffer(0)]], device float4 *out [[buffer(1)]], constant float *rad [[buffer(3)]], constant float4 *col [[buffer(4)]], uint id [[thread_position_in_grid]]) {
    AppleMoment m = tab[id];
    float4 sum[6] = { 0, 0, 0, 0, 0, 0 };
    float r0 = rKS(m.x.xyz), dd = r0 * r0 + A * A, f0 = (2.0 * r0 - Q2) * r0 * r0 / (r0 * r0 * r0 * r0 + A * A * m.x.z * m.x.z);
    float4 l0 = float4(1.0, (r0 * m.x.x + A * m.x.y) / dd, (r0 * m.x.y - A * m.x.x) / dd, m.x.z / r0), ul = float4(-m.u.x, m.u.yzw) + f0 * dot(l0, m.u) * l0;
    const int N = 1024;

    for (int i = 0; i < N; i++) {
        float y = 1.0 - (2.0 * float(i) + 1.0) / float(N), s = sqrt(1.0 - y * y), a = 2.3999632 * float(i);
        float3 n = float3(s * cos(a), y, s * sin(a));
        float4 k = -ul + n.x * m.e1 + n.y * m.e2 + n.z * m.e3;   // (back in time, out along n, of unit energy to the apple)
        float3 x = m.x.xyz, p = k.yzw, I = 0.0;
        float pt = k.x, rPrev = 0.0, clear = 1.0, IT = 0.0;
        Geo g = geo(x, p, pt);

        for (int j = 0; j < 200 && clear > 0.02; j++) {
            float r = g.r, v2 = dot(g.v, g.v);
            if ((r < RH * 1.02 && r < rPrev) || v2 > 2000.0 || (r > ROUT && r > rPrev && j > 0)) break;
            rPrev = r;
            float dt = min(max(2.0, 0.15 * r), max(0.03, 0.3 * abs(r - RH))) / max(sqrt(v2), 0.05);
            dt = min(dt, 0.25 * length(p) / max(length(g.a), 1e-6));

            Geo g2 = geo(x + 0.5 * dt * g.v, p + 0.5 * dt * g.a, pt), g3 = geo(x + 0.5 * dt * g2.v, p + 0.5 * dt * g2.a, pt), g4 = geo(x + dt * g3.v, p + dt * g3.a, pt);
            float3 x1 = x + dt / 6.0 * (g.v + 2.0 * (g2.v + g3.v) + g4.v), p1 = p + dt / 6.0 * (g.a + 2.0 * (g2.a + g3.a) + g4.a);

            if (x.z * x1.z < 0.0) {
                float t = x.z / (x.z - x1.z);
                float3 c = mix(x, x1, t);
                float rc = rKS(c);

                if (rc < ROUT && rc > RH * 1.02) {
                    float3 w = gas(c, rc, mix(p, p1, t), pt, rad);
                    float stop = 1.0 - exp(-depth(rc) / max(abs(g.v.z) / max(sqrt(v2), 1e-6), 0.1));

                    if (w.x > 0.0) {
                        float3 b = clear * stop * w.z * bb(w.x * w.y, col);

                        if (!bad(b.x + b.y + b.z)) {
                            I += b;
                            IT += b.y * w.x * w.y;
                        }
                    }

                    clear *= 1.0 - stop;
                }
            }

            x = x1;
            p = p1;
            g = geo(x, p, pt);
        }

        float4 L = float4(I, IT) * (4.0 * M_PI_F / float(N));

        for (int c = 0; c < 3; c++) {
            sum[2 * c] += L * max(n[c], 0.0);
            sum[2 * c + 1] += L * max(-n[c], 0.0);
        }
    }
    for (int c = 0; c < 6; c++) out[id * 6 + uint(c)] = sum[c];
}

// Which 8 × 8 tiles of the picture an apple may be seen in, its lensed images too
kernel void appleTiles(constant Uniforms &u [[buffer(0)]], device uchar *tiles [[buffer(7)]], constant AppleInfo *info [[buffer(8)]], device const AppleMoment *tab [[buffer(9)]], constant int &count [[buffer(11)]],
                       uint2 id [[thread_position_in_grid]], uint2 dim [[threads_per_grid]]) {
    AppleHit h;
    int k;
    float3 jet = 0.0;
    float2 age = 0.0;

    tiles[id.y * dim.x + id.x] = appleRay<true>(float2(id) * 8.0 + 4.0, float2(u.size.xy), u, tab, info, count, 6.0, h, k, jet, age) ? 1 : 0;   // (4 pixels to its sides, and half as much again to spare)
}

// Draws it: four rays a pixel, each lit as the apple's surface is where it meets it, behind whatever gas and jet is in front
kernel void apples(constant Uniforms &u [[buffer(0)]], device const Rec *recs [[buffer(1)]], constant float *rad [[buffer(3)]], constant float4 *col [[buffer(4)]], device const Point *pool [[buffer(5)]],
                   device const uchar *tiles [[buffer(7)]], constant AppleInfo *info [[buffer(8)]], device const AppleMoment *tab [[buffer(9)]], device const float4 *lit [[buffer(10)]], constant int &count [[buffer(11)]],
                   texture3d<float> noise [[texture(0)]], texture2d<float, access::read_write> hdr [[texture(1)]], texture3d<float> eddies [[texture(2)]], texture3d<float> light [[texture(3)]], texture2d<float, access::read> back [[texture(4)]],
                   texture2d<float> deep [[texture(6)]], texture2d<float> swell [[texture(8)]], uint2 id [[thread_position_in_grid]]) {
    uint W = u.size.x, H = u.size.y;
    if (tiles[id.y / 8 * ((W + 7) / 8) + id.x / 8] == 0) return;
    const float2 at[4] = { float2(0.125, 0.625), float2(0.375, 0.125), float2(0.625, 0.875), float2(0.875, 0.375) };
    float3 sum = 0.0, jet = 0.0;
    float cover = 0.0, when = 0.0;
    float2 age = 0.0;

    for (int s = 0; s < 4; s++) {
        AppleHit h;
        int k = 0;
        float3 j = 0.0;
        float2 a = 0.0;
        if (!appleRay<false>(float2(id) + at[s], float2(W, H), u, tab, info, count, 0.0, h, k, j, a)) continue;
        float3 skin = appleSkin(h.q), n2 = h.n * h.n;
        float4 E = 0.0;
        float t = clamp(h.knot, 0.0, float(KNOTS) - 1.001);
        int i = int(t);

        for (int c = 0; c < 3; c++) {
            int o = 2 * c + (h.n[c] < 0.0 ? 1 : 0);
            E += n2[c] * mix(lit[(k * KNOTS + i) * 6 + o], lit[(k * KNOTS + i + 1) * 6 + o], t - float(i));
        }

        float3 c = 0.0;
        if (E.y > 1e-30) c = max(XYZ2RGB * E.xyz, 0.0) * (u.film.x / M_PI_F) * shifted(clamp(E.w / E.y, 400.0, 9e5), h.g, col);

        // … and a lamp's that goes with it, shining from the viewer's side, or the side it shows would be black against black, the disc's
        // light falling on the other: 5500 K (as it would look in whatever band this is), as bright on screen whatever the exposure, in the
        // apple's own frame. What it takes on, from there to here, is real: the shift reddens and dims it like any light
        float facing = saturate(-h.d.x);
        float3 lamp = 0.8 * (0.22 + 0.78 * facing) * shifted(info[k].what.z, h.g, col);

        sum += skin * (c + lamp) + 0.25 * pow(facing, 60.0) * lamp;
        cover += 0.25;
        when += h.T;
        jet += j;
        age += a;
    }
    if (cover == 0.0) return;
    float hits = 4.0 * cover, Th = when / hits;

    sum /= hits;
    jet /= hits;
    if (bad(sum.r + sum.g + sum.b)) return;
    float4 px = hdr.read(id);

    // What is in front of it: the ray's pieces of path through the gas, as far as the apple
    device const Rec &rec = recs[id.y * W + id.x];

    Pieces ps = of(rec, pool);

    float pt = startRay(float2(id) + 0.5, float2(W, H), u).w, pixa = 2.0 * u.view.x / float(W), samples = float(u.pace.x) / 16.0;
    Point hand[2 * CHUNK * RUNS];
    int nh = 0;
    int2 k = 0;
    Piece pc;

    while (nh + 2 <= 2 * CHUNK * RUNS && nextPiece(ps, k, pc)) {
        Path h = unpack(pc);
        if (h.ta <= Th) break;
        bool ends = h.tb < Th;

        if (ends) {
            float t = (h.ta - Th) / (h.ta - h.tb);
            Curve c = curve(h, pt);

            h.xb = c.at(t);
            h.pb = c.dir(t);
            h.fb = mix(h.fa, h.fb, t);
            h.tb = Th;
            h.len *= t;
        }

        hand[nh++] = startOf(h);
        hand[nh++] = endOf(h);
        if (ends) break;
    }

    float3 over = 0.0;
    float clear = 1.0;

    if (nh > 0 || any(jet > 0.0)) {
        // the picture's own light, less what comes from behind the apple: taken as a share of it, so that where the gas in front hides
        // the apple altogether the picture is left just as it was
        float3 e0 = 0.0, e1 = 0.0;
        float t0 = 1.0;
        if ((rec.more[0] & 15u) != 0) march<false>(ps, pt, 0.5, samples, pixa, u, rad, col, noise, light, eddies, deep, swell, true, 1.0, e0, t0);
        if (nh > 0) march<false>(just(hand, nh), pt, 0.5, samples, pixa, u, rad, col, noise, light, eddies, deep, swell, true, 1.0, e1, clear);
        e0 += t0 * float3(rec.em[0], rec.em[1], rec.em[2]) + jetFlicker(float(rec.pad), u) * float3(rec.jet[0], rec.jet[1], rec.jet[2]);
        t0 *= float(rec.tr);
        if (age.y > 0.0) e1 += jetFlicker(age.x / age.y, u) * jet;
        float3 whole = max(XYZ2RGB * (e0 * u.film.x), 0.0) + t0 * back.read(id).xyz, front = max(XYZ2RGB * (e1 * u.film.x), 0.0);
        over = px.xyz * saturate(front / max(whole, 1e-9));
        if (bad(over.r + over.g + over.b + clear)) return;
    }

    hdr.write(float4(mix(px.xyz, over + clear * min(sum, 6e4), cover), px.w), id);   // (w, the gas's own brightness, as it was: it sets the exposure)
}

