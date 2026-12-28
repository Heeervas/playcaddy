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

#include "icons/icons.h"

// The picture of that style nearest to the size asked for, from above if there is one.
static HICON pc_gui_icon(uint32_t icon, int width, int height)
{
    const size_t sizes = sizeof brand_icons[0] / sizeof brand_icons[0][0];
    size_t i = 0;
    while (i + 1 < sizes && brand_icons[icon - 1][i].side < width) ++i;
    return CreateIconFromResourceEx((PBYTE)brand_icons[icon - 1][i].words, brand_icons[icon - 1][i].bytes,
                                    TRUE, 0x00030000, width, height, LR_DEFAULTCOLOR);
}

// Called every turn, and does nothing until the style, the window or its scale changes. pkg/ui puts
// the program's icon back when the scale changes, so that is one of the moments. The pictures are
// constants of 32-bit pixels: nothing is read from a file or unpacked. Pass icon == 0 on window
// teardown to release the final owned HICON handles and reset the cache.
int32_t pc_gui_window_icon(uint64_t host, uint32_t icon)
{
    static HWND dressed;
    static uint32_t worn;
    static UINT scale;
    static HICON held[2];
    static HWND failed_window;
    static uint32_t failed_icon;
    static UINT failed_scale;

    if (icon == 0) {
        if (dressed && IsWindow(dressed)) {
            SendMessageW(dressed, WM_SETICON, ICON_SMALL, 0);
            SendMessageW(dressed, WM_SETICON, ICON_BIG, 0);
        }
        for (int i = 0; i < 2; ++i) {
            if (held[i]) { DestroyIcon(held[i]); held[i] = NULL; }
        }
        dressed = NULL;
        worn = 0;
        scale = 0;
        failed_window = NULL;
        failed_icon = 0;
        failed_scale = 0;
        return 1;
    }

    if (dressed && !IsWindow(dressed)) {
        for (int i = 0; i < 2; ++i) {
            if (held[i]) { DestroyIcon(held[i]); held[i] = NULL; }
        }
        dressed = NULL;
        worn = 0;
        scale = 0;
    }

    HWND window = blood_win_hwnd_for_host(host);
    if (!window || !IsWindow(window) || icon > sizeof brand_icons / sizeof brand_icons[0]) return 0;
    const UINT dpi = GetDpiForWindow(window);
    if (!dpi) return 0;
    if (window == dressed && icon == worn && dpi == scale) return 1;
    if (window == failed_window && icon == failed_icon && dpi == failed_scale) return 0;

    const int width[2] = { SM_CXSMICON, SM_CXICON }, height[2] = { SM_CYSMICON, SM_CYICON };
    const WPARAM place[2] = { ICON_SMALL, ICON_BIG };
    HICON next[2];
    for (int i = 0; i < 2; ++i) {
        next[i] = pc_gui_icon(icon, GetSystemMetricsForDpi(width[i], dpi), GetSystemMetricsForDpi(height[i], dpi));
    }
    if (!next[0] || !next[1]) {
        for (int i = 0; i < 2; ++i) if (next[i]) DestroyIcon(next[i]);
        failed_window = window;
        failed_icon = icon;
        failed_scale = dpi;
        return 0;
    }
    for (int i = 0; i < 2; ++i) {
        SendMessageW(window, WM_SETICON, place[i], (LPARAM)next[i]);
        // The window has let go of the previous handle by now.
        if (held[i]) DestroyIcon(held[i]);
        held[i] = next[i];
    }
    dressed = window;
    worn = icon;
    scale = dpi;
    failed_window = NULL;
    failed_icon = 0;
    failed_scale = 0;
    return 1;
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

static uint64_t private_resident(HANDLE process, SIZE_T working_set_bytes)
{
    // Older Windows releases do not fill the EX2 extension. Count only
    // non-shareable resident pages, never substitute total WS or PrivateUsage.
    SYSTEM_INFO system;
    GetSystemInfo(&system);
    SIZE_T pages = working_set_bytes / system.dwPageSize + 4096;
    for (unsigned attempt = 0; attempt < 2; ++attempt) {
        if (pages >= MAXDWORD / sizeof(PSAPI_WORKING_SET_BLOCK)) { return 0; }
        DWORD bytes = (DWORD)(sizeof(PSAPI_WORKING_SET_INFORMATION) +
                              (pages - 1) * sizeof(PSAPI_WORKING_SET_BLOCK));
        PSAPI_WORKING_SET_INFORMATION *ws = HeapAlloc(GetProcessHeap(), 0, bytes);
        if (!ws) { return 0; }
        if (QueryWorkingSet(process, ws, bytes)) {
            SIZE_T count = 0;
            for (SIZE_T i = 0; i < ws->NumberOfEntries; ++i) {
                if (!ws->WorkingSetInfo[i].Shared) { ++count; }
            }
            HeapFree(GetProcessHeap(), 0, ws);
            return count * system.dwPageSize;
        }
        DWORD error = GetLastError();
        HeapFree(GetProcessHeap(), 0, ws);
        if (error != ERROR_BAD_LENGTH) { break; }
        pages *= 2;
    }
    return 0;
}

typedef struct {
    uint64_t working_set_bytes;
    uint64_t private_working_set_bytes;
    uint64_t private_commit_bytes;
    uint64_t heap_allocated_bytes;
    uint64_t heap_committed_bytes;
} memory_sample;

static memory_sample sample_memory(void)
{
    memory_sample sample = {0};
    HEAP_SUMMARY heap = {0};
    heap.cb = sizeof(heap);
    if (HeapSummary(GetProcessHeap(), 0, &heap)) {
        sample.heap_allocated_bytes = heap.cbAllocated;
        sample.heap_committed_bytes = heap.cbCommitted;
    }
    // PROCESS_MEMORY_COUNTERS_EX2, spelled out because older SDKs lack it.
    struct { PROCESS_MEMORY_COUNTERS_EX base; SIZE_T private_set; ULONG64 shared_commit; } counters = {0};
    HANDLE process = GetCurrentProcess();
    counters.base.cb = sizeof(counters);
    if (!GetProcessMemoryInfo(process, (PROCESS_MEMORY_COUNTERS *)&counters, sizeof(counters))) {
        counters.base.cb = sizeof(counters.base);
        if (!GetProcessMemoryInfo(process, (PROCESS_MEMORY_COUNTERS *)&counters, sizeof(counters.base))) { return sample; }
        counters.private_set = 0;
    }
    sample.working_set_bytes = counters.base.WorkingSetSize;
    sample.private_commit_bytes = counters.base.PrivateUsage;
    sample.private_working_set_bytes = counters.private_set ? counters.private_set :
        private_resident(process, sample.working_set_bytes);
    return sample;
}

// One snapshot per checkpoint, in bytes. Zero means unavailable, not a pass.
void pc_gui_memory_bytes(uint64_t *out, size_t count)
{
    if (!out || count < 4) { return; }
    const memory_sample sample = sample_memory();
    out[0] = sample.working_set_bytes;
    out[1] = sample.private_working_set_bytes;
    out[2] = sample.private_commit_bytes;
    out[3] = sample.heap_allocated_bytes;
}

// Keep the capture tool's selector order and units.
uint64_t pc_gui_memory_kb(uint32_t what)
{
    const memory_sample sample = sample_memory();
    switch (what) {
    case 0: return sample.private_working_set_bytes / 1024;
    case 1: return sample.private_commit_bytes / 1024;
    case 2: return sample.heap_committed_bytes / 1024;
    case 3: return sample.heap_allocated_bytes / 1024;
    default: return 0;
    }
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
