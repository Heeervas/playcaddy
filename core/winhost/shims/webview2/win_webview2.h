/*
 * Store sign-in in a temporary WebView2 window, for stores that cannot use the system browser
 * with a playcaddy://auth/<provider> deep link. Every run has its own browser processes and
 * profile, and both are gone when it returns. See ../pc_status.h for the conventions that apply
 * to every function, and README.md for the build and the limits of the containment.
 */
#ifndef PC_WIN_WEBVIEW2_H
#define PC_WIN_WEBVIEW2_H

#include <stdbool.h>
#include <stdint.h>

#include "../pc_status.h"

#ifdef __cplusplus
extern "C" {
#endif

/*
 * What ends the sign-in. Every value except PC_WEBVIEW_CAPTURE_URL belongs to one store, and only
 * works with the start_url and callback_prefix of that store. The scripts are fixed.
 */
typedef enum pc_webview_capture {
    PC_WEBVIEW_CAPTURE_URL = 0,         /* The callback URL. Its page is never loaded. */
    PC_WEBVIEW_CAPTURE_EPIC = 1,        /* Launcher UA and cancelled localhost callback. */
    PC_WEBVIEW_CAPTURE_PLAYSTATION = 2, /* The text of Sony's session page, opened after sign-in. */
    PC_WEBVIEW_CAPTURE_UBISOFT = 3,     /* The login record in the page's local storage. */
    PC_WEBVIEW_CAPTURE_BATTLENET = 4,   /* The account site's cookies, as a Cookie header value. */
    PC_WEBVIEW_CAPTURE_EA = 5           /* Silent token page opened after the interactive landing. */
} pc_webview_capture;

typedef struct pc_webview_auth_options {
    const char *start_url; /* Required, percent-encoded, https:// only, no user info or fragment. */
    /*
     * Required. Either playcaddy://auth/<provider>, or an https:// redirect URI with a path. No
     * query (except the fixed EA token page) or fragment, no "." or ".." segment and no %2e.
     * Write the host and port as Chromium reports them: lowercase, no final dot, no :443,
     * no leading zeros, and no IPv6. Match up to the query or fragment, except EA which matches the entire URL.
     * By default matching navigations are cancelled before making a request. Only the top-level
     * page can complete sign-in.
     */
    const char *callback_prefix;
    const char *window_title; /* NULL means "PlayCaddy". */
    uint32_t width;           /* Logical pixels. 0 means 520. */
    uint32_t height;          /* Logical pixels. 0 means 720. */
    uint32_t timeout_ms;      /* 0 means 300000. At most 900000. */
    pc_webview_capture capture;
} pc_webview_auth_options;

/* Teardown and diagnostic fields are also valid after a failure. */
typedef struct pc_webview_auth_result {
    char *callback_url; /* Callback URL, or what was captured. NULL unless PC_OK. */
    /*
     * Processes of this run that Windows still counts after teardown, and at least 1 when Windows
     * could not list or count them. When it is not 0, the run fails and returns no callback.
     */
    uint32_t residual_processes;
    /* False only when a temporary profile is left on disk. The next run deletes it. */
    bool profile_deleted;
    /* ASCII phase/reason and optional DNS host only. Never a URL, script or cookie. */
    char detail[256];
} pc_webview_auth_result;

/* True when both WebView2Loader.dll and a WebView2 Runtime are present. Starts no process. */
bool pc_webview_is_available(void);

/*
 * Shows the window and blocks until the sign-in ends and everything is torn down. That normally
 * takes a few seconds more than timeout_ms, and at worst about 30 seconds more. The window has its
 * own thread, so any thread can call this, but calling it from a UI thread freezes that UI.
 *
 *  PC_OK             The callback was reached.
 *  PC_ERR_CLOSED     The user closed the window, or pc_webview_auth_cancel() was called.
 *  PC_ERR_TIMEOUT    Nothing happened within timeout_ms.
 *  PC_ERR_NOT_FOUND  WebView2 is not installed. Use the system browser and a deep link instead.
 *  PC_ERR_BUSY       Another sign-in is running in this process.
 *  PC_ERR_TLS        A page had an invalid certificate. There is no way to continue past it.
 *  PC_ERR_DENIED     A policy or environment variable replaced the temporary profile.
 */
pc_status pc_webview_auth_run(const pc_webview_auth_options *options,
                              pc_webview_auth_result *result, uint32_t *os_error);

/*
 * Ends the running sign-in from another thread. PC_ERR_NOT_FOUND when there is none. After PC_OK
 * that run never returns PC_OK or a callback, even if it had already reached the callback.
 */
pc_status pc_webview_auth_cancel(void);

/* Wipes and releases the callback URL. NULL is allowed. */
void pc_webview_auth_result_free(pc_webview_auth_result *result);

#ifdef __cplusplus
}
#endif

#endif
