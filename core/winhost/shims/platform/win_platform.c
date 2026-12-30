#include "win_platform.h"

#include "../pc_internal.h"

#include <string.h>
#include <wchar.h>

#include <winsock2.h>
#include <ws2tcpip.h>

#include <strsafe.h>
#include <wincrypt.h>
#include <winhttp.h>

#define HTTP_DEFAULT_TIMEOUT_MS 30000u
#define HTTP_DEFAULT_MAX_BYTES (16u * 1024u * 1024u)
#define HTTP_INITIAL_CAPACITY (16u * 1024u)
#define HTTP_READ_CHUNK (64u * 1024u)
#ifndef WINHTTP_OPTION_RESOLUTION_HOSTNAME
#define WINHTTP_OPTION_RESOLUTION_HOSTNAME 165 /* SDK 19041 predates 21H1. */
#endif

/* One hidden desktop per process: Windows can refuse to open one that another process made. */
#define WORKER_DESKTOP_NAME_SIZE 40
static void worker_desktop_name(wchar_t name[WORKER_DESKTOP_NAME_SIZE])
{
    StringCchPrintfW(name, WORKER_DESKTOP_NAME_SIZE, L"PlayCaddyWorkers-%lu", GetCurrentProcessId());
}

#define URI_SCHEME_MAX 64
#define URI_KEY_CAPACITY 160

/* ---- Memory, strings and paths -------------------------------------------------------- */

void *pc_internal_alloc(size_t size)
{
    return HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, size);
}

void pc_free(void *memory)
{
    if (memory == NULL) {
        return;
    }
    SIZE_T size = HeapSize(GetProcessHeap(), 0, memory);
    if (size != (SIZE_T)-1) {
        SecureZeroMemory(memory, size);
    }
    HeapFree(GetProcessHeap(), 0, memory);
}

static pc_status fail_with(uint32_t *os_error, DWORD error)
{
    pc_internal_set_error(os_error, error);
    switch (error) {
    case ERROR_FILE_NOT_FOUND:
    case ERROR_PATH_NOT_FOUND:
        return PC_ERR_NOT_FOUND;
    case ERROR_ALREADY_EXISTS:
    case ERROR_FILE_EXISTS:
        return PC_ERR_ALREADY_EXISTS;
    case ERROR_NOT_SAME_DEVICE:
        return PC_ERR_CROSS_VOLUME;
    case ERROR_INVALID_FUNCTION:
    case ERROR_NOT_SUPPORTED:
        return PC_ERR_UNSUPPORTED;
    case ERROR_BROKEN_PIPE:
    case ERROR_NO_DATA:
        return PC_ERR_CLOSED;
    case ERROR_NOT_ENOUGH_MEMORY:
    case ERROR_OUTOFMEMORY:
        return PC_ERR_OUT_OF_MEMORY;
    default:
        return PC_ERR_OS;
    }
}

pc_status pc_internal_utf8_to_wide(const char *utf8, wchar_t **out_wide)
{
    *out_wide = NULL;
    int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8, -1, NULL, 0);
    if (length <= 0) {
        return PC_ERR_INVALID_ARG;
    }
    wchar_t *wide = pc_internal_alloc((size_t)length * sizeof(*wide));
    if (wide == NULL) {
        return PC_ERR_OUT_OF_MEMORY;
    }
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8, -1, wide, length) <= 0) {
        pc_free(wide);
        return PC_ERR_INVALID_ARG;
    }
    *out_wide = wide;
    return PC_OK;
}

static pc_status wide_to_utf8(const wchar_t *wide, char **out_utf8, uint32_t *os_error)
{
    int length = WideCharToMultiByte(CP_UTF8, 0, wide, -1, NULL, 0, NULL, NULL);
    if (length <= 0) {
        return fail_with(os_error, GetLastError());
    }
    char *utf8 = pc_internal_alloc((size_t)length);
    if (utf8 == NULL) {
        return PC_ERR_OUT_OF_MEMORY;
    }
    if (WideCharToMultiByte(CP_UTF8, 0, wide, -1, utf8, length, NULL, NULL) <= 0) {
        DWORD error = GetLastError();
        pc_free(utf8);
        return fail_with(os_error, error);
    }
    *out_utf8 = utf8;
    return PC_OK;
}

/* Rewrites `full` into `path` with the \\?\ or \\?\UNC\ prefix. The buffers may overlap. */
static void copy_extended_path(wchar_t *path, const wchar_t *full, size_t length)
{
    bool is_unc = full[0] == L'\\' && full[1] == L'\\';
    bool has_prefix = is_unc && (full[2] == L'?' || full[2] == L'.') && full[3] == L'\\';

    if (has_prefix) {
        memmove(path, full, (length + 1) * sizeof(*path));
    } else if (is_unc) {
        memmove(path + 8, full + 2, (length - 1) * sizeof(*path));
        memcpy(path, L"\\\\?\\UNC\\", 8 * sizeof(*path));
    } else {
        memmove(path + 4, full, (length + 1) * sizeof(*path));
        memcpy(path, L"\\\\?\\", 4 * sizeof(*path));
    }
}

pc_status pc_internal_full_path(const char *utf8, bool extended, wchar_t **out_path,
                                uint32_t *os_error)
{
    *out_path = NULL;
    if (utf8 == NULL || utf8[0] == '\0') {
        return PC_ERR_INVALID_ARG;
    }
    wchar_t *input = NULL;
    pc_status status = pc_internal_utf8_to_wide(utf8, &input);
    if (status != PC_OK) {
        return status;
    }

    wchar_t *full = NULL;
    wchar_t *path = NULL;
    DWORD capacity = GetFullPathNameW(input, 0, NULL, NULL);
    if (capacity == 0) {
        status = fail_with(os_error, GetLastError());
        goto cleanup;
    }
    full = pc_internal_alloc((size_t)capacity * sizeof(*full));
    path = pc_internal_alloc(((size_t)capacity + 8) * sizeof(*path));
    if (full == NULL || path == NULL) {
        status = PC_ERR_OUT_OF_MEMORY;
        goto cleanup;
    }
    DWORD length = GetFullPathNameW(input, capacity, full, NULL);
    if (length == 0 || length >= capacity) {
        status = fail_with(os_error, length == 0 ? GetLastError() : ERROR_INSUFFICIENT_BUFFER);
        goto cleanup;
    }

    if (extended) {
        copy_extended_path(path, full, length);
    } else {
        memcpy(path, full, ((size_t)length + 1) * sizeof(*path));
    }
    *out_path = path;
    path = NULL;

cleanup:
    pc_free(path);
    pc_free(full);
    pc_free(input);
    return status;
}

/* ---- HTTPS ---------------------------------------------------------------------------- */

typedef struct http_call {
    HINTERNET session;
    HINTERNET connection;
    HINTERNET request;
    ULONGLONG deadline;
    bool public_only;
    wchar_t numeric[NI_MAXHOST];
    DWORD_PTR id;
    volatile LONG denied;
    struct http_call *next;
} http_call;

static pc_status http_fail(uint32_t *os_error)
{
    DWORD error = GetLastError();
    pc_internal_set_error(os_error, error);
    switch (error) {
    case ERROR_WINHTTP_TIMEOUT:
        return PC_ERR_TIMEOUT;
    case ERROR_WINHTTP_SECURE_FAILURE:
    case ERROR_WINHTTP_CLIENT_AUTH_CERT_NEEDED:
        return PC_ERR_TLS;
    case ERROR_WINHTTP_NAME_NOT_RESOLVED:
    case ERROR_WINHTTP_CANNOT_CONNECT:
    case ERROR_WINHTTP_CONNECTION_ERROR:
    case ERROR_WINHTTP_INVALID_SERVER_RESPONSE:
        return PC_ERR_NETWORK;
    case ERROR_WINHTTP_INVALID_URL:
    case ERROR_WINHTTP_UNRECOGNIZED_SCHEME:
        return PC_ERR_INVALID_ARG;
    default:
        return fail_with(os_error, error);
    }
}

/* Rejects line breaks so that a plugin cannot smuggle extra headers or requests. */
static bool http_header_is_valid(const char *header)
{
    return header != NULL && header[0] != ':' && strchr(header, ':') != NULL &&
           strpbrk(header, "\r\n") == NULL;
}

static bool http_method_is_valid(const char *method)
{
    if (method[0] == '\0') {
        return false;
    }
    for (const char *c = method; *c != '\0'; c++) {
        if (*c < 'A' || *c > 'Z') {
            return false;
        }
    }
    return true;
}

static bool http_options_are_valid(const pc_http_options *options)
{
    if (options->url == NULL || options->timeout_ms > INT32_MAX ||
        (options->user_agent && strpbrk(options->user_agent, "\r\n"))) {
        return false;
    }
    if (options->method != NULL && !http_method_is_valid(options->method)) {
        return false;
    }
    if (options->body == NULL && options->body_size > 0) {
        return false;
    }
    if (options->headers == NULL && options->header_count > 0) {
        return false;
    }
    for (size_t i = 0; i < options->header_count; i++) {
        if (!http_header_is_valid(options->headers[i])) {
            return false;
        }
    }
    return true;
}

/* Everything that a public HTTPS host cannot use, including multicast and reserved ranges. */
static bool ipv4_is_private(const uint8_t *a)
{
    return a[0] == 0 || a[0] == 10 || a[0] == 127 || a[0] >= 224 ||
           (a[0] == 100 && (a[1] & 0xC0) == 64) || /* 100.64.0.0/10, carrier-grade NAT */
           (a[0] == 169 && a[1] == 254) ||         /* 169.254.0.0/16, link-local */
           (a[0] == 172 && (a[1] & 0xF0) == 16) || /* 172.16.0.0/12 */
           (a[0] == 192 && (a[1] == 168 || (a[1] == 0 && (a[2] == 0 || a[2] == 2)) ||
                            (a[1] == 88 && a[2] == 99))) ||
           (a[0] == 198 && (a[1] == 18 || a[1] == 19 || (a[1] == 51 && a[2] == 100))) ||
           (a[0] == 203 && a[1] == 0 && a[2] == 113);
}

static bool ipv6_is_private(const uint8_t *a)
{
    /* Prefixes that carry an IPv4 address in their last four bytes. */
    static const uint8_t compatible[12] = {0}; /* ::/96, which includes :: and ::1 */
    static const uint8_t mapped[12] = {[10] = 0xFF, [11] = 0xFF};
    static const uint8_t nat64[12] = {[1] = 0x64, [2] = 0xFF, [3] = 0x9B};
    if (memcmp(a, compatible, 12) == 0 || memcmp(a, mapped, 12) == 0 ||
        memcmp(a, nat64, 12) == 0) {
        return ipv4_is_private(a + 12);
    }
    if (a[0] == 0x20 && a[1] == 0x02) { /* 2002::/16 (6to4) carries it after the prefix. */
        return ipv4_is_private(a + 2);
    }
    return (a[0] & 0xE0) != 0x20 || /* outside global unicast 2000::/3 */
           (a[0] == 0x20 && a[1] == 1 && (a[2] < 2 || (a[2] == 13 && a[3] == 184))) ||
           (a[0] == 0x3f && a[1] == 0xff && (a[2] & 0xf0) == 0); /* 3fff::/20 documentation */
}

static bool address_is_private(const struct sockaddr *address)
{
    if (address->sa_family == AF_INET) {
        const struct sockaddr_in *ipv4 = (const void *)address;
        return ipv4_is_private((const uint8_t *)&ipv4->sin_addr);
    }
    if (address->sa_family == AF_INET6) {
        const struct sockaddr_in6 *ipv6 = (const void *)address;
        return ipv6_is_private((const uint8_t *)&ipv6->sin6_addr);
    }
    return true;
}

static SRWLOCK http_lock = SRWLOCK_INIT;
static INIT_ONCE http_once = INIT_ONCE_STATIC_INIT;
static HINTERNET http_session;
static http_call *http_active;
static DWORD_PTR http_serial;

static BOOL CALLBACK http_init(PINIT_ONCE once, PVOID param, PVOID *context)
{
    (void)once;
    (void)param;
    (void)context;
    HINTERNET session = WinHttpOpen(NULL, WINHTTP_ACCESS_TYPE_NO_PROXY,
                                   WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!session) {
        return FALSE;
    }
    DWORD compression = WINHTTP_DECOMPRESSION_FLAG_ALL;
    DWORD protocols = WINHTTP_PROTOCOL_FLAG_HTTP2;
    if (!WinHttpSetOption(session, WINHTTP_OPTION_DECOMPRESSION, &compression, sizeof(compression)) ||
        !WinHttpSetOption(session, WINHTTP_OPTION_ENABLE_HTTP_PROTOCOL, &protocols, sizeof(protocols))) {
        DWORD error = GetLastError();
        WinHttpCloseHandle(session);
        SetLastError(error);
        return FALSE;
    }
    http_session = session;
    return TRUE;
}

/* Membership is the session reference. Callback context is a serial, never a stack pointer:
 * unregistering alone doesn't synchronize with a callback that was already dispatched. */
static pc_status http_open_session(http_call *call, const pc_http_options *options,
                                   uint32_t *os_error)
{
    call->public_only = !options->allow_private_addresses;
    call->deadline = GetTickCount64() + (options->timeout_ms ? options->timeout_ms : HTTP_DEFAULT_TIMEOUT_MS);
    AcquireSRWLockExclusive(&http_lock);
    if (!InitOnceExecuteOnce(&http_once, http_init, NULL, NULL)) {
        pc_status status = http_fail(os_error);
        ReleaseSRWLockExclusive(&http_lock);
        return status;
    }
    call->session = http_session;
    call->id = ++http_serial;
    call->next = http_active;
    http_active = call;
    ReleaseSRWLockExclusive(&http_lock);
    return PC_OK;
}

void pc_http_shutdown(void)
{
    HINTERNET idle = NULL;
    AcquireSRWLockExclusive(&http_lock);
    if (!http_active && http_session) {
        idle = http_session;
        http_session = NULL;
        InitOnceInitialize(&http_once);
    }
    ReleaseSRWLockExclusive(&http_lock);
    if (idle) {
        WinHttpCloseHandle(idle);
    }
}

static pc_status http_remaining(http_call *call, uint32_t *os_error)
{
    ULONGLONG now = GetTickCount64();
    if (InterlockedCompareExchange(&call->denied, 0, 0)) {
        return PC_ERR_DENIED;
    }
    if (now >= call->deadline) {
        return PC_ERR_TIMEOUT;
    }
    int ms = (int)(call->deadline - now);
    return WinHttpSetTimeouts(call->request, ms, ms, ms, ms) ? PC_OK : http_fail(os_error);
}

/* Check the entire answer, then pin one address without changing SNI, Host or certificate checks. */
static pc_status http_check_host_is_public(http_call *call, const wchar_t *host, uint32_t *os_error)
{
    wchar_t name[NI_MAXHOST];
    size_t length = wcslen(host);
    if (length >= 2 && host[0] == L'[' && host[length - 1] == L']') {
        host++;
        length -= 2;
    }
    if (!length || length >= NI_MAXHOST) {
        return PC_ERR_INVALID_ARG;
    }
    memcpy(name, host, length * sizeof(*name));
    name[length] = L'\0';

    /* Literal IP addresses need no DNS lookup at all. */
    uint8_t literal[16];
    if (InetPtonW(AF_INET, name, literal) == 1) {
        if (ipv4_is_private(literal)) {
            return PC_ERR_DENIED;
        }
        return SUCCEEDED(StringCchCopyW(call->numeric, ARRAYSIZE(call->numeric), name))
                   ? PC_OK
                   : PC_ERR_INVALID_ARG;
    }
    if (InetPtonW(AF_INET6, name, literal) == 1) {
        if (ipv6_is_private(literal)) {
            return PC_ERR_DENIED;
        }
        return SUCCEEDED(StringCchCopyW(call->numeric, ARRAYSIZE(call->numeric), name))
                   ? PC_OK
                   : PC_ERR_INVALID_ARG;
    }
    /* Localhost names are always private even if NS_DNS would skip the hosts file. */
    if (_wcsicmp(name, L"localhost") == 0 ||
        (length > 10 && _wcsicmp(name + length - 10, L".localhost") == 0)) {
        return PC_ERR_DENIED;
    }

    WSADATA winsock;
    int error = WSAStartup(MAKEWORD(2, 2), &winsock);
    if (error) {
        return fail_with(os_error, (DWORD)error);
    }
    pc_status status = PC_ERR_TIMEOUT;
    ULONGLONG now = GetTickCount64();
    if (now < call->deadline) {
        ULONGLONG left_ms = call->deadline - now;
        if (left_ms > 300000) {
            left_ms = 300000;
        }
        LONG left = (LONG)left_ms;
        struct timeval timeout = {left / 1000, (left % 1000) * 1000};
        ADDRINFOEXW hints = {0};
        hints.ai_family = AF_UNSPEC;
        hints.ai_socktype = SOCK_STREAM;
        ADDRINFOEXW *addresses = NULL;
        HANDLE done = CreateEventW(NULL, TRUE, FALSE, NULL);
        if (!done) {
            status = fail_with(os_error, GetLastError());
        } else {
            OVERLAPPED overlapped = {0};
            overlapped.hEvent = done;
            HANDLE cancel = NULL;
            error = GetAddrInfoExW(name, NULL, NS_DNS, NULL, &hints, &addresses, &timeout,
                                   &overlapped, NULL, &cancel);
            if (error == WSA_IO_PENDING) {
                DWORD waited = WaitForSingleObject(done, (DWORD)left_ms);
                if (waited == WAIT_OBJECT_0) {
                    error = GetAddrInfoExOverlappedResult(&overlapped);
                } else {
                    if (cancel) {
                        GetAddrInfoExCancel(&cancel);
                    }
                    /* Wait until Winsock releases overlapped/addresses before unwinding stack. */
                    WaitForSingleObject(done, INFINITE);
                    error = WSAETIMEDOUT;
                }
            }
            CloseHandle(done);
            if (error || !addresses) {
                pc_internal_set_error(os_error, (DWORD)error);
                status = error == WSAETIMEDOUT ? PC_ERR_TIMEOUT : PC_ERR_NETWORK;
            } else {
                status = PC_OK;
                const ADDRINFOEXW *picked = NULL;
                for (const ADDRINFOEXW *a = addresses; a; a = a->ai_next) {
                    if (!a->ai_addr || address_is_private(a->ai_addr)) {
                        status = PC_ERR_DENIED;
                        break;
                    }
                    /* Prefer IPv4 when both exist so broken IPv6 routes do not stall connects. */
                    if (!picked || (picked->ai_addr->sa_family != AF_INET &&
                                    a->ai_addr->sa_family == AF_INET)) {
                        picked = a;
                    }
                }
                if (status == PC_OK &&
                    (!picked || GetNameInfoW(picked->ai_addr, (socklen_t)picked->ai_addrlen,
                                             call->numeric, NI_MAXHOST, NULL, 0, NI_NUMERICHOST))) {
                    status = PC_ERR_NETWORK;
                }
            }
            if (addresses) {
                FreeAddrInfoExW(addresses);
            }
        }
    }
    WSACleanup();
    return status == PC_OK && GetTickCount64() >= call->deadline ? PC_ERR_TIMEOUT : status;
}

static void CALLBACK http_connected(HINTERNET request, DWORD_PTR id, DWORD event, void *info, DWORD size)
{
    (void)request;
    (void)size; /* WinHTTP reports WCHAR count including NUL, not bytes. */
    if (event != WINHTTP_CALLBACK_STATUS_CONNECTED_TO_SERVER || !id) {
        return;
    }
    wchar_t ip[NI_MAXHOST] = {0};
    uint8_t bytes[16];
    if (info && SUCCEEDED(StringCchCopyW(ip, ARRAYSIZE(ip), (const wchar_t *)info))) {
        if ((InetPtonW(AF_INET, ip, bytes) == 1 && !ipv4_is_private(bytes)) ||
            (InetPtonW(AF_INET6, ip, bytes) == 1 && !ipv6_is_private(bytes))) {
            return;
        }
    }
    AcquireSRWLockShared(&http_lock);
    for (http_call *c = http_active; c; c = c->next) {
        if (c->id == id) {
            InterlockedExchange(&c->denied, 1);
            break;
        }
    }
    ReleaseSRWLockShared(&http_lock);
}

static pc_status http_connect(http_call *call, const pc_http_options *options, uint32_t *os_error)
{
    wchar_t *url = NULL;
    wchar_t *method = NULL;
    wchar_t *host = NULL;
    pc_status status = pc_internal_utf8_to_wide(options->url, &url);
    if (status != PC_OK) {
        goto cleanup;
    }
    status = pc_internal_utf8_to_wide(options->method != NULL ? options->method : "GET", &method);
    if (status != PC_OK) {
        goto cleanup;
    }
    wchar_t *fragment = wcschr(url, L'#');
    if (fragment != NULL) {
        *fragment = L'\0';
    }

    URL_COMPONENTS parts = {0};
    parts.dwStructSize = sizeof(parts);
    parts.dwSchemeLength = (DWORD)-1;
    parts.dwHostNameLength = (DWORD)-1;
    parts.dwUrlPathLength = (DWORD)-1;
    if (!WinHttpCrackUrl(url, 0, 0, &parts)) {
        status = http_fail(os_error);
        goto cleanup;
    }
    if (parts.nScheme != INTERNET_SCHEME_HTTPS || parts.dwHostNameLength == 0) {
        status = PC_ERR_INVALID_ARG;
        goto cleanup;
    }

    host = pc_internal_alloc(((size_t)parts.dwHostNameLength + 1) * sizeof(*host));
    if (host == NULL) {
        status = PC_ERR_OUT_OF_MEMORY;
        goto cleanup;
    }
    memcpy(host, parts.lpszHostName, (size_t)parts.dwHostNameLength * sizeof(*host));
    if (!options->allow_private_addresses) {
        status = http_check_host_is_public(call, host, os_error);
        if (status != PC_OK) {
            goto cleanup;
        }
    }

    call->connection = WinHttpConnect(call->session, host, parts.nPort, 0);
    if (call->connection == NULL) {
        status = http_fail(os_error);
        goto cleanup;
    }
    /* lpszUrlPath points into `url` and runs to its end, so it includes the query. */
    call->request = WinHttpOpenRequest(call->connection, method, parts.lpszUrlPath, NULL,
                                       WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES,
                                       WINHTTP_FLAG_SECURE);
    if (call->request == NULL) {
        status = http_fail(os_error);
        goto cleanup;
    }

    /* A status callback is a notification, NOT a veto. The shared session uses NO_PROXY and
     * we pin the validated public address before sending so WinHTTP does not re-resolve DNS. */
    if (!options->allow_private_addresses) {
        DWORD bytes = (DWORD)((wcslen(call->numeric) + 1) * sizeof(wchar_t));
        if (!WinHttpSetOption(call->request, WINHTTP_OPTION_RESOLUTION_HOSTNAME, call->numeric, bytes) ||
            WinHttpSetStatusCallback(call->request, http_connected, WINHTTP_CALLBACK_STATUS_CONNECTED_TO_SERVER,
                                     0) == WINHTTP_INVALID_STATUS_CALLBACK) {
            status = http_fail(os_error);
            goto cleanup;
        }
    }
    /* WinHTTP would resend custom headers, including Authorization, to any redirect target. */
    /* Cookies too: the only ones that leave are those in the caller's own header. */
    DWORD disabled = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES;
    if (options->allow_private_addresses) {
        /* An opt-in local request must not populate the public connection pool. */
        disabled |= WINHTTP_DISABLE_KEEP_ALIVE;
    }
    if (!WinHttpSetOption(call->request, WINHTTP_OPTION_DISABLE_FEATURE, &disabled,
                          sizeof(disabled))) {
        status = http_fail(os_error);
    }

cleanup:
    pc_free(host);
    pc_free(method);
    pc_free(url);
    return status;
}

static pc_status http_send(http_call *call, const pc_http_options *options, uint32_t *os_error)
{
    bool has_range = false;
    bool has_accept_encoding = false;
    for (size_t i = 0; i < options->header_count; i++) {
        if (_strnicmp(options->headers[i], "Range:", 6) == 0) {
            has_range = true;
        } else if (_strnicmp(options->headers[i], "Accept-Encoding:", 16) == 0) {
            has_accept_encoding = true;
        }
        wchar_t *header = NULL;
        pc_status status = pc_internal_utf8_to_wide(options->headers[i], &header);
        if (status != PC_OK) {
            return status;
        }
        if (!WinHttpAddRequestHeaders(call->request, header, (DWORD)-1,
                                      WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE)) {
            status = http_fail(os_error);
        }
        pc_free(header); /* Wipes any Authorization value. */
        if (status != PC_OK) {
            return status;
        }
    }
    if (has_range && !has_accept_encoding) {
        DWORD none = 0;
        (void)WinHttpSetOption(call->request, WINHTTP_OPTION_DECOMPRESSION, &none, sizeof(none));
        if (!WinHttpAddRequestHeaders(call->request, L"Accept-Encoding: identity", (DWORD)-1,
                                      WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE)) {
            return http_fail(os_error);
        }
    }

    wchar_t *agent = NULL;
    pc_status status = pc_internal_utf8_to_wide(options->user_agent ? options->user_agent : "PlayCaddy", &agent);
    if (status != PC_OK) {
        return status;
    }
    wchar_t line[280];
    HRESULT formatted = StringCchPrintfW(line, ARRAYSIZE(line), L"User-Agent: %ls", agent);
    pc_free(agent);
    if (FAILED(formatted)) {
        return PC_ERR_INVALID_ARG;
    }
    if (!WinHttpAddRequestHeaders(call->request, line, (DWORD)-1,
                                  WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE)) {
        return http_fail(os_error);
    }
    status = http_remaining(call, os_error);
    if (status != PC_OK) {
        return status;
    }
    /* WinHTTP takes a non-const pointer but only reads the body. */
    if (!WinHttpSendRequest(call->request, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                            (void *)(uintptr_t)options->body, options->body_size,
                            options->body_size, call->id)) {
        return http_fail(os_error);
    }
    status = http_remaining(call, os_error);
    if (status != PC_OK) {
        return status;
    }
    if (!WinHttpReceiveResponse(call->request, NULL)) {
        return http_fail(os_error);
    }
    return PC_OK;
}

static pc_status http_read_head(http_call *call, pc_http_response *response, uint32_t *os_error)
{
    DWORD status_code = 0;
    DWORD size = sizeof(status_code);
    if (!WinHttpQueryHeaders(call->request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                             WINHTTP_HEADER_NAME_BY_INDEX, &status_code, &size,
                             WINHTTP_NO_HEADER_INDEX)) {
        return http_fail(os_error);
    }
    if (status_code < 100 || status_code > 599) {
        return PC_ERR_NETWORK;
    }
    response->status_code = status_code;
    DWORD protocol = 0;
    size = sizeof(protocol);
    if (WinHttpQueryOption(call->request, WINHTTP_OPTION_HTTP_PROTOCOL_USED, &protocol, &size)) {
        if (protocol & WINHTTP_PROTOCOL_FLAG_HTTP2) {
            response->http_protocol = 2;
        } else if (protocol == 0) {
            response->http_protocol = 1;
        }
    }

    WINHTTP_CONNECTION_INFO connection = {0};
    connection.cbSize = sizeof(connection);
    size = sizeof(connection);
    if (WinHttpQueryOption(call->request, WINHTTP_OPTION_CONNECTION_INFO, &connection, &size)) {
        /* Reused connections need not trigger another CONNECTED notification. */
        if (call->public_only && address_is_private((const struct sockaddr *)&connection.RemoteAddress)) {
            return PC_ERR_DENIED;
        }
        const SOCKADDR_STORAGE *local = &connection.LocalAddress;
        if (local->ss_family == AF_INET) {
            response->local_port = ntohs(((const struct sockaddr_in *)local)->sin_port);
        } else if (local->ss_family == AF_INET6) {
            response->local_port = ntohs(((const struct sockaddr_in6 *)local)->sin6_port);
        }
    }
    size = 0;
    if (!WinHttpQueryHeaders(call->request, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                             WINHTTP_HEADER_NAME_BY_INDEX, WINHTTP_NO_OUTPUT_BUFFER, &size,
                             WINHTTP_NO_HEADER_INDEX) &&
        GetLastError() != ERROR_INSUFFICIENT_BUFFER) {
        return http_fail(os_error);
    }
    if (size > 64u * 1024u) {
        return PC_ERR_TOO_LARGE;
    }
    wchar_t *raw = pc_internal_alloc((size_t)size + sizeof(*raw));
    if (raw == NULL) {
        return PC_ERR_OUT_OF_MEMORY;
    }
    pc_status status = PC_OK;
    if (WinHttpQueryHeaders(call->request, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                            WINHTTP_HEADER_NAME_BY_INDEX, raw, &size, WINHTTP_NO_HEADER_INDEX)) {
        status = wide_to_utf8(raw, &response->headers, os_error);
    } else {
        status = http_fail(os_error);
    }
    pc_free(raw);
    return status;
}

static pc_status http_read_body(http_call *call, uint32_t limit, pc_http_response *response,
                                HANDLE file, uint32_t *os_error)
{
    size_t maximum = (size_t)limit + 1;
    size_t capacity = maximum < HTTP_INITIAL_CAPACITY ? maximum : HTTP_INITIAL_CAPACITY;
    uint8_t chunk[HTTP_READ_CHUNK];
    if (file == INVALID_HANDLE_VALUE) {
        response->body = pc_internal_alloc(capacity);
        if (!response->body) {
            return PC_ERR_OUT_OF_MEMORY;
        }
    }
    for (;;) {
        pc_status status = http_remaining(call, os_error);
        if (status != PC_OK) {
            return status;
        }
        /* Probe one extra byte at the limit: exact-size EOF is success, not truncation. */
        size_t left = maximum - response->body_size;
        DWORD wanted = left > sizeof(chunk) ? sizeof(chunk) : (DWORD)left;
        DWORD received = 0;
        if (!WinHttpReadData(call->request, chunk, wanted, &received)) {
            return http_fail(os_error);
        }
        if (GetTickCount64() >= call->deadline) {
            return PC_ERR_TIMEOUT;
        }
        if (!received) {
            return PC_OK;
        }
        if (received >= left) {
            return PC_ERR_TOO_LARGE;
        }
        if (file != INVALID_HANDLE_VALUE) {
            DWORD written = 0;
            if (!WriteFile(file, chunk, received, &written, NULL) || written != received) {
                return fail_with(os_error, GetLastError());
            }
        } else {
            size_t needed = response->body_size + received + 1;
            if (needed > capacity) {
                while (needed > capacity) {
                    capacity = capacity * 2 < maximum ? capacity * 2 : maximum;
                }
                uint8_t *grown = HeapReAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, response->body, capacity);
                if (!grown) {
                    return PC_ERR_OUT_OF_MEMORY;
                }
                response->body = grown;
            }
            memcpy(response->body + response->body_size, chunk, received);
            response->body[needed - 1] = 0;
        }
        response->body_size += received;
    }
}

static void http_close(http_call *call)
{
    if (call->request != NULL) {
        WinHttpSetStatusCallback(call->request, NULL, 0, 0);
        WinHttpCloseHandle(call->request);
    }
    if (call->connection != NULL) {
        WinHttpCloseHandle(call->connection);
    }
    if (call->session != NULL) {
        AcquireSRWLockExclusive(&http_lock);
        http_call **slot = &http_active;
        while (*slot != call) {
            slot = &(*slot)->next;
        }
        *slot = call->next;
        ReleaseSRWLockExclusive(&http_lock);
    }
}

pc_status pc_http_request(const pc_http_options *options, pc_http_response *response,
                          uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (response == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *response = (pc_http_response){0};
    if (options == NULL || !http_options_are_valid(options)) {
        return PC_ERR_INVALID_ARG;
    }

    uint32_t limit =
        options->max_response_bytes != 0 ? options->max_response_bytes : HTTP_DEFAULT_MAX_BYTES;
    http_call call = {0};
    pc_status status = http_open_session(&call, options, os_error);
    if (status == PC_OK) {
        status = http_connect(&call, options, os_error);
    }
    if (status == PC_OK) {
        status = http_send(&call, options, os_error);
    }
    if (status == PC_OK) {
        status = http_read_head(&call, response, os_error);
    }
    wchar_t *path = NULL;
    HANDLE file = INVALID_HANDLE_VALUE;
    FILE_DISPOSITION_INFO disposition = {TRUE};
    if (status == PC_OK && options->output_file_path) {
        status = pc_internal_full_path(options->output_file_path, true, &path, os_error);
        if (status == PC_OK) {
            file = CreateFileW(path, GENERIC_WRITE | DELETE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
            /* Even process exit during a synchronous read must discard the partial file. */
            if (file == INVALID_HANDLE_VALUE ||
                !SetFileInformationByHandle(file, FileDispositionInfo, &disposition, sizeof(disposition))) {
                status = fail_with(os_error, GetLastError());
            }
        }
    }
    if (status == PC_OK) {
        status = http_read_body(&call, limit, response, file, os_error);
    }
    http_close(&call);
    if (call.denied) {
        status = PC_ERR_DENIED;
    } else if (call.deadline && GetTickCount64() >= call.deadline) {
        status = PC_ERR_TIMEOUT;
    }
    if (file != INVALID_HANDLE_VALUE) {
        disposition.DeleteFile = FALSE;
        if (status == PC_OK && !SetFileInformationByHandle(file, FileDispositionInfo, &disposition, sizeof(disposition))) {
            status = fail_with(os_error, GetLastError());
        }
        if (!CloseHandle(file) && status == PC_OK) {
            status = fail_with(os_error, GetLastError());
        }
        if (status != PC_OK) {
            DeleteFileW(path);
        }
    }
    pc_free(path);
    if (status != PC_OK) {
        pc_http_response_free(response);
    }
    return status;
}

void pc_http_response_free(pc_http_response *response)
{
    if (response == NULL) {
        return;
    }
    pc_free(response->headers);
    pc_free(response->body);
    *response = (pc_http_response){0};
}

/* ---- DPAPI ---------------------------------------------------------------------------- */

static pc_status dpapi_transform(bool protect, const uint8_t *input, uint32_t input_size,
                                 const uint8_t *entropy, uint32_t entropy_size, uint8_t **output,
                                 uint32_t *output_size, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (output == NULL || output_size == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *output = NULL;
    *output_size = 0;
    if (input == NULL || input_size == 0 || (entropy == NULL && entropy_size > 0)) {
        return PC_ERR_INVALID_ARG;
    }

    /* DATA_BLOB is non-const, but both calls only read their inputs. */
    DATA_BLOB source = {input_size, (BYTE *)(uintptr_t)input};
    DATA_BLOB salt = {entropy_size, (BYTE *)(uintptr_t)entropy};
    DATA_BLOB *salt_or_null = entropy_size > 0 ? &salt : NULL;
    DATA_BLOB result = {0, NULL};
    BOOL ok;
    if (protect) {
        ok = CryptProtectData(&source, NULL, salt_or_null, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN,
                              &result);
    } else {
        ok = CryptUnprotectData(&source, NULL, salt_or_null, NULL, NULL, CRYPTPROTECT_UI_FORBIDDEN,
                                &result);
    }
    if (!ok) {
        return fail_with(os_error, GetLastError());
    }

    pc_status status = PC_OK;
    uint8_t *copy = pc_internal_alloc(result.cbData);
    if (copy != NULL) {
        memcpy(copy, result.pbData, result.cbData);
        *output = copy;
        *output_size = result.cbData;
    } else {
        status = PC_ERR_OUT_OF_MEMORY;
    }
    SecureZeroMemory(result.pbData, result.cbData);
    LocalFree(result.pbData);
    return status;
}

pc_status pc_dpapi_protect(const uint8_t *plain, uint32_t plain_size, const uint8_t *entropy,
                           uint32_t entropy_size, uint8_t **output, uint32_t *output_size,
                           uint32_t *os_error)
{
    return dpapi_transform(true, plain, plain_size, entropy, entropy_size, output, output_size,
                           os_error);
}

pc_status pc_dpapi_unprotect(const uint8_t *sealed, uint32_t sealed_size, const uint8_t *entropy,
                             uint32_t entropy_size, uint8_t **output, uint32_t *output_size,
                             uint32_t *os_error)
{
    return dpapi_transform(false, sealed, sealed_size, entropy, entropy_size, output, output_size,
                           os_error);
}

/* ---- Contained worker processes ------------------------------------------------------- */

struct pc_worker {
    HANDLE job;
    HANDLE process;
    HANDLE stdin_write;
    HANDLE stdout_read;
    HANDLE stderr_read;
};

typedef struct child_handles {
    HANDLE stdin_read;
    HANDLE stdout_write;
    HANDLE stderr_write;
} child_handles;

typedef struct wide_builder {
    wchar_t *text;
    size_t length;
    size_t capacity;
} wide_builder;

static void close_handle(HANDLE *handle)
{
    if (*handle != NULL) {
        CloseHandle(*handle);
        *handle = NULL;
    }
}

/*
 * Appends one argument quoted for CommandLineToArgvW and the MSVC runtime: backslashes are
 * doubled only in front of a quote. The capacity is computed by build_command_line().
 */
static void append_argument(wide_builder *command, const wchar_t *argument)
{
    if (command->length > 0) {
        command->text[command->length++] = L' ';
    }
    command->text[command->length++] = L'"';
    size_t backslashes = 0;
    for (const wchar_t *c = argument; *c != L'\0'; c++) {
        if (*c == L'"') {
            for (size_t i = 0; i < backslashes + 1; i++) {
                command->text[command->length++] = L'\\';
            }
        }
        backslashes = *c == L'\\' ? backslashes + 1 : 0;
        command->text[command->length++] = *c;
    }
    for (size_t i = 0; i < backslashes; i++) {
        command->text[command->length++] = L'\\';
    }
    command->text[command->length++] = L'"';
}

static bool reserve_argument(wide_builder *command, const wchar_t *argument)
{
    /* Worst case: every character escaped, plus two quotes, a separator and the NUL. */
    size_t needed = command->length + wcslen(argument) * 2 + 4;
    if (needed <= command->capacity) {
        return true;
    }
    size_t capacity = needed * 2;
    wchar_t *grown = pc_internal_alloc(capacity * sizeof(*grown));
    if (grown == NULL) {
        return false;
    }
    if (command->text != NULL) {
        memcpy(grown, command->text, command->length * sizeof(*grown));
        pc_free(command->text);
    }
    command->text = grown;
    command->capacity = capacity;
    return true;
}

static pc_status build_command_line(const wchar_t *exe, const pc_worker_options *options,
                                    wide_builder *command)
{
    if (!reserve_argument(command, exe)) {
        return PC_ERR_OUT_OF_MEMORY;
    }
    append_argument(command, exe);
    for (size_t i = 0; i < options->argument_count; i++) {
        if (options->arguments[i] == NULL) {
            return PC_ERR_INVALID_ARG;
        }
        wchar_t *argument = NULL;
        pc_status status = pc_internal_utf8_to_wide(options->arguments[i], &argument);
        if (status != PC_OK) {
            return status;
        }
        bool reserved = reserve_argument(command, argument);
        if (reserved) {
            append_argument(command, argument);
        }
        pc_free(argument);
        if (!reserved) {
            return PC_ERR_OUT_OF_MEMORY;
        }
    }
    command->text[command->length] = L'\0';
    return PC_OK;
}

/* cmd.exe re-parses batch arguments, so no quoting can make them safe. */
static bool is_batch_file(const wchar_t *path)
{
    const wchar_t *extension = wcsrchr(path, L'.');
    return extension != NULL &&
           (_wcsicmp(extension, L".bat") == 0 || _wcsicmp(extension, L".cmd") == 0);
}

/* Only the child's end is inheritable; otherwise the child would hold its own pipe open. */
/* Room for a typical message, so neither side has to wait for the other every 4 KB. */
#define WORKER_PIPE_BYTES 262144

static bool create_pipe(HANDLE *read_end, HANDLE *write_end, bool child_reads)
{
    SECURITY_ATTRIBUTES inheritable = {sizeof(inheritable), NULL, TRUE};
    if (!CreatePipe(read_end, write_end, &inheritable, WORKER_PIPE_BYTES)) {
        return false;
    }
    HANDLE parent_end = child_reads ? *write_end : *read_end;
    return SetHandleInformation(parent_end, HANDLE_FLAG_INHERIT, 0) != 0;
}

static HANDLE create_job(uint64_t memory_limit, bool ui_limits)
{
    HANDLE job = CreateJobObjectW(NULL, NULL);
    if (job == NULL) {
        return NULL;
    }
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {0};
    /* DIE_ON_UNHANDLED_EXCEPTION suppresses the Windows crash dialog. */
    limits.BasicLimitInformation.LimitFlags =
        JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
    if (memory_limit > 0) {
        limits.BasicLimitInformation.LimitFlags |= JOB_OBJECT_LIMIT_JOB_MEMORY;
        limits.JobMemoryLimit = (SIZE_T)memory_limit;
    }
    BOOL ok = SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits,
                                      sizeof(limits));
    if (ok && ui_limits) {
        JOBOBJECT_BASIC_UI_RESTRICTIONS ui = {0};
        ui.UIRestrictionsClass = JOB_OBJECT_UILIMIT_DESKTOP | JOB_OBJECT_UILIMIT_HANDLES;
        ok = SetInformationJobObject(job, JobObjectBasicUIRestrictions, &ui, sizeof(ui));
    }
    if (!ok) {
        DWORD error = GetLastError();
        CloseHandle(job);
        SetLastError(error);
        return NULL;
    }
    return job;
}

/* Creates the suspended child, letting it inherit exactly its three pipe ends. */
static pc_status launch_suspended(const wchar_t *exe, wchar_t *command_line, const wchar_t *cwd,
                                  const child_handles *child, bool hidden_desktop,
                                  PROCESS_INFORMATION *process, uint32_t *os_error)
{
    HANDLE inherited[] = {child->stdin_read, child->stdout_write, child->stderr_write};
    wchar_t desktop_name[WORKER_DESKTOP_NAME_SIZE];
    worker_desktop_name(desktop_name);

    SIZE_T size = 0;
    InitializeProcThreadAttributeList(NULL, 1, 0, &size); /* Always fails; reports the size. */
    LPPROC_THREAD_ATTRIBUTE_LIST attributes = pc_internal_alloc(size);
    if (attributes == NULL) {
        return PC_ERR_OUT_OF_MEMORY;
    }
    if (!InitializeProcThreadAttributeList(attributes, 1, 0, &size)) {
        DWORD error = GetLastError();
        pc_free(attributes);
        return fail_with(os_error, error);
    }

    STARTUPINFOEXW startup = {0};
    startup.StartupInfo.cb = sizeof(startup);
    startup.StartupInfo.dwFlags =
        STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW | STARTF_FORCEOFFFEEDBACK;
    startup.StartupInfo.wShowWindow = SW_HIDE;
    startup.StartupInfo.hStdInput = child->stdin_read;
    startup.StartupInfo.hStdOutput = child->stdout_write;
    startup.StartupInfo.hStdError = child->stderr_write;
    startup.StartupInfo.lpDesktop = hidden_desktop ? desktop_name : NULL;
    startup.lpAttributeList = attributes;

    pc_status status = PC_OK;
    if (!UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, inherited,
                                   sizeof(inherited), NULL, NULL) ||
        !CreateProcessW(exe, command_line, NULL, NULL, TRUE,
                        CREATE_NO_WINDOW | CREATE_SUSPENDED | EXTENDED_STARTUPINFO_PRESENT, NULL,
                        cwd, &startup.StartupInfo, process)) {
        status = fail_with(os_error, GetLastError());
    }
    DeleteProcThreadAttributeList(attributes);
    pc_free(attributes);
    return status;
}

/*
 * Assigns the suspended child to a job. Windows refuses a job with UI limits when the child
 * already inherited a job from us; unless require_ui_limits is set, retry without UI limits
 * and report ui_limits_applied = false.
 */
static pc_status contain_process(pc_worker *worker, uint64_t memory_limit, bool require_ui_limits,
                                 bool *ui_limits_applied, uint32_t *os_error)
{
    DWORD error = ERROR_SUCCESS;
    for (int attempt = 0; attempt < 2; attempt++) {
        bool ui_limits = attempt == 0;
        worker->job = create_job(memory_limit, ui_limits);
        if (worker->job == NULL) {
            return fail_with(os_error, GetLastError());
        }
        if (AssignProcessToJobObject(worker->job, worker->process)) {
            *ui_limits_applied = ui_limits;
            return PC_OK;
        }
        error = GetLastError();
        close_handle(&worker->job);
        if (require_ui_limits || error != ERROR_ACCESS_DENIED) {
            break;
        }
    }
    return fail_with(os_error, error);
}

/*
 * The hidden desktop, made for the first worker and kept until the process ends. Windows can refuse
 * to open it a second time by name (it does under sshd), so every worker shares this one handle.
 */
static bool ensure_worker_desktop(void)
{
    static HDESK shared;
    if (InterlockedCompareExchangePointer((PVOID volatile *)&shared, NULL, NULL) != NULL) {
        return true;
    }
    wchar_t name[WORKER_DESKTOP_NAME_SIZE];
    worker_desktop_name(name);
    HDESK created = CreateDesktopW(name, NULL, NULL, 0, GENERIC_ALL, NULL);
    if (created == NULL) {
        /* Another thread may have made it in between. */
        DWORD error = GetLastError();
        bool ready = InterlockedCompareExchangePointer((PVOID volatile *)&shared, NULL, NULL) != NULL;
        SetLastError(error);
        return ready;
    }
    if (InterlockedCompareExchangePointer((PVOID volatile *)&shared, created, NULL) != NULL) {
        CloseDesktop(created);
    }
    return true;
}

static pc_status start_worker(pc_worker *worker, const pc_worker_options *options,
                              const wchar_t *exe, wchar_t *command_line, const wchar_t *cwd,
                              pc_worker_info *info, uint32_t *os_error)
{
    child_handles child = {0};
    PROCESS_INFORMATION process = {0};
    pc_status status = PC_OK;

    if (!options->share_user_desktop && !ensure_worker_desktop()) {
        return fail_with(os_error, GetLastError());
    }
    if (!create_pipe(&child.stdin_read, &worker->stdin_write, true) ||
        !create_pipe(&worker->stdout_read, &child.stdout_write, false) ||
        !create_pipe(&worker->stderr_read, &child.stderr_write, false)) {
        status = fail_with(os_error, GetLastError());
        goto cleanup;
    }

    status = launch_suspended(exe, command_line, cwd, &child, !options->share_user_desktop, &process,
                              os_error);
    if (status != PC_OK) {
        goto cleanup;
    }
    worker->process = process.hProcess;
    status = contain_process(worker, options->memory_limit_bytes, options->require_ui_limits,
                             &info->ui_limits_applied, os_error);
    if (status == PC_OK && ResumeThread(process.hThread) == (DWORD)-1) {
        status = fail_with(os_error, GetLastError());
    }
    if (status != PC_OK) {
        TerminateProcess(worker->process, 1); /* It may not belong to the job yet. */
        goto cleanup;
    }
    info->process_id = process.dwProcessId;

cleanup:
    close_handle(&process.hThread);
    /* The parent must drop the child's ends, or it would never see end-of-file. */
    close_handle(&child.stdin_read);
    close_handle(&child.stdout_write);
    close_handle(&child.stderr_write);
    return status;
}

pc_status pc_worker_spawn(const pc_worker_options *options, pc_worker **out_worker,
                          pc_worker_info *info, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (out_worker == NULL || info == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *out_worker = NULL;
    *info = (pc_worker_info){0};
    if (options == NULL || (options->arguments == NULL && options->argument_count > 0)) {
        return PC_ERR_INVALID_ARG;
    }

    wchar_t *exe = NULL;
    wchar_t *cwd = NULL;
    wide_builder command = {0};
    pc_worker *worker = NULL;
    pc_status status = pc_internal_full_path(options->exe_path, false, &exe, os_error);
    if (status == PC_OK && is_batch_file(exe)) {
        status = PC_ERR_INVALID_ARG;
    }
    if (status == PC_OK && options->working_directory != NULL) {
        status = pc_internal_full_path(options->working_directory, false, &cwd, os_error);
    }
    if (status == PC_OK) {
        status = build_command_line(exe, options, &command);
    }
    if (status == PC_OK) {
        worker = pc_internal_alloc(sizeof(*worker));
        status = worker != NULL ? start_worker(worker, options, exe, command.text, cwd, info,
                                               os_error)
                                : PC_ERR_OUT_OF_MEMORY;
    }

    if (status == PC_OK) {
        info->stdin_write = worker->stdin_write;
        info->stdout_read = worker->stdout_read;
        info->stderr_read = worker->stderr_read;
        *out_worker = worker;
    } else {
        pc_worker_close(worker);
        *info = (pc_worker_info){0};
    }
    pc_free(command.text);
    pc_free(cwd);
    pc_free(exe);
    return status;
}

pc_status pc_worker_poll(pc_worker *worker, uint32_t wait_ms, bool *running, uint32_t *exit_code,
                         uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (worker == NULL || running == NULL || exit_code == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *running = false;
    *exit_code = 0;

    DWORD wait = WaitForSingleObject(worker->process, wait_ms);
    if (wait == WAIT_TIMEOUT) {
        *running = true;
        return PC_OK;
    }
    DWORD code = 0;
    if (wait != WAIT_OBJECT_0 || !GetExitCodeProcess(worker->process, &code)) {
        return fail_with(os_error, GetLastError());
    }
    *exit_code = code;
    return PC_OK;
}

pc_status pc_worker_read(pc_worker *worker, pc_worker_stream stream, uint8_t *buffer,
                         uint32_t capacity, uint32_t *bytes_read, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (bytes_read == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *bytes_read = 0;
    if (worker == NULL || buffer == NULL || capacity == 0 ||
        (stream != PC_WORKER_STDOUT && stream != PC_WORKER_STDERR)) {
        return PC_ERR_INVALID_ARG;
    }

    HANDLE pipe = stream == PC_WORKER_STDOUT ? worker->stdout_read : worker->stderr_read;
    DWORD available = 0;
    DWORD received = 0;
    BOOL ok = PeekNamedPipe(pipe, NULL, 0, NULL, &available, NULL);
    if (ok && available > 0) {
        ok = ReadFile(pipe, buffer, available < capacity ? available : capacity, &received, NULL);
    }
    if (!ok) {
        DWORD error = GetLastError();
        return error == ERROR_BROKEN_PIPE ? PC_END_OF_STREAM : fail_with(os_error, error);
    }
    *bytes_read = received;
    return PC_OK;
}

pc_status pc_worker_write(pc_worker *worker, const uint8_t *data, uint32_t size,
                          uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (worker == NULL || (data == NULL && size > 0)) {
        return PC_ERR_INVALID_ARG;
    }
    if (worker->stdin_write == NULL) {
        return PC_ERR_CLOSED;
    }
    uint32_t sent = 0;
    while (sent < size) {
        DWORD written = 0;
        if (!WriteFile(worker->stdin_write, data + sent, size - sent, &written, NULL)) {
            return fail_with(os_error, GetLastError());
        }
        sent += written;
    }
    return PC_OK;
}

void pc_worker_close_stdin(pc_worker *worker)
{
    if (worker != NULL) {
        close_handle(&worker->stdin_write);
    }
}

pc_status pc_worker_kill(pc_worker *worker, uint32_t exit_code, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (worker == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    if (!TerminateJobObject(worker->job, exit_code)) {
        return fail_with(os_error, GetLastError());
    }
    return PC_OK;
}

void pc_worker_close(pc_worker *worker)
{
    if (worker == NULL) {
        return;
    }
    close_handle(&worker->job); /* Last job handle: kills the remaining process tree. */
    close_handle(&worker->process);
    close_handle(&worker->stdin_write);
    close_handle(&worker->stdout_read);
    close_handle(&worker->stderr_read);
    pc_free(worker);
}

/* ---- Files, focus and deep links ------------------------------------------------------ */

pc_status pc_hardlink_file(const char *existing_path, const char *new_path, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    wchar_t *existing = NULL;
    wchar_t *created = NULL;
    pc_status status = pc_internal_full_path(existing_path, true, &existing, os_error);
    if (status == PC_OK) {
        status = pc_internal_full_path(new_path, true, &created, os_error);
    }
    if (status == PC_OK && !CreateHardLinkW(created, existing, NULL)) {
        status = fail_with(os_error, GetLastError());
    }
    pc_free(created);
    pc_free(existing);
    return status;
}

uint32_t pc_get_foreground_pid(void)
{
    DWORD process_id = 0;
    HWND window = GetForegroundWindow();
    if (window != NULL) {
        GetWindowThreadProcessId(window, &process_id);
    }
    return process_id;
}

/*
 * Accepts lowercase RFC 3986 scheme names. This also guards the registry: an empty name or a
 * backslash would address other keys under Software\Classes.
 */
static bool uri_scheme_is_valid(const char *scheme)
{
    if (scheme == NULL || scheme[0] < 'a' || scheme[0] > 'z') {
        return false;
    }
    size_t length = 0;
    for (const char *c = scheme; *c != '\0'; c++) {
        bool allowed = (*c >= 'a' && *c <= 'z') || (*c >= '0' && *c <= '9') || *c == '+' ||
                       *c == '-' || *c == '.';
        length++;
        if (!allowed || length > URI_SCHEME_MAX) {
            return false;
        }
    }
    return true;
}

static LSTATUS set_registry_string(const wchar_t *key, const wchar_t *name, const wchar_t *value)
{
    DWORD size = (DWORD)((wcslen(value) + 1) * sizeof(*value));
    return RegSetKeyValueW(HKEY_CURRENT_USER, key, name, REG_SZ, value, size);
}

pc_status pc_register_uri_scheme(const char *scheme, const char *exe_path, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (!uri_scheme_is_valid(scheme)) {
        return PC_ERR_INVALID_ARG;
    }
    wchar_t *exe = NULL;
    pc_status status = pc_internal_full_path(exe_path, false, &exe, os_error);
    if (status != PC_OK) {
        return status;
    }

    wchar_t key[URI_KEY_CAPACITY];
    wchar_t command_key[URI_KEY_CAPACITY];
    wchar_t title[URI_KEY_CAPACITY];
    size_t command_capacity = wcslen(exe) + 8; /* Two quotes, a space, "%1" in quotes, NUL. */
    wchar_t *command = pc_internal_alloc(command_capacity * sizeof(*command));
    if (command == NULL) {
        pc_free(exe);
        return PC_ERR_OUT_OF_MEMORY;
    }

    LSTATUS result = ERROR_INSUFFICIENT_BUFFER;
    if (SUCCEEDED(StringCchPrintfW(key, URI_KEY_CAPACITY, L"Software\\Classes\\%hs", scheme)) &&
        SUCCEEDED(StringCchPrintfW(command_key, URI_KEY_CAPACITY, L"%ls\\shell\\open\\command",
                                   key)) &&
        SUCCEEDED(StringCchPrintfW(title, URI_KEY_CAPACITY, L"URL:%hs", scheme)) &&
        SUCCEEDED(StringCchPrintfW(command, command_capacity, L"\"%ls\" \"%%1\"", exe))) {
        result = set_registry_string(key, NULL, title);
        if (result == ERROR_SUCCESS) {
            result = set_registry_string(key, L"URL Protocol", L"");
        }
        if (result == ERROR_SUCCESS) {
            result = set_registry_string(command_key, NULL, command);
        }
    }
    if (result != ERROR_SUCCESS) {
        status = fail_with(os_error, (DWORD)result);
    }
    pc_free(command);
    pc_free(exe);
    return status;
}

pc_status pc_unregister_uri_scheme(const char *scheme, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    wchar_t key[URI_KEY_CAPACITY];
    if (!uri_scheme_is_valid(scheme) ||
        FAILED(StringCchPrintfW(key, URI_KEY_CAPACITY, L"Software\\Classes\\%hs", scheme))) {
        return PC_ERR_INVALID_ARG;
    }
    /* Only delete real URI schemes: "directory" would otherwise name a shell class. */
    LSTATUS result = RegGetValueW(HKEY_CURRENT_USER, key, L"URL Protocol", RRF_RT_REG_SZ, NULL,
                                  NULL, NULL);
    if (result == ERROR_SUCCESS) {
        result = RegDeleteTreeW(HKEY_CURRENT_USER, key);
    }
    return result == ERROR_SUCCESS ? PC_OK : fail_with(os_error, (DWORD)result);
}
