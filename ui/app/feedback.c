// Window-thread effects only. No plugin can request focus or supply audio bytes.
#include <windows.h>
#include <mmsystem.h>
#include <stdint.h>
#include <string.h>

// PlaySound retains the pointer during async playback. Keep exactly one local
// copy (largest cue: 720 ms, 48 kHz stereo PCM16), stop before replacing it.
int32_t pc_gui_cue(const uint8_t *wav, size_t length)
{
    static char buffer[144000];
    PlaySoundA(NULL, NULL, 0);
    if (!length) return 1;
    if (length > sizeof(buffer)) return 0;
    memcpy(buffer, wav, length);
    return PlaySoundA(buffer, NULL, SND_ASYNC | SND_MEMORY | SND_NODEFAULT);
}

// Explicit Resume only. GameHost tracks the active session, not a window
// handle: yield our own window instead of activating an unverified process.
int32_t pc_gui_yield(void)
{
    HWND window = GetActiveWindow();
    if (!window || window != GetForegroundWindow()) return 0;
    return ShowWindowAsync(window, SW_MINIMIZE);
}

// Pinned pkg/ui/win/ui_win.h public ABI. Otherwise the Win32 shell consumes
// bare F11 itself, changing only the window and never delivering UI_KEY_F11.
extern void *blood_win_hwnd_for_host(uint64_t host);
extern uint32_t blood_win_set_titlebar(void *hwnd, float height, uint32_t flags,
                                       const float *rects, uint32_t count);

uint32_t pc_gui_route_f11(uint64_t host)
{
    const uint32_t no_f11 = 0x4u; // BLOOD_WIN_TITLEBAR_NO_F11
    const float actions[] = {360.0f, 0.0f, 16384.0f, 36.0f};
    return blood_win_set_titlebar(blood_win_hwnd_for_host(host), 36.0f, no_f11, actions, 1);
}
