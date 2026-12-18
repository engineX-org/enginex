// Native gamepad backend contract, implemented once per platform.
#pragma once
#include <stdint.h>

#define GP_NATIVE_MAX_PADS 4

// Button bits, in the order of gamepad.zig Button.
enum {
    GP_BTN_A, GP_BTN_B, GP_BTN_X, GP_BTN_Y,
    GP_BTN_LB, GP_BTN_RB, GP_BTN_BACK, GP_BTN_START, GP_BTN_GUIDE,
    GP_BTN_LSTICK, GP_BTN_RSTICK,
    GP_BTN_DPAD_UP, GP_BTN_DPAD_DOWN, GP_BTN_DPAD_LEFT, GP_BTN_DPAD_RIGHT,
};

// Axes in the order of gamepad.zig Axis. Sticks are -1..1 with y down, triggers 0..1.
enum { GP_AXIS_LX, GP_AXIS_LY, GP_AXIS_RX, GP_AXIS_RY, GP_AXIS_LT, GP_AXIS_RT, GP_AXIS_COUNT };

typedef struct gp_native_pad {
    uint64_t id;        // stable while the pad stays connected
    uint32_t buttons;   // bit per GP_BTN_*
    float axes[GP_AXIS_COUNT];
    char name[64];
} gp_native_pad;

// Fills up to `max` connected pads and returns how many. Call on the main thread.
int gp_native_poll(gp_native_pad* out, int max);
