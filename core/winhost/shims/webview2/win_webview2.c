#include "win_webview2.h"

#include "../pc_internal.h"
#include "../platform/win_platform.h"

#include <string.h>
#include <wchar.h>

#include <objbase.h>
#include <strsafe.h>
#include <tlhelp32.h>

#define DEFAULT_WIDTH 520u
#define DEFAULT_HEIGHT 720u
#define MAX_WINDOW_SIZE 4096u
#define DEFAULT_TIMEOUT_MS 300000u
#define MAX_TIMEOUT_MS 900000u
#define MAX_URL 8192u

#define WINDOW_CLASS L"PlayCaddyWebView2"
#define BROWSER_EXE L"msedgewebview2.exe"
#define PROFILE_PREFIX L"PlayCaddyWebView2-"
#define DEEP_LINK_PREFIX "playcaddy://auth/"
#define NAME_CHARACTERS "abcdefghijklmnopqrstuvwxyz0123456789-_"

#define WAIT_SLICE_MS 100u
#define LAUNCH_SLICE_MS 5u /* While the browser starts; see contain_new_processes(). */
#define CREATION_DRAIN_MS 10000u
#define EXIT_GRACE_MS 3000u
#define KILL_WAIT_MS 2000u
#define KILL_ATTEMPTS 5
#define PROFILE_DELETE_MS 5000u

#define MAX_TRACKED 64
#define MAX_JOBS 32

/* ---- WebView2 COM interfaces ---------------------------------------------------------- */

/*
 * The few methods used here, so that no WebView2 SDK is needed to build. COM interfaces never
 * change once published. Slot numbers count from QueryInterface = 0 and were compared with
 * WebView2.h from SDK 1.0.4443.33.
 */
#define UNKNOWN_METHODS(type)                                                                      \
    HRESULT(STDMETHODCALLTYPE *QueryInterface)(type *, REFIID, void **);                           \
    ULONG(STDMETHODCALLTYPE *AddRef)(type *);                                                      \
    ULONG(STDMETHODCALLTYPE *Release)(type *)
#define UNUSED_SLOTS(first, last) void *unused_##first[(last) - (first) + 1]
#define WV_SLOT(type, method, slot)                                                                \
    _Static_assert(offsetof(type##_vtbl, method) == (slot) * sizeof(void *),                       \
                   "WebView2 ABI: " #type "." #method)

typedef struct auth_handler auth_handler;
typedef struct wv_environment wv_environment;
typedef struct wv_controller wv_controller;
typedef struct wv_webview wv_webview;
typedef struct wv_settings wv_settings;
typedef struct wv_cookie_manager wv_cookie_manager;
typedef struct wv_cookie_list wv_cookie_list;
typedef struct wv_cookie wv_cookie;
typedef struct wv_navigation_args wv_navigation_args;
typedef struct wv_navigated_args wv_navigated_args;
typedef struct wv_new_window_args wv_new_window_args;
typedef struct wv_permission_args wv_permission_args;
typedef struct wv_process_failed_args wv_process_failed_args;
typedef struct wv_download_args wv_download_args;
typedef struct wv_external_scheme_args wv_external_scheme_args;

/* EventRegistrationToken is a struct with one 64-bit integer. */
typedef HRESULT(STDMETHODCALLTYPE *wv_add_handler)(wv_webview *, auth_handler *, int64_t *token);

typedef struct wv_environment_vtbl {
    UNKNOWN_METHODS(wv_environment);
    HRESULT(STDMETHODCALLTYPE *CreateCoreWebView2Controller)
    (wv_environment *, HWND, auth_handler *);
    UNUSED_SLOTS(4, 14);
    /* Only on a pointer that was queried as ICoreWebView2Environment7. */
    HRESULT(STDMETHODCALLTYPE *get_UserDataFolder)(wv_environment *, LPWSTR *);
} wv_environment_vtbl;
WV_SLOT(wv_environment, CreateCoreWebView2Controller, 3);
WV_SLOT(wv_environment, get_UserDataFolder, 15);
struct wv_environment {
    const wv_environment_vtbl *vtbl;
};

typedef struct wv_controller_vtbl {
    UNKNOWN_METHODS(wv_controller);
    UNUSED_SLOTS(3, 3); /* get_IsVisible */
    HRESULT(STDMETHODCALLTYPE *put_IsVisible)(wv_controller *, BOOL);
    UNUSED_SLOTS(5, 5); /* get_Bounds */
    HRESULT(STDMETHODCALLTYPE *put_Bounds)(wv_controller *, RECT);
    UNUSED_SLOTS(7, 11);
    HRESULT(STDMETHODCALLTYPE *MoveFocus)(wv_controller *, int reason);
    UNUSED_SLOTS(13, 22);
    HRESULT(STDMETHODCALLTYPE *NotifyParentWindowPositionChanged)(wv_controller *);
    HRESULT(STDMETHODCALLTYPE *Close)(wv_controller *);
    HRESULT(STDMETHODCALLTYPE *get_CoreWebView2)(wv_controller *, wv_webview **);
} wv_controller_vtbl;
WV_SLOT(wv_controller, put_IsVisible, 4);
WV_SLOT(wv_controller, put_Bounds, 6);
WV_SLOT(wv_controller, MoveFocus, 12);
WV_SLOT(wv_controller, NotifyParentWindowPositionChanged, 23);
WV_SLOT(wv_controller, Close, 24);
WV_SLOT(wv_controller, get_CoreWebView2, 25);
struct wv_controller {
    const wv_controller_vtbl *vtbl;
};

typedef struct wv_webview_vtbl {
    UNKNOWN_METHODS(wv_webview);
    HRESULT(STDMETHODCALLTYPE *get_Settings)(wv_webview *, wv_settings **);
    HRESULT(STDMETHODCALLTYPE *get_Source)(wv_webview *, LPWSTR *);
    HRESULT(STDMETHODCALLTYPE *Navigate)(wv_webview *, LPCWSTR);
    UNUSED_SLOTS(6, 6);
    wv_add_handler add_NavigationStarting;
    UNUSED_SLOTS(8, 14);
    wv_add_handler add_NavigationCompleted;
    UNUSED_SLOTS(16, 16);
    wv_add_handler add_FrameNavigationStarting;
    UNUSED_SLOTS(18, 22);
    wv_add_handler add_PermissionRequested;
    UNUSED_SLOTS(24, 24);
    wv_add_handler add_ProcessFailed;
    UNUSED_SLOTS(26, 28); /* remove_ProcessFailed, Add/RemoveScriptToExecuteOnDocumentCreated */
    HRESULT(STDMETHODCALLTYPE *ExecuteScript)(wv_webview *, LPCWSTR, auth_handler *);
    UNUSED_SLOTS(30, 36);
    HRESULT(STDMETHODCALLTYPE *get_BrowserProcessId)(wv_webview *, UINT32 *);
    UNUSED_SLOTS(38, 43);
    wv_add_handler add_NewWindowRequested;
    UNUSED_SLOTS(45, 65);
    /* Only on a pointer that was queried as ICoreWebView2_2. */
    HRESULT(STDMETHODCALLTYPE *get_CookieManager)(wv_webview *, wv_cookie_manager **);
    UNUSED_SLOTS(67, 74);
    /* Only on a pointer that was queried as ICoreWebView2_4. */
    wv_add_handler add_DownloadStarting;
    UNUSED_SLOTS(76, 116);
    /* Only on a pointer that was queried as ICoreWebView2_18. */
    wv_add_handler add_LaunchingExternalUriScheme;
} wv_webview_vtbl;
WV_SLOT(wv_webview, get_Settings, 3);
WV_SLOT(wv_webview, get_Source, 4);
WV_SLOT(wv_webview, Navigate, 5);
WV_SLOT(wv_webview, add_NavigationStarting, 7);
WV_SLOT(wv_webview, add_NavigationCompleted, 15);
WV_SLOT(wv_webview, add_FrameNavigationStarting, 17);
WV_SLOT(wv_webview, add_PermissionRequested, 23);
WV_SLOT(wv_webview, add_ProcessFailed, 25);
WV_SLOT(wv_webview, ExecuteScript, 29);
WV_SLOT(wv_webview, get_BrowserProcessId, 37);
WV_SLOT(wv_webview, add_NewWindowRequested, 44);
WV_SLOT(wv_webview, get_CookieManager, 66);
WV_SLOT(wv_webview, add_DownloadStarting, 75);
WV_SLOT(wv_webview, add_LaunchingExternalUriScheme, 117);
struct wv_webview {
    const wv_webview_vtbl *vtbl;
};

typedef HRESULT(STDMETHODCALLTYPE *wv_put_setting)(wv_settings *, BOOL);

typedef struct wv_settings_vtbl {
    UNKNOWN_METHODS(wv_settings);
    UNUSED_SLOTS(3, 5);
    wv_put_setting put_IsWebMessageEnabled;
    UNUSED_SLOTS(7, 7);
    wv_put_setting put_AreDefaultScriptDialogsEnabled;
    UNUSED_SLOTS(9, 11);
    wv_put_setting put_AreDevToolsEnabled;
    UNUSED_SLOTS(13, 13);
    wv_put_setting put_AreDefaultContextMenusEnabled;
    UNUSED_SLOTS(15, 15);
    wv_put_setting put_AreHostObjectsAllowed;
    UNUSED_SLOTS(17, 21);
    /* Only on a pointer that was queried as ICoreWebView2Settings2. */
    HRESULT(STDMETHODCALLTYPE *put_UserAgent)(wv_settings *, LPCWSTR);
} wv_settings_vtbl;
WV_SLOT(wv_settings, put_IsWebMessageEnabled, 6);
WV_SLOT(wv_settings, put_AreDefaultScriptDialogsEnabled, 8);
WV_SLOT(wv_settings, put_AreDevToolsEnabled, 12);
WV_SLOT(wv_settings, put_AreDefaultContextMenusEnabled, 14);
WV_SLOT(wv_settings, put_AreHostObjectsAllowed, 16);
WV_SLOT(wv_settings, put_UserAgent, 22);
struct wv_settings {
    const wv_settings_vtbl *vtbl;
};

typedef struct wv_cookie_manager_vtbl {
    UNKNOWN_METHODS(wv_cookie_manager);
    UNUSED_SLOTS(3, 4); /* CreateCookie, CopyCookie */
    HRESULT(STDMETHODCALLTYPE *GetCookies)(wv_cookie_manager *, LPCWSTR uri, auth_handler *);
} wv_cookie_manager_vtbl;
WV_SLOT(wv_cookie_manager, GetCookies, 5);
struct wv_cookie_manager {
    const wv_cookie_manager_vtbl *vtbl;
};

typedef struct wv_cookie_list_vtbl {
    UNKNOWN_METHODS(wv_cookie_list);
    HRESULT(STDMETHODCALLTYPE *get_Count)(wv_cookie_list *, UINT *);
    HRESULT(STDMETHODCALLTYPE *GetValueAtIndex)(wv_cookie_list *, UINT, wv_cookie **);
} wv_cookie_list_vtbl;
WV_SLOT(wv_cookie_list, get_Count, 3);
WV_SLOT(wv_cookie_list, GetValueAtIndex, 4);
struct wv_cookie_list {
    const wv_cookie_list_vtbl *vtbl;
};

typedef struct wv_cookie_vtbl {
    UNKNOWN_METHODS(wv_cookie);
    HRESULT(STDMETHODCALLTYPE *get_Name)(wv_cookie *, LPWSTR *);
    HRESULT(STDMETHODCALLTYPE *get_Value)(wv_cookie *, LPWSTR *);
} wv_cookie_vtbl;
WV_SLOT(wv_cookie, get_Name, 3);
WV_SLOT(wv_cookie, get_Value, 4);
struct wv_cookie {
    const wv_cookie_vtbl *vtbl;
};

typedef struct wv_navigation_args_vtbl {
    UNKNOWN_METHODS(wv_navigation_args);
    HRESULT(STDMETHODCALLTYPE *get_Uri)(wv_navigation_args *, LPWSTR *);
    UNUSED_SLOTS(4, 7);
    HRESULT(STDMETHODCALLTYPE *put_Cancel)(wv_navigation_args *, BOOL);
    HRESULT(STDMETHODCALLTYPE *get_NavigationId)(wv_navigation_args *, UINT64 *);
} wv_navigation_args_vtbl;
WV_SLOT(wv_navigation_args, get_Uri, 3);
WV_SLOT(wv_navigation_args, put_Cancel, 8);
WV_SLOT(wv_navigation_args, get_NavigationId, 9);
struct wv_navigation_args {
    const wv_navigation_args_vtbl *vtbl;
};

typedef struct wv_navigated_args_vtbl {
    UNKNOWN_METHODS(wv_navigated_args);
    HRESULT(STDMETHODCALLTYPE *get_IsSuccess)(wv_navigated_args *, BOOL *);
    HRESULT(STDMETHODCALLTYPE *get_WebErrorStatus)(wv_navigated_args *, int *);
    HRESULT(STDMETHODCALLTYPE *get_NavigationId)(wv_navigated_args *, UINT64 *);
} wv_navigated_args_vtbl;
WV_SLOT(wv_navigated_args, get_IsSuccess, 3);
WV_SLOT(wv_navigated_args, get_WebErrorStatus, 4);
WV_SLOT(wv_navigated_args, get_NavigationId, 5);
struct wv_navigated_args {
    const wv_navigated_args_vtbl *vtbl;
};

typedef struct wv_new_window_args_vtbl {
    UNKNOWN_METHODS(wv_new_window_args);
    HRESULT(STDMETHODCALLTYPE *get_Uri)(wv_new_window_args *, LPWSTR *);
    UNUSED_SLOTS(4, 5);
    HRESULT(STDMETHODCALLTYPE *put_Handled)(wv_new_window_args *, BOOL);
} wv_new_window_args_vtbl;
WV_SLOT(wv_new_window_args, get_Uri, 3);
WV_SLOT(wv_new_window_args, put_Handled, 6);
struct wv_new_window_args {
    const wv_new_window_args_vtbl *vtbl;
};

typedef struct wv_permission_args_vtbl {
    UNKNOWN_METHODS(wv_permission_args);
    UNUSED_SLOTS(3, 6);
    HRESULT(STDMETHODCALLTYPE *put_State)(wv_permission_args *, int state);
} wv_permission_args_vtbl;
WV_SLOT(wv_permission_args, put_State, 7);
struct wv_permission_args {
    const wv_permission_args_vtbl *vtbl;
};

typedef struct wv_process_failed_args_vtbl {
    UNKNOWN_METHODS(wv_process_failed_args);
    HRESULT(STDMETHODCALLTYPE *get_ProcessFailedKind)(wv_process_failed_args *, int *);
} wv_process_failed_args_vtbl;
WV_SLOT(wv_process_failed_args, get_ProcessFailedKind, 3);
struct wv_process_failed_args {
    const wv_process_failed_args_vtbl *vtbl;
};

typedef struct wv_download_args_vtbl {
    UNKNOWN_METHODS(wv_download_args);
    UNUSED_SLOTS(3, 4);
    HRESULT(STDMETHODCALLTYPE *put_Cancel)(wv_download_args *, BOOL);
} wv_download_args_vtbl;
WV_SLOT(wv_download_args, put_Cancel, 5);
struct wv_download_args {
    const wv_download_args_vtbl *vtbl;
};

typedef struct wv_external_scheme_args_vtbl {
    UNKNOWN_METHODS(wv_external_scheme_args);
    UNUSED_SLOTS(3, 6);
    HRESULT(STDMETHODCALLTYPE *put_Cancel)(wv_external_scheme_args *, BOOL);
} wv_external_scheme_args_vtbl;
WV_SLOT(wv_external_scheme_args, put_Cancel, 7);
struct wv_external_scheme_args {
    const wv_external_scheme_args_vtbl *vtbl;
};

enum {
    WV_ERROR_CERTIFICATE_FIRST = 1, /* COREWEBVIEW2_WEB_ERROR_STATUS_CERTIFICATE_* */
    WV_ERROR_CERTIFICATE_LAST = 5,
    WV_FAILED_BROWSER_EXITED = 0,
    WV_PERMISSION_DENY = 2,
    WV_FOCUS_PROGRAMMATIC = 0
};

/* Exports of WebView2Loader.dll. The environment options stay NULL. */
typedef HRESULT(STDMETHODCALLTYPE *wv_create_environment_fn)(PCWSTR browser_folder,
                                                             PCWSTR user_data_folder, void *options,
                                                             auth_handler *handler);
typedef HRESULT(STDMETHODCALLTYPE *wv_get_version_fn)(PCWSTR browser_folder, LPWSTR *version);

static const IID IID_UNKNOWN = {0x00000000, 0, 0, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}};
static const IID IID_ENVIRONMENT_7 = {
    0x43C22296, 0x3BBD, 0x43A4, {0x9C, 0x00, 0x5C, 0x0D, 0xF6, 0xDD, 0x29, 0xA2}};
static const IID IID_SETTINGS_2 = {
    0xEE9A0F68, 0xF46C, 0x4E32, {0xAC, 0x23, 0xEF, 0x8C, 0xAC, 0x22, 0x4D, 0x2A}};
static const IID IID_WEBVIEW_2 = {
    0x9E8F0CF8, 0xE670, 0x4B5E, {0xB2, 0xBC, 0x73, 0xE0, 0x61, 0xE3, 0x18, 0x4C}};
static const IID IID_WEBVIEW_4 = {
    0x20D02D59, 0x6DF2, 0x42DC, {0xBD, 0x06, 0xF9, 0x8A, 0x69, 0x4B, 0x13, 0x02}};
static const IID IID_WEBVIEW_18 = {
    0x7A626017, 0x28BE, 0x49B2, {0xB8, 0x65, 0x3B, 0xA2, 0xB3, 0x52, 0x2D, 0x90}};

/* ---- Captures ------------------------------------------------------------------------- */

/* Store-specific pins for a cancelled callback or a page read. */
typedef struct capture_rule {
    const char *start;         /* The only start URL. */
    const char *callback;      /* The page to read or URL to cancel. */
    const wchar_t *other_page; /* Another page that can be read instead, or NULL. */
    /* Pages that show that the sign-in is over. The page to read is then opened in their place. */
    const wchar_t *landing;
    const wchar_t *script; /* For a page read, NULL selects cookie_url. */
    const wchar_t *cookie_url;
    const wchar_t *user_agent; /* NULL keeps the one of Edge. */
    bool cancel_callback;
    bool strict; /* Once the page starts to load, any other navigation ends the sign-in. */
} capture_rule;

#define PAGE_TEXT L"document.body ? document.body.innerText : \"\""

/* The same addresses as `AuthCapture` in core/winshim/webview.blood. */
static const capture_rule CAPTURE_RULES[] = {
    [PC_WEBVIEW_CAPTURE_EPIC] =
        {
            .start = "https://www.epicgames.com/id/login?responseType=code",
            .callback = "https://localhost/launcher/authorized",
            .cancel_callback = true,
            /* Epic's captcha refuses the browser of an application that it does not know. */
            .user_agent = L"Mozilla/5.0 (Windows NT 10.0; Win64; x64) EpicGamesLauncher",
        },
    [PC_WEBVIEW_CAPTURE_EA] =
        {
            .start = "https://accounts.ea.com/connect/auth?client_id=DX_DROP_JS_WEB_APP"
                     "&response_type=token&redirect_uri=https%3A%2F%2Fwww.ea.com%2Fstatic-pages%2Fauth.html",
            .landing = L"https://www.ea.com/static-pages/auth.html",
            .callback = "https://accounts.ea.com/connect/auth?client_id=ORIGIN_JS_SDK"
                        "&response_type=token&redirect_uri=nucleus:rest&prompt=none",
            .script = PAGE_TEXT,
            .strict = true,
        },
    [PC_WEBVIEW_CAPTURE_PLAYSTATION] =
        {
            .start = "https://web.np.playstation.com/api/session/v1/signin?redirect_uri="
                     "https://io.playstation.com/central/auth/login%3FpostSignInURL="
                     "https://www.playstation.com/home%26cancelURL="
                     "https://www.playstation.com/home&smcid=web:pdc",
            .callback = "https://ca.account.sony.com/api/v1/ssocookie",
            .landing = L"https://www.playstation.com/",
            .script = PAGE_TEXT,
            .strict = true,
        },
    [PC_WEBVIEW_CAPTURE_UBISOFT] =
        {
            .start = "https://connect.ubisoft.com/login?appId=82b650c0-6cb3-40c0-9f41-25a53b62b206"
                     "&genomeId=42d07c95-9914-4450-8b38-267c4e462b21&lang=en-US"
                     "&nextUrl=https:%2F%2Fconnect.ubisoft.com%2Fready",
            .callback = "https://connect.ubisoft.com/ready",
            .script = L"localStorage.getItem(\"PRODloginData\") || \"\"",
        },
    [PC_WEBVIEW_CAPTURE_BATTLENET] =
        {
            .start = "https://account.battle.net/oauth2/authorization/account-settings",
            .callback = "https://account.battle.net/overview",
            .other_page = L"https://account.battle.net/",
            .cookie_url = L"https://account.battle.net",
        },
};

/* NULL for generic callbacks without a store-specific rule. */
static const capture_rule *capture_rule_of(const pc_webview_auth_options *options)
{
    return options->capture == PC_WEBVIEW_CAPTURE_URL ? NULL : &CAPTURE_RULES[options->capture];
}

/* ---- Session -------------------------------------------------------------------------- */

typedef enum handler_kind {
    ON_ENVIRONMENT_CREATED,
    ON_CONTROLLER_CREATED,
    ON_NAVIGATION_STARTING,
    ON_FRAME_NAVIGATION_STARTING,
    ON_NAVIGATION_COMPLETED,
    ON_NEW_WINDOW,
    ON_PERMISSION,
    ON_PROCESS_FAILED,
    ON_DOWNLOAD,
    ON_EXTERNAL_SCHEME,
    ON_SCRIPT,
    ON_COOKIES,
    HANDLER_KINDS
} handler_kind;

static const IID HANDLER_IIDS[HANDLER_KINDS] = {
    [ON_SCRIPT] =
        {0x49511172, 0xCC67, 0x4BCA, {0x99, 0x23, 0x13, 0x71, 0x12, 0xF4, 0xC4, 0xCC}},
    [ON_COOKIES] =
        {0x5A4F5069, 0x5C15, 0x47C3, {0x86, 0x46, 0xF4, 0xDE, 0x1C, 0x11, 0x66, 0x70}},
    [ON_ENVIRONMENT_CREATED] =
        {0x4E8A3389, 0xC9D8, 0x4BD2, {0xB6, 0xB5, 0x12, 0x4F, 0xEE, 0x6C, 0xC1, 0x4D}},
    [ON_CONTROLLER_CREATED] =
        {0x6C4819F3, 0xC9B7, 0x4260, {0x81, 0x27, 0xC9, 0xF5, 0xBD, 0xE7, 0xF6, 0x8C}},
    [ON_NAVIGATION_STARTING] =
        {0x9ADBE429, 0xF36D, 0x432B, {0x9D, 0xDC, 0xF8, 0x88, 0x1F, 0xBD, 0x76, 0xE3}},
    [ON_FRAME_NAVIGATION_STARTING] =
        {0x9ADBE429, 0xF36D, 0x432B, {0x9D, 0xDC, 0xF8, 0x88, 0x1F, 0xBD, 0x76, 0xE3}},
    [ON_NAVIGATION_COMPLETED] =
        {0xD33A35BF, 0x1C49, 0x4F98, {0x93, 0xAB, 0x00, 0x6E, 0x05, 0x33, 0xFE, 0x1C}},
    [ON_NEW_WINDOW] =
        {0xD4C185FE, 0xC81C, 0x4989, {0x97, 0xAF, 0x2D, 0x3F, 0xA7, 0xAB, 0x56, 0x51}},
    [ON_PERMISSION] =
        {0x15E1C6A3, 0xC72A, 0x4DF3, {0x91, 0xD7, 0xD0, 0x97, 0xFB, 0xEC, 0x6B, 0xFD}},
    [ON_PROCESS_FAILED] =
        {0x79E0AEA4, 0x990B, 0x42D9, {0xAA, 0x1D, 0x0F, 0xCC, 0x2E, 0x5B, 0xC7, 0xF1}},
    [ON_DOWNLOAD] =
        {0xEFEDC989, 0xC396, 0x41CA, {0x83, 0xF7, 0x07, 0xF8, 0x45, 0xA5, 0x57, 0x24}},
    [ON_EXTERNAL_SCHEME] =
        {0x74F712E0, 0x8165, 0x43A9, {0xA1, 0x3F, 0x0C, 0xCE, 0x59, 0x7E, 0x75, 0xDF}},
};

typedef struct tracked_process {
    DWORD id;
    HANDLE handle; /* An open handle keeps Windows from giving the id to another process. */
    ULONGLONG created;
} tracked_process;

typedef struct file_identity {
    DWORD volume;
    ULONGLONG index;
} file_identity;

/* Only for a rule with a `landing`. */
typedef enum landing_state {
    LANDING_AHEAD,
    LANDING_REACHED, /* Its navigation was cancelled. wait_for_sign_in() opens the page to read. */
    LANDING_PASSED
} landing_state;

typedef struct auth_session {
    const pc_webview_auth_options *options;
    const capture_rule *rule; /* NULL for a generic callback. */
    pc_webview_auth_result *result;
    uint32_t *os_error;
    wchar_t *start_url;
    wchar_t *callback_prefix;
    wchar_t *title;

    wchar_t *profile;          /* Plain path, for WebView2. */
    wchar_t *profile_extended; /* The same path with the \\?\ prefix, for file APIs. */
    file_identity profile_identity;
    HMODULE loader;
    HWND window;

    wv_environment *environment;
    wv_controller *controller;
    wv_webview *webview;
    auth_handler *handlers[HANDLER_KINDS];
    bool creating; /* WebView2 still owes a creation callback. */
    bool closing;  /* Teardown started: nothing that arrives from now on is kept. */

    ULONGLONG started; /* In FILETIME units, to compare with process creation times. */
    HANDLE jobs[MAX_JOBS];
    size_t job_count;
    tracked_process tracked[MAX_TRACKED];
    size_t tracked_count;

    bool visited_account; /* The account page was shown, so a landing page means that it ended. */
    landing_state landing;
    bool pending_page; /* The page to read is loading, as navigation `page_navigation`. */
    UINT64 page_navigation;
    bool reading;
    bool finished;
    pc_status status;
} auth_session;

typedef enum flow_state {
    FLOW_IDLE,
    FLOW_RUNNING,
    FLOW_CANCELLED
} flow_state;

/* One sign-in per process. This is also what makes every new browser child ours. */
static volatile LONG flow = FLOW_IDLE;
static volatile LONG profile_sequence;

/* Only protocol constants, numbers and a validated DNS host cross this boundary.
 * Do not pass a URL, callback, script result, cookie or COM message here. */
static void auth_detail(auth_session *session, const char *reason)
{
    if (!session->finished) {
        StringCchCopyA(session->result->detail, sizeof(session->result->detail), reason);
    }
}

static void auth_hresult(auth_session *session, HRESULT hr)
{
    if (!session->finished) {
        char phase[sizeof(session->result->detail)];
        StringCchCopyA(phase, sizeof(phase), session->result->detail);
        StringCchPrintfA(session->result->detail, sizeof(session->result->detail),
                         "hr=0x%08lX %s", (unsigned long)hr, phase);
    }
}

/* The first result wins: a late event must not replace a captured callback. */
static void finish(auth_session *session, pc_status status, uint32_t os_error)
{
    if (!session->finished) {
        session->finished = true;
        session->status = status;
        pc_internal_set_error(session->os_error, os_error);
    }
}

static bool is_cancelled(void)
{
    return InterlockedCompareExchange(&flow, FLOW_RUNNING, FLOW_RUNNING) == FLOW_CANCELLED;
}

/* Asked before every step of a sign-in, so that a cancellation wins over whatever is queued. */
static bool sign_in_ended(auth_session *session)
{
    if (is_cancelled()) {
        finish(session, PC_ERR_CLOSED, 0);
    }
    return session->finished;
}

static pc_status status_from_hresult(HRESULT hr)
{
    if (hr == HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND) ||
        hr == HRESULT_FROM_WIN32(ERROR_PATH_NOT_FOUND)) {
        return PC_ERR_NOT_FOUND;
    }
    return hr == E_OUTOFMEMORY ? PC_ERR_OUT_OF_MEMORY : PC_ERR_OS;
}

static void finish_hresult(auth_session *session, HRESULT hr)
{
    auth_hresult(session, hr);
    finish(session, status_from_hresult(hr), (uint32_t)hr);
}

static void finish_last_error(auth_session *session)
{
    DWORD error = GetLastError();
    finish(session, PC_ERR_OS, error);
}

/* ---- Options -------------------------------------------------------------------------- */

/*
 * An https:// URL without spaces, control characters, backslashes, non-ASCII characters, a
 * fragment or user info: everything that makes two parsers see a different host.
 */
static bool https_url_is_valid(const char *url)
{
    size_t length = strlen(url);
    if (length > MAX_URL || strncmp(url, "https://", 8) != 0) {
        return false;
    }
    for (const char *c = url; *c != '\0'; c++) {
        if (*c <= ' ' || *c > '~' || *c == '\\' || *c == '#') {
            return false;
        }
    }
    const char *authority = url + 8;
    size_t authority_length = strcspn(authority, "/?");
    return authority_length > 0 && authority[0] != ':' &&
           memchr(authority, '@', authority_length) == NULL;
}

static bool deep_link_is_valid(const char *url)
{
    const char *provider = url + strlen(DEEP_LINK_PREFIX);
    size_t length = strspn(provider, NAME_CHARACTERS);
    return length > 0 && length <= 63 && provider[length] == '\0';
}

/* `path` is empty or starts with a slash. */
static bool has_dot_segment(const char *path)
{
    while (*path == '/') {
        path++;
        size_t length = strcspn(path, "/");
        if ((length == 1 && path[0] == '.') || (length == 2 && path[0] == '.' && path[1] == '.')) {
            return true;
        }
        path += length;
    }
    return false;
}

/* A decimal number as Chromium writes it: no sign and no leading zeros. */
static bool is_canonical_number(const char *digits, size_t length, uint32_t max)
{
    if (length == 0 || length > 5 || (length > 1 && digits[0] == '0')) {
        return false;
    }
    uint32_t value = 0;
    for (size_t i = 0; i < length; i++) {
        if (digits[i] < '0' || digits[i] > '9') {
            return false;
        }
        value = value * 10 + (uint32_t)(digits[i] - '0');
    }
    return value <= max;
}

/*
 * Accepts only a host and port that Chromium would write in the same way. `authority` must be
 * followed by a slash. IPv6 hosts are refused as a whole, because they have many spellings and no
 * store uses one. A last label that is a number makes Chromium read the host as an IPv4 address.
 */
static bool authority_is_canonical(const char *authority)
{
    const char *label = authority;
    size_t labels = 0;
    size_t bytes = 0;
    bool ends_in_number;
    for (;;) {
        size_t length = strspn(label, NAME_CHARACTERS);
        if (length == 0 || length > 63 || label[0] == '-' || label[length - 1] == '-') {
            return false;
        }
        labels++;
        if (is_canonical_number(label, length, 255)) {
            bytes++;
        }
        ends_in_number =
            strspn(label, "0123456789") == length || strncmp(label, "0x", 2) == 0;
        label += length;
        if (*label != '.') {
            break;
        }
        label++;
    }
    if (label - authority > 253 || (ends_in_number && (labels != 4 || bytes != 4))) {
        return false;
    }
    if (*label != ':') {
        return *label == '/';
    }
    const char *port = label + 1;
    size_t length = strcspn(port, "/");
    return is_canonical_number(port, length, 65535) && port[0] != '0' &&
           strncmp(port, "443/", 4) != 0;
}

/*
 * Chromium reports normalized URLs, so a prefix that is not normalized could never match: its
 * page would be requested, with the code in it, and the user would only see a timeout. Chromium
 * also resolves dot segments that are percent-encoded. Same rules as validate_callback_prefix()
 * in core/winshim/webview.blood.
 */
static bool callback_prefix_is_valid(const char *prefix)
{
    if (strncmp(prefix, DEEP_LINK_PREFIX, strlen(DEEP_LINK_PREFIX)) == 0) {
        return deep_link_is_valid(prefix);
    }
    /* https_url_is_valid() already refuses backslashes. */
    if (!https_url_is_valid(prefix) || strchr(prefix, '?') != NULL ||
        strstr(prefix, "%2e") != NULL || strstr(prefix, "%2E") != NULL) {
        return false;
    }
    const char *authority = prefix + 8;
    const char *path = strchr(authority, '/');
    return path != NULL && !has_dot_segment(path) && authority_is_canonical(authority);
}

static bool window_size_is_valid(uint32_t size)
{
    return size == 0 || (size >= 320 && size <= MAX_WINDOW_SIZE);
}

static bool capture_is_valid(const pc_webview_auth_options *options)
{
    if (options->capture == PC_WEBVIEW_CAPTURE_URL) {
        return callback_prefix_is_valid(options->callback_prefix) &&
               strcmp(options->callback_prefix, CAPTURE_RULES[PC_WEBVIEW_CAPTURE_EPIC].callback) != 0;
    }
    if ((unsigned)options->capture >= ARRAYSIZE(CAPTURE_RULES)) {
        return false;
    }
    const capture_rule *rule = capture_rule_of(options);
    return strcmp(options->callback_prefix, rule->callback) == 0 &&
           strcmp(options->start_url, rule->start) == 0;
}

static bool options_are_valid(const pc_webview_auth_options *options)
{
    return options != NULL && options->start_url != NULL && options->callback_prefix != NULL &&
           https_url_is_valid(options->start_url) &&
           capture_is_valid(options) &&
           window_size_is_valid(options->width) && window_size_is_valid(options->height) &&
           options->timeout_ms <= MAX_TIMEOUT_MS;
}

/* A plain prefix test would accept playcaddy://auth/steam-evil for playcaddy://auth/steam. */
static bool url_is_callback(const wchar_t *prefix, const wchar_t *url)
{
    size_t length = wcslen(prefix);
    return wcsncmp(url, prefix, length) == 0 &&
           (url[length] == L'\0' || url[length] == L'?' || url[length] == L'#');
}

static bool starts_with(const wchar_t *text, const wchar_t *prefix)
{
    return wcsncmp(text, prefix, wcslen(prefix)) == 0;
}

/* ---- Containment ---------------------------------------------------------------------- */

/*
 * WebView2 starts the browser process itself, as a child of this process, so it cannot be created
 * inside a job. Instead, new children are moved into a kill-on-close job as soon as they appear,
 * and nothing is loaded before that is done. From then on their children start inside the job.
 *
 * Chromium puts its sandboxed children in jobs of its own. Windows only accepts such a process in
 * another job when that job is empty, so a child that was already sandboxed gets its own.
 */

static HANDLE create_kill_on_close_job(void)
{
    HANDLE job = CreateJobObjectW(NULL, NULL);
    if (job == NULL) {
        return NULL;
    }
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {0};
    limits.BasicLimitInformation.LimitFlags =
        JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
    if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits,
                                 sizeof(limits))) {
        DWORD error = GetLastError();
        CloseHandle(job);
        SetLastError(error);
        return NULL;
    }
    return job;
}

static bool add_job(auth_session *session)
{
    if (session->job_count == MAX_JOBS) {
        SetLastError(ERROR_NOT_ENOUGH_QUOTA);
        return false;
    }
    HANDLE job = create_kill_on_close_job();
    if (job == NULL) {
        return false;
    }
    session->jobs[session->job_count++] = job;
    return true;
}

static bool is_contained(const auth_session *session, HANDLE process)
{
    for (size_t i = 0; i < session->job_count; i++) {
        BOOL inside = FALSE;
        if (IsProcessInJob(process, session->jobs[i], &inside) && inside) {
            return true;
        }
    }
    return false;
}

static bool has_exited(HANDLE process)
{
    return WaitForSingleObject(process, 0) == WAIT_OBJECT_0;
}

static ULONGLONG filetime_value(FILETIME time)
{
    return ((ULONGLONG)time.dwHighDateTime << 32) | time.dwLowDateTime;
}

/* True for a new process of this run. `not_before` guards against a reused parent id. */
static bool find_parent(const auth_session *session, const PROCESSENTRY32W *entry,
                        ULONGLONG *not_before)
{
    for (size_t i = 0; i < session->tracked_count; i++) {
        if (session->tracked[i].id == entry->th32ProcessID) {
            return false;
        }
    }
    if (entry->th32ParentProcessID == GetCurrentProcessId()) {
        *not_before = session->started;
        return _wcsicmp(entry->szExeFile, BROWSER_EXE) == 0;
    }
    for (size_t i = 0; i < session->tracked_count; i++) {
        if (session->tracked[i].id == entry->th32ParentProcessID) {
            *not_before = session->tracked[i].created;
            return true;
        }
    }
    return false;
}

static bool assign_to_job(auth_session *session, HANDLE process)
{
    if (AssignProcessToJobObject(session->jobs[0], process) || has_exited(process)) {
        return true;
    }
    return add_job(session) &&
           (AssignProcessToJobObject(session->jobs[session->job_count - 1], process) ||
            has_exited(process));
}

/* Returns false, with the last error set, when a process of this run could not be contained. */
static bool contain_process(auth_session *session, DWORD id, ULONGLONG not_before, bool *found)
{
    HANDLE process = OpenProcess(PROCESS_SET_QUOTA | PROCESS_TERMINATE |
                                     PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE,
                                 FALSE, id);
    if (process == NULL) {
        return GetLastError() == ERROR_INVALID_PARAMETER; /* It is already gone. */
    }
    FILETIME created;
    FILETIME unused;
    if (!GetProcessTimes(process, &created, &unused, &unused, &unused)) {
        DWORD error = GetLastError();
        CloseHandle(process);
        SetLastError(error);
        return false;
    }
    if (filetime_value(created) < not_before || is_contained(session, process)) {
        CloseHandle(process);
        return true;
    }
    if (session->tracked_count == MAX_TRACKED) {
        CloseHandle(process);
        SetLastError(ERROR_NOT_ENOUGH_QUOTA);
        return false;
    }
    /* Tracked before it is assigned, because it can already have children of its own. */
    session->tracked[session->tracked_count++] =
        (tracked_process){id, process, filetime_value(created)};
    *found = true;
    return assign_to_job(session, process);
}

static bool contain_new_processes(auth_session *session, bool *found)
{
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE) {
        return false;
    }
    bool ok = true;
    PROCESSENTRY32W entry = {0};
    entry.dwSize = sizeof(entry);
    BOOL more = Process32FirstW(snapshot, &entry);
    while (more && ok) {
        ULONGLONG not_before = 0;
        if (find_parent(session, &entry, &not_before)) {
            ok = contain_process(session, entry.th32ProcessID, not_before, found);
        }
        if (ok) {
            more = Process32NextW(snapshot, &entry);
        }
    }
    DWORD error = GetLastError();
    if (!more && error != ERROR_NO_MORE_FILES) {
        ok = false; /* A list that ended early can hide a process of this run. */
    }
    CloseHandle(snapshot);
    SetLastError(error);
    return ok;
}

/* Repeats until nothing new appears, which also finds children that started before their parent
 * was contained. Sets `any` when it found something. */
static bool contain_all_processes(auth_session *session, bool *any)
{
    bool found;
    do {
        found = false;
        if (!contain_new_processes(session, &found)) {
            return false;
        }
        *any = *any || found;
    } while (found);
    return true;
}

/* Returns false when a job could not be queried: `count` is then only a lower bound. */
static bool count_processes(const auth_session *session, uint32_t *count)
{
    bool complete = true;
    *count = 0;
    for (size_t i = 0; i < session->job_count; i++) {
        JOBOBJECT_BASIC_ACCOUNTING_INFORMATION info = {0};
        if (QueryInformationJobObject(session->jobs[i], JobObjectBasicAccountingInformation, &info,
                                      sizeof(info), NULL)) {
            *count += info.ActiveProcesses;
        } else {
            complete = false;
        }
    }
    for (size_t i = 0; i < session->tracked_count; i++) {
        HANDLE process = session->tracked[i].handle;
        if (!has_exited(process) && !is_contained(session, process)) {
            (*count)++; /* It could not be assigned to a job. */
        }
    }
    return complete;
}

/* ---- Events --------------------------------------------------------------------------- */

typedef struct completed_vtbl {
    UNKNOWN_METHODS(auth_handler);
    HRESULT(STDMETHODCALLTYPE *Invoke)(auth_handler *, HRESULT, void *created);
} completed_vtbl;
_Static_assert(offsetof(completed_vtbl, Invoke) == 3 * sizeof(void *),
               "completed_vtbl.Invoke slot 3");

typedef struct script_vtbl {
    UNKNOWN_METHODS(auth_handler);
    HRESULT(STDMETHODCALLTYPE *Invoke)(auth_handler *, HRESULT, LPCWSTR);
} script_vtbl;
_Static_assert(offsetof(script_vtbl, Invoke) == 3 * sizeof(void *), "script_vtbl.Invoke slot 3");

typedef struct event_vtbl {
    UNKNOWN_METHODS(auth_handler);
    HRESULT(STDMETHODCALLTYPE *Invoke)(auth_handler *, void *sender, void *args);
} event_vtbl;
_Static_assert(offsetof(event_vtbl, Invoke) == 3 * sizeof(void *), "event_vtbl.Invoke slot 3");

/* Outlives the session if WebView2 keeps a reference; `session` is then NULL. */
struct auth_handler {
    union {
        const completed_vtbl *completed;
        const event_vtbl *event;
        const script_vtbl *script;
    } vtbl;
    volatile LONG references;
    handler_kind kind;
    auth_session *session;
};

static HRESULT STDMETHODCALLTYPE handler_query_interface(auth_handler *handler, REFIID iid,
                                                         void **object)
{
    if (object == NULL) {
        return E_POINTER;
    }
    if (!IsEqualIID(iid, &IID_UNKNOWN) && !IsEqualIID(iid, &HANDLER_IIDS[handler->kind])) {
        *object = NULL;
        return E_NOINTERFACE;
    }
    InterlockedIncrement(&handler->references);
    *object = handler;
    return S_OK;
}

static ULONG STDMETHODCALLTYPE handler_add_ref(auth_handler *handler)
{
    return (ULONG)InterlockedIncrement(&handler->references);
}

static ULONG STDMETHODCALLTYPE handler_release(auth_handler *handler)
{
    LONG references = InterlockedDecrement(&handler->references);
    if (references == 0) {
        pc_free(handler);
    }
    return (ULONG)references;
}

static void free_com_string(wchar_t *text)
{
    if (text != NULL) {
        SecureZeroMemory(text, wcslen(text) * sizeof(*text)); /* It can be the callback. */
        CoTaskMemFree(text);
    }
}

/* Only for a cancelled callback URL or what was read from a verified page. */
static void capture_callback(auth_session *session, const wchar_t *text)
{
    if (sign_in_ended(session)) {
        return;
    }
    int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text, -1, NULL, 0, NULL, NULL);
    if (size <= 0) {
        finish_last_error(session);
        return;
    }
    if ((uint32_t)size > MAX_URL + 1) {
        finish(session, PC_ERR_TOO_LARGE, 0);
        return;
    }
    char *utf8 = pc_internal_alloc((size_t)size);
    if (utf8 == NULL) {
        finish(session, PC_ERR_OUT_OF_MEMORY, 0);
        return;
    }
    WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text, -1, utf8, size, NULL, NULL);
    auth_detail(session, "callback_received");
    session->result->callback_url = utf8;
    finish(session, PC_OK, 0);
}

/* Invoke lends us a JSON string literal, not a mutable or caller-owned COM string.
 * Decode to bounded UTF-16. WideCharToMultiByte rejects unpaired surrogates. */
static bool script_text(const wchar_t *json, wchar_t *text)
{
    if (json == NULL || *json++ != L'"') {
        return false;
    }
    size_t count = 0;
    while (*json != L'"') {
        wchar_t c = *json++;
        if (c < 0x20 || count == MAX_URL) {
            return false;
        }
        if (c == L'\\') {
            c = *json++;
            switch (c) {
            case L'"': case L'/': case L'\\': break;
            case L'b': c = L'\b'; break;
            case L'f': c = L'\f'; break;
            case L'n': c = L'\n'; break;
            case L'r': c = L'\r'; break;
            case L't': c = L'\t'; break;
            case L'u': {
                unsigned value = 0;
                for (int i = 0; i < 4; ++i) {
                    wchar_t digit = *json++;
                    value *= 16;
                    if (digit >= L'0' && digit <= L'9') {
                        value += (unsigned)(digit - L'0');
                    } else if (digit >= L'a' && digit <= L'f') {
                        value += (unsigned)(digit - L'a') + 10;
                    } else if (digit >= L'A' && digit <= L'F') {
                        value += (unsigned)(digit - L'A') + 10;
                    } else {
                        return false;
                    }
                }
                if (value == 0) {
                    return false;
                }
                c = (wchar_t)value;
                break;
            }
            default: return false;
            }
        }
        text[count++] = c;
    }
    text[count] = 0;
    return count != 0 && json[1] == 0;
}

static bool is_capture_page(const auth_session *session, const wchar_t *uri)
{
    if (session->options->capture == PC_WEBVIEW_CAPTURE_EA) {
        return wcscmp(session->callback_prefix, uri) == 0; /* Including the entire query. */
    }
    const wchar_t *other = session->rule->other_page;
    return url_is_callback(session->callback_prefix, uri) ||
           (other != NULL && url_is_callback(other, uri));
}

static bool on_capture_page(auth_session *session)
{
    wchar_t *source = NULL;
    wv_webview *webview = session->webview;
    HRESULT hr = webview->vtbl->get_Source(webview, &source);
    bool matches = SUCCEEDED(hr) && source != NULL && is_capture_page(session, source);
    free_com_string(source);
    return matches;
}

static HRESULT STDMETHODCALLTYPE on_script(auth_handler *handler, HRESULT hr, LPCWSTR json)
{
    auth_session *session = handler->session;
    if (session == NULL || session->closing || sign_in_ended(session)) {
        return S_OK;
    }
    wchar_t text[MAX_URL + 1];
    bool on_page = SUCCEEDED(hr) && session->reading && on_capture_page(session);
    if (on_page && script_text(json, text)) {
        capture_callback(session, text);
    } else {
        auth_detail(session, on_page ? "script_empty_or_invalid" : "script_failed_or_page_changed");
        if (FAILED(hr)) { auth_hresult(session, hr); }
        finish(session, PC_ERR_DENIED, 0);
    }
    SecureZeroMemory(text, sizeof(text));
    return S_OK;
}

/* A token of RFC 9110. Same rule as `is_cookie_header` in core/winshim/webview.blood. */
static bool is_cookie_name(const wchar_t *name)
{
    return name[0] != L'\0' &&
           name[wcsspn(name, L"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
                             L"!#$%&'*+-.^_`|~")] == L'\0';
}

/* The printable characters that cannot end a cookie or the header line. */
static bool is_cookie_value(const wchar_t *value)
{
    for (const wchar_t *c = value; *c != L'\0'; c++) {
        if (*c <= L' ' || *c > L'~' || *c == L';') {
            return false;
        }
    }
    return true;
}

/* Adds "name=value" to `header`, which has room for MAX_URL characters and a NUL. A cookie that
 * cannot be written in a header is left out. */
static pc_status append_cookie(wv_cookie *cookie, wchar_t *header, size_t *length)
{
    wchar_t *name = NULL;
    wchar_t *value = NULL;
    pc_status status = PC_OK;
    HRESULT hr = cookie->vtbl->get_Name(cookie, &name);
    if (SUCCEEDED(hr)) {
        hr = cookie->vtbl->get_Value(cookie, &value);
    }
    if (FAILED(hr) || name == NULL || value == NULL) {
        status = PC_ERR_OS;
    } else if (is_cookie_name(name) && is_cookie_value(value)) {
        size_t separator = *length == 0 ? 0 : 2;
        size_t name_length = wcslen(name);
        size_t value_length = wcslen(value);
        size_t room = MAX_URL - *length;
        if (name_length >= room || value_length >= room ||
            separator + name_length + 1 + value_length > room) {
            status = PC_ERR_TOO_LARGE;
        } else {
            wchar_t *end = header + *length;
            wmemcpy(end, L"; ", separator);
            end += separator;
            wmemcpy(end, name, name_length);
            end += name_length;
            *end++ = L'=';
            wmemcpy(end, value, value_length);
            end += value_length;
            *end = L'\0';
            *length = (size_t)(end - header);
        }
    }
    free_com_string(name);
    free_com_string(value);
    return status;
}

static HRESULT STDMETHODCALLTYPE on_cookies(auth_handler *handler, HRESULT hr, void *found)
{
    auth_session *session = handler->session;
    if (session == NULL || session->closing || sign_in_ended(session)) {
        return S_OK;
    }
    wv_cookie_list *cookies = found;
    UINT count = 0;
    if (FAILED(hr) || cookies == NULL || !session->reading || !on_capture_page(session) ||
        FAILED(hr = cookies->vtbl->get_Count(cookies, &count))) {
        auth_detail(session, "cookies_failed_or_page_changed");
        if (FAILED(hr)) { auth_hresult(session, hr); }
        finish(session, PC_ERR_DENIED, 0);
        return S_OK;
    }
    wchar_t header[MAX_URL + 1] = {0};
    size_t length = 0;
    pc_status status = PC_OK;
    for (UINT i = 0; i < count && status == PC_OK; i++) {
        wv_cookie *cookie = NULL;
        if (FAILED(cookies->vtbl->GetValueAtIndex(cookies, i, &cookie)) || cookie == NULL) {
            status = PC_ERR_OS;
        } else {
            status = append_cookie(cookie, header, &length);
            cookie->vtbl->Release(cookie);
        }
    }
    if (status == PC_OK && length > 0) {
        capture_callback(session, header);
    } else {
        auth_detail(session, status == PC_OK ? "cookies_empty" : "cookies_invalid");
        finish(session, status == PC_OK ? PC_ERR_DENIED : status, 0);
    }
    SecureZeroMemory(header, sizeof(header));
    return S_OK;
}

static bool extract_https_host(const wchar_t *uri, wchar_t *host, size_t cap)
{
    if (!starts_with(uri, L"https://")) {
        return false;
    }
    const wchar_t *p = uri + 8;
    size_t len = 0;
    while (*p != L'\0' && *p != L'/' && *p != L'?' && *p != L'#' && *p != L':') {
        wchar_t c = *p++;
        if (c == L'@' || c <= L' ' || c >= 0x7f || len + 1 >= cap) {
            return false;
        }
        if (c >= L'A' && c <= L'Z') {
            c = (wchar_t)(c - L'A' + L'a');
        }
        host[len++] = c;
    }
    if (len == 0 || host[0] == L'.' || host[len - 1] == L'.') {
        return false;
    }
    if (*p == L':') {
        p++;
        if (*p < L'0' || *p > L'9') {
            return false;
        }
        while (*p >= L'0' && *p <= L'9') {
            p++;
        }
        if (*p != L'\0' && *p != L'/' && *p != L'?' && *p != L'#') {
            return false;
        }
    }
    host[len] = L'\0';
    return true;
}

static bool extract_https_host_ascii(const char *uri, wchar_t *host, size_t cap)
{
    if (uri == NULL || strncmp(uri, "https://", 8) != 0) {
        return false;
    }
    const char *p = uri + 8;
    size_t len = 0;
    while (*p != '\0' && *p != '/' && *p != '?' && *p != '#' && *p != ':') {
        unsigned char c = (unsigned char)*p++;
        if (c == '@' || c <= ' ' || c >= 0x7f || len + 1 >= cap) {
            return false;
        }
        if (c >= 'A' && c <= 'Z') {
            c = (unsigned char)(c - 'A' + 'a');
        }
        host[len++] = (wchar_t)c;
    }
    if (len == 0 || host[0] == L'.' || host[len - 1] == L'.') {
        return false;
    }
    host[len] = L'\0';
    return true;
}

static bool host_matches_domain(const wchar_t *host, const wchar_t *domain)
{
    size_t hlen = wcslen(host);
    size_t dlen = wcslen(domain);
    if (hlen == dlen) {
        return wcscmp(host, domain) == 0;
    }
    return hlen > dlen && host[hlen - dlen - 1] == L'.' && wcscmp(host + hlen - dlen, domain) == 0;
}

static bool host_in_list(const wchar_t *host, const wchar_t *const *domains)
{
    for (size_t i = 0; domains[i] != NULL; i++) {
        if (host_matches_domain(host, domains[i])) {
            return true;
        }
    }
    return false;
}

/* Provider-specific top-level navigation allowlists, including legitimate federated IdPs. */
static const wchar_t *const NAV_XBOX[] = {
    L"live.com",          L"microsoftonline.com", L"microsoft.com", L"msauth.net",
    L"msftauth.net",      L"xbox.com",            L"xboxlive.com",  NULL,
};
static const wchar_t *const NAV_EA[] = {
    L"ea.com",
    L"origin.com",
    L"steampowered.com",
    L"steamcommunity.com",
    L"live.com",
    L"microsoftonline.com",
    L"microsoft.com",
    L"msauth.net",
    L"msftauth.net",
    L"sony.com",
    L"playstation.com",
    L"sonyentertainmentnetwork.com",
    L"accounts.google.com",
    L"appleid.apple.com",
    L"facebook.com",
    NULL,
};
static const wchar_t *const NAV_GOG[] = {
    L"gog.com", L"gog-statics.com", L"facebook.com", L"accounts.google.com", L"appleid.apple.com",
    NULL,
};
static const wchar_t *const NAV_EPIC[] = {
    L"epicgames.com",
    L"unrealengine.com",
    L"live.com",
    L"microsoftonline.com",
    L"microsoft.com",
    L"msauth.net",
    L"msftauth.net",
    L"sony.com",
    L"playstation.com",
    L"sonyentertainmentnetwork.com",
    L"nintendo.com",
    L"nintendo.net",
    L"steamcommunity.com",
    L"steampowered.com",
    L"accounts.google.com",
    L"appleid.apple.com",
    L"facebook.com",
    L"lego.com",
    L"my.disney.com",
    L"registerdisney.go.com",
    NULL,
};
static const wchar_t *const NAV_PLAYSTATION[] = {
    L"playstation.com", L"sony.com", L"sonyentertainmentnetwork.com", L"playstation.net", NULL,
};
static const wchar_t *const NAV_UBISOFT[] = {
    L"ubisoft.com",
    L"ubi.com",
    L"live.com",
    L"microsoftonline.com",
    L"microsoft.com",
    L"msauth.net",
    L"msftauth.net",
    L"sony.com",
    L"playstation.com",
    L"sonyentertainmentnetwork.com",
    L"facebook.com",
    L"twitch.tv",
    NULL,
};
static const wchar_t *const NAV_BATTLENET[] = {
    L"battle.net",
    L"blizzard.com",
    L"accounts.google.com",
    L"facebook.com",
    L"appleid.apple.com",
    L"live.com",
    L"microsoftonline.com",
    L"microsoft.com",
    L"msauth.net",
    L"msftauth.net",
    L"sony.com",
    L"playstation.com",
    L"sonyentertainmentnetwork.com",
    L"nintendo.com",
    L"nintendo.net",
    L"steamcommunity.com",
    L"steampowered.com",
    NULL,
};

static bool is_allowed_nav_host(const auth_session *session, const wchar_t *uri)
{
    wchar_t host[256];
    if (!extract_https_host(uri, host, ARRAYSIZE(host))) {
        return false;
    }
    if (session->options != NULL) {
        switch (session->options->capture) {
        case PC_WEBVIEW_CAPTURE_EA:
            return host_in_list(host, NAV_EA);
        case PC_WEBVIEW_CAPTURE_EPIC:
            return host_in_list(host, NAV_EPIC);
        case PC_WEBVIEW_CAPTURE_PLAYSTATION:
            return host_in_list(host, NAV_PLAYSTATION);
        case PC_WEBVIEW_CAPTURE_UBISOFT:
            return host_in_list(host, NAV_UBISOFT);
        case PC_WEBVIEW_CAPTURE_BATTLENET:
            return host_in_list(host, NAV_BATTLENET);
        case PC_WEBVIEW_CAPTURE_URL:
            break;
        }
        wchar_t start_host[256];
        if (extract_https_host_ascii(session->options->start_url, start_host,
                                     ARRAYSIZE(start_host))) {
            if (host_matches_domain(start_host, L"live.com")) {
                return host_in_list(host, NAV_XBOX);
            }
            if (host_matches_domain(start_host, L"ea.com")) {
                return host_in_list(host, NAV_EA);
            }
            if (host_matches_domain(start_host, L"gog.com")) {
                return host_in_list(host, NAV_GOG);
            }
            if (host_matches_domain(start_host, L"epicgames.com")) {
                return host_in_list(host, NAV_EPIC);
            }
            if (host_matches_domain(start_host, L"sony.com") ||
                host_matches_domain(start_host, L"playstation.com")) {
                return host_in_list(host, NAV_PLAYSTATION);
            }
            if (host_matches_domain(start_host, L"ubisoft.com")) {
                return host_in_list(host, NAV_UBISOFT);
            }
            if (host_matches_domain(start_host, L"battle.net")) {
                return host_in_list(host, NAV_BATTLENET);
            }
            if (wcscmp(host, start_host) == 0) {
                return true;
            }
        }
    }
    wchar_t cb_host[256];
    if (session->callback_prefix != NULL &&
        extract_https_host(session->callback_prefix, cb_host, ARRAYSIZE(cb_host))) {
        return wcscmp(host, cb_host) == 0;
    }
    return false;
}

static bool is_allowed_page(const auth_session *session, const wchar_t *uri, bool is_frame)
{
    if (wcscmp(uri, L"about:blank") == 0) {
        return true;
    }
    if (is_frame) {
        if (session->rule != NULL && session->rule->cancel_callback &&
            starts_with(uri, L"https://localhost")) {
            return false;
        }
        return starts_with(uri, L"https://") || starts_with(uri, L"about:") ||
               starts_with(uri, L"data:") || starts_with(uri, L"blob:");
    }
    return is_allowed_nav_host(session, uri);
}

static bool is_sony_account_page(const wchar_t *uri)
{
    return starts_with(uri, L"https://ca.account.sony.com/") ||
           starts_with(uri, L"https://my.account.sony.com/") ||
           starts_with(uri, L"https://io.playstation.com/");
}

/*
 * Follows the top-level page of a capture. Returns false when a navigation must not load.
 *
 * `pending_page` always describes the latest navigation: a page that redirects to the sign-in
 * instead of loading is not read. Redirects of one navigation keep its id.
 */
static bool follow_capture(auth_session *session, wv_navigation_args *args, const wchar_t *uri)
{
    const capture_rule *rule = session->rule;
    if (rule->landing != NULL && session->landing != LANDING_PASSED) {
        bool ea = session->options->capture == PC_WEBVIEW_CAPTURE_EA;
        bool account = ea ? (starts_with(uri, L"https://accounts.ea.com/") ||
                             starts_with(uri, L"https://signin.ea.com/"))
                          : is_sony_account_page(uri);
        if (ea && is_capture_page(session, uri)) {
            return false; /* Only the message loop may open the silent grant after landing. */
        }
        if (account) {
            session->visited_account = true;
        } else if (session->visited_account && (ea ? url_is_callback(rule->landing, uri)
                                                   : starts_with(uri, rule->landing))) {
            session->landing = LANDING_REACHED;
        }
        return session->landing == LANDING_AHEAD;
    }

    bool is_page = is_capture_page(session, uri);
    UINT64 id = 0;
    if (FAILED(args->vtbl->get_NavigationId(args, &id)) ||
        (rule->strict && (session->reading || (session->pending_page &&
                                               (!is_page || id != session->page_navigation))))) {
        auth_detail(session, "capture_navigation_changed");
        finish(session, PC_ERR_DENIED, 0);
        return false;
    }
    if (session->reading) {
        return false; /* The page that is being read stays. */
    }
    if (rule->landing != NULL && !is_page) {
        return false; /* Left over from the sign-in pages. */
    }
    session->pending_page = is_page;
    session->page_navigation = id;
    return true;
}

/*
 * A callback URL is cancelled everywhere. A page that has to be read loads only at top level. A
 * result is only taken from the top-level page, because a frame can be third-party content, which
 * must not be able to end the sign-in with a code of its own.
 */
static void on_navigation_starting(auth_session *session, wv_navigation_args *args, bool is_frame)
{
    wchar_t *uri = NULL;
    HRESULT hr = args->vtbl->get_Uri(args, &uri);
    bool known = SUCCEEDED(hr) && uri != NULL;
    bool is_callback = known && url_is_callback(session->callback_prefix, uri);
    bool cancel_callback = session->rule == NULL || session->rule->cancel_callback;
    bool is_result = is_callback && !is_frame && cancel_callback;
    bool allowed = !sign_in_ended(session) && /* Nothing loads any more after the end. */
                   known && is_allowed_page(session, uri, is_frame) && !is_result &&
                   !(is_callback && is_frame);
    if (!allowed && !is_frame && !is_result && !session->finished) {
        wchar_t host[224];
        auth_detail(session, "nav_blocked");
        if (known && extract_https_host(uri, host, ARRAYSIZE(host)) &&
            host[wcsspn(host, L"abcdefghijklmnopqrstuvwxyz0123456789.-")] == L'\0') {
            StringCchPrintfA(session->result->detail, sizeof(session->result->detail),
                             "nav_blocked host=%ls", host);
        } else if (FAILED(hr)) {
            auth_hresult(session, hr);
        }
    }
    if (allowed && !is_frame && !cancel_callback) {
        allowed = follow_capture(session, args, uri);
    }
    if (!allowed) {
        hr = args->vtbl->put_Cancel(args, TRUE);
        if (FAILED(hr)) {
            finish_hresult(session, hr); /* The code may have left, so it is not used. */
        } else if (is_result) {
            capture_callback(session, uri);
        }
    }
    free_com_string(uri);
}

/* The answer arrives in on_cookies(), also for cookies that scripts cannot see. */
static HRESULT request_cookies(auth_session *session)
{
    wv_webview *newer = NULL;
    wv_cookie_manager *manager = NULL;
    HRESULT hr = session->webview->vtbl->QueryInterface(session->webview, &IID_WEBVIEW_2,
                                                        (void **)&newer);
    if (FAILED(hr)) {
        return hr;
    }
    hr = newer->vtbl->get_CookieManager(newer, &manager);
    newer->vtbl->Release(newer);
    if (FAILED(hr) || manager == NULL) {
        return FAILED(hr) ? hr : E_POINTER;
    }
    hr = manager->vtbl->GetCookies(manager, session->rule->cookie_url,
                                   session->handlers[ON_COOKIES]);
    manager->vtbl->Release(manager);
    return hr;
}

/* Not from the event that cancelled the landing page: Navigate() could call back into it. */
static void open_capture_page(auth_session *session)
{
    session->landing = LANDING_PASSED;
    HRESULT hr = session->webview->vtbl->Navigate(session->webview, session->callback_prefix);
    if (FAILED(hr)) {
        finish_hresult(session, hr);
    }
}

/* The error page of Edge lets the user continue past a bad certificate, so stop before that. */
static void on_navigation_completed(auth_session *session, wv_navigated_args *args)
{
    int error = 0;
    if (SUCCEEDED(args->vtbl->get_WebErrorStatus(args, &error)) &&
        error >= WV_ERROR_CERTIFICATE_FIRST && error <= WV_ERROR_CERTIFICATE_LAST) {
        if (!session->finished) {
            StringCchPrintfA(session->result->detail, sizeof(session->result->detail),
                             "cert_error=%d", error);
        }
        finish(session, PC_ERR_TLS, 0);
    } else if (error != 0 && !session->finished && !session->pending_page &&
               strcmp(session->result->detail, "navigate") == 0) {
        /* A cancelled redirect must not replace the blocked host or a terminal reason. */
        StringCchPrintfA(session->result->detail, sizeof(session->result->detail),
                         "navigate web_error=%d", error);
    }
    if (session->closing || sign_in_ended(session) || !session->pending_page || session->reading) {
        return;
    }
    UINT64 id = 0;
    HRESULT hr = args->vtbl->get_NavigationId(args, &id);
    if (FAILED(hr)) {
        finish_hresult(session, hr);
        return;
    }
    if (id != session->page_navigation) {
        return; /* An older document completed while the page was loading. */
    }
    BOOL success = FALSE;
    if (FAILED(args->vtbl->get_IsSuccess(args, &success)) || !success || !on_capture_page(session)) {
        StringCchPrintfA(session->result->detail, sizeof(session->result->detail),
                         "capture_navigation_failed web_error=%d", error);
        finish(session, PC_ERR_DENIED, 0);
        return;
    }
    auth_detail(session, session->rule->script != NULL ? "script" : "cookies");
    session->reading = true;
    hr = session->rule->script != NULL
             ? session->webview->vtbl->ExecuteScript(session->webview, session->rule->script,
                                                     session->handlers[ON_SCRIPT])
             : request_cookies(session);
    if (FAILED(hr)) {
        finish_hresult(session, hr);
    }
}

/*
 * There is only one window: a popup opens in place of the current page. A popup to the callback is
 * dropped. A third-party frame can open one, so it must neither complete the sign-in nor become a
 * top-level navigation, which would complete it.
 */
static void on_new_window(auth_session *session, wv_new_window_args *args)
{
    HRESULT hr = args->vtbl->put_Handled(args, TRUE);
    if (FAILED(hr)) {
        finish_hresult(session, hr);
        return;
    }
    if (sign_in_ended(session) || session->rule != NULL) {
        return; /* Never promote a popup to the page that is read. */
    }
    wchar_t *uri = NULL;
    if (SUCCEEDED(args->vtbl->get_Uri(args, &uri)) && uri != NULL) {
        if (!url_is_callback(session->callback_prefix, uri) && is_allowed_nav_host(session, uri)) {
            session->webview->vtbl->Navigate(session->webview, uri);
        }
    }
    free_com_string(uri);
}

static void on_process_failed(auth_session *session, wv_process_failed_args *args)
{
    int kind = WV_FAILED_BROWSER_EXITED;
    args->vtbl->get_ProcessFailedKind(args, &kind);
    if (kind == WV_FAILED_BROWSER_EXITED) {
        auth_detail(session, "browser_process_failed");
        finish(session, PC_ERR_OS, ERROR_PROCESS_ABORTED);
    }
}

static HRESULT STDMETHODCALLTYPE handler_on_event(auth_handler *handler, void *sender, void *args)
{
    (void)sender;
    auth_session *session = handler->session;
    if (session == NULL || args == NULL) {
        return S_OK;
    }
    switch (handler->kind) {
    case ON_NAVIGATION_STARTING:
        on_navigation_starting(session, args, false);
        break;
    case ON_FRAME_NAVIGATION_STARTING:
        on_navigation_starting(session, args, true);
        break;
    case ON_NAVIGATION_COMPLETED:
        on_navigation_completed(session, args);
        break;
    case ON_NEW_WINDOW:
        on_new_window(session, args);
        break;
    case ON_PERMISSION: {
        wv_permission_args *permission = args;
        permission->vtbl->put_State(permission, WV_PERMISSION_DENY);
        break;
    }
    case ON_PROCESS_FAILED:
        on_process_failed(session, args);
        break;
    case ON_DOWNLOAD: {
        wv_download_args *download = args;
        download->vtbl->put_Cancel(download, TRUE);
        break;
    }
    case ON_EXTERNAL_SCHEME: {
        wv_external_scheme_args *external = args;
        external->vtbl->put_Cancel(external, TRUE);
        break;
    }
    default:
        break;
    }
    return S_OK;
}

static HRESULT STDMETHODCALLTYPE handler_on_completed(auth_handler *handler, HRESULT error,
                                                      void *created);

static const completed_vtbl COMPLETED_VTBL = {handler_query_interface, handler_add_ref,
                                              handler_release, handler_on_completed};
static const script_vtbl SCRIPT_VTBL = {handler_query_interface, handler_add_ref,
                                        handler_release, on_script};
static const completed_vtbl COOKIES_VTBL = {handler_query_interface, handler_add_ref,
                                            handler_release, on_cookies};
static const event_vtbl EVENT_VTBL = {handler_query_interface, handler_add_ref, handler_release,
                                      handler_on_event};

static bool create_handlers(auth_session *session)
{
    for (int kind = 0; kind < HANDLER_KINDS; kind++) {
        auth_handler *handler = pc_internal_alloc(sizeof(*handler));
        if (handler == NULL) {
            return false;
        }
        if (kind == ON_ENVIRONMENT_CREATED || kind == ON_CONTROLLER_CREATED) {
            handler->vtbl.completed = &COMPLETED_VTBL;
        } else if (kind == ON_SCRIPT) {
            handler->vtbl.script = &SCRIPT_VTBL;
        } else if (kind == ON_COOKIES) {
            handler->vtbl.completed = &COOKIES_VTBL;
        } else {
            handler->vtbl.event = &EVENT_VTBL;
        }
        handler->references = 1;
        handler->kind = (handler_kind)kind;
        handler->session = session;
        session->handlers[kind] = handler;
    }
    return true;
}

static void release_handlers(auth_session *session)
{
    for (int kind = 0; kind < HANDLER_KINDS; kind++) {
        auth_handler *handler = session->handlers[kind];
        if (handler != NULL) {
            handler->session = NULL;
            handler_release(handler);
            session->handlers[kind] = NULL;
        }
    }
}

/* ---- Browser setup -------------------------------------------------------------------- */

static bool is_plain_directory(DWORD attributes)
{
    return (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ==
           FILE_ATTRIBUTE_DIRECTORY;
}

/* Opens the entry itself: a junction or symbolic link at the end of `path` is not followed. */
static HANDLE open_entry(const wchar_t *path, DWORD access, DWORD share, file_identity *identity,
                         DWORD *attributes)
{
    HANDLE entry = CreateFileW(path, access, share, NULL, OPEN_EXISTING,
                               FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (entry == INVALID_HANDLE_VALUE) {
        return entry;
    }
    BY_HANDLE_FILE_INFORMATION info;
    if (!GetFileInformationByHandle(entry, &info)) {
        DWORD error = GetLastError();
        CloseHandle(entry);
        SetLastError(error);
        return INVALID_HANDLE_VALUE;
    }
    *identity = (file_identity){info.dwVolumeSerialNumber,
                                ((ULONGLONG)info.nFileIndexHigh << 32) | info.nFileIndexLow};
    *attributes = info.dwFileAttributes;
    return entry;
}

static bool is_same_file(file_identity a, file_identity b)
{
    return a.volume == b.volume && a.index == b.index;
}

/* False for a link, and for anything that cannot be opened. */
static bool read_directory_identity(const wchar_t *path, file_identity *identity)
{
    DWORD attributes = 0;
    HANDLE directory =
        open_entry(path, FILE_READ_ATTRIBUTES,
                   FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, identity, &attributes);
    if (directory == INVALID_HANDLE_VALUE) {
        return false;
    }
    CloseHandle(directory);
    if (!is_plain_directory(attributes)) {
        SetLastError(ERROR_DIRECTORY);
        return false;
    }
    return true;
}

/*
 * WEBVIEW2_USER_DATA_FOLDER and a group policy can both replace the folder that was asked for.
 * That profile would neither be private to this run nor be deleted, so refuse it.
 */
static pc_status check_profile(auth_session *session, uint32_t *os_error)
{
    wv_environment *environment = NULL;
    wchar_t *folder = NULL;
    HRESULT hr = session->environment->vtbl->QueryInterface(session->environment,
                                                            &IID_ENVIRONMENT_7,
                                                            (void **)&environment);
    if (SUCCEEDED(hr)) {
        hr = environment->vtbl->get_UserDataFolder(environment, &folder);
        environment->vtbl->Release(environment);
    }
    if (FAILED(hr) || folder == NULL) {
        *os_error = (uint32_t)hr;
        return PC_ERR_UNSUPPORTED; /* The runtime is too old to tell. */
    }
    /* Compares the directories and not the text, because %TEMP% can be a short 8.3 path. */
    file_identity identity;
    bool same = read_directory_identity(folder, &identity) &&
                is_same_file(identity, session->profile_identity);
    free_com_string(folder);
    return same ? PC_OK : PC_ERR_DENIED;
}

/* The launcher flow must not start with the default Edge user agent. */
static HRESULT set_user_agent(wv_settings *settings, const wchar_t *user_agent)
{
    wv_settings *newer = NULL;
    HRESULT hr = settings->vtbl->QueryInterface(settings, &IID_SETTINGS_2, (void **)&newer);
    if (FAILED(hr) || newer == NULL) {
        return FAILED(hr) ? hr : E_POINTER;
    }
    hr = newer->vtbl->put_UserAgent(newer, user_agent);
    newer->vtbl->Release(newer);
    return hr;
}

static HRESULT restrict_settings(wv_webview *webview, const capture_rule *rule)
{
    wv_settings *settings = NULL;
    HRESULT hr = webview->vtbl->get_Settings(webview, &settings);
    if (FAILED(hr)) {
        return hr;
    }
    const wv_put_setting disabled[] = {
        settings->vtbl->put_IsWebMessageEnabled,
        settings->vtbl->put_AreDefaultScriptDialogsEnabled,
        settings->vtbl->put_AreDevToolsEnabled,
        settings->vtbl->put_AreDefaultContextMenusEnabled,
        settings->vtbl->put_AreHostObjectsAllowed,
    };
    for (size_t i = 0; i < ARRAYSIZE(disabled) && SUCCEEDED(hr); i++) {
        hr = disabled[i](settings, FALSE);
    }
    if (SUCCEEDED(hr) && rule != NULL && rule->user_agent != NULL) {
        hr = set_user_agent(settings, rule->user_agent);
    }
    settings->vtbl->Release(settings);
    return hr;
}

static HRESULT add_handlers(auth_session *session)
{
    wv_webview *webview = session->webview;
    const struct {
        wv_add_handler add;
        handler_kind kind;
    } events[] = {
        {webview->vtbl->add_NavigationStarting, ON_NAVIGATION_STARTING},
        {webview->vtbl->add_FrameNavigationStarting, ON_FRAME_NAVIGATION_STARTING},
        {webview->vtbl->add_NavigationCompleted, ON_NAVIGATION_COMPLETED},
        {webview->vtbl->add_NewWindowRequested, ON_NEW_WINDOW},
        {webview->vtbl->add_PermissionRequested, ON_PERMISSION},
        {webview->vtbl->add_ProcessFailed, ON_PROCESS_FAILED},
    };
    int64_t token = 0; /* Handlers stay until the browser closes, so tokens are not needed. */
    for (size_t i = 0; i < ARRAYSIZE(events); i++) {
        HRESULT hr = events[i].add(webview, session->handlers[events[i].kind], &token);
        if (FAILED(hr)) {
            return hr;
        }
    }

    wv_webview *newer = NULL;
    HRESULT hr = webview->vtbl->QueryInterface(webview, &IID_WEBVIEW_4, (void **)&newer);
    if (FAILED(hr)) {
        return hr;
    }
    hr = newer->vtbl->add_DownloadStarting(newer, session->handlers[ON_DOWNLOAD], &token);
    newer->vtbl->Release(newer);
    if (FAILED(hr)) {
        return hr;
    }
    /* A second barrier. Older runtimes only have the one in on_navigation_starting(). */
    if (SUCCEEDED(webview->vtbl->QueryInterface(webview, &IID_WEBVIEW_18, (void **)&newer))) {
        hr = newer->vtbl->add_LaunchingExternalUriScheme(
            newer, session->handlers[ON_EXTERNAL_SCHEME], &token);
        newer->vtbl->Release(newer);
    }
    return hr;
}

/* Both the sweep and WebView2's own answer must agree that the browser is in a job. */
static bool contain_browser(auth_session *session)
{
    bool any = false;
    UINT32 id = 0;
    if (!contain_all_processes(session, &any)) {
        finish_last_error(session);
        return false;
    }
    HRESULT hr = session->webview->vtbl->get_BrowserProcessId(session->webview, &id);
    if (FAILED(hr)) {
        finish_hresult(session, hr);
        return false;
    }
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, id);
    if (process == NULL) {
        finish_last_error(session);
        return false;
    }
    bool contained = is_contained(session, process);
    CloseHandle(process);
    if (!contained) {
        auth_detail(session, "containment_failed");
        finish(session, PC_ERR_DENIED, 0);
    }
    return contained;
}

static void resize_browser(auth_session *session)
{
    RECT bounds;
    if (session->controller != NULL && GetClientRect(session->window, &bounds)) {
        session->controller->vtbl->put_Bounds(session->controller, bounds);
    }
}

static void start_sign_in(auth_session *session)
{
    HRESULT hr =
        session->controller->vtbl->get_CoreWebView2(session->controller, &session->webview);
    if (FAILED(hr) || session->webview == NULL) {
        finish_hresult(session, FAILED(hr) ? hr : E_POINTER);
        return;
    }
    if (!contain_browser(session)) {
        return;
    }
    auth_detail(session, "restrict_settings");
    hr = restrict_settings(session->webview, session->rule);
    if (SUCCEEDED(hr)) {
        auth_detail(session, "add_handlers");
        hr = add_handlers(session);
    }
    if (SUCCEEDED(hr)) {
        resize_browser(session);
        auth_detail(session, "navigate");
        hr = session->webview->vtbl->Navigate(session->webview, session->start_url);
    }
    if (FAILED(hr)) {
        finish_hresult(session, hr);
        return;
    }
    ShowWindow(session->window, SW_SHOWNORMAL);
    UpdateWindow(session->window);
    session->controller->vtbl->put_IsVisible(session->controller, TRUE);
    resize_browser(session);
    session->controller->vtbl->MoveFocus(session->controller, WV_FOCUS_PROGRAMMATIC);
}

static void on_environment_created(auth_session *session, wv_environment *environment)
{
    environment->vtbl->AddRef(environment);
    session->environment = environment;
    uint32_t error = 0;
    auth_detail(session, "check_profile");
    pc_status status = check_profile(session, &error);
    if (status != PC_OK) {
        finish(session, status, error);
        return;
    }
    session->creating = true;
    auth_detail(session, "create_controller");
    HRESULT hr = environment->vtbl->CreateCoreWebView2Controller(
        environment, session->window, session->handlers[ON_CONTROLLER_CREATED]);
    if (FAILED(hr)) {
        session->creating = false;
        finish_hresult(session, hr);
    }
}

/* The caller owns `controller`. The extra reference only keeps it alive during Close(). */
static void close_unwanted_controller(wv_controller *controller)
{
    controller->vtbl->AddRef(controller);
    controller->vtbl->Close(controller);
    controller->vtbl->Release(controller);
}

static HRESULT STDMETHODCALLTYPE handler_on_completed(auth_handler *handler, HRESULT error,
                                                      void *created)
{
    auth_session *session = handler->session;
    bool succeeded = SUCCEEDED(error) && created != NULL;
    if (session != NULL) {
        session->creating = false;
    }
    if (session == NULL || session->closing || sign_in_ended(session)) {
        /* Too late. An environment has no Close(), and WebView2 releases it after this call. */
        if (succeeded && handler->kind == ON_CONTROLLER_CREATED) {
            close_unwanted_controller(created);
        }
        return S_OK;
    }
    if (!succeeded) {
        finish_hresult(session, FAILED(error) ? error : E_POINTER);
    } else if (handler->kind == ON_CONTROLLER_CREATED) {
        session->controller = created;
        session->controller->vtbl->AddRef(session->controller);
        start_sign_in(session);
    } else {
        on_environment_created(session, created);
    }
    return S_OK;
}

/* Only the application directory and System32: the current directory could hold a fake DLL. */
static HMODULE load_loader(void)
{
    return LoadLibraryExW(L"WebView2Loader.dll", NULL,
                          LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
}

/* The generic function pointer type keeps -Wcast-function-type quiet. */
static void (*find_export(HMODULE library, const char *name))(void)
{
    return (void (*)(void))GetProcAddress(library, name);
}

static bool runtime_is_installed(HMODULE loader)
{
    wv_get_version_fn get_version =
        (wv_get_version_fn)find_export(loader, "GetAvailableCoreWebView2BrowserVersionString");
    wchar_t *version = NULL;
    bool installed =
        get_version != NULL && SUCCEEDED(get_version(NULL, &version)) && version != NULL;
    CoTaskMemFree(version);
    return installed;
}

bool pc_webview_is_available(void)
{
    HMODULE loader = load_loader();
    if (loader == NULL) {
        return false;
    }
    bool available = runtime_is_installed(loader);
    FreeLibrary(loader);
    return available;
}

/*
 * After an abandoned creation, WebView2 can still call into the loader, so its code must stay
 * mapped. Pinning does that once per process, however often it happens, and lets every session
 * release exactly the reference that it took.
 */
static void release_loader(auth_session *session)
{
    HMODULE pinned = NULL;
    if (session->loader == NULL) {
        return;
    }
    if (!session->creating ||
        GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_PIN | GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
                           (LPCWSTR)(const void *)session->loader, &pinned)) {
        FreeLibrary(session->loader);
    }
    session->loader = NULL;
}

static void create_environment(auth_session *session)
{
    wv_create_environment_fn create = (wv_create_environment_fn)find_export(
        session->loader, "CreateCoreWebView2EnvironmentWithOptions");
    if (create == NULL) {
        DWORD error = GetLastError();
        auth_detail(session, "loader_export_missing");
        finish(session, PC_ERR_NOT_FOUND, error);
        return;
    }
    session->creating = true;
    HRESULT hr =
        create(NULL, session->profile, NULL, session->handlers[ON_ENVIRONMENT_CREATED]);
    if (FAILED(hr)) {
        session->creating = false;
        finish_hresult(session, hr);
    }
}

/* ---- Temporary profile ---------------------------------------------------------------- */

/*
 * Another program can replace a directory with a junction at any moment, so a path that was
 * checked before says nothing about what the same path opens later. Everything here therefore
 * works on open handles: a directory is listed through its own handle, each entry has to be the
 * file that this listing named, and what gets deleted is the handle that passed the check.
 */

#define LISTING_BYTES 16384u

static bool delete_contents(HANDLE directory, DWORD volume, const wchar_t *path);

static bool delete_by_handle(HANDLE entry, DWORD attributes)
{
    if ((attributes & FILE_ATTRIBUTE_READONLY) != 0) {
        FILE_BASIC_INFO basic = {0}; /* Zero times mean "do not change". */
        basic.FileAttributes = FILE_ATTRIBUTE_NORMAL;
        SetFileInformationByHandle(entry, FileBasicInfo, &basic, sizeof(basic));
    }
    FILE_DISPOSITION_INFO disposition = {TRUE};
    return SetFileInformationByHandle(entry, FileDispositionInfo, &disposition,
                                      sizeof(disposition)) != 0;
}

/*
 * Deletes one entry if it is still `expected`. NULL accepts any directory that is not a link. A
 * junction or symbolic link is deleted itself: its target is never listed.
 */
static bool delete_entry(const wchar_t *path, const file_identity *expected, bool is_directory)
{
    DWORD access = DELETE | FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES;
    DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE;
    if (is_directory) {
        access |= FILE_LIST_DIRECTORY; /* Not shared for deletion: it stays put. */
    } else {
        share |= FILE_SHARE_DELETE;
    }
    file_identity identity;
    DWORD attributes = 0;
    HANDLE entry = open_entry(path, access, share, &identity, &attributes);
    if (entry == INVALID_HANDLE_VALUE) {
        return false;
    }
    bool plain = is_plain_directory(attributes);
    bool ok = expected != NULL ? is_same_file(identity, *expected) : plain;
    if (ok && plain) {
        ok = delete_contents(entry, identity.volume, path);
    }
    ok = ok && delete_by_handle(entry, attributes);
    CloseHandle(entry);
    return ok;
}

static bool delete_listed(const FILE_ID_BOTH_DIR_INFO *listed, DWORD volume,
                          const wchar_t *directory)
{
    size_t length = listed->FileNameLength / sizeof(wchar_t);
    if ((length == 1 && listed->FileName[0] == L'.') ||
        (length == 2 && listed->FileName[0] == L'.' && listed->FileName[1] == L'.')) {
        return true;
    }
    size_t capacity = wcslen(directory) + length + 2;
    wchar_t *path = pc_internal_alloc(capacity * sizeof(*path));
    if (path == NULL) {
        return false;
    }
    file_identity expected = {volume, (ULONGLONG)listed->FileId.QuadPart};
    /* The listed name has no final NUL. */
    bool ok = SUCCEEDED(StringCchPrintfW(path, capacity, L"%ls\\%.*ls", directory, (int)length,
                                         listed->FileName)) &&
              delete_entry(path, &expected, is_plain_directory(listed->FileAttributes));
    pc_free(path);
    return ok;
}

/* Continues after a failure, so that a single locked file leaves as little as possible behind. */
static bool delete_contents(HANDLE directory, DWORD volume, const wchar_t *path)
{
    BYTE *listing = pc_internal_alloc(LISTING_BYTES);
    if (listing == NULL) {
        return false;
    }
    bool ok = true;
    while (GetFileInformationByHandleEx(directory, FileIdBothDirectoryInfo, listing,
                                        LISTING_BYTES)) {
        const BYTE *next = listing;
        const FILE_ID_BOTH_DIR_INFO *listed;
        do {
            listed = (const FILE_ID_BOTH_DIR_INFO *)(const void *)next;
            ok = delete_listed(listed, volume, path) && ok;
            next += listed->NextEntryOffset;
        } while (listed->NextEntryOffset != 0);
    }
    ok = GetLastError() == ERROR_NO_MORE_FILES && ok;
    pc_free(listing);
    return ok;
}

static bool process_is_running(DWORD id)
{
    HANDLE process = OpenProcess(SYNCHRONIZE, FALSE, id);
    if (process == NULL) {
        return GetLastError() != ERROR_INVALID_PARAMETER; /* When in doubt, it is running. */
    }
    bool running = !has_exited(process);
    CloseHandle(process);
    return running;
}

/* Reads the process id from an exact "PlayCaddyWebView2-<pid>-<seq>" name. */
static bool parse_profile_name(const wchar_t *name, DWORD *process_id)
{
    /* The search pattern also matches short 8.3 names, so check the prefix before skipping it. */
    if (!starts_with(name, PROFILE_PREFIX)) {
        return false;
    }
    const wchar_t *digits = name + wcslen(PROFILE_PREFIX);
    size_t pid_length = wcsspn(digits, L"0123456789");
    if (pid_length == 0 || pid_length > 10 || digits[pid_length] != L'-') {
        return false;
    }
    const wchar_t *sequence = digits + pid_length + 1;
    size_t sequence_length = wcsspn(sequence, L"0123456789");
    *process_id = wcstoul(digits, NULL, 10);
    return sequence_length > 0 && sequence[sequence_length] == L'\0';
}

/*
 * Deletes profiles that a crash or a locked file left behind, because they hold store cookies.
 * Only one sign-in runs at a time, so an older profile of this same process is stale as well.
 */
static void delete_stale_profiles(const wchar_t *temp)
{
    wchar_t path[MAX_PATH * 2];
    if (FAILED(StringCchPrintfW(path, ARRAYSIZE(path), L"%ls" PROFILE_PREFIX L"*", temp))) {
        return;
    }
    WIN32_FIND_DATAW entry;
    HANDLE find = FindFirstFileW(path, &entry);
    if (find == INVALID_HANDLE_VALUE) {
        return;
    }
    do {
        DWORD owner = 0;
        if (is_plain_directory(entry.dwFileAttributes) &&
            parse_profile_name(entry.cFileName, &owner) &&
            (owner == GetCurrentProcessId() || !process_is_running(owner)) &&
            SUCCEEDED(StringCchPrintfW(path, ARRAYSIZE(path), L"%ls%ls", temp, entry.cFileName))) {
            delete_entry(path, NULL, true);
        }
    } while (FindNextFileW(find, &entry));
    FindClose(find);
}

static pc_status set_profile_path(auth_session *session, const wchar_t *path)
{
    char utf8[MAX_PATH * 6];
    if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, path, -1, utf8, sizeof(utf8), NULL,
                            NULL) <= 0) {
        pc_internal_set_error(session->os_error, GetLastError());
        return PC_ERR_OS;
    }
    pc_status status =
        pc_internal_full_path(utf8, false, &session->profile, session->os_error);
    if (status == PC_OK) {
        status =
            pc_internal_full_path(utf8, true, &session->profile_extended, session->os_error);
    }
    return status;
}

/* An existing directory is never used: another program could have prepared its content. */
static pc_status create_profile(auth_session *session)
{
    wchar_t temp[MAX_PATH + 1];
    DWORD length = GetTempPathW(ARRAYSIZE(temp), temp); /* Ends with a backslash. */
    if (length == 0 || length >= ARRAYSIZE(temp)) {
        pc_internal_set_error(session->os_error, GetLastError());
        return PC_ERR_OS;
    }
    delete_stale_profiles(temp);

    for (int attempt = 0; attempt < 16; attempt++) {
        wchar_t path[MAX_PATH * 2];
        if (FAILED(StringCchPrintfW(path, ARRAYSIZE(path), L"%ls" PROFILE_PREFIX L"%lu-%lu", temp,
                                    GetCurrentProcessId(),
                                    (unsigned long)InterlockedIncrement(&profile_sequence)))) {
            return PC_ERR_OS;
        }
        pc_status status = set_profile_path(session, path);
        if (status == PC_OK && CreateDirectoryW(session->profile_extended, NULL)) {
            session->result->profile_deleted = false;
            if (read_directory_identity(session->profile_extended, &session->profile_identity)) {
                return PC_OK;
            }
            pc_internal_set_error(session->os_error, GetLastError());
            return PC_ERR_OS; /* Teardown leaves it alone, because it is no longer known. */
        }
        DWORD error = GetLastError();
        pc_free(session->profile);
        pc_free(session->profile_extended);
        session->profile = NULL;
        session->profile_extended = NULL;
        if (status != PC_OK) {
            return status;
        }
        if (error != ERROR_ALREADY_EXISTS) {
            pc_internal_set_error(session->os_error, error);
            return PC_ERR_OS;
        }
    }
    return PC_ERR_ALREADY_EXISTS;
}

/* Windows can keep files of a process that just ended open for a moment. */
static void delete_profile(auth_session *session)
{
    ULONGLONG deadline = GetTickCount64() + PROFILE_DELETE_MS;
    while (!session->result->profile_deleted) {
        session->result->profile_deleted =
            delete_entry(session->profile_extended, &session->profile_identity, true);
        if (session->result->profile_deleted || GetTickCount64() >= deadline) {
            return;
        }
        Sleep(WAIT_SLICE_MS);
    }
}

/* ---- Window --------------------------------------------------------------------------- */

static LRESULT CALLBACK window_procedure(HWND window, UINT message, WPARAM wparam, LPARAM lparam)
{
    if (message == WM_NCCREATE) {
        const CREATESTRUCTW *create = (const CREATESTRUCTW *)lparam;
        SetWindowLongPtrW(window, GWLP_USERDATA, (LONG_PTR)create->lpCreateParams);
        return DefWindowProcW(window, message, wparam, lparam);
    }
    auth_session *session = (auth_session *)GetWindowLongPtrW(window, GWLP_USERDATA);
    if (session == NULL) {
        return DefWindowProcW(window, message, wparam, lparam);
    }
    switch (message) {
    case WM_CLOSE:
        finish(session, PC_ERR_CLOSED, 0); /* Teardown destroys the window. */
        return 0;
    case WM_SIZE:
        resize_browser(session);
        return 0;
    case WM_MOVE:
        if (session->controller != NULL) {
            session->controller->vtbl->NotifyParentWindowPositionChanged(session->controller);
        }
        return 0;
    case WM_SETFOCUS:
        if (session->controller != NULL) {
            session->controller->vtbl->MoveFocus(session->controller, WV_FOCUS_PROGRAMMATIC);
        }
        return 0;
    case WM_DPICHANGED: {
        const RECT *area = (const RECT *)lparam;
        SetWindowPos(window, NULL, area->left, area->top, area->right - area->left,
                     area->bottom - area->top, SWP_NOZORDER | SWP_NOACTIVATE);
        return 0;
    }
    default:
        return DefWindowProcW(window, message, wparam, lparam);
    }
}

static LONG smaller(LONG a, LONG b)
{
    return a < b ? a : b;
}

/* Applies the logical size at the DPI of the window's monitor and centers it there. */
static void place_window(HWND window, uint32_t width, uint32_t height)
{
    UINT dpi = GetDpiForWindow(window);
    MONITORINFO monitor = {0};
    monitor.cbSize = sizeof(monitor);
    if (dpi == 0 ||
        !GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor)) {
        return;
    }
    RECT frame = {0, 0, MulDiv((int)width, (int)dpi, USER_DEFAULT_SCREEN_DPI),
                  MulDiv((int)height, (int)dpi, USER_DEFAULT_SCREEN_DPI)};
    AdjustWindowRectExForDpi(&frame, WS_OVERLAPPEDWINDOW, FALSE, 0, dpi);
    LONG work_width = monitor.rcWork.right - monitor.rcWork.left;
    LONG work_height = monitor.rcWork.bottom - monitor.rcWork.top;
    LONG outer_width = smaller(frame.right - frame.left, work_width);
    LONG outer_height = smaller(frame.bottom - frame.top, work_height);
    SetWindowPos(window, NULL, monitor.rcWork.left + (work_width - outer_width) / 2,
                 monitor.rcWork.top + (work_height - outer_height) / 2, outer_width, outer_height,
                 SWP_NOZORDER | SWP_NOACTIVATE);
}

/* The window stays hidden until the browser is contained and has started to navigate. */
static bool create_window(auth_session *session)
{
    WNDCLASSEXW window_class = {0};
    window_class.cbSize = sizeof(window_class);
    window_class.lpfnWndProc = window_procedure;
    window_class.hInstance = GetModuleHandleW(NULL);
    window_class.hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW);
    window_class.hbrBackground = (HBRUSH)GetStockObject(BLACK_BRUSH);
    window_class.lpszClassName = WINDOW_CLASS;
    if (RegisterClassExW(&window_class) == 0 && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        return false;
    }
    session->window = CreateWindowExW(0, WINDOW_CLASS, session->title, WS_OVERLAPPEDWINDOW,
                                      CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT,
                                      NULL, NULL, window_class.hInstance, session);
    if (session->window == NULL) {
        return false;
    }
    const pc_webview_auth_options *options = session->options;
    place_window(session->window, options->width != 0 ? options->width : DEFAULT_WIDTH,
                 options->height != 0 ? options->height : DEFAULT_HEIGHT);
    return true;
}

/* ---- Flow ----------------------------------------------------------------------------- */

static void pump_messages(uint32_t wait_ms)
{
    MsgWaitForMultipleObjectsEx(0, NULL, wait_ms, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
    MSG message;
    while (PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
}

/* Between the request for a controller and its callback, the browser process appears. */
static bool is_launching(const auth_session *session)
{
    return session->creating && session->environment != NULL;
}

/* Unlike pump_messages(), leaves the queue alone as soon as the sign-in ended or was cancelled. */
static void pump_sign_in(auth_session *session, uint32_t wait_ms)
{
    MsgWaitForMultipleObjectsEx(0, NULL, wait_ms, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
    MSG message;
    while (!sign_in_ended(session) && PeekMessageW(&message, NULL, 0, 0, PM_REMOVE)) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
}

static void wait_for_sign_in(auth_session *session)
{
    uint32_t timeout =
        session->options->timeout_ms != 0 ? session->options->timeout_ms : DEFAULT_TIMEOUT_MS;
    ULONGLONG deadline = GetTickCount64() + timeout;
    while (!sign_in_ended(session)) {
        pump_sign_in(session, is_launching(session) ? LAUNCH_SLICE_MS : WAIT_SLICE_MS);
        if (!session->finished && session->landing == LANDING_REACHED) {
            open_capture_page(session);
        }
        bool any = false;
        if (is_launching(session) && !contain_all_processes(session, &any)) {
            finish_last_error(session);
        } else if (GetTickCount64() >= deadline) {
            finish(session, PC_ERR_TIMEOUT, 0);
        }
    }
}

/* A controller that arrives now is closed by handler_on_completed(). */
static void wait_for_creation(auth_session *session)
{
    ULONGLONG deadline = GetTickCount64() + CREATION_DRAIN_MS;
    while (session->creating && GetTickCount64() < deadline) {
        bool any = false;
        contain_all_processes(session, &any);
        pump_messages(LAUNCH_SLICE_MS);
    }
}

static void close_browser(auth_session *session)
{
    if (session->webview != NULL) {
        session->webview->vtbl->Release(session->webview);
        session->webview = NULL;
    }
    if (session->controller != NULL) {
        session->controller->vtbl->Close(session->controller);
        session->controller->vtbl->Release(session->controller);
        session->controller = NULL;
    }
    if (session->environment != NULL) {
        session->environment->vtbl->Release(session->environment);
        session->environment = NULL;
    }
}

static void wait_for_exit(const auth_session *session, uint32_t wait_ms)
{
    ULONGLONG deadline = GetTickCount64() + wait_ms;
    uint32_t count = 0;
    while ((!count_processes(session, &count) || count > 0) && GetTickCount64() < deadline) {
        pump_messages(LAUNCH_SLICE_MS);
    }
}

static void kill_processes(const auth_session *session)
{
    for (size_t i = 0; i < session->job_count; i++) {
        TerminateJobObject(session->jobs[i], 1);
    }
    for (size_t i = 0; i < session->tracked_count; i++) {
        TerminateProcess(session->tracked[i].handle, 1); /* In case it is not in a job. */
    }
}

/*
 * Lets the browser exit on its own, then kills what is left. The only way to return 0 is that,
 * after a kill, a complete sweep finds nothing new and every job answers that it is empty.
 */
static uint32_t stop_processes(auth_session *session)
{
    bool found = false;
    contain_all_processes(session, &found);
    wait_for_exit(session, EXIT_GRACE_MS);

    uint32_t remaining = 0;
    for (int attempt = 0; attempt < KILL_ATTEMPTS; attempt++) {
        kill_processes(session);
        wait_for_exit(session, KILL_WAIT_MS);
        found = false;
        bool swept = contain_all_processes(session, &found);
        bool counted = count_processes(session, &remaining);
        if (swept && !found && counted && remaining == 0) {
            return 0;
        }
    }
    return remaining > 0 ? remaining : 1; /* Unknown is never reported as clean. */
}

static void close_containment(auth_session *session)
{
    for (size_t i = 0; i < session->job_count; i++) {
        CloseHandle(session->jobs[i]); /* Last handle: kills anything that is still inside. */
    }
    for (size_t i = 0; i < session->tracked_count; i++) {
        CloseHandle(session->tracked[i].handle);
    }
}

static void tear_down(auth_session *session)
{
    session->closing = true; /* First, because everything below can dispatch late callbacks. */
    wait_for_creation(session);
    close_browser(session);
    if (session->window != NULL) {
        SetWindowLongPtrW(session->window, GWLP_USERDATA, 0);
        DestroyWindow(session->window);
    }
    UnregisterClassW(WINDOW_CLASS, GetModuleHandleW(NULL));

    if (session->job_count > 0) {
        session->result->residual_processes = stop_processes(session);
    }
    release_handlers(session);
    close_containment(session);
    if (session->result->residual_processes > 0) {
        session->status = PC_ERR_OS;
    }
    if (session->profile_extended != NULL) {
        delete_profile(session);
    }
    release_loader(session);
}

static bool prepare_session(auth_session *session)
{
    session->loader = load_loader();
    if (session->loader == NULL || !runtime_is_installed(session->loader)) {
        auth_detail(session, session->loader == NULL ? "loader_missing" : "runtime_missing");
        finish(session, PC_ERR_NOT_FOUND, 0);
        return false;
    }
    auth_detail(session, "create_profile");
    pc_status status = create_profile(session);
    if (status != PC_OK) {
        /* create_profile() already set the OS error. */
        session->finished = true;
        session->status = status;
        return false;
    }
    auth_detail(session, "create_handlers");
    if (!create_handlers(session)) {
        finish(session, PC_ERR_OUT_OF_MEMORY, 0);
        return false;
    }
    auth_detail(session, "setup_job_or_window");
    if (!add_job(session) || !create_window(session)) {
        finish_last_error(session);
        return false;
    }
    return true;
}

static DWORD WINAPI session_thread(void *parameter)
{
    auth_session *session = parameter;
    auth_detail(session, "com_init");
    HRESULT hr = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    if (FAILED(hr)) {
        finish_hresult(session, hr);
        return 0;
    }
    SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    FILETIME now;
    GetSystemTimeAsFileTime(&now);
    session->started = filetime_value(now);

    if (prepare_session(session)) {
        auth_detail(session, "create_environment");
        create_environment(session);
        wait_for_sign_in(session);
    }
    tear_down(session);
    CoUninitialize();
    return 0;
}

/* WebView2 needs a single-threaded apartment with a message loop. The caller may have neither. */
static void run_session(auth_session *session)
{
    const pc_webview_auth_options *options = session->options;
    pc_status status = pc_internal_utf8_to_wide(options->start_url, &session->start_url);
    if (status == PC_OK) {
        status = pc_internal_utf8_to_wide(options->callback_prefix, &session->callback_prefix);
    }
    if (status == PC_OK) {
        status = pc_internal_utf8_to_wide(
            options->window_title != NULL ? options->window_title : "PlayCaddy", &session->title);
    }
    if (status != PC_OK) {
        finish(session, status, 0);
    } else {
        HANDLE thread = CreateThread(NULL, 0, session_thread, session, 0, NULL);
        if (thread == NULL) {
            finish_last_error(session);
        } else {
            WaitForSingleObject(thread, INFINITE);
            CloseHandle(thread);
        }
    }
    pc_free(session->profile_extended);
    pc_free(session->profile);
    pc_free(session->title);
    pc_free(session->callback_prefix);
    pc_free(session->start_url);
}

pc_status pc_webview_auth_run(const pc_webview_auth_options *options,
                              pc_webview_auth_result *result, uint32_t *os_error)
{
    pc_internal_set_error(os_error, 0);
    if (result == NULL) {
        return PC_ERR_INVALID_ARG;
    }
    *result = (pc_webview_auth_result){0};
    result->profile_deleted = true; /* Until one is created. */
    if (!options_are_valid(options)) {
        StringCchCopyA(result->detail, sizeof(result->detail), "invalid_options");
        return PC_ERR_INVALID_ARG;
    }
    if (InterlockedCompareExchange(&flow, FLOW_RUNNING, FLOW_IDLE) != FLOW_IDLE) {
        return PC_ERR_BUSY;
    }

    pc_status status = PC_ERR_OUT_OF_MEMORY;
    auth_session *session = pc_internal_alloc(sizeof(*session));
    if (session != NULL) {
        session->options = options;
        session->rule = capture_rule_of(options);
        session->result = result;
        session->os_error = os_error;
        auth_detail(session, "start_thread");
        run_session(session);
        status = session->status;
        pc_free(session);
    }
    /* Decides a cancellation that arrived during teardown: once accepted, no code is returned. */
    if (InterlockedExchange(&flow, FLOW_IDLE) == FLOW_CANCELLED && status == PC_OK) {
        status = PC_ERR_CLOSED;
    }
    if (status != PC_OK) {
        pc_free(result->callback_url);
        result->callback_url = NULL;
    }
    return status;
}

pc_status pc_webview_auth_cancel(void)
{
    LONG before = InterlockedCompareExchange(&flow, FLOW_CANCELLED, FLOW_RUNNING);
    return before == FLOW_IDLE ? PC_ERR_NOT_FOUND : PC_OK;
}

void pc_webview_auth_result_free(pc_webview_auth_result *result)
{
    if (result == NULL) {
        return;
    }
    pc_free(result->callback_url);
    result->callback_url = NULL;
}
