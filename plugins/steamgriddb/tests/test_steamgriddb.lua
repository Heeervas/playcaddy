-- Unit tests for plugins/steamgriddb (pure Lua 5.1, compatible with Blood pkg/lua & standard Lua 5.1)

if type(_STEAMGRIDDB) ~= "table" and type(dofile) == "function" then
    local ok = pcall(dofile, "plugins/steamgriddb/src/main.lua")
    if not ok then
        dofile("src/main.lua")
    end
end

local M = assert(_STEAMGRIDDB, "steamgriddb module must be loaded")
local passed = 0

local function check(cond, msg)
    if not cond then
        error("TEST FAILED: " .. tostring(msg))
    end
end

-- Set only_case to a test name to run it alone, inside one step budget.
local function run_test(name, fn)
    if only_case == nil or only_case == name then
        fn()
        passed = passed + 1
    end
end

-- ============================================================================
-- Mock Broker Harness
-- ============================================================================

local function make_mock_broker(handlers)
    local calls = {}
    local kv_store = {}
    host_call = function(method, params_json)
        check(not string.find(params_json, "\n", 1, true), "broker params must be single-line (no LF): " .. method)
        check(not string.find(params_json, "\r", 1, true), "broker params must be single-line (no CR): " .. method)
        local params, err = M.json_decode(params_json)
        check(err == nil and type(params) == "table", "broker params must decode to JSON object: " .. tostring(err))
        calls[#calls + 1] = { method = method, params = params, raw = params_json }

        if method == "media.import" or method == "kv.set" then
            check(type(params.idempotency_key) == "string" and #params.idempotency_key > 0,
                "missing idempotency_key on " .. method)
        end
        if method == "http.request" then
            check(M.is_allowed_https_url(params.url), "disallowed URL passed to http.request: " .. tostring(params.url))
        end

        if handlers and handlers[method] then
            local res = handlers[method](params, kv_store)
            if type(res) == "string" then return res end
            return M.json_encode(res or {})
        end
        if method == "kv.get" then
            local val = kv_store[params.key]
            if val == nil then return M.json_encode({ found = false }) end
            return M.json_encode({ found = true, value = val })
        elseif method == "kv.set" then
            kv_store[params.key] = params.value
            return M.json_encode({ ok = true })
        elseif method == "jobs.progress" then
            return M.json_encode({ ok = true })
        end
        return M.json_encode({ ok = true })
    end
    return calls, kv_store
end

-- ============================================================================
-- Test 1: Strict RFC 3986 URL Encoding & Allowlist Validation
-- ============================================================================

run_test("url_encoding_and_allowlist", function()
    check(M.url_encode("Hollow Knight: Silksong") == "Hollow%20Knight%3A%20Silksong", "spaces & colon")
    check(M.url_encode("C++ #1 & 100% Fun/Test\\Bad") == "C%2B%2B%20%231%20%26%20100%25%20Fun%2FTest%5CBad", "special chars")
    check(M.url_encode("Pokémon_2026-v1.0~beta") == "Pok%C3%A9mon_2026-v1.0~beta", "UTF-8 & unreserved chars")

    check(M.is_allowed_https_url("https://www.steamgriddb.com/api/v2/games/steam/620"), "api host allowed")
    check(M.is_allowed_https_url("https://cdn2.steamgriddb.com/grid/abc.png"), "cdn2 host allowed")
    check(not M.is_allowed_https_url("http://cdn2.steamgriddb.com/grid/abc.png"), "http rejected")
    check(not M.is_allowed_https_url("https://evil.example.com/grid/abc.png"), "foreign host rejected")
    check(not M.is_allowed_https_url("https://cdn2.steamgriddb.com/grid/a#b"), "fragment rejected")
    check(not M.is_allowed_https_url("https://cdn2.steamgriddb.com/grid/a b"), "space rejected")
end)

-- ============================================================================
-- Test 2: 3:4 / 600x900 Grid, Hero & Logo Ranking + NSFW Filtering
-- ============================================================================

run_test("artwork_ranking_and_nsfw_filter", function()
    local grids = {
        { id = 10, url = "https://cdn2.steamgriddb.com/grid/nsfw.png", width = 600, height = 900, score = 99, nsfw = true, mime = "image/png" },
        { id = 11, url = "https://cdn2.steamgriddb.com/grid/wide.png", width = 920, height = 430, score = 50, nsfw = false, mime = "image/png" },
        { id = 12, url = "https://cdn2.steamgriddb.com/grid/low.png", width = 600, height = 900, score = 3, nsfw = false, mime = "image/png" },
        { id = 13, url = "https://cdn2.steamgriddb.com/grid/best.png", width = 600, height = 900, score = 12, nsfw = false, mime = "image/png" },
        { id = 14, url = "https://evil.org/grid/spoof.png", width = 600, height = 800, score = 999, nsfw = false, mime = "image/png" },
    }
    -- Take the winner away each time to see the whole order.
    local function order(items, kind)
        local ids = {}
        while true do
            local best = M.pick_best_asset(items, kind, { allow_nsfw = false })
            if not best then
                return table.concat(ids, ",")
            end
            ids[#ids + 1] = tostring(best.id)
            best.url = nil
        end
    end
    check(order(grids, "grid") == "13,12,11", "vertical covers by score, then the banner; NSFW and foreign hosts never")

    -- 3:4 vertical cover (600x800) preferred on equal score
    local ratio_test = {
        { id = 20, url = "https://cdn2.steamgriddb.com/grid/2x3.png", width = 600, height = 900, score = 5, nsfw = false, mime = "image/png" },
        { id = 21, url = "https://cdn2.steamgriddb.com/grid/3x4.png", width = 600, height = 800, score = 5, nsfw = false, mime = "image/png" },
    }
    check(order(ratio_test, "grid") == "21,20", "exact 3:4 vertical cover wins tie over 2:3")

    local heroes = {
        { id = 30, url = "https://cdn2.steamgriddb.com/hero/h1.png", width = 1920, height = 620, score = 4, nsfw = false, mime = "image/png" },
        { id = 31, url = "https://cdn2.steamgriddb.com/hero/h2.png", width = 3840, height = 1240, score = 10, nsfw = false, mime = "image/png" },
        { id = 32, url = "https://cdn2.steamgriddb.com/hero/epi.png", width = 3840, height = 1240, score = 50, epilepsy = true, mime = "image/png" },
    }
    check(order(heroes, "hero") == "31,30", "best non-epilepsy hero selected")

    local logos = {
        { id = 40, url = "https://cdn2.steamgriddb.com/logo/l1.webp", width = 800, height = 300, score = 3, nsfw = false, mime = "image/webp" },
        { id = 41, url = "https://cdn2.steamgriddb.com/logo/l2.png", width = 800, height = 300, score = 3, nsfw = false, mime = "image/png" },
    }
    check(order(logos, "logo") == "41,40", "transparent PNG logo preferred over webp on equal score")
end)

-- ============================================================================
-- Test 3: Steam AppID Lookup + URL-Handle media.import + Passive Progress
-- ============================================================================

run_test("steam_appid_lookup_and_media_import", function()
    local imported_calls = {}
    local progress_calls = {}
    local http_urls = {}

    make_mock_broker({
        ["http.request"] = function(p)
            http_urls[#http_urls + 1] = p.url
            check(p.headers and p.headers.Authorization == "Bearer sgdb_secret_key", "Bearer token header required")
            if string.find(p.url, "/games/steam/620", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            elseif string.find(p.url, "/grids/game/5242", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":101,"url":"https://cdn2.steamgriddb.com/grid/p2_cover.png","width":600,"height":900,"score":15,"nsfw":false,"mime":"image/png"}]}' }
            elseif string.find(p.url, "/heroes/game/5242", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":202,"url":"https://cdn2.steamgriddb.com/hero/p2_hero.jpg","width":1920,"height":620,"score":9,"nsfw":false,"mime":"image/jpeg"}]}' }
            elseif string.find(p.url, "/logos/game/5242", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":303,"url":"https://cdn2.steamgriddb.com/logo/p2_logo.png","width":900,"height":320,"score":8,"nsfw":false,"mime":"image/png"}]}' }
            end
            error("unexpected URL: " .. tostring(p.url))
        end,
        ["media.import"] = function(p)
            imported_calls[#imported_calls + 1] = p
            return { ok = true }
        end,
        ["jobs.progress"] = function(p)
            progress_calls[#progress_calls + 1] = p
            return { ok = true }
        end,
    })

    local init_res = M.json_decode(initialize(M.json_encode({ protocol = 1 })))
    check(init_res.ok == true, "initialize ok")

    local res = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "sgdb_secret_key",
        game_id = 77,
        steam_appid = "620",
        name = "Portal 2",
    })))
    check(res.ok == true, "metadata_resolve ok")
    check(res.sgdb_game.id == 5242 and res.sgdb_game.matched_by == "steam_appid", "matched by Steam AppID")
    check(#imported_calls == 3, "3 media.import calls (cover, background, logo)")

    -- Verify URL handles only (NO base64 data) and atomic replace policy
    for i = 1, #imported_calls do
        local imp = imported_calls[i]
        check(type(imp.url) == "string" and string.sub(imp.url, 1, 8) == "https://", "must pass HTTPS URL handle")
        check(imp.data_base64 == nil and imp.blob == nil, "must NEVER pass base64 blobs")
        check(imp.replace_policy == "atomic_new_file", "must request atomic_new_file replacement")
        check(imp.game_id == 77, "game_id preserved")
    end
    check(imported_calls[1].role == "cover" and imported_calls[1].source_asset_id == "101", "cover imported")
    check(imported_calls[2].role == "background" and imported_calls[2].source_asset_id == "202", "hero imported")
    check(imported_calls[3].role == "logo" and imported_calls[3].source_asset_id == "303", "logo imported")
    check(#progress_calls >= 4, "passive progress reported via jobs.progress")
end)

-- ============================================================================
-- Test 4: Title Search Fallback when Steam AppID Missing or 404
-- ============================================================================

run_test("title_search_fallback_encoded", function()
    local saw_autocomplete = false
    make_mock_broker({
        ["http.request"] = function(p)
            if string.find(p.url, "/games/steam/999999", 1, true) then
                return { status_code = 404, body = '{"success":false}' }
            elseif string.find(p.url, "/search/autocomplete/Hollow%20Knight%3A%20Silksong", 1, true) then
                saw_autocomplete = true
                return {
                    status_code = 200,
                    body = '{"success":true,"data":[{"id":8888,"name":"Hollow Knight: Silksong (Fan)","verified":false},{"id":7777,"name":"Hollow Knight: Silksong","verified":true}]}',
                }
            elseif string.find(p.url, "/grids/game/7777", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":501,"url":"https://cdn2.steamgriddb.com/grid/hk.png","width":600,"height":800,"score":20,"nsfw":false,"mime":"image/png"}]}' }
            elseif string.find(p.url, "/heroes/game/7777", 1, true) or string.find(p.url, "/logos/game/7777", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[]}' }
            end
            error("unexpected URL: " .. tostring(p.url))
        end,
    })

    local res = M.json_decode(action_invoke(M.json_encode({
        action = "steamgriddb.fetch_artwork",
        api_key = "sgdb_secret_key",
        game_id = 91,
        steam_appid = "999999",
        name = "Hollow Knight: Silksong",
    })))
    check(saw_autocomplete == true, "must fall back to URL-encoded autocomplete search")
    check(res.ok == true, "fallback fetch succeeded")
    check(res.sgdb_game.id == 7777 and res.sgdb_game.matched_by == "title_search", "exact verified title match selected")
    check(#res.imported == 1 and res.imported[1].role == "cover", "cover imported from fallback match")
end)

-- ============================================================================
-- Test 5: Missing API Key Passive Error Reporting (Zero Modal Dialogs!)
-- ============================================================================

run_test("missing_api_key_passive_error", function()
    local progress_events = {}
    local http_count = 0
    make_mock_broker({
        ["http.request"] = function()
            http_count = http_count + 1
            return { status_code = 200, body = "{}" }
        end,
        ["jobs.progress"] = function(p)
            progress_events[#progress_events + 1] = p
            return { ok = true }
        end,
    })

    local res = M.json_decode(job_run(M.json_encode({
        kind = "steamgriddb.fetch_artwork",
        game_id = 12,
        name = "Portal 2",
    })))
    check(res.ok == false and res.status == "missing_api_key", "missing API key returns passive status")
    check(http_count == 0, "must NOT issue HTTP requests without API key")
    check(#progress_events == 1, "must report passive error via jobs.progress")
    check(progress_events[1].status == "blocked" and progress_events[1].error_code == "MISSING_API_KEY",
        "jobs.progress marks blocked with MISSING_API_KEY")
end)

-- ============================================================================
-- Test 6: ui.resolve & shutdown
-- ============================================================================

run_test("ui_resolve_and_shutdown", function()
    make_mock_broker({})
    local ui_actions = M.json_decode(ui_resolve(M.json_encode({
        slot = "game.context_actions",
        game = { id = 42, name = "Portal 2", primary_source = "steam", store_game_id = "620" },
    })))
    check(ui_actions.component == "actions" and #ui_actions.items == 1, "context action present")
    check(ui_actions.items[1].action == "steamgriddb.fetch_artwork", "action id")
    check(ui_actions.items[1].params.steam_appid == "620", "steam_appid passed through")

    local ui_settings = M.json_decode(ui_resolve(M.json_encode({ slot = "settings.steamgriddb" })))
    check(ui_settings.component == "metadata-rows" and #ui_settings.rows == 4, "settings rows present")

    local stop_res = M.json_decode(shutdown("{}"))
    check(stop_res.ok == true, "shutdown ok")
end)

-- ============================================================================
-- Test 8: Respect Explicit allow_nsfw = false & Config Reload Reset
-- ============================================================================

run_test("explicit_allow_nsfw_false_and_config_reset", function()
    local seen_urls = {}
    local _, kv = make_mock_broker({
        ["http.request"] = function(p)
            seen_urls[#seen_urls + 1] = p.url
            if string.find(p.url, "/games/steam/620", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            elseif string.find(p.url, "/grids/game/5242", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":901,"url":"https://cdn2.steamgriddb.com/grid/nsfw_only.png","width":600,"height":900,"score":50,"nsfw":true,"mime":"image/png"}]}' }
            end
            return { status_code = 200, body = '{"success":true,"data":[]}' }
        end,
    })

    -- 1. Enable allow_nsfw in kv config & initialize
    kv.config = { api_key = "sgdb_key", allow_nsfw = true }
    initialize(M.json_encode({ protocol = 1, allow_nsfw = true }))
    local r1 = M.json_decode(metadata_resolve(M.json_encode({ game_id = 1, steam_appid = "620", apply = false })))
    check(r1.ok == true and r1.selected.cover ~= nil and r1.selected.cover.id == 901, "NSFW allowed when enabled")

    -- 2. Explicit per-request allow_nsfw = false MUST override STATE.allow_nsfw = true
    seen_urls = {}
    local r2 = M.json_decode(metadata_resolve(M.json_encode({
        game_id = 1,
        steam_appid = "620",
        allow_nsfw = false,
        apply = false,
    })))
    check(r2.ok == true and r2.selected.cover == nil, "explicit allow_nsfw=false MUST filter NSFW assets")
    check(string.find(seen_urls[2], "nsfw=false", 1, true) ~= nil, "grids URL must request nsfw=false")

    -- 3. Disabling allow_nsfw in persisted kv config MUST reset STATE.allow_nsfw to false
    kv.config = { api_key = "sgdb_key", allow_nsfw = false }
    seen_urls = {}
    local r3 = M.json_decode(metadata_resolve(M.json_encode({ game_id = 1, steam_appid = "620", apply = false })))
    check(r3.ok == true and r3.selected.cover == nil, "kv config allow_nsfw=false must restore NSFW filtering")
    check(string.find(seen_urls[2], "nsfw=false", 1, true) ~= nil, "grids URL must request nsfw=false after config reset")
end)

run_test("omitted_allow_nsfw_resets_to_false", function()
    local seen_urls = {}
    local _, kv = make_mock_broker({
        ["http.request"] = function(p)
            seen_urls[#seen_urls + 1] = p.url
            if string.find(p.url, "/games/steam/620", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            elseif string.find(p.url, "/grids/game/5242", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":901,"url":"https://cdn2.steamgriddb.com/grid/nsfw_only.png","width":600,"height":900,"score":50,"nsfw":true,"mime":"image/png"}]}' }
            end
            return { status_code = 200, body = '{"success":true,"data":[]}' }
        end,
    })

    -- 4. Persisted kv config OMITTING allow_nsfw MUST also reset STATE.allow_nsfw to safe default (false)
    kv.config = { api_key = "sgdb_key", allow_nsfw = true }
    local r4a = M.json_decode(metadata_resolve(M.json_encode({ game_id = 1, steam_appid = "620", apply = false })))
    check(r4a.ok == true and r4a.selected.cover ~= nil, "re-enabled allow_nsfw=true")
    kv.config = { api_key = "sgdb_key" }
    seen_urls = {}
    local r4b = M.json_decode(metadata_resolve(M.json_encode({ game_id = 1, steam_appid = "620", apply = false })))
    check(r4b.ok == true and r4b.selected.cover == nil, "omitting allow_nsfw in kv config must reset to false")
    check(string.find(seen_urls[2], "nsfw=false", 1, true) ~= nil, "grids URL must request nsfw=false when omitted")
end)

-- ============================================================================
-- Test 9: Mandatory library_sync Entrypoint (Protocol v1 Host Parity)
-- ============================================================================

run_test("mandatory_library_sync_entrypoint", function()
    make_mock_broker({})
    check(type(library_sync) == "function", "library_sync global must be defined")
    local res = M.json_decode(library_sync("{}"))
    check(res.ok == true and res.skipped == true and res.reason == "metadata_provider_only",
        "library_sync returns valid skipped metadata_provider_only response")
end)

-- ============================================================================
-- Test 10: Honest Failure Reporting (HTTP 429, All Imports Failed, Batch Fail)
-- ============================================================================

run_test("honest_failure_reporting_429_import_and_batch", function()
    -- Case A: HTTP 429 rate-limit on all artwork endpoints
    local progress_a = {}
    make_mock_broker({
        ["http.request"] = function(p)
            if string.find(p.url, "/games/steam/620", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            end
            return { status_code = 429, body = '{"success":false}' }
        end,
        ["jobs.progress"] = function(p)
            progress_a[#progress_a + 1] = p
            return { ok = true }
        end,
    })
    local r429 = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "sgdb_key",
        game_id = 10,
        steam_appid = "620",
    })))
    check(r429.ok == false and r429.status == "failed", "HTTP 429 across all artwork calls must return ok=false status=failed")
    check(#r429.errors == 3, "all 3 artwork errors reported")
    check(progress_a[#progress_a].status == "failed", "final jobs.progress must report failed on HTTP 429")

    -- Case B: Every media.import call fails
    local progress_b = {}
    make_mock_broker({
        ["http.request"] = function(p)
            if string.find(p.url, "/games/steam/620", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            elseif string.find(p.url, "/grids/game/5242", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":101,"url":"https://cdn2.steamgriddb.com/grid/p2.png","width":600,"height":900,"score":10,"nsfw":false,"mime":"image/png"}]}' }
            end
            return { status_code = 200, body = '{"success":true,"data":[]}' }
        end,
        ["media.import"] = function()
            error("disk full")
        end,
        ["jobs.progress"] = function(p)
            progress_b[#progress_b + 1] = p
            return { ok = true }
        end,
    })
    local rimp = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "sgdb_key",
        game_id = 10,
        steam_appid = "620",
    })))
    check(rimp.ok == false and rimp.status == "failed", "all media.import failures must return ok=false status=failed")
    check(progress_b[#progress_b].status == "failed", "final jobs.progress must report failed when all imports fail")

    -- Case C: Batch job where every item fails must return ok=false status=failed
    local rbatch = M.json_decode(job_run(M.json_encode({
        kind = "steamgriddb.fetch_batch",
        api_key = "sgdb_key",
        games = {
            { id = 1, steam_appid = "620", name = "Portal 2" },
            { id = 2, steam_appid = "620", name = "Portal 2 B" },
        },
    })))
    check(rbatch.ok == false and rbatch.status == "failed", "batch with all failed items must return ok=false status=failed")
    check(rbatch.succeeded == 0 and rbatch.failed == 2, "batch counts reflect 0 succeeded, 2 failed")
end)

-- ============================================================================
-- Test 11: Structured media.import Rejection, Partial Batch & HTTP 429 Lookup
-- ============================================================================

run_test("structured_import_rejection_partial_batch_and_429_lookup", function()
    -- Case A: Structured { ok = false, error = ... } from media.import (no Lua exception)
    make_mock_broker({
        ["http.request"] = function(p)
            if string.find(p.url, "/games/steam/620", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            elseif string.find(p.url, "/grids/game/5242", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":101,"url":"https://cdn2.steamgriddb.com/grid/p2.png","width":600,"height":900,"score":10,"nsfw":false,"mime":"image/png"}]}' }
            end
            return { status_code = 200, body = '{"success":true,"data":[]}' }
        end,
        ["media.import"] = function()
            return { ok = false, error = "storage quota exceeded" }
        end,
    })
    local r_rej = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "sgdb_key",
        game_id = 10,
        steam_appid = "620",
    })))
    check(r_rej.ok == false and r_rej.status == "failed", "structured media.import ok=false must fail")
    check(#r_rej.imported == 0, "rejected media.import must NOT be counted as imported")

    -- Case B: Batch where all items are 'partial' (cover ok, heroes HTTP 500) -> batch status 'partial', NOT 'succeeded'
    make_mock_broker({
        ["http.request"] = function(p)
            if string.find(p.url, "/games/steam/620", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            elseif string.find(p.url, "/grids/game/5242", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":101,"url":"https://cdn2.steamgriddb.com/grid/p2.png","width":600,"height":900,"score":10,"nsfw":false,"mime":"image/png"}]}' }
            elseif string.find(p.url, "/heroes/game/5242", 1, true) then
                return { status_code = 500, body = '{"success":false}' }
            end
            return { status_code = 200, body = '{"success":true,"data":[]}' }
        end,
    })
    local r_part = M.json_decode(job_run(M.json_encode({
        kind = "steamgriddb.fetch_batch",
        api_key = "sgdb_key",
        games = {
            { id = 1, steam_appid = "620", name = "Portal 2" },
            { id = 2, steam_appid = "620", name = "Portal 2 B" },
        },
    })))
    check(r_part.ok == true and r_part.status == "partial", "all-partial batch must report status='partial', never 'succeeded'")
    check(r_part.partial == 2 and r_part.succeeded == 0, "batch partial=2 succeeded=0")

    -- Case C: Initial game lookup HTTP 429 must report status='failed', NOT 'not_found'
    make_mock_broker({
        ["http.request"] = function()
            return { status_code = 429, body = '{"success":false}' }
        end,
    })
    local r_429_lookup = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "sgdb_key",
        game_id = 10,
        steam_appid = "620",
    })))
    check(r_429_lookup.ok == false and r_429_lookup.status == "failed",
        "initial lookup HTTP 429 must report status='failed', NOT 'not_found'")
end)

-- ============================================================================
-- Test 13: Consistent Steam Provenance (steam / steam-library & Stray steam_appid Rejection)
-- ============================================================================

run_test("consistent_steam_provenance", function()
    local requested_urls = {}
    make_mock_broker({
        ["http.request"] = function(p)
            requested_urls[#requested_urls + 1] = p.url
            if string.find(p.url, "/games/steam/620", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            elseif string.find(p.url, "/search/autocomplete/", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":7777,"name":"The Witcher 3","verified":true}]}' }
            end
            return { status_code = 200, body = '{"success":true,"data":[]}' }
        end,
    })

    -- 1. primary_source = "steam-library" and source = "steam-library" MUST resolve Steam AppID
    local r_sl = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "sgdb_key",
        apply = false,
        game = { id = 1, primary_source = "steam-library", store_game_id = "620", name = "Portal 2" },
    })))
    check(r_sl.ok == true and r_sl.sgdb_game.matched_by == "steam_appid", "primary_source='steam-library' resolves via /games/steam/620")

    local ui_sl = M.json_decode(ui_resolve(M.json_encode({
        slot = "game.context_actions",
        game = { id = 1, source = "steam-library", store_game_id = "620", name = "Portal 2" },
    })))
    check(#ui_sl.items == 1 and ui_sl.items[1].params.steam_appid == "620", "ui_resolve passes steam_appid for source='steam-library'")

    -- 2. Non-empty non-Steam sources[] MUST reject stray steam_appid and fall back to title search
    requested_urls = {}
    local r_gog = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "sgdb_key",
        apply = false,
        game = {
            id = 2,
            name = "The Witcher 3",
            steam_appid = "620",
            sources = { { source = "gog", store_game_id = "1207658924" } },
        },
    })))
    check(r_gog.ok == true and r_gog.sgdb_game.matched_by == "title_search",
        "non-Steam sources[] with stray steam_appid must fall back to title_search")
    check(string.find(requested_urls[1], "/search/autocomplete/", 1, true) ~= nil,
        "must NOT request /games/steam/620 when sources[] contains only non-Steam entries")

    local ui_gog = M.json_decode(ui_resolve(M.json_encode({
        slot = "game.context_actions",
        game = {
            id = 2,
            name = "The Witcher 3",
            steam_appid = "620",
            sources = { { plugin_id = "gog-library", store_game_id = "1207658924" } },
        },
    })))
    check(#ui_gog.items == 1 and ui_gog.items[1].params.steam_appid == nil,
        "ui_resolve must omit stray steam_appid when sources[] contains only non-Steam entries")
end)

-- ============================================================================
-- Test 14: Deleted or Invalid kv.config Unconditionally Resets STATE.allow_nsfw
-- ============================================================================

run_test("deleted_or_invalid_config_resets_allow_nsfw", function()
    local seen_urls = {}
    local _, kv = make_mock_broker({
        ["http.request"] = function(p)
            seen_urls[#seen_urls + 1] = p.url
            if string.find(p.url, "/games/steam/620", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            elseif string.find(p.url, "/grids/game/5242", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":[{"id":901,"url":"https://cdn2.steamgriddb.com/grid/nsfw_only.png","width":600,"height":900,"score":50,"nsfw":true,"mime":"image/png"}]}' }
            end
            return { status_code = 200, body = '{"success":true,"data":[]}' }
        end,
    })

    -- Enable allow_nsfw via persisted config, then delete kv.config (found=false) while supplying api_key directly
    kv.config = { api_key = "sgdb_key", allow_nsfw = true }
    local r1 = M.json_decode(metadata_resolve(M.json_encode({ game_id = 1, steam_appid = "620", apply = false })))
    check(r1.ok == true and r1.selected.cover ~= nil, "allow_nsfw=true active before config deletion")

    kv.config = nil
    seen_urls = {}
    local r2 = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "direct_param_key",
        game_id = 1,
        steam_appid = "620",
        apply = false,
    })))
    check(r2.ok == true and r2.selected.cover == nil, "deleted kv config (found=false) must unconditionally reset allow_nsfw=false")
    check(string.find(seen_urls[2], "nsfw=false", 1, true) ~= nil, "grids URL must request nsfw=false when kv config is missing")

    -- Re-enable, then replace kv.config with invalid non-table value
    kv.config = { api_key = "sgdb_key", allow_nsfw = true }
    M.json_decode(metadata_resolve(M.json_encode({ game_id = 1, steam_appid = "620", apply = false })))
    kv.config = "corrupted-non-table"
    seen_urls = {}
    local r3 = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "direct_param_key",
        game_id = 1,
        steam_appid = "620",
        apply = false,
    })))
    check(r3.ok == true and r3.selected.cover == nil, "invalid non-table kv config must unconditionally reset allow_nsfw=false")
end)

-- ============================================================================
-- Test 15: >=5 KiB Pretty-Printed /grids & >=5 KiB Autocomplete Fallback
-- ============================================================================

run_test("large_pretty_printed_grids_and_autocomplete_fallback", function()
    -- Case A: >=5 KiB pretty-printed (whitespace-formatted) /grids triggers clean fallback (NOT empty body!)
    local pretty_items = {}
    for i = 1, 16 do
        pretty_items[i] = '    {\\n      \\"id\\": ' .. tostring(7000 + i)
            .. ',\\n      \\"url\\": \\"https://cdn2.steamgriddb.com/grid/pretty_' .. tostring(i) .. '.png\\"'
            .. ',\\n      \\"width\\": 600,\\n      \\"height\\": 900,\\n      \\"score\\": ' .. tostring(i == 16 and 88 or i)
            .. ',\\n      \\"nsfw\\": false,\\n      \\"mime\\": \\"image/png\\",\\n      \\"notes\\": \\"' .. string.rep("Pretty notes ", 14) .. '\\"\\n    }'
    end
    local pretty_grids_escaped = '{\\n  \\"success\\": true,\\n  \\"data\\": [\\n' .. table.concat(pretty_items, ',\\n') .. '\\n  ]\\n}'
    check(#pretty_grids_escaped >= 5120, "expected >=5 KiB pretty-printed /grids body, got " .. tostring(#pretty_grids_escaped))

    -- Case B: >=5 KiB /search/autocomplete response triggers clean fallback (NOT empty body!)
    local ac_items = {}
    for i = 1, 36 do
        local name = (i == 36) and "Hollow Knight" or ("Hollow Knight Fan Project " .. tostring(i) .. " " .. string.rep("padding", 12))
        ac_items[i] = '{\\"id\\":' .. tostring(8000 + i) .. ',\\"name\\":\\"' .. name .. '\\",\\"verified\\":' .. tostring(i == 36) .. '}'
    end
    local large_ac_escaped = '{\\"success\\":true,\\"data\\":[' .. table.concat(ac_items, ",") .. ']}'
    check(#large_ac_escaped >= 5120, "expected >=5 KiB autocomplete body, got " .. tostring(#large_ac_escaped))

    -- Pre-built broker JSON envelopes (in production, the Blood host encodes these natively)
    local ac_env = '{"status":200,"body":"' .. large_ac_escaped .. '"}'
    local grids_env = '{"status":200,"body":"' .. pretty_grids_escaped .. '"}'
    local empty_env = '{"status":200,"body":"{\\"success\\":true,\\"data\\":[]}"}'
    host_call = function(method, params_json)
        if method == "kv.get" then return '{"found":false}' end
        if method == "http.request" then
            if string.find(params_json, "/search/autocomplete/", 1, true) then
                return ac_env
            elseif string.find(params_json, "/grids/game/8036", 1, true) then
                return grids_env
            end
            return empty_env
        end
        return '{"ok":true}'
    end

    local res = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "sgdb_key",
        game_id = 77,
        name = "Hollow Knight",
    })))
    check(res.ok == true and res.status == "succeeded",
        "5 KiB autocomplete + 5 KiB pretty-printed grids must succeed: " .. tostring(res.error))
    check(res.sgdb_game.id == 8036, "matched autocomplete entry inside >=5 KiB response")
    check(res.selected.cover ~= nil and res.selected.cover.id == 7016, "selected top cover from >=5 KiB pretty-printed grids")
end)

-- ============================================================================
-- Test 16: Large Escaped-Notes Artwork Envelope Stays in Fast Path
-- ============================================================================

run_test("escaped_notes_artwork_envelope_fast_path", function()
    local items = {}
    for i = 1, 20 do
        items[i] = '{\\"id\\":' .. tostring(5000 + i)
            .. ',\\"score\\":' .. tostring(i == 20 and 95 or i)
            .. ',\\"width\\":600,\\"height\\":900,\\"nsfw\\":false,\\"epilepsy\\":false'
            .. ',\\"url\\":\\"https://cdn2.steamgriddb.com/grid/esc_' .. tostring(i) .. '.png\\"'
            .. ',\\"mime\\":\\"image/png\\"'
            .. ',\\"notes\\":\\"Quote \\\\\\"v2\\\\\\" & path C:\\\\\\\\Steam\\\\\\\\art ' .. string.rep("x", 160) .. '\\"}'
    end
    local grids_env = '{"status":200,"body":"{\\"success\\":true,\\"data\\":[' .. table.concat(items, ",") .. ']}"}'
    check(#grids_env >= 5120, "expected >=5 KiB escaped-notes envelope, got " .. tostring(#grids_env))

    local game_env = '{"status":200,"body":"{\\"success\\":true,\\"data\\":{\\"id\\":5242,\\"name\\":\\"Portal 2\\"}}"}'
    local empty_env = '{"status":200,"body":"{\\"success\\":true,\\"data\\":[]}"}'
    host_call = function(method, params_json)
        if method == "kv.get" then return '{"found":false}' end
        if method == "http.request" then
            if string.find(params_json, "/games/steam/620", 1, true) then
                return game_env
            elseif string.find(params_json, "/grids/game/5242", 1, true) then
                return grids_env
            end
            return empty_env
        end
        return '{"ok":true}'
    end

    local res = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "sgdb_key",
        game_id = 42,
        steam_appid = "620",
    })))
    check(res.ok == true and res.status == "succeeded",
        "escaped-notes /grids must succeed via fast path: " .. tostring(res.error))
    check(res.selected.cover ~= nil and res.selected.cover.id == 5020,
        "selected highest-scoring cover with escaped quotes/backslashes in notes")
end)

-- ============================================================================
-- Test 17: Spaced nsfw/epilepsy/humor Flags & Absent humor Field
-- ============================================================================

run_test("spaced_nsfw_epilepsy_humor_flags_and_absent_humor", function()
    local items = {}
    -- Top-scoring entries that MUST all be filtered despite spaces after `:`
    items[1] = '{\\"id\\": 9001, \\"score\\": 500, \\"width\\": 600, \\"height\\": 900, \\"nsfw\\": true, \\"epilepsy\\": false, \\"humor\\": false, \\"url\\": \\"https://cdn2.steamgriddb.com/grid/nsfw_sp.png\\", \\"mime\\": \\"image/png\\", \\"notes\\": \\"' .. string.rep("pad", 120) .. '\\"}'
    items[2] = '{\\"id\\": 9002, \\"score\\": 450, \\"width\\": 600, \\"height\\": 900, \\"nsfw\\": false, \\"epilepsy\\": true, \\"humor\\": false, \\"url\\": \\"https://cdn2.steamgriddb.com/grid/epi_sp.png\\", \\"mime\\": \\"image/png\\", \\"notes\\": \\"' .. string.rep("pad", 120) .. '\\"}'
    items[3] = '{\\"id\\": 9003, \\"score\\": 400, \\"width\\": 600, \\"height\\": 900, \\"nsfw\\": false, \\"epilepsy\\": false, \\"humor\\": true, \\"url\\": \\"https://cdn2.steamgriddb.com/grid/hum_sp.png\\", \\"mime\\": \\"image/png\\", \\"notes\\": \\"' .. string.rep("pad", 120) .. '\\"}'
    -- Clean entries WITHOUT "humor" field at all (zero rescanning)
    for i = 4, 16 do
        items[i] = '{\\"id\\": ' .. tostring(9000 + i)
            .. ', \\"score\\": ' .. tostring(i == 16 and 75 or i)
            .. ', \\"width\\": 600, \\"height\\": 900, \\"nsfw\\": false, \\"epilepsy\\": false'
            .. ', \\"url\\": \\"https://cdn2.steamgriddb.com/grid/clean_' .. tostring(i) .. '.png\\"'
            .. ', \\"mime\\": \\"image/png\\"'
            .. ', \\"notes\\": \\"Safe \\\\\\"art\\\\\\" ' .. string.rep("x", 220) .. '\\"}'
    end
    local grids_env = '{"status":200,"body":"{\\"success\\": true, \\"data\\": [' .. table.concat(items, ", ") .. ']}"}'
    check(#grids_env >= 5120, "expected >=5 KiB spaced grids envelope, got " .. tostring(#grids_env))

    local game_env = '{"status":200,"body":"{\\"success\\":true,\\"data\\":{\\"id\\":5242,\\"name\\":\\"Portal 2\\"}}"}'
    local empty_env = '{"status":200,"body":"{\\"success\\":true,\\"data\\":[]}"}'
    host_call = function(method, params_json)
        if method == "kv.get" then return '{"found":false}' end
        if method == "http.request" then
            if string.find(params_json, "/games/steam/620", 1, true) then return game_env
            elseif string.find(params_json, "/grids/game/5242", 1, true) then return grids_env
            end
            return empty_env
        end
        return '{"ok":true}'
    end

    local res = M.json_decode(metadata_resolve(M.json_encode({
        api_key = "sgdb_key",
        game_id = 42,
        steam_appid = "620",
    })))
    check(res.ok == true and res.status == "succeeded",
        "spaced flags + absent humor must succeed: " .. tostring(res.error))
    check(res.selected.cover ~= nil and res.selected.cover.id == 9016,
        "must filter out spaced nsfw/epilepsy/humor=true and select clean cover 9016, got "
            .. tostring(res.selected.cover and res.selected.cover.id))
end)

-- ============================================================================
-- Test 18: One JSON Scan for Every Legal Layout
-- ============================================================================

-- @ stands for the whitespace under test between every pair of tokens.
local LAYOUT = '{@"success"@:@true@,@"data"@:@[@'
    .. '{@"id"@:@1@,@"score"@:@99@,@"width"@:@600@,@"height"@:@900@,@"url"@:@"https://cdn2.steamgriddb.com/a.png"@,@"nsfw"@:@true@}@,@'
    .. '{@"id"@:@2@,@"score"@:@98@,@"width"@:@600@,@"height"@:@900@,@"url"@:@"https://cdn2.steamgriddb.com/b.png"@,@"epilepsy"@:@true@}@,@'
    .. '{@"notes"@:@"\\",\\"nsfw\\":true},{\\"id\\":5,\\"score\\":999"@,@"author"@:@{@"id"@:@7@,@"nsfw"@:@true@}@,@"id"@:@4@,'
    .. '@"score"@:@50@,@"width"@:@600@,@"height"@:@900@,@"url"@:@"https:\\/\\/cdn2.steamgriddb.com\\/d.png"@,@"tags"@:@[@"}"@,@[@]@]@}@,@'
    .. '{@"id"@:@6@,@"score"@:@3@,@"width"@:@600@,@"height"@:@900@,@"url"@:@"https://cdn2.steamgriddb.com/e.png"@}@]@}@'

local function check_layout(body)
    local grids = body:gsub("^{", '{"pad":"' .. string.rep("x", 4500) .. '",')
    make_mock_broker({
        ["http.request"] = function(p)
            if string.find(p.url, "/games/steam/", 1, true) then
                return { status = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            end
            return { status = 200, body = string.find(p.url, "/grids/", 1, true) and grids or '{"success":true,"data":[]}' }
        end,
    })
    local res = M.json_decode(metadata_resolve('{"api_key":"k","game_id":1,"steam_appid":"620"}'))
    local cover = res.ok and res.selected.cover or {}
    check(cover.id == 4 and cover.url == "https://cdn2.steamgriddb.com/d.png",
        "flagged assets lose, notes and author are not members: " .. tostring(cover.id))
end

run_test("json_compact", function()
    check_layout((LAYOUT:gsub("@", "")))
end)
for name, gap in pairs({ space = " ", newline = "\n", tab = "\t", mixed = "\r\n\t  " }) do
    run_test("json_" .. name .. "_after", function()
        check_layout((LAYOUT:gsub("([:,])@", "%1" .. gap):gsub("@", "")))
    end)
    run_test("json_" .. name .. "_before", function()
        check_layout((LAYOUT:gsub("@([:,])", gap .. "%1"):gsub("@", "")))
    end)
    run_test("json_" .. name .. "_around", function()
        check_layout((LAYOUT:gsub("@", gap)))
    end)
end

-- ============================================================================
-- Test 19: Large Artwork Lists Continue in a Job, Without Credentials
-- ============================================================================

run_test("large_lists_continue_in_a_job", function()
    -- A constant reply: only the plugin's own work counts towards the budget.
    local item = '{\\"id\\":9,\\"url\\":\\"https://cdn2.steamgriddb.com/a.png\\",\\"width\\":600,\\"height\\":900,\\"notes\\":\\"'
        .. string.rep("n", 2000) .. '\\"}'
    local list = '{"status":200,"body":"{\\"success\\":true,\\"data\\":[' .. string.rep(item .. ",", 10) .. item .. ']}"}'
    local game = '{"status":200,"body":"{\\"success\\":true,\\"data\\":{\\"id\\":5242,\\"name\\":\\"Portal 2\\"}}"}'
    local roles, jobs = {}, {}
    host_call = function(method, raw)
        if method == "http.request" then
            return string.find(raw, "/games/", 1, true) and game or list
        elseif method == "kv.get" then
            return '{"found":true,"value":{"api_key":"stored_secret"}}'
        elseif method == "media.import" then
            roles[#roles + 1] = string.match(raw, '"role":"(%a+)"')
        elseif method == "jobs.enqueue" then
            check(not string.find(raw, "stored_secret", 1, true), "the API key must stay out of the job table")
            jobs[#jobs + 1] = M.json_decode(raw)
        end
        return '{"ok":true}'
    end
    local res = M.json_decode(metadata_resolve('{"game_id":1,"steam_appid":"620"}'))
    check(res.ok == true and res.deferred == 2 and #jobs == 1, "the first call queues the other two lists")
    while jobs[1] do
        local job = table.remove(jobs, 1)
        check(type(job.idempotency_key) == "string", "enqueue needs an idempotency key")
        job_run(M.json_encode({ job_id = 5, kind = job.kind, payload = job.payload }))
    end
    check(table.concat(roles, ",") == "cover,background,logo", "every role imported once: " .. table.concat(roles, ","))

    roles = {}
    job_run('{"kind":"steamgriddb.fetch_batch","games":[{"id":1,"steam_appid":"620"},{"id":2,"steam_appid":"400"}]}')
    check(#jobs == 2 and jobs[2].kind == "steamgriddb.fetch_batch" and #jobs[2].payload.games == 1,
        "a batch queues the games it has no budget for")
end)

print("steamgriddb tests passed: " .. tostring(passed) .. "/" .. tostring(passed))
