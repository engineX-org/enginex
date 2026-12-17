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

// Copies an RGBA8 MTLTexture (sg_mtl_query_image_info) into `out` (w*h*4 bytes, top row first).
// Blocks until the GPU is done. Returns 1 on success.
int gpu_read_texture_rgba8(const void* queue, const void* texture, int w, int h, uint8_t* out);

// macOS only: renders frames continuously instead of once per display refresh. `window` is
// sapp_macos_get_window(). See gpu_timer_macos.m.
void gpu_frame_driver_start(const void* window);
