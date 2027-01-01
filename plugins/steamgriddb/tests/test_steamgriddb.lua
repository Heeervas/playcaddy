-- Run with the host's public caddy kit via scripts/test.sh --plugins.
local M = assert(_STEAMGRIDDB, "steamgriddb module must be loaded")
local passed = 0

local function check(cond, msg)
    if not cond then
        error("TEST FAILED: " .. tostring(msg))
    end
end

local function run_test(name, fn)
    local ok, err = pcall(fn)
    if not ok then
        error(name .. ": " .. tostring(err))
    end
    passed = passed + 1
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
        elseif method == "auth.request" then
            check(params.provider == "steamgriddb" and params.interactive == false, "the handle of its own key")
            return M.json_encode({ ok = true, handle = "key-0" })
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
    local function order(items, kind)
        local ids = {}
        for i, item in ipairs(M.pick_top_assets(items, kind)) do
            ids[i] = tostring(item.id)
        end
        return table.concat(ids, ",")
    end
    check(order(grids, "grid") == "13,12", "vertical covers by score; no banners, NSFW or foreign hosts")

    -- Prefer the 600x900 box over 3:4.
    local ratio_test = {
        { id = 20, url = "https://cdn2.steamgriddb.com/grid/2x3.png", width = 600, height = 900, score = 5, nsfw = false, mime = "image/png" },
        { id = 21, url = "https://cdn2.steamgriddb.com/grid/3x4.png", width = 600, height = 800, score = 5, nsfw = false, mime = "image/png" },
    }
    check(order(ratio_test, "grid") == "20,21", "exact 2:3 vertical cover wins tie over 3:4")

    check(not M.pick_top_assets({ { url = "https://cdn2.steamgriddb.com/a.png", width = 600, height = 900 } }, "hero")[1],
        "a portrait is not a hero even if it is the only result")
    local heroes = {
        { id = 30, url = "https://cdn2.steamgriddb.com/hero/h1.png", width = 1920, height = 620, score = 4, nsfw = false, mime = "image/png" },
        { id = 31, url = "https://cdn2.steamgriddb.com/hero/h2.png", width = 3840, height = 1240, score = 10, nsfw = false, mime = "image/png" },
        { id = 32, url = "https://cdn2.steamgriddb.com/hero/epi.png", width = 3840, height = 1240, score = 50, epilepsy = true, mime = "image/png" },
    }
    check(order(heroes, "hero") == "31,30", "best non-epilepsy hero selected")

    local logos = {
        { id = 40, url = "https://cdn2.steamgriddb.com/logo/l1.webp", width = 800, height = 300, score = 3, nsfw = false, mime = "image/webp" },
        { id = 41, url = "https://cdn2.steamgriddb.com/logo/l2.png", width = 800, height = 300, score = 3, nsfw = false, mime = "image/png", style = "white" },
        { id = 42, url = "https://cdn2.steamgriddb.com/logo/l3.jpg", width = 800, height = 300, score = 50, nsfw = false, mime = "image/jpeg", style = "white" },
        { id = 43, url = "https://cdn2.steamgriddb.com/logo/l4.png", width = 800, height = 300, score = 20, nsfw = false, mime = "image/png", style = "black" },
        { id = 44, url = "https://cdn2.steamgriddb.com/logo/l5.png", width = 400, height = 400, score = 20, nsfw = false, mime = "image/png", style = "white" },
    }
    check(order(logos, "logo") == "41,44,40", "prefer landscape PNG and reject black or JPEG logos")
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
            check(p.auth_handle == "key-0" and p.headers.Authorization == nil, "the app adds the key, not the plugin")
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
        game_id = 77,
        steam_appid = "620",
        name = "Portal 2",
    })))
    check(res.ok == true, "metadata_resolve ok")
    check(res.sgdb_game.id == 5242 and res.sgdb_game.matched_by == "steam_appid", "matched by Steam AppID")
    same(#http_urls, 4, 'one lookup and three artwork lists, no icons by default')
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
        ["auth.request"] = function() return { ok = false, missing = true } end,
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
    check(ui_actions.component == "actions" and #ui_actions.payload.actions == 1, "context action present")
    check(ui_actions.payload.actions[1].id == "steamgriddb.fetch_artwork", "action id")
    check(ui_resolve('{"slot":"game.context_actions"}') == "null", "nothing to fetch without a game")

    check(ui_actions.payload.actions[1].label == "Buscar imágenes en SteamGridDB", "in his words")

    local stop_res = M.json_decode(shutdown("{}"))
    check(stop_res.ok == true, "shutdown ok")
end)

-- ============================================================================
-- Test 8: Search fallback and strict artwork selection, including legacy opt-ins.
-- ============================================================================

run_test("only_complete_titles_match", function()
    for query, title in pairs({ ["GTA VI"] = "Grand Theft Auto VI", BG3 = "Baldur's Gate 3", RDR2 = "Red Dead Redemption 2", TLOU = "The Last of Us" }) do
        check(M.pick_autocomplete_match({ { name = title, id = 6 } }, query).id == 6, query)
    end
    local wrong = { { id = 5, name = "Grand Theft Auto V", verified = true }, { id = 4, name = "Grand Theft Auto IV" },
        { id = 3, name = "Grand Theft Auto" }, { id = 2, name = "GTA V Mod" }, { id = 1, name = "GTA VI Mod", verified = true } }
    local calls = make_mock_broker({
        ["http.request"] = function()
            return { status = 200, body = M.json_encode({ success = true, data = wrong }) }
        end,
    })
    local result = M.json_decode(metadata_resolve('{"game_id":1,"name":"GTA VI"}'))
    check(result.ok and result.status == "skipped" and result.reason == "no_match" and #result.imported == 0, "no artwork from a wrong game")
    local batch = M.json_decode(job_run('{"kind":"steamgriddb.fetch_batch","games":[{"id":1,"name":"GTA VI"}]}'))
    check(batch.ok and batch.status == "skipped" and batch.skipped == 1 and batch.failed == 0 and batch.succeeded == 0, "all misses")
    for _, call in ipairs(calls) do
        check(call.method ~= "http.request" or call.params.url:find("/autocomplete/", 1, true), "never ask for wrong artwork")
    end
end)

run_test("expanded_search_and_clean_art", function()
    local urls = {}
    local function asset(id, score, w, h, extra)
        local item = extra or {}
        item.id, item.score, item.width, item.height = id, score, w, h
        item.style = item.style or "alternate"
        item.mime = item.mime or "image/png"
        item.url = "https://cdn2.steamgriddb.com/" .. id .. ".png"
        return item
    end
    local replies = {
        ["/autocomplete/GTA%20VI"] = { { id = 5, name = "Grand Theft Auto V", verified = true } },
        ["/autocomplete/Grand%20Theft%20Auto%20VI"] = { { id = 6, name = "Grand Theft Auto 6" } },
        ["/grids/game/6?"] = {
            asset(1, 900, 600, 900, { humor = true }), asset(2, 800, 600, 900, { nsfw = true }),
            asset(3, 700, 600, 900, { epilepsy = true }), asset(4, 600, 900, 600),
            asset(5, 500, 600, 900, { animated = true }), asset(6, 400, 600, 900, { style = "material" }),
            asset(7, 300, 600, 900, { style = "official", upvotes = 50, downvotes = 48 }),
            asset(8, 10, 600, 900, { style = "alternate", upvotes = 15, downvotes = 5 }),
        },
        ["/heroes/game/6?"] = {
            asset(9, 300, 600, 900), asset(10, 200, 1920, 620, { style = "blurred" }),
            asset(11, 1, 1920, 1080), asset(12, 12, 1920, 620, { mime = "image/jpeg" }),
        },
        ["/logos/game/6?"] = {
            asset(13, 30, 800, 300, { mime = "image/webp" }), asset(14, 1, 800, 300, { style = "official" }),
            asset(15, 20, 800, 300, { style = "white" }),
        },
    }
    local _, kv = make_mock_broker({
        ["http.request"] = function(p)
            urls[#urls + 1] = p.url
            for path, data in pairs(replies) do
                if p.url:find(path, 1, true) then
                    return { status = 200, body = M.json_encode({ success = true, data = data }) }
                end
            end
            error(p.url)
        end,
    })
    kv.config = { allow_nsfw = true }
    initialize('{"allow_nsfw":true}')
    local result = M.json_decode(metadata_resolve('{"game_id":1,"name":"GTA VI","allow_nsfw":true,"allow_humor":true,"allow_epilepsy":true}'))
    check(result.ok and result.sgdb_game.id == 6 and #result.imported == 3, "expanded match, all three clean roles")
    check(#urls == 5 and urls[1]:find("/GTA%20VI", 1, true) and urls[3]:find("dimensions=600x900&", 1, true), "original first, vertical grids")
    for i, id in ipairs({ 8, 11, 15 }) do
        check(urls[i + 2]:find("types=static", 1, true), "only static artwork")
        check(urls[i + 2]:find("nsfw=false&humor=false&epilepsy=false", 1, true), "always request safe artwork")
        check(result.imported[i].asset_id == tostring(id), "expected clean asset " .. id)
    end
end)

-- ============================================================================
run_test("only_qualified_assets_even_without_competition", function()
    local function rejected(kind, w, h, extra)
        local item = extra or {}
        item.url, item.width, item.height = "https://cdn2.steamgriddb.com/a.png", w, h
        check(not M.pick_top_assets({ item }, kind)[1], "unexpected " .. kind .. ": " .. M.json_encode(item))
    end
    for _, style in ipairs({ "blurred", "material", "no_logo" }) do
        rejected("hero", 1920, 1080, { style = style })
    end
    rejected("logo", 900, 300, { style = "black" })
    rejected("grid", 600, 900, { type = "animated" })
    rejected("grid", 600, 900, { tags = { "humor" } })
    rejected("grid", 399, 900)
    rejected("grid", 400, 599)
    rejected("hero", 999, 500)
    rejected("hero", 1000, 499)
    rejected("logo", 299, 100)
    rejected("logo", 300, 79)
end)

run_test("bounded_runner_ups_and_kept_are_not_imports", function()
    local function fetch(reason, with_logo)
        local attempts = {}
        make_mock_broker({
            ["http.request"] = function(p)
                local data = {}
                if p.url:find("/games/steam/", 1, true) then
                    data = { id = 6, name = "Six" }
                elseif p.url:find("/grids/", 1, true) then
                    for _, id in ipairs({ 1, 3, 4, 2 }) do
                        data[#data + 1] = { id = id, score = id, width = 400, height = 600, url = "https://cdn2.steamgriddb.com/" .. id .. ".png" }
                    end
                elseif with_logo and p.url:find("/logos/", 1, true) then
                    data = { { id = 9, url = "https://cdn2.steamgriddb.com/logo.png" } }
                end
                return { status = 200, body = M.json_encode({ success = true, data = data }) }
            end,
            ["media.import"] = function(p)
                attempts[#attempts + 1] = p.source_asset_id
                if p.role == "logo" then error("too_large", 0) end
                if reason == "kept" then return { ok = true, accepted = true, kept = true, imported = false } end
                if reason then error(reason, 0) end
                if #attempts == 1 then error("not_found", 0) end
                return { ok = true, imported = true }
            end,
        })
        local result = M.json_decode(metadata_resolve('{"game_id":1,"steam_appid":"6"}'))
        return result, table.concat(attempts, ",")
    end
    local result, ids = fetch()
    check(result.ok and ids == "4,3" and result.selected.cover.id == 3 and result.imported[1].asset_id == "3", "runner-up wins")
    result, ids = fetch("not_found")
    check(result.ok and result.status == "skipped" and result.reason == "no_asset" and ids == "4,3,2", "missing files are not storage failures")
    result, ids = fetch("bad_media")
    check(not result.ok and ids == "4,3,2", "three qualified attempts at most")
    result, ids = fetch("kept")
    check(result.ok and ids == "4" and #result.kept == 1 and #result.imported == 0, "kept stops the role")
    result, ids = fetch("kept", true)
    check(not result.ok and ids == "4,9" and #result.kept == 1 and #result.imported == 0, "kept cover cannot mask logo failure")
    for _, reason in ipairs({ "cancelled", "rate_limited" }) do
        result, ids = fetch(reason, true)
        check(not result.ok and ids == "4", reason .. " stops all imports")
    end
end)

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
    make_mock_broker({ ["games.query"] = function() error("failed", 0) end })
    local unreadable = M.json_decode(metadata_resolve('{"game_id":10}'))
    check(not unreadable.ok and unreadable.status == "failed", "a failed library read is not a provider miss")

    -- Case A: stop at the first 429 instead of asking for more lists.
    local progress_a, limited = {}, 0
    make_mock_broker({
        ["http.request"] = function(p)
            if string.find(p.url, "/games/steam/620", 1, true) then
                return { status_code = 200, body = '{"success":true,"data":{"id":5242,"name":"Portal 2"}}' }
            end
            limited = limited + 1
            return { status_code = 429, body = '{"success":false}' }
        end,
        ["jobs.progress"] = function(p)
            progress_a[#progress_a + 1] = p
            return { ok = true }
        end,
    })
    local r429 = M.json_decode(metadata_resolve(M.json_encode({
        game_id = 10,
        steam_appid = "620",
    })))
    check(r429.ok == false and r429.status == "failed", "HTTP 429 across all artwork calls must return ok=false status=failed")
    check(limited == 1 and #r429.errors == 1, "stop at the first rate limit")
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
        game_id = 10,
        steam_appid = "620",
    })))
    check(rimp.ok == false and rimp.status == "failed", "all media.import failures must return ok=false status=failed")
    check(progress_b[#progress_b].status == "failed", "final jobs.progress must report failed when all imports fail")

    -- Case C: Batch job where every item fails must return ok=false status=failed
    local rbatch = M.json_decode(job_run(M.json_encode({
        kind = "steamgriddb.fetch_batch",
        games = {
            { id = 1, steam_appid = "620", name = "Portal 2" },
            { id = 2, steam_appid = "620", name = "Portal 2 B" },
        },
    })))
    check(rbatch.ok == false and rbatch.status == "failed", "batch with all failed items must return ok=false status=failed")
    check(rbatch.succeeded == 0 and rbatch.failed == 2, "batch counts reflect 0 succeeded, 2 failed")

    local rbig = M.json_decode(job_run('{"kind":"steamgriddb.fetch_batch","games":[' .. string.rep("{},", 12) .. '{}]}'))
    check(rbig.ok == false and string.find(rbig.error, "demasiados juegos", 1, true), "a batch beyond the limit is a visible error")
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
        game_id = 10,
        steam_appid = "620",
    })))
    check(r_rej.ok == false and r_rej.status == "failed", "structured media.import ok=false must fail")
    check(#r_rej.imported == 0, "rejected media.import must NOT be counted as imported")

    -- Any reply that does not confirm the import counts as a refusal too.
    local broker, answer = host_call, nil
    host_call = function(method, params_json)
        return method == "media.import" and answer or broker(method, params_json)
    end
    for raw, count in pairs({ ["false"] = 0, ["null"] = 0, ["{}"] = 0, ['{"accepted":false}'] = 0,
        ["true"] = 1, ['{"media_id":9}'] = 1, ['{"imported":true}'] = 1 }) do
        answer = raw
        local res = M.json_decode(metadata_resolve('{"game_id":10,"steam_appid":"620"}'))
        check(#res.imported == count and res.ok == (count == 1), raw .. " imports " .. count)
    end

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
        apply = false,
        game = { id = 1, primary_source = "steam-library", store_game_id = "620", name = "Portal 2" },
    })))
    check(r_sl.ok == true and r_sl.sgdb_game.matched_by == "steam_appid", "primary_source='steam-library' resolves via /games/steam/620")

    -- 2. Non-empty non-Steam sources[] MUST reject stray steam_appid and fall back to title search
    requested_urls = {}
    local r_gog = M.json_decode(metadata_resolve(M.json_encode({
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
        if method == "auth.request" then return '{"ok":true,"handle":"key-0"}' end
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
        if method == "auth.request" then return '{"ok":true,"handle":"key-0"}' end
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
        if method == "auth.request" then return '{"ok":true,"handle":"key-0"}' end
        if method == "http.request" then
            if string.find(params_json, "/games/steam/620", 1, true) then return game_env
            elseif string.find(params_json, "/grids/game/5242", 1, true) then return grids_env
            end
            return empty_env
        end
        return '{"ok":true}'
    end

    local res = M.json_decode(metadata_resolve(M.json_encode({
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
    local res = M.json_decode(metadata_resolve('{"game_id":1,"steam_appid":"620"}'))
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

local SGDB = 'https://www.steamgriddb.com/api/v2/'
local CDN = 'https://cdn2.steamgriddb.com/'
local SAFE = '?types=static&nsfw=false&humor=false&epilepsy=false'

local function art(id, w, h, style)
    return { id = id, width = w, height = h, style = style or 'official', mime = 'image/png',
        url = CDN .. id .. '.png', thumb = CDN .. id .. '-small.jpg', score = id }
end

run_test('pr37a: automatic artwork uses only requested lists and imports a safe square icon', function()
    local urls, imports = {}, {}
    local icons = { art(1, 256, 256), art(2, 256, 128), art(3, 32, 32), art(4, 512, 512) }
    icons[4].url = CDN .. '4.gif'
    for i, flag in ipairs({ 'nsfw', 'humor', 'epilepsy', 'animated' }) do
        local bad = art(10 + i, 512, 512)
        bad[flag] = true
        icons[#icons + 1] = bad
    end
    local ico = art(20, 64, 64)
    ico.mime, ico.url = 'image/x-icon', CDN .. '20.ico'
    icons[#icons + 1] = ico
    make_mock_broker({
        ['http.request'] = function(p)
            urls[#urls + 1] = p.url
            local data = { id = 12 }
            if p.url == SGDB .. 'icons/game/12' .. SAFE then data = icons end
            if p.url == SGDB .. 'logos/game/12' .. SAFE then data = { art(5, 800, 200) } end
            return { status = 200, body = M.json_encode({ success = true, data = data }) }
        end,
        ['media.import'] = function(p)
            imports[#imports + 1] = p
            return { ok = true, imported = true }
        end,
    })
    local function refresh(filter)
        return M.json_decode(metadata_resolve('{"game_id":42,"steam_appid":"620",' .. filter .. '}'))
    end
    same(refresh('"fields":[],"roles":["logo"]').selected.logo.id, 5)
    same(#urls, 2, 'logo fallback does not ask for icons or other artwork')
    local result = refresh('"fields":[],"roles":["icon"]')
    same(result.selected.icon.id, 1)
    same(result.imported[1].role, 'icon')
    same(#urls, 4, 'icon only needs a lookup and the icon list')
    same(imports[2].url, CDN .. '1.png')
    icons = { ico }
    same(refresh('"fields":["icon"]').imported[1].url, ico.url)
end)

local function prepare_art()
    library({ id = 42, name = 'Moonlit Harbor 2', sources = { { plugin_id = 'steam-library', store_game_id = '620' } } })
    keys.steamgriddb = true
    on(SGDB .. 'games/steam/620', '{"success":true,"data":{"id":12}}')
end

run_test('refresh and search prefer readable logos and covers without excluding localized art', function()
    local function winner(role, list, items, expected)
        local body = json_encode({ success = true, data = items })
        make_mock_broker({ ['http.request'] = function(p)
            if p.url == SGDB .. 'games/steam/620' then
                return { status = 200, body = '{"success":true,"data":{"id":12}}' }
            end
            return { status = 200, body = body }
        end })
        local result = M.json_decode(metadata_resolve(json_encode({ game_id = 42, steam_appid = '620',
            roles = json_array({ role }), apply = false })))
        same(result.selected[role].id, expected, 'refresh ' .. role)
        prepare_art()
        on(SGDB .. list .. '/game/12' .. SAFE, body)
        same(search_art({ role }, 1).candidates[1].asset_id, tostring(expected), 'search ' .. role)
    end
    local large, small = art(99, 2000, 800), art(1, 480, 160, 'custom')
    large.language, small.language = 'ru', 'en'
    winner('logo', 'logos', { large, small }, 1)
    large.language, small.language = 'ja', nil
    winner('logo', 'logos', { large, small }, 1)
    winner('logo', 'logos', { large }, 99)
    local front, other = art(2, 600, 900), art(90, 600, 900)
    front.language, other.language = 'es', 'fr'
    winner('cover', 'grids', { front, other }, 2)
    front.language, other.language = 'fr', 'zh'
    winner('cover', 'grids', { front, other }, 2)
end)

run_test('search_queries_only_the_requested_endpoint_and_bounds_after_ranking', function()
    prepare_art()
    local grids = { art(1, 600, 800), art(1, 600, 800) }
    for i = 2, 24 do grids[#grids + 1] = art(i, 600, 900) end
    local url = SGDB .. 'grids/game/12' .. SAFE
    on(url, json_encode({ success = true, data = grids }))
    local found = search_art({ 'cover' }, 100).candidates
    same(#asked, 2)
    same(asked[2].url, url)
    same(asked[2].auth_handle, 'handle-steamgriddb')
    same(#found, 18)
    same(found[1], { role = 'cover', asset_id = '1', source = 'steamgriddb', url = CDN .. '1.png',
        thumb_url = CDN .. '1-small.jpg', width = 600, height = 800, mime = 'image/png', style = 'official',
        score = 1, nsfw = false, humor = false, animated = false, epilepsy = false })
    same(found[2].asset_id, '24')
    same(#search_art({ 'cover' }, 2).candidates, 2)
end)

run_test('search_filters_before_truncating_and_keeps_each_role_separate', function()
    prepare_art()
    local icons = { art(1, 256, 256), art(2, 512, 128), art(3, 64, 64), art(4, 512, 512, 'blurred') }
    icons[1].thumb = 'https://cdn2.steamgriddb.com.evil.test/thumb.png'
    for _, key in ipairs({ 'nsfw', 'humor', 'epilepsy', 'animated' }) do
        local bad = art(100 + #icons, 512, 512)
        bad[key] = true
        icons[#icons + 1] = bad
    end
    local tagged = art(89, 512, 512)
    tagged.tags = { 'Meme' }
    icons[#icons + 1] = tagged
    local gif, moving = art(90, 512, 512), art(91, 512, 512)
    gif.url, moving.type = CDN .. '90.gif', 'animated'
    icons[#icons + 1] = gif
    icons[#icons + 1] = moving
    on(SGDB .. 'icons/game/12' .. SAFE, json_encode({ success = true, data = icons }))
    local hero = art(7, 1920, 1080)
    hero.thumb = CDN .. 'preview.jpg?token=private'
    on(SGDB .. 'heroes/game/12' .. SAFE, json_encode({ success = true, data = { hero, art(99, 3840, 1240) } }))
    on(SGDB .. 'logos/game/12' .. SAFE, json_encode({ success = true, data = { art(8, 900, 300, 'white'), art(100, 900, 300, 'black') } }))
    local found = search_art({ 'background', 'logo', 'icon' }).candidates
    same(#asked, 4)
    same(#found, 3)
    same(found[1].asset_id, '7')
    same(found[1].thumb_url, nil)
    same(found[2].asset_id, '8')
    same(found[3].role, 'icon')
    same(found[3].asset_id, '1')
    same(found[3].thumb_url, nil)
end)

run_test('search_uses_strict_title_and_stops_on_a_rate_limit', function()
    prepare_art()
    row.sources = nil
    on(SGDB .. 'search/autocomplete/Moonlit%20Harbor%202', '{"success":true,"data":[{"id":11,"name":"Moonlit Harbor"}]}')
    same(search_art({ 'icon' }), { ok = true, candidates = json_array(), reason = 'no_match', message = 'no está en SteamGridDB',
        suggestions = { { name = 'Moonlit Harbor', url = 'https://www.steamgriddb.com/game/11' } } })
    same(#asked, 1)
    web[2].body = '{"success":true,"data":[{"id":12,"name":"Moonlit Harbor II"}]}'
    on(SGDB .. 'icons/game/12' .. SAFE, '{}', 429, { retry_after_ms = 17000 })
    same(search_art({ 'icon' }).retry_after_s, 17)
    same(#asked, 3)
end)

run_test('the year tells two games of one name apart, and without it both are offered', function()
    prepare_art()
    row.sources, row.name, row.release_date = nil, 'Prey', '2006-07-11'
    on(SGDB .. 'search/autocomplete/Prey', '{"success":true,"data":[{"id":17,"name":"Prey","release_date":1493942400},{"id":6,"name":"Prey","release_date":1152576000}]}')
    on(SGDB .. 'icons/game/6' .. SAFE, json_encode({ success = true, data = { art(1, 256, 256) } }))
    on(SGDB .. 'icons/game/17' .. SAFE, json_encode({ success = true, data = { art(2, 256, 256) } }))
    same(search_art({ 'icon' }).candidates[1].asset_id, '1')
    row.release_date = '2017'
    same(search_art({ 'icon' }).candidates[1].asset_id, '2')
    row.release_date = nil
    local found = search_art({ 'icon' })
    same(found.reason, 'ambiguous')
    same(found.suggestions, { { name = 'Prey', url = 'https://www.steamgriddb.com/game/17', year = 2017 }, { name = 'Prey', url = 'https://www.steamgriddb.com/game/6', year = 2006 } })
    row.links = json_array({ { url = found.suggestions[2].url } })
    same(search_art({ 'icon' }).candidates[1].asset_id, '1', 'the link of a suggestion settles it')
end)

print("steamgriddb tests passed: " .. tostring(passed) .. "/" .. tostring(passed))
