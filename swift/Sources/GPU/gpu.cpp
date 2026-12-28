// The GPU, over Vulkan 1.3: buffers, textures, pipelines and commands (see gpu.h).
// Every image stays in the GENERAL layout and every command waits for all before it, as Metal's compute encoders do by default:
// the renderer's stages each need the last one's results, so there is nothing to overlap.
#include "vulkan_api.h"
#include "vk_mem_alloc.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>
#include <sstream>
#include <vector>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#else
#include <dlfcn.h>
#endif

#define VK_DEFINE(name) PFN_##name name = nullptr;
PFN_vkGetInstanceProcAddr vkGetInstanceProcAddr = nullptr;
VK_GLOBAL(VK_DEFINE) VK_ALL(VK_DEFINE) VK_WINDOW(VK_DEFINE)

Gpu gpu;
static VmaAllocator allocator;
static VkSampler samplers[6];
static std::mutex queueLock, poolLock;
static bool bc4 = false;

struct GpuBuffer { VkBuffer buffer; VmaAllocation memory; void *mapped; size_t length; };
struct GpuTexture { VkImage image; VmaAllocation memory; VkImageView sampled, written; VkFormat format; int width, height, depth, mips; bool volume; std::vector<GpuTexture *> levels; };   // levels: each on its own, for gpu_volume_levels
struct Binding { uint32_t at; char kind; bool volume; };   // kind: u, s, t or w
struct GpuPipeline { VkPipeline pipeline; VkPipelineLayout layout; VkDescriptorSetLayout set; std::vector<Binding> bindings; VkShaderStageFlags stages; };
struct GpuCommands {
    VkCommandPool pool; VkCommandBuffer buffer; VkFence fence; VkQueryPool stamps;
    std::vector<VkDescriptorPool> sets; size_t setsUsed = 0;
    std::vector<GpuBuffer *> arenas; size_t arena = 0, filled = 0;
    bool submitted = false;
};
static std::vector<GpuCommands *> spareCommands;
static GpuBuffer *nothing;                                        // what an unused binding is given
static GpuTexture *nothing2, *nothing3;

static const uint32_t TEXTURES = 16, SAMPLERS = 32;               // (as scripts/vulkan-shaders.py numbers them)
static const size_t ARENA = 1 << 20;

bool gpu_fail(const std::string &why) { gpu.error = why; return false; }
const char *gpu_error(void) { return gpu.error.c_str(); }
const char *gpu_name(void) { return gpu.name.c_str(); }
bool gpu_has_bc4(void) { return bc4; }

/// What can't go on: a lost device, or no memory left. The log says where
static void check(VkResult r, const char *what) {
    if (r >= 0) return;
    fprintf(stderr, "Vulkan: %s failed (%d)%s\n", what, int(r), r == VK_ERROR_DEVICE_LOST ? ": the GPU stopped responding" : r == VK_ERROR_OUT_OF_DEVICE_MEMORY ? ": out of GPU memory" : "");
    fflush(stderr);
    dialog_message("The GPU failed", r == VK_ERROR_DEVICE_LOST ? "The graphics driver stopped responding." : r == VK_ERROR_OUT_OF_DEVICE_MEMORY ? "There isn't enough graphics memory. Try a lower resolution limit." : what);
    _Exit(1);
}

// ── starting ──
static bool load() {
#ifdef _WIN32
    HMODULE lib = LoadLibraryA("vulkan-1.dll");
    if (lib) vkGetInstanceProcAddr = (PFN_vkGetInstanceProcAddr)(void *)GetProcAddress(lib, "vkGetInstanceProcAddr");
#else
    const char *asked = getenv("BH_VULKAN_LIB");
    for (const char *name : { asked, "libvulkan.so.1", "libvulkan.1.dylib", "libMoltenVK.dylib" }) {
        void *lib = name ? dlopen(name, RTLD_NOW | RTLD_LOCAL) : nullptr;
        if (lib) vkGetInstanceProcAddr = (PFN_vkGetInstanceProcAddr)dlsym(lib, "vkGetInstanceProcAddr");
        if (vkGetInstanceProcAddr) break;
    }
#endif
    if (!vkGetInstanceProcAddr) return gpu_fail("Vulkan isn't installed. It comes with the graphics driver: update it from NVIDIA, AMD or Intel.");
#define VK_FIND(name) name = (PFN_##name)vkGetInstanceProcAddr(nullptr, #name);
    VK_GLOBAL(VK_FIND)
    return true;
}

/// Why a GPU can't be used, or nothing if it can
static std::string lacking(VkPhysicalDevice p) {
    VkPhysicalDeviceProperties props;
    vkGetPhysicalDeviceProperties(p, &props);
    if (props.apiVersion < VK_API_VERSION_1_3) return "its driver has no Vulkan 1.3";

    VkPhysicalDeviceVulkan13Features f3 = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES };
    VkPhysicalDeviceVulkan12Features f2 = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, &f3 };
    VkPhysicalDeviceVulkan11Features f1 = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, &f2 };
    VkPhysicalDeviceFeatures2 f = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, &f1 };
    vkGetPhysicalDeviceFeatures2(p, &f);

    std::string no;
    auto need = [&](VkBool32 has, const char *what) { if (!has) no += (no.empty() ? "it has no " : ", ") + std::string(what); };
    need(f.features.shaderInt16, "16-bit integers");
    need(f2.shaderFloat16, "16-bit floats");
    need(f1.storageBuffer16BitAccess && f1.uniformAndStorageBuffer16BitAccess, "16-bit storage");
    need(f2.storageBuffer8BitAccess && f2.uniformAndStorageBuffer8BitAccess && f2.shaderInt8, "8-bit storage");
    need(f2.scalarBlockLayout, "scalar block layout");
    need(f3.dynamicRendering, "dynamic rendering");
    need(f.features.shaderStorageImageReadWithoutFormat && f.features.shaderStorageImageWriteWithoutFormat, "untyped images");
    return no;
}

bool gpu_start(void) {
    if (gpu.device) return true;
    if (!load()) return false;

    uint32_t n = 0;
    vkEnumerateInstanceExtensionProperties(nullptr, &n, nullptr);
    std::vector<VkExtensionProperties> has(n);
    vkEnumerateInstanceExtensionProperties(nullptr, &n, has.data());

    std::vector<const char *> want;
    VkInstanceCreateFlags flags = 0;
    for (auto &e : has) {
        for (const char *x : { "VK_KHR_surface", "VK_KHR_win32_surface", "VK_EXT_metal_surface", "VK_KHR_xcb_surface" }) if (!strcmp(e.extensionName, x)) want.push_back(x);
        if (!strcmp(e.extensionName, "VK_KHR_portability_enumeration")) { want.push_back("VK_KHR_portability_enumeration"); flags |= VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR; }
    }

    // BH_VALIDATE=1: Vulkan's own checks, if its SDK is there
    std::vector<const char *> layers;
    if (getenv("BH_VALIDATE")) {
        vkEnumerateInstanceLayerProperties(&n, nullptr);
        std::vector<VkLayerProperties> l(n);
        vkEnumerateInstanceLayerProperties(&n, l.data());
        for (auto &x : l) if (!strcmp(x.layerName, "VK_LAYER_KHRONOS_validation")) layers.push_back("VK_LAYER_KHRONOS_validation");
    }

    VkApplicationInfo app = { VK_STRUCTURE_TYPE_APPLICATION_INFO };
    app.pApplicationName = "Totally Accurate Black Hole Simulator";
    app.apiVersion = VK_API_VERSION_1_3;
    VkInstanceCreateInfo ii = { VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, nullptr, flags, &app, uint32_t(layers.size()), layers.data(), uint32_t(want.size()), want.data() };
    VkResult r = vkCreateInstance(&ii, nullptr, &gpu.instance);
    if (r) return gpu_fail("Vulkan wouldn't start (" + std::to_string(r) + "). Updating the graphics driver may help.");

#define VK_GET(name) name = (PFN_##name)vkGetInstanceProcAddr(gpu.instance, #name);
    VK_ALL(VK_GET) VK_WINDOW(VK_GET)

    vkEnumeratePhysicalDevices(gpu.instance, &n, nullptr);
    std::vector<VkPhysicalDevice> all(n);
    vkEnumeratePhysicalDevices(gpu.instance, &n, all.data());

    // the one in a slot over the one in the processor, then the one with more memory of its own
    std::string why;
    double best = -1;
    const char *pick = getenv("BH_GPU");   // (part of its name: to choose another)
    for (auto p : all) {
        VkPhysicalDeviceProperties props;
        vkGetPhysicalDeviceProperties(p, &props);
        std::string no = lacking(p);
        if (!no.empty()) { why += std::string("\n") + props.deviceName + ": " + no; continue; }

        VkPhysicalDeviceMemoryProperties m;
        vkGetPhysicalDeviceMemoryProperties(p, &m);
        double memory = 0;
        for (uint32_t i = 0; i < m.memoryHeapCount; i++) if (m.memoryHeaps[i].flags & VK_MEMORY_HEAP_DEVICE_LOCAL_BIT) memory = std::max(memory, double(m.memoryHeaps[i].size));
        double score = memory / 1e12 + (props.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU ? 2 : props.deviceType == VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU ? 1 : 0);
        if (pick && strstr(props.deviceName, pick)) score += 10;
        if (score > best) { best = score; gpu.physical = p; gpu.name = props.deviceName; gpu.tick = props.limits.timestampPeriod * 1e-9; gpu.uniformAlign = std::max<size_t>(std::max(props.limits.minUniformBufferOffsetAlignment, props.limits.minStorageBufferOffsetAlignment), 64); }
    }
    if (!gpu.physical) return gpu_fail("No graphics card here can run this." + why);

    vkGetPhysicalDeviceQueueFamilyProperties(gpu.physical, &n, nullptr);
    std::vector<VkQueueFamilyProperties> families(n);
    vkGetPhysicalDeviceQueueFamilyProperties(gpu.physical, &n, families.data());
    bool found = false;
    for (uint32_t i = 0; i < n && !found; i++) if ((families[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) && (families[i].queueFlags & VK_QUEUE_COMPUTE_BIT)) { gpu.family = i; gpu.stampBits = families[i].timestampValidBits; found = true; }
    if (!found) return gpu_fail(gpu.name + " has no queue for both graphics and compute.");

    vkEnumerateDeviceExtensionProperties(gpu.physical, nullptr, &n, nullptr);
    std::vector<VkExtensionProperties> dhas(n);
    vkEnumerateDeviceExtensionProperties(gpu.physical, nullptr, &n, dhas.data());
    std::vector<const char *> dwant;
    for (auto &e : dhas) {
        if (!strcmp(e.extensionName, "VK_KHR_swapchain")) { dwant.push_back("VK_KHR_swapchain"); gpu.windows = true; }
        if (!strcmp(e.extensionName, "VK_KHR_portability_subset")) dwant.push_back("VK_KHR_portability_subset");
    }

    VkPhysicalDeviceFeatures2 can = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2 };
    vkGetPhysicalDeviceFeatures2(gpu.physical, &can);
    VkPhysicalDeviceVulkan13Features f3 = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES };
    f3.dynamicRendering = VK_TRUE;
    VkPhysicalDeviceVulkan12Features f2 = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, &f3 };
    f2.shaderFloat16 = f2.shaderInt8 = f2.storageBuffer8BitAccess = f2.uniformAndStorageBuffer8BitAccess = f2.scalarBlockLayout = VK_TRUE;
    VkPhysicalDeviceVulkan11Features f1 = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, &f2 };
    f1.storageBuffer16BitAccess = f1.uniformAndStorageBuffer16BitAccess = VK_TRUE;
    VkPhysicalDeviceFeatures2 f = { VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, &f1 };
    f.features.shaderInt16 = f.features.shaderStorageImageReadWithoutFormat = f.features.shaderStorageImageWriteWithoutFormat = VK_TRUE;
    f.features.textureCompressionBC = can.features.textureCompressionBC;

    float one = 1;
    VkDeviceQueueCreateInfo qi = { VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, nullptr, 0, gpu.family, 1, &one };
    VkDeviceCreateInfo di = { VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, &f, 0, 1, &qi, 0, nullptr, uint32_t(dwant.size()), dwant.data(), nullptr };
    r = vkCreateDevice(gpu.physical, &di, nullptr, &gpu.device);
    if (r) return gpu_fail(gpu.name + " wouldn't start (" + std::to_string(r) + ").");
    vkGetDeviceQueue(gpu.device, gpu.family, 0, &gpu.queue);

    VkImageFormatProperties ifp;
    bc4 = can.features.textureCompressionBC && vkGetPhysicalDeviceImageFormatProperties(gpu.physical, VK_FORMAT_BC4_SNORM_BLOCK, VK_IMAGE_TYPE_3D, VK_IMAGE_TILING_OPTIMAL,
        VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT, 0, &ifp) == VK_SUCCESS;

    VmaVulkanFunctions vf = {};
    vf.vkGetInstanceProcAddr = vkGetInstanceProcAddr;
    vf.vkGetDeviceProcAddr = vkGetDeviceProcAddr;
    VmaAllocatorCreateInfo ai = {};
    ai.physicalDevice = gpu.physical;
    ai.device = gpu.device;
    ai.instance = gpu.instance;
    ai.pVulkanFunctions = &vf;
    ai.vulkanApiVersion = VK_API_VERSION_1_3;
    if (vmaCreateAllocator(&ai, &allocator)) return gpu_fail("No graphics memory.");

    // in the order of Vulkan/metal.slang: (between mip levels, u, v and w past the edges)
    const auto R = VK_SAMPLER_ADDRESS_MODE_REPEAT, C = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
    const struct { VkSamplerMipmapMode mip; VkSamplerAddressMode u, v, w; } kinds[6] = { { VK_SAMPLER_MIPMAP_MODE_LINEAR, R, R, R }, { VK_SAMPLER_MIPMAP_MODE_NEAREST, R, R, R },
        { VK_SAMPLER_MIPMAP_MODE_LINEAR, R, C, C }, { VK_SAMPLER_MIPMAP_MODE_LINEAR, C, R, C }, { VK_SAMPLER_MIPMAP_MODE_LINEAR, C, C, C },
        { VK_SAMPLER_MIPMAP_MODE_LINEAR, C, C, R } };
    for (int i = 0; i < 6; i++) {
        VkSamplerCreateInfo si = { VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO };
        si.magFilter = si.minFilter = VK_FILTER_LINEAR;
        si.mipmapMode = kinds[i].mip;
        si.addressModeU = kinds[i].u; si.addressModeV = kinds[i].v; si.addressModeW = kinds[i].w;
        si.maxLod = VK_LOD_CLAMP_NONE;
        check(vkCreateSampler(gpu.device, &si, nullptr, &samplers[i]), "a sampler");
    }

    nothing = gpu_buffer(65536, false);
    nothing2 = gpu_texture(GPU_RGBA16_FLOAT, 1, 1, 0, 1, true, false);
    nothing3 = gpu_texture(GPU_RGBA16_FLOAT, 1, 1, 1, 1, true, false);
    return true;
}

uint64_t gpu_allocated(void) {
    VmaTotalStatistics s;
    vmaCalculateStatistics(allocator, &s);
    return s.total.statistics.allocationBytes;
}

// ── buffers and textures ──
GpuBuffer *gpu_buffer(size_t length, bool shared) {
    auto b = new GpuBuffer{};
    b->length = std::max<size_t>(length, 16);
    VkBufferCreateInfo bi = { VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO };
    bi.size = (b->length + 3) / 4 * 4;
    bi.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT;
    VmaAllocationCreateInfo ai = {};
    ai.usage = shared ? VMA_MEMORY_USAGE_AUTO_PREFER_HOST : VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
    if (shared) {   // (cached: the app reads them back; coherent, so nothing has to be flushed)
        ai.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_RANDOM_BIT | VMA_ALLOCATION_CREATE_MAPPED_BIT;
        ai.requiredFlags = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    }
    VmaAllocationInfo info = {};
    check(vmaCreateBuffer(allocator, &bi, &ai, &b->buffer, &b->memory, &info), "a buffer");
    b->mapped = info.pMappedData;
    return b;
}
void *gpu_buffer_contents(GpuBuffer *b) { return b->mapped; }
void gpu_buffer_free(GpuBuffer *b) { if (!b) return; vmaDestroyBuffer(allocator, b->buffer, b->memory); delete b; }

static VkImageView view(VkImage image, VkFormat format, bool volume, int mips, VkImageUsageFlags usage, int first = 0) {
    VkImageViewUsageCreateInfo u = { VK_STRUCTURE_TYPE_IMAGE_VIEW_USAGE_CREATE_INFO, nullptr, usage };
    VkImageViewCreateInfo vi = { VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, &u };
    vi.image = image;
    vi.viewType = volume ? VK_IMAGE_VIEW_TYPE_3D : VK_IMAGE_VIEW_TYPE_2D;
    vi.format = format;
    vi.subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, uint32_t(first), uint32_t(mips), 0, 1 };
    VkImageView v;
    check(vkCreateImageView(gpu.device, &vi, nullptr, &v), "an image view");
    return v;
}

GpuTexture *gpu_texture(GpuFormat format, int width, int height, int depth, int mips, bool writable, bool target) {
    static const VkFormat formats[] = { VK_FORMAT_R8_SNORM, VK_FORMAT_R8G8_UNORM, VK_FORMAT_R8G8B8A8_SRGB, VK_FORMAT_B8G8R8A8_UNORM, VK_FORMAT_R16_SFLOAT, VK_FORMAT_R16G16_SFLOAT,
                                        VK_FORMAT_R16G16B16A16_SFLOAT, VK_FORMAT_R32G32B32A32_SFLOAT, VK_FORMAT_BC4_SNORM_BLOCK };
    auto t = new GpuTexture{};
    t->format = formats[format];
    t->width = width; t->height = height; t->depth = std::max(depth, 1); t->mips = mips; t->volume = depth > 0;

    VkImageCreateInfo ii = { VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO };
    ii.imageType = t->volume ? VK_IMAGE_TYPE_3D : VK_IMAGE_TYPE_2D;
    ii.format = t->format;
    ii.extent = { uint32_t(width), uint32_t(height), uint32_t(t->depth) };
    ii.mipLevels = uint32_t(mips);
    ii.arrayLayers = 1;
    ii.samples = VK_SAMPLE_COUNT_1_BIT;
    ii.tiling = VK_IMAGE_TILING_OPTIMAL;
    ii.usage = VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT | (format == GPU_BC4_SNORM ? 0 : VK_IMAGE_USAGE_TRANSFER_SRC_BIT);
    if (writable) ii.usage |= VK_IMAGE_USAGE_STORAGE_BIT;
    if (target) ii.usage |= VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
    ii.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;

    VmaAllocationCreateInfo ai = {};
    ai.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
    check(vmaCreateImage(allocator, &ii, &ai, &t->image, &t->memory, nullptr), "a texture");
    t->sampled = view(t->image, t->format, t->volume, mips, VK_IMAGE_USAGE_SAMPLED_BIT);
    if (writable || target) t->written = view(t->image, t->format, t->volume, 1, ii.usage & (VK_IMAGE_USAGE_STORAGE_BIT | VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT));

    if (t->volume && writable && mips > 1) for (int m = 0; m < mips; m++) {
        auto l = new GpuTexture{};
        l->image = t->image; l->format = t->format; l->volume = true; l->mips = 1;
        l->sampled = view(t->image, t->format, true, 1, VK_IMAGE_USAGE_SAMPLED_BIT, m);
        l->written = view(t->image, t->format, true, 1, VK_IMAGE_USAGE_STORAGE_BIT, m);
        t->levels.push_back(l);
    }

    // into the layout it stays in, at once, so that commands can be recorded on any thread
    auto c = gpu_commands();
    gpu_image_barrier(c->buffer, t->image, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL);
    gpu_submit(c);
    double a, b;
    gpu_wait(c, &a, &b);
    gpu_commands_free(c);
    return t;
}

void gpu_texture_free(GpuTexture *t) {
    if (!t) return;
    vkDestroyImageView(gpu.device, t->sampled, nullptr);
    if (t->written) vkDestroyImageView(gpu.device, t->written, nullptr);
    for (auto l : t->levels) { vkDestroyImageView(gpu.device, l->sampled, nullptr); vkDestroyImageView(gpu.device, l->written, nullptr); delete l; }
    vmaDestroyImage(allocator, t->image, t->memory);
    delete t;
}

// ── pipelines ──
static GpuPipeline *layout(const char *text, VkShaderStageFlags stages) {
    auto p = new GpuPipeline{};
    p->stages = stages;
    std::istringstream in(text);
    std::string word;
    std::vector<VkDescriptorSetLayoutBinding> b;

    while (in >> word) {   // "16:t3"
        auto colon = word.find(':');
        Binding x = { uint32_t(std::stoi(word.substr(0, colon))), word[colon + 1], word.size() > colon + 2 && word[colon + 2] == '3' };
        auto type = x.kind == 'u' ? VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER : x.kind == 's' ? VK_DESCRIPTOR_TYPE_STORAGE_BUFFER : x.kind == 't' ? VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE : VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
        b.push_back({ x.at, type, 1, stages, nullptr });
        p->bindings.push_back(x);
    }
    for (uint32_t i = 0; i < 6; i++) b.push_back({ SAMPLERS + i, VK_DESCRIPTOR_TYPE_SAMPLER, 1, stages, &samplers[i] });

    VkDescriptorSetLayoutCreateInfo si = { VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO, nullptr, 0, uint32_t(b.size()), b.data() };
    check(vkCreateDescriptorSetLayout(gpu.device, &si, nullptr, &p->set), "a descriptor layout");
    VkPushConstantRange push = { stages, 0, 12 };
    VkPipelineLayoutCreateInfo li = { VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO, nullptr, 0, 1, &p->set, 1, &push };
    check(vkCreatePipelineLayout(gpu.device, &li, nullptr, &p->layout), "a pipeline layout");
    return p;
}

static VkShaderModule module(const void *code, size_t length) {
    std::vector<uint32_t> words(length / 4);   // (aligned)
    memcpy(words.data(), code, words.size() * 4);
    VkShaderModuleCreateInfo mi = { VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, nullptr, 0, words.size() * 4, words.data() };
    VkShaderModule m = VK_NULL_HANDLE;
    vkCreateShaderModule(gpu.device, &mi, nullptr, &m);
    return m;
}

GpuPipeline *gpu_compute_pipeline(const void *spirv, size_t length, const char *entry, const char *bindings, const float *constants, int count) {
    VkShaderModule m = module(spirv, length);
    if (!m) { gpu_fail(std::string(entry) + ": the driver didn't take its code"); return nullptr; }

    auto p = layout(bindings, VK_SHADER_STAGE_COMPUTE_BIT);
    std::vector<VkSpecializationMapEntry> map;
    for (int i = 0; i < count; i++) map.push_back({ uint32_t(i), uint32_t(i * 4), 4 });
    VkSpecializationInfo sp = { uint32_t(map.size()), map.data(), size_t(count) * 4, constants };
    VkComputePipelineCreateInfo ci = { VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO };
    ci.stage = { VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, nullptr, 0, VK_SHADER_STAGE_COMPUTE_BIT, m, entry, &sp };
    ci.layout = p->layout;
    VkResult r = vkCreateComputePipelines(gpu.device, VK_NULL_HANDLE, 1, &ci, nullptr, &p->pipeline);
    vkDestroyShaderModule(gpu.device, m, nullptr);
    if (r) { gpu_fail(std::string(entry) + ": the driver couldn't compile it (" + std::to_string(r) + ")"); gpu_pipeline_free(p); return nullptr; }
    return p;
}

GpuPipeline *gpu_present_pipeline(const void *vertex, size_t vertexLength, const void *fragment, size_t fragmentLength, const char *bindings) {
    VkShaderModule v = module(vertex, vertexLength), f = module(fragment, fragmentLength);
    if (!v || !f) { gpu_fail("present: the driver didn't take its code"); return nullptr; }

    auto p = layout(bindings, VK_SHADER_STAGE_FRAGMENT_BIT);
    VkPipelineShaderStageCreateInfo stages[2] = { { VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, nullptr, 0, VK_SHADER_STAGE_VERTEX_BIT, v, "fullscreen", nullptr },
                                                  { VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, nullptr, 0, VK_SHADER_STAGE_FRAGMENT_BIT, f, "present", nullptr } };
    VkPipelineVertexInputStateCreateInfo vi = { VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO };
    VkPipelineInputAssemblyStateCreateInfo ia = { VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO, nullptr, 0, VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST };
    VkPipelineViewportStateCreateInfo vp = { VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO, nullptr, 0, 1, nullptr, 1, nullptr };
    VkPipelineRasterizationStateCreateInfo rs = { VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO };
    rs.lineWidth = 1;
    VkPipelineMultisampleStateCreateInfo ms = { VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO };
    ms.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT;
    VkPipelineColorBlendAttachmentState ba = {};
    ba.colorWriteMask = 15;
    VkPipelineColorBlendStateCreateInfo cb = { VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO };
    cb.attachmentCount = 1;
    cb.pAttachments = &ba;
    VkDynamicState dynamic[2] = { VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR };
    VkPipelineDynamicStateCreateInfo dy = { VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO, nullptr, 0, 2, dynamic };
    VkFormat format = VK_FORMAT_B8G8R8A8_UNORM;
    VkPipelineRenderingCreateInfo ri = { VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO, nullptr, 0, 1, &format };
    VkGraphicsPipelineCreateInfo gi = { VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO, &ri };
    gi.stageCount = 2; gi.pStages = stages; gi.pVertexInputState = &vi; gi.pInputAssemblyState = &ia; gi.pViewportState = &vp; gi.pRasterizationState = &rs;
    gi.pMultisampleState = &ms; gi.pColorBlendState = &cb; gi.pDynamicState = &dy; gi.layout = p->layout;
    VkResult r = vkCreateGraphicsPipelines(gpu.device, VK_NULL_HANDLE, 1, &gi, nullptr, &p->pipeline);
    vkDestroyShaderModule(gpu.device, v, nullptr);
    vkDestroyShaderModule(gpu.device, f, nullptr);
    if (r) { gpu_fail("present: the driver couldn't compile it (" + std::to_string(r) + ")"); gpu_pipeline_free(p); return nullptr; }
    return p;
}

void gpu_pipeline_free(GpuPipeline *p) {
    if (!p) return;
    if (p->pipeline) vkDestroyPipeline(gpu.device, p->pipeline, nullptr);
    vkDestroyPipelineLayout(gpu.device, p->layout, nullptr);
    vkDestroyDescriptorSetLayout(gpu.device, p->set, nullptr);
    delete p;
}

// ── commands ──
void gpu_barrier(VkCommandBuffer c) {
    VkMemoryBarrier m = { VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr, VK_ACCESS_MEMORY_WRITE_BIT, VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT };
    vkCmdPipelineBarrier(c, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 1, &m, 0, nullptr, 0, nullptr);
}
void gpu_image_barrier(VkCommandBuffer c, VkImage image, VkImageLayout from, VkImageLayout to) {
    VkImageMemoryBarrier m = { VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, nullptr, VK_ACCESS_MEMORY_WRITE_BIT, VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT, from, to,
                               VK_QUEUE_FAMILY_IGNORED, VK_QUEUE_FAMILY_IGNORED, image, { VK_IMAGE_ASPECT_COLOR_BIT, 0, VK_REMAINING_MIP_LEVELS, 0, 1 } };
    vkCmdPipelineBarrier(c, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0, nullptr, 0, nullptr, 1, &m);
}
VkCommandBuffer gpu_command_buffer(GpuCommands *c) { return c->buffer; }

GpuCommands *gpu_commands(void) {
    GpuCommands *c = nullptr;
    {
        std::lock_guard<std::mutex> l(poolLock);
        if (!spareCommands.empty()) { c = spareCommands.back(); spareCommands.pop_back(); }
    }

    if (!c) {
        c = new GpuCommands{};
        VkCommandPoolCreateInfo pi = { VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, nullptr, VK_COMMAND_POOL_CREATE_TRANSIENT_BIT, gpu.family };
        check(vkCreateCommandPool(gpu.device, &pi, nullptr, &c->pool), "a command pool");
        VkCommandBufferAllocateInfo ai = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, nullptr, c->pool, VK_COMMAND_BUFFER_LEVEL_PRIMARY, 1 };
        check(vkAllocateCommandBuffers(gpu.device, &ai, &c->buffer), "a command buffer");
        VkFenceCreateInfo fi = { VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
        check(vkCreateFence(gpu.device, &fi, nullptr, &c->fence), "a fence");
        VkQueryPoolCreateInfo qi = { VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, nullptr, 0, VK_QUERY_TYPE_TIMESTAMP, 2 };
        check(vkCreateQueryPool(gpu.device, &qi, nullptr, &c->stamps), "a query pool");
    }

    VkCommandBufferBeginInfo bi = { VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, nullptr, VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT };
    check(vkBeginCommandBuffer(c->buffer, &bi), "recording");
    vkCmdResetQueryPool(c->buffer, c->stamps, 0, 2);
    gpu_barrier(c->buffer);   // (after everything submitted before)
    vkCmdWriteTimestamp(c->buffer, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, c->stamps, 0);
    return c;
}

void gpu_upload(GpuCommands *c, const void *bytes, size_t length, GpuBuffer **buffer, size_t *offset) {
    size_t need = (length + gpu.uniformAlign - 1) / gpu.uniformAlign * gpu.uniformAlign;
    while (c->arena < c->arenas.size() && c->filled + need > c->arenas[c->arena]->length) { c->arena++; c->filled = 0; }
    if (c->arena == c->arenas.size()) { c->arenas.push_back(gpu_buffer(std::max(ARENA, need), true)); c->filled = 0; }

    GpuBuffer *b = c->arenas[c->arena];
    memcpy((char *)b->mapped + c->filled, bytes, length);
    *buffer = b;
    *offset = c->filled;
    c->filled += need;
}

static VkDescriptorSet bound(GpuCommands *c, GpuPipeline *p, const GpuBound *with) {
    VkDescriptorSet set = VK_NULL_HANDLE;

    while (!set) {
        if (c->setsUsed == c->sets.size()) {
            VkDescriptorPoolSize sizes[5] = { { VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, 512 }, { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 2048 }, { VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, 2048 },
                                              { VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, 512 }, { VK_DESCRIPTOR_TYPE_SAMPLER, 1280 } };
            VkDescriptorPoolCreateInfo pi = { VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, nullptr, 0, 256, 5, sizes };
            VkDescriptorPool pool;
            check(vkCreateDescriptorPool(gpu.device, &pi, nullptr, &pool), "a descriptor pool");
            c->sets.push_back(pool);
        }
        VkDescriptorSetAllocateInfo ai = { VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO, nullptr, c->sets[c->setsUsed], 1, &p->set };
        if (vkAllocateDescriptorSets(gpu.device, &ai, &set)) { set = VK_NULL_HANDLE; c->setsUsed++; }
    }

    VkWriteDescriptorSet writes[32];
    VkDescriptorBufferInfo buffers[32];
    VkDescriptorImageInfo images[32];
    uint32_t n = 0;

    for (auto &b : p->bindings) {
        writes[n] = { VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, nullptr, set, b.at, 0, 1 };
        if (b.at < TEXTURES) {
            GpuBuffer *x = with->buffers[b.at];
            size_t at = x ? with->offsets[b.at] : 0;
            if (!x) x = nothing;
            buffers[n] = { x->buffer, at, b.kind == 'u' ? std::min<VkDeviceSize>(65536, x->length - at) : VK_WHOLE_SIZE };
            writes[n].descriptorType = b.kind == 'u' ? VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER : VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
            writes[n].pBufferInfo = &buffers[n];
        } else {
            GpuTexture *x = with->textures[b.at - TEXTURES];
            if (!x || x->volume != b.volume || (b.kind == 'w' && !x->written)) x = b.volume ? nothing3 : nothing2;   // (the app leaves what a kernel won't read unset, or set to another)
            images[n] = { VK_NULL_HANDLE, b.kind == 'w' ? x->written : x->sampled, VK_IMAGE_LAYOUT_GENERAL };
            writes[n].descriptorType = b.kind == 'w' ? VK_DESCRIPTOR_TYPE_STORAGE_IMAGE : VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
            writes[n].pImageInfo = &images[n];
        }
        n++;
    }

    vkUpdateDescriptorSets(gpu.device, n, writes, 0, nullptr);
    return set;
}

void gpu_dispatch(GpuCommands *c, GpuPipeline *p, const GpuBound *with, const uint32_t groups[3], const uint32_t threads[3]) {
    VkDescriptorSet set = bound(c, p, with);
    vkCmdBindPipeline(c->buffer, VK_PIPELINE_BIND_POINT_COMPUTE, p->pipeline);
    vkCmdBindDescriptorSets(c->buffer, VK_PIPELINE_BIND_POINT_COMPUTE, p->layout, 0, 1, &set, 0, nullptr);
    vkCmdPushConstants(c->buffer, p->layout, p->stages, 0, 12, threads);
    vkCmdDispatch(c->buffer, groups[0], groups[1], groups[2]);
    gpu_barrier(c->buffer);
}

void gpu_fill(GpuCommands *c, GpuBuffer *b, size_t offset, size_t length, uint32_t value) { vkCmdFillBuffer(c->buffer, b->buffer, offset, length, value); gpu_barrier(c->buffer); }

void gpu_copy_buffer(GpuCommands *c, GpuBuffer *from, size_t fromOffset, GpuBuffer *to, size_t toOffset, size_t length) {
    VkBufferCopy r = { fromOffset, toOffset, length };
    vkCmdCopyBuffer(c->buffer, from->buffer, to->buffer, 1, &r);
    gpu_barrier(c->buffer);
}

static VkBufferImageCopy region(size_t offset, int rowTexels, int imageRows, int mip, int width, int height, int depth) {
    return { offset, uint32_t(rowTexels), uint32_t(imageRows), { VK_IMAGE_ASPECT_COLOR_BIT, uint32_t(mip), 0, 1 }, { 0, 0, 0 }, { uint32_t(width), uint32_t(height), uint32_t(depth) } };
}
void gpu_copy_to_texture(GpuCommands *c, GpuBuffer *b, size_t offset, int rowTexels, int imageRows, GpuTexture *t, int mip, int width, int height, int depth) {
    VkBufferImageCopy r = region(offset, rowTexels, imageRows, mip, width, height, depth);
    vkCmdCopyBufferToImage(c->buffer, b->buffer, t->image, VK_IMAGE_LAYOUT_GENERAL, 1, &r);
    gpu_barrier(c->buffer);
}
void gpu_copy_from_texture(GpuCommands *c, GpuTexture *t, int mip, int width, int height, int depth, GpuBuffer *b, size_t offset) {
    VkBufferImageCopy r = region(offset, 0, 0, mip, width, height, depth);
    vkCmdCopyImageToBuffer(c->buffer, t->image, VK_IMAGE_LAYOUT_GENERAL, b->buffer, 1, &r);
    gpu_barrier(c->buffer);
}
void gpu_copy_texture(GpuCommands *c, GpuTexture *from, GpuTexture *to) {
    VkImageCopy r = { { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 }, {}, { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 }, {}, { uint32_t(from->width), uint32_t(from->height), uint32_t(from->depth) } };
    vkCmdCopyImage(c->buffer, from->image, VK_IMAGE_LAYOUT_GENERAL, to->image, VK_IMAGE_LAYOUT_GENERAL, 1, &r);
    gpu_barrier(c->buffer);
}

void gpu_mipmaps(GpuCommands *c, GpuTexture *t) {   // (a picture's: each the last, averaged 2 by 2)
    auto half = [](int n, int level) { return int32_t(std::max(n >> level, 1)); };
    for (int m = 1; m < t->mips; m++) {
        VkImageBlit b = {};
        b.srcSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, uint32_t(m - 1), 0, 1 };
        b.dstSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, uint32_t(m), 0, 1 };
        b.srcOffsets[1] = { half(t->width, m - 1), half(t->height, m - 1), half(t->depth, m - 1) };
        b.dstOffsets[1] = { half(t->width, m), half(t->height, m), half(t->depth, m) };
        vkCmdBlitImage(c->buffer, t->image, VK_IMAGE_LAYOUT_GENERAL, t->image, VK_IMAGE_LAYOUT_GENERAL, 1, &b, VK_FILTER_LINEAR);
        gpu_barrier(c->buffer);
    }
}

void gpu_volume_levels(GpuCommands *c, GpuTexture *t, GpuPipeline *halve) {
    auto groups = [](int n, int m, int size) { return uint32_t((std::max(n >> m, 1) + size - 1) / size); };
    for (int m = 1; m < int(t->levels.size()); m++) {
        GpuBound b = {};
        b.textures[0] = t->levels[m - 1];
        b.textures[1] = t->levels[m];
        const uint32_t n[3] = { groups(t->width, m, 8), groups(t->height, m, 8), groups(t->depth, m, 4) }, threads[3] = { n[0] * 8, n[1] * 8, n[2] * 4 };
        gpu_dispatch(c, halve, &b, n, threads);
    }
}

// Begins drawing into target (NULL: the window's picture), cleared to colour. False: there is no picture to draw into this frame
static bool begin_pass(GpuCommands *c, GpuTexture *target, const float colour[4], WindowTarget *w) {
    *w = {};
    if (target) *w = { target->image, target->written, uint32_t(target->width), uint32_t(target->height), uint32_t(target->width) };
    else if (!window_target(w)) return false;

    VkRenderingAttachmentInfo at = { VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO };
    at.imageView = w->view;
    at.imageLayout = VK_IMAGE_LAYOUT_GENERAL;
    at.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
    at.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
    for (int i = 0; i < 4; i++) at.clearValue.color.float32[i] = colour[i];
    VkRenderingInfo ri = { VK_STRUCTURE_TYPE_RENDERING_INFO };
    ri.renderArea.extent = { w->width, w->height };
    ri.layerCount = 1;
    ri.colorAttachmentCount = 1;
    ri.pColorAttachments = &at;
    vkCmdBeginRendering(c->buffer, &ri);
    return true;
}

void gpu_clear_pass(GpuCommands *c, GpuTexture *target, float r, float g, float b, float a) {
    const float colour[4] = { r, g, b, a };
    WindowTarget w;
    if (!begin_pass(c, target, colour, &w)) return;
    vkCmdEndRendering(c->buffer);
    gpu_barrier(c->buffer);
}

void gpu_present_pass(GpuCommands *c, GpuPipeline *p, const GpuBound *with, GpuTexture *target) {
    const float none[4] = { 0, 0, 0, 0 };
    WindowTarget w;
    if (!begin_pass(c, target, none, &w)) return;

    VkDescriptorSet set = bound(c, p, with);
    VkViewport vp = { 0, 0, float(w.pictureWidth), float(w.height), 0, 1 };
    VkRect2D sc = { { 0, 0 }, { w.pictureWidth, w.height } };
    vkCmdSetViewport(c->buffer, 0, 1, &vp);
    vkCmdSetScissor(c->buffer, 0, 1, &sc);
    vkCmdBindPipeline(c->buffer, VK_PIPELINE_BIND_POINT_GRAPHICS, p->pipeline);
    vkCmdBindDescriptorSets(c->buffer, VK_PIPELINE_BIND_POINT_GRAPHICS, p->layout, 0, 1, &set, 0, nullptr);
    vkCmdDraw(c->buffer, 3, 1, 0, 0);
    vkCmdEndRendering(c->buffer);
    gpu_barrier(c->buffer);
}

bool gpu_submit_with(GpuCommands *c, VkSemaphore wait, VkSemaphore signal) {
    VkMemoryBarrier m = { VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr, VK_ACCESS_MEMORY_WRITE_BIT, VK_ACCESS_HOST_READ_BIT };   // (for the CPU, once they are done)
    vkCmdPipelineBarrier(c->buffer, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &m, 0, nullptr, 0, nullptr);
    vkCmdWriteTimestamp(c->buffer, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, c->stamps, 1);
    check(vkEndCommandBuffer(c->buffer), "recording");
    VkPipelineStageFlags at = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT;
    VkSubmitInfo si = { VK_STRUCTURE_TYPE_SUBMIT_INFO, nullptr, wait ? 1u : 0u, &wait, &at, 1, &c->buffer, signal ? 1u : 0u, &signal };
    std::lock_guard<std::mutex> l(queueLock);
    check(vkQueueSubmit(gpu.queue, 1, &si, c->fence), "a submission");
    c->submitted = true;
    return true;
}
bool gpu_submit(GpuCommands *c) { return gpu_submit_with(c, VK_NULL_HANDLE, VK_NULL_HANDLE); }
VkResult gpu_queue_present(const VkPresentInfoKHR *p) { std::lock_guard<std::mutex> l(queueLock); return vkQueuePresentKHR(gpu.queue, p); }

bool gpu_wait(GpuCommands *c, double *start, double *end) {
    check(vkWaitForFences(gpu.device, 1, &c->fence, VK_TRUE, UINT64_MAX), "waiting for the GPU");
    uint64_t t[2] = { 0, 0 };
    vkGetQueryPoolResults(gpu.device, c->stamps, 0, 2, sizeof t, t, 8, VK_QUERY_RESULT_64_BIT);
    if (gpu.stampBits < 64) for (auto &x : t) x &= (1ull << gpu.stampBits) - 1;
    *start = double(t[0]) * gpu.tick;
    *end = double(t[1]) * gpu.tick;
    return true;
}

void gpu_commands_free(GpuCommands *c) {   // (kept for the next)
    if (c->submitted) vkResetFences(gpu.device, 1, &c->fence);
    c->submitted = false;
    vkResetCommandPool(gpu.device, c->pool, 0);
    for (auto p : c->sets) vkResetDescriptorPool(gpu.device, p, 0);
    c->setsUsed = 0;
    c->arena = c->filled = 0;
    std::lock_guard<std::mutex> l(poolLock);
    spareCommands.push_back(c);
}

void gpu_idle(void) { std::lock_guard<std::mutex> l(queueLock); if (gpu.device) vkDeviceWaitIdle(gpu.device); }
