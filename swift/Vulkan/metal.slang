// What the Metal shaders use of Metal's standard library, in Slang. scripts/vulkan-shaders.py puts this in front of the translated shaders.
typealias short = int16_t;
typealias ushort = uint16_t;
typealias uchar = uint8_t;

static const float M_PI_F = 3.14159265358979323846;

// how many threads a dispatch is for: Vulkan runs whole groups, so the ones past its edge return at once
struct Grid { uint3 size; };
[[vk::push_constant]] ConstantBuffer<Grid> grid_;

[[vk::binding(32, 0)]] SamplerState linear_all_repeat;             // linear between mip levels too
[[vk::binding(33, 0)]] SamplerState linear_nearest_all_repeat;     // one mip level, the nearest
[[vk::binding(34, 0)]] SamplerState linear_repeat_clamp;           // s repeats, t (and r) clamp to the edge
[[vk::binding(35, 0)]] SamplerState linear_clamp_repeat;           // t repeats, s (and r) clamp to the edge
[[vk::binding(36, 0)]] SamplerState linear_clamp;
[[vk::binding(37, 0)]] SamplerState linear_clamp_clamp_repeat;     // s and t clamp to the edge, r repeats (the simulated gas: r, θ, φ)

float fract(float x) { return frac(x); }
float2 fract(float2 x) { return frac(x); }
float3 fract(float3 x) { return frac(x); }
float4 fract(float4 x) { return frac(x); }

float mix(float a, float b, float t) { return a + (b - a) * t; }
float2 mix(float2 a, float2 b, float t) { return a + (b - a) * t; }
float3 mix(float3 a, float3 b, float t) { return a + (b - a) * t; }
float4 mix(float4 a, float4 b, float t) { return a + (b - a) * t; }
float3 mix(float3 a, float3 b, float3 t) { return a + (b - a) * t; }

// (Metal's order: the second where c holds)
float2 pick_(float2 a, float2 b, bool2 c) { return float2(c.x ? b.x : a.x, c.y ? b.y : a.y); }
float3 pick_(float3 a, float3 b, bool3 c) { return float3(c.x ? b.x : a.x, c.y ? b.y : a.y, c.z ? b.z : a.z); }
float4 pick_(float4 a, float4 b, bool4 c) { return float4(c.x ? b.x : a.x, c.y ? b.y : a.y, c.z ? b.z : a.z, c.w ? b.w : a.w); }

// (its own: SPIR-V's is undefined where the edges run downwards, as some here do)
float smooth_(float a, float b, float x) { float t = saturate((x - a) / (b - a)); return t * t * (3.0 - 2.0 * t); }
float2 smooth_(float2 a, float2 b, float2 x) { float2 t = saturate((x - a) / (b - a)); return t * t * (3.0 - 2.0 * t); }
float3 smooth_(float3 a, float3 b, float3 x) { float3 t = saturate((x - a) / (b - a)); return t * t * (3.0 - 2.0 * t); }

float max3(float a, float b, float c) { return max(a, max(b, c)); }
float min3(float a, float b, float c) { return min(a, min(b, c)); }
float sincos_(float x, out float c) { c = cos(x); return sin(x); }

uint as_uint(float x) { return asuint(x); }
float as_float(half2 v) { return asfloat(uint(asuint16(v.x)) | uint(asuint16(v.y)) << 16); }
half2 as_half2(float x) { uint u = asuint(x); return half2(asfloat16(uint16_t(u & 0xffffu)), asfloat16(uint16_t(u >> 16))); }
ushort as_ushort(half x) { return asuint16(x); }
half as_half(ushort x) { return asfloat16(x); }
typealias packed_float3 = float3;   // (12 bytes in a buffer too, with the scalar layout the kernels are compiled with)

// Metal's matrices: made of columns, and M v is the matrix times a column
struct Mat3 {
    float3 c0, c1, c2;
    __init() { c0 = 0.0; c1 = 0.0; c2 = 0.0; }
    __init(float3 a, float3 b, float3 c) { c0 = a; c1 = b; c2 = c; }
};
float3 operator*(Mat3 m, float3 v) { return m.c0 * v.x + m.c1 * v.y + m.c2 * v.z; }
Mat3 transposed(Mat3 m) { return Mat3(float3(m.c0.x, m.c1.x, m.c2.x), float3(m.c0.y, m.c1.y, m.c2.y), float3(m.c0.z, m.c1.z, m.c2.z)); }

// textures, by Metal's names
struct Lod { float l; };
Lod lod_(float l) { return { l }; }
struct Gradient { float2 x, y; };
Gradient gradient2d(float2 x, float2 y) { return { x, y }; }

extension Texture2D<float4> {
    uint2 size_() { uint w, h; GetDimensions(w, h); return uint2(w, h); }
    uint get_width() { return size_().x; }
    uint get_height() { return size_().y; }
    float4 rd_(uint2 p) { return Load(int3(int2(p), 0)); }
    float4 smp_(SamplerState s, float2 p) { return SampleLevel(s, p, 0.0); }
    float4 smp_(SamplerState s, float2 p, Lod l) { return SampleLevel(s, p, l.l); }
    float4 smp_(SamplerState s, float2 p, Gradient g) { return SampleGrad(s, p, g.x, g.y); }
}
extension Texture3D<float4> {
    uint3 size_() { uint w, h, d; GetDimensions(w, h, d); return uint3(w, h, d); }
    uint get_width() { return size_().x; }
    uint get_height() { return size_().y; }
    uint get_depth() { return size_().z; }
    float4 rd_(uint3 p, uint level) { return Load(int4(int3(p), int(level))); }
    float4 smp_(SamplerState s, float3 p) { return SampleLevel(s, p, 0.0); }
    float4 smp_(SamplerState s, float3 p, Lod l) { return SampleLevel(s, p, l.l); }
}
extension RWTexture2D<float4> {
    uint2 size_() { uint w, h; GetDimensions(w, h); return uint2(w, h); }
    uint get_width() { return size_().x; }
    uint get_height() { return size_().y; }
    float4 rd_(uint2 p) { return Load(int2(p)); }
    [nonmutating] void wr_(float4 v, uint2 p) { Store(p, v); }
}
extension RWTexture3D<float4> {
    uint3 size_() { uint w, h, d; GetDimensions(w, h, d); return uint3(w, h, d); }
    uint get_width() { return size_().x; }
    uint get_height() { return size_().y; }
    uint get_depth() { return size_().z; }
    [nonmutating] void wr_(float4 v, uint3 p) { Store(p, v); }
}
