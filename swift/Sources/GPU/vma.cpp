// The memory allocator (AMD's Vulkan Memory Allocator), compiled here once.
#define VMA_STATIC_VULKAN_FUNCTIONS 0
#define VMA_DYNAMIC_VULKAN_FUNCTIONS 1
#define VMA_IMPLEMENTATION
#include "vulkan_api.h"
#if defined(__clang__)
#pragma clang diagnostic ignored "-Weverything"
#endif
#include "vk_mem_alloc.h"
