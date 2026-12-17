// Backends without a native GPU timer or readback: no GPU time, screenshots take the GL path.
#include "gpu_timer.h"

void gpu_timer_begin(const void* queue) { (void)queue; }
void gpu_timer_end(void) {}
void gpu_timer_after(const void* queue) { (void)queue; }
uint64_t gpu_timer_poll(void) { return 0; }
int gpu_read_texture_rgba8(const void* queue, const void* texture, int w, int h, uint8_t* out) {
    (void)queue; (void)texture; (void)w; (void)h; (void)out;
    return 0;
}
