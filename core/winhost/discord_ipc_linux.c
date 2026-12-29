#ifndef _WIN32
/* Non-Windows unsupported implementation for Discord IPC so Linux builds link cleanly.
 */
#include <stddef.h>
#include <stdint.h>

int32_t pc_discord_probe(const uint8_t *client_id, uint32_t timeout_ms) {
    (void)client_id;
    (void)timeout_ms;
    return 2;
}

int32_t pc_discord_test(const uint8_t *client_id, uint32_t timeout_ms) {
    return pc_discord_probe(client_id, timeout_ms);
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
    /* No-op */
}
#endif
