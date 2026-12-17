// Metal GPU timer and texture readback. sokol_gfx exposes the command queue but not its
// command buffer, so the frame is bracketed instead: buffer A is enqueued before sokol records
// anything, committed just before sg_commit; buffer B is enqueued and committed right after.
// The queue runs them in that order, so B.GPUStartTime - A.GPUEndTime covers sokol's frame.
#import <Metal/Metal.h>
#include <stdatomic.h>
#include <string.h>
#include "gpu_timer.h"

static id<MTLCommandBuffer> g_a;
static _Atomic uint64_t g_latest;
static _Atomic uint32_t g_seq;

#define NS_MASK ((1ull << 40) - 1)

void gpu_timer_begin(const void* queue) {
    id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)queue;
    g_a = [q commandBuffer];
    [g_a enqueue];
}

void gpu_timer_end(void) {
    [g_a commit];
}

void gpu_timer_after(const void* queue) {
    id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)queue;
    id<MTLCommandBuffer> a = g_a;
    g_a = nil;
    id<MTLCommandBuffer> b = [q commandBuffer];
    [b enqueue];
    [b addCompletedHandler:^(id<MTLCommandBuffer> bb) {
        double d = bb.GPUStartTime - a.GPUEndTime;
        if (!(d > 0.0) || d > 1.0) return;
        uint64_t ns = (uint64_t)(d * 1e9) & NS_MASK;
        uint64_t seq = (uint64_t)atomic_fetch_add(&g_seq, 1u) + 1;
        atomic_store_explicit(&g_latest, (seq << 40) | ns, memory_order_release);
    }];
    [b commit];
}

uint64_t gpu_timer_poll(void) {
    return atomic_load_explicit(&g_latest, memory_order_acquire);
}

int gpu_read_texture_rgba8(const void* queue, const void* texture, int w, int h, uint8_t* out) {
    @autoreleasepool {
        id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)queue;
        id<MTLTexture> tex = (__bridge id<MTLTexture>)texture;
        if (!q || !tex) return 0;
        NSUInteger row = (NSUInteger)w * 4;
        id<MTLBuffer> buf = [q.device newBufferWithLength:row * (NSUInteger)h options:MTLResourceStorageModeShared];
        if (!buf) return 0;
        id<MTLCommandBuffer> cb = [q commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        [blit copyFromTexture:tex
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1)
                     toBuffer:buf
            destinationOffset:0
       destinationBytesPerRow:row
     destinationBytesPerImage:row * (NSUInteger)h];
        [blit endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        if (cb.status != MTLCommandBufferStatusCompleted) return 0;
        memcpy(out, buf.contents, row * (NSUInteger)h);
        return 1;
    }
}
