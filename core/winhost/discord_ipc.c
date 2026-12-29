/* Wave 2.5 compilable Windows stub for native zero-DLL Discord IPC (`\\.\pipe\discord-ipc-0..9`).
 * Track 3B replaces this stub with overlapped Win32 named-pipe I/O + CancelIoEx + frame codec.
 * Status codes: 0 = Ok, 1 = NotRunning, 2 = Unsupported, 3 = Busy, -1 = Error.
 */
#include <stddef.h>
#include <stdint.h>

int32_t pc_discord_probe(const uint8_t *client_id, uint32_t timeout_ms) {
    (void)client_id;
    (void)timeout_ms;
    return 2; /* Unsupported until Track 3B implements Win32 overlapped named pipe IPC */
}

int32_t pc_discord_set_activity(const uint8_t *payload_json, size_t payload_len, uint32_t timeout_ms) {
    (void)payload_json;
    (void)payload_len;
    (void)timeout_ms;
    return 2;
}

int32_t pc_discord_clear_activity(uint32_t timeout_ms) {
    (void)timeout_ms;
    return 2;
}

void pc_discord_close(void) {
    /* No-op in stub */
}
