// macOS backend on the GameController framework: Xbox, PlayStation, Switch Pro and MFi pads,
// over USB or Bluetooth. Paired controllers appear in [GCController controllers] on their own.
#import <GameController/GameController.h>
#include <string.h>
#include "gamepad_native.h"

static void set_btn(uint32_t* bits, int bit, GCControllerButtonInput* b) {
    if (b != nil && b.pressed) *bits |= (1u << bit);
}

int gp_native_poll(gp_native_pad* out, int max) {
    @autoreleasepool {
        int n = 0;
        for (GCController* c in [GCController controllers]) {
            if (n >= max) break;
            GCExtendedGamepad* g = c.extendedGamepad;
            if (g == nil) continue;
            gp_native_pad* p = &out[n++];
            memset(p, 0, sizeof(*p));
            p->id = (uint64_t)(uintptr_t)(__bridge void*)c;
            uint32_t b = 0;
            set_btn(&b, GP_BTN_A, g.buttonA);
            set_btn(&b, GP_BTN_B, g.buttonB);
            set_btn(&b, GP_BTN_X, g.buttonX);
            set_btn(&b, GP_BTN_Y, g.buttonY);
            set_btn(&b, GP_BTN_LB, g.leftShoulder);
            set_btn(&b, GP_BTN_RB, g.rightShoulder);
            set_btn(&b, GP_BTN_BACK, g.buttonOptions);
            set_btn(&b, GP_BTN_START, g.buttonMenu);
            set_btn(&b, GP_BTN_GUIDE, g.buttonHome);
            set_btn(&b, GP_BTN_LSTICK, g.leftThumbstickButton);
            set_btn(&b, GP_BTN_RSTICK, g.rightThumbstickButton);
            set_btn(&b, GP_BTN_DPAD_UP, g.dpad.up);
            set_btn(&b, GP_BTN_DPAD_DOWN, g.dpad.down);
            set_btn(&b, GP_BTN_DPAD_LEFT, g.dpad.left);
            set_btn(&b, GP_BTN_DPAD_RIGHT, g.dpad.right);
            p->buttons = b;
            // GameController reports stick y up; the engine uses y down like the screen.
            p->axes[GP_AXIS_LX] = g.leftThumbstick.xAxis.value;
            p->axes[GP_AXIS_LY] = -g.leftThumbstick.yAxis.value;
            p->axes[GP_AXIS_RX] = g.rightThumbstick.xAxis.value;
            p->axes[GP_AXIS_RY] = -g.rightThumbstick.yAxis.value;
            p->axes[GP_AXIS_LT] = g.leftTrigger.value;
            p->axes[GP_AXIS_RT] = g.rightTrigger.value;
            const char* name = c.vendorName ? c.vendorName.UTF8String : "Gamepad";
            strncpy(p->name, name, sizeof(p->name) - 1);
        }
        return n;
    }
}
