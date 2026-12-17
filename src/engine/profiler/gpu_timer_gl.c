// GPU timer for the OpenGL backend (Linux): GL_TIME_ELAPSED queries bracket the frame sokol_gfx
// records. sokol_gfx issues GL calls on the thread that owns the context and does not use query
// objects, so ours do not interfere. The entry points come from the GL library the process already
// loaded (glXGetProcAddressARB), so nothing is linked and sokol is untouched. Results arrive a few
// frames late; `gpu_timer_poll` returns the latest finished one.
#include "gpu_timer.h"
#include <dlfcn.h>
#include <stddef.h>

typedef unsigned int GLuint;
typedef int GLint;
typedef unsigned int GLenum;
typedef uint64_t GLuint64;

#define GL_TIME_ELAPSED 0x88BF
#define GL_QUERY_RESULT 0x8866
#define GL_QUERY_RESULT_AVAILABLE 0x8867
#define RING 4
#define NS_MASK ((1ull << 40) - 1)

static void (*p_gen)(GLint, GLuint*);
static void (*p_begin)(GLenum, GLuint);
static void (*p_end)(GLenum);
static void (*p_geti)(GLuint, GLenum, GLint*);
static void (*p_getui64)(GLuint, GLenum, GLuint64*);

static int g_state; // 0 untried, 1 ready, -1 unavailable
static GLuint g_q[RING];
static int g_head;    // next query to use
static int g_pending; // queries ended but not yet read, oldest first
static int g_active;  // a query is open
static uint64_t g_latest;
static uint32_t g_seq;

static void* load(void* gl, void* (*getproc)(const char*), const char* name) {
    void* f = getproc ? getproc(name) : NULL;
    if (!f && gl) f = dlsym(gl, name);
    return f;
}

static void init(void) {
    g_state = -1;
    void* gl = dlopen("libGL.so.1", RTLD_LAZY | RTLD_NOLOAD);
    if (!gl) gl = dlopen("libGL.so.1", RTLD_LAZY);
    if (!gl) return;
    void* (*getproc)(const char*) = (void* (*)(const char*))dlsym(gl, "glXGetProcAddressARB");
    if (!getproc) getproc = (void* (*)(const char*))dlsym(gl, "glXGetProcAddress");
    p_gen = (void (*)(GLint, GLuint*))load(gl, getproc, "glGenQueries");
    p_begin = (void (*)(GLenum, GLuint))load(gl, getproc, "glBeginQuery");
    p_end = (void (*)(GLenum))load(gl, getproc, "glEndQuery");
    p_geti = (void (*)(GLuint, GLenum, GLint*))load(gl, getproc, "glGetQueryObjectiv");
    p_getui64 = (void (*)(GLuint, GLenum, GLuint64*))load(gl, getproc, "glGetQueryObjectui64v");
    if (!p_gen || !p_begin || !p_end || !p_geti || !p_getui64) return;
    p_gen(RING, g_q);
    g_state = 1;
}

void gpu_timer_begin(const void* queue) {
    (void)queue;
    if (g_state == 0) init();
    if (g_state != 1 || g_pending == RING) return;
    p_begin(GL_TIME_ELAPSED, g_q[g_head]);
    g_active = 1;
}

void gpu_timer_end(void) {
    if (!g_active) return;
    p_end(GL_TIME_ELAPSED);
    g_active = 0;
    g_head = (g_head + 1) % RING;
    g_pending++;
}

void gpu_timer_after(const void* queue) { (void)queue; }

uint64_t gpu_timer_poll(void) {
    while (g_state == 1 && g_pending > 0) {
        GLuint q = g_q[(g_head + RING - g_pending) % RING];
        GLint ready = 0;
        p_geti(q, GL_QUERY_RESULT_AVAILABLE, &ready);
        if (!ready) break;
        GLuint64 ns = 0;
        p_getui64(q, GL_QUERY_RESULT, &ns);
        g_pending--;
        g_latest = ((uint64_t)(++g_seq) << 40) | (ns & NS_MASK);
    }
    return g_latest;
}

int gpu_read_texture_rgba8(const void* queue, const void* texture, int w, int h, uint8_t* out) {
    (void)queue; (void)texture; (void)w; (void)h; (void)out;
    return 0;
}
