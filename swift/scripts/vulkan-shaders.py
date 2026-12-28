#!/usr/bin/env python3
"""Translates the Metal shaders to Vulkan's SPIR-V, for Windows: Resources/Shaders, Resources/Gas3D and Resources/GasGR -> Resources/Vulkan.

The Metal files stay the only source. Each is rewritten as Slang (its syntax is near Metal's; Vulkan/metal.slang stands in for Metal's
standard library), then each kernel is compiled on its own. What has no like in Slang is replaced by hand below (PATCHES); one that
no longer matches the Metal code stops the script, so that the two can't drift apart unseen. Run it after changing a shader:

    SLANGC=path/to/slangc scripts/vulkan-shaders.py      (slangc: github.com/shader-slang/slang/releases)

Out: one .spv a kernel, and kernels.txt, which says what each is given: its file's name and its entry's, group size, then binding:kind
for every resource (u uniform buffer, s storage buffer, t2 and t3 textures, w2 and w3 writable ones), and the constants' names, in the
order of their numbers."""
import concurrent.futures, os, re, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "Sources/BlackHole/Resources"
OUT = RES / "Vulkan"
SLANGC = os.environ.get("SLANGC", "slangc")
TEXTURES = 16   # (Vulkan numbers a kernel's resources in one row: buffers from 0, textures from here)

# the threads a group, as the app dispatches each kernel (the Vulkan layer checks that it does). bakeLight's follow the gas map's size
GROUPS = {"stepFlow": (16, 8, 1), "stepFlowT": (16, 8, 1), "shiftFlow": (16, 8, 1), "bakeMarks": (16, 8, 1), "bakeGas": (8, 8, 4),
          "flowRate": (32, 1, 1), "flowMeans": (32, 1, 1), "bakeRings": (32, 1, 1), "appleLight": (32, 1, 1), "discRowMean": (32, 1, 1),
          "discStep": (8, 8, 4), "discShift": (8, 8, 4), "discRate": (8, 8, 4), "mhdStep": (8, 8, 4)}
# (the simulated radio gas, GRMHD.run: 8 × 8 × 4, or 8 × 8 × 1 on its flat grids)
GROUPS |= {k: (8, 8, 4) for k in ("grConserve", "grRing", "grRingPhi", "grRecover", "grRate", "grFlux1", "grFlux2", "grFlux3", "grEdges", "grUpdate", "grSave", "grPut", "grShow")}
GROUPS |= {"grTally": (8, 8, 1), "grMend": (8, 8, 1)}
LIGHT = [(16, 4, 1), (12, 5, 1), (8, 8, 1)]   # (a thread a height, for the gas maps of Renderer.gasMaps)

# (file, what it says, what to say instead)
PATCHES = [
    ("01-flow", "auto T = [&](int dx, int dy) { return tile[int(lid.y) + 2 + dy][int(lid.x) + 2 + dx]; };", "#define T(dx, dy) tile[int(lid.y) + 2 + (dy)][int(lid.x) + 2 + (dx)]"),
    ("01-flow", "    threadgroup float4 tile[12][20];\n", ""),
    ("01-flow", "// The same step, from a tile", "groupshared float4 tile[12][20];\n//"),
    ("01-flow", "auto q = [&](int k) { return U.read(uint2((k % W + W) % W, id.y)); };", "#define Q(k) U.read(uint2(((k) % W + W) % W, id.y))"),
    ("01-flow", """    auto lim = [&](float4 a, float4 b) {
        float4 m = min(min(2.0 * abs(a), 2.0 * abs(b)), 0.5 * abs(a + b));
        return select(float4(0.0), sign(a) * m, a * b > 0.0);
    };
""", ""),
    ("01-flow", "kernel void shiftFlow(", """static float4 lim(float4 a, float4 b) {
    float4 m = min(min(2.0 * abs(a), 2.0 * abs(b)), 0.5 * abs(a + b));
    return select(float4(0.0), sign(a) * m, a * b > 0.0);
}
kernel void shiftFlow("""),
    ("01-flow", "qm2 = q(j0 - 2), qm1 = q(j0 - 1), q0 = q(j0), qp1 = q(j0 + 1)", "qm2 = Q(j0 - 2), qm1 = Q(j0 - 1), q0 = Q(j0), qp1 = Q(j0 + 1)"),
    ("02-disc", "template <typename R> static float clumps(float phi, float zeta, R c,", "static float clumps(float phi, float zeta, Ring c,"),
    ("02-disc", "template <typename R> static float clumpSum(float phi, float zeta, R c,", "static float clumpSum(float phi, float zeta, Ring c,"),
    ("05-corona", "    threadgroup float Ls[8][33];", ""),
    ("05-corona", "kernel void bakeLight(", "groupshared float Ls[8][33];\nkernel void bakeLight("),
    ("05-corona", "    threadgroup float *L = Ls[tid.y];\n", ""),
    ("07-ray-paths", "return { float3(s.a[0]", "Path made = { float3(s.a[0]"),
    ("07-ray-paths", "float(s.ta), float(s.tb) };", "float(s.ta), float(s.tb) };\n    return made;"),
    # Pieces holds a pointer to one of several kinds of memory: here, a type for each, which answer the same questions. The buffer's pieces
    # as they are read, and as the tracer has just written them; a run in hand, and the apples' longer one
    ("07-ray-paths", """    thread const Point *hand;
    int nh;
    device const Point *pool;
    uint more[RUNS];
};""", """    uint more[RUNS];
    StructuredBuffer<Point> pool;
    int count(int run) { return int(more[run] & 15u); }
    Point point(int2 k) { return pool[(more[k.x] >> 4) + uint(k.y)]; }
};
struct Written : IPieces {
    uint more[RUNS];
    RWStructuredBuffer<Point> pool;
    int count(int run) { return int(more[run] & 15u); }
    Point point(int2 k) { return pool[(more[k.x] >> 4) + uint(k.y)]; }
};
struct Held : IPieces {
    Point hand[HELD];
    int nh;
    int count(int run) { return run == 0 ? nh : 0; }
    Point point(int2 k) { return hand[k.y]; }
};
struct HeldMany : IPieces {
    Point hand[MANY];
    int nh;
    int count(int run) { return run == 0 ? nh : 0; }
    Point point(int2 k) { return hand[k.y]; }
};"""),
    ("07-ray-paths", "struct Pieces {", "static const int HELD = CHUNK, MANY = 2 * CHUNK * RUNS;\ninterface IPieces { int count(int run); Point point(int2 k); };\nstruct Pieces : IPieces {"),
    ("07-ray-paths", """static inline Pieces just(thread const Point *p, int n) {
    Pieces q;

    q.hand = p;
    q.nh = n;
    q.pool = nullptr;
    for (int c = 0; c < RUNS; c++) q.more[c] = 0;
    return q;
}""", """static Held just(Point p[HELD], int n) {
    Held q;
    q.hand = p;
    q.nh = n;
    return q;
}
static HeldMany just(Point p[MANY], int n) {
    HeldMany q;
    q.hand = p;
    q.nh = n;
    return q;
}
static Written of(Rec rec, RWStructuredBuffer<Point> pool) {
    Written q;
    q.pool = pool;
    for (int c = 0; c < RUNS; c++) q.more[c] = rec.more[c];
    return q;
}"""),
    ("07-ray-paths", """static inline Pieces of(thread const Rec &rec, device const Point *pool) {
    Pieces q;

    q.hand = nullptr;
    q.nh = 0;
    q.pool = pool;
    for (int c = 0; c < RUNS; c++) q.more[c] = rec.more[c];
    return q;
}""", ""),
    ("11-apple", "Point hand[2 * CHUNK * RUNS];", "Point hand[MANY];"),
    ("07-ray-paths", "    q.hand = nullptr;\n    q.nh = 0;\n", ""),
    ("07-ray-paths", "int m = ps.hand ? (k.x == 0 ? ps.nh : 0) : int(ps.more[k.x] & 15u);", "int m = ps.count(k.x);"),
    ("07-ray-paths", "Point a = ps.hand ? ps.hand[k.y] : ps.pool[(ps.more[k.x] >> 4) + uint(k.y)];", "Point a = ps.point(k);"),
    ("07-ray-paths", "join(a, ps.hand ? ps.hand[k.y] : ps.pool[(ps.more[k.x] >> 4) + uint(k.y)])", "join(a, ps.point(k))"),
    ("07-ray-paths", "__attribute__((noinline)) static void lightNow(thread const Point *p, int n,", "static void lightNow(Point p[HELD], int n,"),
    ("07-ray-paths", "Point two[2] = { a, b };", "Point two[HELD];\n        two[0] = a;\n        two[1] = b;"),
    ("11-apple", "appleAt(device const AppleMoment *tab, constant AppleInfo &a, float T) {", "appleAt(device const AppleMoment *tab, int from, constant AppleInfo &a, float T) {"),
    ("11-apple", "AppleMoment p = tab[i], q = tab[i + 1], o;", "AppleMoment p = tab[from + i], q = tab[from + i + 1], o;"),
    ("11-apple", "AppleMoment m = appleAt(tab + k * APPLES,", "AppleMoment m = appleAt(tab, k * APPLES,"),
    ("11-apple", "AppleMoment by = appleAt(tab + k * APPLES,", "AppleMoment by = appleAt(tab, k * APPLES,"),
    ("12-film", "return { float4(p, 0, 1), float2(0.5 + 0.5 * p.x, 0.5 - 0.5 * p.y) };", "VOut made = { float4(p, 0, 1), float2(0.5 + 0.5 * p.x, 0.5 + 0.5 * p.y) };\n    return made;"),   # (Vulkan's y goes down)
]
# (an array handed over by pointer is of one size, 8, here; the eighth of these goes unused)
PATCHES += [("disc:gas", a, a.replace("[7]", "[8]")) for a in ("float UL[7], UR[7], FL[7], FR[7];", "float UsL[7], UsR[7], Uc[7], dummy[7];", "float G[7];")]
PATCHES += [(f, a, b) for f in ("box", "disc:gas") for a, b in [
    ("thread float *f = s == 0 ? FL : FR;", "float f[8], u[8];"), ("        thread float *u = s == 0 ? UL : UR;\n", ""),
    ("        u[7] = w.b.w;\n    }\n", "        u[7] = w.b.w;\n        if (s == 0) { FL = f; UL = u; } else { FR = f; UR = u; }\n    }\n")]]

# The simulated radio gas (GasGR/grmhd.metal): its flux kernels' parameters, given by a macro, written out; its two atomics in the forms translate knows
GIVEN = ("device const Prim *P [[buffer(0)]], device const Cons *S [[buffer(1)]], device Cons *F [[buffer(2)]], device const float *R [[buffer(3)]], "
         "device const float4 *T [[buffer(4)]], constant GrGrid &g [[buffer(5)]], uint3 id [[thread_position_in_grid]]")
PATCHES += [("grmhd:gas", f"kernel void grFlux{d}(GIVEN)", f"kernel void grFlux{d}({GIVEN})") for d in (1, 2, 3)]
PATCHES += [("grmhd:gas", "atomic_fetch_add_explicit(count, 1, memory_order_relaxed);", "count[0].add(1);"),
            ("grmhd:gas", "F[me] = Cons{0, 0, 0, 0, 0, 0, 0, 0};", "Cons none = { 0, 0, 0, 0, 0, 0, 0, 0 };\n        F[me] = none;"),
            ("grmhd:gas", """            device Cons &c = S[at(i, j, k + n, g)];
            c.b1 = b1 * w;
            if (i >= g.hi) continue;

            c.d = d * w;
            c.e = e * w;
            c.s1 = s1 * w;
            c.s2 = s2 * w;
            c.s3 = s3 * w;""", """            int cn = at(i, j, k + n, g);
            S[cn].b1 = b1 * w;
            if (i >= g.hi) continue;

            S[cn].d = d * w;
            S[cn].e = e * w;
            S[cn].s1 = s1 * w;
            S[cn].s2 = s2 * w;
            S[cn].s3 = s3 * w;"""),
            ("grmhd:gas", """    device Cons &c = S[at(q.i0, id.x, id.y, g)];
    float h = 1.0 / g.dx1;

    c.b2 -= h * t.e3;
    if (int(id.x) >= g.n2) return;

    c.d += h * t.d;
    c.e += h * t.e;
    c.s1 += h * t.s1;
    c.s2 += h * t.s2;
    c.s3 += h * t.s3;
    c.b3 += h * t.e2;""", """    int cn = at(q.i0, id.x, id.y, g);
    float h = 1.0 / g.dx1;

    S[cn].b2 -= h * t.e3;
    if (int(id.x) >= g.n2) return;

    S[cn].d += h * t.d;
    S[cn].e += h * t.e;
    S[cn].s1 += h * t.s1;
    S[cn].s2 += h * t.s2;
    S[cn].s3 += h * t.s3;
    S[cn].b3 += h * t.e2;"""),
            ("grmhd:gas", "atomic_fetch_max_explicit(&best[i], bad ? 0x7f800000u : as_type<uint>(rate), memory_order_relaxed);", "best[i].max(bad ? 0x7f800000u : as_uint(rate));")]

SAMPLERS = {"filter::linear, mip_filter::linear, address::repeat": "linear_all_repeat",
            "filter::linear, mip_filter::nearest, address::repeat": "linear_nearest_all_repeat",
            "filter::linear, s_address::repeat, t_address::clamp_to_edge": "linear_repeat_clamp",
            "filter::linear, mip_filter::linear, s_address::repeat, t_address::clamp_to_edge": "linear_repeat_clamp",
            "filter::linear, s_address::clamp_to_edge, t_address::repeat": "linear_clamp_repeat",
            "filter::linear, s_address::clamp_to_edge, t_address::repeat, r_address::clamp_to_edge": "linear_clamp_repeat",
            "filter::linear, mip_filter::linear, s_address::clamp_to_edge, t_address::repeat, r_address::clamp_to_edge": "linear_clamp_repeat",
            "filter::linear, address::clamp_to_edge": "linear_clamp",
            "filter::linear, s_address::clamp_to_edge, t_address::clamp_to_edge, r_address::repeat": "linear_clamp_clamp_repeat"}
SCALARS = {"float", "float2", "float3", "float4", "int", "uint", "uint2", "uint3"}


def fail(message):
    sys.exit("vulkan-shaders: " + message)


def constants():
    """The names Renderer.constants gives the shaders, in the order it numbers them (sorted)"""
    text = (ROOT / "Sources/BlackHole/Rendering/Renderer.swift").read_text()
    body = text[text.index("private static func constants("):text.index("// ── per-frame state ──")]
    names = set(re.findall(r'"([A-Z][A-Z0-9]*)": ', body))
    names |= {b + x for b in "BS" for x in ["TX", "TY", "TZ", "RX", "RY", "RZ", "VX", "VY", "VZ"]}
    return sorted(names)


def patched(name, text):
    for file, old, new in PATCHES:
        if not name.startswith(file): continue
        if text.count(old) != 1: fail(f"{name}: expected once, found {text.count(old)} times:\n{old}")
        text = text.replace(old, new)

    if name.startswith("grmhd"): text = re.sub(r"\bGrid\b", "GrGrid", text)   # (Grid is the dispatch's size here: metal.slang)

    if name.startswith("05-corona"):   # (bakeLight's L: its row of Ls)
        a = text.index("kernel void bakeLight(")
        b = body_end(text, text.index(") {", a))
        text = text[:a] + re.sub(r"\bL\[", "Ls[tid.y][", text[a:b]) + text[b:]

    return text


def split(params):
    """A parameter list at its commas (those outside any brackets)"""
    out, depth, cur = [], 0, ""
    for c in params:
        if c in "<([": depth += 1
        if c in ">)]": depth -= 1
        if c == "," and depth == 0:
            out.append(cur.strip())
            cur = ""
        else: cur += c
    return out + [cur.strip()]


def parameter(p):
    """A function's parameter, in Slang"""
    rules = [(r"^thread const (\w+) ?& ?(\w+)$", r"\1 \2"), (r"^thread (\w+) ?& ?(\w+)$", r"inout \1 \2"),
             (r"^device atomic_uint ?& ?(\w+)$", r"RWStructuredBuffer<Atomic<uint>> \1"),
             (r"^thread float \*(\w+)$", r"inout float \1[8]"), (r"^thread Point \*(\w+)$", r"inout Point \1[HELD]"),
             (r"^constant (Uniforms|Flow|SkyParams|Beam|P|D|SimGas|GrGrid|Strip) ?& ?(\w+)$", r"ConstantBuffer<\1> \2"),
             (r"^(?:constant|device const) (\w+) ?\* ?(\w+)$", r"StructuredBuffer<\1> \2"), (r"^device (\w+) ?\* ?(\w+)$", r"RWStructuredBuffer<\1> \2"),
             (r"^(?:constant|device const) (\w+) ?& ?(\w+)$", r"\1 \2"),
             (r"^texture([23])d<float(?:, access::read)?> (\w+)$", r"Texture\1D<float4> \2")]
    for a, b in rules:
        if re.match(a, p): return re.sub(a, b, p)
    if re.search(r"[&*]|\b(thread|device|constant|texture\dd)\b", p): fail("a parameter it can't translate: " + p)
    return p


def kernel(name, params, group):
    """A kernel's signature: what it is given, as globals only it sees, and its thread numbers. Returns the text before the body and the bindings"""
    outside, given, start, bound = [], [], [], []

    for p in split(params):
        m = re.match(r"(.*?)\s*\[\[(\w+)(?:\((\d+)\))?\]\]$", p)
        if not m: fail(f"{name}: {p}")
        p, kind, n = m.group(1), m.group(2), int(m.group(3) or 0)
        what = p.split()[-1].lstrip("&*")

        if kind == "buffer":
            m = re.match(r"constant (\w+) ?&", p)
            if m and m.group(1) in SCALARS:
                outside.append(f"[[vk::binding({n}, 0)]] StructuredBuffer<{m.group(1)}> {what}_;")
                start.append(f"    {m.group(1)} {what} = {what}_[0];")
                bound.append((n, "s"))
            else:
                t = f"RWStructuredBuffer<Atomic<uint>> {what}" if "atomic_uint" in p else parameter(p)
                if "Buffer<" not in t: fail(f"{name}: {p}: add its type to SCALARS, or to the ConstantBuffers in parameter")   # (it would be read as zeros)
                outside.append(f"[[vk::binding({n}, 0)]] {t};")
                bound.append((n, "u" if t.startswith("ConstantBuffer") else "s"))
        elif kind == "texture":
            m = re.match(r"texture([23])d<float(?:, access::(\w+))?>", p)
            access = {"write": "w", "read_write": "w"}.get(m.group(2), "t")
            form = '[format("rgba16f")] ' if m.group(2) == "read_write" else '[format("unknown")] '
            outside.append(f"[[vk::binding({TEXTURES + n}, 0)]] " + (f"{form}RWTexture{m.group(1)}D<float4> {what};" if access == "w" else f"Texture{m.group(1)}D<float4> {what};"))
            bound.append((TEXTURES + n, access + m.group(1)))
        else:
            t = p.split()[0]
            cut = {"uint": ".x", "uint2": ".xy", "uint3": ""}[t]
            sem = {"thread_position_in_grid": "SV_DispatchThreadID", "thread_position_in_threadgroup": "SV_GroupThreadID", "threadgroup_position_in_grid": "SV_GroupID"}.get(kind)
            if sem:
                given.append(f"uint3 {what}_3 : {sem}")
                start.append(f"    {t} {what} = {what}_3{cut};")
                if kind == "thread_position_in_grid" and name != "stepFlowT": start.append(f"    if (any({what}_3 >= grid_.size)) return;")
            elif kind == "threads_per_grid": start.append(f"    {t} {what} = grid_.size{cut};")
            elif kind == "threads_per_threadgroup": start.append(f"    {t} {what} = (uint3{group}){cut};")
            else: fail(f"{name}: {kind}")

    head = "\n".join(outside) + f'\n[shader("compute")]\n[numthreads{group}]\nvoid {name}({", ".join(given)}) {{\n' + "\n".join(start)
    return head, sorted(bound)


def body_end(text, at):
    depth = 0
    for i in range(at, len(text)):
        if text[i] == "{": depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0: return i + 1
    fail("unbalanced braces")


def functions(text):
    """Ordinary functions' parameters, in Slang"""
    def one(m):
        ps = split(re.sub(r"\s+", " ", m.group("params")))
        ps = [parameter(p) if p else p for p in ps]
        generic = ""
        if "Pieces ps" in ps:   # (either kind of them)
            ps, generic = ["Ps ps" if p == "Pieces ps" else p for p in ps], "<Ps : IPieces>"
        return f"{m.group('head')}{m.group('name')}{generic}({', '.join(ps)}) {{"

    return re.sub(r"(?m)^(?P<head>[A-Za-z]\w* )(?P<name>\w+)\((?P<params>[^;{}]*?)\) \{", one, text)


def translate(text, groups):
    """Metal to Slang. Returns the code, each kernel of it under #ifdef K_name, and {name: (entry, group, bindings)}"""
    text = re.sub(r"//[^\n]*", "", text)
    text = re.sub(r"#include <metal_stdlib>|using namespace metal;|\[\[max_total_threads_per_threadgroup\(\d+\)\]\]", "", text)
    text = re.sub(r"\b(in|out)\b", r"\1_", text)   # (names there, words of the language here)

    for m in set(re.findall(r"constexpr sampler \w+\(([^;]*)\);", text)):
        if m not in SAMPLERS: fail("a sampler Vulkan/metal.slang doesn't have: " + m)

    text = re.sub(r"constexpr sampler (\w+)\(([^;]*)\);", lambda m: f"SamplerState {m.group(1)} = {SAMPLERS[m.group(2)]};", text)

    for a, b in [(r"\.read\(", ".rd_("), (r"\.write\(", ".wr_("), (r"\.sample\(", ".smp_("), (r"\blevel\(", "lod_("), (r"\bselect\(", "pick_("), (r"\bsmoothstep\(", "smooth_("), (r"\bsincos\(", "sincos_("),
                 (r"\bas_type<(\w+)>\(", r"as_\1("), (r"\bfloat3x3\b", "Mat3"), (r"\btranspose\(", "transposed("), (r"\) const thread \{", ") {"),
                 (r"threadgroup_barrier\(mem_flags::mem_threadgroup\)", "GroupMemoryBarrierWithGroupSync()"),
                 (r"atomic_fetch_add_explicit\(&(\w+), (.*), memory_order_relaxed\)", r"\1[0].add(\2)"), (r"atomic_fetch_max_explicit\((\w+), (.*), memory_order_relaxed\)", r"\1[0].max(\2)"),
                 (r"\bmarch<(true|false)>\(", r"march(\1, "), (r"\bappleRay<(true|false)>\(", r"appleRay(\1, "),
                 (r"template <bool (\w+)> static (\w+) (\w+)\(", r"static \2 \3(bool \1, "),
                 (r"constant AppleInfo &(\w+) = ", r"AppleInfo \1 = "), (r"device const Rec &(\w+) = ", r"Rec \1 = "), (r"static inline ", ""), (r"(?m)^(\s*)static (?!const)", r"\1")]:
        text = re.sub(a, b, text)

    text = re.sub(r"(?m)^constant ", "static const ", text)
    out, bindings, at = "", {}, 0

    for m in re.finditer(r"(?m)^ *(?P<kind>kernel void|vertex VOut|fragment float4) (?P<name>\w+)\(", text):
        close = text.index(") {", m.end())
        name, end = m.group("name"), body_end(text, close)
        out += functions(text[at:m.start()])

        if m.group("kind") == "kernel void":
            sizes = groups.get(name, [(8, 8, 1)])
            for group in sizes:
                key = name if len(sizes) == 1 else f"{name}{group[0]}"
                head, bound = kernel(name, re.sub(r"\s+", " ", text[m.end():close]), group)
                out += f"#ifdef K_{key}\n{head}{text[close + 3:end]}\n#endif\n"
                bindings[key] = (name, group, bound)
        elif name == "fullscreen":
            out += '#ifdef K_fullscreen\n[shader("vertex")]\nVOut fullscreen(uint i : SV_VulkanVertexID) {' + text[close + 3:end] + "\n#endif\n"
            bindings[name] = (name, (0, 0, 0), [])
        else:
            out += ("#ifdef K_present\n[[vk::binding(16, 0)]] Texture2D<float4> img;\n[[vk::binding(0, 0)]] StructuredBuffer<float2> used_;\n[[vk::binding(1, 0)]] StructuredBuffer<float4> film_;\n"
                    '[shader("fragment")]\nfloat4 present(VOut in_) : SV_Target {\n    float2 used = used_[0];\n    float4 film = film_[0];' + text[close + 3:end] + "\n#endif\n")
            bindings[name] = (name, (0, 0, 0), [(0, "s"), (1, "s"), (16, "t2")])
        at = end

    return (out + functions(text[at:])).replace("[[position]]", ": SV_Position"), bindings


def build():
    OUT.mkdir(exist_ok=True)
    for f in OUT.iterdir(): f.unlink()

    prelude, names = (ROOT / "Vulkan/metal.slang").read_text(), constants()
    tables = [t + str(i) for t in ("VAR", "FVAR") for i in range(8)]
    ntab = re.search(r"static let .*\bN = (\d+)", (ROOT / "Sources/BlackHole/Simulation/Disc.swift").read_text())
    if not ntab: fail("Disc.N isn't where it was")

    given = "".join(f"[[vk::constant_id({i})]] const float {n} = 0.0;\n" for i, n in enumerate(names + tables))
    given += f"#define NTAB {ntab.group(1)}\n" + "".join(f"static const float {t}S[8] = {{ {', '.join(t + str(i) for i in range(8))} }};\n" for t in ("VAR", "FVAR"))
    groups = {k: [v] for k, v in GROUPS.items()} | {"bakeLight": LIGHT}

    shaders = "".join(patched(f.name, f.read_text()) for f in sorted((RES / "Shaders").glob("*.metal")))
    units = [("shaders", given, shaders)] + [(f.stem, "", patched(f.stem + ":gas", f.read_text())) for f in sorted((RES / "Gas3D").glob("*.metal")) + sorted((RES / "GasGR").glob("*.metal"))]
    work = Path(os.environ.get("KEEP") or tempfile.mkdtemp())
    manifest, jobs = [], []

    for unit, constants_, text in units:
        code, bindings = translate(text, groups)
        (work / f"{unit}.slang").write_text(prelude + constants_ + code)

        for key, (entry, group, bound) in bindings.items():
            jobs.append((unit, key, entry))
            manifest.append(" ".join([key, entry, "x".join(map(str, group))] + [f"{b}:{k}" for b, k in bound]))

    (work / "volume.slang").write_text(prelude + (ROOT / "Vulkan/volume.slang").read_text())
    jobs.append(("volume", "halveVolume", "halveVolume"))
    manifest.append("halveVolume halveVolume 8x8x4 16:t3 17:w3")

    def compile(job):
        unit, key, entry = job
        r = subprocess.run([SLANGC, work / f"{unit}.slang", f"-DK_{key}", "-entry", entry, "-target", "spirv", "-profile", "spirv_1_5", "-fvk-use-scalar-layout", "-fvk-use-entrypoint-name",
                            "-fp-mode", "fast", "-O2", "-Wno-30081", "-o", OUT / f"{key}.spv"], capture_output=True, text=True)
        return key, r.returncode, r.stdout + r.stderr

    bad = 0

    with concurrent.futures.ThreadPoolExecutor() as pool:
        for key, code, said in pool.map(compile, jobs):
            if code != 0:
                bad += 1
                print(f"── {key}\n" + "\n".join(said.splitlines()[:40]))

    if bad: fail(f"{bad} of {len(jobs)} kernels didn't compile")

    manifest.append("constants " + " ".join(names + tables))
    (OUT / "kernels.txt").write_text("\n".join(manifest) + "\n")
    print(f"{len(jobs)} kernels, {sum(f.stat().st_size for f in OUT.glob('*.spv')) // 1024} KB")


if __name__ == "__main__": build()
