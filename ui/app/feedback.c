// Window-thread effects only. No plugin can request focus or supply audio bytes.
#include <windows.h>
#include <shellapi.h>
#include <mmsystem.h>
#include <psapi.h>
#include <stdint.h>
#include <string.h>

// PlaySound retains the pointer during async playback and can take WinMM locks.
// Keep one tiny background audio thread + 144 KB buffer so Fullscreen D-pad
// cues never stall the 144 Hz UI thread.
static struct {
    SRWLOCK lock;
    HANDLE event;
    HANDLE thread;
    char pending[144000];
    size_t pending_len;
    int pending_has;
    char playing[144000];
} cue_worker = { SRWLOCK_INIT };

static DWORD WINAPI cue_thread_proc(void *unused)
{
    (void)unused;
    while (WaitForSingleObject(cue_worker.event, INFINITE) == WAIT_OBJECT_0) {
        int has = 0;
        AcquireSRWLockShared(&cue_worker.lock);
        has = cue_worker.pending_has;
        ReleaseSRWLockShared(&cue_worker.lock);
        if (!has) { continue; }
        // Stop WinMM async playback BEFORE copying into cue_worker.playing so WinMM never reads torn bytes.
        PlaySoundA(NULL, NULL, 0);
        size_t len = 0;
        AcquireSRWLockExclusive(&cue_worker.lock);
        if (cue_worker.pending_has) {
            len = cue_worker.pending_len;
            if (len > 0) { memcpy(cue_worker.playing, cue_worker.pending, len); }
            cue_worker.pending_has = 0;
        }
        ReleaseSRWLockExclusive(&cue_worker.lock);
        if (len > 0) {
            PlaySoundA(cue_worker.playing, NULL, SND_ASYNC | SND_MEMORY | SND_NODEFAULT);
        }
    }
    return 0;
}

int32_t pc_gui_cue(const uint8_t *wav, size_t length)
{
    if (length > sizeof(cue_worker.pending) || (length > 0 && !wav)) return 0;
    if (!cue_worker.event) {
        cue_worker.event = CreateEventW(NULL, FALSE, FALSE, NULL);
        if (!cue_worker.event) return 0;
        cue_worker.thread = CreateThread(NULL, 0, cue_thread_proc, NULL, 0, NULL);
        if (!cue_worker.thread) {
            CloseHandle(cue_worker.event);
            cue_worker.event = NULL;
            return 0;
        }
    }
    AcquireSRWLockExclusive(&cue_worker.lock);
    cue_worker.pending_len = length;
    if (length > 0) { memcpy(cue_worker.pending, wav, length); }
    cue_worker.pending_has = 1;
    ReleaseSRWLockExclusive(&cue_worker.lock);
    SetEvent(cue_worker.event);
    return 1;
}

// Dynamic dwmapi lookup avoids extra linker flags while giving zero-flash cloaking
// on cold start, tray restore, and Desktop <-> Fullscreen borderless transitions.
extern void *blood_win_hwnd_for_host(uint64_t host);
typedef HRESULT (WINAPI *dwm_set_attr_fn)(HWND, DWORD, LPCVOID, DWORD);
typedef HRESULT (WINAPI *dwm_flush_fn)(void);
static const wchar_t *const k_user_cloaked_prop = L"PlayCaddy.UserCloaked";

static void load_dwm_procs(dwm_set_attr_fn *out_set, dwm_flush_fn *out_flush)
{
    static int tried;
    static dwm_set_attr_fn fn_set;
    static dwm_flush_fn fn_flush;
    if (!tried) {
        tried = 1;
        HMODULE mod = GetModuleHandleW(L"dwmapi.dll");
        if (!mod) { mod = LoadLibraryExW(L"dwmapi.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32); }
        if (mod) {
            fn_set = (dwm_set_attr_fn)(void *)GetProcAddress(mod, "DwmSetWindowAttribute");
            fn_flush = (dwm_flush_fn)(void *)GetProcAddress(mod, "DwmFlush");
        }
    }
    if (out_set) { *out_set = fn_set; }
    if (out_flush) { *out_flush = fn_flush; }
}

static void apply_dwm_cloak(HWND hwnd, int cloak)
{
    dwm_set_attr_fn fn_set = NULL;
    dwm_flush_fn fn_flush = NULL;
    load_dwm_procs(&fn_set, &fn_flush);
    if (!fn_set || !hwnd || !IsWindow(hwnd)) return;
    if (!cloak && fn_flush) { (void)fn_flush(); }
    BOOL val = cloak ? TRUE : FALSE;
    (void)fn_set(hwnd, 13u, &val, sizeof(val)); // DWMWA_CLOAK
}

int32_t pc_gui_set_cloak(uint64_t host, int32_t cloak)
{
    HWND hwnd = host ? blood_win_hwnd_for_host(host) : NULL;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    if (cloak) { SetPropW(hwnd, k_user_cloaked_prop, (HANDLE)(uintptr_t)1); }
    else { RemovePropW(hwnd, k_user_cloaked_prop); }
    apply_dwm_cloak(hwnd, cloak ? 1 : 0);
    return 1;
}

// The GUI thread owns this HWND. Never minimize an unrelated active window
// (or take focus back from a game that won the race to the foreground).
static HWND gui_window;
int32_t pc_gui_yield(void)
{
    if (!gui_window || !IsWindow(gui_window)) { return 0; }
    ShowWindow(gui_window, gui_window == GetForegroundWindow() ? SW_MINIMIZE : SW_SHOWMINNOACTIVE);
    return IsIconic(gui_window);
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
extern uint32_t blood_win_set_titlebar(void *hwnd, float height, uint32_t flags,
                                       const float *rects, uint32_t count);

uint32_t pc_gui_monitor_hz(uint64_t host)
{
    HWND hwnd = host ? blood_win_hwnd_for_host(host) : NULL;
    if (!hwnd || !IsWindow(hwnd)) return 0;
    HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONULL);
    MONITORINFOEXW info = {0};
    info.cbSize = sizeof(info);
    if (!monitor || !GetMonitorInfoW(monitor, (MONITORINFO *)&info)) return 0;
    DEVMODEW mode = {0};
    mode.dmSize = sizeof(mode);
    if (!EnumDisplaySettingsW(info.szDevice, ENUM_CURRENT_SETTINGS, &mode) ||
        !(mode.dmFields & DM_DISPLAYFREQUENCY) || mode.dmDisplayFrequency <= 1) return 0;
    return mode.dmDisplayFrequency;
}

int32_t pc_gui_gamebar_nexus(void)
{
    DWORD type = 0, value = 0, bytes = sizeof(value);
    LSTATUS result = RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\GameBar",
        L"UseNexusForGameBarEnabled", RRF_RT_REG_DWORD, &type, &value, &bytes);
    if (result == ERROR_FILE_NOT_FOUND || result == ERROR_PATH_NOT_FOUND) return 1;
    if (result != ERROR_SUCCESS || type != REG_DWORD || bytes != sizeof(value) || value > 1) return -2;
    return value ? 1 : 0;
}

void pc_gui_hide(uint64_t host)
{
    HWND hwnd = blood_win_hwnd_for_host(host);
    if (hwnd != NULL && IsWindow(hwnd)) { ShowWindow(hwnd, SW_HIDE); }
}

uint32_t pc_gui_route_f11(uint64_t host)
{
    const uint32_t no_f11 = 0x4u; // BLOOD_WIN_TITLEBAR_NO_F11
    // The title bar is the whole top bar: 56 points, like toolbar_height in
    // ui/renderer/workspace.blood. Everything in it that can be pressed must be in `actions`,
    // for its full height, or Windows drags the window instead of clicking (SP-01):
    //   x 0..56    the rail, whose first icon starts at y = 12;
    //   x 56..144  the brand, in no rect: the one part that drags the window;
    //   x 144..    search, views, filters, Add, Sync, the activity bell and its status line.
    // This is called once at startup, so the last rect cannot follow the width of the window. It is
    // as wide as the API allows instead. The shell tests the minimize, maximize and close buttons
    // (top 32 points) before these rects, so it never hides them.
    const float bar = 56.0f;
    const float actions[] = {
        0.0f, 0.0f, 56.0f, bar,
        144.0f, 0.0f, 16384.0f, bar,
    };
    gui_window = blood_win_hwnd_for_host(host);
    return blood_win_set_titlebar(gui_window, bar, no_f11, actions, 2);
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
        gui_window = NULL;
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
    const int user_cloaked = GetPropW(hwnd, k_user_cloaked_prop) != NULL;
    if (!enable) {
        int ok = blood_ui_toggle_fullscreen(host) != 0;
        if (ok) { RemovePropW(hwnd, property); }
        return ok;
    }
    MONITORINFO info = {0};
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &info)) {
        return 0;
    }
    // If start_hidden created the window without WS_VISIBLE, establish visible style & normal
    // placement while cloaked and non-activating so blood_ui_toggle_fullscreen snapshots a visible
    // Desktop restore state without flashing or stealing focus.
    if (!(GetWindowLongPtrW(hwnd, GWL_STYLE) & WS_VISIBLE)) {
        ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    }
    // The pinned host saves GWL_STYLE + WINDOWPLACEMENT before the first
    // frame change. Use that single restore owner, including on rollback.
    if (!blood_ui_toggle_fullscreen(host)) {
        return 0;
    }
    RECT r = info.rcMonitor;
    SetLastError(0);
    LONG_PTR previous = SetWindowLongPtrW(hwnd, GWL_STYLE, (LONG_PTR)(WS_POPUP | WS_VISIBLE));
    const UINT swp_flags = SWP_FRAMECHANGED | (user_cloaked ? SWP_NOACTIVATE : SWP_SHOWWINDOW);
    if ((!previous && GetLastError()) ||
        !SetWindowPos(hwnd, HWND_TOP, r.left, r.top, r.right - r.left, r.bottom - r.top, swp_flags) ||
        !SetPropW(hwnd, property, (HANDLE)(uintptr_t)1)) {
        (void)blood_ui_toggle_fullscreen(host);
        return 0;
    }
    return 1;
}

#include <xinput.h>

// The documented XInputGetState leaves out the Guide button (0x0400). Its twin with the button is exported by
// ordinal 100 alone, from XInput 1.4, and its state may carry one more word at the end. Looked for once, in System32
// only; without it everything else works as before.
typedef DWORD (WINAPI *pad_reader)(DWORD slot, XINPUT_STATE *state);
static pad_reader with_guide;
static DWORD read_pad(DWORD slot, XINPUT_STATE *state)
{
    static int looked;
    if (!looked) {
        looked = 1;
        HMODULE library = LoadLibraryExW(L"xinput1_4.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (library) { with_guide = (pad_reader)(void *)GetProcAddress(library, (LPCSTR)(uintptr_t)100); }
    }
    union { XINPUT_STATE state; uint8_t room[64]; } raw = {0};
    const DWORD result = with_guide ? with_guide(slot, &raw.state) : XInputGetState(slot, &raw.state);
    *state = raw.state;
    return result;
}

// Return the digital XInput mask plus the left stick in a single sample.
uint64_t pc_gui_pad(void)
{
    static DWORD slot;
    static ULONGLONG retry;
    const ULONGLONG now = GetTickCount64();
    if (now < retry) return 0;
    for (DWORD i = 0; i < XUSER_MAX_COUNT; ++i) {
        XINPUT_STATE state;
        if (read_pad(slot, &state) == ERROR_SUCCESS) {
            return (1ULL << 48) | ((uint64_t)(with_guide != NULL) << 49) | state.Gamepad.wButtons | ((uint64_t)(uint16_t)state.Gamepad.sThumbLX << 16)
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
    if (count >= 5) out[4] = sample.heap_committed_bytes;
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


int32_t pc_gui_trim_memory(int32_t trim)
{
    int32_t ok = pc_gui_give_back();
    if (trim && !SetProcessWorkingSetSizeEx(GetCurrentProcess(), (SIZE_T)-1, (SIZE_T)-1, 0)) { return 0; }
    return ok;
}

// Only a settings delta reaches this worker, never startup, capture or a preview.
int32_t pc_gui_set_start_on_boot(int32_t enable)
{
    static const WCHAR key[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
    HKEY run;
    if (!enable) {
        LSTATUS status = RegOpenKeyExW(HKEY_CURRENT_USER, key, 0, KEY_SET_VALUE, &run);
        if (status == ERROR_FILE_NOT_FOUND) { return 1; }
        if (status != ERROR_SUCCESS) { return 0; }
        status = RegDeleteValueW(run, L"PlayCaddy");
        RegCloseKey(run);
        return status == ERROR_SUCCESS || status == ERROR_FILE_NOT_FOUND;
    }
    // Run commands have a 260-character limit, including quotes.
    WCHAR path[261] = {L'"'};
    DWORD n = GetModuleFileNameW(NULL, path + 1, 259);
    if (!n || n >= 259) { return 0; }
    path[n + 1] = L'"';
    path[n + 2] = 0;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, key, 0, NULL, 0, KEY_SET_VALUE, NULL, &run, NULL) != ERROR_SUCCESS) { return 0; }
    LSTATUS status = RegSetValueExW(run, L"PlayCaddy", 0, REG_SZ, (const BYTE *)path, (n + 3) * sizeof(WCHAR));
    RegCloseKey(run);
    return status == ERROR_SUCCESS;
}

// The menu has its own message loop. Even if it stays open the GUI thread
// must keep replying to GameHost. No Blood pointers cross this boundary.
#define PC_TRAY (WM_APP + 0x42)
#define PC_STYLE (WM_APP + 0x43)
#define PC_STOP (WM_APP + 0x44)
enum { PC_OPEN = 1, PC_FULL, PC_EXIT, PC_FIRST_GAME = 10, PC_GAMES = 8 };
typedef struct { int64_t id; WCHAR title[193]; } QuickGame;
static struct {
    HANDLE thread, started;
    HWND host;
    UINT taskbar, style;
    NOTIFYICONDATAW icon;
    BOOL menu;
    volatile LONG ready;
    volatile LONG64 command;
    SRWLOCK lock;
    QuickGame games[PC_GAMES];
} tray;

static void tray_icon(void)
{
    NOTIFYICONDATAW *icon = &tray.icon;
    HICON next = pc_gui_icon(tray.style, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON));
    if (next) {
        if (icon->hIcon) { DestroyIcon(icon->hIcon); }
        icon->hIcon = next;
    }
    BOOL ok = icon->hIcon && Shell_NotifyIconW(NIM_MODIFY, icon);
    if (!ok && icon->hIcon && Shell_NotifyIconW(NIM_ADD, icon)) {
        icon->uVersion = NOTIFYICON_VERSION_4;
        ok = Shell_NotifyIconW(NIM_SETVERSION, icon);
        if (!ok) { Shell_NotifyIconW(NIM_DELETE, icon); }
    }
    InterlockedExchange(&tray.ready, ok);
    if (ok) { KillTimer(tray.host, 1); }
    else { SetTimer(tray.host, 1, 2000, NULL); }
}

// Positive commands carry the actual game id, not a mutable menu ordinal.
static void tray_command(LONG64 value)
{
    if (value == -PC_EXIT) { InterlockedExchange64(&tray.command, value); }
    else { InterlockedCompareExchange64(&tray.command, value, 0); }
}

static void tray_menu(HWND hwnd)
{
    if (tray.menu) { return; }
    QuickGame games[PC_GAMES];
    AcquireSRWLockShared(&tray.lock);
    memcpy(games, tray.games, sizeof(games));
    ReleaseSRWLockShared(&tray.lock);
    HMENU menu = CreatePopupMenu(), quick = CreatePopupMenu();
    if (!menu || !quick) {
        if (menu) { DestroyMenu(menu); }
        if (quick) { DestroyMenu(quick); }
        return;
    }
    for (UINT i = 0; i < PC_GAMES && games[i].id; ++i) {
        AppendMenuW(quick, MF_STRING, PC_FIRST_GAME + i, games[i].title);
    }
    AppendMenuW(menu, MF_STRING, PC_OPEN, L"Abrir PlayCaddy");
    AppendMenuW(menu, MF_STRING, PC_FULL, L"Pantalla completa");
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    if (!AppendMenuW(menu, MF_POPUP | (games[0].id ? 0 : MF_GRAYED), (UINT_PTR)quick, L"Inicio r\u00e1pido")) {
        DestroyMenu(quick);
    }
    AppendMenuW(menu, MF_SEPARATOR, 0, NULL);
    AppendMenuW(menu, MF_STRING, PC_EXIT, L"Salir");
    POINT p = {0};
    GetCursorPos(&p);
    tray.menu = TRUE;
    SetForegroundWindow(hwnd);
    UINT pick = TrackPopupMenuEx(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, p.x, p.y, hwnd, NULL);
    PostMessageW(hwnd, WM_NULL, 0, 0);
    tray.menu = FALSE;
    DestroyMenu(menu);
    if (pick >= PC_FIRST_GAME && pick < PC_FIRST_GAME + PC_GAMES) { tray_command(games[pick - PC_FIRST_GAME].id); }
    else if (pick) { tray_command(-(LONG64)pick); }
}

static LRESULT CALLBACK tray_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    if (msg == PC_TRAY) {
        switch (LOWORD(lp)) {
        case NIN_SELECT: case NIN_KEYSELECT: case WM_LBUTTONUP: case WM_LBUTTONDBLCLK:
            tray_command(-PC_OPEN);
            break;
        case WM_CONTEXTMENU: tray_menu(hwnd); break;
        }
        return 0;
    }
    if ((tray.taskbar && msg == tray.taskbar) || msg == WM_TIMER || msg == PC_STYLE) {
        if (msg == PC_STYLE && wp && wp <= sizeof brand_icons / sizeof brand_icons[0]) { tray.style = (UINT)wp; }
        if (tray.host) { tray_icon(); }
        return 0;
    }
    if (msg == WM_ENDSESSION && wp) { tray_command(-PC_EXIT); }
    if (msg == WM_CLOSE) { return 0; }
    if (msg == PC_STOP) {
        if (tray.menu) { EndMenu(); }
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

static DWORD WINAPI tray_thread(void *unused)
{
    (void)unused;
    WNDCLASSW cls = {0};
    cls.lpfnWndProc = tray_proc;
    cls.hInstance = GetModuleHandleW(NULL);
    cls.lpszClassName = L"PlayCaddy.Tray";
    if (RegisterClassW(&cls)) {
        // A hidden top-level window receives TaskbarCreated and WM_ENDSESSION;
        // HWND_MESSAGE is excluded from both broadcasts.
        tray.taskbar = RegisterWindowMessageW(L"TaskbarCreated");
        tray.host = CreateWindowExW(WS_EX_TOOLWINDOW, cls.lpszClassName, L"PlayCaddy", WS_POPUP,
                                    0, 0, 0, 0, NULL, NULL, cls.hInstance, NULL);
    }
    if (tray.host) {
        tray.icon.cbSize = sizeof(tray.icon);
        tray.icon.hWnd = tray.host;
        tray.icon.uID = 1;
        tray.icon.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
        tray.icon.uCallbackMessage = PC_TRAY;
        memcpy(tray.icon.szTip, L"PlayCaddy", sizeof(L"PlayCaddy"));
        tray_icon();
    }
    SetEvent(tray.started);
    if (tray.host) {
        MSG msg;
        while (GetMessageW(&msg, NULL, 0, 0) > 0) {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        InterlockedExchange(&tray.ready, 0);
        Shell_NotifyIconW(NIM_DELETE, &tray.icon);
        if (tray.icon.hIcon) { DestroyIcon(tray.icon.hIcon); }
        DestroyWindow(tray.host);
    }
    UnregisterClassW(cls.lpszClassName, cls.hInstance);
    return 0;
}

void pc_gui_tray_start(uint32_t style)
{
    if (!style || style > sizeof brand_icons / sizeof brand_icons[0]) { return; }
    tray.style = style;
    tray.started = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!tray.started) { return; }
    tray.thread = CreateThread(NULL, 0, tray_thread, NULL, 0, NULL);
    if (tray.thread) { WaitForSingleObject(tray.started, INFINITE); }
    CloseHandle(tray.started);
}

void pc_gui_tray_stop(void)
{
    if (tray.thread) {
        if (tray.host) { PostMessageW(tray.host, PC_STOP, 0, 0); }
        WaitForSingleObject(tray.thread, INFINITE);
        CloseHandle(tray.thread);
    }
    memset(&tray, 0, sizeof(tray));
}

void pc_gui_tray_style(uint32_t style)
{
    if (tray.host) { PostMessageW(tray.host, PC_STYLE, style, 0); }
}

void pc_gui_tray_game(uint32_t slot, int64_t id, const uint8_t *title, size_t len)
{
    if (slot >= PC_GAMES || len > 192) { return; }
    QuickGame game = {0};
    if (id > 0 && len && MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)title, (int)len, game.title, 192)) {
        game.id = id;
    }
    AcquireSRWLockExclusive(&tray.lock);
    tray.games[slot] = game;
    ReleaseSRWLockExclusive(&tray.lock);
}

int64_t pc_gui_tray_poll(void) { return InterlockedExchange64(&tray.command, 0); }
int32_t pc_gui_tray_ready(void) { return InterlockedCompareExchange(&tray.ready, 0, 0); }
int32_t pc_gui_minimized(uint64_t host) { return IsIconic(blood_win_hwnd_for_host(host)); }

// No inference from a game's title or PID. Unknown foreground owners veto a
// passive restore; an explicit click or navigation request is a separate path.
int32_t pc_gui_restore_safe(void)
{
    HWND front = GetForegroundWindow();
    if (!front) { return 0; }
    if (front == GetDesktopWindow() || front == GetShellWindow() || front == tray.host) { return 1; }
    DWORD pid = 0;
    GetWindowThreadProcessId(front, &pid);
    return pid == GetCurrentProcessId();
}

// The inbox lock doesn't identify the primary PID. Windows may deny this
// grant or revoke it on new input; delivery must still proceed.
void pc_gui_allow_foreground(void)
{
    AllowSetForegroundWindow(ASFW_ANY);
}

// Window visibility: hide (-1), restore (0), or show without activation (1).
void pc_gui_restore(uint64_t host, int32_t passive)
{
    if (passive == -1) { pc_gui_hide(host); return; }
    HWND hwnd = blood_win_hwnd_for_host(host);
    if (!hwnd) { return; }
    if (passive) { ShowWindow(hwnd, SW_SHOWNOACTIVATE); return; }
    ShowWindow(hwnd, IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
    BringWindowToTop(hwnd);
    SetForegroundWindow(hwnd);
}

#include <powrprof.h>

/* 1 sleep, 2 hibernate, 3 restart, 4 shutdown, 5 minimize. Probe and
 * execution both check availability. Never force-close applications. */
int32_t pc_gui_power(uint32_t action, uint32_t confirmed)
{
    if (!gui_window || !IsWindow(gui_window) || action < 1 || action > 5 || confirmed > 1) { return 0; }
    if (confirmed && GetForegroundWindow() != gui_window) { return 0; }
    if (action == 5) {
        if (confirmed) { ShowWindow(gui_window, SW_MINIMIZE); }
        return 1;
    }
    if ((action == 1 && !IsPwrSuspendAllowed()) || (action == 2 && !IsPwrHibernateAllowed())) { return 0; }
    /* Keep SE_SHUTDOWN_NAME off the process token shared by worker threads. */
    HANDLE token = NULL;
    if (OpenThreadToken(GetCurrentThread(), TOKEN_QUERY, TRUE, &token)) {
        CloseHandle(token);
        return 0;
    }
    if (GetLastError() != ERROR_NO_TOKEN || !ImpersonateSelf(SecurityImpersonation)) { return 0; }
    BOOL ok = FALSE;
    TOKEN_PRIVILEGES privilege = {0};
    privilege.PrivilegeCount = 1;
    privilege.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    if (OpenThreadToken(GetCurrentThread(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, TRUE, &token) &&
        LookupPrivilegeValueW(NULL, L"SeShutdownPrivilege", &privilege.Privileges[0].Luid) &&
        AdjustTokenPrivileges(token, FALSE, &privilege, 0, NULL, NULL) && GetLastError() == ERROR_SUCCESS) {
        if (!confirmed) { ok = TRUE; }
        else if (action <= 2) { ok = SetSuspendState(action == 2, FALSE, FALSE); }
        else { ok = ExitWindowsEx(action == 3 ? EWX_REBOOT : EWX_POWEROFF, SHTDN_REASON_FLAG_PLANNED); }
    }
    if (token) { CloseHandle(token); }
    if (!RevertToSelf()) { RaiseFailFastException(NULL, NULL, 0); }
    return ok != FALSE;
}

/* XInput does not expose a USB vendor. Use a single unambiguous Raw Input
 * gamepad, otherwise keep the XInput layout. Called only on connection. */
uint32_t pc_gui_pad_vendor(void)
{
    RAWINPUTDEVICELIST devices[64];
    UINT count = ARRAYSIZE(devices);
    UINT n = GetRawInputDeviceList(devices, &count, sizeof(devices[0]));
    if (n == (UINT)-1) { return 0; }
    DWORD vendor = 0;
    for (UINT i = 0; i < n; ++i) {
        if (devices[i].dwType != RIM_TYPEHID) { continue; }
        RID_DEVICE_INFO info = {0};
        UINT size = info.cbSize = sizeof(info);
        if (GetRawInputDeviceInfoW(devices[i].hDevice, RIDI_DEVICEINFO, &info, &size) == (UINT)-1) { continue; }
        if (info.hid.usUsagePage != 1 || info.hid.usUsage != 5) { continue; }
        if (vendor && vendor != info.hid.dwVendorId) { return 0; }
        vendor = info.hid.dwVendorId;
    }
    return vendor;
}
