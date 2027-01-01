/* Non-Windows unsupported stubs so `blood build --dev playcaddy.gui.main` links incrementally on Linux. */
#include <stddef.h>
#include <stdint.h>
#include "shims/pc_status.h"
#include "shims/webview2/win_webview2.h"

int32_t pc_host_spawn(const uint8_t *exe, const uint8_t *arguments, size_t arguments_size,
                      const uint8_t *directory, uint64_t memory, uint32_t ui_limits, uint64_t *out) {
    (void)exe; (void)arguments; (void)arguments_size; (void)directory; (void)memory; (void)ui_limits; (void)out;
    return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_poll(uint64_t worker, uint32_t wait_ms, uint64_t *out) {
    (void)worker; (void)wait_ms; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_read(uint64_t worker, uint32_t stream, uint8_t *buffer, size_t capacity, uint64_t *out) {
    (void)worker; (void)stream; (void)buffer; (void)capacity; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_offer(uint64_t worker, const uint8_t *data, size_t size, uint64_t *out) {
    (void)worker; (void)data; (void)size; (void)out; return PC_ERR_UNSUPPORTED;
}
void pc_host_close_stdin(uint64_t worker) { (void)worker; }
int32_t pc_host_kill(uint64_t worker, uint32_t exit_code, uint64_t *out) {
    (void)worker; (void)exit_code; (void)out; return PC_ERR_UNSUPPORTED;
}
void pc_host_close(uint64_t worker) { (void)worker; }
int32_t pc_host_http(const uint8_t *method, const uint8_t *url, const uint8_t *user_agent,
                     const uint8_t *headers, size_t headers_size, const uint8_t *body, size_t body_size,
                     uint32_t timeout_ms, uint32_t max_bytes, uint32_t allow_private, const uint8_t *output_file, uint64_t *out) {
    (void)method; (void)url; (void)user_agent; (void)headers; (void)headers_size;
    (void)body; (void)body_size; (void)timeout_ms; (void)max_bytes; (void)allow_private; (void)output_file; (void)out;
    return PC_ERR_UNSUPPORTED;
}
void pc_http_shutdown(void) {}
void pc_host_http_take(uint64_t id, uint8_t *headers, size_t headers_size, uint8_t *body, size_t body_size) {
    (void)id; (void)headers; (void)headers_size; (void)body; (void)body_size;
}
int32_t pc_host_dpapi(uint32_t seal, const uint8_t *input, size_t input_size,
                      const uint8_t *entropy, size_t entropy_size,
                      uint8_t *output, size_t capacity, uint64_t *out) {
    (void)seal; (void)input; (void)input_size; (void)entropy; (void)entropy_size;
    (void)output; (void)capacity; (void)out;
    return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_scheme_command(const uint8_t *scheme, uint8_t *output, size_t capacity, uint64_t *out) {
    (void)scheme; (void)output; (void)capacity; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_register_scheme(const uint8_t *scheme, const uint8_t *exe, uint64_t *out) {
    (void)scheme; (void)exe; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_unregister_scheme(const uint8_t *scheme, uint64_t *out) {
    (void)scheme; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_desktop(uint8_t *output, size_t capacity, uint64_t *out) {
    (void)output; (void)capacity; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_programs(uint8_t *output, size_t capacity, uint64_t *out) {
    (void)output; (void)capacity; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_process_io(uint32_t pid, uint64_t started_100ns, const uint8_t *expected_path,
                           uint32_t include_children, uint64_t *out) {
    (void)pid; (void)started_100ns; (void)expected_path; (void)include_children;
    out[0] = out[1] = out[2] = out[3] = out[4] = 0;
    return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_stop_process(uint32_t pid, uint64_t started_100ns, const uint8_t *expected_path,
                             uint32_t force, uint64_t *out) {
    (void)pid; (void)started_100ns; (void)expected_path; (void)force;
    out[0] = out[1] = 0;
    return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_package(const uint8_t *family, uint8_t *output, size_t capacity, uint64_t *out) {
    (void)family; (void)output; (void)capacity; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_registry(uint32_t for_all, uint32_t inside, const uint8_t *key, const uint8_t *value,
                         uint8_t *output, size_t capacity, uint64_t *out) {
    (void)for_all; (void)inside; (void)key; (void)value; (void)output; (void)capacity; (void)out;
    return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_registry_entries(uint32_t for_all, const uint8_t *key, const uint8_t *value,
                                 uint8_t *output, size_t capacity, uint64_t *out) {
    (void)for_all; (void)key; (void)value; (void)output; (void)capacity; (void)out;
    return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_video_start(uint32_t allow_hardware, uint64_t *out) {
    (void)allow_hardware; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_video_stop(uint64_t context) { (void)context; return PC_ERR_UNSUPPORTED; }
int32_t pc_host_video_open(uint64_t context, const uint8_t *path, uint32_t loop, uint32_t cinema, uint64_t *out) {
    (void)cinema;
    (void)context; (void)path; (void)loop; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_video_next(uint64_t video, uint64_t *out) {
    (void)video; (void)out; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_video_pixels(uint64_t video, uint8_t *output, size_t capacity) {
    (void)video; (void)output; (void)capacity; return PC_ERR_UNSUPPORTED;
}
int32_t pc_host_video_seek(uint64_t video, int64_t position, uint64_t *out) {
    (void)video; (void)position; (void)out; return PC_ERR_UNSUPPORTED;
}
void pc_host_video_audio(uint64_t video, uint32_t muted, uint32_t volume) { (void)video; (void)muted; (void)volume; }
void pc_host_video_pause(uint64_t video, uint32_t paused) { (void)video; (void)paused; }
void pc_host_video_pump(uint64_t video, int64_t timestamp) { (void)video; (void)timestamp; }
void pc_host_video_close(uint64_t video) { (void)video; }
int32_t pc_host_webview_available(void) { return 0; }
int32_t pc_host_webview_cancel(void) { return PC_ERR_UNSUPPORTED; }
void pc_host_wipe(uint8_t *buffer, size_t size) {
    volatile uint8_t *p = (volatile uint8_t *)buffer;
    if (p == NULL) return;
    for (size_t i = 0; i < size; ++i) p[i] = 0;
}
uint32_t pc_host_desktop_auth(uint32_t provider, uint8_t *buffer, size_t capacity) {
    (void)provider; (void)buffer; (void)capacity; return 0;
}
int32_t pc_host_webview_run(const uint8_t *start, const uint8_t *callback, const uint8_t *title,
                            uint32_t width, uint32_t height, uint32_t timeout_ms,
                            uint32_t capture, uint8_t *output, size_t capacity,
                            uint8_t *detail, size_t detail_capacity, uint64_t *out) {
    (void)start; (void)callback; (void)title; (void)width; (void)height; (void)timeout_ms;
    (void)output; (void)capacity;
    if (detail_capacity > 0) { detail[0] = 0; }
    out[0] = out[1] = out[3] = 0;
    out[2] = 1;
    return capture > PC_WEBVIEW_CAPTURE_EA ? PC_ERR_INVALID_ARG : PC_ERR_UNSUPPORTED;
}
int32_t pc_host_pkce(uint8_t *output, size_t capacity) {
    (void)output; (void)capacity; return PC_ERR_UNSUPPORTED;
}

int32_t pc_host_cancel_contained(int64_t id) { (void)id; return 0; }
int32_t pc_host_run_contained(const uint8_t *exe, const uint8_t *args, size_t length,
                              const uint8_t *cwd, uint32_t timeout_ms, int64_t id, uint32_t *code)
{
    (void)exe; (void)args; (void)length; (void)cwd; (void)timeout_ms; (void)id; (void)code;
    return -1;
}

int32_t pc_host_resolve_shortcut(const uint8_t *path, uint8_t *output, size_t capacity, uint64_t *out)
{
    (void)path; (void)output; (void)capacity;
    if (out != NULL) { out[0] = 0; out[1] = 0; }
    return PC_ERR_UNSUPPORTED;
}

uint32_t pc_host_current_pid(void) { return 0; }

int32_t pc_host_wait_pid(uint32_t pid, uint32_t timeout_ms)
{
    (void)pid; (void)timeout_ms;
    return -1;
}

int32_t pc_host_other_instance(const uint8_t *exe, uint32_t own_pid)
{
    (void)exe; (void)own_pid;
    return 0;
}

int32_t pc_host_replace_file(const uint8_t *replaced, const uint8_t *replacement, const uint8_t *backup)
{
    (void)replaced; (void)replacement; (void)backup;
    return PC_ERR_UNSUPPORTED;
}

int32_t pc_host_spawn_detached(const uint8_t *exe, const uint8_t *arguments, size_t arguments_size,
                               const uint8_t *directory, uint32_t no_window)
{
    (void)exe; (void)arguments; (void)arguments_size; (void)directory; (void)no_window;
    return PC_ERR_UNSUPPORTED;
}

int32_t pc_host_probe_version(const uint8_t *exe, uint32_t timeout_ms, uint8_t *output, size_t capacity, uint64_t *out)
{
    (void)exe; (void)timeout_ms; (void)output; (void)capacity;
    if (out != NULL) { out[0] = 0; out[1] = 0; }
    return PC_ERR_UNSUPPORTED;
}
