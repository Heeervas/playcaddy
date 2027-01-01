/*
 * The shims pass structs that hold pointers. This file flattens them to plain buffers and numbers
 * for Blood, so host.blood needs no unsafe code. Strings arrive with their final NUL; a worker is
 * its pointer as a number, and 0 is never one. Results go to `out`; the return value is a pc_status.
 */
#define COBJMACROS /* Before the first Windows header; the video functions are written with it. */
#include "shims/platform/win_platform.c"
#include "shims/media-foundation/win_mf_video.c"
#include "shims/webview2/win_webview2.h"
#include <appmodel.h>
#include <bcrypt.h>
#include <psapi.h>
#include <shlobj.h>
#include <stdlib.h>
#include <tlhelp32.h>
#include <wchar.h>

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

/*
 * Hands over as much as the pipe takes now, perhaps nothing. out: bytes taken, error.
 * A full pipe is no failure here: with PIPE_NOWAIT, WriteFile then succeeds with 0 bytes. It fails only when the
 * child has closed or is closing its end, and then nobody would read what is lost.
 */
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
 * out: reply, HTTP status, size of its headers, body bytes (also streamed), error, protocol. With PC_OK the reply must
 * go to pc_host_http_take once; otherwise there is none.
 */
int32_t pc_host_http(const uint8_t *method, const uint8_t *url, const uint8_t *user_agent,
                     const uint8_t *headers, size_t headers_size, const uint8_t *body,
                     size_t body_size, uint32_t timeout_ms, uint32_t max_bytes,
                     uint32_t allow_private, const uint8_t *output_file, uint64_t *out)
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
    options.output_file_path = output_file[0] ? (const char *)output_file : NULL;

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
    out[5] = reply->http_protocol;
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
    if (body_size && reply->body && body_size == reply->body_size) {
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

/* Takes away what pc_host_register_scheme wrote. PC_ERR_NOT_FOUND without it. out: error. */
int32_t pc_host_unregister_scheme(const uint8_t *scheme, uint64_t *out)
{
    uint32_t os_error = 0;
    pc_status status = pc_unregister_uri_scheme((const char *)scheme, &os_error);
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

/* ---- Programs -------------------------------------------------------------------------- */

#define MAX_PROGRAMS 8192
#define PROGRAM_PATH_CAPACITY 32768
#define PROGRAM_TIME_CAPACITY 64

typedef struct program_parent {
    DWORD pid;
    DWORD ppid;
} program_parent;

static DWORD find_parent_pid(const program_parent *parents, size_t count, DWORD pid)
{
    for (size_t i = 0; i < count; i++) {
        if (parents[i].pid == pid) {
            return parents[i].ppid;
        }
    }
    return 0;
}

static size_t collect_parent_pids(program_parent *parents, size_t capacity)
{
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE) {
        return 0;
    }
    PROCESSENTRY32W entry;
    entry.dwSize = sizeof(entry);
    size_t count = 0;
    if (Process32FirstW(snap, &entry)) {
        do {
            if (count < capacity) {
                parents[count].pid = entry.th32ProcessID;
                parents[count].ppid = entry.th32ParentProcessID;
                count++;
            }
        } while (Process32NextW(snap, &entry));
    }
    CloseHandle(snap);
    return count;
}

/* The line of one program at `output`, which has room for it. 0 when Windows does not tell. */
static size_t write_program(DWORD id, DWORD ppid, wchar_t *path, uint8_t *output)
{
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, id);
    if (process == NULL) {
        return 0;
    }
    FILETIME started, ended, kernel, user;
    DWORD length = PROGRAM_PATH_CAPACITY;
    BOOL known = GetProcessTimes(process, &started, &ended, &kernel, &user) &&
                 QueryFullProcessImageNameW(process, 0, path, &length);
    CloseHandle(process);
    if (!known || length == 0) {
        return 0;
    }
    ULARGE_INTEGER ticks;
    ticks.LowPart = started.dwLowDateTime;
    ticks.HighPart = started.dwHighDateTime;
    char *line = (char *)output;
    if (FAILED(StringCchPrintfA(line, PROGRAM_TIME_CAPACITY, "%I64u\t%lu\t%lu\t",
                                ticks.QuadPart, (unsigned long)id, (unsigned long)ppid))) {
        return 0;
    }
    size_t used = strlen(line);
    int written = WideCharToMultiByte(CP_UTF8, 0, path, (int)length, line + used, (int)length * 3,
                                      NULL, NULL);
    if (written <= 0) {
        return 0;
    }
    used += (size_t)written;
    line[used++] = '\n';
    return used;
}

/*
 * One line for each program that runs: when it started (100 ns since 1601), pid, parent pid, and
 * its path, separated by tabs. Asks with the least access there is, and leaves out those that refuse.
 * out: bytes written, error.
 */
int32_t pc_host_programs(uint8_t *output, size_t capacity, uint64_t *out)
{
    /* A character takes at most three bytes in UTF-8. */
    const size_t longest = PROGRAM_TIME_CAPACITY + PROGRAM_PATH_CAPACITY * 3 + 1;
    DWORD *ids = malloc(MAX_PROGRAMS * sizeof(*ids));
    wchar_t *path = malloc(PROGRAM_PATH_CAPACITY * sizeof(*path));
    program_parent *parents = malloc(MAX_PROGRAMS * sizeof(*parents));
    pc_status status = PC_OK;
    uint32_t os_error = 0;
    DWORD size = 0;
    size_t used = 0;
    size_t parent_count = 0;
    if (ids == NULL || path == NULL || parents == NULL) {
        status = PC_ERR_OUT_OF_MEMORY;
    } else if (!EnumProcesses(ids, MAX_PROGRAMS * sizeof(*ids), &size)) {
        status = fail_with(&os_error, GetLastError());
    } else {
        parent_count = collect_parent_pids(parents, MAX_PROGRAMS);
    }
    for (DWORD i = 0; status == PC_OK && i < size / sizeof(*ids); i++) {
        if (capacity - used < longest) {
            status = PC_ERR_TOO_LARGE;
        } else {
            DWORD ppid = find_parent_pid(parents, parent_count, ids[i]);
            used += write_program(ids[i], ppid, path, output + used);
        }
    }
    free(parents);
    free(ids);
    free(path);
    out[0] = used;
    out[1] = os_error;
    return status;
}

static void normalize_wide_path(wchar_t *path)
{
    for (wchar_t *p = path; *p != L'\0'; p++) {
        if (*p == L'/') {
            *p = L'\\';
        }
    }
    if (_wcsnicmp(path, L"\\\\?\\UNC\\", 8) == 0) {
        size_t rest = wcslen(path + 8);
        path[0] = L'\\';
        path[1] = L'\\';
        memmove(path + 2, path + 8, (rest + 1) * sizeof(wchar_t));
    } else if (wcsncmp(path, L"\\\\?\\", 4) == 0) {
        size_t rest = wcslen(path + 4);
        memmove(path, path + 4, (rest + 1) * sizeof(wchar_t));
    }
    size_t len = wcslen(path);
    while (len > 0 && path[len - 1] == L'\\') {
        path[--len] = L'\0';
    }
}

static bool verify_process_identity(HANDLE process, uint64_t expected_started_100ns,
                                    const char *expected_path)
{
    FILETIME started, ended, kernel, user;
    if (!GetProcessTimes(process, &started, &ended, &kernel, &user)) {
        return false;
    }
    if (expected_started_100ns != 0) {
        ULARGE_INTEGER ticks;
        ticks.LowPart = started.dwLowDateTime;
        ticks.HighPart = started.dwHighDateTime;
        if (ticks.QuadPart != expected_started_100ns) {
            return false;
        }
    }
    if (expected_path != NULL && expected_path[0] != '\0') {
        wchar_t *actual = malloc(PROGRAM_PATH_CAPACITY * sizeof(*actual));
        wchar_t *wanted = NULL;
        bool matched = false;
        if (actual != NULL) {
            DWORD length = PROGRAM_PATH_CAPACITY;
            if (QueryFullProcessImageNameW(process, 0, actual, &length) && length > 0 &&
                pc_internal_utf8_to_wide(expected_path, &wanted) == PC_OK) {
                normalize_wide_path(actual);
                normalize_wide_path(wanted);
                matched = _wcsicmp(actual, wanted) == 0;
            }
        }
        pc_free(wanted);
        free(actual);
        if (!matched) {
            return false;
        }
    }
    return true;
}

/*
 * Samples cumulative I/O transfer counters (`GetProcessIoCounters`) for a verified process
 * `(pid, started_100ns, expected_path)` and optionally its direct child processes.
 * Fails closed (`PC_ERR_NOT_FOUND` on identity mismatch, `PC_ERR_DENIED`/`PC_ERR_OS` when I/O
 * on the root process or ANY matching child process or Toolhelp snapshot cannot be verified).
 * out: read_bytes, write_bytes, other_bytes, children_sampled, os_error.
 */
int32_t pc_host_process_io(uint32_t pid, uint64_t started_100ns, const uint8_t *expected_path,
                           uint32_t include_children, uint64_t *out)
{
    out[0] = 0;
    out[1] = 0;
    out[2] = 0;
    out[3] = 0;
    out[4] = 0;
    if (pid == 0) {
        return PC_ERR_INVALID_ARG;
    }
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)pid);
    if (process == NULL) {
        DWORD err = GetLastError();
        uint32_t os_error = 0;
        pc_status status = err == ERROR_ACCESS_DENIED ? PC_ERR_DENIED : fail_with(&os_error, err);
        out[4] = err;
        return status < 0 ? status : PC_ERR_OS;
    }
    if (!verify_process_identity(process, started_100ns, (const char *)expected_path)) {
        CloseHandle(process);
        return PC_ERR_NOT_FOUND;
    }
    IO_COUNTERS io;
    if (!GetProcessIoCounters(process, &io)) {
        DWORD err = GetLastError();
        uint32_t os_error = 0;
        pc_status status = err == ERROR_ACCESS_DENIED ? PC_ERR_DENIED : fail_with(&os_error, err);
        CloseHandle(process);
        out[4] = err;
        return status < 0 ? status : PC_ERR_OS;
    }
    CloseHandle(process);

    uint64_t read_bytes = io.ReadTransferCount;
    uint64_t write_bytes = io.WriteTransferCount;
    uint64_t other_bytes = io.OtherTransferCount;
    uint64_t children = 0;

    if (include_children != 0) {
        HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if (snap == INVALID_HANDLE_VALUE) {
            DWORD err = GetLastError();
            uint32_t os_error = 0;
            pc_status status = err == ERROR_ACCESS_DENIED ? PC_ERR_DENIED : fail_with(&os_error, err);
            out[4] = err;
            return status < 0 ? status : PC_ERR_OS;
        }
        PROCESSENTRY32W entry;
        entry.dwSize = sizeof(entry);
        if (!Process32FirstW(snap, &entry)) {
            DWORD err = GetLastError();
            uint32_t os_error = 0;
            pc_status status = err == ERROR_ACCESS_DENIED ? PC_ERR_DENIED : fail_with(&os_error, err);
            CloseHandle(snap);
            out[4] = err;
            return status < 0 ? status : PC_ERR_OS;
        }
        do {
            if (entry.th32ParentProcessID != (DWORD)pid || entry.th32ProcessID == (DWORD)pid) {
                continue;
            }
            HANDLE child = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE,
                                       entry.th32ProcessID);
            if (child == NULL) {
                DWORD err = GetLastError();
                uint32_t os_error = 0;
                pc_status status =
                    err == ERROR_ACCESS_DENIED ? PC_ERR_DENIED : fail_with(&os_error, err);
                CloseHandle(snap);
                out[4] = err;
                return status < 0 ? status : PC_ERR_OS;
            }
            IO_COUNTERS child_io;
            if (!GetProcessIoCounters(child, &child_io)) {
                DWORD err = GetLastError();
                uint32_t os_error = 0;
                pc_status status =
                    err == ERROR_ACCESS_DENIED ? PC_ERR_DENIED : fail_with(&os_error, err);
                CloseHandle(child);
                CloseHandle(snap);
                out[4] = err;
                return status < 0 ? status : PC_ERR_OS;
            }
            CloseHandle(child);
            read_bytes += child_io.ReadTransferCount;
            write_bytes += child_io.WriteTransferCount;
            other_bytes += child_io.OtherTransferCount;
            children++;
        } while (Process32NextW(snap, &entry));
        DWORD end_err = GetLastError();
        CloseHandle(snap);
        if (end_err != ERROR_NO_MORE_FILES) {
            uint32_t os_error = 0;
            pc_status status = fail_with(&os_error, end_err);
            out[4] = end_err;
            return status < 0 ? status : PC_ERR_OS;
        }
    }

    out[0] = read_bytes;
    out[1] = write_bytes;
    out[2] = other_bytes;
    out[3] = children;
    out[4] = 0;
    return PC_OK;
}

typedef struct close_windows_ctx {
    DWORD pid;
    uint64_t posted;
} close_windows_ctx;

static BOOL CALLBACK close_process_window_cb(HWND hwnd, LPARAM lparam)
{
    close_windows_ctx *ctx = (close_windows_ctx *)lparam;
    DWORD wpid = 0;
    GetWindowThreadProcessId(hwnd, &wpid);
    if (wpid == ctx->pid && GetWindow(hwnd, GW_OWNER) == NULL) {
        if (PostMessageW(hwnd, WM_CLOSE, 0, 0)) {
            ctx->posted++;
        }
    }
    return TRUE;
}

/*
 * Stops a verified process `(pid, started_100ns, expected_path)`.
 * When `force == 0`, sends graceful `WM_CLOSE` to top-level owned windows of `pid` (never kills).
 * When `force != 0` (owned child fallback ONLY), terminates the verified process cleanly.
 * out: closed_windows_or_terminated, os_error.
 */
int32_t pc_host_stop_process(uint32_t pid, uint64_t started_100ns, const uint8_t *expected_path,
                             uint32_t force, uint64_t *out)
{
    out[0] = 0;
    out[1] = 0;
    if (pid == 0) {
        return PC_ERR_INVALID_ARG;
    }
    DWORD access = PROCESS_QUERY_LIMITED_INFORMATION | (force != 0 ? PROCESS_TERMINATE : 0);
    HANDLE process = OpenProcess(access, FALSE, (DWORD)pid);
    if (process == NULL) {
        uint32_t os_error = 0;
        pc_status status = fail_with(&os_error, GetLastError());
        out[1] = os_error;
        return status;
    }
    if (!verify_process_identity(process, started_100ns, (const char *)expected_path)) {
        CloseHandle(process);
        return PC_ERR_NOT_FOUND;
    }
    if (force == 0) {
        close_windows_ctx ctx = {(DWORD)pid, 0};
        EnumWindows(close_process_window_cb, (LPARAM)&ctx);
        CloseHandle(process);
        out[0] = ctx.posted;
        return PC_OK;
    }
    if (!TerminateProcess(process, 1)) {
        uint32_t os_error = 0;
        pc_status status = fail_with(&os_error, GetLastError());
        CloseHandle(process);
        out[1] = os_error;
        return status;
    }
    CloseHandle(process);
    out[0] = 1;
    return PC_OK;
}

/* ---- Packages of the Microsoft Store ------------------------------------------------------ */

#define MAX_PACKAGES 16

/* Adds the names of what one package can start to `output`, a line each. */
static pc_status write_applications(const wchar_t *full_name, uint8_t *output, size_t capacity,
                                    size_t *used, uint32_t *os_error)
{
    PACKAGE_INFO_REFERENCE package = NULL;
    LONG result = OpenPackageInfoByFullName(full_name, 0, &package);
    if (result != ERROR_SUCCESS) {
        return fail_with(os_error, (DWORD)result);
    }
    pc_status status = PC_OK;
    /* The buffer starts with one pointer for each name; the names follow. */
    BYTE *buffer = NULL;
    UINT32 size = 0;
    UINT32 count = 0;
    result = GetPackageApplicationIds(package, &size, NULL, &count);
    if (result == ERROR_INSUFFICIENT_BUFFER && size > 0) {
        buffer = malloc(size);
        if (buffer == NULL) {
            status = PC_ERR_OUT_OF_MEMORY;
        } else {
            result = GetPackageApplicationIds(package, &size, buffer, &count);
        }
    }
    if (status == PC_OK && result != ERROR_SUCCESS) {
        status = fail_with(os_error, (DWORD)result);
    }
    for (UINT32 i = 0; status == PC_OK && buffer != NULL && i < count; i++) {
        const wchar_t *name = ((PWSTR *)buffer)[i];
        if (name == NULL) {
            continue;
        }
        char *utf8 = NULL;
        status = wide_to_utf8(name, &utf8, os_error);
        if (status != PC_OK) {
            break;
        }
        size_t length = strlen(utf8);
        if (capacity - *used <= length) {
            status = PC_ERR_TOO_LARGE;
        } else {
            memcpy(output + *used, utf8, length);
            *used += length;
            output[(*used)++] = '\n';
        }
        pc_free(utf8);
    }
    free(buffer);
    ClosePackageInfo(package);
    return status;
}

/*
 * What the packages of a family that this user has can start, one `family!id` a line. Nothing
 * without a package. out: bytes written, error.
 */
int32_t pc_host_package(const uint8_t *family, uint8_t *output, size_t capacity, uint64_t *out)
{
    out[0] = 0;
    out[1] = 0;
    wchar_t wide[PACKAGE_FAMILY_NAME_MAX_LENGTH + 1];
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)family, -1, wide,
                            ARRAYSIZE(wide)) <= 0) {
        return PC_ERR_INVALID_ARG;
    }
    PWSTR names[MAX_PACKAGES] = {0};
    wchar_t buffer[MAX_PACKAGES * (PACKAGE_FULL_NAME_MAX_LENGTH + 1)];
    UINT32 count = MAX_PACKAGES;
    UINT32 length = ARRAYSIZE(buffer);
    uint32_t os_error = 0;
    pc_status status = PC_OK;
    LONG result = GetPackagesByPackageFamily(wide, &count, names, &length, buffer);
    if (result != ERROR_SUCCESS) {
        status = fail_with(&os_error, (DWORD)result);
        count = 0;
    }
    size_t used = 0;
    for (UINT32 i = 0; status == PC_OK && i < count && i < MAX_PACKAGES; i++) {
        if (names[i] != NULL) {
            status = write_applications(names[i], output, capacity, &used, &os_error);
        }
    }
    out[0] = used;
    out[1] = os_error;
    return status;
}

/* ---- Registry ------------------------------------------------------------------------------ */

#define MAX_REGISTRY_KEYS 4096
#define REGISTRY_TEXT_CAPACITY 32768
#define REGISTRY_NAME_CAPACITY 256

/* Whether this line is already in the output: both views of a key that Windows shares say the same. */
static bool has_registry_line(const uint8_t *output, size_t used, const uint8_t *line, size_t length)
{
    for (size_t at = 0; at < used;) {
        const uint8_t *end = memchr(output + at, '\n', used - at);
        size_t size = (size_t)(end - (output + at));
        if (size == length && memcmp(output + at, line, length) == 0) {
            return true;
        }
        at += size + 1;
    }
    return false;
}

/* Copies `text` and the byte `last` after it. */
static pc_status append_registry_text(const wchar_t *text, uint8_t last, uint8_t *output,
                                      size_t capacity, size_t *used, uint32_t *os_error)
{
    char *utf8 = NULL;
    pc_status status = wide_to_utf8(text, &utf8, os_error);
    if (status != PC_OK) {
        return status;
    }
    size_t length = strlen(utf8);
    if (capacity - *used <= length) {
        status = PC_ERR_TOO_LARGE;
    } else {
        memcpy(output + *used, utf8, length);
        *used += length;
        output[(*used)++] = last;
    }
    pc_free(utf8);
    return status;
}

/*
 * Adds one text value as a line, nothing when the key does not have it or the line is there already.
 * With `named` the line starts with the name of the key `inside` and a tab.
 */
static pc_status write_registry_text(HKEY key, const wchar_t *inside, bool named,
                                     const wchar_t *value, wchar_t *text, uint8_t *output,
                                     size_t capacity, size_t *used, uint32_t *os_error)
{
    DWORD size = REGISTRY_TEXT_CAPACITY * sizeof(*text);
    if (RegGetValueW(key, inside, value, RRF_RT_REG_SZ, NULL, text, &size) != ERROR_SUCCESS) {
        return PC_OK;
    }
    /* Each value is one line, so one that has two would be read as two folders. */
    if (wcspbrk(text, L"\r\n") != NULL || (named && wcspbrk(inside, L"\t\r\n") != NULL)) {
        return PC_OK;
    }
    size_t start = *used;
    pc_status status = PC_OK;
    if (named) {
        status = append_registry_text(inside, '\t', output, capacity, used, os_error);
    }
    if (status == PC_OK) {
        status = append_registry_text(text, '\n', output, capacity, used, os_error);
    }
    if (status != PC_OK || has_registry_line(output, start, output + start, *used - start - 1)) {
        *used = start;
    }
    return status;
}

/* Adds what one view of the registry says, nothing when it does not have the key. */
static pc_status read_registry_view(HKEY root, REGSAM view, bool inside, bool named,
                                    const wchar_t *key, const wchar_t *value, uint8_t *output,
                                    size_t capacity, size_t *used, uint32_t *os_error)
{
    HKEY opened = NULL;
    LSTATUS result = RegOpenKeyExW(root, key, 0, KEY_READ | view, &opened);
    if (result == ERROR_FILE_NOT_FOUND) {
        return PC_OK;
    }
    if (result != ERROR_SUCCESS) {
        return fail_with(os_error, (DWORD)result);
    }
    wchar_t *text = malloc(REGISTRY_TEXT_CAPACITY * sizeof(*text));
    pc_status status = text == NULL ? PC_ERR_OUT_OF_MEMORY : PC_OK;
    if (status == PC_OK && !inside) {
        status = write_registry_text(opened, NULL, false, value, text, output, capacity, used,
                                     os_error);
    }
    for (DWORD i = 0; status == PC_OK && inside && i < MAX_REGISTRY_KEYS; i++) {
        wchar_t name[REGISTRY_NAME_CAPACITY];
        DWORD length = ARRAYSIZE(name);
        if (RegEnumKeyExW(opened, i, name, &length, NULL, NULL, NULL, NULL) != ERROR_SUCCESS) {
            break;
        }
        status = write_registry_text(opened, name, named, value, text, output, capacity, used,
                                     os_error);
    }
    free(text);
    RegCloseKey(opened);
    return status;
}

/* `for_all` is the part of the whole PC, as programs of 64 bits and of 32 bits see it, once each. */
static pc_status read_registry(bool for_all, bool inside, bool named, const uint8_t *key,
                               const uint8_t *value, uint8_t *output, size_t capacity,
                               uint64_t *out)
{
    out[0] = 0;
    out[1] = 0;
    wchar_t wide_key[REGISTRY_NAME_CAPACITY];
    wchar_t wide_value[REGISTRY_NAME_CAPACITY];
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)key, -1, wide_key,
                            ARRAYSIZE(wide_key)) <= 0 ||
        MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)value, -1, wide_value,
                            ARRAYSIZE(wide_value)) <= 0) {
        return PC_ERR_INVALID_ARG;
    }
    uint32_t os_error = 0;
    size_t used = 0;
    HKEY root = for_all ? HKEY_LOCAL_MACHINE : HKEY_CURRENT_USER;
    pc_status status = read_registry_view(root, for_all ? KEY_WOW64_64KEY : 0, inside, named,
                                          wide_key, wide_value, output, capacity, &used, &os_error);
    if (status == PC_OK && for_all) {
        status = read_registry_view(root, KEY_WOW64_32KEY, inside, named, wide_key, wide_value,
                                    output, capacity, &used, &os_error);
    }
    out[0] = used;
    out[1] = os_error;
    return status;
}

/*
 * The text `value` of a key, or with `inside` that of each key directly inside it, one a line.
 * `for_all` is the whole PC, otherwise his own part. Nothing without the key. Only reads.
 * out: bytes written, error.
 */
int32_t pc_host_registry(uint32_t for_all, uint32_t inside, const uint8_t *key, const uint8_t *value,
                         uint8_t *output, size_t capacity, uint64_t *out)
{
    return read_registry(for_all != 0, inside != 0, false, key, value, output, capacity, out);
}

/* The text `value` of each key directly inside `key`, as lines of `name<TAB>text`. As above. */
int32_t pc_host_registry_entries(uint32_t for_all, const uint8_t *key, const uint8_t *value,
                                 uint8_t *output, size_t capacity, uint64_t *out)
{
    return read_registry(for_all != 0, true, true, key, value, output, capacity, out);
}

/* ---- Video ----------------------------------------------------------------------------- */

/* Behind the words nobody sees more than this, and every byte crosses to the GPU again. */
#define MAX_PREVIEW_WIDTH 960u
#define MAX_PREVIEW_HEIGHT 1080u

/* A video and its last frame, whose pixels stay valid until the next one is asked for. */
typedef struct host_video {
    pc_video *video;
    pc_video_frame frame;
    bool cinema;
    uint32_t step; /* One of every `step` pixels is kept, in both directions. */
} host_video;

static host_video *video_of(uint64_t id)
{
    return (host_video *)(uintptr_t)id;
}

/* out: context, error. */
int32_t pc_host_video_start(uint32_t allow_hardware, uint64_t *out)
{
    pc_video_context *context = NULL;
    uint32_t os_error = 0;
    pc_status status = pc_video_context_create(allow_hardware != 0, &context, &os_error);
    out[0] = (uint64_t)(uintptr_t)context;
    out[1] = os_error;
    return status;
}

int32_t pc_host_video_stop(uint64_t context)
{
    return pc_video_context_destroy((pc_video_context *)(uintptr_t)context);
}

/* out: video, width, height, frames, per seconds, duration, decoded by the GPU, error, audio. */
int32_t pc_host_video_open(uint64_t context, const uint8_t *path, uint32_t loop, uint32_t cinema, uint64_t *out)
{
    host_video *opened = calloc(1, sizeof(*opened));
    if (opened == NULL) {
        return PC_ERR_OUT_OF_MEMORY;
    }
    opened->cinema = cinema != 0;
    pc_video_info info = {0};
    uint32_t os_error = 0;
    pc_status status = pc_video_open((pc_video_context *)(uintptr_t)context, (const char *)path,
                                     loop != 0, cinema ? 1920u : MAX_PREVIEW_WIDTH, &opened->video, &info, &os_error);
    if (status != PC_OK) {
        free(opened);
        opened = NULL;
    }
    out[0] = (uint64_t)(uintptr_t)opened;
    out[1] = info.width;
    out[2] = info.height;
    out[3] = info.fps_numerator;
    out[4] = info.fps_denominator;
    out[5] = (uint64_t)info.duration;
    out[6] = info.uses_d3d11;
    out[8] = info.has_audio;
    out[7] = os_error;
    return status;
}

/* Decodes one frame, which pc_host_video_pixels hands over. out: width, height, time, loop, error. */
int32_t pc_host_video_next(uint64_t video, uint64_t *out)
{
    host_video *opened = video_of(video);
    uint32_t os_error = 0;
    pc_status status = pc_video_next_frame(opened->video, &opened->frame, &os_error);
    uint32_t step = 1;
    while (!opened->cinema && ((opened->frame.width + step - 1) / step > MAX_PREVIEW_WIDTH ||
           (opened->frame.height + step - 1) / step > MAX_PREVIEW_HEIGHT)) {
        step++;
    }
    opened->step = step;
    out[0] = (opened->frame.width + step - 1) / step;
    out[1] = (opened->frame.height + step - 1) / step;
    out[2] = (uint64_t)opened->frame.timestamp;
    out[3] = opened->frame.loop_index;
    out[4] = os_error;
    return status;
}

/* The last frame in rows without padding, as the window takes it: R, G, B, A. */
int32_t pc_host_video_pixels(uint64_t video, uint8_t *output, size_t capacity)
{
    const pc_video_frame *frame = &video_of(video)->frame;
    uint32_t step = video_of(video)->step;
    size_t width = (frame->width + step - 1) / step;
    size_t height = (frame->height + step - 1) / step;
    if (frame->pixels == NULL || capacity != width * height * BYTES_PER_PIXEL) {
        return PC_ERR_INVALID_ARG;
    }
    for (size_t y = 0; y < height; y++) {
        const uint8_t *row = frame->pixels + y * step * frame->stride;
        for (size_t x = 0; x < width; x++) {
            const uint8_t *source = row + x * step * BYTES_PER_PIXEL;
            output[0] = source[2];
            output[1] = source[1];
            output[2] = source[0];
            output[3] = 255;
            output += BYTES_PER_PIXEL;
        }
    }
    return PC_OK;
}

/* out: error. */
int32_t pc_host_video_seek(uint64_t video, int64_t position, uint64_t *out)
{
    uint32_t os_error = 0;
    pc_status status = pc_video_seek(video_of(video)->video, position, &os_error);
    out[0] = os_error;
    return status;
}

void pc_host_video_audio(uint64_t video, uint32_t muted, uint32_t volume)
{
    pc_video_set_audio(video_of(video)->video, muted != 0, volume);
}

void pc_host_video_pause(uint64_t video, uint32_t paused)
{
    pc_video_set_paused(video_of(video)->video, paused != 0);
}

void pc_host_video_pump(uint64_t video, int64_t timestamp)
{
    pc_video_pump_audio(video_of(video)->video, timestamp);
}

void pc_host_video_close(uint64_t video)
{
    pc_video_close(video_of(video)->video);
    free(video_of(video));
}

/* ---- On-demand store sign-in ----------------------------------------------------------- */

int32_t pc_host_webview_available(void)
{
    return pc_webview_is_available() ? 1 : 0;
}

int32_t pc_host_webview_cancel(void)
{
    return pc_webview_auth_cancel();
}

/* Wipe the caller-owned transport buffer after decoding the callback or proof. */
void pc_host_wipe(uint8_t *buffer, size_t size)
{
    if (buffer != NULL && size != 0) {
        SecureZeroMemory(buffer, size);
    }
}

/* A distributor can package authorized public-desktop client authentication as raw ASCII
 * resources. Never search a plugin directory, load another module or consult a user's files. */
uint32_t pc_host_desktop_auth(uint32_t provider, uint8_t *buffer, size_t capacity)
{
    const wchar_t *name;
    switch (provider) {
    case 1: name = L"PLAYCADDY_GOG_CLIENT_AUTH"; break;
    case 2: name = L"PLAYCADDY_EPIC_CLIENT_AUTH"; break;
    default: return 0;
    }
    HMODULE app = GetModuleHandleW(NULL);
    HRSRC resource = FindResourceW(app, name, MAKEINTRESOURCEW(10)); /* RT_RCDATA */
    if (resource == NULL) {
        return 0;
    }
    DWORD size = SizeofResource(app, resource);
    if (size == 0 || size > capacity) {
        return 0;
    }
    HGLOBAL data = LoadResource(app, resource);
    const void *value = data != NULL ? LockResource(data) : NULL;
    if (value == NULL) {
        return 0;
    }
    memcpy(buffer, value, size);
    return size;
}

/* out: callback size, residual process count, profile deleted, OS error. */
int32_t pc_host_webview_run(const uint8_t *start, const uint8_t *callback, const uint8_t *title,
                             uint32_t width, uint32_t height, uint32_t timeout_ms,
                             uint32_t capture, uint8_t *output, size_t capacity,
                             uint8_t *detail, size_t detail_capacity, uint64_t *out)
{
    pc_webview_auth_options options = {(const char *)start, (const char *)callback,
                                       (const char *)title, width, height, timeout_ms,
                                       (pc_webview_capture)capture};
    pc_webview_auth_result result = {0};
    uint32_t error = 0;
    pc_status status = pc_webview_auth_run(&options, &result, &error);
    if (detail_capacity > 0) {
        size_t used = strlen(result.detail);
        if (used >= detail_capacity) { used = detail_capacity - 1; }
        memcpy(detail, result.detail, used);
        detail[used] = 0;
    }
    out[0] = 0;
    out[1] = result.residual_processes;
    out[2] = result.profile_deleted;
    out[3] = error;
    if (status == PC_OK) {
        if (result.residual_processes != 0 || !result.profile_deleted || result.callback_url == NULL) {
            status = PC_ERR_OS;
        } else {
            size_t length = strlen(result.callback_url);
            if (length > capacity) {
                status = PC_ERR_TOO_LARGE;
            } else {
                memcpy(output, result.callback_url, length);
                out[0] = length;
            }
        }
    }
    pc_webview_auth_result_free(&result);
    return status;
}

/* Independent 128-bit state and 256-bit verifier in hex, then the 43-byte S256 challenge.
 * Only the state and challenge go to the browser. Windows supplies both randomness and SHA. */
int32_t pc_host_pkce(uint8_t *output, size_t capacity)
{
    static const char hex[] = "0123456789abcdef";
    uint8_t random[48];
    uint8_t digest[32];
    char encoded[45];
    DWORD size = sizeof(encoded);
    pc_status status = PC_ERR_OS;
    if (capacity < 32 + 64 + 43) {
        return PC_ERR_TOO_LARGE;
    }
    if (BCryptGenRandom(NULL, random, sizeof(random), BCRYPT_USE_SYSTEM_PREFERRED_RNG) >= 0) {
        for (size_t i = 0; i < sizeof(random); i++) {
            output[2 * i] = (uint8_t)hex[random[i] >> 4];
            output[2 * i + 1] = (uint8_t)hex[random[i] & 15];
        }
        if (BCryptHash(BCRYPT_SHA256_ALG_HANDLE, NULL, 0, output + 32, 64, digest,
                       sizeof(digest)) >= 0 &&
            CryptBinaryToStringA(digest, sizeof(digest), CRYPT_STRING_BASE64 | CRYPT_STRING_NOCRLF,
                                 encoded, &size) && size == 44 && encoded[43] == '=') {
            for (size_t i = 0; i < 43; i++) {
                char c = encoded[i];
                if (c == '+') {
                    c = '-';
                } else if (c == '/') {
                    c = '_';
                }
                output[96 + i] = (uint8_t)c;
            }
            status = PC_OK;
        }
    }
    SecureZeroMemory(random, sizeof(random));
    if (status != PC_OK) {
        SecureZeroMemory(output, capacity);
    }
    return status;
}

/* A single recipe slot. A positive, never reused request ID is also the
 * cancellation capability. The waiting thread alone owns all handles. */
static volatile LONG64 contained_id;

int32_t pc_host_cancel_contained(int64_t id)
{
    return id > 0 && InterlockedCompareExchange64(&contained_id, -id, id) == id;
}

/* Drain up to one pipe (256 KiB) per stream before checking cancellation and time again. */
static void drain_contained(pc_worker *worker, pc_worker_stream stream)
{
    uint8_t discard[16384];
    for (size_t drained = 0; drained < WORKER_PIPE_BYTES; drained += sizeof(discard)) {
        uint32_t received, error;
        if (pc_worker_read(worker, stream, discard, sizeof(discard), &received, &error) != PC_OK ||
            received != sizeof(discard)) {
            break;
        }
    }
}

/* 0: exit code returned, 1: timeout, 2: cancelled, -1: failed. */
int32_t pc_host_run_contained(const uint8_t *exe, const uint8_t *args, size_t length,
                              const uint8_t *cwd, uint32_t timeout_ms, int64_t id, uint32_t *code)
{
    if (!timeout_ms || timeout_ms > 300000 || id <= 0 || !code || !exe || !cwd ||
        length > 131072 || (length && (!args || args[length - 1])) ||
        InterlockedCompareExchange64(&contained_id, id, 0) != 0) {
        return -1;
    }
    uint64_t out[4] = {0};
    int32_t result = -1;
    /* pc_host_spawn uses pc_worker_spawn: private desktop, suspended until
     * assigned to a kill-on-close Job, no inherited console or shell. */
    if (pc_host_spawn(exe, args, length, cwd, 512ULL << 20, 1, out) == PC_OK) {
        pc_worker *worker = worker_of(out[0]);
        pc_worker_close_stdin(worker);
        ULONGLONG start = GetTickCount64();
        uint32_t error = 0;
        for (;;) {
            if (InterlockedCompareExchange64(&contained_id, 0, 0) != id) {
                result = 2;
                break;
            }
            ULONGLONG elapsed = GetTickCount64() - start;
            if (elapsed >= timeout_ms) {
                result = 1;
                break;
            }
            bool running;
            DWORD left = timeout_ms - (DWORD)elapsed;
            if (pc_worker_poll(worker, left < 10 ? left : 10, &running, code, &error) != PC_OK) { break; }
            if (!running) {
                result = 0;
                break;
            }
            drain_contained(worker, PC_WORKER_STDOUT);
            drain_contained(worker, PC_WORKER_STDERR);
        }
        if (result != 0) { pc_worker_kill(worker, ERROR_CANCELLED, &error); }
        pc_worker_close(worker);
    }
    InterlockedExchange64(&contained_id, 0);
    return result;
}

/* Read-only Windows .lnk resolution via IShellLinkW + IPersistFile.
 * Writes `target\0args\0cwd\0` as UTF-8 into `output`. out: bytes written, OS error. */
int32_t pc_host_resolve_shortcut(const uint8_t *path, uint8_t *output, size_t capacity, uint64_t *out)
{
    out[0] = 0;
    out[1] = 0;
    if (path == NULL || path[0] == '\0' || output == NULL || capacity < 4) {
        return PC_ERR_INVALID_ARG;
    }
    int wlen = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)path, -1, NULL, 0);
    if (wlen <= 0 || wlen > 32768) {
        return PC_ERR_INVALID_ARG;
    }
    wchar_t *wpath = (wchar_t *)calloc((size_t)wlen, sizeof(wchar_t));
    if (wpath == NULL) {
        return PC_ERR_OUT_OF_MEMORY;
    }
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)path, -1, wpath, wlen);

    HRESULT init_hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    bool did_init = SUCCEEDED(init_hr);
    IShellLinkW *link = NULL;
    IPersistFile *file = NULL;
    wchar_t *target = (wchar_t *)calloc(32768, sizeof(wchar_t));
    wchar_t *args = (wchar_t *)calloc(32768, sizeof(wchar_t));
    wchar_t *cwd = (wchar_t *)calloc(32768, sizeof(wchar_t));
    pc_status status = PC_ERR_OS;
    if (target == NULL || args == NULL || cwd == NULL) {
        status = PC_ERR_OUT_OF_MEMORY;
    } else {
        HRESULT hr = CoCreateInstance(&CLSID_ShellLink, NULL, CLSCTX_INPROC_SERVER,
                                      &IID_IShellLinkW, (void **)&link);
        if (SUCCEEDED(hr) && link != NULL) {
            hr = IShellLinkW_QueryInterface(link, &IID_IPersistFile, (void **)&file);
            if (SUCCEEDED(hr) && file != NULL) {
                hr = IPersistFile_Load(file, wpath, STGM_READ);
                if (SUCCEEDED(hr)) {
                    HRESULT phr = IShellLinkW_GetPath(link, target, 32768, NULL, SLGP_RAWPATH);
                    if (FAILED(phr) || target[0] == L'\0') {
                        IShellLinkW_GetPath(link, target, 32768, NULL, 0);
                    }
                    IShellLinkW_GetArguments(link, args, 32768);
                    IShellLinkW_GetWorkingDirectory(link, cwd, 32768);
                    const wchar_t *parts[3] = {target, args, cwd};
                    size_t pos = 0;
                    status = PC_OK;
                    for (int i = 0; i < 3; i++) {
                        int need = WideCharToMultiByte(CP_UTF8, 0, parts[i], -1, NULL, 0, NULL, NULL);
                        if (need <= 0) {
                            status = PC_ERR_OS;
                            break;
                        }
                        if (pos + (size_t)need > capacity) {
                            status = PC_ERR_TOO_LARGE;
                            break;
                        }
                        WideCharToMultiByte(CP_UTF8, 0, parts[i], -1, (char *)(output + pos), need, NULL, NULL);
                        pos += (size_t)need;
                    }
                    if (status == PC_OK) {
                        out[0] = pos;
                    }
                } else {
                    out[1] = (uint32_t)hr;
                    status = (hr == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND) ||
                              hr == HRESULT_FROM_WIN32(ERROR_PATH_NOT_FOUND))
                                 ? PC_ERR_NOT_FOUND
                                 : PC_ERR_OS;
                }
            }
        }
    }
    if (file != NULL) { IPersistFile_Release(file); }
    if (link != NULL) { IShellLinkW_Release(link); }
    free(cwd);
    free(args);
    free(target);
    free(wpath);
    if (did_init) { CoUninitialize(); }
    return status;
}

uint32_t pc_host_current_pid(void)
{
    return (uint32_t)GetCurrentProcessId();
}

/* Wait passively for `pid` to exit without forcing termination. 0 = exited/gone, 1 = timeout, -1 = error. */
int32_t pc_host_wait_pid(uint32_t pid, uint32_t timeout_ms)
{
    if (pid == 0) {
        return 0;
    }
    HANDLE h = OpenProcess(SYNCHRONIZE, FALSE, (DWORD)pid);
    if (h == NULL) {
        DWORD err = GetLastError();
        return (err == ERROR_INVALID_PARAMETER || err == ERROR_NOT_FOUND) ? 0 : -1;
    }
    DWORD w = WaitForSingleObject(h, (DWORD)timeout_ms);
    CloseHandle(h);
    if (w == WAIT_OBJECT_0) { return 0; }
    if (w == WAIT_TIMEOUT) { return 1; }
    return -1;
}

/* Returns 1 if another process (PID != own_pid) is running the exact executable `exe`, 0 otherwise, -1 on error. */
int32_t pc_host_other_instance(const uint8_t *exe, uint32_t own_pid)
{
    if (exe == NULL || exe[0] == '\0') { return -1; }
    wchar_t *w_exe = NULL;
    if (pc_internal_utf8_to_wide((const char *)exe, &w_exe) != PC_OK) { return -1; }
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE) {
        pc_free(w_exe);
        return -1;
    }
    int32_t found = 0;
    PROCESSENTRY32W entry = {0};
    entry.dwSize = sizeof(entry);
    wchar_t buf[32768];
    if (Process32FirstW(snap, &entry)) {
        do {
            if (entry.th32ProcessID == 0 || entry.th32ProcessID == (DWORD)own_pid) { continue; }
            HANDLE proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, entry.th32ProcessID);
            if (proc == NULL) { continue; }
            DWORD cap = (DWORD)(sizeof(buf) / sizeof(buf[0]));
            if (QueryFullProcessImageNameW(proc, 0, buf, &cap) && _wcsicmp(buf, w_exe) == 0) {
                found = 1;
            }
            CloseHandle(proc);
            if (found) { break; }
        } while (Process32NextW(snap, &entry));
    }
    CloseHandle(snap);
    pc_free(w_exe);
    return found;
}

/* Atomic same-volume executable swap via ReplaceFileW. `backup` may be empty (rollback). 0 = ok, else Win32 error. */
int32_t pc_host_replace_file(const uint8_t *replaced, const uint8_t *replacement, const uint8_t *backup)
{
    if (replaced == NULL || replaced[0] == '\0' || replacement == NULL || replacement[0] == '\0') {
        return (int32_t)ERROR_INVALID_PARAMETER;
    }
    wchar_t *w_replaced = NULL;
    wchar_t *w_replacement = NULL;
    wchar_t *w_backup = NULL;
    if (pc_internal_utf8_to_wide((const char *)replaced, &w_replaced) != PC_OK ||
        pc_internal_utf8_to_wide((const char *)replacement, &w_replacement) != PC_OK) {
        pc_free(w_replaced);
        pc_free(w_replacement);
        return (int32_t)ERROR_INVALID_PARAMETER;
    }
    if (backup != NULL && backup[0] != '\0') {
        if (pc_internal_utf8_to_wide((const char *)backup, &w_backup) != PC_OK) {
            pc_free(w_replaced);
            pc_free(w_replacement);
            return (int32_t)ERROR_INVALID_PARAMETER;
        }
    }
    BOOL ok = ReplaceFileW(w_replaced, w_replacement, w_backup, REPLACEFILE_WRITE_THROUGH, NULL, NULL);
    DWORD err = ok ? 0 : GetLastError();
    if (!ok) {
        if (w_backup != NULL) {
            /* Partial failure (e.g. ERROR_UNABLE_TO_MOVE_REPLACEMENT_2 = 1177) can leave target moved to backup. */
            if (GetFileAttributesW(w_replaced) == INVALID_FILE_ATTRIBUTES &&
                GetFileAttributesW(w_backup) != INVALID_FILE_ATTRIBUTES) {
                (void)MoveFileExW(w_backup, w_replaced, MOVEFILE_WRITE_THROUGH);
            }
        } else {
            /* Rollback path (no backup requested): fall back to MoveFileExW if target is absent or ReplaceFileW failed. */
            if (MoveFileExW(w_replacement, w_replaced, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
                err = 0;
            }
        }
    }
    pc_free(w_backup);
    pc_free(w_replacement);
    pc_free(w_replaced);
    return (int32_t)err;
}

/* Launch an executable detached without shell parsing. `arguments` is NUL-separated. 0 = ok, else Win32 error. */
int32_t pc_host_spawn_detached(const uint8_t *exe, const uint8_t *arguments, size_t arguments_size,
                               const uint8_t *directory, uint32_t no_window)
{
    if (exe == NULL || exe[0] == '\0') {
        return (int32_t)ERROR_INVALID_PARAMETER;
    }
    const char *list[MAX_ARGUMENTS];
    size_t count = 0;
    for (size_t at = 0; at < arguments_size; at += strlen((const char *)arguments + at) + 1) {
        if (count == MAX_ARGUMENTS) { return (int32_t)ERROR_INVALID_PARAMETER; }
        list[count++] = (const char *)arguments + at;
    }
    wchar_t *w_exe = NULL;
    wchar_t *w_cwd = NULL;
    wide_builder command = {0};
    if (pc_internal_utf8_to_wide((const char *)exe, &w_exe) != PC_OK) {
        return (int32_t)ERROR_INVALID_PARAMETER;
    }
    if (directory != NULL && directory[0] != '\0') {
        if (pc_internal_utf8_to_wide((const char *)directory, &w_cwd) != PC_OK) {
            pc_free(w_exe);
            return (int32_t)ERROR_INVALID_PARAMETER;
        }
    }
    pc_worker_options opts = {0};
    opts.arguments = list;
    opts.argument_count = count;
    pc_status st = build_command_line(w_exe, &opts, &command);
    if (st != PC_OK || command.text == NULL) {
        pc_free(command.text);
        pc_free(w_cwd);
        pc_free(w_exe);
        return (int32_t)ERROR_INVALID_PARAMETER;
    }
    STARTUPINFOW si = {0};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi = {0};
    DWORD flags = DETACHED_PROCESS | (no_window ? CREATE_NO_WINDOW : 0u);
    BOOL ok = CreateProcessW(w_exe, command.text, NULL, NULL, FALSE, flags, NULL, w_cwd, &si, &pi);
    DWORD err = ok ? 0 : GetLastError();
    if (ok) {
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
    }
    pc_free(command.text);
    pc_free(w_cwd);
    pc_free(w_exe);
    return (int32_t)err;
}

/* Run `<exe> --version` with redirected stdout, suppressed error dialogs, and bounded timeout (ms). */
int32_t pc_host_probe_version(const uint8_t *exe, uint32_t timeout_ms, uint8_t *output, size_t capacity, uint64_t *out)
{
    if (out != NULL) { out[0] = 0; out[1] = 0; }
    if (exe == NULL || exe[0] == '\0' || output == NULL || capacity == 0) {
        return PC_ERR_INVALID_ARG;
    }
    wchar_t *w_exe = NULL;
    wide_builder command = {0};
    if (pc_internal_utf8_to_wide((const char *)exe, &w_exe) != PC_OK) {
        return PC_ERR_INVALID_ARG;
    }
    const char *argv[1] = {"--version"};
    pc_worker_options opts = {0};
    opts.arguments = argv;
    opts.argument_count = 1;
    if (build_command_line(w_exe, &opts, &command) != PC_OK || command.text == NULL) {
        pc_free(command.text);
        pc_free(w_exe);
        return PC_ERR_INVALID_ARG;
    }
    SECURITY_ATTRIBUTES sa = {0};
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;
    HANDLE rpipe = NULL, wpipe = NULL;
    if (!CreatePipe(&rpipe, &wpipe, &sa, 0)) {
        pc_free(command.text);
        pc_free(w_exe);
        return PC_ERR_OS;
    }
    SetHandleInformation(rpipe, HANDLE_FLAG_INHERIT, 0);
    STARTUPINFOW si = {0};
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdOutput = wpipe;
    si.hStdError = wpipe;
    PROCESS_INFORMATION pi = {0};
    DWORD prev_mode = 0;
    BOOL mode_changed = SetThreadErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX, &prev_mode);
    BOOL ok = CreateProcessW(w_exe, command.text, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi);
    DWORD create_err = ok ? 0 : GetLastError();
    if (mode_changed) { SetThreadErrorMode(prev_mode, NULL); }
    CloseHandle(wpipe);
    pc_free(command.text);
    pc_free(w_exe);
    if (!ok) {
        if (out != NULL) { out[1] = create_err; }
        CloseHandle(rpipe);
        return PC_ERR_OS;
    }
    CloseHandle(pi.hThread);
    DWORD wait = WaitForSingleObject(pi.hProcess, (DWORD)timeout_ms);
    if (wait != WAIT_OBJECT_0) {
        TerminateProcess(pi.hProcess, 1);
        WaitForSingleObject(pi.hProcess, 2000);
        CloseHandle(pi.hProcess);
        CloseHandle(rpipe);
        return PC_ERR_TIMEOUT;
    }
    DWORD exit_code = 1;
    GetExitCodeProcess(pi.hProcess, &exit_code);
    CloseHandle(pi.hProcess);
    size_t total = 0;
    while (total < capacity) {
        DWORD avail = 0;
        if (!PeekNamedPipe(rpipe, NULL, 0, NULL, &avail, NULL) || avail == 0) { break; }
        DWORD want = (DWORD)((capacity - total) < avail ? (capacity - total) : avail);
        DWORD got = 0;
        if (!ReadFile(rpipe, output + total, want, &got, NULL) || got == 0) { break; }
        total += (size_t)got;
    }
    CloseHandle(rpipe);
    if (out != NULL) {
        out[0] = total;
        out[1] = exit_code;
    }
    return exit_code == 0 ? PC_OK : PC_ERR_OS;
}
