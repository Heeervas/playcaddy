/*
 * Drives the event handlers of win_webview2.c with fake COM objects: no browser, no network and no
 * window. Everything here is synthetic. See README.md for the build. Exit code 0 means all passed.
 */
#include "win_webview2.c"

#include <stdio.h>

static int failures;
#define CHECK(condition)                                                                           \
    do {                                                                                           \
        if (!(condition)) {                                                                        \
            printf("FAIL %s:%d %s\n", __func__, __LINE__, #condition);                             \
            failures++;                                                                            \
        }                                                                                          \
    } while (0)

/* ---- Fake browser --------------------------------------------------------------------- */

typedef struct fake_cookie {
    wv_cookie com;
    const wchar_t *name;
    const wchar_t *value;
} fake_cookie;

static struct {
    wv_webview webview;
    wv_settings settings;
    wv_cookie_manager manager;
    wv_cookie_list list;
    fake_cookie cookies[8];
    UINT cookie_count;
    const wchar_t *source;
    const wchar_t *opened;
    const wchar_t *script;
    const wchar_t *cookie_url;
    const wchar_t *user_agent;
    int navigations;
    int web_error;
    int references; /* Of the interfaces that were asked for. */
    bool cookies_supported;
    bool fail_agent;
    bool fail_cancel;
    bool popup_handled;
} fake;

static HRESULT copy_text(const wchar_t *text, LPWSTR *out)
{
    size_t size = (wcslen(text) + 1) * sizeof(wchar_t);
    *out = CoTaskMemAlloc(size);
    memcpy(*out, text, size);
    return S_OK;
}

static ULONG STDMETHODCALLTYPE webview_release(wv_webview *self) { (void)self; fake.references--; return 1; }
static ULONG STDMETHODCALLTYPE settings_release(wv_settings *self) { (void)self; fake.references--; return 1; }
static ULONG STDMETHODCALLTYPE manager_release(wv_cookie_manager *self) { (void)self; fake.references--; return 1; }
static ULONG STDMETHODCALLTYPE cookie_release(wv_cookie *self) { (void)self; fake.references--; return 1; }

static HRESULT STDMETHODCALLTYPE webview_query(wv_webview *self, REFIID iid, void **out)
{
    if (!fake.cookies_supported || !IsEqualIID(iid, &IID_WEBVIEW_2)) {
        *out = NULL;
        return E_NOINTERFACE;
    }
    fake.references++;
    *out = self;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE webview_source(wv_webview *self, LPWSTR *out)
{
    (void)self;
    return copy_text(fake.source, out);
}
static HRESULT STDMETHODCALLTYPE webview_navigate(wv_webview *self, LPCWSTR uri)
{
    (void)self;
    fake.opened = uri;
    fake.navigations++;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE webview_script(wv_webview *self, LPCWSTR script, auth_handler *handler)
{
    (void)self;
    (void)handler;
    fake.script = script;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE webview_manager(wv_webview *self, wv_cookie_manager **out)
{
    (void)self;
    fake.references++;
    *out = &fake.manager;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE webview_settings(wv_webview *self, wv_settings **out)
{
    (void)self;
    fake.references++;
    *out = &fake.settings;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE settings_query(wv_settings *self, REFIID iid, void **out)
{
    if (!IsEqualIID(iid, &IID_SETTINGS_2)) {
        *out = NULL;
        return E_NOINTERFACE;
    }
    fake.references++;
    *out = self;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE settings_put(wv_settings *self, BOOL on) { (void)self; return on ? E_FAIL : S_OK; }
static HRESULT STDMETHODCALLTYPE settings_agent(wv_settings *self, LPCWSTR agent)
{
    (void)self;
    if (fake.fail_agent) {
        return E_FAIL;
    }
    fake.user_agent = agent;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE manager_get(wv_cookie_manager *self, LPCWSTR uri, auth_handler *handler)
{
    (void)self;
    (void)handler;
    fake.cookie_url = uri;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE list_count(wv_cookie_list *self, UINT *out)
{
    (void)self;
    *out = fake.cookie_count;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE list_get(wv_cookie_list *self, UINT index, wv_cookie **out)
{
    (void)self;
    fake.references++;
    *out = &fake.cookies[index].com;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE cookie_name(wv_cookie *self, LPWSTR *out) { return copy_text(((fake_cookie *)self)->name, out); }
static HRESULT STDMETHODCALLTYPE cookie_value(wv_cookie *self, LPWSTR *out) { return copy_text(((fake_cookie *)self)->value, out); }

static const wv_webview_vtbl WEBVIEW = {.QueryInterface = webview_query, .Release = webview_release,
    .get_Settings = webview_settings, .get_Source = webview_source, .Navigate = webview_navigate,
    .ExecuteScript = webview_script, .get_CookieManager = webview_manager};
static const wv_settings_vtbl SETTINGS = {.QueryInterface = settings_query, .Release = settings_release,
    .put_IsWebMessageEnabled = settings_put, .put_AreDefaultScriptDialogsEnabled = settings_put,
    .put_AreDevToolsEnabled = settings_put, .put_AreDefaultContextMenusEnabled = settings_put,
    .put_AreHostObjectsAllowed = settings_put, .put_UserAgent = settings_agent};
static const wv_cookie_manager_vtbl MANAGER = {.Release = manager_release, .GetCookies = manager_get};
static const wv_cookie_list_vtbl LIST = {.get_Count = list_count, .GetValueAtIndex = list_get};
static const wv_cookie_vtbl COOKIE = {.Release = cookie_release, .get_Name = cookie_name, .get_Value = cookie_value};

/* ---- Fake events ---------------------------------------------------------------------- */

typedef struct fake_navigation {
    wv_navigation_args com;
    const wchar_t *uri;
    UINT64 id;
    bool cancelled;
} fake_navigation;

static HRESULT STDMETHODCALLTYPE nav_uri(wv_navigation_args *self, LPWSTR *out) { return copy_text(((fake_navigation *)self)->uri, out); }
static HRESULT STDMETHODCALLTYPE nav_cancel(wv_navigation_args *self, BOOL on)
{
    if (fake.fail_cancel) {
        return E_FAIL;
    }
    ((fake_navigation *)self)->cancelled = on;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE popup_handled(wv_new_window_args *self, BOOL on)
{
    (void)self;
    fake.popup_handled = on;
    return S_OK;
}
static const wv_new_window_args_vtbl POPUP = {.put_Handled = popup_handled};
static HRESULT STDMETHODCALLTYPE nav_id(wv_navigation_args *self, UINT64 *out) { *out = ((fake_navigation *)self)->id; return S_OK; }
static const wv_navigation_args_vtbl NAVIGATION = {.get_Uri = nav_uri, .put_Cancel = nav_cancel, .get_NavigationId = nav_id};

typedef struct fake_navigated {
    wv_navigated_args com;
    UINT64 id;
    BOOL success;
} fake_navigated;

static HRESULT STDMETHODCALLTYPE done_success(wv_navigated_args *self, BOOL *out) { *out = ((fake_navigated *)self)->success; return S_OK; }
static HRESULT STDMETHODCALLTYPE done_error(wv_navigated_args *self, int *out) { (void)self; *out = fake.web_error; return S_OK; }
static HRESULT STDMETHODCALLTYPE done_id(wv_navigated_args *self, UINT64 *out) { *out = ((fake_navigated *)self)->id; return S_OK; }
static const wv_navigated_args_vtbl NAVIGATED = {.get_IsSuccess = done_success, .get_WebErrorStatus = done_error, .get_NavigationId = done_id};

static pc_webview_auth_options options;
static pc_webview_auth_result result;
static auth_session session;
static wchar_t prefix[256];
static auth_handler handler;

static void begin(pc_webview_capture capture, const char *start, const char *callback)
{
    pc_free(result.callback_url);
    memset(&fake, 0, sizeof(fake));
    memset(&session, 0, sizeof(session));
    memset(&result, 0, sizeof(result));
    options = (pc_webview_auth_options){.start_url = start, .callback_prefix = callback, .capture = capture};
    CHECK(options_are_valid(&options));
    fake.webview.vtbl = &WEBVIEW;
    fake.settings.vtbl = &SETTINGS;
    fake.manager.vtbl = &MANAGER;
    fake.list.vtbl = &LIST;
    fake.source = L"about:blank";
    fake.cookies_supported = true;
    MultiByteToWideChar(CP_UTF8, 0, callback, -1, prefix, ARRAYSIZE(prefix));
    session.options = &options;
    session.rule = capture_rule_of(&options);
    session.result = &result;
    session.callback_prefix = prefix;
    session.webview = &fake.webview;
    handler = (auth_handler){.references = 1, .session = &session};
}

/* Whether the page was allowed to load. */
static bool go(const wchar_t *uri, UINT64 id, bool is_frame)
{
    fake_navigation event = {{&NAVIGATION}, uri, id, false};
    on_navigation_starting(&session, &event.com, is_frame);
    if (!event.cancelled && !is_frame) {
        fake.source = uri;
    }
    return !event.cancelled;
}

static void done(UINT64 id, BOOL success)
{
    fake_navigated event = {{&NAVIGATED}, id, success};
    on_navigation_completed(&session, &event.com);
}

static void add_cookie(const wchar_t *name, const wchar_t *value)
{
    fake.cookies[fake.cookie_count++] = (fake_cookie){{&COOKIE}, name, value};
}

static bool captured(const char *text)
{
    return session.finished && session.status == PC_OK && result.callback_url != NULL &&
           strcmp(result.callback_url, text) == 0;
}

static bool denied(void)
{
    return session.finished && session.status == PC_ERR_DENIED && result.callback_url == NULL;
}

/* ---- Tests ---------------------------------------------------------------------------- */

static void begin_rule(pc_webview_capture capture)
{
    begin(capture, CAPTURE_RULES[capture].start, CAPTURE_RULES[capture].callback);
}

static void test_callback_url(void)
{
    const char *start = "https://login.live.com/oauth20_authorize.srf?client_id=x";
    const char *callback = "https://login.live.com/oauth20_desktop.srf";
    begin(PC_WEBVIEW_CAPTURE_URL, start, callback);
    CHECK(go(L"https://login.live.com/oauth20_authorize.srf?client_id=x", 1, false));
    CHECK(go(L"https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize?x=1", 1, false));
    CHECK(go(L"https://login.live.com/ppsecure/post.srf", 2, false));
    CHECK(!go(L"https://login.live.com/oauth20_desktop.srf?code=frame", 3, true));
    CHECK(!session.finished);
    CHECK(!go(L"http://login.live.com/", 4, false));
    CHECK(!go(L"https://login.live.com/oauth20_desktop.srf?lc=1033&code=example", 5, false));
    CHECK(captured("https://login.live.com/oauth20_desktop.srf?lc=1033&code=example"));
    CHECK(!go(L"https://login.live.com/", 6, false)); /* Nothing loads after the end. */
    CHECK(strcmp(result.detail, "callback_received") == 0);

    begin(PC_WEBVIEW_CAPTURE_URL, start, callback);
    fake.web_error = 3;
    done(1, FALSE);
    CHECK(session.finished && session.status == PC_ERR_TLS);
    CHECK(strcmp(result.detail, "cert_error=3") == 0);
}

static void test_epic(void)
{
    const wchar_t *callback = L"https://localhost/launcher/authorized?code=example";
    begin_rule(PC_WEBVIEW_CAPTURE_EPIC);
    CHECK(strcmp(options.start_url, "https://www.epicgames.com/id/login?responseType=code") == 0);
    CHECK(SUCCEEDED(restrict_settings(&fake.webview, session.rule)));
    CHECK(fake.user_agent != NULL && wcscmp(fake.user_agent,
          L"Mozilla/5.0 (Windows NT 10.0; Win64; x64) EpicGamesLauncher") == 0);
    CHECK(fake.references == 0);
    CHECK(go(L"https://www.epicgames.com/id/login?responseType=code", 1, false));
    done(1, TRUE);
    CHECK(!is_allowed_nav_host(&session, callback));
    CHECK(!go(callback, 2, true));
    CHECK(!go(L"https://localhost/launcher/authorized/other?code=bad", 3, false));
    CHECK(!go(L"https://localhost:443/launcher/authorized?code=bad", 4, false));
    CHECK(!go(L"https://localhost.evil.example/launcher/authorized?code=bad", 5, false));
    wv_new_window_args popup = {&POPUP};
    on_new_window(&session, &popup);
    CHECK(fake.popup_handled && fake.navigations == 0 && !session.finished);
    CHECK(!go(callback, 6, false));
    CHECK(captured("https://localhost/launcher/authorized?code=example"));
    CHECK(fake.script == NULL && fake.cookie_url == NULL && !session.pending_page);
    CHECK(!go(L"https://localhost/launcher/authorized?code=late", 7, false));
    CHECK(captured("https://localhost/launcher/authorized?code=example"));

    begin_rule(PC_WEBVIEW_CAPTURE_EPIC);
    fake.fail_cancel = true;
    go(callback, 1, false);
    CHECK(session.finished && session.status != PC_OK && result.callback_url == NULL);

    begin_rule(PC_WEBVIEW_CAPTURE_EPIC);
    fake.fail_agent = true;
    CHECK(FAILED(restrict_settings(&fake.webview, session.rule)) && fake.references == 0);
    options.capture = PC_WEBVIEW_CAPTURE_URL;
    CHECK(!options_are_valid(&options));
    options.capture = PC_WEBVIEW_CAPTURE_EPIC;
    options.start_url = "https://www.epicgames.com/id/login?responseType=code&extra=1";
    CHECK(!options_are_valid(&options));
}

static void test_ea(void)
{
    const wchar_t *landing = L"https://www.ea.com/static-pages/auth.html#access_token=unused";
    const wchar_t *silent = L"https://accounts.ea.com/connect/auth?client_id=ORIGIN_JS_SDK"
                            L"&response_type=token&redirect_uri=nucleus:rest&prompt=none";
    begin_rule(PC_WEBVIEW_CAPTURE_EA);
    CHECK(!go(silent, 1, false));
    CHECK(go(landing, 2, false) && session.landing == LANDING_AHEAD);
    CHECK(go(L"https://signin.ea.com/login", 3, false));
    CHECK(go(landing, 4, true) && session.landing == LANDING_AHEAD);
    CHECK(go(L"https://www.ea.com/static-pages/auth.html.evil", 5, false));
    CHECK(session.landing == LANDING_AHEAD && !go(landing, 6, false));
    CHECK(session.landing == LANDING_REACHED && fake.navigations == 0);
    open_capture_page(&session);
    CHECK(fake.navigations == 1 && wcscmp(fake.opened, silent) == 0);
    CHECK(!go(silent, 7, true));
    CHECK(!go(L"https://accounts.ea.com/connect/auth?prompt=none", 8, false));
    CHECK(go(silent, 9, false));
    done(6, FALSE);
    CHECK(fake.script == NULL && !session.finished);
    done(9, TRUE);
    CHECK(fake.script != NULL && wcscmp(fake.script, PAGE_TEXT) == 0);
    on_script(&handler, S_OK, L"\"{\\\"access_token\\\":\\\"fixture\\\"}\"");
    CHECK(captured("{\"access_token\":\"fixture\"}"));

    begin_rule(PC_WEBVIEW_CAPTURE_EA);
    CHECK(go(L"https://accounts.ea.com/connect/auth", 1, false));
    CHECK(!go(landing, 2, false));
    open_capture_page(&session);
    CHECK(go(silent, 3, false));
    CHECK(!go(L"https://accounts.ea.com/other", 4, false));
    CHECK(denied());
}

static void test_playstation(void)
{
    begin_rule(PC_WEBVIEW_CAPTURE_PLAYSTATION);
    CHECK(go(L"https://web.np.playstation.com/api/session/v1/signin?x", 1, false));
    CHECK(go(L"https://www.playstation.com/home", 1, false)); /* Before any sign-in. */
    CHECK(session.landing == LANDING_AHEAD);
    CHECK(go(L"https://ca.account.sony.com/api/v1/ssocookie", 2, false)); /* Not opened by us. */
    done(2, TRUE);
    CHECK(fake.script == NULL && !session.finished);
    CHECK(go(L"https://my.account.sony.com/sonyacct/signin/", 3, false));
    CHECK(go(L"https://io.playstation.com/central/auth/login?x", 4, false));
    CHECK(go(L"https://www.playstation.com/home", 4, true) && session.landing == LANDING_AHEAD);
    CHECK(!go(L"https://www.playstation.com/home", 4, false));
    CHECK(session.landing == LANDING_REACHED && fake.navigations == 0);
    CHECK(!go(L"https://www.playstation.com/es-es/", 5, false));
    done(4, FALSE); /* The cancelled navigation. */
    CHECK(!session.finished);
    open_capture_page(&session);
    CHECK(fake.navigations == 1 && wcscmp(fake.opened, L"https://ca.account.sony.com/api/v1/ssocookie") == 0);
    CHECK(!go(L"https://io.playstation.com/late", 6, false));
    CHECK(!session.finished);
    CHECK(go(L"https://ca.account.sony.com/api/v1/ssocookie", 7, false));
    done(7, TRUE);
    CHECK(fake.script != NULL);
    on_script(&handler, S_OK, L"\"{\\\"npsso\\\":\\\"abc\\\"}\"");
    CHECK(captured("{\"npsso\":\"abc\"}"));

    begin_rule(PC_WEBVIEW_CAPTURE_PLAYSTATION); /* The user left Sony's page without an account. */
    session.landing = LANDING_PASSED;
    CHECK(go(L"https://ca.account.sony.com/api/v1/ssocookie", 7, false));
    done(7, FALSE);
    CHECK(denied());
}

static void test_ubisoft(void)
{
    begin_rule(PC_WEBVIEW_CAPTURE_UBISOFT);
    CHECK(go(L"https://connect.ubisoft.com/login?appId=x", 1, false));
    done(1, TRUE);
    CHECK(fake.script == NULL);
    CHECK(go(L"https://connect.ubisoft.com/ready", 2, false));
    CHECK(go(L"https://connect.ubisoft.com/login?again", 3, false)); /* Not signed in after all. */
    done(2, FALSE);
    CHECK(fake.script == NULL && !session.finished);
    CHECK(go(L"https://connect.ubisoft.com/ready?x=1", 4, false));
    done(4, TRUE);
    CHECK(fake.script != NULL && wcscmp(fake.script, L"localStorage.getItem(\"PRODloginData\") || \"\"") == 0);
    CHECK(!go(L"https://connect.ubisoft.com/elsewhere", 5, false));
    CHECK(!session.finished);
    on_script(&handler, S_OK, L"\"{\\\"ticket\\\":\\\"abc\\\"}\"");
    CHECK(captured("{\"ticket\":\"abc\"}"));

    begin_rule(PC_WEBVIEW_CAPTURE_UBISOFT); /* Nothing in the local storage. */
    CHECK(go(L"https://connect.ubisoft.com/ready", 1, false));
    done(1, TRUE);
    on_script(&handler, S_OK, L"\"\"");
    CHECK(strcmp(result.detail, "script_empty_or_invalid") == 0);
    CHECK(denied());

    begin_rule(PC_WEBVIEW_CAPTURE_UBISOFT); /* The page changed before the answer. */
    CHECK(go(L"https://connect.ubisoft.com/ready", 1, false));
    done(1, TRUE);
    fake.source = L"https://evil.example/ready";
    on_script(&handler, S_OK, L"\"{\\\"ticket\\\":\\\"abc\\\"}\"");
    CHECK(denied());
}

static void read_cookies_at(const wchar_t *page)
{
    begin_rule(PC_WEBVIEW_CAPTURE_BATTLENET);
    CHECK(go(L"https://account.battle.net/oauth2/authorization/account-settings", 1, false));
    CHECK(go(L"https://eu.account.battle.net/login/es/", 2, false));
    done(2, TRUE);
    CHECK(fake.cookie_url == NULL);
    CHECK(go(page, 3, false));
    done(3, TRUE);
    CHECK(fake.cookie_url != NULL && wcscmp(fake.cookie_url, L"https://account.battle.net") == 0);
    CHECK(fake.references == 0);
}

static void test_battlenet(void)
{
    static wchar_t longest[MAX_URL + 2];
    read_cookies_at(L"https://account.battle.net/overview");
    add_cookie(L"SESSION", L"abc=def");
    add_cookie(L"bad", L"two words");
    add_cookie(L"split", L"x;y");
    add_cookie(L"", L"nameless");
    add_cookie(L"https://x", L"1");
    add_cookie(L"line", L"x\r\nHost: evil.example");
    add_cookie(L"empty", L"");
    add_cookie(L"XSRF-TOKEN", L"42");
    on_cookies(&handler, S_OK, &fake.list);
    CHECK(captured("SESSION=abc=def; empty=; XSRF-TOKEN=42"));
    CHECK(fake.references == 0);

    read_cookies_at(L"https://account.battle.net/");
    on_cookies(&handler, S_OK, &fake.list); /* None. */
    CHECK(strcmp(result.detail, "cookies_empty") == 0);
    CHECK(denied());

    read_cookies_at(L"https://account.battle.net/");
    on_cookies(&handler, E_FAIL, NULL);
    CHECK(strstr(result.detail, "hr=0x80004005") != NULL);
    CHECK(denied());

    /* Exactly the longest header, and one character more. */
    for (size_t extra = 0; extra < 2; extra++) {
        read_cookies_at(L"https://account.battle.net/");
        size_t length = MAX_URL - strlen("a=1; b=") + extra;
        for (size_t i = 0; i < length; i++) {
            longest[i] = L'x';
        }
        longest[length] = L'\0';
        add_cookie(L"a", L"1");
        add_cookie(L"b", longest);
        on_cookies(&handler, S_OK, &fake.list);
        if (extra == 0) {
            CHECK(session.status == PC_OK && result.callback_url != NULL &&
                  strlen(result.callback_url) == MAX_URL);
        } else {
            CHECK(session.finished && session.status == PC_ERR_TOO_LARGE && result.callback_url == NULL);
        }
        CHECK(fake.references == 0);
    }

    read_cookies_at(L"https://account.battle.net/overview"); /* Too late. */
    add_cookie(L"SESSION", L"abc");
    session.closing = true;
    on_cookies(&handler, S_OK, &fake.list);
    CHECK(!session.finished && result.callback_url == NULL);
    handler.session = NULL;
    CHECK(on_cookies(&handler, S_OK, &fake.list) == S_OK);

    begin_rule(PC_WEBVIEW_CAPTURE_BATTLENET); /* A lookalike is blocked at navigation; runtime without cookies fails. */
    fake.cookies_supported = false;
    CHECK(!go(L"https://account.battle.net.evil.example/overview", 1, false));
    CHECK(!session.finished && !session.reading);
    CHECK(go(L"https://account.battle.net/overview", 2, false));
    done(2, TRUE);
    CHECK(session.finished && session.status != PC_OK);
}

static void test_nav_host_allowlist(void)
{
    /* Xbox allows Microsoft IdP domains, rejects lookalikes and unrelated hosts. */
    begin(PC_WEBVIEW_CAPTURE_URL, "https://login.live.com/oauth20_authorize.srf?client_id=x",
          "https://login.live.com/oauth20_desktop.srf");
    CHECK(go(L"https://login.microsoftonline.com/common/oauth2/authorize", 1, false));
    CHECK(!go(L"https://login.live.com.evil.example/phish", 2, false));
    CHECK(!go(L"https://evil.example/login", 3, false));
    CHECK(!go(L"https://user@login.live.com/phish", 4, false));
    /* Subframes (e.g. captcha) remain allowed while callbacks in frames stay blocked. */
    CHECK(go(L"https://challenges.cloudflare.com/cdn-cgi/challenge", 5, true));

    /* PlayStation stays strictly on Sony/PlayStation hosts. */
    begin_rule(PC_WEBVIEW_CAPTURE_PLAYSTATION);
    CHECK(go(L"https://id.sonyentertainmentnetwork.com/signin/", 1, false));
    CHECK(!go(L"https://sony.com.evil.example/signin", 2, false));
    CHECK(!go(L"https://accounts.google.com/signin", 3, false));

    /* Epic allows federated IdP redirects, rejects lookalikes. */
    begin_rule(PC_WEBVIEW_CAPTURE_EPIC);
    CHECK(go(L"https://accounts.google.com/o/oauth2/v2/auth", 1, false));
    CHECK(go(L"https://steamcommunity.com/openid/login", 2, false));
    CHECK(!go(L"https://epicgames.com.evil.example/id/login", 3, false));

    /* Ubisoft allows Ubisoft + federated IdP, rejects lookalikes. */
    begin_rule(PC_WEBVIEW_CAPTURE_UBISOFT);
    CHECK(go(L"https://account.ubisoft.com/en-US/login", 1, false));
    CHECK(go(L"https://id.twitch.tv/oauth2/authorize", 2, false));
    CHECK(!go(L"https://connect.ubisoft.com.evil.example/ready", 3, false));

    /* Battle.net allows Blizzard + federated IdP, rejects lookalikes. */
    begin_rule(PC_WEBVIEW_CAPTURE_BATTLENET);
    CHECK(go(L"https://eu.account.battle.net/login/es/", 1, false));
    CHECK(go(L"https://www.blizzard.com/login", 2, false));
    CHECK(!go(L"https://battle.net.evil.example/login?code=secret#token=secret", 3, false));
    CHECK(strcmp(result.detail, "nav_blocked host=battle.net.evil.example") == 0);
    CHECK(!go(L"https://user:secret@evil.example/login", 4, false));
    CHECK(strstr(result.detail, "secret") == NULL);
}

static void test_options(void)
{
    for (int capture = PC_WEBVIEW_CAPTURE_EPIC; capture <= PC_WEBVIEW_CAPTURE_EA; capture++) {
        begin_rule((pc_webview_capture)capture);
        options.callback_prefix = "https://evil.example/cb";
        CHECK(!options_are_valid(&options));
        begin_rule((pc_webview_capture)capture);
        options.start_url = "https://evil.example/login?x";
        CHECK(!options_are_valid(&options));
        for (int other = PC_WEBVIEW_CAPTURE_EPIC; other <= PC_WEBVIEW_CAPTURE_EA; other++) {
            options.start_url = CAPTURE_RULES[capture].start;
            options.capture = (pc_webview_capture)other;
            CHECK(options_are_valid(&options) == (other == capture));
        }
    }
    options.capture = (pc_webview_capture)6;
    CHECK(!options_are_valid(&options));
    options.capture = (pc_webview_capture)-1;
    CHECK(!options_are_valid(&options));
}

int main(void)
{
    test_callback_url();
    test_epic();
    test_ea();
    test_playstation();
    test_ubisoft();
    test_battlenet();
    test_nav_host_allowlist();
    test_options();
    pc_free(result.callback_url);
    printf("%s, %d failed\n", failures == 0 ? "PASS" : "FAIL", failures);
    return failures != 0;
}
