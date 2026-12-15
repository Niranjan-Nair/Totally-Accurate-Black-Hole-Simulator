// ─────────────────────────── the gas's flow ───────────────────────────
// From the Rust renderer's hydro.frag: compressible gas dynamics of the disc, solved live. Vertically integrated Euler equations on
// a log-polar grid (φ across, r up), conservative finite volumes, MUSCL reconstruction with a minmod limiter, Rusanov fluxes, Heun
// (RK2) steps: two passes of this kernel a step.
//   state  U = (Σ, Σ v_r, Σ r v_φ): angular momentum is conserved exactly
//   gravity: the pseudo-Kerr force of Artemova, Björnsson & Novikov (1996), g(r) = 1 / (r^{2−β} (r − r₊)^β), β = r_isco / r₊ − 1,
//            which puts the horizon and the innermost stable orbit where they are, so gas orbits outside the ISCO and plunges inside
//   pressure: locally isothermal, c_s = (H/r) v_K (Shakura & Sunyaev 1973); α viscosity carries angular momentum out
//   stirring: the magnetorotational instability needs 3-D MHD; a small random acceleration that turns with the gas stands in for it.
//            The spiral shocks, shear, clumps and streams are the fluid's own response.
//   magnetic field (FIELD > 0): ideal MHD in the disc's plane, with resistivity. The field is kept as its vector potential A (B = ∇ × A ẑ,
//            the grid's fourth channel), so it has no divergence by construction, and field lines are A's contours. A is carried with the
//            gas (∂A/∂t + v·∇A = η∇²A: the field is frozen in, and the shear winds it into toroidal field); the field pushes back on the
//            gas with the Lorentz force J × B, J = −∇²A, which is its pressure and its tension, and its Maxwell stress −B_r B_φ carries
//            angular momentum out (what really drives accretion). A field in a plane can't keep itself going (Cowling's theorem):
//            the 3-D dynamo that does is stood in for by small loops of field, made where the stirring is, that turn with the gas.
// This sets where the disc is dense on the large scale; the clumps and eddies (bakeGas, eddy) are the turbulence below its cells.
// The fluid's gravity, g(r) = v_K²/r. Either a pseudo-Newtonian force with the right ISCO, 1/(r^{2−β}(r − r_h)^β) (after Paczyński &
// Wiita 1980), or (epi) the force whose orbits have Kerr's own ratio of radial epicyclic to orbital frequency, κ²/Ω² = 1 − 6/r +
// 8a r^{−3/2} − 3a²/r² (Okazaki, Kato & Fukue 1987): in a Newtonian disc κ²/Ω² = d ln(r³g)/d ln r, which integrates to
// g = e^{F(r)}/r², F = 6/r − (16/3) a r^{−3/2} + (3/2) a²/r². Same ISCO (where κ = 0), and exactly Kerr's shear, d ln Ω/d ln r, and
// its κ, the restoring force of the waves and eddies the inner disc grows; its orbits run fast near the hole (Ω e^{F/2}: 1.6× at the
// ISCO of a = 0, 2.5× at a = 0.9), where the other force's run 1.5× and 1.6× fast, with κ²/Ω² up to 5× Kerr's.
static inline float flowGrav(float r, constant Flow &h) {
    if (h.epi > 0.5) {
        float a = h.spin;
        return exp(6.0 / r - (16.0 / 3.0) * a * pow(r, -1.5) + 1.5 * a * a / (r * r)) / (r * r);
    }

    return 1.0 / (pow(r, 2.0 - h.beta) * pow(max(r - h.rh, 1e-4), h.beta));
}
static inline float flowRadius(float i, constant Flow &h) { return h.rmin * exp((i + 0.5) * h.dl); }
static float3 flowPrim(int2 c, int2 size, texture2d<float, access::read> U, constant Flow &h) {
    if (c.y >= size.y) {   // outer edge: a reservoir feeding the disc
        float r = flowRadius(float(c.y), h);
        return float3(pow(r / h.isco, -0.5), -0.003, sqrt(r * flowGrav(r, h) * (1.0 - 1.5 * h.cs * h.cs)));   // (in equilibrium: P ∝ r^−3/2 holds it up a little)
    }

    bool inner = c.y < 0;
    c = int2((c.x + size.x) % size.x, max(c.y, 0));

    float4 u = U.read(uint2(c));
    float r = flowRadius(float(c.y), h), sig = max(u.x, 1e-5);
    float3 w = float3(sig, u.y / sig, u.z / (sig * r));
    if (inner) w.y = min(w.y, 0.0);   // the hole only swallows
    return w;
}
static inline float3 minmod(float3 a, float3 b) { return 0.5 * (sign(a) + sign(b)) * min(abs(a), abs(b)); }
static inline float minmod1(float a, float b) { return 0.5 * (sign(a) + sign(b)) * min(abs(a), abs(b)); }

// the vector potential: round the orbit, and flat beyond the grid's edges (no field crosses them)
static inline float flowA(int2 c, int2 size, texture2d<float, access::read> U) {
    return U.read(uint2((c.x + size.x) % size.x, clamp(c.y, 0, size.y - 1))).w;
}

// ∂A along one direction, from the upwind side, with limited slopes (second order where A is smooth): v ∂A
static inline float upwind(float v, float m2, float m1, float a0, float p1, float p2) {
    float s0 = minmod1(a0 - m1, p1 - a0);
    return v > 0.0 ? (a0 + 0.5 * s0) - (m1 + 0.5 * minmod1(m1 - m2, a0 - m1)) : (p1 - 0.5 * minmod1(p1 - a0, p2 - p1)) - (a0 - 0.5 * s0);
}

// The field B = (B_r, B_φ) = ((1/r) ∂A/∂φ, −∂A/∂r) at a cell, and its current J = −∇²A (log-polar: ∇² = (∂²_{ln r} + ∂²_φ)/r²)
static float3 flowB(int2 c, int2 size, texture2d<float, access::read> U, constant Flow &h) {
    float r = flowRadius(float(c.y), h), dphi = 2.0 * M_PI_F / float(size.x), a0 = flowA(c, size, U);
    float ae = flowA(c + int2(1, 0), size, U), aw = flowA(c - int2(1, 0), size, U), an = flowA(c + int2(0, 1), size, U), as = flowA(c - int2(0, 1), size, U);

    return float3((ae - aw) / (2.0 * r * dphi), -(an - as) / (2.0 * r * h.dl), -((an + as - 2.0 * a0) / (h.dl * h.dl) + (ae + aw - 2.0 * a0) / (dphi * dphi)) / (r * r));
}

static float3 fluxR(float3 L, float3 R, float rf, float cs, float ca) {   // Rusanov flux of (Σ, Σv_r, Σ r v_φ) through a radial face at rf
    float3 fl = float3(L.x * L.y, L.x * L.y * L.y + L.x * cs * cs, rf * L.x * L.y * L.z);   // (ca: the Alfvén speed, for the fastest wave)
    float3 fr = float3(R.x * R.y, R.x * R.y * R.y + R.x * cs * cs, rf * R.x * R.y * R.z);
    float s = max(abs(L.y), abs(R.y)) + sqrt(cs * cs + ca * ca);
    float3 ul = float3(L.x, L.x * L.y, rf * L.x * L.z), ur = float3(R.x, R.x * R.y, rf * R.x * R.z);

    return 0.5 * (fl + fr) - 0.5 * s * (ur - ul);
}

static float3 fluxP(float3 L, float3 R, float r, float cs, float ca) {   // … and through an azimuthal face at r
    float3 fl = float3(L.x * L.z, L.x * L.y * L.z, r * (L.x * L.z * L.z + L.x * cs * cs));
    float3 fr = float3(R.x * R.z, R.x * R.y * R.z, r * (R.x * R.z * R.z + R.x * cs * cs));
    float s = max(abs(L.z), abs(R.z)) + sqrt(cs * cs + ca * ca);
    float3 ul = float3(L.x, L.x * L.y, r * L.x * L.z), ur = float3(R.x, R.x * R.y, r * R.x * R.z);

    return 0.5 * (fl + fr) - 0.5 * s * (ur - ul);
}

// The less diffusive solver (SOLVER 1): HLL for the mass and the normal momentum, with the tangential velocity carried upwind of
// the contact, by the sign of the mass flux: the isothermal HLLC (Toro 2009, ch. 10; it is what Mignone 2007's isothermal HLLD becomes
// without a field). Rusanov's single wave speed smears tangential jumps, the shear layers eddies are made of; this keeps them sharp.
static inline float3 mc(float3 a, float3 b) {   // monotonised-central limiter (van Leer 1977): steeper than minmod, still monotone
    float3 m = min(min(2.0 * abs(a), 2.0 * abs(b)), 0.5 * abs(a + b));
    return select(float3(0.0), sign(a) * m, a * b > 0.0);
}

static inline float2 hll(float sl, float ul, float sr, float ur, float c, float cs) {   // (Σ, Σu) flux; c: the fastest wave's speed
    float SL = min(ul, ur) - c, SR = max(ul, ur) + c;
    float2 FL = float2(sl * ul, sl * ul * ul + sl * cs * cs), FR = float2(sr * ur, sr * ur * ur + sr * cs * cs);
    if (SL >= 0.0) return FL;
    if (SR <= 0.0) return FR;
    return (SR * FL - SL * FR + SL * SR * (float2(sr, sr * ur) - float2(sl, sl * ul))) / (SR - SL);
}

static float3 hllcR(float3 L, float3 R, float rf, float cs, float ca) {   // (Σ, Σv_r, Σ r v_φ) through a radial face at rf
    float2 F = hll(L.x, L.y, R.x, R.y, sqrt(cs * cs + ca * ca), cs);
    return float3(F, rf * F.x * (F.x > 0.0 ? L.z : R.z));
}

// … through an azimuthal face at r, relative to the orbit vk that the shift carries (FARGO: vk is the mean orbit; 0 without it):
// the φ-momentum's flux there is that of the residual, F_Σu + vk F_Σ
static float3 hllcP(float3 L, float3 R, float r, float cs, float ca, float vk) {
    float2 F = hll(L.x, L.z - vk, R.x, R.z - vk, sqrt(cs * cs + ca * ca), cs);
    return float3(F.x, F.x * (F.x > 0.0 ? L.y : R.y), r * (F.y + vk * F.x));
}

kernel void stepFlow(constant Flow &h [[buffer(0)]], texture2d<float, access::read> U [[texture(0)]], texture2d<float, access::read> base [[texture(1)]],
                     texture2d<float> noise [[texture(2)]], texture2d<float, access::write> out [[texture(3)]], uint2 id0 [[thread_position_in_grid]]) {
    uint2 id = id0 + uint2(0, h.row0);
    int2 size = int2(U.get_width(), U.get_height()), c = int2(id);
    if (c.x >= size.x || c.y >= size.y) return;
    float dphi = 2.0 * M_PI_F / float(size.x), r = flowRadius(float(c.y), h), rp = r * exp(0.5 * h.dl), rm = r * exp(-0.5 * h.dl);
    float3 w0 = flowPrim(c, size, U, h);
    float3 r1 = flowPrim(c + int2(0, 1), size, U, h), r2 = flowPrim(c + int2(0, 2), size, U, h);
    float3 l1 = flowPrim(c - int2(0, 1), size, U, h), l2 = flowPrim(c - int2(0, 2), size, U, h);
    float3 e1 = flowPrim(c + int2(1, 0), size, U, h), e2 = flowPrim(c + int2(2, 0), size, U, h);
    float3 q1 = flowPrim(c - int2(1, 0), size, U, h), q2 = flowPrim(c - int2(2, 0), size, U, h);

    // limited slopes, then the states either side of each of the four faces
    bool hi = h.solver > 0.5;
    float3 s0r = hi ? mc(w0 - l1, r1 - w0) : minmod(w0 - l1, r1 - w0), s1r = hi ? mc(r1 - w0, r2 - r1) : minmod(r1 - w0, r2 - r1), sm1r = hi ? mc(l1 - l2, w0 - l1) : minmod(l1 - l2, w0 - l1);
    float3 s0p = hi ? mc(w0 - q1, e1 - w0) : minmod(w0 - q1, e1 - w0), s1p = hi ? mc(e1 - w0, e2 - e1) : minmod(e1 - w0, e2 - e1), sm1p = hi ? mc(q1 - q2, w0 - q1) : minmod(q1 - q2, w0 - q1);
    float vkp = sqrt(rp * flowGrav(rp, h)), vkm = sqrt(rm * flowGrav(rm, h)), vk = sqrt(r * flowGrav(r, h)), cs = h.cs * vk;

    // the field here, and how much it may push: where the gas is so thin that the Alfvén speed would pass 0.1 c (in the plunge's
    // near-vacuum), the field's push is scaled down to that, as GRMHD codes floor the density where the field dominates
    float3 bj = h.field != 0.0 ? flowB(c, size, U, h) : 0.0;   // (field < 0: a field, but no dynamo, for the winding test)
    float b2 = bj.x * bj.x + bj.y * bj.y, cap = min(1.0, 0.01 * w0.x / max(b2, 1e-30)), ca = sqrt(cap * b2 / w0.x);
    float3 Fp = hi ? hllcR(w0 + 0.5 * s0r, r1 - 0.5 * s1r, rp, h.cs * vkp, ca) : fluxR(w0 + 0.5 * s0r, r1 - 0.5 * s1r, rp, h.cs * vkp, ca);
    float3 Fm = hi ? hllcR(l1 + 0.5 * sm1r, w0 - 0.5 * s0r, rm, h.cs * vkm, ca) : fluxR(l1 + 0.5 * sm1r, w0 - 0.5 * s0r, rm, h.cs * vkm, ca);
    float vo = h.fargo > 0.5 ? vk : 0.0;   // the orbit the shift carries

    // α viscosity: the r–φ shear stress carries angular momentum out through each radial face, −ν Σ r² dΩ/dr per unit length,
    // ν = α c_s² / Ω (KerrPhysics Viscosity.faceFlux, tested on a spreading ring)
    float rr = r * exp(h.dl), rl = r * exp(-h.dl), csp = h.cs * vkp, csm = h.cs * vkm;

    Fp.z -= h.alpha * csp * csp / (vkp / rp) * 0.5 * (w0.x + r1.x) * rp * rp * (r1.z / rr - w0.z / r) / (rr - r);
    Fm.z -= h.alpha * csm * csm / (vkm / rm) * 0.5 * (l1.x + w0.x) * rm * rm * (w0.z / r - l1.z / rl) / (r - rl);

    float3 Gp = hi ? hllcP(w0 + 0.5 * s0p, e1 - 0.5 * s1p, r, cs, ca, vo) : fluxP(w0 + 0.5 * s0p, e1 - 0.5 * s1p, r, cs, ca);
    float3 Gm = hi ? hllcP(q1 + 0.5 * sm1p, w0 - 0.5 * s0p, r, cs, ca, vo) : fluxP(q1 + 0.5 * sm1p, w0 - 0.5 * s0p, r, cs, ca);
    float3 dU = -(rp * Fp - rm * Fm) / (r * r * h.dl) - (Gp - Gm) / (r * dphi);
    float sig = w0.x;

    dU.y += sig * (w0.z * w0.z + cs * cs) / r - sig * flowGrav(r, h);   // geometric and gravitational sources

    // stirring: a random acceleration frozen into rings that turn at the orbital rate and slowly re-randomise, about one
    // sound-crossing per orbit in strength
    constexpr sampler smp(filter::linear, mip_filter::linear, address::repeat);

    float om = vk / r, lr = log(r / h.rmin), band = floor(lr / 0.14), rb = h.rmin * exp((band + 0.5) * 0.14), omb = sqrt(flowGrav(rb, h) / rb);
    float phi = (float(c.x) + 0.5) * dphi;
    float2 uv = float2((phi - omb * h.time) / (2.0 * M_PI_F) * 5.0 + band * 0.37, lr * 3.0 + h.time * om * 0.01);
    float2 kick = noise.sample(smp, uv).rg + noise.sample(smp, uv * 3.1 + 0.5).gr - 1.0, acc = h.force * cs * om * kick;

    dU.y += sig * acc.x;
    dU.z += sig * acc.y * r;

    float dA = 0.0;

    if (h.field != 0.0) {
        // Lorentz force J ẑ × B = (−J B_φ, J B_r): on the radial momentum, and as a torque on the angular momentum
        dU.y -= cap * bj.z * bj.y;
        dU.z += cap * bj.z * bj.x * r;

        // induction: carried with the gas, from upwind
        float a0 = flowA(c, size, U);
        float dAdphi = upwind(w0.z - vo, flowA(c - int2(2, 0), size, U), flowA(c - int2(1, 0), size, U), a0, flowA(c + int2(1, 0), size, U), flowA(c + int2(2, 0), size, U)) / dphi;
        float dAdl = upwind(w0.y, flowA(c - int2(0, 2), size, U), flowA(c - int2(0, 1), size, U), a0, flowA(c + int2(0, 1), size, U), flowA(c + int2(0, 2), size, U)) / h.dl;

        // resistivity η = η_α c_s²/Ω (a magnetic Prandtl number α/η_α): lets field lines reconnect, which the winding needs to end
        dA = -(w0.y * dAdl + (w0.z - vo) * dAdphi) / r - h.eta * cs * cs / om * bj.z;

        // the dynamo: small loops of field, a scale height or so across, made as the stirring is and turning with the gas, as strong as
        // gives β ≈ 2Σc_s²/B² of order 10–100 where FIELD is 1 (what 3-D simulations of the MRI settle to)
        float2 lv = noise.sample(smp, uv * 2.3 + float2(0.21, 0.67)).rg - 0.5;
        float s0 = pow(r / h.isco, -0.5), bt = sqrt(2.0 * s0 * cs * cs / 30.0);

        dA += max(h.field, 0.0) * bt * (h.cs * r) * om * 2.0 * (lv.x + 0.5 * lv.y);
    }

    float4 un = U.read(id) + h.dt * float4(dU, dA);
    if (h.stage == 1) un = 0.5 * base.read(id) + 0.5 * un;

    // the outermost rings relax to the reservoir, so waves leave instead of reflecting
    float edge = smoothstep(float(size.y) * 0.93, float(size.y), float(c.y) + 0.5);

    // (the equilibrium orbit, as the seed's: a faster one would leave a shear layer to roll up)
    float3 res = float3(pow(r / h.isco, -0.5), 0.0, 0.0);

    res.yz = float2(-0.003 * res.x, res.x * r * vk * sqrt(1.0 - 1.5 * h.cs * h.cs));

    // (the field leaves too)
    un.xyz = mix(un.xyz, res, edge * min(1.0, h.dt * om * 4.0));
    un.w *= 1.0 - edge * min(1.0, h.dt * om * 4.0);
    un.x = max(un.x, 1e-4);   // floors keep the scheme alive in the near-vacuum of the plunge

    float vr = clamp(un.y / un.x, -0.95, 0.95), vp = clamp(un.z / (un.x * r), -0.2, 0.98);
    out.write(float4(un.x, un.x * vr, un.x * r * vp, h.field != 0.0 ? un.w : 0.0), id);
}

// The same step, from a tile of cells in threadgroup memory (the same arithmetic, so the same result, faster)
kernel void stepFlowT(constant Flow &h [[buffer(0)]], texture2d<float, access::read> U [[texture(0)]], texture2d<float, access::read> base [[texture(1)]],
                     texture2d<float> noise [[texture(2)]], texture2d<float, access::write> out [[texture(3)]], constant float4 *rowT [[buffer(1)]], uint2 id0 [[thread_position_in_grid]],
                      uint2 lid [[thread_position_in_threadgroup]], uint2 gid0 [[threadgroup_position_in_grid]]) {
    uint2 id = id0 + uint2(0, h.row0), gid = gid0 + uint2(0, h.row0 / 8);
    int2 size = int2(U.get_width(), U.get_height()), c = int2(id);

    // the block's cells and two more each side, read (and made primitive, with the edges' rules) once, into threadgroup memory:
    // each cell's step reads 9 of them, and its field 9 more (threadgroups of 16 × 8, which W and H must be multiples of)
    threadgroup float4 tile[12][20];

    for (uint k = lid.y * 16 + lid.x; k < 240; k += 128) {
        int2 g = int2(int(gid.x) * 16 - 2 + int(k % 20), int(gid.y) * 8 - 2 + int(k / 20));
        float3 p;   // (flowPrim, with the ring's radius and the reservoir from the table)

        if (g.y >= size.y) p = float3(rowT[(g.y + 2) * 3 + 1].w, -0.003, rowT[(g.y + 2) * 3 + 2].x);
        else {
            int y = max(g.y, 0);
            float4 u = U.read(uint2((g.x + size.x) % size.x, y));
            float sg = max(u.x, 1e-5);

            p = float3(sg, u.y / sg, u.z / (sg * rowT[(y + 2) * 3].x));
            if (g.y < 0) p.y = min(p.y, 0.0);
        }

        tile[k / 20][k % 20] = float4(p, flowA(g, size, U));
    }

    threadgroup_barrier(mem_flags::mem_threadgroup);
    auto T = [&](int dx, int dy) { return tile[int(lid.y) + 2 + dy][int(lid.x) + 2 + dx]; };

    float4 RA = rowT[(c.y + 2) * 3], RB = rowT[(c.y + 2) * 3 + 1], RC = rowT[(c.y + 2) * 3 + 2];   // the ring's constants (FlowGrid.rowTable)
    float eh = exp(0.5 * h.dl), dphi = 2.0 * M_PI_F / float(size.x), r = RA.x, rp = r * eh, rm = r / eh;
    float3 w0 = T(0, 0).xyz;
    float3 r1 = T(0, 1).xyz, r2 = T(0, 2).xyz;
    float3 l1 = T(-0, -1).xyz, l2 = T(-0, -2).xyz;
    float3 e1 = T(1, 0).xyz, e2 = T(2, 0).xyz;
    float3 q1 = T(-1, -0).xyz, q2 = T(-2, -0).xyz;

    // limited slopes, then the states either side of each of the four faces
    bool hi = h.solver > 0.5;
    float3 s0r = hi ? mc(w0 - l1, r1 - w0) : minmod(w0 - l1, r1 - w0), s1r = hi ? mc(r1 - w0, r2 - r1) : minmod(r1 - w0, r2 - r1), sm1r = hi ? mc(l1 - l2, w0 - l1) : minmod(l1 - l2, w0 - l1);
    float3 s0p = hi ? mc(w0 - q1, e1 - w0) : minmod(w0 - q1, e1 - w0), s1p = hi ? mc(e1 - w0, e2 - e1) : minmod(e1 - w0, e2 - e1), sm1p = hi ? mc(q1 - q2, w0 - q1) : minmod(q1 - q2, w0 - q1);
    float vkp = RA.z, vkm = RA.w, vk = RA.y, cs = h.cs * vk;

    // the field here, and how much it may push: where the gas is so thin that the Alfvén speed would pass 0.1 c (in the plunge's
    // near-vacuum), the field's push is scaled down to that, as GRMHD codes floor the density where the field dominates
    float3 bj = 0.0;

    if (h.field != 0.0) {   // (as flowB, from the tile)
        float a0 = T(0, 0).w, ae = T(1, 0).w, aw = T(-1, 0).w, an = T(0, 1).w, as = T(0, -1).w;
        bj = float3((ae - aw) / (2.0 * r * dphi), -(an - as) / (2.0 * r * h.dl), -((an + as - 2.0 * a0) / (h.dl * h.dl) + (ae + aw - 2.0 * a0) / (dphi * dphi)) / (r * r));
    }   // (field < 0: a field, but no dynamo, for the winding test)

    float b2 = bj.x * bj.x + bj.y * bj.y, cap = min(1.0, 0.01 * w0.x / max(b2, 1e-30)), ca = sqrt(cap * b2 / w0.x);
    float3 Fp = hi ? hllcR(w0 + 0.5 * s0r, r1 - 0.5 * s1r, rp, h.cs * vkp, ca) : fluxR(w0 + 0.5 * s0r, r1 - 0.5 * s1r, rp, h.cs * vkp, ca);
    float3 Fm = hi ? hllcR(l1 + 0.5 * sm1r, w0 - 0.5 * s0r, rm, h.cs * vkm, ca) : fluxR(l1 + 0.5 * sm1r, w0 - 0.5 * s0r, rm, h.cs * vkm, ca);
    float vo = h.fargo > 0.5 ? vk : 0.0;   // the orbit the shift carries

    // α viscosity: the r–φ shear stress carries angular momentum out through each radial face, −ν Σ r² dΩ/dr per unit length,
    // ν = α c_s² / Ω (KerrPhysics Viscosity.faceFlux, tested on a spreading ring)
    float rr = r * eh * eh, rl = r / (eh * eh), csp = h.cs * vkp, csm = h.cs * vkm;

    Fp.z -= h.alpha * csp * csp / (vkp / rp) * 0.5 * (w0.x + r1.x) * rp * rp * (r1.z / rr - w0.z / r) / (rr - r);
    Fm.z -= h.alpha * csm * csm / (vkm / rm) * 0.5 * (l1.x + w0.x) * rm * rm * (w0.z / r - l1.z / rl) / (r - rl);

    float3 Gp = hi ? hllcP(w0 + 0.5 * s0p, e1 - 0.5 * s1p, r, cs, ca, vo) : fluxP(w0 + 0.5 * s0p, e1 - 0.5 * s1p, r, cs, ca);
    float3 Gm = hi ? hllcP(q1 + 0.5 * sm1p, w0 - 0.5 * s0p, r, cs, ca, vo) : fluxP(q1 + 0.5 * sm1p, w0 - 0.5 * s0p, r, cs, ca);
    float3 dU = -(rp * Fp - rm * Fm) / (r * r * h.dl) - (Gp - Gm) / (r * dphi);
    float sig = w0.x;

    dU.y += sig * (w0.z * w0.z + cs * cs) / r - sig * vk * vk / r;   // geometric and gravitational sources

    // stirring: a random acceleration frozen into rings that turn at the orbital rate and slowly re-randomise, about one
    // sound-crossing per orbit in strength
    constexpr sampler smp(filter::linear, mip_filter::linear, address::repeat);

    float om = vk / r, lr = RB.x, band = RB.z, omb = RB.y;
    float phi = (float(c.x) + 0.5) * dphi;
    float2 uv = float2((phi - omb * h.time) / (2.0 * M_PI_F) * 5.0 + band * 0.37, lr * 3.0 + h.time * om * 0.01);
    float2 kick = noise.sample(smp, uv).rg + noise.sample(smp, uv * 3.1 + 0.5).gr - 1.0, acc = h.force * cs * om * kick;

    dU.y += sig * acc.x;
    dU.z += sig * acc.y * r;

    float dA = 0.0;

    if (h.field != 0.0) {
        // Lorentz force J ẑ × B = (−J B_φ, J B_r): on the radial momentum, and as a torque on the angular momentum
        dU.y -= cap * bj.z * bj.y;
        dU.z += cap * bj.z * bj.x * r;

        // induction: carried with the gas, from upwind
        float a0 = T(0, 0).w;
        float dAdphi = upwind(w0.z - vo, T(-2, -0).w, T(-1, -0).w, a0, T(1, 0).w, T(2, 0).w) / dphi;
        float dAdl = upwind(w0.y, T(-0, -2).w, T(-0, -1).w, a0, T(0, 1).w, T(0, 2).w) / h.dl;

        // resistivity η = η_α c_s²/Ω (a magnetic Prandtl number α/η_α): lets field lines reconnect, which the winding needs to end
        dA = -(w0.y * dAdl + (w0.z - vo) * dAdphi) / r - h.eta * cs * cs / om * bj.z;

        // the dynamo: small loops of field, a scale height or so across, made as the stirring is and turning with the gas, as strong as
        // gives β ≈ 2Σc_s²/B² of order 10–100 where FIELD is 1 (what 3-D simulations of the MRI settle to)
        float2 lv = noise.sample(smp, uv * 2.3 + float2(0.21, 0.67)).rg - 0.5;
        float s0 = RB.w, bt = sqrt(2.0 * s0 * cs * cs / 30.0);

        dA += max(h.field, 0.0) * bt * (h.cs * r) * om * 2.0 * (lv.x + 0.5 * lv.y);
    }
    if (c.x >= size.x || c.y >= size.y) return;
    float4 un = U.read(id) + h.dt * float4(dU, dA);
    if (h.stage == 1) un = 0.5 * base.read(id) + 0.5 * un;

    // the outermost rings relax to the reservoir, so waves leave instead of reflecting
    float edge = smoothstep(float(size.y) * 0.93, float(size.y), float(c.y) + 0.5);

    // (the equilibrium orbit, as the seed's: a faster one would leave a shear layer to roll up)
    float3 res = float3(RB.w, 0.0, 0.0);

    res.yz = float2(-0.003 * res.x, res.x * r * RC.x);

    // (the field leaves too)
    un.xyz = mix(un.xyz, res, edge * min(1.0, h.dt * om * 4.0));
    un.w *= 1.0 - edge * min(1.0, h.dt * om * 4.0);
    un.x = max(un.x, 1e-4);   // floors keep the scheme alive in the near-vacuum of the plunge

    float vr = clamp(un.y / un.x, -0.95, 0.95), vp = clamp(un.z / (un.x * r), -0.2, 0.98);
    out.write(float4(un.x, un.x * vr, un.x * r * vp, h.field != 0.0 ? un.w : 0.0), id);
}

// FARGO (Masset 2000): each ring moved round by its orbit vk dt, exactly: a whole number of cells, then the rest as a conservative
// shift with limited slopes (second order). With that out of the solver, it sees only the flow relative to the orbit, a few per cent
// of it, so a vortex drifting with the gas is no longer smeared out by being carried across hundreds of cells an orbit.

// FARGO (Masset 2000): each ring moved round by its orbit vk dt, exactly: a whole number of cells, then the rest as a conservative
// shift with limited slopes (second order). With that out of the solver, it sees only the flow relative to the orbit, a few per cent
// of it, so a vortex drifting with the gas is no longer smeared out by being carried across hundreds of cells an orbit.
kernel void shiftFlow(constant Flow &h [[buffer(0)]], texture2d<float, access::read> U [[texture(0)]], texture2d<float, access::write> out [[texture(3)]],
                      uint2 id0 [[thread_position_in_grid]]) {
    uint2 id = id0 + uint2(0, h.row0);
    int W = int(U.get_width()), Hh = int(U.get_height());
    if (int(id.x) >= W || int(id.y) >= Hh) return;
    float r = flowRadius(float(id.y), h), dphi = 2.0 * M_PI_F / float(W), s = sqrt(r * flowGrav(r, h)) * h.dt / (r * dphi);
    float n = floor(s), f = s - n;
    int j0 = int(id.x) - int(n);

    auto q = [&](int k) { return U.read(uint2((k % W + W) % W, id.y)); };
    auto lim = [&](float4 a, float4 b) {
        float4 m = min(min(2.0 * abs(a), 2.0 * abs(b)), 0.5 * abs(a + b));
        return select(float4(0.0), sign(a) * m, a * b > 0.0);
    };

    float4 qm2 = q(j0 - 2), qm1 = q(j0 - 1), q0 = q(j0), qp1 = q(j0 + 1);
    float4 flux0 = f * (q0 + 0.5 * (1.0 - f) * lim(q0 - qm1, qp1 - q0)), fluxm = f * (qm1 + 0.5 * (1.0 - f) * lim(qm1 - qm2, q0 - qm1));

    out.write(q0 - flux0 + fluxm, id);
}

// Each ring's mean surface density, round the orbit (for bakeGas)
// … and its field's mean strength (after them, in the same buffer)
// The fastest signal across a cell, per ring, in 1/M: (|v_r| + c)/Δr + (|v_φ − v_o| + c)/(r Δφ), c the sound and Alfvén speeds,
// v_o the orbit the shift carries (FARGO). The next steps' length is set from it (the CFL condition), not from a bound for the worst case.
kernel void flowRate(constant Flow &h [[buffer(0)]], texture2d<float, access::read> U [[texture(0)]], device float *out [[buffer(1)]], uint j [[thread_position_in_grid]]) {
    int W = int(U.get_width()), H = int(U.get_height());
    if (int(j) >= H) return;
    int2 size = int2(W, H);
    float r = flowRadius(float(j), h), dphi = 2.0 * M_PI_F / float(W), vk = sqrt(r * flowGrav(r, h)), cs = h.cs * vk, vo = h.fargo > 0.5 ? vk : 0.0, m = 0.0;

    for (int i = 0; i < W; i++) {
        float3 w = flowPrim(int2(i, int(j)), size, U, h);
        float ca = 0.0;

        if (h.field != 0.0) {
            float3 bj = flowB(int2(i, int(j)), size, U, h);
            float b2 = bj.x * bj.x + bj.y * bj.y;

            ca = sqrt(min(1.0, 0.01 * w.x / max(b2, 1e-30)) * b2 / w.x);
        }

        m = max(m, (abs(w.y) + cs + ca) / (r * h.dl) + (abs(w.z - vo) + cs + ca) / (r * dphi));
    }

    out[j] = m;
}

kernel void flowMeans(texture2d<float, access::read> U [[texture(0)]], device float *out [[buffer(0)]], constant Flow &h [[buffer(1)]], uint j [[thread_position_in_grid]]) {
    uint W = U.get_width(), H = U.get_height();
    if (j >= H) return;
    float m = 0.0, b = 0.0, f = 0.0, s = 0.0, o = 0.0;

    for (uint i = 0; i < W; i++) {
        m += U.read(uint2(i, j)).x;
        b += length(flowB(int2(i, j), int2(W, H), U, h).xy);

        // Σ v_r; Σ, Σ v_φ (as the cells hold them)
        float3 w = flowPrim(int2(i, j), int2(W, H), U, h);

        f += w.x * w.y;
        s += w.x;
        o += w.x * w.z;
    }

    // Ṁ inwards
    out[j] = m / float(W);
    out[H + j] = b / float(W);
    out[2 * H + j] = -2.0 * M_PI_F * flowRadius(float(j) + 0.5, h) * f / float(W);

    // the ring's mean motion (by mass): v_r, v_φ
    out[3 * H + j] = f / max(s, 1e-20);
    out[4 * H + j] = o / max(s, 1e-20);
}

// The field at a point of the disc (φ in the grid's frame), from the vector potential: (B_r, B_φ) and that ring's mean |B|; zero off the grid
static float3 fieldAt(float phi, float r, texture2d<float> flow, constant Flow &fl, device const float *rowMean) {
    int H = int(flow.get_height());
    float v = log(r / fl.rmin) / (fl.dl * float(H));
    if (v < 0.01 || v > 0.93) return 0.0;   // (the outermost rings are where the field is let out)
    constexpr sampler fs(filter::linear, s_address::repeat, t_address::clamp_to_edge);

    float2 uv = float2(phi / (2.0 * M_PI_F), v), e = 1.0 / float2(flow.get_width(), H);
    float dAdphi = (flow.sample(fs, uv + float2(e.x, 0)).w - flow.sample(fs, uv - float2(e.x, 0)).w) / (2.0 * e.x * 2.0 * M_PI_F);
    float dAdl = (flow.sample(fs, uv + float2(0, e.y)).w - flow.sample(fs, uv - float2(0, e.y)).w) / (2.0 * e.y * fl.dl * float(H));
    float y = v * float(H) - 0.5;
    int j = clamp(int(floor(y)), 0, H - 2);

    return float3(dAdphi / r, -dAdl / r, mix(rowMean[H + j], rowMean[H + j + 1], saturate(y - float(j))));
}

