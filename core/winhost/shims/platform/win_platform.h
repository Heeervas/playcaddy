/*
 * Windows platform services: HTTPS, credential protection, contained worker processes,
 * hardlinks, foreground probe and URI scheme registration. See ../pc_status.h for the
 * conventions that apply to every function.
 */
#ifndef PC_WIN_PLATFORM_H
#define PC_WIN_PLATFORM_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "../pc_status.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Wipes and releases memory returned by a shim. NULL is allowed. Never use CRT free(). */
void pc_free(void *memory);

/* ---- HTTPS (WinHTTP + Schannel) ------------------------------------------------------- */

typedef struct pc_http_options {
    const char *method;         /* NULL means "GET". */
    const char *url;            /* Required, percent-encoded, https:// only. */
    const char *user_agent;     /* NULL means "PlayCaddy". */
    const char *const *headers; /* "Name: value" lines without CR or LF. */
    size_t header_count;
    const uint8_t *body;
    uint32_t body_size;
    uint32_t timeout_ms;         /* 0 means 30000. See pc_http_request. */
    uint32_t max_response_bytes; /* 0 means 16 MiB. Applies after decompression. */
    /*
     * Off by default: PC_ERR_DENIED if any address of the host is loopback, private, link-local
     * or otherwise not public. Turn it on only for a local server that the user configured.
     */
    bool allow_private_addresses;
} pc_http_options;

typedef struct pc_http_response {
    uint32_t status_code;
    char *headers; /* Raw status line and headers, CRLF separated, NUL-terminated. */
    uint8_t *body; /* NUL-terminated for convenience; the NUL is not counted in body_size. */
    size_t body_size;
} pc_http_response;

/*
 * Blocking request; call it from a worker thread. PC_OK means that a complete response arrived,
 * whatever its HTTP status. Bodies over the limit fail with PC_ERR_TOO_LARGE, never truncated.
 *
 * Redirects are never followed: a 3xx is returned with its Location header. The capability
 * broker must check that host against the manifest, drop Authorization and Cookie when the
 * origin changes, and then make a new request.
 *
 * The address check resolves the host before WinHTTP resolves it again, so a DNS server that
 * changes its answer in between can still cause a connection to a private address. No request
 * data is sent there unless that server has a trusted certificate for the host name. Behind a
 * proxy, the proxy resolves the host, so the check covers only what this PC resolves.
 *
 * timeout_ms limits each WinHTTP phase (resolve, connect, send, each receive) and is also
 * checked against total elapsed time between body reads. A stalled request can therefore
 * outlast it by the phases that were still within their own limit. The DNS lookup of the
 * address check uses the system's own time limits.
 */
pc_status pc_http_request(const pc_http_options *options, pc_http_response *response,
                          uint32_t *os_error);

void pc_http_response_free(pc_http_response *response);

/* ---- Credentials (DPAPI, current user scope) ------------------------------------------ */

/*
 * `entropy` is an optional extra secret; the same bytes are needed to unprotect.
 * Release *output with pc_free(), which also wipes it.
 */
pc_status pc_dpapi_protect(const uint8_t *plain, uint32_t plain_size, const uint8_t *entropy,
                           uint32_t entropy_size, uint8_t **output, uint32_t *output_size,
                           uint32_t *os_error);

pc_status pc_dpapi_unprotect(const uint8_t *sealed, uint32_t sealed_size, const uint8_t *entropy,
                             uint32_t entropy_size, uint8_t **output, uint32_t *output_size,
                             uint32_t *os_error);

/* ---- Contained worker processes ------------------------------------------------------- */

typedef struct pc_worker pc_worker;

typedef struct pc_worker_options {
    const char *exe_path;         /* Required. Batch files are rejected (argument injection). */
    const char *const *arguments; /* Unquoted; quoting is applied here. Excludes argv[0]. */
    size_t argument_count;
    const char *working_directory; /* NULL inherits the current directory. */
    uint64_t memory_limit_bytes;   /* Whole job. 0 means unlimited. */
    /*
     * Off by default: the worker runs on a hidden desktop, so its windows can neither be seen
     * nor become foreground. Turning this on gives up the focus-theft protection.
     */
    bool share_user_desktop;
    /*
     * When true, pc_worker_spawn fails BEFORE resuming the child if Windows refuses Job Object
     * UI limits (rather than retrying without UI limits). Keeps zero unrestricted execution.
     */
    bool require_ui_limits;
} pc_worker_options;

typedef struct pc_worker_info {
    /* Win32 HANDLEs, borrowed from the worker: do not close them. */
    void *stdin_write;
    void *stdout_read;
    void *stderr_read;
    uint32_t process_id;
    /*
     * False when Windows refused the Job Object UI limits. That happens when PlayCaddy already
     * runs inside a job (some terminals, sshd, debuggers), because jobs with UI limits cannot
     * be nested. Kill-on-close, the memory limit and the hidden desktop still apply.
     */
    bool ui_limits_applied;
} pc_worker_info;

typedef enum pc_worker_stream {
    PC_WORKER_STDOUT = 1,
    PC_WORKER_STDERR = 2
} pc_worker_stream;

/*
 * Starts a process inside a kill-on-close Job Object with redirected standard streams. The
 * child runs no code before it is contained. This is cleanup, resource and focus containment;
 * it is not a security sandbox.
 */
pc_status pc_worker_spawn(const pc_worker_options *options, pc_worker **out_worker,
                          pc_worker_info *info, uint32_t *os_error);

/* Waits up to wait_ms (0 returns immediately). exit_code is only set once not running. */
pc_status pc_worker_poll(pc_worker *worker, uint32_t wait_ms, bool *running, uint32_t *exit_code,
                         uint32_t *os_error);

/*
 * Never blocks. PC_OK with *bytes_read == 0 means that nothing is available yet;
 * PC_END_OF_STREAM means that every writer closed the pipe. Drain both streams, or the child
 * can stall on a full pipe.
 */
pc_status pc_worker_read(pc_worker *worker, pc_worker_stream stream, uint8_t *buffer,
                         uint32_t capacity, uint32_t *bytes_read, uint32_t *os_error);

/*
 * Writes everything, blocking while the pipe is full. pc_worker_kill() from another thread
 * unblocks it. PC_ERR_CLOSED means that the child is gone or closed its stdin.
 */
pc_status pc_worker_write(pc_worker *worker, const uint8_t *data, uint32_t size,
                          uint32_t *os_error);

/* Sends EOF to the child. Not safe during a concurrent pc_worker_write(). */
void pc_worker_close_stdin(pc_worker *worker);

/* Terminates the whole process tree. Safe from another thread, except during close. */
pc_status pc_worker_kill(pc_worker *worker, uint32_t exit_code, uint32_t *os_error);

/* Kills anything still running and releases the worker. NULL is allowed. */
void pc_worker_close(pc_worker *worker);

/* ---- Files, focus and deep links ------------------------------------------------------ */

/*
 * Creates `new_path` as an NTFS hardlink to `existing_path`. PC_ERR_CROSS_VOLUME and
 * PC_ERR_UNSUPPORTED tell the importer to copy instead. Never overwrites.
 */
pc_status pc_hardlink_file(const char *existing_path, const char *new_path, uint32_t *os_error);

/* Process that owns the foreground window, or 0 when there is none (a normal state). */
uint32_t pc_get_foreground_pid(void);

/*
 * Registers scheme:// for the current user (HKCU, no elevation), replacing an earlier
 * registration of the same scheme. The app is started as: "exe_path" "scheme://...".
 */
pc_status pc_register_uri_scheme(const char *scheme, const char *exe_path, uint32_t *os_error);

/* Removes a registration. PC_ERR_NOT_FOUND if HKCU has no URI scheme with that name. */
pc_status pc_unregister_uri_scheme(const char *scheme, uint32_t *os_error);

#ifdef __cplusplus
}
#endif

#endif
