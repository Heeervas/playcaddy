/* Non-Windows stubs for PlayCaddy GUI Win32 feedback shims so Linux --dev builds link cleanly. */
#include <stddef.h>
#include <stdint.h>

int32_t pc_gui_cue(const uint8_t *wav, size_t length) { (void)wav; (void)length; return 0; }
int32_t pc_gui_yield(void) { return 0; }
int32_t pc_gui_pointer(int32_t show) { (void)show; return 0; }
uint32_t pc_gui_route_f11(uint64_t host) { (void)host; return 0; }
int pc_gui_set_borderless(void *host_handle, int enable) { (void)host_handle; (void)enable; return 0; }
uint32_t pc_gui_monitor_hz(uint64_t host) { (void)host; return 0; }
int32_t pc_gui_gamebar_nexus(void) { return -1; }
uint64_t pc_gui_pad(void) { return 0; }
void pc_gui_memory_bytes(uint64_t *out, size_t count) {
    if (out == NULL) return;
    for (size_t i = 0; i < count; ++i) out[i] = 0;
}
uint64_t pc_gui_memory_kb(uint32_t what) { (void)what; return 0; }
int32_t pc_gui_plain_letters(void) { return 0; }
int32_t pc_gui_set_cloak(uint64_t host, int32_t cloak) { (void)host; (void)cloak; return 1; }
int32_t pc_gui_window_icon(uint64_t host, uint32_t icon) { (void)host; (void)icon; return 0; }
int32_t pc_gui_give_back(void) { return 0; }
int32_t pc_gui_trim_memory(int32_t trim) { (void)trim; return 0; }
int32_t pc_gui_set_start_on_boot(int32_t enable) { (void)enable; return 0; }
void pc_gui_tray_start(uint32_t style) { (void)style; }
void pc_gui_tray_stop(void) {}
void pc_gui_tray_style(uint32_t style) { (void)style; }
void pc_gui_tray_game(uint32_t slot, int64_t id, const uint8_t *title, size_t len) {
    (void)slot; (void)id; (void)title; (void)len;
}
int64_t pc_gui_tray_poll(void) { return 0; }
int32_t pc_gui_tray_ready(void) { return 0; }
int32_t pc_gui_minimized(uint64_t host) { (void)host; return 0; }
void pc_gui_allow_foreground(void) {}
int32_t pc_gui_restore_safe(void) { return 0; }
void pc_gui_restore(uint64_t host, int32_t passive) { (void)host; (void)passive; }
int32_t pc_gui_power(uint32_t action, uint32_t confirmed) { (void)action; (void)confirmed; return 0; }
uint32_t pc_gui_pad_vendor(void) { return 0; }
