// Linux gamepad backend on evdev (/dev/input/event*): Xbox pads over USB or Bluetooth (kernel
// xpad, hid-microsoft, xpadneo) and other pads with the same evdev layout.
//
// A node is a pad when it reports BTN_SOUTH and ABS_X. Codes are read by capability (EVIOCGBIT):
//   right stick: ABS_RX and ABS_RY, else ABS_Z and ABS_RZ (hid-generic, xpadneo)
//   triggers:    ABS_BRAKE and ABS_GAS (hid-generic, xpadneo), else ABS_Z and ABS_RZ (xpad),
//                else the BTN_TL2 and BTN_TR2 buttons as 0 or 1
//   d-pad:       ABS_HAT0X and ABS_HAT0Y, and BTN_DPAD_* when present
// Hot-plug: inotify on /dev/input. A node that is not readable yet (udev applies the seat ACL
// after the node appears) is tried again on its IN_ATTRIB event.
// Nodes the user cannot read are skipped. When a node that looks like a pad (by its sysfs
// capabilities, which need no access to the node) stays unreadable and no pad is open, one line
// goes to stderr after DENIED_GRACE_MS.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>
#include "gamepad_native.h"

#define MAX_DEVS 8
#define DIR_PATH "/dev/input"
#define DENIED_GRACE_MS 1500

typedef struct dev {
    int fd;  // -1 when free
    int node;  // N of eventN
    uint64_t id;
    char name[64];
    uint32_t buttons;  // GP_BTN_* bits from keys
    float axes[GP_AXIS_COUNT];
    int has_axis[GP_AXIS_COUNT];
    int abs_of[GP_AXIS_COUNT];  // evdev code feeding the axis, -1 when none
    struct input_absinfo info[ABS_CNT];
    int hat_x, hat_y;
    int tl2, tr2;  // BTN_TL2 and BTN_TR2 as triggers
    int trigger_buttons;
} dev;

static dev s_devs[MAX_DEVS];
static int s_inotify = -1;
static int s_started;
static uint64_t s_next_id = 1;
static int s_denied[MAX_DEVS * 4];  // pad-like nodes refused with EACCES or EPERM, and not open since
static int s_denied_count;
static long long s_denied_since_ms;  // when the first of them was refused, 0 when none waits
static int s_warned;

static long long now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

// Reads one bit of /sys/class/input/eventN/device/capabilities/<file>: space separated hex words,
// the most significant first, each as wide as a kernel long.
static int sysfs_cap(int node, const char* file, int bit) {
    char path[96], line[512];
    snprintf(path, sizeof path, "/sys/class/input/event%d/device/capabilities/%s", node, file);
    FILE* f = fopen(path, "r");
    if (!f) return 0;
    char* got = fgets(line, sizeof line, f);
    fclose(f);
    if (!got) return 0;
    char* words[64];
    int n = 0;
    for (char* tok = strtok(line, " \n"); tok && n < 64; tok = strtok(NULL, " \n")) words[n++] = tok;
    int idx = n - 1 - bit / (8 * (int)sizeof(long));
    if (idx < 0) return 0;
    return (int)((strtoul(words[idx], NULL, 16) >> (bit % (8 * sizeof(long)))) & 1);
}

static void note_denied(int node) {
    if (!sysfs_cap(node, "key", BTN_SOUTH) || !sysfs_cap(node, "abs", ABS_X)) return;
    for (int i = 0; i < s_denied_count; i++)
        if (s_denied[i] == node) return;
    if (s_denied_count < (int)(sizeof s_denied / sizeof s_denied[0])) s_denied[s_denied_count++] = node;
    if (!s_denied_since_ms) s_denied_since_ms = now_ms();
}

static void forget_denied(int node) {
    for (int i = 0; i < s_denied_count; i++)
        if (s_denied[i] == node) s_denied[i] = s_denied[--s_denied_count];
    if (!s_denied_count) s_denied_since_ms = 0;
}

static void warn_if_denied(void) {
    if (s_warned || !s_denied_since_ms || now_ms() - s_denied_since_ms < DENIED_GRACE_MS) return;
    for (int i = 0; i < MAX_DEVS; i++)
        if (s_devs[i].fd >= 0) return;
    s_warned = 1;
    fprintf(stderr, "gamepad: no readable pad: %d pad event node(s) in " DIR_PATH " denied access; "
                    "a pad needs read access to its event node\n", s_denied_count);
}

static int test_bit(const unsigned long* bits, int n) {
    return (bits[n / (8 * sizeof(long))] >> (n % (8 * sizeof(long)))) & 1;
}

static const struct { int code; int bit; } k_buttons[] = {
    { BTN_SOUTH, GP_BTN_A }, { BTN_EAST, GP_BTN_B }, { BTN_NORTH, GP_BTN_X }, { BTN_WEST, GP_BTN_Y },
    { BTN_TL, GP_BTN_LB }, { BTN_TR, GP_BTN_RB },
    { BTN_SELECT, GP_BTN_BACK }, { BTN_START, GP_BTN_START }, { BTN_MODE, GP_BTN_GUIDE },
    { BTN_THUMBL, GP_BTN_LSTICK }, { BTN_THUMBR, GP_BTN_RSTICK },
    { BTN_DPAD_UP, GP_BTN_DPAD_UP }, { BTN_DPAD_DOWN, GP_BTN_DPAD_DOWN },
    { BTN_DPAD_LEFT, GP_BTN_DPAD_LEFT }, { BTN_DPAD_RIGHT, GP_BTN_DPAD_RIGHT },
};

static float norm_stick(const dev* d, int code, int value) {
    const struct input_absinfo* a = &d->info[code];
    float lo = (float)a->minimum, hi = (float)a->maximum;
    if (hi <= lo) return 0.0f;
    float centre = (lo + hi) * 0.5f;
    float v = (float)value - centre;
    if (v >= -(float)a->flat && v <= (float)a->flat) return 0.0f;
    float f = v / ((hi - lo) * 0.5f);
    return f < -1.0f ? -1.0f : (f > 1.0f ? 1.0f : f);
}

static float norm_trigger(const dev* d, int code, int value) {
    const struct input_absinfo* a = &d->info[code];
    float lo = (float)a->minimum, hi = (float)a->maximum;
    if (hi <= lo) return 0.0f;
    float f = ((float)value - lo) / (hi - lo);
    return f < 0.0f ? 0.0f : (f > 1.0f ? 1.0f : f);
}

static void set_bit(uint32_t* bits, int bit, int on) {
    if (on) *bits |= 1u << bit;
    else *bits &= ~(1u << bit);
}

static void apply_abs(dev* d, int code, int value) {
    d->info[code].value = value;
    if (code == ABS_HAT0X) d->hat_x = value;
    if (code == ABS_HAT0Y) d->hat_y = value;
    for (int ax = 0; ax < GP_AXIS_COUNT; ax++) {
        if (d->abs_of[ax] != code) continue;
        d->axes[ax] = ax >= GP_AXIS_LT ? norm_trigger(d, code, value) : norm_stick(d, code, value);
    }
}

static void apply_key(dev* d, int code, int on) {
    for (unsigned i = 0; i < sizeof k_buttons / sizeof k_buttons[0]; i++)
        if (k_buttons[i].code == code) set_bit(&d->buttons, k_buttons[i].bit, on);
    if (d->trigger_buttons) {
        if (code == BTN_TL2) d->axes[GP_AXIS_LT] = on ? 1.0f : 0.0f;
        if (code == BTN_TR2) d->axes[GP_AXIS_RT] = on ? 1.0f : 0.0f;
    }
}

static void hat_buttons(dev* d) {
    set_bit(&d->buttons, GP_BTN_DPAD_LEFT, d->hat_x < 0);
    set_bit(&d->buttons, GP_BTN_DPAD_RIGHT, d->hat_x > 0);
    set_bit(&d->buttons, GP_BTN_DPAD_UP, d->hat_y < 0);
    set_bit(&d->buttons, GP_BTN_DPAD_DOWN, d->hat_y > 0);
}

// Reads the whole current state: at open, and after SYN_DROPPED, when the kernel buffer overflowed.
static void resync(dev* d, int initial) {
    unsigned long keys[KEY_MAX / (8 * sizeof(long)) + 1];
    memset(keys, 0, sizeof keys);
    ioctl(d->fd, EVIOCGKEY(sizeof keys), keys);
    for (unsigned i = 0; i < sizeof k_buttons / sizeof k_buttons[0]; i++)
        apply_key(d, k_buttons[i].code, test_bit(keys, k_buttons[i].code));
    if (d->trigger_buttons) {
        apply_key(d, BTN_TL2, test_bit(keys, BTN_TL2));
        apply_key(d, BTN_TR2, test_bit(keys, BTN_TR2));
    }
    for (int code = 0; code < ABS_CNT; code++) {
        int used = code == ABS_HAT0X || code == ABS_HAT0Y;
        for (int ax = 0; ax < GP_AXIS_COUNT; ax++) used |= d->abs_of[ax] == code;
        if (!used) continue;
        struct input_absinfo a;
        if (ioctl(d->fd, EVIOCGABS(code), &a) != 0) continue;
        d->info[code] = a;
        // A pad that has not reported yet has absinfo.value 0. On an axis whose range starts at 0
        // that is the extreme, so the first report decides; until then sticks and triggers rest.
        int ax_stick = 0, ax_trig = 0;
        for (int ax = 0; ax < GP_AXIS_COUNT; ax++) {
            if (d->abs_of[ax] != code) continue;
            if (ax >= GP_AXIS_LT) ax_trig = 1;
            else ax_stick = 1;
        }
        if (initial && a.value == 0 && ((ax_stick && a.minimum >= 0) || (ax_trig && a.minimum < 0))) continue;
        apply_abs(d, code, a.value);
    }
    hat_buttons(d);
}

static int open_node(int node) {
    for (int i = 0; i < MAX_DEVS; i++)
        if (s_devs[i].fd >= 0 && s_devs[i].node == node) return 0;
    int slot = -1;
    for (int i = 0; i < MAX_DEVS; i++)
        if (s_devs[i].fd < 0) { slot = i; break; }
    if (slot < 0) return 0;

    char path[64];
    snprintf(path, sizeof path, DIR_PATH "/event%d", node);
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        if (errno == EACCES || errno == EPERM) note_denied(node);
        return 0;
    }
    unsigned long ev[EV_MAX / (8 * sizeof(long)) + 1];
    unsigned long key[KEY_MAX / (8 * sizeof(long)) + 1];
    unsigned long abs[ABS_MAX / (8 * sizeof(long)) + 1];
    memset(ev, 0, sizeof ev);
    memset(key, 0, sizeof key);
    memset(abs, 0, sizeof abs);
    ioctl(fd, EVIOCGBIT(0, sizeof ev), ev);
    ioctl(fd, EVIOCGBIT(EV_KEY, sizeof key), key);
    ioctl(fd, EVIOCGBIT(EV_ABS, sizeof abs), abs);
    if (!test_bit(ev, EV_KEY) || !test_bit(ev, EV_ABS) || !test_bit(key, BTN_SOUTH) || !test_bit(abs, ABS_X) ||
        !test_bit(abs, ABS_Y)) {
        close(fd);
        return 0;
    }

    dev* d = &s_devs[slot];
    memset(d, 0, sizeof *d);
    d->fd = fd;
    d->node = node;
    d->id = s_next_id++;
    for (int i = 0; i < GP_AXIS_COUNT; i++) d->abs_of[i] = -1;
    d->abs_of[GP_AXIS_LX] = ABS_X;
    d->abs_of[GP_AXIS_LY] = ABS_Y;
    int rs_rx = test_bit(abs, ABS_RX) && test_bit(abs, ABS_RY);
    int tr_gas = test_bit(abs, ABS_BRAKE) && test_bit(abs, ABS_GAS);
    int zrz = test_bit(abs, ABS_Z) && test_bit(abs, ABS_RZ);
    if (rs_rx) {
        d->abs_of[GP_AXIS_RX] = ABS_RX;
        d->abs_of[GP_AXIS_RY] = ABS_RY;
    } else if (zrz && tr_gas) {
        d->abs_of[GP_AXIS_RX] = ABS_Z;
        d->abs_of[GP_AXIS_RY] = ABS_RZ;
    }
    if (tr_gas) {
        d->abs_of[GP_AXIS_LT] = ABS_BRAKE;
        d->abs_of[GP_AXIS_RT] = ABS_GAS;
    } else if (zrz && rs_rx) {
        d->abs_of[GP_AXIS_LT] = ABS_Z;
        d->abs_of[GP_AXIS_RT] = ABS_RZ;
    } else if (test_bit(key, BTN_TL2) && test_bit(key, BTN_TR2)) {
        d->trigger_buttons = 1;
    }
    if (ioctl(fd, EVIOCGNAME(sizeof d->name), d->name) < 0 || !d->name[0]) snprintf(d->name, sizeof d->name, "Gamepad");
    resync(d, 1);
    forget_denied(node);
    return 1;
}

static void close_dev(dev* d) {
    if (d->fd >= 0) close(d->fd);
    d->fd = -1;
}

static int node_of(const char* name) {
    int n;
    char tail;
    if (sscanf(name, "event%d%c", &n, &tail) == 1) return n;
    return -1;
}

static void start(void) {
    s_started = 1;
    for (int i = 0; i < MAX_DEVS; i++) s_devs[i].fd = -1;
    s_inotify = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (s_inotify >= 0 && inotify_add_watch(s_inotify, DIR_PATH, IN_CREATE | IN_DELETE | IN_ATTRIB) < 0) {
        close(s_inotify);
        s_inotify = -1;
    }
    DIR* dir = opendir(DIR_PATH);
    if (dir) {
        struct dirent* e;
        while ((e = readdir(dir)) != NULL) {
            int node = node_of(e->d_name);
            if (node >= 0) open_node(node);
        }
        closedir(dir);
    }
}

static void watch_dir(void) {
    if (s_inotify < 0) return;
    char buf[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
    for (;;) {
        ssize_t n = read(s_inotify, buf, sizeof buf);
        if (n <= 0) return;
        for (char* p = buf; p < buf + n;) {
            const struct inotify_event* ie = (const struct inotify_event*)p;
            p += sizeof *ie + ie->len;
            if (!ie->len) continue;
            int node = node_of(ie->name);
            if (node < 0) continue;
            if (ie->mask & IN_DELETE) {
                forget_denied(node);
                for (int i = 0; i < MAX_DEVS; i++)
                    if (s_devs[i].fd >= 0 && s_devs[i].node == node) close_dev(&s_devs[i]);
            } else {
                open_node(node);
            }
        }
    }
}

static void drain(dev* d) {
    struct input_event ev[32];
    for (;;) {
        ssize_t n = read(d->fd, ev, sizeof ev);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errno != EAGAIN) close_dev(d);  // ENODEV: the pad went away
            return;
        }
        if (n == 0) {
            close_dev(d);
            return;
        }
        for (size_t i = 0; i < (size_t)n / sizeof ev[0]; i++) {
            const struct input_event* e = &ev[i];
            if (e->type == EV_KEY) apply_key(d, e->code, e->value != 0);
            else if (e->type == EV_ABS && e->code < ABS_CNT) {
                apply_abs(d, e->code, e->value);
                if (e->code == ABS_HAT0X || e->code == ABS_HAT0Y) hat_buttons(d);
            } else if (e->type == EV_SYN && e->code == SYN_DROPPED) {
                resync(d, 0);
            }
        }
    }
}

int gp_native_poll(gp_native_pad* out, int max) {
    if (!s_started) start();
    watch_dir();
    warn_if_denied();
    int n = 0;
    for (int i = 0; i < MAX_DEVS && n < max; i++) {
        dev* d = &s_devs[i];
        if (d->fd < 0) continue;
        drain(d);
        if (d->fd < 0) continue;
        gp_native_pad* p = &out[n++];
        memset(p, 0, sizeof *p);
        p->id = d->id;
        p->buttons = d->buttons;
        memcpy(p->axes, d->axes, sizeof p->axes);
        snprintf(p->name, sizeof p->name, "%s", d->name);
    }
    return n;
}
