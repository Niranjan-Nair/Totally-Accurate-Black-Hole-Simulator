// ─────────────────────────── the hot flow ───────────────────────────
// (HOT = 1) Instead of the thin disc: a hot, thick, two-temperature flow seen at a radio frequency NU, as the Event Horizon Telescope
// sees M87* and Sgr A*: thermal synchrotron from an analytic model (KerrPhysics Synchrotron carries the same), a jet sheath, an orbiting
// hotspot, and the light's linear polarisation, carried to the camera by the Walker–Penrose constant. From the Rust renderer's
// trace.frag, rewritten for this chart (ingoing Kerr–Schild, t forwards) and for a charged hole:
//   BL → chart: dt = dt_BL + (2r − Q²)/Δ dr, dφ = dφ_BL + a/Δ dr, x + iy = (r + ia) e^{iφ} sin θ, z = r cos θ;
//   so ∂_r is K (Metric's), ∂_φ is (−y, x, 0), ∂_θ is (x cot θ, y cot θ, −r sin θ).
constant float E_ESU = 4.8032047e-10, C_CGS = 2.99792458e10, ME_G = 9.1093837e-28, MP_ME = 1836.15267, KB_CGS = 1.380649e-16;
static float besselK2(float x) {   // K₂ = K₀ + 2K₁/x (Abramowitz & Stegun 9.8.1–9.8.8), as Synchrotron.k2
    float k0, k1;
    if (x <= 2.0) {
        float t = (x / 3.75) * (x / 3.75);
        float i0 = 1.0 + t * (3.5156229 + t * (3.0899424 + t * (1.2067492 + t * (0.2659732 + t * (0.0360768 + t * 0.0045813)))));
        float i1 = x * (0.5 + t * (0.87890594 + t * (0.51498869 + t * (0.15084934 + t * (0.02658733 + t * (0.00301532 + t * 0.00032411))))));
        float y = x * x / 4.0;
        k0 = -log(x / 2.0) * i0 + (-0.57721566 + y * (0.42278420 + y * (0.23069756 + y * (0.03488590 + y * (0.00262698 + y * (0.00010750 + y * 0.0000074))))));
        k1 = log(x / 2.0) * i1 + (1.0 / x) * (1.0 + y * (0.15443144 + y * (-0.67278579 + y * (-0.18156897 + y * (-0.01919402 + y * (-0.00110404 + y * (-0.00004686)))))));
    } else {
        float y = 2.0 / x, e = exp(-x) / sqrt(x);
        k0 = e * (1.25331414 + y * (-0.07832358 + y * (0.02189568 + y * (-0.01062446 + y * (0.00587872 + y * (-0.00251540 + y * 0.00053208))))));
        k1 = e * (1.25331414 + y * (0.23498619 + y * (-0.03655620 + y * (0.01504268 + y * (-0.00780353 + y * (0.00325614 + y * (-0.00068245)))))));
    }
    return k0 + 2.0 * k1 / x;
}
// Absorption coefficient (cm⁻¹) of thermal synchrotron at fluid-frame frequency nu, angle-averaged (Mahadevan, Narayan & Yi 1996),
// by Kirchhoff's law in the Rayleigh–Jeans limit: α = j c² / (2 ν² k T_e) = n e² M / (2√3 c ν Θ m_e K₂(1/Θ))
static float synchAlpha(float n, float B, float th, float nu) {
    if (th < 0.08 || n <= 0.0 || B <= 0.0) return 0.0;
    float nuc = E_ESU * B / (2.0 * M_PI_F * ME_G * C_CGS), x = 2.0 * nu / (3.0 * nuc * th * th);
    if (x > 1.0e4) return 0.0;   // (by then exp(−1.89 x^⅓) < 10⁻¹⁷: nothing, and the Bessel function costs)
    float m = 4.0505 * pow(x, -1.0 / 6.0) * (1.0 + 0.40 * pow(x, -0.25) + 0.5316 * rsqrt(x)) * exp(-1.8899 * pow(x, 1.0 / 3.0));
    return n * (E_ESU * E_ESU) * m / (3.46410162 * C_CGS * nu * th * ME_G * besselK2(1.0 / th));
}
// A chart vector from Boyer–Lindquist components (t, r, θ, φ) at x (r its radius)
static float4 fromBL(float3 x, float4 b, float r) {
    float d = r * r + A * A, D = max(r * r - 2.0 * r + A * A + Q2, 1e-6), ct = clamp(x.z / r, -1.0, 1.0), st = max(sqrt(1.0 - ct * ct), 1e-6);
    float3 K = float3((r * x.x + A * x.y) / d, (r * x.y - A * x.x) / d, ct), ephi = float3(-x.y, x.x, 0.0), eth = float3(x.x * ct / st, x.y * ct / st, -r * st);
    float vphi = b.w + A / D * b.y;
    return float4(b.x + (2.0 * r - Q2) / D * b.y, b.y * K + b.z * eth + vphi * ephi);
}
// … and back (th: the polar angle)
static float4 toBL(float3 x, float4 v, float r, thread float &th) {
    float rho2 = dot(x, x), ct = clamp(x.z / r, -1.0, 1.0), st = max(sqrt(1.0 - ct * ct), 1e-6); th = acos(ct);
    float vr = (r * r * dot(x, v.yzw) + A * A * x.z * v.w) / (r * (2.0 * r * r - rho2 + A * A));
    float vth = (ct * vr - v.w) / (r * st);
    // x + iy = (r + iA) sin θ e^{iφ}: what is left of (v_x + i v_y) after the r and θ parts, over i(r + iA) sin θ e^{iφ}, is v^φ
    float2 rest = v.yz - vr * float2(x.x, x.y) * (r / (r * r + A * A)) - vr * float2(A * x.y, -A * x.x) / (r * r + A * A) - vth * float2(x.x, x.y) * ct / st;
    float vphi = dot(rest, float2(-x.y, x.x)) / max(dot(x.xy, x.xy), 1e-9);
    float D = max(r * r - 2.0 * r + A * A + Q2, 1e-6);
    return float4(v.x - (2.0 * r - Q2) / D * vr, vr, vth, vphi - A / D * vr);
}
static float4 lowerChart(float3 x, float4 v, float r) {   // with g = η + f l⊗l, l = (1, K)
    float d = r * r + A * A, f = (2.0 * r - Q2) * r * r / (r * r * r * r + A * A * x.z * x.z);
    float3 K = float3((r * x.x + A * x.y) / d, (r * x.y - A * x.x) / d, x.z / r);
    float s = f * (v.x + dot(K, v.yzw));
    return float4(-v.x + s, v.yzw + s * K);
}
// Walker–Penrose constant of chart vectors k and f at x: κ = (A − iB)(r − i a cos θ), the same for a charged hole (neutral photons)
static float2 kappaWP(float3 x, float r, float4 k, float4 f) {
    float th; float4 kb = toBL(x, k, r, th), fb = toBL(x, f, r, th);
    float s = sin(th), c = cos(th);
    float Ak = (kb.x * fb.y - kb.y * fb.x) + A * s * s * (kb.y * fb.w - kb.w * fb.y);
    float Bk = ((r * r + A * A) * (kb.w * fb.z - kb.z * fb.w) - A * (kb.x * fb.z - kb.z * fb.x)) * s;
    return float2(Ak * r - Bk * A * c, -Ak * A * c - Bk * r);
}
static inline float det3(float3 a, float3 b, float3 c) { return dot(a, cross(b, c)); }
// ε^{μνρσ} u_ν k_ρ b_σ (√−g = 1 in Kerr–Schild): the synchrotron E-vector, ⊥ k and b in the gas's frame
static float4 epsilon3(float4 u, float4 k, float4 b) {
    return float4(-det3(u.yzw, k.yzw, b.yzw), det3(u.xzw, k.xzw, b.xzw), -det3(u.xyw, k.xyw, b.xyw), det3(u.xyz, k.xyz, b.xyz));
}
// u^t of a flow with dr/dt = vr, dφ/dt = om at (r, cos θ), Boyer–Lindquist; 0 if that isn't timelike
static float hotUt(float r, float ct, float vr, float om) {
    float a2 = A * A, s2 = 1.0 - ct * ct, sig = r * r + a2 * ct * ct, D = r * r - 2.0 * r + a2 + Q2, m = 2.0 * r - Q2;
    float gtt = -(1.0 - m / sig), gtp = -A * m * s2 / sig, gpp = (r * r + a2 + a2 * m * s2 / sig) * s2, grr = sig / D;
    float nn = -(gtt + 2.0 * gtp * om + gpp * om * om + grr * vr * vr);
    return nn > 1e-4 ? rsqrt(nn) : 0.0;
}
// photon energy in the frame of a flow with BL velocity (ut, ur, 0, uphi), for the ray (p, pt): what the camera sees is g = 1/that
static inline float flowEnergy(float3 x, float3 p, float pt, float r, float ut, float ur, float uphi) {
    float4 u = fromBL(x, float4(ut, ur, 0.0, uphi), r);
    return abs(pt * u.x + dot(p, u.yzw));
}
// The jets' flow (KerrPhysics Jet): inside the paraboloid of field lines on the horizon, running out along them with Lorentz factor
// Ω_F R up to GMAX. Returns its 4-velocity (chart, unit timelike) and (Γ, wall radius, weight: how far inside the jet and its
// radiating stretch the point is); weight 0 outside.
static inline float jetWall(float z) { return 1.6 * RH * sqrt(1.0 + z / RH); }
static float4 jetFlow(float3 x, float r, thread float3 &info) {
    float z = abs(x.z), Rc = length(x.xy), Rw = jetWall(z);
    float w = smoothstep(1.1 * Rw, 0.9 * Rw, Rc) * smoothstep(0.5 * JZ0, JZ0, z) * smoothstep(JZ1, 0.8 * JZ1, z);
    info = float3(1.0, Rw, 0.0);
    if (w <= 0.0) return float4(1, 0, 0, 0);
    float G = min(sqrt(1.0 + OMF * OMF * Rc * Rc), GMAX), beta = sqrt(max(1.0 - 1.0 / (G * G), 0.0));
    float2 out = Rc > 1e-4 ? x.xy / Rc : float2(0.0);
    float3 along = normalize(float3(out * (Rc / (2.0 * (z + RH))), sign(x.z)));   // (the paraboloid R² ∝ z + r₊ through here)
    float4 u = float4(G, G * beta * along);
    float nn = -dot(lowerChart(x, u, r), u);   // (made a unit timelike vector in this metric)
    if (nn <= 1e-6) return float4(1, 0, 0, 0);
    info = float3(G, Rw, w);
    return u * rsqrt(nn);
}

struct HotOut { float alpha, tb; float2 qu; float rv; };
static inline float2 turn(float2 q, float a) { return float2(cos(a) * q.x - sin(a) * q.y, sin(a) * q.x + cos(a) * q.y); }   // rv: Faraday rotation of (Q, U), radians per λ   // dτ/dλ; source as brightness temperature at the camera, 10⁹ K; (Q, U)/I
// Faraday rotation of (Q, U) per λ by thermal electrons (n cm⁻³, B G, Θ) in a flow uc with field bc (chart), for light kl (lowered):
// ρ_V = 4.73×10⁴ n B∥ f(Θ) / ν'² per cm in the flow's frame (RM = 0.81 rad m⁻² per cm⁻³ μG pc, cold electrons); relativistic ones
// turn it less, by f = K₀(1/Θ)/K₂(1/Θ) ≈ ln(1.12Θ)/2Θ² (Shcherbakov 2008; Dexter 2016). B∥: the field along the light there.
static inline float faradayRate(float3 x, float r, float4 uc, float4 bc, float4 ul, float4 kl, float n, float B, float the, float Eem) {
    float4 bp = bc + dot(bc, ul) * uc;   // (the field in the flow's own frame)
    float bb = dot(bp, lowerChart(x, bp, r)), ek = abs(dot(uc, kl));   // (the rays run backwards: only B∥'s sign depends on it)
    if (bb <= 1e-12 || ek <= 1e-12) return 0.0;
    float cosB = clamp(dot(bp, kl) / (sqrt(bb) * ek), -1.0, 1.0), nuF = NU * Eem;
    float f = 1.0 / (1.0 + 2.0 * the * the / max(log(1.0 + 1.123 * the), 1e-4));
    return 4.73e4 * n * B * cosB * f / (nuF * nuF) * Eem * RG;
}
// The hot flow at x for the ray (p, pt, chart velocity k4), at time T (M, before now: < 0). kc1, kc2: κ of the screen's axes.
static HotOut hot(float3 x, float3 p, float pt, float4 k4, float r, float T, float now, float2 kc1, float2 kc2, texture3d<float> noise,
                  texture2d<float> flow, constant Flow &fl, device const float *rowMean, float view, texture2d<float> deepB, texture2d<float> deepD) {
    HotOut o; o.alpha = 0.0; o.tb = 0.0; o.qu = 0.0; o.rv = 0.0; float rv = 0.0;
    if (r < max(RH * 1.01, HOTRMIN) || r > HOTRMAX) return o;   // (HOTRMIN: diagnostics only)
    float ct = clamp(x.z / r, -1.0, 1.0), s = x.z / (HOTH * r), az = atan2(x.y, x.x);
    // turbulent clumps, turning with the gas, as they were when the light left
    constexpr sampler rep(filter::linear, mip_filter::linear, address::repeat);
    float om0 = kep(max(r, RIN)).x, ph = az - om0 * (now + T);
    float nz = noise.sample(rep, float3(ph / (2.0 * M_PI_F) * 3.0, log(r) * 0.7, s * 0.25), level(0)).x;
    float clump = exp(HTURB * 4.0 * 1.4 * nz);   // (the texture holds ±4σ in ±1)
    float aSum = 0.0, sSum = 0.0; float2 qu = 0.0;
    // the field: a trailing spiral in the disc's plane (PITCH from the toroidal direction), with a vertical share
    float th0 = acos(ct);
    float4 bBL = float4(0.0, -sin(PITCH), -VERT / r, cos(PITCH) / (r * max(sin(th0), 0.05)));
    // with a magnetised fluid: its field instead, at the cylindrical radius, as the gas there was when this light left it (the same
    // in every height of the flow); its strength next to the ring's mean scales the flow's field there
    float bScale = 1.0;
    if (MAGNET > 0.0) {
        float R = length(x.xy), phiF = az + view - kep(max(R, RIN)).x * T;
        float3 b = fieldAt(phiF, R, flow, fl, rowMean);
        if (b.z > 0.0 && length(b.xy) > 1e-3 * b.z) {
            float2 n = normalize(b.xy);
            bBL = float4(0.0, n.x, -VERT / r, n.y / (r * max(sin(th0), 0.05)));
            bScale = clamp(length(b.xy) / b.z, 0.2, 5.0);
        }
    }
    // with the 3-D gas: its field there instead, all three components (the MRI's tangling, and a vertical share of its own in place of
    // VERT), averaged through its height, laid over the flow as in deepFactor (R = 6 R_cyl / r_isco) and faded in over its edges.
    // (The 3-D ring is a thin disc, h = 0.1; the flow here is thick: above the midplane it takes the field of the disc's upper half,
    // below, the lower's, the same at every height on its side)
    if (DEEP > 0.0) {
        float Rc = length(x.xy), Rm = 6.0 * Rc / RIN, w = smoothstep(6.6, 7.6, Rm) * (1.0 - smoothstep(16.0, 17.0, Rm));
        if (w > 0.0) {
            constexpr sampler ds(filter::linear, s_address::clamp_to_edge, t_address::repeat);
            float phiF = az + view - kep(max(Rc, RIN)).x * T;
            // (the map: the disc's lower half's field in its left half, the upper's in its right; kept half a texel from the seam)
            float W2 = float(deepB.get_width()), u0 = clamp((Rm - 6.0) / 12.0, 0.5 / (0.5 * W2), 1.0 - 0.5 / (0.5 * W2));
            float4 b4 = deepB.sample(ds, float2(0.5 * u0 + (x.z > 0.0 ? 0.5 : 0.0), phiF / (2.0 * M_PI_F)));
            float3 b = b4.xyz; float bl = length(b);   // (direction from the mean, strength from the rms, b4.w)
            if (bl > 1e-3) {
                float3 d0 = normalize(float3(bBL.y, bBL.w * r * max(sin(th0), 0.05), -bBL.z * r)), d = normalize(mix(d0, b / bl, w));   // (r, φ, z)
                bBL = float4(0.0, d.x, -d.z / r, d.y / (r * max(sin(th0), 0.05)));
                bScale = mix(bScale, clamp(b4.w, 0.2, 5.0), w);
            }
            // and its density: the column's over its ring's mean, in place of the noise's clumps (as deepFactor does for the thin
            // disc): the radio view's lumps are then the simulated MRI turbulence's own
            float f = deepD.sample(ds, float2(u0, phiF / (2.0 * M_PI_F))).x;
            if (f > 0.0) clump = pow(clump, 1.0 - w) * pow(clamp(f, 0.03, 30.0), w);
        }
    }
    {   // the flow: Keplerian on shells outside the ISCO, plunging inside. The funnel inside the jet's wall is nearly empty
        float Rw = 1.6 * RH * sqrt(1.0 + abs(x.z) / RH);
        float n = NE0 * pow(r, -1.1) * exp(-0.5 * s * s) * clump * smoothstep(0.8 * Rw, 1.2 * Rw, sqrt(max(r * r - x.z * x.z, 0.0)));
        n *= HOTOUT > 0.0 ? 1.0 - smoothstep(0.8 * HOTOUT, 1.2 * HOTOUT, r) : 0.0;   // (fed by a supply: only inside the thin disc, if it has one; none if the thin disc reaches the ISCO)
        float beta = max(BETA0 * exp(-s * s), min(0.3, BETA0)), thp = HOTH * HOTH / r;
        float R = (RHIGH * beta * beta + RLOW) / (1.0 + beta * beta), the = thp * MP_ME / R;
        // Hotspot: a blob of heated, denser plasma on a Keplerian orbit (the flares of Sgr A*, GRAVITY Collaboration 2018, 2020),
        // seen where it was when this light left it
        if (SPOT > 0.0) {
            float omS = kep(SPOTR).x, d = fmod(az - omS * (now + T) + 3.0 * M_PI_F, 2.0 * M_PI_F) - M_PI_F;
            float q = ((r - SPOTR) * (r - SPOTR) + SPOTR * SPOTR * d * d + x.z * x.z) / (2.0 * 1.5 * 1.5), bump = SPOT * exp(-q);
            n *= 1.0 + 4.0 * bump; the *= 1.0 + 2.0 * bump;
        }
        float B = bScale * sqrt(25.1327412 * n * ME_G * MP_ME * C_CGS * C_CGS * thp * (1.0 + 1.0 / R) / beta);
        float ut, ur, uphi;
        if (r >= RIN) { float om = kep(r).x; ut = hotUt(r, ct, 0.0, om); ur = 0.0; uphi = ut * om; }
        else {   // free fall with the ISCO's energy and angular momentum (Cunningham 1975)
            float r2 = r * r, D = r2 - 2.0 * r + A * A + Q2, P = EI * (r2 + A * A) - A * LI;
            ur = -sqrt(max(P * P - D * (r2 + (LI - A * EI) * (LI - A * EI)), 0.0)) / r2;
            ut = ((r2 + A * A) * P / D + A * (LI - A * EI)) / r2;
            uphi = (A * P / D + (LI - A * EI)) / r2;
            n *= 0.5 / (0.5 - ur);   // mass flux: the density thins as the plunge speeds up
        }
        if (ut > 0.0) {
            float Eem = flowEnergy(x, p, pt, r, ut, ur, uphi);
            if (Eem > 1e-4 && Eem < 200.0) {
                float g = 1.0 / Eem, al = synchAlpha(n, B, the, NU / g) * Eem * RG, w = al * g * the * (ME_G * C_CGS * C_CGS / KB_CGS) * 1e-9;
                aSum += al; sSum += w;
                if (POL > 0.0 && w > 0.0) {   // (the polarisation's transport is the costly part: only where there is light)
                    float4 uc = fromBL(x, float4(ut, ur, 0.0, uphi), r), bc = fromBL(x, bBL, r);
                    float4 ul = lowerChart(x, uc, r), kl = lowerChart(x, k4, r);
                    float2 ke = kappaWP(x, r, k4, epsilon3(ul, kl, lowerChart(x, bc, r)));
                    // Faraday rotation: the thermal electrons turn (Q, U) by ρ_V = 4.73×10⁴ n B∥ / ν'² f(Θ) per cm in the flow's frame
                    // (RM = 0.81 rad m⁻² per cm⁻³ μG pc, cold; relativistic electrons turn it less, by f = K₀(1/Θ)/K₂(1/Θ) ≈ ln(1.12Θ)/2Θ²:
                    // Shcherbakov 2008; Dexter 2016), with B∥ the field along the light there. Nothing set: it follows from n, B and Θ.
                    if (FARADAY) rv += faradayRate(x, r, uc, bc, ul, kl, n, B, the, Eem);
                    // of the screen's directions, the one whose κ is a real multiple of the emitted κ
                    float i1 = kc1.y * ke.x - kc1.x * ke.y, i2 = kc2.y * ke.x - kc2.x * ke.y, chi = atan2(-i1, i2);
                    qu += w * float2(cos(2.0 * chi), sin(2.0 * chi));
                }
            }
        }
    }
    // Jet sheath: a parabolic wall of field lines anchored on the horizon, lit by hot magnetically dominated plasma (β ≪ 1, T_e ≈ T_p),
    // turning at half the horizon's angular velocity and speeding up outwards. JET scales with the Blandford–Znajek power, ∝ Ω_H².
    if (JET > 0.0 && abs(x.z) > max(RH, SHEATHZ)) {   // (SHEATHZ: diagnostics only, the wall's emission cut below that height)
        float Rc = length(x.xy), Rw = 1.6 * RH * sqrt(1.0 + abs(x.z) / RH), w = (Rc - Rw) / (0.3 * Rw);
        float n = abs(w) < SHEATHW ? JET * 0.02 * NE0 * pow(r, -2.0) * exp(-0.5 * w * w) * clump : 0.0;   // (beyond 5σ of the wall, exp(−w²/2) < 4×10⁻⁶: skipped)
        if (HOTOUT <= RIN) n = 0.0;   // (fed by a supply, a thin disc all the way in has no hot flow to hold the field on the hole that launches it)
        if (n > 0.0) {
            float beta = 0.1, thp = HOTH * HOTH / r, R = (RHIGH * beta * beta + RLOW) / (1.0 + beta * beta), the = thp * MP_ME / R;
            float B = sqrt(25.1327412 * n * ME_G * MP_ME * C_CGS * C_CGS * thp * (1.0 + 1.0 / R) / beta);
            // σ = B²/4πρc²: where the wall is magnetically dominated (σ > SIGCUT) its plasma is set by the floors in GRMHD and its
            // emission is left out (EHT 2019 Paper V, σ_cut = 1; Chael et al. 2019). Here σ = 2θ_p(1 + 1/R)/β, so the base is cut.
            if (SIGCUT > 0.0 && B * B / (12.5663706 * n * ME_G * MP_ME * C_CGS * C_CGS) > SIGCUT) n = 0.0;
            float vr = clamp((r - RH) / 25.0, 0.0, 0.8), om = 0.5 * OMH * min(1.0, RH * RH / (Rc * Rc + 1e-3)), ut = hotUt(r, ct, vr, om);
            if (ut > 0.0) {
                float Eem = flowEnergy(x, p, pt, r, ut, ut * vr, ut * om);
                if (Eem > 1e-4 && Eem < 200.0) {
                    float g = 1.0 / Eem, al = synchAlpha(n, B, the, NU / g) * Eem * RG, ww = al * g * the * (ME_G * C_CGS * C_CGS / KB_CGS) * 1e-9;
                    aSum += al; sSum += ww;
                    if (POL > 0.0 && ww > 0.0) {
                        float4 uc = fromBL(x, float4(ut, ut * vr, 0.0, ut * om), r), bc = fromBL(x, bBL, r), ul = lowerChart(x, uc, r), kl = lowerChart(x, k4, r);
                        float2 ke = kappaWP(x, r, k4, epsilon3(ul, kl, lowerChart(x, bc, r)));
                        if (FARADAY) rv += faradayRate(x, r, uc, bc, ul, kl, n, B, the, Eem);
                        float i1 = kc1.y * ke.x - kc1.x * ke.y, i2 = kc2.y * ke.x - kc2.x * ke.y, chi = atan2(-i1, i2);
                        qu += ww * float2(cos(2.0 * chi), sin(2.0 * chi));
                    }
                }
            }
        }
    }
    // Fed by a supply: the jets the flux on the spinning hole drives (KerrPhysics Jet), as in the visible view, at NU. Their cooled
    // electrons, N(γ) = K γ^−3, emit j'_ν = CJ K B'² / ν' and absorb α'_ν = CA K B'^2.5 ν'^−3.5 in the flow's frame; K follows from
    // the share of the jet's power radiated there. Where that is opaque, the source is the electrons' own temperature.
    if (RJET > 0.0 && abs(x.z) > 0.5 * JZ0) {
        float3 info; float4 uj = jetFlow(x, r, info);
        if (info.z > 0.0) {
            float Eem = abs(pt * uj.x + dot(p, uj.yzw));
            if (Eem > 1e-4 && Eem < 200.0) {
                float g = 1.0 / Eem, lnNu = log(NU / g), lnR = log(info.y * RG), lnG = log(info.x);
                float lnB = 0.5 * LNB0 - lnR - lnG;
                float lnJ = LNJ0 - log(abs(x.z) * RG) - 2.0 * lnR - lnG - lnNu + log(info.z);
                float lnK = lnJ - LNCJ - 2.0 * lnB + lnNu;
                float lnA = LNCA + lnK + 2.5 * lnB - 3.5 * lnNu;
                float al = exp(min(lnA + log(Eem * RG), 23.0));   // dτ per unit of the ray's parameter, as the hot flow's (capped at 10¹⁰:
                                                                    // opaque in any step, and al × T_b must stay a float)
                float tb = exp(lnJ - lnA + 84.0733 - 2.0 * lnNu);   // j/α · c²/2kν² (ln c²/2k = 84.0733), K
                float ww = al * g * tb * 1e-9;
                aSum += al; sSum += ww;
                if (POL > 0.0 && ww > 0.0) {
                    // The field: along the jet, wound into a helix by the turning field lines, B_φ / B_p = −Ω_F R (Blandford & Znajek
                    // 1977; it trails the rotation). Electrons N(γ) ∝ γ^−3 give (s+1)/(s+7/3) = 75% where the jet is thin to its own
                    // light, and ~10% at right angles to that where it is opaque (Pacholczyk 1970): here by its depth across its width.
                    float Rc = length(x.xy); float2 out = Rc > 1e-4 ? x.xy / Rc : float2(1.0, 0.0);
                    float3 along = normalize(float3(out * (Rc / (2.0 * (abs(x.z) + RH))), sign(x.z))), phi = float3(-out.y, out.x, 0.0);
                    float4 bc = float4(0.0, along - OMF * Rc * sign(x.z) * phi);
                    float2 ke = kappaWP(x, r, k4, epsilon3(lowerChart(x, uj, r), lowerChart(x, k4, r), lowerChart(x, bc, r)));
                    float i1 = kc1.y * ke.x - kc1.x * ke.y, i2 = kc2.y * ke.x - kc2.x * ke.y, chi = atan2(-i1, i2);
                    float tw = exp(min(lnA, 30.0)) * info.y * RG, frac = mix(0.75, -0.10, 1.0 - exp(-tw));
                    qu += ww * (frac / 0.7) * float2(cos(2.0 * chi), sin(2.0 * chi));   // (all of it is scaled by 0.7 below)
                }
            }
        }
    }
    o.alpha = aSum; o.rv = rv;
    if (aSum > 0.0) o.tb = sSum / aSum;
    if (sSum > 0.0) o.qu = qu * (0.7 / sSum);   // thermal synchrotron is ~70% polarised where thin; the parts add incoherently
    return o;
}
static inline float rKS(float3 p) { float q = dot(p, p) - A * A; return sqrt(0.5 * (q + sqrt(q * q + 4.0 * A * A * p.z * p.z))); }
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
    int W = int(out.get_width()), D = int(out.get_depth()), N = D / 2, k = int(tid.x); uint H = out.get_height(), row = tg.x * tpg.y + tid.y, side = tg.y;
    bool live = k < N && row < H;
    threadgroup float *L = Ls[tid.y];
    if (live) { L[k] = 1.0; if (k == N - 1) L[N] = 1.0; }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    float dl = RSPAN / float(W), dz = 8.0 / float(D);
    for (int x = 0; x < W; x++) {
        float next = 1.0;
        if (live) {
            float r = exp(RLO + (float(x) + 0.5) * dl), Hs = hr(r) * swellAt(r, (float(row) + 0.5) / float(H) * 2.0 * M_PI_F, swell) * r;   // (its own thickness: swellAt)
            float down = min(dl * LAMP / Hs / dz, 8.0), full = r > RIN ? 0.5 * depth(r) / Hs * dl : 0.0;
            float at = float(k) - down, z = 4.0 - (float(k) + 0.5) * dz, h = LAMP - z * Hs; int a = int(floor(at));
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

