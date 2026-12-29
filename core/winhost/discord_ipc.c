/* One connection per dedicated worker. No SDK, DLL, callbacks or borrowed
 * buffers retained across a call. A probe and its command share one budget. */
#ifdef _WIN32
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0601
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

#ifndef PC_DISCORD_PIPE
#define PC_DISCORD_PIPE "\\\\.\\pipe\\discord-ipc-%u"
#endif

enum { HANDSHAKE, FRAME, CLOSE_FRAME, PING, PONG, MAX_FRAME = 65536 };
/* Keep in step with discord_ipc_status_from_code. */
enum { ABSENT = 1, TIMED_OUT = 3, NEEDS_ID = 4, INVALID_ID = 5, REJECTED_HELLO = 6 };
static _Thread_local HANDLE channel;
static _Thread_local char bound_id[21];
static _Thread_local ULONGLONG deadline;
static _Thread_local unsigned serial;

void pc_discord_close(void) {
    if (channel) { CloseHandle(channel); }
    channel = NULL;
    bound_id[0] = 0;
    deadline = 0;
}

static DWORD remaining(void) {
    ULONGLONG now = GetTickCount64();
    return now >= deadline ? 0 : (DWORD)(deadline - now);
}

static int transfer(int writing, void *memory, DWORD size) {
    BYTE *cursor = memory;
    OVERLAPPED io = {0};
    io.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!io.hEvent) { return 0; }
    while (size && remaining()) {
        DWORD done = 0;
        ResetEvent(io.hEvent);
        BOOL ok = writing ? WriteFile(channel, cursor, size, &done, &io)
                          : ReadFile(channel, cursor, size, &done, &io);
        if (!ok) {
            if (GetLastError() != ERROR_IO_PENDING) { break; }
            if (WaitForSingleObject(io.hEvent, remaining()) != WAIT_OBJECT_0) {
                /* Cancellation can race with completion. Even ERROR_NOT_FOUND
                 * isn't permission to release the event, stack or buffer. */
                CancelIoEx(channel, &io);
                GetOverlappedResult(channel, &io, &done, TRUE);
                break;
            }
            if (!GetOverlappedResult(channel, &io, &done, FALSE)) { break; }
        }
        if (!done || done > size) { break; }
        cursor += done;
        size -= done;
    }
    CloseHandle(io.hEvent);
    return size == 0 && remaining() != 0;
}

/* Windows targets are little endian; read exactly one header and body, so
 * coalesced frames stay queued and short reads don't lose the frame boundary. */
static int send_frame(uint32_t op, void *body, uint32_t len) {
    uint32_t header[2] = {op, len};
    return len <= MAX_FRAME && transfer(1, header, 8) && transfer(1, body, len);
}

/* Parse only top-level RPC selectors. A nested error message or user name
 * containing e.g. "READY" must never satisfy the handshake. */
static char *space(char *p) {
    while (*p == ' ' || *p == '\n' || *p == '\r' || *p == '\t') { ++p; }
    return p;
}
static char *quoted(char *p) {
    if (*p++ != '"') { return NULL; }
    while (*p != '"') {
        if (*p == '\\') { ++p; }
        if ((unsigned char)*p < 32) { return NULL; }
        ++p;
    }
    return p + 1;
}
static int matches(const char *begin, const char *end, const char *value) {
    size_t n = strlen(value);
    return end - begin == (ptrdiff_t)(n + 2) && *begin == '"' && end[-1] == '"' && !memcmp(begin + 1, value, n);
}
static int acknowledged(char *p, const char *nonce) {
    int cmd = 0, evt = 0, seen = 0;
    p = space(p);
    if (*p++ != '{') { return 0; }
    for (;;) {
        char *key = space(p), *end = quoted(key);
        if (!end || *(p = space(end)) != ':') { return 0; }
        char *start = space(p + 1);
        p = start;
        unsigned depth = 0;
        while (*p) {
            if (*p == '"') {
                p = quoted(p);
                if (!p) { return 0; }
                continue;
            }
            if (!depth && (*p == ',' || *p == '}')) { break; }
            if (*p == '[' || *p == '{') { ++depth; }
            if (*p == ']' || *p == '}') {
                if (!depth) { return 0; }
                --depth;
            }
            ++p;
        }
        if (!*p || start == p) { return 0; }
        char *stop = p;
        while (stop > start && (unsigned char)stop[-1] <= ' ') { --stop; }
        if (matches(key,end,"cmd")) {
            if (++cmd != 1 || !matches(start,stop,nonce ? "SET_ACTIVITY" : "DISPATCH")) { return 0; }
        } else if (matches(key,end,"evt")) {
            if (++evt != 1) { return 0; }
            if (nonce ? (stop-start != 4 || memcmp(start,"null",4)) : !matches(start,stop,"READY")) { return 0; }
        } else if (nonce && matches(key,end,"nonce")) {
            if (++seen != 1 || !matches(start,stop,nonce)) { return 0; }
        }
        if (*p++ == '}') { break; }
    }
    return !*space(p) && cmd && (nonce ? seen : evt);
}

static int receive_reply(const char *nonce) {
    for (unsigned count = 0; count < 32; ++count) {
        uint32_t h[2];
        if (!transfer(0, h, 8) || h[1] > MAX_FRAME ||
            (h[0] != FRAME && h[0] != PING && h[0] != PONG)) { return 0; }
        char *body = HeapAlloc(GetProcessHeap(), 0, h[1] + 1);
        if (!body) { return 0; }
        body[h[1]] = 0;
        int ok = transfer(0, body, h[1]);
        if (ok && h[0] == PING) { ok = send_frame(PONG, body, h[1]); }
        if (ok && h[0] == FRAME) { ok = !memchr(body, 0, h[1]) && acknowledged(body, nonce); }
        HeapFree(GetProcessHeap(), 0, body);
        if (!ok || h[0] == FRAME) { return ok; }
    }
    return 0;
}

static int resolve_id(const uint8_t *input, char id[21]) {
    if (!input) { return INVALID_ID; }
    if (!*input) {
        WCHAR env[21];
        DWORD n = GetEnvironmentVariableW(L"PLAYCADDY_DISCORD_APP_ID", env, 21);
        if (!n) { return NEEDS_ID; }
        if (n < 17 || n > 20) { return INVALID_ID; }
        for (DWORD i = 0; i < n; ++i) {
            if (env[i] < L'0' || env[i] > L'9') { return INVALID_ID; }
            id[i] = (char)env[i];
        }
        id[n] = 0;
    } else {
        size_t n = strspn((const char *)input, "0123456789");
        if (n < 17 || n > 20 || input[n]) { return INVALID_ID; }
        memcpy(id, input, n + 1);
    }
    return 0;
}

int32_t pc_discord_probe(const uint8_t *client_id, uint32_t timeout_ms) {
    char path[128], hello[80], id[21];
    int status = resolve_id(client_id, id);
    if (channel && (status || strcmp(bound_id, id))) { pc_discord_close(); }
    if (status) { return status; }
    deadline = GetTickCount64() + timeout_ms;
    if (!timeout_ms) { return TIMED_OUT; }
    if (channel) { return 0; }
    int len = snprintf(hello, sizeof hello, "{\"v\":1,\"client_id\":\"%s\"}", id);
    int result = ABSENT;
    for (unsigned i = 0; i < 10 && remaining(); ++i) {
        snprintf(path, sizeof path, PC_DISCORD_PIPE, i);
        HANDLE pipe = CreateFileA(path, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING,
            FILE_FLAG_OVERLAPPED | SECURITY_SQOS_PRESENT | SECURITY_ANONYMOUS, NULL);
        if (pipe == INVALID_HANDLE_VALUE) {
            DWORD error = GetLastError();
            if (error == ERROR_PIPE_BUSY && result == ABSENT) { result = TIMED_OUT; }
            else if (error != ERROR_FILE_NOT_FOUND && error != ERROR_PIPE_BUSY) { result = REJECTED_HELLO; }
            continue;
        }
        channel = pipe;
        if (send_frame(HANDSHAKE, hello, (uint32_t)len) && receive_reply(NULL)) {
            memcpy(bound_id, id, strlen(id) + 1);
            return 0;
        }
        /* Drop only this pipe, not the shared probe deadline. */
        CloseHandle(channel);
        channel = NULL;
        result = REJECTED_HELLO;
    }
    return remaining() ? result : TIMED_OUT;
}

/* Same worker, separate pipe. A test cannot consume the live command's
 * deadline, nonce or channel, even on failure. Never send SET_ACTIVITY. */
int32_t pc_discord_test(const uint8_t *client_id, uint32_t timeout_ms) {
    HANDLE live = channel;
    ULONGLONG limit = deadline;
    char saved[sizeof bound_id];
    memcpy(saved, bound_id, sizeof saved);
    channel = NULL;
    int result = pc_discord_probe(client_id, timeout_ms);
    pc_discord_close();
    channel = live;
    deadline = limit;
    memcpy(bound_id, saved, sizeof saved);
    return result;
}

int32_t pc_discord_set_activity(const uint8_t *payload, size_t size, uint32_t timeout_ms) {
    if (!channel) { return 1; }
    ULONGLONG limit = GetTickCount64() + timeout_ms;
    if (!deadline || deadline > limit) { deadline = limit; }
    char nonce[32], command[8192];
    if (payload && size && size <= sizeof command - 128 && !memchr(payload, 0, size)) {
        snprintf(nonce, sizeof nonce, "%u", ++serial);
        int n = snprintf(command, sizeof command,
            "{\"cmd\":\"SET_ACTIVITY\",\"args\":{\"pid\":%lu,\"activity\":%.*s},\"nonce\":\"%s\"}",
            (unsigned long)GetCurrentProcessId(), (int)size, (const char *)payload, nonce);
        if (n > 0 && n < (int)sizeof command && send_frame(FRAME, command, (uint32_t)n) && receive_reply(nonce)) {
            deadline = 0;
            return 0;
        }
    }
    pc_discord_close();
    return -1;
}

int32_t pc_discord_clear_activity(uint32_t timeout_ms) {
    return pc_discord_set_activity((const uint8_t *)"null", 4, timeout_ms);
}
#endif
