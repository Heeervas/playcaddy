/*
 * Smoke test for the Windows shims.
 *
 *   smoke_shims.exe [--url https://...] [--mp4 clip.mp4] [--iterations 100]
 *
 * Prints PASS, FAIL or SKIP per check and exits with 1 if anything failed. SKIP means that a
 * check could not run here; it is not evidence that the feature works. The executable also
 * starts itself with --child-* arguments to act as the contained worker.
 */
#include "controller/win_xinput.h"
#include "media-foundation/win_mf_video.h"
#include "pc_internal.h"
#include "platform/win_platform.h"

#include <psapi.h>

#include <inttypes.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#define TEXT_CAPACITY 1024
#define WARMUP_ITERATIONS 10
#define FRAMES_PER_OPEN 3
#define MAX_PRIVATE_GROWTH (16 * 1024 * 1024)
/*
 * A leak of 255 KB per cycle, the rate first seen with software decoding, stays under
 * MAX_PRIVATE_GROWTH for 50 cycles, so a plateau needs a limit per cycle as well.
 */
#define MAX_PRIVATE_GROWTH_PER_CYCLE (80 * 1024)
#define MIN_PLATEAU_CYCLES 25
#define MAX_HANDLE_GROWTH 32

static int passes;
static int failures;
static int skips;

/* ---- Reporting ------------------------------------------------------------------------ */

static void report(const char *result, const char *name, const char *format, va_list arguments)
{
    printf("[%s] %s: ", result, name);
    vprintf(format, arguments);
    printf("\n");
    fflush(stdout);
}

static bool check(bool ok, const char *name, const char *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    report(ok ? "PASS" : "FAIL", name, format, arguments);
    va_end(arguments);
    if (ok) {
        passes++;
    } else {
        failures++;
    }
    return ok;
}

static void skip(const char *name, const char *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    report("SKIP", name, format, arguments);
    va_end(arguments);
    skips++;
}

static char *to_utf8(const wchar_t *wide)
{
    int length = WideCharToMultiByte(CP_UTF8, 0, wide, -1, NULL, 0, NULL, NULL);
    char *utf8 = length > 0 ? pc_internal_alloc((size_t)length) : NULL;
    if (utf8 != NULL) {
        WideCharToMultiByte(CP_UTF8, 0, wide, -1, utf8, length, NULL, NULL);
    }
    return utf8;
}

/* ---- Child modes ---------------------------------------------------------------------- */

static int child_echo(const wchar_t *argument)
{
    char line[TEXT_CAPACITY] = {0};
    wchar_t desktop[TEXT_CAPACITY] = {0};
    if (fgets(line, sizeof(line), stdin) == NULL) {
        return 2;
    }
    line[strcspn(line, "\r\n")] = '\0';
    GetUserObjectInformationW(GetThreadDesktop(GetCurrentThreadId()), UOI_NAME, desktop,
                              sizeof(desktop), NULL);
    printf("stdin=%s|argument=%ls|desktop=%ls\n", line, argument, desktop);
    return 7;
}

/* Behaves like a rude plugin: opens a window and tries to take the foreground. */
static int child_steal_focus(void)
{
    HWND window = CreateWindowExW(WS_EX_TOPMOST, L"STATIC", L"focus thief", WS_OVERLAPPEDWINDOW,
                                  100, 100, 300, 200, NULL, NULL, NULL, NULL);
    if (window == NULL) {
        return 2;
    }
    ShowWindow(window, SW_SHOW); /* The first call is overridden by STARTUPINFO. */
    ShowWindow(window, SW_SHOW);
    printf("window ready\n");
    fflush(stdout);
    for (int i = 0; i < 20; i++) {
        SetForegroundWindow(window);
        MSG message;
        while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
            DispatchMessageW(&message);
        }
        Sleep(50);
    }
    return 0;
}

/* ---- Platform checks ------------------------------------------------------------------ */

static DWORD WINAPI http_thread(void *arg)
{
    pc_http_response reply;
    uint32_t error;
    pc_status status = pc_http_request(arg, &reply, &error);
    bool ok = status == PC_OK && reply.status_code == 200 && reply.body_size > 0;
    pc_http_response_free(&reply);
    return ok ? 0 : 1;
}

static void test_http_pool(pc_http_options options)
{
    HANDLE threads[4];
    for (size_t i = 0; i < ARRAYSIZE(threads); ++i) {
        threads[i] = CreateThread(NULL, 0, http_thread, &options, 0, NULL);
    }
    for (size_t i = 0; i < ARRAYSIZE(threads); ++i) {
        DWORD result = 1;
        if (threads[i]) {
            WaitForSingleObject(threads[i], INFINITE);
            GetExitCodeThread(threads[i], &result);
            CloseHandle(threads[i]);
        }
        check(result == 0, "http.concurrent", "worker=%zu", i);
    }
}

static void test_http_stream(pc_http_options options)
{
    char path[128];
    snprintf(path, sizeof(path), "playcaddy-stream-%lu-%llu.tmp", GetCurrentProcessId(), GetTickCount64());
    options.output_file_path = path;
    pc_http_response reply;
    uint32_t error;
    pc_status status = pc_http_request(&options, &reply, &error);
    WIN32_FILE_ATTRIBUTE_DATA info;
    check(status == PC_OK && reply.status_code == 200 && !reply.body && reply.body_size > 0 &&
          GetFileAttributesExA(path, GetFileExInfoStandard, &info) && info.nFileSizeLow == reply.body_size,
          "http.stream", "status=%d bytes=%zu", (int)status, reply.body_size);
    pc_http_response_free(&reply);
    if (status != PC_OK || !DeleteFileA(path)) {
        check(false, "http.stream.remove", "error=%lu", GetLastError());
        return;
    }
    options.max_response_bytes = 1;
    status = pc_http_request(&options, &reply, &error);
    check(status == PC_ERR_TOO_LARGE && GetFileAttributesA(path) == INVALID_FILE_ATTRIBUTES &&
          GetLastError() == ERROR_FILE_NOT_FOUND, "http.stream.limit", "status=%d", (int)status);
    pc_http_response_free(&reply);
}

static void test_http(const char *url)
{
    const char *headers[] = {"Accept: */*"};
    pc_http_options options = {0};
    options.url = url;
    options.headers = headers;
    options.header_count = 1;
    options.timeout_ms = 15000;

    uint32_t error = 0;
    pc_http_response response;
    pc_status status;
    for (int i = 0; i < 4; ++i) {
        ULONGLONG start = GetTickCount64();
        status = pc_http_request(&options, &response, &error);
        check(status == PC_OK && response.status_code == 200 && response.body_size > 0, "http.get",
              "request=%d status=%d http=%u http_protocol=%u local_port=%u ms=%llu os_error=%u", i + 1,
              (int)status, response.status_code, response.http_protocol,
              (unsigned)response.local_port, GetTickCount64() - start, error);
        pc_http_response_free(&response);
    }
    pc_http_response_free(&response);
    check(!response.headers && !response.body && !response.body_size, "http.free.twice", "zeroed");
    test_http_pool(options);
    test_http_stream(options);
    options.method = "HEAD";
    status = pc_http_request(&options, &response, &error);
    check(status == PC_OK && response.status_code == 200 && !response.body_size, "http.head",
          "http=%u", response.status_code);
    pc_http_response_free(&response);
    options.method = "GET";
    headers[0] = "Range: bytes=0-0";
    status = pc_http_request(&options, &response, &error);
    check(status == PC_OK && ((response.status_code == 206 && response.body_size == 1) ||
          (response.status_code == 200 && response.body_size > 0)), "http.range",
          "http=%u bytes=%zu (200 means Range ignored)", response.status_code, response.body_size);
    pc_http_response_free(&response);
    headers[0] = "Accept: */*";

    options.max_response_bytes = 4; /* Some api.github.com/zen replies have only 15 bytes. */
    status = pc_http_request(&options, &response, &error);
    check(status == PC_ERR_TOO_LARGE && response.body == NULL, "http.limit",
          "4-byte limit returned status=%" PRId32, status);
    pc_http_response_free(&response);
    options.max_response_bytes = 0;

    options.url = "http://example.com/";
    status = pc_http_request(&options, &response, &error);
    check(status == PC_ERR_INVALID_ARG, "http.plaintext_rejected", "status=%" PRId32, status);

    options.url = "https://www.github.com/"; /* Redirects to https://github.com/. */
    status = pc_http_request(&options, &response, &error);
    bool has_location = response.headers != NULL &&
                        (strstr(response.headers, "\nLocation:") != NULL ||
                         strstr(response.headers, "\nlocation:") != NULL);
    check(status == PC_OK && response.status_code / 100 == 3 && has_location,
          "http.redirect_not_followed",
          "%s status=%" PRId32 " http=%" PRIu32 " location header=%d os_error=%" PRIu32,
          options.url, status, response.status_code, has_location, error);
    pc_http_response_free(&response);
}

/*
 * Expects PC_ERR_DENIED, or PC_ERR_INVALID_ARG if WinHTTP cannot parse the literal. Any other
 * failure does not count: a closed port gives PC_ERR_NETWORK even without the address check.
 */
static void test_http_private_addresses(void)
{
    static const char *const urls[] = {
        "https://127.0.0.1/",   "https://169.254.169.254/", "https://10.0.0.1/",
        "https://172.16.0.1/",  "https://192.168.0.1/",     "https://0.0.0.0/",
        "https://[::1]/",       "https://[::]/",            "https://[::ffff:7f00:1]/",
        "https://[fe80::1]/",   "https://[fc00::1]/",       "https://localhost/",
        "https://192.0.2.1/", "https://[2001:db8::1]/",
    };
    pc_http_options options = {0};
    pc_http_response response;
    uint32_t error = 0;
    options.timeout_ms = 5000;
    for (size_t i = 0; i < sizeof(urls) / sizeof(urls[0]); i++) {
        options.url = urls[i];
        pc_status status = pc_http_request(&options, &response, &error);
        check(status == PC_ERR_DENIED, "http.private_denied",
              "%s status=%" PRId32 " os_error=%" PRIu32, urls[i], status, error);
        pc_http_response_free(&response);
    }

    options.url = "https://127.0.0.1:1/";
    options.allow_private_addresses = true;
    pc_status status = pc_http_request(&options, &response, &error);
    check(status == PC_ERR_NETWORK || status == PC_ERR_TIMEOUT, "http.private_opt_in",
          "%s was tried and nothing listens there, status=%" PRId32 " os_error=%" PRIu32,
          options.url, status, error);
    pc_http_response_free(&response);
}

static void test_dpapi(void)
{
    static const uint8_t secret[] = "refresh-token-\x01\x02";
    static const uint8_t entropy[] = "playcaddy-smoke";
    uint8_t *sealed = NULL;
    uint8_t *plain = NULL;
    uint32_t sealed_size = 0;
    uint32_t plain_size = 0;
    uint32_t error = 0;

    pc_status status = pc_dpapi_protect(secret, sizeof(secret), entropy, sizeof(entropy), &sealed,
                                        &sealed_size, &error);
    if (!check(status == PC_OK, "dpapi.protect", "status=%" PRId32 " os_error=%" PRIu32, status,
               error)) {
        return;
    }
    status = pc_dpapi_unprotect(sealed, sealed_size, entropy, sizeof(entropy), &plain, &plain_size,
                                &error);
    check(status == PC_OK && plain_size == sizeof(secret) &&
              memcmp(plain, secret, sizeof(secret)) == 0,
          "dpapi.round_trip", "%" PRIu32 " sealed bytes, status=%" PRId32, sealed_size, status);
    pc_free(plain);

    status = pc_dpapi_unprotect(sealed, sealed_size, NULL, 0, &plain, &plain_size, &error);
    check(status != PC_OK && plain == NULL, "dpapi.wrong_entropy", "status=%" PRId32, status);
    pc_free(plain);
    pc_free(sealed);
}

/* Collects stdout until end-of-file, `stop_at` appears, or five seconds pass. */
static void read_stdout(pc_worker *worker, const char *stop_at, char *text, size_t capacity)
{
    size_t length = 0;
    ULONGLONG deadline = GetTickCount64() + 5000;
    text[0] = '\0';
    while (GetTickCount64() < deadline && length + 1 < capacity) {
        uint32_t received = 0;
        pc_status status =
            pc_worker_read(worker, PC_WORKER_STDOUT, (uint8_t *)text + length,
                           (uint32_t)(capacity - length - 1), &received, NULL);
        length += received;
        text[length] = '\0';
        if (status != PC_OK || (stop_at != NULL && strstr(text, stop_at) != NULL)) {
            return;
        }
        if (received == 0) {
            Sleep(5);
        }
    }
}

static pc_worker *spawn_child(const char *name, const char *self, const char *const *arguments,
                              size_t count, pc_worker_info *info)
{
    pc_worker_options options = {0};
    options.exe_path = self;
    options.arguments = arguments;
    options.argument_count = count;
    options.memory_limit_bytes = 256u * 1024u * 1024u;

    pc_worker *worker = NULL;
    uint32_t error = 0;
    pc_status status = pc_worker_spawn(&options, &worker, info, &error);
    check(status == PC_OK, name, "pid=%" PRIu32 " ui_limits=%d status=%" PRId32 " os_error=%" PRIu32,
          info->process_id, info->ui_limits_applied, status, error);
    return worker;
}

static void test_worker_echo(const char *self)
{
    static const char tricky[] = "a b \"quoted\" back\\slash\\";
    static const char input[] = "hello\n";
    const char *arguments[] = {"--child-echo", tricky};
    pc_worker_info info;
    pc_worker *worker = spawn_child("worker.spawn", self, arguments, 2, &info);
    if (worker == NULL) {
        return;
    }

    char output[TEXT_CAPACITY];
    char expected[TEXT_CAPACITY];
    snprintf(expected, sizeof(expected), "stdin=hello|argument=%s|desktop=PlayCaddyWorkers",
             tricky);
    pc_status status =
        pc_worker_write(worker, (const uint8_t *)input, sizeof(input) - 1, NULL);
    pc_worker_close_stdin(worker);
    read_stdout(worker, NULL, output, sizeof(output));
    check(status == PC_OK && strstr(output, expected) != NULL, "worker.stdio", "got \"%s\"",
          output);

    bool running = true;
    uint32_t exit_code = 0;
    status = pc_worker_poll(worker, 5000, &running, &exit_code, NULL);
    check(status == PC_OK && !running && exit_code == 7, "worker.exit_code",
          "running=%d exit_code=%" PRIu32, running, exit_code);
    pc_worker_close(worker);
}

static void test_worker_kill_on_close(const char *self)
{
    const char *arguments[] = {"--child-sleep"};
    pc_worker_info info;
    pc_worker *worker = spawn_child("worker.spawn_sleeper", self, arguments, 1, &info);
    if (worker == NULL) {
        return;
    }
    /* An independent handle observes the child after the worker is gone. */
    HANDLE process = OpenProcess(SYNCHRONIZE, FALSE, info.process_id);
    bool running = false;
    uint32_t exit_code = 0;
    pc_worker_poll(worker, 200, &running, &exit_code, NULL);
    pc_worker_close(worker);
    DWORD wait = process != NULL ? WaitForSingleObject(process, 5000) : WAIT_FAILED;
    check(running && wait == WAIT_OBJECT_0, "worker.kill_on_close",
          "running before close=%d, wait after close=%lu", running, wait);
    if (process != NULL) {
        CloseHandle(process);
    }
}

static void test_worker_focus(const char *self)
{
    uint32_t before = pc_get_foreground_pid();
    if (before == 0) {
        skip("worker.focus", "no foreground window; run this in the interactive session");
        return;
    }
    const char *arguments[] = {"--child-steal-focus"};
    pc_worker_info info;
    pc_worker *worker = spawn_child("worker.spawn_focus_thief", self, arguments, 1, &info);
    if (worker == NULL) {
        return;
    }
    char output[TEXT_CAPACITY];
    read_stdout(worker, "window ready", output, sizeof(output));
    bool ready = strstr(output, "window ready") != NULL;
    bool stolen = false;
    bool running = true;
    uint32_t exit_code = 0;
    ULONGLONG deadline = GetTickCount64() + 5000;
    while (running && GetTickCount64() < deadline) {
        stolen = stolen || pc_get_foreground_pid() == info.process_id;
        pc_worker_poll(worker, 10, &running, &exit_code, NULL);
    }
    check(ready && !stolen, "worker.focus",
          "window created=%d, foreground stolen=%d, foreground pid %" PRIu32 " -> %" PRIu32, ready,
          stolen, before, pc_get_foreground_pid());
    pc_worker_close(worker);
}

static void test_hardlink(void)
{
    wchar_t directory[MAX_PATH + 1];
    wchar_t source[TEXT_CAPACITY];
    wchar_t target[TEXT_CAPACITY];
    if (GetTempPathW(MAX_PATH + 1, directory) == 0) {
        check(false, "hardlink", "no temporary directory");
        return;
    }
    /* U+00F1 checks the UTF-8 to UTF-16 conversion. */
    swprintf(source, TEXT_CAPACITY, L"%lspc-smoke-\x00F1-%lu.src", directory,
             GetCurrentProcessId());
    swprintf(target, TEXT_CAPACITY, L"%lspc-smoke-\x00F1-%lu.dst", directory,
             GetCurrentProcessId());
    HANDLE file = CreateFileW(source, GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL,
                              NULL);
    if (file == INVALID_HANDLE_VALUE) {
        check(false, "hardlink", "cannot create the source file, error %lu", GetLastError());
        return;
    }
    char *source_utf8 = to_utf8(source);
    char *target_utf8 = to_utf8(target);
    CloseHandle(file);

    uint32_t error = 0;
    pc_status first = pc_hardlink_file(source_utf8, target_utf8, &error);
    pc_status second = pc_hardlink_file(source_utf8, target_utf8, NULL);
    DeleteFileW(source);
    bool survives = GetFileAttributesW(target) != INVALID_FILE_ATTRIBUTES;
    DeleteFileW(target);
    check(first == PC_OK && second == PC_ERR_ALREADY_EXISTS && survives, "hardlink",
          "create=%" PRId32 " (os_error=%" PRIu32 ") repeat=%" PRId32 " survives source delete=%d",
          first, error, second, survives);
    pc_free(target_utf8);
    pc_free(source_utf8);
}

/* Uses a throwaway scheme so that a real playcaddy:// registration is never touched. */
static void test_uri_scheme(const char *self)
{
    char scheme[64];
    wchar_t key[TEXT_CAPACITY];
    wchar_t command[TEXT_CAPACITY] = {0};
    DWORD size = sizeof(command);
    snprintf(scheme, sizeof(scheme), "playcaddy-smoke-%lu", GetCurrentProcessId());
    swprintf(key, TEXT_CAPACITY, L"Software\\Classes\\%hs\\shell\\open\\command", scheme);

    uint32_t error = 0;
    pc_status added = pc_register_uri_scheme(scheme, self, &error);
    LSTATUS read = RegGetValueW(HKEY_CURRENT_USER, key, NULL, RRF_RT_REG_SZ, NULL, command, &size);
    pc_status removed = pc_unregister_uri_scheme(scheme, NULL);
    pc_status missing = pc_unregister_uri_scheme(scheme, NULL);
    check(added == PC_OK && read == ERROR_SUCCESS && removed == PC_OK &&
              missing == PC_ERR_NOT_FOUND,
          "uri_scheme", "register=%" PRId32 " (os_error=%" PRIu32 ") command=%ls remove=%" PRId32,
          added, error, command, removed);
    check(pc_register_uri_scheme("bad\\name", self, NULL) == PC_ERR_INVALID_ARG,
          "uri_scheme.invalid_rejected", "a backslash is refused");
}

/* ---- Controllers ---------------------------------------------------------------------- */

static void test_controllers(void)
{
    pc_controllers *controllers = NULL;
    pc_status status = pc_controllers_open(&controllers);
    size_t total_events = 0;
    int connected = 0;
    for (int i = 0; i < 60 && status == PC_OK; i++) {
        pc_controller_event events[PC_CONTROLLER_MAX_EVENTS];
        size_t count = 0;
        status = pc_controllers_poll(controllers, events, PC_CONTROLLER_MAX_EVENTS, &count);
        total_events += count;
        Sleep(16);
    }
    for (uint32_t i = 0; i < PC_CONTROLLER_COUNT && status == PC_OK; i++) {
        pc_controller_state state;
        status = pc_controllers_get_state(controllers, i, &state);
        connected += state.connected ? 1 : 0;
    }
    check(status == PC_OK, "xinput.poll", "%d connected, %zu events, guide button available=%d",
          connected, total_events, pc_controllers_have_guide(controllers));
    pc_controllers_close(controllers);
}

/* ---- Video ---------------------------------------------------------------------------- */

typedef struct memory_usage {
    size_t working_set;
    size_t private_bytes;
    DWORD handles;
} memory_usage;

static memory_usage measure_memory(void)
{
    memory_usage usage = {0};
    PROCESS_MEMORY_COUNTERS_EX counters = {0};
    counters.cb = sizeof(counters);
    if (GetProcessMemoryInfo(GetCurrentProcess(), (PROCESS_MEMORY_COUNTERS *)&counters,
                             sizeof(counters))) {
        usage.working_set = counters.WorkingSetSize;
        usage.private_bytes = counters.PrivateUsage;
    }
    GetProcessHandleCount(GetCurrentProcess(), &usage.handles);
    return usage;
}

static bool open_and_read(pc_video_context *context, const char *path)
{
    pc_video *video = NULL;
    pc_video_info info;
    pc_status status = pc_video_open(context, path, true, 0, &video, &info, NULL);
    for (int i = 0; i < FRAMES_PER_OPEN && status == PC_OK; i++) {
        pc_video_frame frame;
        status = pc_video_next_frame(video, &frame, NULL);
    }
    pc_video_close(video);
    return status == PC_OK;
}

static bool test_video_decode(pc_video_context *context, bool expect_d3d11, const char *label,
                              const char *path)
{
    pc_video *video = NULL;
    pc_video_info info;
    uint32_t error = 0;
    pc_status status = pc_video_open(context, path, false, 960, &video, &info, &error);
    /* A silent fallback to software must not count as a hardware pass. */
    if (!check(status == PC_OK && info.uses_d3d11 == expect_d3d11, label,
               "open status=%" PRId32 " error=0x%08" PRIX32 " %" PRIu32 "x%" PRIu32 " fps=%" PRIu32
               "/%" PRIu32 " duration=%.2fs d3d11=%d",
               status, error, info.width, info.height, info.fps_numerator, info.fps_denominator,
               (double)info.duration / 1e7, info.uses_d3d11)) {
        pc_video_close(video);
        return false;
    }

    check(info.width > 0 && info.width <= 960 && info.height > 0, label, "asked for at most 960 wide, got %" PRIu32 "x%" PRIu32,
          info.width, info.height);

    pc_video_frame frame = {0};
    int frames = 0;
    bool monotonic = true;
    int64_t previous = -1;
    ULONGLONG started = GetTickCount64();
    while ((status = pc_video_next_frame(video, &frame, &error)) == PC_OK) {
        monotonic = monotonic && frame.timestamp > previous;
        previous = frame.timestamp;
        frames++;
    }
    ULONGLONG elapsed = GetTickCount64() - started;
    check(status == PC_END_OF_STREAM && frames > 0 && monotonic, label,
          "decoded %d frames in %llu ms, final status=%" PRId32 " error=0x%08" PRIX32, frames,
          elapsed, status, error);

    status = pc_video_seek(video, 0, &error);
    if (status == PC_OK) {
        status = pc_video_next_frame(video, &frame, &error);
    }
    check(status == PC_OK && frame.pixels != NULL && frame.pixels[3] == 255, label,
          "seek to start status=%" PRId32 " timestamp=%" PRId64, status, frame.timestamp);
    pc_video_close(video);
    return true;
}

static int run_cycles(pc_video_context *context, const char *path, int cycles)
{
    int errors = 0;
    for (int i = 0; i < cycles; i++) {
        errors += open_and_read(context, path) ? 0 : 1;
    }
    return errors;
}

static int64_t growth(size_t before, size_t after)
{
    return (int64_t)after - (int64_t)before;
}

/*
 * Two batches tell a cache from a leak: a cache fills during the first batch and then stops
 * growing, but a leak grows at the same rate in both. Only the second batch has a memory limit.
 */
static void test_video_leaks(pc_video_context *context, const char *label, const char *path,
                             int iterations)
{
    int first = iterations / 2;
    int second = iterations - first;
    int errors = run_cycles(context, path, WARMUP_ITERATIONS);
    memory_usage start = measure_memory();
    errors += run_cycles(context, path, first);
    memory_usage middle = measure_memory();
    errors += run_cycles(context, path, second);
    memory_usage end = measure_memory();

    int64_t first_growth = growth(start.private_bytes, middle.private_bytes);
    int64_t second_growth = growth(middle.private_bytes, end.private_bytes);
    int64_t handle_growth = growth(start.handles, end.handles);
    printf("       %s batch 1: %d cycles, RSS %zu -> %zu KB (%+" PRId64
           "), private %zu -> %zu KB (%+" PRId64 ")\n",
           label, first, start.working_set / 1024, middle.working_set / 1024,
           growth(start.working_set, middle.working_set) / 1024, start.private_bytes / 1024,
           middle.private_bytes / 1024, first_growth / 1024);
    printf("       %s batch 2: %d cycles, RSS %zu -> %zu KB (%+" PRId64
           "), private %zu -> %zu KB (%+" PRId64 ")\n",
           label, second, middle.working_set / 1024, end.working_set / 1024,
           growth(middle.working_set, end.working_set) / 1024, middle.private_bytes / 1024,
           end.private_bytes / 1024, second_growth / 1024);

    check(errors == 0 && second_growth <= MAX_PRIVATE_GROWTH && handle_growth <= MAX_HANDLE_GROWTH,
          label,
          "errors=%d, private growth in batch 2 %+" PRId64 " KB (limit %d), handles %lu -> %lu",
          errors, second_growth / 1024, MAX_PRIVATE_GROWTH / 1024, start.handles, end.handles);
    if (second < MIN_PLATEAU_CYCLES) {
        skip(label, "plateau check needs --iterations %d or more", 2 * MIN_PLATEAU_CYCLES);
        return;
    }
    check(second_growth <= (int64_t)second * MAX_PRIVATE_GROWTH_PER_CYCLE, label,
          "plateau: private growth per cycle %+" PRId64 " KB in batch 1, %+" PRId64
          " KB in batch 2 (limit %d)",
          first_growth / first / 1024, second_growth / second / 1024,
          MAX_PRIVATE_GROWTH_PER_CYCLE / 1024);
}

static void test_video(const char *path, int iterations)
{
    static const char *const decode_labels[] = {"video.software", "video.hardware"};
    static const char *const leak_labels[] = {"video.software_leaks", "video.hardware_leaks"};
    if (path == NULL) {
        skip("video", "pass --mp4 <file> to test decoding");
        return;
    }
    for (int hardware = 0; hardware < 2; hardware++) {
        pc_video_context *context = NULL;
        uint32_t error = 0;
        pc_status status = pc_video_context_create(hardware == 1, &context, &error);
        if (!check(status == PC_OK, decode_labels[hardware],
                   "context status=%" PRId32 " error=0x%08" PRIX32, status, error)) {
            continue;
        }
        if (test_video_decode(context, hardware == 1, decode_labels[hardware], path)) {
            test_video_leaks(context, leak_labels[hardware], path, iterations);
        }
        check(pc_video_context_destroy(context) == PC_OK, decode_labels[hardware],
              "context destroyed with no open videos");
    }
}

/* ---- Entry point ---------------------------------------------------------------------- */

int wmain(int argc, wchar_t **argv)
{
    if (argc == 3 && wcscmp(argv[1], L"--child-echo") == 0) {
        return child_echo(argv[2]);
    }
    if (argc == 2 && wcscmp(argv[1], L"--child-sleep") == 0) {
        Sleep(60000);
        return 0;
    }
    if (argc == 2 && wcscmp(argv[1], L"--child-steal-focus") == 0) {
        return child_steal_focus();
    }

    char *url = NULL;
    char *mp4 = NULL;
    /* 200 cycles = two 100-cycle batches so batch 1 absorbs Windows's one-time ~25 MB SW MFT slab. */
    int iterations = 200;
    for (int i = 1; i < argc; i += 2) {
        if (i + 1 < argc && wcscmp(argv[i], L"--url") == 0) {
            pc_free(url);
            url = to_utf8(argv[i + 1]);
        } else if (i + 1 < argc && wcscmp(argv[i], L"--mp4") == 0) {
            pc_free(mp4);
            mp4 = to_utf8(argv[i + 1]);
        } else if (i + 1 < argc && wcscmp(argv[i], L"--iterations") == 0) {
            iterations = (int)wcstol(argv[i + 1], NULL, 10);
        } else {
            fprintf(stderr, "usage: smoke_shims [--url URL] [--mp4 FILE] [--iterations N]\n");
            return 2;
        }
    }
    if (iterations <= 0) {
        fprintf(stderr, "--iterations must be a positive number\n");
        return 2;
    }

    wchar_t self_wide[TEXT_CAPACITY];
    DWORD length = GetModuleFileNameW(NULL, self_wide, TEXT_CAPACITY);
    char *self = length > 0 && length < TEXT_CAPACITY ? to_utf8(self_wide) : NULL;
    if (self == NULL) {
        fprintf(stderr, "cannot find the path of this executable\n");
        return 2;
    }

    test_http(url != NULL ? url : "https://api.github.com/zen");
    pc_http_shutdown();
    test_http_private_addresses();
    pc_http_shutdown();
    test_dpapi();
    test_worker_echo(self);
    test_worker_kill_on_close(self);
    test_worker_focus(self);
    test_hardlink();
    test_uri_scheme(self);
    test_controllers();
    test_video(mp4, iterations);

    printf("\n%d passed, %d failed, %d skipped\n", passes, failures, skips);
    pc_free(self);
    pc_free(mp4);
    pc_free(url);
    return failures == 0 ? 0 : 1;
}
