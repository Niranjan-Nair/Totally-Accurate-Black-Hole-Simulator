// Reading and writing picture files (stb_image).
#include "gpu.h"
#include <cstdio>
#include <vector>
#ifdef _WIN32
#define STBI_WINDOWS_UTF8
#define STBIW_WINDOWS_UTF8
#define _CRT_SECURE_NO_WARNINGS
#endif
#define STB_IMAGE_IMPLEMENTATION
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image.h"
#include "stb_image_write.h"

uint8_t *image_load(const char *path, int *width, int *height) { int n; return stbi_load(path, width, height, &n, 4); }
void image_free(uint8_t *p) { stbi_image_free(p); }
bool image_save_png(const char *path, const uint8_t *rgba, int width, int height) { return stbi_write_png(path, width, height, 4, rgba, width * 4) != 0; }
