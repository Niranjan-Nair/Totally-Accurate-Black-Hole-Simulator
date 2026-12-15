// Vulkan's own, with no like among the Metal files: a level of a volume from the one before it, averaged 2 × 2 × 2 (or over all that is
// left of a side, where it is odd). Scaling the image instead is the driver's to do, and MoltenVK's takes one slice for the whole depth.
[[vk::binding(16, 0)]] Texture3D<float4> finer;
[[vk::binding(17, 0)]] [format("unknown")] RWTexture3D<float4> coarser;

[shader("compute")]
[numthreads(8, 8, 4)]
void halveVolume(uint3 id : SV_DispatchThreadID) {
    uint3 size = coarser.size_();
    if (any(id >= size)) return;

    uint3 n = finer.size_() / size;
    float4 sum = 0.0;

    for (uint z = 0; z < n.z; z++) {
        for (uint y = 0; y < n.y; y++) {
            for (uint x = 0; x < n.x; x++) sum += finer.rd_(id * n + uint3(x, y, z), 0);
        }
    }

    coarser.wr_(sum / float(n.x * n.y * n.z), id);
}
