// The window: its swap chain, what is typed and dragged in it, and its frames (GLFW and Dear ImGui; see gpu.h).
#include "vulkan_api.h"
#define GLFW_INCLUDE_NONE
#include "GLFW/glfw3.h"
#include "imgui.h"
#include "imgui_impl_glfw.h"
#include "imgui_impl_vulkan.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <dwmapi.h>
#include <mmsystem.h>
#define GLFW_EXPOSE_NATIVE_WIN32
#include "GLFW/glfw3native.h"
#endif

static GLFWwindow *window;
static VkSurfaceKHR surface;
static VkSwapchainKHR chain;
static std::vector<VkImage> images;
static std::vector<VkImageView> views;
static std::vector<VkSemaphore> finished;             // one an image: presenting has no other sign that it is done with one
static const int FRAMES = 4;                          // (more than the app lets run at once)
static VkSemaphore acquired[FRAMES];
static int frame = 0;
static uint32_t image = 0;
static VkExtent2D extent;
static bool stale = true, holding = false;
static double panel = 0, dragX = 0, dragY = 0, lastX = 0, lastY = 0;
static bool dragging = false;
static std::vector<std::pair<int, bool>> typed;
static void (*dropped)(const char *) = nullptr;
static int keptX, keptY, keptW, keptH;
static const char *capture = nullptr;

static void press(GLFWwindow *, int key, int, int action, int mods) {
    if (action == GLFW_PRESS && !ImGui::GetIO().WantTextInput) typed.push_back({ key, (mods & (GLFW_MOD_CONTROL | GLFW_MOD_SUPER)) != 0 });
}
static void mouse(GLFWwindow *w, int button, int action, int) {
    if (button != GLFW_MOUSE_BUTTON_LEFT) return;
    dragging = action == GLFW_PRESS && !ImGui::GetIO().WantCaptureMouse;
    glfwGetCursorPos(w, &lastX, &lastY);
}
static void move(GLFWwindow *, double x, double y) {
    if (dragging) { dragX += x - lastX; dragY += y - lastY; }
    lastX = x; lastY = y;
}
static void drop(GLFWwindow *, int n, const char **paths) { if (n > 0 && dropped) dropped(paths[n - 1]); }

static double dpi() { float x = 1, y = 1; glfwGetWindowContentScale(window, &x, &y); return x; }

/// Pixels a unit of GLFW's window coordinates: 1 on Windows (where they are pixels), the display's scale on macOS
static double density() {
    int w, h, fw, fh;
    glfwGetWindowSize(window, &w, &h);
    glfwGetFramebufferSize(window, &fw, &fh);
    return w > 0 ? double(fw) / w : 1;
}
/// GLFW's units a point of the interface
static double point() { return dpi() / density(); }

static void style(double scale) {
    ImGuiStyle s;
    ImGui::StyleColorsDark(&s);
    s.WindowRounding = 8; s.FrameRounding = 4; s.GrabRounding = 4; s.PopupRounding = 6; s.ScrollbarRounding = 4;
    s.WindowBorderSize = 0; s.FrameBorderSize = 0; s.ScrollbarSize = 10; s.GrabMinSize = 12;
    s.ItemSpacing = ImVec2(8, 6); s.FramePadding = ImVec2(7, 3); s.WindowPadding = ImVec2(14, 12);
    auto set = [&](ImGuiCol c, float r, float g, float b, float a) { s.Colors[c] = ImVec4(r, g, b, a); };
    set(ImGuiCol_WindowBg, 0.118f, 0.118f, 0.125f, 1); set(ImGuiCol_ChildBg, 0, 0, 0, 0); set(ImGuiCol_PopupBg, 0.15f, 0.15f, 0.16f, 0.98f);
    set(ImGuiCol_Text, 0.93f, 0.93f, 0.94f, 1); set(ImGuiCol_TextDisabled, 0.60f, 0.60f, 0.62f, 1);
    set(ImGuiCol_FrameBg, 1, 1, 1, 0.08f); set(ImGuiCol_FrameBgHovered, 1, 1, 1, 0.13f); set(ImGuiCol_FrameBgActive, 1, 1, 1, 0.16f);
    set(ImGuiCol_Button, 1, 1, 1, 0.10f); set(ImGuiCol_ButtonHovered, 1, 1, 1, 0.17f); set(ImGuiCol_ButtonActive, 1, 1, 1, 0.22f);
    set(ImGuiCol_SliderGrab, 0.85f, 0.85f, 0.87f, 1); set(ImGuiCol_SliderGrabActive, 1, 1, 1, 1);
    set(ImGuiCol_HeaderHovered, 0.04f, 0.45f, 0.95f, 0.8f); set(ImGuiCol_HeaderActive, 0.04f, 0.45f, 0.95f, 1);
    set(ImGuiCol_Separator, 1, 1, 1, 0.1f); set(ImGuiCol_NavCursor, 0.04f, 0.5f, 1, 0.8f);
    s.ScaleAllSizes(float(scale));
    s.FontScaleDpi = float(scale);
    ImGui::GetStyle() = s;
}

static void let_go() {
    for (auto v : views) vkDestroyImageView(gpu.device, v, nullptr);
    for (auto s : finished) vkDestroySemaphore(gpu.device, s, nullptr);
    views.clear(); finished.clear(); images.clear();
}

/// The swap chain, at the window's size now. False while there is nothing to see (minimised)
static bool rebuild() {
    int w, h;
    glfwGetFramebufferSize(window, &w, &h);
    if (w < 1 || h < 1) return false;

    gpu_idle();
    VkSurfaceCapabilitiesKHR can;
    if (vkGetPhysicalDeviceSurfaceCapabilitiesKHR(gpu.physical, surface, &can)) return false;
    extent = can.currentExtent.width != UINT32_MAX ? can.currentExtent : VkExtent2D{ uint32_t(w), uint32_t(h) };
    if (extent.width < 1 || extent.height < 1) return false;

    uint32_t n = 0;
    vkGetPhysicalDeviceSurfaceFormatsKHR(gpu.physical, surface, &n, nullptr);
    std::vector<VkSurfaceFormatKHR> formats(n);
    vkGetPhysicalDeviceSurfaceFormatsKHR(gpu.physical, surface, &n, formats.data());
    VkSurfaceFormatKHR format = {};
    for (auto f : formats) if (f.format == VK_FORMAT_B8G8R8A8_UNORM && f.colorSpace == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) format = f;
    if (!format.format) return gpu_fail("The display has no ordinary 8-bit picture format.");

    // FIFO: in step with the display, with no tearing (the frame rate's limit and the GPU budget are the app's)
    VkSwapchainCreateInfoKHR ci = { VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR };
    ci.surface = surface;
    ci.minImageCount = std::max(can.minImageCount, can.maxImageCount ? std::min(3u, can.maxImageCount) : 3u);
    ci.imageFormat = format.format;
    ci.imageColorSpace = format.colorSpace;
    ci.imageExtent = extent;
    ci.imageArrayLayers = 1;
    ci.imageUsage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | (can.supportedUsageFlags & VK_IMAGE_USAGE_TRANSFER_SRC_BIT);
    ci.preTransform = can.currentTransform;
    ci.compositeAlpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
    ci.presentMode = VK_PRESENT_MODE_FIFO_KHR;
    ci.clipped = VK_TRUE;
    ci.oldSwapchain = chain;
    VkSwapchainKHR fresh = VK_NULL_HANDLE;
    if (VkResult r = vkCreateSwapchainKHR(gpu.device, &ci, nullptr, &fresh)) { fprintf(stderr, "Vulkan: no swap chain (%d)\n", int(r)); return false; }
    let_go();
    if (chain) vkDestroySwapchainKHR(gpu.device, chain, nullptr);
    chain = fresh;

    vkGetSwapchainImagesKHR(gpu.device, chain, &n, nullptr);
    images.resize(n);
    vkGetSwapchainImagesKHR(gpu.device, chain, &n, images.data());
    for (auto i : images) {
        VkImageViewCreateInfo vi = { VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, nullptr, 0, i, VK_IMAGE_VIEW_TYPE_2D, format.format, {}, { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 } };
        VkImageView v;
        vkCreateImageView(gpu.device, &vi, nullptr, &v);
        views.push_back(v);
        VkSemaphoreCreateInfo si = { VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
        VkSemaphore s;
        vkCreateSemaphore(gpu.device, &si, nullptr, &s);
        finished.push_back(s);
    }
    stale = false;
    return true;
}

bool window_open(const char *title, int width, int height, const char *fontFile, const char *symbolFile) {
    if (!gpu.windows) return gpu_fail("The graphics driver can't draw in a window.");
    glfwInitVulkanLoader(vkGetInstanceProcAddr);
    glfwSetErrorCallback([](int, const char *what) { gpu.error = what; });
    if (!glfwInit()) return false;

    glfwWindowHint(GLFW_CLIENT_API, GLFW_NO_API);
    glfwWindowHint(GLFW_SCALE_TO_MONITOR, GLFW_TRUE);
    window = glfwCreateWindow(width, height, title, nullptr, nullptr);
    if (!window) return false;
    glfwSetWindowSizeLimits(window, int(760 * point()), int(440 * point()), GLFW_DONT_CARE, GLFW_DONT_CARE);
#ifdef _WIN32
    timeBeginPeriod(1);   // (waits good to 1 ms, not 16: the frame rate's limit needs it)
    BOOL dark = TRUE;   // (a dark title bar, as the panel is; Windows 10 2004 and later)
    DwmSetWindowAttribute(glfwGetWin32Window(window), 20, &dark, sizeof dark);
#endif
    if (VkResult r = glfwCreateWindowSurface(gpu.instance, window, nullptr, &surface)) return gpu_fail("The window has no surface to draw on (" + std::to_string(r) + ").");

    VkBool32 can = VK_FALSE;
    vkGetPhysicalDeviceSurfaceSupportKHR(gpu.physical, gpu.family, surface, &can);
    if (!can) return gpu_fail(gpu.name + " can't show pictures on this display.");
    for (auto &s : acquired) {
        VkSemaphoreCreateInfo si = { VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO };
        vkCreateSemaphore(gpu.device, &si, nullptr, &s);
    }

    ImGui::CreateContext();
    ImGuiIO &io = ImGui::GetIO();
    io.IniFilename = nullptr;
    ImFontConfig merge;
    merge.MergeMode = true;
    ImFont *f = fontFile && *fontFile ? io.Fonts->AddFontFromFileTTF(fontFile, 13.5f) : nullptr;
    if (!f) io.Fonts->AddFontDefault();
    if (symbolFile && *symbolFile) io.Fonts->AddFontFromFileTTF(symbolFile, 13.5f, &merge);   // (symbols the first lacks, such as the Sun's)

    glfwSetKeyCallback(window, press);          // (before ImGui's, which call these in turn)
    glfwSetMouseButtonCallback(window, mouse);
    glfwSetCursorPosCallback(window, move);
    glfwSetDropCallback(window, drop);
    glfwSetFramebufferSizeCallback(window, [](GLFWwindow *, int, int) { stale = true; });
    glfwSetWindowContentScaleCallback(window, [](GLFWwindow *, float, float) { style(point()); });
    ImGui_ImplGlfw_InitForVulkan(window, true);
    style(point());

    if (!ImGui_ImplVulkan_LoadFunctions(VK_API_VERSION_1_3, [](const char *name, void *) { return vkGetInstanceProcAddr(gpu.instance, name); })) return gpu_fail("The graphics driver lacks part of Vulkan.");
    static const VkFormat format = VK_FORMAT_B8G8R8A8_UNORM;
    ImGui_ImplVulkan_InitInfo ii = {};
    ii.ApiVersion = VK_API_VERSION_1_3;
    ii.Instance = gpu.instance;
    ii.PhysicalDevice = gpu.physical;
    ii.Device = gpu.device;
    ii.QueueFamily = gpu.family;
    ii.Queue = gpu.queue;
    ii.DescriptorPoolSize = 64;
    ii.MinImageCount = 2;
    ii.ImageCount = FRAMES;
    ii.UseDynamicRendering = true;
    ii.PipelineInfoMain.MSAASamples = VK_SAMPLE_COUNT_1_BIT;
    ii.PipelineInfoMain.PipelineRenderingCreateInfo = { VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO_KHR, nullptr, 0, 1, &format };
    if (!ImGui_ImplVulkan_Init(&ii)) return gpu_fail("The panel couldn't be drawn.");
    return true;
}

bool window_closing(void) { return glfwWindowShouldClose(window); }
void window_panel(double points) { panel = points; }
double window_time(void) { return glfwGetTime(); }
void window_wake(void) { if (window) glfwPostEmptyEvent(); }
void window_sleep(double s) { if (s > 0) glfwWaitEventsTimeout(s); }
void window_set_file_drop(void (*f)(const char *)) { dropped = f; }
void window_capture(const char *path) { capture = path; }

void window_size(int *width, int *height, double *scale) {
    *scale = dpi();
    *width = std::max(1, int(extent.width) - int(std::lround(panel * *scale)));
    *height = int(extent.height);
}

bool window_begin(GpuInput *in) {
    glfwPollEvents();
    if (glfwGetWindowAttrib(window, GLFW_ICONIFIED)) { typed.clear(); dragging = false; glfwWaitEventsTimeout(0.1); return false; }
    if (stale && !rebuild()) { glfwWaitEventsTimeout(0.1); return false; }

    ImGui_ImplVulkan_NewFrame();
    ImGui_ImplGlfw_NewFrame();
    ImGui::NewFrame();

    *in = {};
    bool writing = ImGui::GetIO().WantTextInput, here = glfwGetWindowAttrib(window, GLFW_FOCUSED);
    bool command = glfwGetKey(window, GLFW_KEY_LEFT_CONTROL) || glfwGetKey(window, GLFW_KEY_RIGHT_CONTROL) || glfwGetKey(window, GLFW_KEY_LEFT_SUPER) || glfwGetKey(window, GLFW_KEY_RIGHT_SUPER);
    auto held = [&](int k) { return here && !writing && !command && glfwGetKey(window, k) == GLFW_PRESS; };
    in->w = held(GLFW_KEY_W); in->a = held(GLFW_KEY_A); in->s = held(GLFW_KEY_S); in->d = held(GLFW_KEY_D);
    in->left = held(GLFW_KEY_LEFT); in->right = held(GLFW_KEY_RIGHT); in->up = held(GLFW_KEY_UP); in->down = held(GLFW_KEY_DOWN);
    in->shift = held(GLFW_KEY_LEFT_SHIFT) || held(GLFW_KEY_RIGHT_SHIFT);
    in->dragX = dragX / point(); in->dragY = dragY / point();
    dragX = dragY = 0;
    for (auto &k : typed) if (in->count < 16) {
        in->pressed[in->count] = k.first;
        in->control[in->count++] = k.second;
        if (!k.second) switch (k.first) {   // (a tap shorter than a frame still counts)
            case GLFW_KEY_W: in->w = true; break; case GLFW_KEY_A: in->a = true; break; case GLFW_KEY_S: in->s = true; break; case GLFW_KEY_D: in->d = true; break;
            case GLFW_KEY_LEFT: in->left = true; break; case GLFW_KEY_RIGHT: in->right = true; break; case GLFW_KEY_UP: in->up = true; break; case GLFW_KEY_DOWN: in->down = true; break;
        }
    }
    typed.clear();
    return true;
}

bool window_acquire(void) {
    if (holding) return true;
    VkResult r = vkAcquireNextImageKHR(gpu.device, chain, UINT64_MAX, acquired[frame], VK_NULL_HANDLE, &image);
    if (r == VK_ERROR_OUT_OF_DATE_KHR) { stale = true; return false; }
    if (r != VK_SUCCESS && r != VK_SUBOPTIMAL_KHR) { fprintf(stderr, "Vulkan: no picture to draw in (%d)\n", int(r)); stale = true; return false; }
    if (r == VK_SUBOPTIMAL_KHR) stale = true;
    holding = true;
    return true;
}

bool window_target(WindowTarget *t) {
    if (!holding) return false;
    int w, h;
    double s;
    window_size(&w, &h, &s);
    *t = { images[image], views[image], extent.width, extent.height, uint32_t(w) };
    return true;
}

void window_draw_ui(GpuCommands *c) {
    ImGui::Render();
    VkCommandBuffer b = gpu_command_buffer(c);
    VkRenderingAttachmentInfo at = { VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO };
    at.imageView = views[image];
    at.imageLayout = VK_IMAGE_LAYOUT_GENERAL;
    at.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
    at.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
    VkRenderingInfo ri = { VK_STRUCTURE_TYPE_RENDERING_INFO };
    ri.renderArea.extent = extent;
    ri.layerCount = 1;
    ri.colorAttachmentCount = 1;
    ri.pColorAttachments = &at;
    vkCmdBeginRendering(b, &ri);
    ImGui_ImplVulkan_RenderDrawData(ImGui::GetDrawData(), b);
    vkCmdEndRendering(b);
}

/// Before anything is drawn in the swap chain's picture
void window_prepare(GpuCommands *c) { if (holding) gpu_image_barrier(gpu_command_buffer(c), images[image], VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL); }

static void save_capture(GpuBuffer *b, const char *path) {
    auto p = (const uint8_t *)gpu_buffer_contents(b);
    std::vector<uint8_t> out(size_t(extent.width) * extent.height * 4);
    for (size_t i = 0; i < out.size(); i += 4) { out[i] = p[i + 2]; out[i + 1] = p[i + 1]; out[i + 2] = p[i]; out[i + 3] = 255; }
    image_save_png(path, out.data(), int(extent.width), int(extent.height));
}

bool window_present(GpuCommands *c) {
    VkCommandBuffer b = gpu_command_buffer(c);
    GpuBuffer *copy = nullptr;
    if (capture) {
        struct Head { VkBuffer buffer; };   // (GpuBuffer starts with it)
        copy = gpu_buffer(size_t(extent.width) * extent.height * 4, true);
        gpu_barrier(b);
        VkBufferImageCopy r = { 0, 0, 0, { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 }, { 0, 0, 0 }, { extent.width, extent.height, 1 } };
        vkCmdCopyImageToBuffer(b, images[image], VK_IMAGE_LAYOUT_GENERAL, ((Head *)copy)->buffer, 1, &r);
    }
    gpu_image_barrier(b, images[image], VK_IMAGE_LAYOUT_GENERAL, VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
    gpu_submit_with(c, acquired[frame], finished[image]);
    VkPresentInfoKHR pi = { VK_STRUCTURE_TYPE_PRESENT_INFO_KHR, nullptr, 1, &finished[image], 1, &chain, &image };
    VkResult r = gpu_queue_present(&pi);
    if (r == VK_ERROR_OUT_OF_DATE_KHR || r == VK_SUBOPTIMAL_KHR) stale = true;
    if (copy) { gpu_idle(); save_capture(copy, capture); capture = nullptr; gpu_buffer_free(copy); }
    holding = false;
    frame = (frame + 1) % FRAMES;
    return r >= 0;
}

void window_skip(void) { ImGui::EndFrame(); }

bool window_full_screen(void) { return glfwGetWindowMonitor(window) != nullptr; }
void window_set_full_screen(bool on) {
    if (on == window_full_screen()) return;
    if (!on) { glfwSetWindowMonitor(window, nullptr, keptX, keptY, keptW, keptH, GLFW_DONT_CARE); return; }

    glfwGetWindowPos(window, &keptX, &keptY);
    glfwGetWindowSize(window, &keptW, &keptH);
    int n, cx = keptX + keptW / 2, cy = keptY + keptH / 2;
    GLFWmonitor **all = glfwGetMonitors(&n), *at = glfwGetPrimaryMonitor();
    for (int i = 0; i < n; i++) {   // (the display it is on)
        int x, y;
        glfwGetMonitorPos(all[i], &x, &y);
        const GLFWvidmode *m = glfwGetVideoMode(all[i]);
        if (m && cx >= x && cx < x + m->width && cy >= y && cy < y + m->height) at = all[i];
    }
    if (const GLFWvidmode *m = at ? glfwGetVideoMode(at) : nullptr) glfwSetWindowMonitor(window, at, 0, 0, m->width, m->height, m->refreshRate);
}

void window_close(void) {
    if (!window) return;
    gpu_idle();
    ImGui_ImplVulkan_Shutdown();
    ImGui_ImplGlfw_Shutdown();
    ImGui::DestroyContext();
    let_go();
    if (chain) vkDestroySwapchainKHR(gpu.device, chain, nullptr);
    vkDestroySurfaceKHR(gpu.instance, surface, nullptr);
    glfwDestroyWindow(window);
    glfwTerminate();
    window = nullptr;
}
