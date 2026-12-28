// What the app needs of the GPU, over Vulkan, and of a window, over GLFW and Dear ImGui: a small C interface that Swift can call.
// MetalOnVulkan wraps the first half in Metal's names, so that the renderer is the same code on macOS and Windows.
#ifndef GPU_H
#define GPU_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct GpuBuffer GpuBuffer;
typedef struct GpuTexture GpuTexture;
typedef struct GpuPipeline GpuPipeline;
typedef struct GpuCommands GpuCommands;

typedef enum {
    GPU_R8_SNORM, GPU_RG8_UNORM, GPU_RGBA8_SRGB, GPU_BGRA8_UNORM, GPU_R16_FLOAT, GPU_RG16_FLOAT, GPU_RGBA16_FLOAT, GPU_RGBA32_FLOAT, GPU_BC4_SNORM
} GpuFormat;

/// Starts Vulkan on the fastest GPU that has what the shaders need. Returns false, and says why in gpu_error, if there is none.
bool gpu_start(void);
const char *gpu_error(void);
const char *gpu_name(void);
/// Whether 3-D textures can be BC4
bool gpu_has_bc4(void);
/// What is allocated on the GPU, in bytes
uint64_t gpu_allocated(void);

/// shared: the CPU can reach it, at gpu_buffer_contents
GpuBuffer *gpu_buffer(size_t length, bool shared);
void *gpu_buffer_contents(GpuBuffer *);
void gpu_buffer_free(GpuBuffer *);

GpuTexture *gpu_texture(GpuFormat, int width, int height, int depth, int mips, bool writable, bool target);   // depth 0: 2-D
void gpu_texture_free(GpuTexture *);

/// entry: its name in the SPIR-V. group: threads a group. bindings: "0:u 1:s 16:t3 …" (scripts/vulkan-shaders.py). constants: by their numbers
GpuPipeline *gpu_compute_pipeline(const void *spirv, size_t length, const char *entry, const char *bindings, const float *constants, int count);
/// The picture's last step: a triangle over all of a BGRA8 target
GpuPipeline *gpu_present_pipeline(const void *vertex, size_t vertexLength, const void *fragment, size_t fragmentLength, const char *bindings);
void gpu_pipeline_free(GpuPipeline *);

/// Commands to record, then submit once. Each waits for what came before it, as Metal's do by default.
GpuCommands *gpu_commands(void);
void gpu_upload(GpuCommands *, const void *bytes, size_t length, GpuBuffer **buffer, size_t *offset);   // (good until the commands are freed)

typedef struct { GpuBuffer *buffers[16]; size_t offsets[16]; GpuTexture *textures[16]; } GpuBound;
void gpu_dispatch(GpuCommands *, GpuPipeline *, const GpuBound *, const uint32_t groups[3], const uint32_t threads[3]);
void gpu_fill(GpuCommands *, GpuBuffer *, size_t offset, size_t length, uint32_t value);
void gpu_copy_buffer(GpuCommands *, GpuBuffer *from, size_t fromOffset, GpuBuffer *to, size_t toOffset, size_t length);
void gpu_copy_to_texture(GpuCommands *, GpuBuffer *, size_t offset, int rowTexels, int imageRows, GpuTexture *, int mip, int width, int height, int depth);
void gpu_copy_from_texture(GpuCommands *, GpuTexture *, int mip, int width, int height, int depth, GpuBuffer *, size_t offset);
void gpu_copy_texture(GpuCommands *, GpuTexture *from, GpuTexture *to);
void gpu_mipmaps(GpuCommands *, GpuTexture *);                              // a picture's
void gpu_volume_levels(GpuCommands *, GpuTexture *, GpuPipeline *halve);    // a writable volume's, by the kernel halveVolume
/// target NULL: the window's picture
void gpu_present_pass(GpuCommands *, GpuPipeline *, const GpuBound *, GpuTexture *target);
void gpu_clear_pass(GpuCommands *, GpuTexture *target, float r, float g, float b, float a);   // (a pass that draws nothing: cleared, as Metal's are)

bool gpu_submit(GpuCommands *);
/// Waits until they are done. Their time on the GPU, in seconds by its own clock
bool gpu_wait(GpuCommands *, double *start, double *end);
void gpu_commands_free(GpuCommands *);
void gpu_idle(void);

// ── the window ──
typedef struct {
    bool w, a, s, d, left, right, up, down, shift;   // held, and not typed into the panel
    double dragX, dragY;                             // the mouse's movement with its button held over the picture, points
    int pressed[16], count;                          // keys that went down since the last frame, as GLFW numbers them
    bool control[16];                                // … with Control held
} GpuInput;

/// symbolFile: a font for the characters the first lacks
bool window_open(const char *title, int width, int height, const char *fontFile, const char *symbolFile);
bool window_closing(void);
/// Takes in what happened and starts a frame. False if there is nothing to draw on (minimised)
bool window_begin(GpuInput *);
void window_size(int *width, int *height, double *scale);   // of the picture, in pixels (the window without the panel); pixels a point
void window_panel(double points);                           // how much of the window the panel takes, on the right
/// Takes the next picture of the swap chain, to draw into with gpu_present_pass(…, NULL). False: try again next frame
bool window_acquire(void);
/// Goes first in the commands that draw in it
void window_prepare(GpuCommands *);
/// Draws the panel's and readout's shapes over the picture; goes before gpu_submit of the same commands
void window_draw_ui(GpuCommands *);
bool window_present(GpuCommands *);   // (instead of gpu_submit)
/// Ends a frame that draws nothing
void window_skip(void);
void window_set_full_screen(bool);
bool window_full_screen(void);
void window_set_file_drop(void (*dropped)(const char *path));
void window_wake(void);
double window_time(void);
void window_sleep(double seconds);
void window_close(void);
/// For checking the interface without a screen: the next frame's whole window, as a PNG
void window_capture(const char *path);

/// The system's file dialogs. False if nothing was chosen
bool dialog_open(const char *title, const char *kind, const char *extension, char *path, size_t room);
bool dialog_save(const char *title, const char *kind, const char *extension, const char *name, char *path, size_t room);
void dialog_message(const char *title, const char *text);
/// Prints to the terminal the program was started from, if there is one
void console_attach(void);

// ── pictures ──
/// RGBA, 8 bits a channel; freed with image_free. NULL if it can't be read
uint8_t *image_load(const char *path, int *width, int *height);
void image_free(uint8_t *);
bool image_save_png(const char *path, const uint8_t *rgba, int width, int height);

#ifdef __cplusplus
}
#endif
#endif
