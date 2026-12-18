// Fallback for platforms without a native backend yet: no pads are ever connected.
#include "gamepad_native.h"

int gp_native_poll(gp_native_pad* out, int max) {
    (void)out;
    (void)max;
    return 0;
}
