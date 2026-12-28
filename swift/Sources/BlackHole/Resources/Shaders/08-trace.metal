// ─────────────────────────── tracing ───────────────────────────
// traceRays follows each pixel's ray back from the camera along its geodesic and keeps its path through the gas; traceHot does the
// same for the radio view, integrating the hot flow's emission as it goes.
kernel void traceRays(constant Uniforms &u [[buffer(0)]], device Rec *recs [[buffer(1)]], device float4 *dirs [[buffer(2)]],
                      constant float *rad [[buffer(3)]], constant float4 *col [[buffer(4)]], texture3d<float> noise [[texture(0)]], texture3d<float> eddies [[texture(1)]], texture3d<float> light [[texture(2)]], texture2d<float> deep [[texture(6)]], texture2d<float> swell [[texture(8)]],
                      device Point *pool [[buffer(5)]], device atomic_uint &used [[buffer(6)]], constant uint &room [[buffer(7)]],
                      uint2 gid [[thread_position_in_grid]]) {
    uint2 px = gid + uint2(0, u.size.z);
    uint at = px.y * u.size.x + px.x;
    float2 size = float2(u.size.xy);
    float2 c0 = float2(px) + 0.5;
    float4 P = startRay(c0, size, u);
    float3 x = u.C.xyz, p = P.xyz;
    float pt = P.w, pixa = 2.0 * u.view.x / size.x, jit = 0.5;

    // The pixel's beam of light, as in the film's renderer (James, von Tunzelmann, Franklin & Thorne 2015): how the ray changes from one
    // pixel to the next, across (1) and down (2), in position, momentum and p_t, carried along with it (Heun's method, on the steps the
    // ray itself takes). From it, how wide a stretch of gas each pixel sees, wherever it is.
    float4 P1 = 2.0 * (startRay(c0 + float2(0.25, 0.0), size, u) - startRay(c0 - float2(0.25, 0.0), size, u));
    float4 P2 = 2.0 * (startRay(c0 + float2(0.0, 0.25), size, u) - startRay(c0 - float2(0.0, 0.25), size, u));
    float3 dx1 = 0.0, dp1 = P1.xyz, dx2 = 0.0, dp2 = P2.xyz;
    float dq1 = P1.w, dq2 = P2.w;

    Rec rec;

    // light from beyond the recorded pieces
    float3 em = 0.0;
    float tr = 1.0;

    // the next run for the overflow buffer; no more room there; pieces in it not yet kept
    Point buf[CHUNK];
    int nb = 0, chunks = 0;
    bool full = false, fresh = false;
    for (int c = 0; c < RUNS; c++) rec.more[c] = 0;

    // vo: the velocity where the piece began
    Path h;
    bool open = false;
    float3 vo = 0.0;
    float2 jetAge = 0.0;   // (the jets' light's mean age: see jetFlicker)
    float tau = 0.0, rPrev = 0.0, T = 0.0;   // T: coordinate time since the camera's moment (negative: earlier)
    float3 jet = 0.0;
    bool esc = false, fall = u.film.z > 0.5;
    Geo g = geo(x, p, pt);

    // Rays winding round a fast-spinning hole only get faster. By this speed the gas they pass is too redshifted to see; any
    // sooner, and the disc would end in a jagged edge there.
    float vmax = g.r > RH ? 800.0 : 30.0;
    if (fall) vmax = max(vmax, 30.0 * max(1.0, dot(g.v, g.v)));

    for (int i = 0; i < 500; i++) {
        float r = g.r, v2 = dot(g.v, g.v);

        // Traced back in time, light only approaches the horizon from outside; from a camera inside every ray heads out,
        // and those that creep up to the horizon without crossing it lead nowhere we can see.
        if ((r < RH * 1.04 && r < rPrev) || v2 > vmax) break;

        if (r < RH && RH - r < 0.01) {
            float zr = x.z / r, rdot = (r * dot(x, g.v) + A * A * zr * g.v.z) / (r * r + A * A * zr * zr);
            if (rdot < 3.3 * (RH - r) * clamp(sqrt(v2), 0.05, 1.0)) break;
        }

        if (r > RESC && r > rPrev && i > 0) {   // (heading out: a camera can be further than that)
            esc = true;
            break;
        }

        rPrev = r;

        bool far = r > ROUT + 2.0;
        float dt;

        if (far) dt = min(0.3 * r, r - (ROUT + 1.0)) / max(sqrt(v2), 1e-3);
        else {
            // (far out, where the bending is slight, steps a fixed fraction of r: a ray crossing a disc 1000 M across took hundreds of 3 M steps)
            dt = min(max(STEPMAX, 0.08 * r), max(r < RH ? 0.1 : 0.025, NSTEP * abs(r - RH)));
            if (g.r > RH) dt = max(dt, 0.2 * smoothstep(20.0, 60.0, v2));   // (by then they go round in near-circles, which takes no care)
            dt /= max(sqrt(v2), fall ? 0.05 : 1.0);   // those are distances, and rays speed up as they plunge
            if (fall) dt = min(dt, 0.2 * length(p) / max(length(g.a), 1e-6));   // a slow ray can still be bending hard
        }

        // 4th-order Runge–Kutta; the derivative at the end is the next step's first
        Geo g2 = geo(x + 0.5 * dt * g.v, p + 0.5 * dt * g.a, pt);
        Geo g3 = geo(x + 0.5 * dt * g2.v, p + 0.5 * dt * g2.a, pt);
        Geo g4 = geo(x + dt * g3.v, p + dt * g3.a, pt);
        float3 x1 = x + dt / 6.0 * (g.v + 2.0 * (g2.v + g3.v) + g4.v), p1 = p + dt / 6.0 * (g.a + 2.0 * (g2.a + g3.a) + g4.a);
        Geo g1 = geo(x1, p1, pt);
        float T1 = T + dt / 6.0 * (g.dt + 2.0 * (g2.dt + g3.dt) + g4.dt);

        if (JETON > 0.0) {   // (dimmed by the gas the ray has gone through)
            float dim = exp(-min(tau, 30.0));
            float2 a = 0.0;

            jet += dim * jetLight(x, x1, p, p1, pt, T, T1, a);
            jetAge += dim * a;
        }

        float3 ex1 = dx1, ex2 = dx2;   // (the beam where the step began)
        {   // (all the way out: where it ends up in the sky, too, depends on it)
            float3 ax, ap, bx, bp;

            dgeo(x, p, pt, g, dx1, dp1, dq1, ax, ap);
            dgeo(x1, p1, pt, g1, dx1 + dt * ax, dp1 + dt * ap, dq1, bx, bp);
            dx1 += 0.5 * dt * (ax + bx);
            dp1 += 0.5 * dt * (ap + bp);
            dgeo(x, p, pt, g, dx2, dp2, dq2, ax, ap);
            dgeo(x1, p1, pt, g1, dx2 + dt * ax, dp2 + dt * ap, dq2, bx, bp);
            dx2 += 0.5 * dt * (ax + bx);
            dp2 += 0.5 * dt * (ap + bp);
        }

        // the part of this step, ta to tb, within 4 H of the midplane (H as swollen as the disc can get there, swellRange, over 1.15:
        // above 4/1.15 of its thickness lies under 0.1% of a patch's gas, and a thin disc's swellings, under 1.15×, need no more room
        // than it had. All of it, 1.15× more, cost 15% more tracing and 10% more shading, for the same picture)
        float ba = 4.0 / 1.15 * swellRange(r).y * hr(r) * r, bz = 4.0 / 1.15 * swellRange(g1.r).y * hr(g1.r) * g1.r,
              qa = abs(x.z) - ba, qb = abs(x1.z) - bz, ta = 0.0, tb = 1.0;
        bool crossed = x.z * x1.z < 0.0, in = !far && (qa < 0.0 || qb < 0.0 || crossed) && min(r, g1.r) < ROUT;

        if (in) {
            if (qa > 0.0) ta = qa / (qa - (sign(x.z) * x1.z - bz));
            if (qb > 0.0) tb = 1.0 - qb / (qb - (sign(x1.z) * x.z - ba));
            float3 D = x1 - x, E = p1 - p;
            float3 c2 = 3.0 * D - dt * (2.0 * g.v + g1.v), c3 = dt * (g.v + g1.v) - 2.0 * D;
            float3 e2 = 3.0 * E - dt * (2.0 * g.a + g1.a), e3 = dt * (g.a + g1.a) - 2.0 * E;

            tb = max(ta, tb);

            if (!open) {
                open = true;
                h.len = 0.0;
                vo = g.v + ta * (g1.v - g.v);
                h.xa = x + ta * (dt * g.v + ta * (c2 + ta * c3));
                h.pa = p + ta * (dt * g.a + ta * (e2 + ta * e3));
                h.fa = beamOf(mix(ex1, dx1, ta), mix(ex2, dx2, ta), vo, h.xa, u.C.xyz, pixa);
                h.ta = mix(T, T1, ta);
            }

            h.len += (tb - ta) * dt;
            h.xb = x + tb * (dt * g.v + tb * (c2 + tb * c3));
            h.pb = p + tb * (dt * g.a + tb * (e2 + tb * e3));
            h.fb = beamOf(mix(ex1, dx1, tb), mix(ex2, dx2, tb), mix(g.v, g1.v, tb), h.xb, u.C.xyz, pixa);
            h.tb = mix(T, T1, tb);

            // (taken at this step's own middle, in the gas: the piece's middle, h.xa to h.xb, can lie far inwards of it on a long piece,
            // where the disc is thinner, and its depth per M much greater)
            float tm = 0.5 * (ta + tb);
            float3 m = x + tm * (dt * g.v + tm * (c2 + tm * c3));
            float rm = max(length(m), 0.5);

            // (as little as there can be: the disc as thin or as swollen as it can get there, whichever leaves less here. Where it
            // swells its gas is spread higher and thinner, and taken as the smooth disc, the light would seem used up early, leaving
            // the gas behind undrawn: dark wedges cut along the steps)
            // The gas's profile is followed across the step, not taken at its middle: through the step's two halves, its height going
            // straight from end to end of each, the depth they pass is the share of the column between those heights. Taken at the
            // middle, a step across the midplane counted the densest gas all the way through, ~1.6× what is there, and in a thick,
            // swollen disc rays stopped with light still coming through: dark specks where the gas behind went undrawn.
            float hm = hr(rm) * rm;
            float2 wr = swellRange(rm);
            float za = x.z + ta * (dt * g.v.z + ta * (c2.z + ta * c3.z)), zb = x.z + tb * (dt * g.v.z + tb * (c2.z + tb * c3.z));
            float len = (tb - ta) * dt, share = crossing(za, m.z, zb, hm, wr);

            tau += depth(rm) * share * funnel(m, rm) * min(len, 4.0 * wr.y * hm);

            // Too long now: end the piece exactly where it got too long (found by halving), and go on with a new one from there. Ended at
            // the end of the step instead, the next pixel's ray, a step's length different, would be cut into pieces somewhere else,
            // and the small errors of the cubics change where that changes: sharp-edged arcs across the gas, fixed on the screen.
            float3 vb = mix(g.v, g1.v, tb);
            float rb = mix(r, g1.r, tb);

            if (tooLong(h.xa, h.pa, vo, h.xb, h.pb, vb, rb, fall)) {   // (also in the step it leaves the gas in)
                float lo = ta, hi = tb;

                for (int k = 0; k < 10; k++) {
                    float t = 0.5 * (lo + hi);

                    if (tooLong(h.xa, h.pa, vo, x + t * (dt * g.v + t * (c2 + t * c3)), p + t * (dt * g.a + t * (e2 + t * e3)), mix(g.v, g1.v, t), mix(r, g1.r, t), fall)) hi = t;
                    else lo = t;
                }

                float sc = hi;
                float3 xs = x + sc * (dt * g.v + sc * (c2 + sc * c3)), ps = p + sc * (dt * g.a + sc * (e2 + sc * e3)), vs = mix(g.v, g1.v, sc);
                float fs = beamOf(mix(ex1, dx1, sc), mix(ex2, dx2, sc), vs, xs, u.C.xyz, pixa);
                float ts = mix(T, T1, sc);
                Path q = h;

                q.xb = xs;
                q.pb = ps;
                q.fb = fs;
                q.tb = ts;
                q.len = h.len - (tb - sc) * dt;
                if (q.len >= 1e-3) keep(q, rec, buf, nb, chunks, full, fresh, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);

                if (tau > TAUSTOP || tr < 0.005) {
                    open = false;
                    break;
                }

                h.xa = xs;
                h.pa = ps;
                h.fa = fs;
                h.ta = ts;
                vo = vs;
                h.len = (tb - sc) * dt;
            }
        }

        // close the piece when it leaves the gas (or, in one long step, has got too long again)
        if (open && (!in || tb < 1.0 || tooLong(h.xa, h.pa, vo, h.xb, h.pb, mix(g.v, g1.v, tb), mix(r, g1.r, tb), fall))) {
            if (h.len >= 1e-3) keep(h, rec, buf, nb, chunks, full, fresh, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);
            open = false;
            if (tau > TAUSTOP || tr < 0.005) break;   // (even a thin patch of cloud stops all the light by then)
        }

        x = x1;
        p = p1;
        g = g1;
        T = T1;
    }
    if (open) keep(h, rec, buf, nb, chunks, full, fresh, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);
    if (fresh) flush(rec, buf, nb, chunks, full, fresh, pool, used, room, pt, jit, pixa, u, rad, col, noise, light, eddies, deep, swell, em, tr);
    rec.spread = spreadOf(of(rec, pool), u);
    for (int i = 0; i < 3; i++) rec.em[i] = half(min(em[i], 6e4));
    rec.tr = half(tr);
    for (int i = 0; i < 3; i++) rec.jet[i] = half(min(jet[i], 6e4));
    rec.pad = half(jetAge.y > 0.0 ? min(jetAge.x / jetAge.y, 6e4) : 0.0);
    recs[at] = rec;

    if (esc) {
        // the direction, and how it changes a pixel across and down: exact, from the beam (where the neighbours' rays end up says
        // the same only where they end up nearby, which near the shadow's edge and the rings round it they don't)
        float lp = length(p);
        float3 d = farField(x, g.v), j1 = (dp1 - dot(dp1, d) * d) / lp, j2 = (dp2 - dot(dp2, d) * d) / lp;
        float3x3 R = float3x3(float3(u.view.z, u.view.y, 0.0), float3(-u.view.y, u.view.z, 0.0), float3(0.0, 0.0, 1.0));   // (turned with the sky)

        d = R * d;
        j1 = R * j1;
        j2 = R * j2;

        float3 e1 = skyE1(d), e2 = cross(d, e1);
        half4 J = half4(clamp(float4(dot(j1, e1), dot(j1, e2), dot(j2, e1), dot(j2, e2)) / pixa, -6e4, 6e4));

        dirs[at] = float4(octIn(d), as_type<float>(J.xy), as_type<float>(J.zw));
    } else dirs[at] = float4(9.0, 0.0, 0.0, 0.0);   // (none)
}


// The hot flow's rays (HOT = 1): transfer of Stokes I, Q, U, as brightness temperatures (10⁹ K), along the whole ray, done again every
// frame (the flow turns, and the hotspot orbits). Each step between samples: α exponential along it (log-mean Δτ), S linear in τ,
// integrated exactly (KerrPhysics Transfer). The record's light is the result; no pieces, and no sky behind it.
kernel void traceHot(constant Uniforms &u [[buffer(0)]], device Rec *recs [[buffer(1)]], device float4 *dirs [[buffer(2)]],
                     texture3d<float> noise [[texture(1)]], texture2d<float> flow [[texture(3)]], constant Flow &fl [[buffer(8)]], device const float *rowMean [[buffer(9)]],
                     texture2d<float> deepD [[texture(6)]], texture2d<float> deepB [[texture(7)]], uint2 gid [[thread_position_in_grid]]) {
    uint2 px;
    if (!pixelOf(gid, u.size, px)) return;

    uint at = px.y * u.size.x + px.x;
    float2 size = float2(u.size.xy), c0 = float2(px) + 0.5;
    float4 P = startRay(c0, size, u);
    float3 x = u.C.xyz, p = P.xyz;
    float pt = P.w;
    Geo g = geo(x, p, pt);

    // κ of the screen's right and up axes, ⊥ this ray in the camera's frame
    float2 kc1 = 0.0, kc2 = 0.0;

    if (POL > 0.0) {
        float2 scr = (c0 - 0.5 * size) / (0.5 * size.x);
        scr.y = -scr.y;

        float us = u.view.x, nn = sqrt(1.0 + us * us * dot(scr, scr));
        float4 n = (u.E0 + scr.x * u.E1 + scr.y * u.E2) / nn, k = u.U0 + n;
        float4 f1 = u.E1 / us - (scr.x * us / nn) * n, f2 = u.E2 / us - (scr.y * us / nn) * n;

        f2 -= dot(f1, f2) == 0.0 ? 0.0 : 0.0;   // (Minkowski-orthogonal in the camera frame already, up to the pixel's own tilt)
        float l1 = sqrt(max(1.0 - scr.x * scr.x * us * us / (nn * nn), 1e-6)), l2 = sqrt(max(1.0 - scr.y * scr.y * us * us / (nn * nn), 1e-6));

        kc1 = kappaWP(x, g.r, k, f1 / l1);
        kc2 = kappaWP(x, g.r, k, f2 / l2);
    }

    float3 I = 0.0;
    float clear = 1.0, aPrev = -1.0, hPrev = 0.0, T = 0.0, rPrev = 0.0, tPrev = 0.0;
    float3 sPrev = 0.0, xPrev = x, pPrev = p;
    float rot = 0.0, rvPrev = 0.0;   // (Q, U)'s Faraday turn from the camera to here
    float nHot = 0.0, nEnter = 0.0, nStep = 0.0;   // (HOTCOUNT: calls of hot(), entries from empty space, steps)

    for (int i = 0; i < 1500; i++) {
        float r = g.r, v2 = dot(g.v, g.v);
        if ((r < RH * 1.02 && r < rPrev) || v2 > 800.0 || (r > RESC && r > rPrev && i > 0)) break;
        nStep += 1.0;
        rPrev = r;

        float dt = r > HOTRMAX + 2.0 ? min(0.3 * r, max(r - HOTRMAX - 1.0, 0.5)) / max(sqrt(v2), 1e-3) : min(HOTSTEP * r + 0.02, max(0.025, NSTEP * abs(r - RH))) / max(sqrt(v2), 1.0);
        if (aPrev > 0.0) dt = min(dt, max(1.0 / aPrev, 0.01));   // each step's optical depth near one where the flow is dense
        if (RJET > 0.0 && r < HOTRMAX + 2.0 && abs(x.z) > 0.4 * JZ0 && length(x.xy) < 1.5 * jetWall(abs(x.z)))
            dt = min(dt, 0.15 * jetWall(abs(x.z)) / max(sqrt(v2), 1.0));   // (in the jets: steps a fraction of their width, or their edge shows the steps)
        if (r < HOTRMAX + 2.0 && NOHOT == 0.0) {
            HotOut h = hot(x, p, pt, float4(g.dt, g.v), r, T + u.stale.y, u.film.w, kc1, kc2, noise, flow, fl, rowMean, u.view.w, deepB, deepD);
            nHot += 1.0;

            // light from here is turned by all the plasma between here and the camera; and within one step, by a turn of more than a
            // radian or so, its own parts cancel (Burn 1966): depolarised by sin(Δ/2)/(Δ/2)
            float dRot = 0.5 * (rvPrev + h.rv) * hPrev;

            rot += dRot;
            rvPrev = h.rv;

            float burn = abs(dRot) > 1e-3 ? abs(sin(0.5 * dRot) / (0.5 * dRot)) : 1.0;
            float2 quT = burn * float2(cos(rot) * h.qu.x - sin(rot) * h.qu.y, sin(rot) * h.qu.x + cos(rot) * h.qu.y);
            float3 src = float3(h.tb, h.tb * quT);
            float dtau = 0.0;
            bool entering = false;

            if (aPrev > 0.0 && h.alpha > 0.0) {
                float q = h.alpha / aPrev;
                dtau = hPrev * (abs(q - 1.0) < 1e-3 ? 0.5 * (aPrev + h.alpha) : (h.alpha - aPrev) / log(q));
            } else if (aPrev == 0.0 && h.alpha > 0.0 && 0.5 * hPrev * h.alpha < 0.02) {
                // Coming in from nothing, but thin across the step (Δτ < 0.02): where the edge falls within it can't show, so one step,
                // α rising linearly from 0 and S the sample's (∫ S α dλ = S Δτ): the 13 extra samples below only for opaque edges
                float d = 0.5 * hPrev * h.alpha, e = exp(-d);

                I += clear * src * (1.0 - e);
                clear *= e;
                entering = true;
            } else if (aPrev == 0.0 && h.alpha > 0.0) {
                // Coming in from nothing: where it starts (by halving), and rising from 0 there across the rest of the step. Light from an
                // opaque edge is the surface's, not wherever this sample fell inside it (that drew a sawtooth along the jets).
                float lo = 0.0, hi = 1.0;
                float3 edge = src;

                for (int b = 0; b < 6; b++) {
                    float sm = 0.5 * (lo + hi);
                    float3 xm = mix(xPrev, x, sm);
                    HotOut hm = hot(xm, mix(pPrev, p, sm), pt, float4(g.dt, g.v), rKS(xm), mix(tPrev, T, sm) + u.stale.y, u.film.w, kc1, kc2, noise, flow, fl, rowMean, u.view.w, deepB, deepD);

                    if (hm.alpha > 0.0) {
                        hi = sm;
                        edge = float3(hm.tb, hm.tb * turn(hm.qu, rot));
                    } else lo = sm;
                }

                // … then across the layer from there to this sample in 8 steps: where the medium turns opaque within a fraction of a step,
                // one straight line from 0 put the surface in the wrong place
                float aP = 0.0;
                float3 sP = edge;

                for (int b = 1; b <= 8 && clear > 0.004; b++) {
                    float sm = hi + (1.0 - hi) * float(b) / 8.0;
                    float3 xm = mix(xPrev, x, sm);
                    HotOut hm = b == 8 ? h : hot(xm, mix(pPrev, p, sm), pt, float4(g.dt, g.v), rKS(xm), mix(tPrev, T, sm) + u.stale.y, u.film.w, kc1, kc2, noise, flow, fl, rowMean, u.view.w, deepB, deepD);
                    float3 sm3 = float3(hm.tb, hm.tb * turn(hm.qu, rot));
                    float d = (1.0 - hi) / 8.0 * hPrev * 0.5 * (aP + hm.alpha), e = exp(-d);

                    I += clear * 0.5 * (sP + sm3) * (1.0 - e);
                    clear *= e;
                    aP = hm.alpha;
                    sP = sm3;
                }

                // (done: nothing more for this step)
                entering = true;
                nEnter += 1.0;
            }

            if (clear < 0.004) {
                clear = 0.0;
                break;
            }

            if (dtau > 0.0 && !entering) {
                float e = exp(-dtau);

                // S linear in τ across the step, exactly, thin or thick (∫ S e^−τ dτ): thick, it is the near end's S that is seen.
                // (An average weighted by α leant on the far end, the deeper sample, wherever α grows inwards: the jets' edges.)
                float lin = dtau > 1e-4 ? (1.0 - e * (1.0 + dtau)) / dtau : 0.5 * dtau;

                I += clear * (sPrev * (1.0 - e) + (src - sPrev) * lin);

                clear *= e;

                if (clear < 0.004) {
                    clear = 0.0;
                    break;
                }
            }

            aPrev = h.alpha;
            sPrev = src;
            hPrev = dt;
            xPrev = x;
            pPrev = p;
            tPrev = T;
        }

        Geo g2 = geo(x + 0.5 * dt * g.v, p + 0.5 * dt * g.a, pt);
        Geo g3 = geo(x + 0.5 * dt * g2.v, p + 0.5 * dt * g2.a, pt);
        Geo g4 = geo(x + dt * g3.v, p + dt * g3.a, pt);

        T += dt / 6.0 * (g.dt + 2.0 * (g2.dt + g3.dt) + g4.dt);
        x += dt / 6.0 * (g.v + 2.0 * (g2.v + g3.v) + g4.v);
        p += dt / 6.0 * (g.a + 2.0 * (g2.a + g3.a) + g4.a);
        g = geo(x, p, pt);
    }

    Rec rec;
    for (int c = 0; c < RUNS; c++) rec.more[c] = 0;
    rec.spread = 0;
    if (HOTCOUNT > 0.0) I = float3(nStep, nHot, nEnter);
    if (NOHOT > 0.0) I = float3(T + x.x + x.y + x.z, nStep, 0.0) * 1e-6;   // (keeps the geodesics live when timing them alone)
    for (int c = 0; c < 3; c++) rec.em[c] = half(clamp(I[c], -6e4, 6e4));
    rec.tr = half(0.0);
    rec.jet[0] = rec.jet[1] = rec.jet[2] = rec.pad = 0;
    recs[at] = rec;
    dirs[at] = float4(9.0, 0.0, 0.0, 0.0);
}

