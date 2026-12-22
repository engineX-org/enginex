#pragma once
#include <stdint.h>

typedef struct {
    const void* instance;
    const void* physical_device;
    const void* device;
    const void* queue;
    uint32_t queue_family_index;
    const void* color_image;
    const void* color_view;
    const void* depth_image;
    const void* depth_view;
    const void* render_finished;
    const void* present_complete;
    char device_name[256];
} offscreen_vk_t;

// Creates the device and a BGRA8 colour image and D32 depth image of w x h pixels. Returns 1 on success.
int offscreen_vk_create(int w, int h, offscreen_vk_t* out);
// Before the first swapchain pass of a frame: signals present_complete.
void offscreen_vk_acquire(void);
// After sg_commit and the readback: waits for render_finished so the next frame can signal it again.
void offscreen_vk_release(void);
// After sg_shutdown.
void offscreen_vk_destroy(void);
