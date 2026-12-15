// ─────────────────────────── the jets' light ───────────────────────────
// (KerrPhysics Jet) Synchrotron light from the flow inside the paraboloid of field lines anchored on the horizon, when the gas has
// brought flux onto a spinning hole. The flow runs out along the field lines, its Lorentz factor growing as Ω_F R until GMAX; it
// radiates a share of the jet's power evenly in ln z from JZ0 to JZ1, spread over its width, isotropically in its own frame with
// L'_ν ∝ ν^−1, so what a ray picks up over ds is k g³ ds / (z R² Γ) times that spectrum's colour (JETX…: k included). Only the
// Doppler factor g, from the flow's velocity and the ray's momentum here, depends on the direction: that is all of the beaming.
static float3 jetLight(float3 x0, float3 x1, float3 p0, float3 p1, float pt, float T0, float T1, thread float2 &age) {   // age: Σ w·(how long ago its plasma left the hole), Σ w
    float za = abs(x0.z), zb = abs(x1.z), zlo = min(za, zb), zhi = max(za, zb);
    bool across = x0.z * x1.z < 0.0;   // (through the midplane: no jet there)
    if ((!across && zhi < 0.5 * JZ0) || zlo > JZ1) return 0.0;
    float3 d = x1 - x0;
    float len = length(d), dd = dot(d.xy, d.xy);
    float t = dd > 1e-12 ? saturate(-dot(x0.xy, d.xy) / dd) : 0.0;
    if (length(x0.xy + t * d.xy) > 1.15 * jetWall(zhi)) return 0.0;   // (never comes near the axis)
    int n = clamp(int(ceil(len / (0.3 * jetWall(max(across ? 0.0 : zlo, 0.5 * JZ0))))), 1, 48);
    float3 sum = 0.0;

    for (int k = 0; k < n; k++) {
        float s = (float(k) + 0.5) / float(n);
        float3 x = x0 + s * d, p = mix(p0, p1, s);
        float z = abs(x.z);
        if (length(x.xy) > 1.1 * jetWall(z)) continue;
        float3 info;
        float4 u = jetFlow(x, rKS(x), info);
        if (info.z <= 0.0) continue;
        float E = abs(pt * u.x + dot(p, u.yzw));
        if (E < 1e-4) continue;
        float g = 1.0 / E, w = info.z * g * g * g / (z * info.y * info.y * info.x);
        sum += w;

        // the plasma here left the hole z/β before its light left it, and that light left −T ago: the jet's power then (P = η Ṁc²)
        float beta = sqrt(max(1.0 - 1.0 / (info.x * info.x), 0.01));
        age += float2(w * (-mix(T0, T1, s) + z / beta), w);
    }

    return sum * (len / float(n)) * float3(JETX, JETY, JETZ);
}

