// The radio view through the simulated gas (Simulation/GRMHD.swift): its density, heat, motion and field where the ray passes, the
// synchrotron light of hot electrons there with its polarisation, and all four Stokes parameters carried along the ray, through absorption and
// Faraday rotation and conversion. Coefficients: Dexter 2016 (MNRAS 462, 115), appendices A and B. The gas as it is now, all along the ray
// ("fast light", as the EHT's own library is made: 2022 Paper V).
struct SimGas {
    float n1, n2, x0, dx1;      // cells in r and θ; ln r of the first face; their width
    float squeeze, density, rMax, sigma;   // θ's squeeze; g cm⁻³ per unit of the gas's density; where the light starts; emission only where b²/ρ is less
    float gam, polarity, step, pad;        // adiabatic index; which way the field runs (±1; the gas doesn't care); steps, of r
    float rHigh, rLow, pad1, pad2;         // T_i/T_e where the gas's pressure outdoes the field's, and where the field's does
};

struct Local {   // the gas in the chart: u^μ, b^μ; density (its units), Θ of protons and electrons together u/ρ, b²
    float4 u, b;
    float rho, heat, b2;
    float3 K;   // the metric there: η + f l⊗l, l = (1, K)
    float f;
};

static inline float4 lowered(Local w, float4 v) {
    float s = w.f * (v.x + dot(w.K, v.yzw));
    return float4(-v.x + s, v.yzw + s * w.K);
}

static inline Local simGas(float3 x, float r, float view, constant SimGas &s, texture3d<float> ga, texture3d<float> gb) {
    constexpr sampler smooth(filter::linear, s_address::clamp_to_edge, t_address::clamp_to_edge, r_address::repeat);
    float ct = clamp(x.z / r, -1.0, 1.0), th = acos(ct), st = max(sqrt(1.0 - ct * ct), 1e-4), q = 1.0 - s.squeeze;

    // θ = πy + ½(1 − squeeze) sin 2πy, solved for y by Newton's method from y = θ/π, where sin 2πy and cos 2πy are sin 2θ and cos 2θ:
    // that first round needs no sincos. Three rounds in all: within 3×10⁻⁶ of y (a cell is 1/64) for the shipped squeeze, 0.4.
    float y = th / M_PI_F - q * sqrt(1.0 - ct * ct) * ct / (M_PI_F * (1.0 + q * (2.0 * ct * ct - 1.0)));

    for (int i = 0; i < 2; i++) {
        float cy, sy = sincos(2.0 * M_PI_F * y, cy), e = M_PI_F * y + 0.5 * q * sy - th;
        y -= e / (M_PI_F * (1.0 + q * cy));
    }

    float lr = log(r);
    float3 at = float3((lr - s.x0) / (s.dx1 * s.n1), y, fract((atan2(x.y * r - A * x.x, x.x * r + A * x.y) + view) / (2.0 * M_PI_F)));
    float4 a = ga.sample(smooth, at), b = gb.sample(smooth, at);

    // along ∂_r, ∂_θ and ∂_φ of the chart
    float d = r * r + A * A, f = (2.0 * r - Q2) * r * r / (r * r * r * r + A * A * x.z * x.z);
    float3 K = float3((r * x.x + A * x.y) / d, (r * x.y - A * x.x) / d, ct), eth = float3(x.x * ct / (st * r), x.y * ct / (st * r), -st), eph = float3(-x.y, x.x, 0.0) / (r * st);
    float3 V = a.z * K + a.w * eth + b.x * eph, B = (b.y * K + b.z * eth + b.w * eph) * (0.01 * s.polarity * exp(-1.25 * lr));
    float kv = dot(K, V), gam = sqrt(1.0 + dot(V, V) + f * kv * kv), al = rsqrt(1.0 + f);
    Local o;

    o.K = K;
    o.f = f;
    o.rho = exp(a.x);
    o.heat = exp(a.y);
    o.u = float4(gam / al, V - gam * al * f * K);

    float bu = dot(B, V) + f * dot(K, B) * kv, kb = dot(K, B);

    o.b = (float4(0.0, B) + bu * o.u) / o.u.x;
    o.b2 = (dot(B, B) + f * kb * kb + bu * bu) / (o.u.x * o.u.x);
    return o;
}

// K₀, K₁ and K₂ of x (Abramowitz & Stegun 9.8), times e^x so that cold electrons don't underflow
static inline float3 besselK(float x) {
    float k0, k1;

    if (x <= 2.0) {
        float t = (x / 3.75) * (x / 3.75), y = x * x / 4.0, e = exp(x);
        float i0 = 1.0 + t * (3.5156229 + t * (3.0899424 + t * (1.2067492 + t * (0.2659732 + t * (0.0360768 + t * 0.0045813)))));
        float i1 = x * (0.5 + t * (0.87890594 + t * (0.51498869 + t * (0.15084934 + t * (0.02658733 + t * (0.00301532 + t * 0.00032411))))));

        k0 = e * (-log(x / 2.0) * i0 + (-0.57721566 + y * (0.42278420 + y * (0.23069756 + y * (0.03488590 + y * (0.00262698 + y * (0.00010750 + y * 0.0000074)))))));
        k1 = e * (log(x / 2.0) * i1 + (1.0 / x) * (1.0 + y * (0.15443144 + y * (-0.67278579 + y * (-0.18156897 + y * (-0.01919402 + y * (-0.00110404 + y * (-0.00004686))))))));
    } else {
        float y = 2.0 / x, e = rsqrt(x);

        k0 = e * (1.25331414 + y * (-0.07832358 + y * (0.02189568 + y * (-0.01062446 + y * (0.00587872 + y * (-0.00251540 + y * 0.00053208))))));
        k1 = e * (1.25331414 + y * (0.23498619 + y * (-0.03655620 + y * (0.01504268 + y * (-0.00780353 + y * (0.00325614 + y * (-0.00068245)))))));
    }

    return float3(k0, k1, k0 + 2.0 * k1 / x);
}

// Per cm in the gas's frame: absorption α_I, α_Q, α_V, and rotation ρ_Q, ρ_V, with Q along the light's own E-vector (⊥ the field)
struct Synch { float aI, aQ, aV, rQ, rV; };

// (e/2πm_e c, e²c/2m_e c² and e²/m_e c are put in as numbers: the compiler may multiply a formula out in any order, and the electron's mass
// in grams, squared, is too small for a float)
static inline Synch synchrotron(float n, float B, float the, float nu, float cosB) {
    Synch o;
    float sinB = sqrt(max(1.0 - cosB * cosB, 1e-6)), nuB = 2.7992490e6 * B, x = nu / (1.5 * nuB * sinB * the * the);
    float3 k = besselK(1.0 / the);

    o.aI = o.aQ = o.aV = 0.0;

    if (x < 1e4 && the > 0.1) {
        // Kirchhoff, hν ≪ kT: α = j c²/(2ν² kT). (their 1/θ² is K₂'s limit for hot electrons, 2/K₂: kept whole here)
        float x3 = pow(x, -1.0 / 3.0), cut = exp(1.0 / the - 1.8899 / x3), base = 4.2239863e-3 * n / (3.46410162 * nu * the) * 2.0 / k.z * cut;

        o.aI = base * 2.5651 * (1.0 + 1.92 * x3 + 0.9977 * x3 * x3);
        o.aQ = base * 2.5651 * (1.0 + 0.932 * x3 + 0.4998 * x3 * x3);
        o.aV = base * 4.0 / 3.0 * cosB / sinB / the * (1.8138 / x + 3.423 * x3 * x3 + 0.02955 * rsqrt(x) + 2.0377 * x3);
    }

    float X = rsqrt(1.0606602e-3 * max(x, 1e-9)), c = 8.4479726e-3 * n;
    float f = 2.011 * exp(-pow(X, 1.035) / 4.7) - cos(0.5 * X) * exp(-sqrt(X) / 2.73) - 0.011 * exp(-X / 47.2);

    f += (0.011 * exp(-X / 47.2) - 3.7076e2 * pow(X, -8.0 / 3.0)) * 0.5 * (1.0 + tanh(10.0 * log(X / 120.0)));   // (2^−⅓ 3^−23/6 10⁴ π)
    // (a correction for hot electrons, where it was fitted)
    float hot = the > 0.3 ? smoothstep(0.3, 1.0, the) * 0.4379 * log(1.0 + 0.001858 * pow(X, 1.503)) * exp(1.0 / the) : 0.0;

    o.rQ = c * (nuB / nu) * (nuB / nu) * sinB * sinB / nu * f * (k.y / k.z + 6.0 * the);
    o.rV = 2.0 * c * nuB / (nu * nu) * cosB * max(k.x - hot, 0.0) / k.z;
    return o;
}

// a row of the matrix that brings (I, Q, U, V) to the camera, times what one more stretch of gas does
struct Through { float plus, minus, c2, s2, cr, sr, cq, sq; };

static inline float4 through(float4 o, Through t) {
    // turned so that Q is along the light's own direction; I ± Q fade by α_I ± α_Q; Q and U turn; U and V
    float q = t.c2 * o.y + t.s2 * o.z, u = -t.s2 * o.y + t.c2 * o.z, a = 0.5 * (o.x + q) * t.plus, b = 0.5 * (o.x - q) * t.minus, m = sqrt(t.plus * t.minus);
    float i = a + b, v = o.w * m;

    q = a - b;
    u *= m;

    float q1 = t.cr * q + t.sr * u, u1 = -t.sr * q + t.cr * u, u2 = t.cq * u1 - t.sq * v, v2 = t.sq * u1 + t.cq * v;

    return float4(i, t.c2 * q1 - t.s2 * u2, t.s2 * q1 + t.c2 * u2, v2);
}

static inline float radiusAt(float3 x) {
    float q = dot(x, x) - A * A;
    return sqrt(0.5 * (q + sqrt(q * q + 4.0 * A * A * x.z * x.z)));
}

kernel void traceGas(constant Uniforms &u [[buffer(0)]], device Rec *recs [[buffer(1)]], device float4 *dirs [[buffer(2)]], constant SimGas &sim [[buffer(8)]],
                     texture3d<float> ga [[texture(1)]], texture3d<float> gb [[texture(2)]], uint2 gid [[thread_position_in_grid]]) {
    uint2 px;
    if (!pixelOf(gid, u.size, px)) return;

    uint at = px.y * u.size.x + px.x;
    float2 size = float2(u.size.xy), c0 = float2(px) + 0.5;
    float4 P = startRay(c0, size, u);
    float3 x = u.C.xyz, p = P.xyz;
    float pt = P.w;
    Geo g = geo(x, p, pt);

    // κ of the screen's right and up axes, ⊥ this ray in the camera's frame (as traceHot)
    float2 scr = (c0 - 0.5 * size) / (0.5 * size.x);
    scr.y = -scr.y;

    float us = u.view.x, nn = sqrt(1.0 + us * us * dot(scr, scr));
    float4 nv = (u.E0 + scr.x * u.E1 + scr.y * u.E2) / nn, k0 = u.U0 + nv, f1 = u.E1 / us - (scr.x * us / nn) * nv, f2 = u.E2 / us - (scr.y * us / nn) * nv;
    float l1 = sqrt(max(1.0 - scr.x * scr.x * us * us / (nn * nn), 1e-6)), l2 = sqrt(max(1.0 - scr.y * scr.y * us * us / (nn * nn), 1e-6));
    float2 kc1 = kappaWP(x, g.r, k0, f1 / l1), kc2 = kappaWP(x, g.r, k0, f2 / l2);

    float4 I = 0.0, oI = float4(1, 0, 0, 0), oQ = float4(0, 1, 0, 0), oU = float4(0, 0, 1, 0);
    float rPrev = 0.0, before = 1e9, dtBefore = 0.0, steep = 0.0;   // before: ln of σ over where the light stops, at the last look; steep: how fast it has changed lately
    float cgs = sim.density, gauss = sqrt(12.5663706 * cgs) * C_CGS;

    for (int i = 0; i < 3000; i++) {
        float r = g.r, v2 = dot(g.v, g.v);
        if ((r < RH * 1.005 && r < rPrev) || v2 > 800.0 || (r > RESC && r > rPrev && i > 0) || oI.x < 1e-3) break;
        rPrev = r;

        float speed = max(sqrt(v2), 1e-3), dt = r > sim.rMax + 1.0 ? min(0.3 * r, max(r - sim.rMax, 0.5)) / speed : 2.0 * min(sim.step * r * (1.0 + 0.1 * r), max(0.01, 0.2 * abs(r - RH) + 0.01)) / max(speed, 1.0);
        Geo g2 = geo(x + 0.5 * dt * g.v, p + 0.5 * dt * g.a, pt), g3 = geo(x + 0.5 * dt * g2.v, p + 0.5 * dt * g2.a, pt), g4 = geo(x + dt * g3.v, p + dt * g3.a, pt);

        float3 xn = x + dt / 6.0 * (g.v + 2.0 * (g2.v + g3.v) + g4.v), pn = p + dt / 6.0 * (g.a + 2.0 * (g2.a + g3.a) + g4.a);
        Geo gn = geo(xn, pn, pt);

        // The gas is looked at in the middle of each half of the step. But the light stops dead where σ passes sim.sigma: looks that fall
        // to this side of that edge or the other, as the steps happen to lie, draw lines over the picture. So a half with the edge in
        // or near it is gone over again in finer looks, the more the steeper σ is there, and one the edge passes through counts for the part of
        // it that shines. The steepness is remembered for about a step: where the gas is pressed into a sheet between fields that run opposite ways,
        // nearly all the light is in two spikes at its faces, and σ is level for a moment between them, which would pass for calm.
        float done = min(g.r, gn.r) < sim.rMax ? 0.0 : 1.0, width = 0.5;   // how much of the step is done; how much the next look is for
        int fine = 0;                                                     // finer looks to come

        while (done < 0.999) {
            // (along the cubic through the step's ends, with the light's speed there)
            float dl = dt * width, from = done, s = done + 0.5 * width, s1 = 1.0 - s;
            bool first = width == 0.5;
            float3 xm = s1 * s1 * (1.0 + 2.0 * s) * x + s * s * (3.0 - 2.0 * s) * xn + dt * s * s1 * (s1 * g.v - s * gn.v);
            float3 vm = 6.0 * s * s1 / dt * (xn - x) + s1 * (1.0 - 3.0 * s) * g.v + s * (3.0 * s - 2.0) * gn.v;
            float rm = radiusAt(xm);

            done += width;
            if (fine > 0 && --fine == 0) width = 0.5;
            if (rm >= sim.rMax || rm <= RH) continue;

            Local w = simGas(xm, rm, u.view.w, sim, ga, gb);
            float4 k4 = float4(mix(g.dt, gn.dt, s), vm), kl = lowered(w, k4);
            float E = dot(w.u, kl), over = log(max(w.b2 / w.rho, 1e-9) / sim.sigma);
            float change = before < 1e8 ? abs(over - before) * 2.0 * dl / (dl + dtBefore) : 0.0;   // (across this look's stretch)

            float steepNow = max(change / dl, steep * exp2(-dl / dt)), turn = steepNow * dl;

            if (first && abs(over) < 1.5 * max(turn, 0.1)) {
                done = from;
                fine = clamp(int(4.0 * turn), 2, 12);
                width = 0.5 / float(fine);
                continue;
            }

            float part = change > 1e-4 ? clamp(0.5 - over / change, 0.0, 1.0) : over < 0.0 ? 1.0 : 0.0;

            before = over;
            dtBefore = dl;
            steep = steepNow;

            if (part > 0.0 && E > 1e-3 && E < 1e3) {
                // electrons a share of the protons' heat that falls as the gas pressure wins over the field's (Mościbrodzka et al. 2016;
                // EHT 2021 Paper VIII eqs. 9–10)
                float beta = 2.0 * (sim.gam - 1.0) * w.rho * w.heat / max(w.b2, 1e-20), R = (sim.rHigh * beta * beta + sim.rLow) / (1.0 + beta * beta);
                float the = clamp(2.0 * MP_ME * w.heat / (3.0 * (2.0 + R)), 0.02, 2000.0), n = w.rho * cgs / (ME_G * MP_ME);

                // (k4 runs back along the light)
                float bb = sqrt(max(w.b2, 1e-30)), cosB = clamp(-dot(w.b, kl) / (bb * E), -1.0, 1.0);
                Synch c = synchrotron(n, bb * gauss, the, NU * E, cosB);
                float2 ke = kappaWP(xm, rm, k4, epsilon3(lowered(w, w.u), kl, lowered(w, w.b)));
                float i1 = kc1.y * ke.x - kc1.x * ke.y, i2 = kc2.y * ke.x - kc2.x * ke.y, nrm = 1.0 / max(i1 * i1 + i2 * i2, 1e-30);
                float ds = part * dl * E * RG, tI = c.aI * ds, tQ = c.aQ * ds, tr = FARADAY * c.rV * ds, tq = FARADAY * c.rQ * ds;
                Through t;

                t.c2 = (i2 * i2 - i1 * i1) * nrm;
                t.s2 = -2.0 * i1 * i2 * nrm;
                t.plus = exp(-(tI + tQ));
                t.minus = exp(-(tI - tQ));
                t.cr = cos(tr);
                t.sr = sin(tr);
                t.cq = cos(tq);
                t.sq = sin(tq);

                // the stretch's own light: each of I ± Q its black body's share of what it is opaque to; its polarisation turned, and
                // washed out, by the gas in front of it within the stretch: ∫e^−(α+iρ)s ds against ∫e^−αs ds
                if (tI > 1e-12) {
                    float S = the / E * (ME_G * C_CGS * C_CGS / KB_CGS) * 1e-9, lost = tI > 1e-3 ? 1.0 - exp(-tI) : tI * (1.0 - 0.5 * tI);
                    float ep = tI + tQ > 1e-3 ? 1.0 - t.plus : (tI + tQ) * (1.0 - 0.5 * (tI + tQ)), em = tI - tQ > 1e-3 ? 1.0 - t.minus : (tI - tQ) * (1.0 - 0.5 * (tI - tQ));
                    float2 F = float2(1.0, 0.0);

                    if (abs(tr) > 1e-3) {
                        float e = exp(-tI), re = 1.0 - e * t.cr, im = e * t.sr, z = tI * tI + tr * tr;   // (1 − e^{−(τ − iρ)})/(τ − iρ)
                        F = float2(re * tI + im * tr, re * tr - im * tI) / z * (tI / lost);
                    }

                    float q = 0.5 * S * (ep - em);
                    float4 e = float4(0.5 * S * (ep + em), q * F.x, q * F.y, S * c.aV / c.aI * lost);

                    e.yz = float2(t.c2 * e.y - t.s2 * e.z, t.s2 * e.y + t.c2 * e.z);
                    I.x += dot(oI, e);
                    I.y += dot(oQ, e);
                    I.z += dot(oU, e);
                }

                oI = through(oI, t);
                oQ = through(oQ, t);
                oU = through(oU, t);
            }
        }

        x = xn;
        p = pn;
        g = gn;
    }

    Rec rec;

    for (int c = 0; c < RUNS; c++) rec.more[c] = 0;
    rec.spread = 0;
    for (int c = 0; c < 3; c++) rec.em[c] = half(clamp(I[c], -6e4, 6e4));
    rec.tr = half(0.0);
    rec.jet[0] = rec.jet[1] = rec.jet[2] = rec.pad = 0;
    recs[at] = rec;
    dirs[at] = float4(9.0, 0.0, 0.0, 0.0);
}
