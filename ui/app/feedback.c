// Window-thread effects only. No plugin can request focus or supply audio bytes.
#include <windows.h>
#include <mmsystem.h>
#include <psapi.h>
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

// Windows counts the calls, so each change is made exactly once. Only our own windows are affected.
int32_t pc_gui_pointer(int32_t show)
{
    static int hidden;
    if (hidden == !show) return 1;
    hidden = !show;
    ShowCursor(show ? TRUE : FALSE);
    return 1;
}

// Pinned pkg/ui/win/ui_win.h public ABI. Otherwise the Win32 shell consumes
// bare F11 itself, changing only the window and never delivering UI_KEY_F11.
extern void *blood_win_hwnd_for_host(uint64_t host);
extern uint32_t blood_win_set_titlebar(void *hwnd, float height, uint32_t flags,
                                       const float *rects, uint32_t count);

uint32_t pc_gui_route_f11(uint64_t host)
{
    const uint32_t no_f11 = 0x4u; // BLOOD_WIN_TITLEBAR_NO_F11
    // Exclude the full-height left rail (0..56) and right toolbar controls (144..)
    // from HTCAPTION so the brand gap (56..144) stays draggable while rail buttons click.
    const float actions[] = {
        0.0f, 0.0f, 56.0f, 36.0f,
        144.0f, 0.0f, 16384.0f, 36.0f,
    };
    return blood_win_set_titlebar(blood_win_hwnd_for_host(host), 36.0f, no_f11, actions, 2);
}

// Keep pkg/ui's own fullscreen flag in sync: it controls non-client hit tests,
// caption painting, rounded corners and restoration of the saved placement.
extern uint64_t blood_ui_toggle_fullscreen(uint64_t host);

int pc_gui_set_borderless(void *host_handle, int enable)
{
    const uint64_t host = (uint64_t)(uintptr_t)host_handle;
    HWND hwnd = blood_win_hwnd_for_host(host);
    if (!hwnd) return 0;
    const wchar_t *property = L"PlayCaddy.Borderless";
    const int active = GetPropW(hwnd, property) != NULL;
    if (active == !!enable) return 1;
    if (!enable) {
        if (!blood_ui_toggle_fullscreen(host)) return 0;
        RemovePropW(hwnd, property);
        return 1;
    }
    MONITORINFO info = {0};
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &info)) return 0;
    // The pinned host saves GWL_STYLE + WINDOWPLACEMENT before the first
    // frame change. Use that single restore owner, including on rollback.
    if (!blood_ui_toggle_fullscreen(host)) return 0;
    RECT r = info.rcMonitor;
    SetLastError(0);
    LONG_PTR previous = SetWindowLongPtrW(hwnd, GWL_STYLE, (LONG_PTR)(WS_POPUP | WS_VISIBLE));
    if ((!previous && GetLastError()) ||
        !SetWindowPos(hwnd, HWND_TOP, r.left, r.top, r.right - r.left, r.bottom - r.top,
                      SWP_FRAMECHANGED | SWP_SHOWWINDOW) ||
        !SetPropW(hwnd, property, (HANDLE)(uintptr_t)1)) {
        (void)blood_ui_toggle_fullscreen(host);
        return 0;
    }
    return 1;
}

#include <xinput.h>

// Return the digital XInput mask plus the left stick in a single sample.
uint64_t pc_gui_pad(void)
{
    static DWORD slot;
    static ULONGLONG retry;
    const ULONGLONG now = GetTickCount64();
    if (now < retry) return 0;
    for (DWORD i = 0; i < XUSER_MAX_COUNT; ++i) {
        XINPUT_STATE state;
        if (XInputGetState(slot, &state) == ERROR_SUCCESS) {
            return state.Gamepad.wButtons | ((uint64_t)(uint16_t)state.Gamepad.sThumbLX << 16)
                 | ((uint64_t)(uint16_t)state.Gamepad.sThumbLY << 32);
        }
        slot = (slot + 1) % XUSER_MAX_COUNT;
    }
    retry = now + 1000;
    return 0;
}

// Kilobytes for the photo tool's log: 0 private working set (the figure the project promises),
// 1 private commit, 2 what the heap keeps from Windows, 3 what the app really has in it.
uint64_t pc_gui_memory_kb(uint32_t what)
{
    if (what >= 2) {
        HEAP_SUMMARY heap = {0};
        heap.cb = sizeof(heap);
        if (!HeapSummary(GetProcessHeap(), 0, &heap)) return 0;
        return (what == 2 ? heap.cbCommitted : heap.cbAllocated) / 1024;
    }
    // PROCESS_MEMORY_COUNTERS_EX2, spelled out because older SDKs lack it.
    struct { PROCESS_MEMORY_COUNTERS_EX base; SIZE_T private_set; ULONG64 shared_commit; } counters = {0};
    counters.base.cb = sizeof(counters);
    if (GetProcessMemoryInfo(GetCurrentProcess(), (PROCESS_MEMORY_COUNTERS *)&counters, sizeof(counters)))
        return (what == 0 ? counters.private_set : counters.base.PrivateUsage) / 1024;
    counters.base.cb = sizeof(counters.base);
    if (what == 0 || !GetProcessMemoryInfo(GetCurrentProcess(), (PROCESS_MEMORY_COUNTERS *)&counters, sizeof(counters.base))) return 0;
    return counters.base.PrivateUsage / 1024;
}

// Same letters in the window as in the photos. pkg/ui otherwise adds coloured ClearType edges, only
// where text lies on a solid colour, and keeps 32 MB of extra letter pictures for them.
int32_t pc_gui_plain_letters(void)
{
    return SetEnvironmentVariableA("BLOOD_UI_CLEARTYPE", "0");
}

// Hands the free pages of every heap back to Windows.
int32_t pc_gui_give_back(void)
{
    HEAP_OPTIMIZE_RESOURCES_INFORMATION info = { HEAP_OPTIMIZE_RESOURCES_CURRENT_VERSION, 0 };
    return HeapSetInformation(NULL, HeapOptimizeResources, &info, sizeof(info));
}
