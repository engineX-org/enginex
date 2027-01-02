// Metal GPU timer and texture readback. sokol_gfx owns its command buffer and does not expose it,
// so the timer hooks the two factory methods of the command queue's class. While a frame is armed
// (`begin` to `after`) every buffer the queue hands out gets a completed handler that adds
// GPUEndTime - GPUStartTime to the frame. That is the time the GPU spent executing the frame; it
// excludes the wait for the drawable and for vsync that bracketing the frame with two empty command
// buffers counted. Nothing in sokol is patched: the hook lives on Apple's queue class.
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdatomic.h>
#include <string.h>
#include "gpu_timer.h"

#define NS_MASK ((1ull << 40) - 1)
#define RING 16

typedef struct {
    _Atomic uint64_t ns;
    _Atomic int pending;
    _Atomic int closed;
    _Atomic int done;
} Frame;

static Frame g_frames[RING];
static Frame* g_cur;
static uint32_t g_next;
static _Atomic uint64_t g_latest;
static _Atomic uint32_t g_seq;
static bool g_hooked;

static void finish(Frame* f) {
    if (atomic_exchange(&f->done, 1)) return;
    uint64_t ns = atomic_load(&f->ns);
    if (ns == 0) return;
    uint64_t seq = (uint64_t)atomic_fetch_add(&g_seq, 1u) + 1;
    atomic_store_explicit(&g_latest, (seq << 40) | (ns & NS_MASK), memory_order_release);
}

static id<MTLCommandBuffer> track(id<MTLCommandBuffer> cb) {
    Frame* f = g_cur;
    if (!f || !cb) return cb;
    atomic_fetch_add(&f->pending, 1);
    [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {
        double d = b.GPUEndTime - b.GPUStartTime;
        if (d > 0.0 && d < 1.0) atomic_fetch_add(&f->ns, (uint64_t)(d * 1e9));
        if (atomic_fetch_sub(&f->pending, 1) == 1 && atomic_load(&f->closed)) finish(f);
    }];
    return cb;
}

static void hook(Class c, SEL sel) {
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return;
    typedef id (*Fn)(id, SEL);
    Fn orig = (Fn)method_getImplementation(m);
    id blk = ^id(id self) { return track(orig(self, sel)); };
    class_replaceMethod(c, sel, imp_implementationWithBlock(blk), method_getTypeEncoding(m));
}

void gpu_timer_begin(const void* queue) {
    if (!g_hooked && queue) {
        id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)queue;
        Class c = object_getClass(q);
        hook(c, @selector(commandBuffer));
        hook(c, @selector(commandBufferWithUnretainedReferences));
        g_hooked = true;
    }
    Frame* f = &g_frames[g_next++ % RING];
    atomic_store(&f->ns, 0);
    atomic_store(&f->pending, 0);
    atomic_store(&f->closed, 0);
    atomic_store(&f->done, 0);
    g_cur = f;
}

void gpu_timer_end(void) {}

void gpu_timer_after(const void* queue) {
    (void)queue;
    Frame* f = g_cur;
    g_cur = NULL;
    if (!f) return;
    atomic_store(&f->closed, 1);
    if (atomic_load(&f->pending) == 0) finish(f);
}

uint64_t gpu_timer_poll(void) {
    return atomic_load_explicit(&g_latest, memory_order_acquire);
}

// Unthrottled frames. sokol_app drives Metal from a CADisplayLink that never fires faster than the
// display refreshes, and gives the app no way to ask for more. The view's `displayLinkFired:` runs
// one frame, so a repeating run loop timer that sends it keeps rendering as fast as the GPU lets
// it (the display link's own ticks add a few frames). Pair with displaySyncEnabled = NO
// (`app.Config.vsync = false`), or presenting still waits for the display.
static CFRunLoopTimerRef g_driver;

void gpu_frame_driver_start(const void* window) {
    if (g_driver || !window) return;
    id win = (__bridge id)window;
    id view = ((id (*)(id, SEL))objc_msgSend)(win, sel_registerName("contentView"));
    if (!view) return;
    SEL fire = sel_registerName("displayLinkFired:");
    g_driver = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent(), 1e-6, 0, 0, ^(CFRunLoopTimerRef t) {
        (void)t;
        ((void (*)(id, SEL, id))objc_msgSend)(view, fire, nil);
    });
    CFRunLoopAddTimer(CFRunLoopGetMain(), g_driver, kCFRunLoopCommonModes);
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

int gpu_mtl_supports_samples(const void* device, int n) {
    if (!device) return 0;
    return [(__bridge id<MTLDevice>)device supportsTextureSampleCount:(NSUInteger)n] ? 1 : 0;
}

uint64_t gpu_mtl_max_buffer_length(const void* device) {
    if (!device) return 0;
    return (uint64_t)[(__bridge id<MTLDevice>)device maxBufferLength];
}
