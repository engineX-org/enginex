// Native GPU helpers, implemented for Metal on macOS and stubbed elsewhere.
#pragma once
#include <stdint.h>

// GPU execution time of the frame sokol_gfx records. On Metal every command buffer the queue
// creates between `begin` and `after` is timed with GPUStartTime/GPUEndTime. Call `begin` before
// the first sg call of a frame, `end` right before sg_commit and `after` right after it.
// `queue` is sg_mtl_command_queue().
void gpu_timer_begin(const void* queue);
void gpu_timer_end(void);
void gpu_timer_after(const void* queue);
// Latest finished measurement: (sequence << 40) | nanoseconds, or 0 when there is none yet.
uint64_t gpu_timer_poll(void);

// Vulkan (gpu_timer_vk.c, Linux). `gpu_vk_init` takes the handles of sg_environment before the
// first frame. The timer then works through the calls above: `end` and `after` are the ones that
// submit. `gpu_vk_read_swapchain_rgba8` copies the swapchain image of the frame sg_commit just
// submitted (sg_swapchain.vulkan.render_image and .render_finished_semaphore) into `out`
// (w*h*4 bytes, top row first, RGBA); returns 1 on success.
void gpu_vk_init(const void* instance, const void* phys, const void* device, const void* queue, uint32_t family);
void gpu_vk_shutdown(void);
// The device's maxUniformBufferRange in bytes, 0 before `gpu_vk_init`.
int gpu_vk_max_uniform_buffer_range(void);
// The largest buffer the device makes, the least of maxMemoryAllocationSize and maxBufferSize, and its
// maxStorageBufferRange, in bytes. Leaves both alone before `gpu_vk_init`.
void gpu_vk_buffer_limits(uint64_t* buffer, uint64_t* storage);
// The largest sample count both colour and depth framebuffers support (1, 2, 4 or 8).
int gpu_vk_max_samples(void);
int gpu_vk_read_swapchain_rgba8(const void* image, const void* render_finished, int w, int h, int bgra, uint8_t* out);

// Copies an RGBA8 MTLTexture (sg_mtl_query_image_info) into `out` (w*h*4 bytes, top row first).
// Blocks until the GPU is done. Returns 1 on success.
int gpu_read_texture_rgba8(const void* queue, const void* texture, int w, int h, uint8_t* out);

// macOS only: renders frames continuously instead of once per display refresh. `window` is
// sapp_macos_get_window(). See gpu_timer_macos.m.
void gpu_frame_driver_start(const void* window);

// Metal (gpu_timer_macos.m): whether the device renders to textures with `n` samples. `device` is
// sg_mtl_device().
int gpu_mtl_supports_samples(const void* device, int n);
// Metal: the device's maxBufferLength in bytes, 0 for no device.
uint64_t gpu_mtl_max_buffer_length(const void* device);
