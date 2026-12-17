// Windows gamepad backend: XInput, up to four Xbox-layout pads. The DLL is loaded at the first
// poll (xinput1_4.dll, then xinput9_1_0.dll); when neither loads there are no pads.
// The public XInput API has no guide button, so GP_BTN_GUIDE stays 0.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <xinput.h>
#include <stdio.h>
#include "gamepad_native.h"

typedef DWORD (WINAPI *xinput_get_state_fn)(DWORD, XINPUT_STATE*);

static xinput_get_state_fn s_get_state;
static int s_loaded;

static void load_xinput(void) {
    s_loaded = 1;
    const char* dlls[] = { "xinput1_4.dll", "xinput9_1_0.dll" };
    for (int i = 0; i < 2 && !s_get_state; i++) {
        HMODULE m = LoadLibraryA(dlls[i]);
        if (m) s_get_state = (xinput_get_state_fn)(void*)GetProcAddress(m, "XInputGetState");
    }
}

static float stick(SHORT v) {
    float f = (float)v / (v < 0 ? 32768.0f : 32767.0f);
    return f < -1.0f ? -1.0f : (f > 1.0f ? 1.0f : f);
}

static uint32_t map_buttons(WORD b) {
    static const struct { WORD mask; int bit; } table[] = {
        { XINPUT_GAMEPAD_A, GP_BTN_A }, { XINPUT_GAMEPAD_B, GP_BTN_B },
        { XINPUT_GAMEPAD_X, GP_BTN_X }, { XINPUT_GAMEPAD_Y, GP_BTN_Y },
        { XINPUT_GAMEPAD_LEFT_SHOULDER, GP_BTN_LB }, { XINPUT_GAMEPAD_RIGHT_SHOULDER, GP_BTN_RB },
        { XINPUT_GAMEPAD_BACK, GP_BTN_BACK }, { XINPUT_GAMEPAD_START, GP_BTN_START },
        { XINPUT_GAMEPAD_LEFT_THUMB, GP_BTN_LSTICK }, { XINPUT_GAMEPAD_RIGHT_THUMB, GP_BTN_RSTICK },
        { XINPUT_GAMEPAD_DPAD_UP, GP_BTN_DPAD_UP }, { XINPUT_GAMEPAD_DPAD_DOWN, GP_BTN_DPAD_DOWN },
        { XINPUT_GAMEPAD_DPAD_LEFT, GP_BTN_DPAD_LEFT }, { XINPUT_GAMEPAD_DPAD_RIGHT, GP_BTN_DPAD_RIGHT },
    };
    uint32_t out = 0;
    for (unsigned i = 0; i < sizeof table / sizeof table[0]; i++)
        if (b & table[i].mask) out |= 1u << table[i].bit;
    return out;
}

int gp_native_poll(gp_native_pad* out, int max) {
    if (!s_loaded) load_xinput();
    if (!s_get_state) return 0;
    int n = 0;
    for (DWORD slot = 0; slot < XUSER_MAX_COUNT && n < max; slot++) {
        XINPUT_STATE st;
        if (s_get_state(slot, &st) != ERROR_SUCCESS) continue;
        gp_native_pad* p = &out[n++];
        p->id = (uint64_t)slot + 1;
        p->buttons = map_buttons(st.Gamepad.wButtons);
        p->axes[GP_AXIS_LX] = stick(st.Gamepad.sThumbLX);
        p->axes[GP_AXIS_LY] = -stick(st.Gamepad.sThumbLY);
        p->axes[GP_AXIS_RX] = stick(st.Gamepad.sThumbRX);
        p->axes[GP_AXIS_RY] = -stick(st.Gamepad.sThumbRY);
        p->axes[GP_AXIS_LT] = (float)st.Gamepad.bLeftTrigger / 255.0f;
        p->axes[GP_AXIS_RT] = (float)st.Gamepad.bRightTrigger / 255.0f;
        snprintf(p->name, sizeof p->name, "XInput pad %u", (unsigned)slot + 1);
    }
    return n;
}
