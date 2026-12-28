/*
 * The shims pass structs that hold pointers. This file flattens them to plain buffers and numbers
 * for Blood, so host.blood needs no unsafe code. Strings arrive with their final NUL; a worker is
 * its pointer as a number, and 0 is never one. Results go to `out`; the return value is a pc_status.
 */
#include "../../shims/windows/platform/win_platform.c"
#include <shlobj.h>

#define MAX_ARGUMENTS 256

static pc_worker *worker_of(uint64_t id)
{
    return (pc_worker *)(uintptr_t)id;
}

/* `arguments` is every argument with its NUL, one after another. out: worker, pid, ui limits, error. */
int32_t pc_host_spawn(const uint8_t *exe, const uint8_t *arguments, size_t arguments_size,
                      const uint8_t *directory, uint64_t memory_limit, uint32_t require_ui_limits,
                      uint64_t *out)
{
    const char *list[MAX_ARGUMENTS];
    size_t count = 0;
    for (size_t at = 0; at < arguments_size; at += strlen((const char *)arguments + at) + 1) {
        if (count == MAX_ARGUMENTS) {
            return PC_ERR_INVALID_ARG;
        }
        list[count++] = (const char *)arguments + at;
    }
    pc_worker_options options = {0};
    options.exe_path = (const char *)exe;
    options.arguments = list;
    options.argument_count = count;
    options.working_directory = directory[0] != '\0' ? (const char *)directory : NULL;
    options.memory_limit_bytes = memory_limit;
    options.require_ui_limits = require_ui_limits != 0;

    pc_worker *worker = NULL;
    pc_worker_info info;
    uint32_t os_error = 0;
    pc_status status = pc_worker_spawn(&options, &worker, &info, &os_error);
    if (status == PC_OK) {
        /* A worker that stops reading must never block the thread that has to stop it. */
        DWORD mode = PIPE_READMODE_BYTE | PIPE_NOWAIT;
        if (!SetNamedPipeHandleState(info.stdin_write, &mode, NULL, NULL)) {
            status = fail_with(&os_error, GetLastError());
            pc_worker_close(worker);
            worker = NULL;
        }
    }
    out[0] = (uint64_t)(uintptr_t)worker;
    out[1] = info.process_id;
    out[2] = info.ui_limits_applied;
    out[3] = os_error;
    return status;
}

/* out: running, exit code, error. */
int32_t pc_host_poll(uint64_t worker, uint32_t wait_ms, uint64_t *out)
{
    bool running = false;
    uint32_t code = 0;
    uint32_t os_error = 0;
    pc_status status = pc_worker_poll(worker_of(worker), wait_ms, &running, &code, &os_error);
    out[0] = running;
    out[1] = code;
    out[2] = os_error;
    return status;
}

/* out: bytes read, error. */
int32_t pc_host_read(uint64_t worker, uint32_t stream, uint8_t *buffer, size_t capacity, uint64_t *out)
{
    uint32_t received = 0;
    uint32_t os_error = 0;
    pc_status status = pc_worker_read(worker_of(worker), (pc_worker_stream)stream, buffer,
                                      (uint32_t)capacity, &received, &os_error);
    out[0] = received;
    out[1] = os_error;
    return status;
}

/* Hands over as much as the pipe takes now, perhaps nothing. out: bytes taken, error. */
int32_t pc_host_offer(uint64_t worker, const uint8_t *data, size_t size, uint64_t *out)
{
    uint32_t os_error = 0;
    DWORD written = 0;
    pc_status status = PC_OK;
    HANDLE pipe = worker_of(worker)->stdin_write;
    out[0] = 0;
    if (pipe == NULL) {
        out[1] = 0;
        return PC_ERR_CLOSED;
    }
    /* In small pieces: a pipe without room for a whole block may take nothing of it. */
    while (out[0] < size) {
        size_t left = size - (size_t)out[0];
        if (!WriteFile(pipe, data + out[0], left < 4096 ? (DWORD)left : 4096, &written, NULL)) {
            status = fail_with(&os_error, GetLastError());
            break;
        }
        if (written == 0) {
            break;
        }
        out[0] += written;
    }
    out[1] = os_error;
    return status;
}

void pc_host_close_stdin(uint64_t worker)
{
    pc_worker_close_stdin(worker_of(worker));
}

/* out: error. */
int32_t pc_host_kill(uint64_t worker, uint32_t exit_code, uint64_t *out)
{
    uint32_t os_error = 0;
    pc_status status = pc_worker_kill(worker_of(worker), exit_code, &os_error);
    out[0] = os_error;
    return status;
}

void pc_host_close(uint64_t worker)
{
    pc_worker_close(worker_of(worker));
}

/* ---- HTTPS and DPAPI ------------------------------------------------------------------ */

/*
 * `headers` is every "Name: value" line with its NUL, one after another. Waits for the whole reply.
 * out: reply, HTTP status, size of its headers, size of its body, error. With PC_OK the reply must
 * go to pc_host_http_take once; otherwise there is none.
 */
int32_t pc_host_http(const uint8_t *method, const uint8_t *url, const uint8_t *user_agent,
                     const uint8_t *headers, size_t headers_size, const uint8_t *body,
                     size_t body_size, uint32_t timeout_ms, uint32_t max_bytes,
                     uint32_t allow_private, uint64_t *out)
{
    const char *list[MAX_ARGUMENTS];
    size_t count = 0;
    for (size_t at = 0; at < headers_size; at += strlen((const char *)headers + at) + 1) {
        if (count == MAX_ARGUMENTS) {
            return PC_ERR_INVALID_ARG;
        }
        list[count++] = (const char *)headers + at;
    }
    pc_http_response *reply = calloc(1, sizeof(*reply));
    if (reply == NULL) {
        return PC_ERR_OUT_OF_MEMORY;
    }
    pc_http_options options = {0};
    options.method = (const char *)method;
    options.url = (const char *)url;
    options.user_agent = (const char *)user_agent;
    options.headers = list;
    options.header_count = count;
    options.body = body_size > 0 ? body : NULL;
    options.body_size = (uint32_t)body_size;
    options.timeout_ms = timeout_ms;
    options.max_response_bytes = max_bytes;
    options.allow_private_addresses = allow_private != 0;

    uint32_t os_error = 0;
    pc_status status = pc_http_request(&options, reply, &os_error);
    out[4] = os_error;
    if (status != PC_OK) {
        free(reply);
        return status;
    }
    out[0] = (uint64_t)(uintptr_t)reply;
    out[1] = reply->status_code;
    out[2] = reply->headers != NULL ? strlen(reply->headers) : 0;
    out[3] = reply->body_size;
    return PC_OK;
}

/* Copies the reply into two buffers of exactly the sizes that pc_host_http gave, and frees it. */
void pc_host_http_take(uint64_t id, uint8_t *headers, size_t headers_size, uint8_t *body,
                       size_t body_size)
{
    pc_http_response *reply = (pc_http_response *)(uintptr_t)id;
    if (headers_size > 0) {
        memcpy(headers, reply->headers, headers_size);
    }
    if (body_size > 0) {
        memcpy(body, reply->body, body_size);
    }
    pc_http_response_free(reply);
    free(reply);
}

/* Seals or opens a secret into `output`. out: bytes written, error. */
int32_t pc_host_dpapi(uint32_t seal, const uint8_t *input, size_t input_size,
                      const uint8_t *entropy, size_t entropy_size, uint8_t *output,
                      size_t capacity, uint64_t *out)
{
    uint8_t *result = NULL;
    uint32_t size = 0;
    uint32_t os_error = 0;
    pc_status status =
        seal != 0 ? pc_dpapi_protect(input, (uint32_t)input_size, entropy, (uint32_t)entropy_size,
                                     &result, &size, &os_error)
                  : pc_dpapi_unprotect(input, (uint32_t)input_size, entropy,
                                       (uint32_t)entropy_size, &result, &size, &os_error);
    out[1] = os_error;
    if (status != PC_OK) {
        return status;
    }
    if (size > capacity) {
        status = PC_ERR_TOO_LARGE;
    } else {
        memcpy(output, result, size);
        out[0] = size;
    }
    pc_free(result);
    return status;
}

/* ---- Links ----------------------------------------------------------------------------- */

/*
 * The command that Windows runs for scheme:// links of this user, whoever wrote it, also for all
 * users. PC_ERR_NOT_FOUND without one. out: bytes written, error.
 */
int32_t pc_host_scheme_command(const uint8_t *scheme, uint8_t *output, size_t capacity,
                               uint64_t *out)
{
    wchar_t key[URI_KEY_CAPACITY];
    if (!uri_scheme_is_valid((const char *)scheme) ||
        FAILED(StringCchPrintfW(key, URI_KEY_CAPACITY, L"%hs\\shell\\open\\command",
                                (const char *)scheme))) {
        return PC_ERR_INVALID_ARG;
    }
    uint32_t os_error = 0;
    wchar_t command[32768];
    DWORD size = sizeof(command);
    LSTATUS result =
        RegGetValueW(HKEY_CLASSES_ROOT, key, NULL, RRF_RT_REG_SZ, NULL, command, &size);
    if (result != ERROR_SUCCESS) {
        pc_status status = fail_with(&os_error, (DWORD)result);
        out[1] = os_error;
        return status;
    }
    char *utf8 = NULL;
    pc_status status = wide_to_utf8(command, &utf8, &os_error);
    out[1] = os_error;
    if (status != PC_OK) {
        return status;
    }
    size_t length = strlen(utf8);
    if (length > capacity) {
        status = PC_ERR_TOO_LARGE;
    } else {
        memcpy(output, utf8, length);
        out[0] = length;
    }
    pc_free(utf8);
    return status;
}

/* out: error. */
int32_t pc_host_register_scheme(const uint8_t *scheme, const uint8_t *exe, uint64_t *out)
{
    uint32_t os_error = 0;
    pc_status status =
        pc_register_uri_scheme((const char *)scheme, (const char *)exe, &os_error);
    out[0] = os_error;
    return status;
}

/* The user's desktop, wherever Windows keeps it. out: bytes written, error. */
int32_t pc_host_desktop(uint8_t *output, size_t capacity, uint64_t *out)
{
    uint32_t os_error = 0;
    wchar_t *wide = NULL;
    HRESULT result = SHGetKnownFolderPath(&FOLDERID_Desktop, KF_FLAG_DEFAULT, NULL, &wide);
    if (FAILED(result)) {
        CoTaskMemFree(wide);
        out[1] = (uint32_t)result;
        return PC_ERR_NOT_FOUND;
    }
    char *utf8 = NULL;
    pc_status status = wide_to_utf8(wide, &utf8, &os_error);
    CoTaskMemFree(wide);
    out[1] = os_error;
    if (status != PC_OK) {
        return status;
    }
    size_t length = strlen(utf8);
    if (length > capacity) {
        status = PC_ERR_TOO_LARGE;
    } else {
        memcpy(output, utf8, length);
        out[0] = length;
    }
    pc_free(utf8);
    return status;
}
