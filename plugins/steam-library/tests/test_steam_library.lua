-- Unit tests for plugins/steam-library (pure Lua 5.1, compatible with Blood pkg/lua & standard Lua 5.1)

if type(_STEAM_LIBRARY) ~= "table" and type(dofile) == "function" then
    local ok = pcall(dofile, "plugins/steam-library/src/main.lua")
    if not ok then
        dofile("src/main.lua")
    end
end

local M = assert(_STEAM_LIBRARY, "steam-library module must be loaded")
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
        -- Enforce single-line JSON invariant from core/plugins/stream.blood
        check(not string.find(params_json, "\n", 1, true), "broker params must be single-line (no LF): " .. method)
        check(not string.find(params_json, "\r", 1, true), "broker params must be single-line (no CR): " .. method)
        local params, err = M.json_decode(params_json)
        check(err == nil and type(params) == "table", "broker params must decode to JSON object: " .. tostring(err))
        calls[#calls + 1] = { method = method, params = params, raw = params_json }

        -- Enforce idempotency_key on mutating methods (matches core/plugins/broker.blood)
        if method == "games.propose" or method == "media.import" or method == "kv.set" or method == "launch.request" then
            check(type(params.idempotency_key) == "string" and #params.idempotency_key > 0,
                "missing idempotency_key on " .. method)
        end
        if method == "fs.read" then
            check(params.scope == "steam", "fs.read must declare scope='steam'")
        end

        if handlers and handlers[method] then
            local res = handlers[method](params, kv_store)
            if type(res) == "string" then return res end
            return M.json_encode(res or {})
        end
        if method == "kv.get" then
            local val = kv_store[params.key]
            if val == nil then
                return M.json_encode({ found = false })
            end
            return M.json_encode({ found = true, value = val })
        elseif method == "kv.set" then
            kv_store[params.key] = params.value
            return M.json_encode({ ok = true })
        elseif method == "auth.request" then
            check(params.provider == "steam" and params.interactive == false, "the handle of Steam's own keys")
            return M.json_encode({ ok = true, handle = "key-0" })
        end
        return M.json_encode({ ok = true })
    end
    return calls, kv_store
end

-- Steam's own folders. `files` maps a path to its text; a folder lists the files in it.
local function steam_disk(files)
    return function(p)
        if p.op == "read_file" then
            return files[p.path] and { content = files[p.path] } or { ok = false, error = "ENOENT" }
        end
        local names = {}
        for path in pairs(files) do
            if string.sub(path, 1, #p.path) == p.path then
                names[#names + 1] = string.sub(path, #p.path + 2)
            end
        end
        if #names == 0 then
            return { ok = false, error = "ENOENT" }
        end
        return M.json_encode({ entries = names })
    end
end

local function libraries(...)
    local text = '"libraryfolders"\n{\n'
    for i, folder in ipairs({ ... }) do
        text = text .. '"' .. i - 1 .. '" { "path" "' .. string.gsub(folder[1], "\\", "\\\\") .. '" "apps" { '
            .. string.gsub(folder[2] or "", "%d+", '"%0" "1"') .. ' } }\n'
    end
    return text .. "}\n"
end

local function manifest(appid, flags)
    return '"AppState" { "appid" "' .. appid .. '" "name" "Game ' .. appid .. '" "installdir" "Game' .. appid .. '" '
        .. (flags and '"StateFlags" "' .. flags .. '"' or "") .. " }"
end

local ROOT = "C:\\Steam\\steamapps\\"
local KEYS = '}'

-- ============================================================================
-- Test 1: VDF Parser (escaped quotes, comments, nested blocks, error cases)
-- ============================================================================

run_test("vdf_parser_nested_and_escapes", function()
    local sample = [[
// Steam Library Folders VDF
"libraryfolders"
{
	"0"
	{
		"path"		"C:\\Program Files (x86)\\Steam"
		"label"		"Main \"NVMe\" Drive"
		"totalsize"		"1000000000"
		"apps"
		{
			"620"		"12345678"
			"400"		"4567890"
		}
	}
	"1"
	{
		"path"		"D:\\Games\\SteamLibrary\\"
		"label"		""
		"apps"
		{
			"1091500"		"78000000000"
		}
	}
}
]]
    local parsed, err = M.parse_vdf(sample)
    check(err == nil, "unexpected vdf error: " .. tostring(err))
    check(parsed.libraryfolders["0"].path == "C:\\Program Files (x86)\\Steam", "escaped backslash path mismatch")
    check(parsed.libraryfolders["0"].label == 'Main "NVMe" Drive', "escaped quote label mismatch")
    check(parsed.libraryfolders["0"].apps["620"] == "12345678", "nested app size mismatch")

    local folders, ferr = M.parse_libraryfolders_vdf(sample)
    check(ferr == nil, "libraryfolders parse failed: " .. tostring(ferr))
    check(#folders == 2, "expected 2 folders")
    check(folders[1].path == "C:\\Program Files (x86)\\Steam", "folder 1 path")
    check(folders[2].path == "D:\\Games\\SteamLibrary", "folder 2 trailing slash stripped")
    check(folders[2].apps["1091500"] == 78000000000, "folder 2 app size")

    -- Malformed VDF error handling
    local _, bad1 = M.parse_vdf('"AppState" { "appid" "620"')
    check(bad1 ~= nil, "unclosed block must fail")
    local _, bad2 = M.parse_vdf('"AppState" { "name" "unterminated }')
    check(bad2 ~= nil, "unterminated string must fail")
    local _, bad3 = M.parse_vdf('"AppState" { } }')
    check(bad3 ~= nil, "extra closing brace must fail")
end)

-- ============================================================================
-- Test 2: AppManifest ACF Parser (StateFlags, SizeOnDisk, missing fields)
-- ============================================================================

run_test("acf_parser_fields_and_stateflags", function()
    local acf_installed = [[
"AppState"
{
	"appid"		"620"
	"Universe"		"1"
	"name"		"Portal 2"
	"StateFlags"		"4"
	"installdir"		"Portal 2"
	"LastUpdated"		"1700000000"
	"SizeOnDisk"		"12884901888"
}
]]
    local game, err = M.parse_appmanifest_acf(acf_installed, "C:\\Steam")
    check(err == nil, "acf parse failed: " .. tostring(err))
    check(game.appid == "620", "appid")
    check(game.name == "Portal 2", "name")
    check(game.is_installed == true, "StateFlags=4 must be installed")
    check(game.install_directory == "C:\\Steam\\steamapps\\common\\Portal 2", "install_directory")
    check(game.install_size == 12884901888, "SizeOnDisk")
    check(game.last_updated == 1700000000, "LastUpdated")

    -- StateFlags=1026 (update required + downloading, bit 4 NOT set -> not installed)
    local acf_downloading = [[
"AppState"
{
	"appid"		"400"
	"name"		"Portal"
	"StateFlags"		"1026"
	"installdir"		"Portal"
}
]]
    local g2, err2 = M.parse_appmanifest_acf(acf_downloading, "D:\\SteamLibrary")
    check(err2 == nil, "acf downloading parse failed")
    check(g2.is_installed == false, "StateFlags=1026 must NOT be marked installed")
    check(g2.install_size == nil, "missing SizeOnDisk should be nil")

    local _, no_flags = M.parse_appmanifest_acf('"AppState" { "appid" "400" "installdir" "Portal" }', "D:\\SteamLibrary")
    check(no_flags ~= nil, "a manifest without StateFlags says nothing about the install")

    -- Missing appid fails cleanly
    local _, err3 = M.parse_appmanifest_acf('"AppState" { "name" "NoId" }', "C:\\Steam")
    check(err3 ~= nil, "missing appid must fail")
end)

-- ============================================================================
-- Test 3: Steam Web API GetOwnedGames JSON Parser + Playtime Baseline
-- ============================================================================

run_test("owned_games_validation", function()
    local function ids(raw)
        local games, err = M.owned_games(M.json_decode(raw))
        check(err == nil, "owned games failed: " .. tostring(err))
        local out = {}
        for i = 1, #games do
            out[i] = tostring(games[i].appid)
        end
        return table.concat(out, ",")
    end
    check(ids('{"response":{"games":[{"appid":620},{"appid":"570"},{"appid":620},{"appid":-1},{"appid":1.5},{"name":"x"},7]}}')
        == "620,570", "one record per appid, invalid entries dropped")
    check(ids('{"response":{}}') == "", "a private profile has no games")
    local _, err = M.owned_games(M.json_decode('{"response":{"games":{"appid":620}}}'))
    check(err ~= nil, "games must be an array")
end)

-- ============================================================================
-- Test 3b: One JSON scan for every legal layout, in and out of an HTTP reply
-- ============================================================================

do
    local proposals
    local function sync(body)
        proposals = {}
        make_mock_broker({
            ["http.request"] = function() return { status = 200, body = body } end,
            ["games.propose"] = function(p)
                proposals[#proposals + 1] = p
                return { ok = true }
            end,
        })
        return M.json_decode(library_sync(
            '{"scan_local":false}'))
    end
    -- @ stands for the whitespace under test between every pair of tokens.
    local games = '{@"response"@:@{@"games"@:@[@'
        .. '{@"appid"@:@1@,@"name"@:@"Foo},{\\"appid\\":9,\\"name\\":\\"x"@,@"playtime_forever"@:@120@}@,@'
        .. '{@"appid"@:@2@,@"name"@:@"a\\\\"@,@"tags"@:@[@{@"appid"@:@7@,@"x"@:@[@1@,@{@"y"@:@"}]"@}@]@}@]@,@'
        .. '"extra"@:@{@"appid"@:@8@,@"playtime_forever"@:@5@}@,@"playtime_forever"@:@60@}@,@'
        .. '{@"appid"@:@3@,@"name"@:@"\\u00e9\\ud83d\\ude00 \\/ \\"q\\""@,@"playtime_forever"@:@12.5@,@"rtime_last_played"@:@null@}@,@'
        .. '{@"appid"@:@4@,@"notes"@:@"\\"playtime_forever\\":7"@}@]@}@}@'
    local function check_layout(body)
        body = body:gsub("^{", '{"pad":"' .. string.rep("x", 4500) .. '",')
        local res = sync(body)
        check(res.ok == true and res.total_discovered == 4 and #proposals == 4, "four games, none from inside a value")
        local a, b, c, d = proposals[1], proposals[2], proposals[3], proposals[4]
        check(a.name == 'Foo},{"appid":9,"name":"x' and a.playtime_baseline_s == 7200, "braces and quotes in a title")
        check(b.name == "a\\" and b.playtime_baseline_s == 3600, "nested members stay nested")
        check(c.name == '\195\169\240\159\152\128 / "q"' and c.playtime_baseline_s == 750 and c.last_activity_unix == nil,
            "escapes, fraction and null")
        check(d.name == "Juego de Steam 4" and d.playtime_baseline_s == nil, "missing playtime is unknown")
    end

    run_test("json_compact", function()
        check_layout((games:gsub("@", "")))
    end)
    for name, gap in pairs({ space = " ", newline = "\n", tab = "\t", mixed = "\r\n\t  " }) do
        run_test("json_" .. name .. "_after", function()
            check_layout((games:gsub("([:,])@", "%1" .. gap):gsub("@", "")))
        end)
        run_test("json_" .. name .. "_before", function()
            check_layout((games:gsub("@([:,])", gap .. "%1"):gsub("@", "")))
        end)
        run_test("json_" .. name .. "_around", function()
            check_layout((games:gsub("@", gap)))
        end)
    end
    run_test("malformed_and_oversized_replies", function()
        for _, body in ipairs({ '{"response":{"games":[{"appid":1}', '{"response":{"games":[{"appid" 1}]}}', '{"response":{"games":[{"appid":1,"name":"\\q"}]}}', "<html>busy</html>", "" }) do
            local res = sync(body)
            check(#proposals == 0 and #res.warnings == 1, "a malformed reply proposes nothing: " .. body)
        end
        -- One valid installed game beside the refusal: not even that one is written.
        for case, message in pairs({ web = "demasiados juegos para", thin = "demasiados juegos (5000)", installed = "demasiados juegos instalados" }) do
            local disk = { [ROOT .. "libraryfolders.vdf"] = libraries({ "C:\\Steam" }),
                [ROOT .. "appmanifest_620.acf"] = manifest(620, 4) }
            local reply = '{"response":{"games":[]}}'
            if case == "web" then
                reply = string.rep("x", 700001)
            elseif case == "thin" then
                reply = {}
                for id = 1, 5000 do
                    reply[id] = '{"appid":' .. id .. "}"
                end
                reply = '{"response":{"games":[' .. table.concat(reply, ",") .. "]}}"
            else
                disk[ROOT .. "appmanifest_7.acf"] = manifest(7, 4) .. string.rep(" ", 400000)
            end
            local read = steam_disk(disk)
            local calls = make_mock_broker({
                ["fs.read"] = read,
                ["http.request"] = function() return { status = 200, body = reply } end,
            })
            local res = M.json_decode(library_sync('{"steam_root":"C:\\\\Steam"' .. KEYS))
            check(res.ok == false and string.find(res.error, message, 1, true), case .. ": a visible error")
            for _, called in ipairs(calls) do
                check(called.method ~= "games.propose" and called.method ~= "kv.set", case .. ": nothing is written")
            end
        end
    end)
end

-- ============================================================================
-- Test 4: Full library.sync Merge + Idempotency + Playtime Baseline Policy
-- ============================================================================

run_test("library_sync_merge_and_idempotency", function()
    local vdf = [[
"libraryfolders"
{
	"0"
	{
		"path"		"C:\\Steam"
		"apps"
		{
			"620"		"12884901888"
		}
	}
}
]]
    local acf620 = [[
"AppState"
{
	"appid"		"620"
	"name"		"Portal 2"
	"StateFlags"		"4"
	"installdir"		"Portal 2"
	"SizeOnDisk"		"12884901888"
	"LastUpdated"		"1700000000"
}
]]
    local web_json = [[
{"response":{"game_count":2,"games":[
  {"appid":620,"name":"Portal 2","playtime_forever":120,"rtime_last_played":1701000000},
  {"appid":220,"name":"Half-Life 2","playtime_forever":60,"rtime_last_played":1700500000}
]}}
]]

    local proposed_records = {}
    local calls = make_mock_broker({
        ["fs.read"] = steam_disk({ [ROOT .. "libraryfolders.vdf"] = vdf, [ROOT .. "appmanifest_620.acf"] = acf620 }),
        ["http.request"] = function(p)
            check(string.find(p.url, "^https://api%.steampowered%.com/IPlayerService/GetOwnedGames/v1/%?") ~= nil,
                "must call api.steampowered.com HTTPS endpoint")
            return { status_code = 200, body = web_json }
        end,
        ["games.propose"] = function(p)
            proposed_records[#proposed_records + 1] = p
            return { ok = true }
        end,
    })

    local init_res = M.json_decode(initialize(M.json_encode({ protocol = 1, steam_root = "C:\\Steam" })))
    check(init_res.ok == true, "initialize ok")

    -- First sync: proposes 2 games (220 uninstalled, 620 merged installed + playtime)
    local sync_params = M.json_encode({
        steam_root = "C:\\Steam",
    })
    local res1 = M.json_decode(library_sync(sync_params))
    check(res1.ok == true, "sync 1 ok")
    check(res1.proposed == 2, "sync 1 proposed 2")
    check(res1.skipped_unchanged == 0, "sync 1 skipped 0")
    check(res1.local_installed == 1, "sync 1 local_installed 1")
    check(res1.web_owned == 2, "sync 1 web_owned 2")
    check(#proposed_records == 2, "2 proposals emitted")

    -- Sorted deterministically by numeric appid: 220 then 620
    local p220 = proposed_records[1]
    local p620 = proposed_records[2]
    check(p220.store_game_id == "220" and p220.is_installed == false, "220 uninstalled")
    check(p220.actions[1].path == "steam://run/220" and p220.actions[1].is_play_action == true, "220 play action")
    check(p220.playtime_baseline_s == 3600, "220 playtime baseline 60m=3600s")
    check(p220.playtime_merge_policy == "baseline_only_preserve_native", "baseline policy preserves native")

    check(p620.store_game_id == "620" and p620.is_installed == true, "620 merged installed")
    check(p620.install_directory == "C:\\Steam\\steamapps\\common\\Portal 2", "620 install_directory")
    check(p620.install_size == 12884901888, "620 install_size")
    check(p620.playtime_baseline_s == 7200, "620 playtime baseline 120m=7200s")

    -- Second identical sync: 100% idempotent (0 new proposals, 2 skipped)
    local res2 = M.json_decode(library_sync(sync_params))
    check(res2.ok == true, "sync 2 ok")
    check(res2.proposed == 0, "sync 2 proposed 0 (idempotent)")
    check(res2.skipped_unchanged == 2, "sync 2 skipped 2")
    check(#proposed_records == 2, "no duplicate proposals on second sync")
    check(#calls > 0, "broker calls recorded")
end)

-- ============================================================================
-- Test 5: metadata.resolve, action.invoke, ui.resolve, shutdown & error cases
-- ============================================================================

run_test("metadata_actions_ui_and_errors", function()
    local launches = {}
    local imports = {}
    make_mock_broker({
        ["http.request"] = function(p)
            check(string.find(p.url, "^https://store%.steampowered%.com/api/appdetails%?appids=620") ~= nil,
                "storefront URL mismatch")
            return {
                status_code = 200,
                body = '{"620":{"success":true,"data":{"name":"Portal 2","short_description":"Puzzle platformer","developers":["Valve"],"publishers":["Valve"],"genres":[{"description":"Action"}],"release_date":{"date":"18 Apr, 2011"},"metacritic":{"score":95},"background":"https://store.steampowered.com/bg/620.jpg"}}}',
            }
        end,
        ["media.import"] = function(p)
            imports[#imports + 1] = p
            return { ok = true }
        end,
        ["launch.request"] = function(p)
            launches[#launches + 1] = p
            return { ok = true }
        end,
    })

    -- metadata.resolve
    local mres = M.json_decode(metadata_resolve(M.json_encode({
        appid = "620",
        game_id = 42,
        import_media = true,
    })))
    check(mres.ok == true, "metadata_resolve ok")
    check(mres.metadata.name == "Portal 2", "metadata name")
    check(mres.metadata.critic_score == 95, "metacritic score")
    check(#imports == 1 and imports[1].role == "background", "media.import called with URL handle")

    -- Bad appid error handling
    local bad_meta = M.json_decode(metadata_resolve(M.json_encode({ appid = "../evil" })))
    check(bad_meta.ok == false, "non-numeric appid must fail safely")

    -- action.invoke: open_store + verify_files
    local a1 = M.json_decode(action_invoke(M.json_encode({ action = "steam.open_store", appid = "620" })))
    check(a1.ok == true and a1.uri == "steam://store/620", "open_store URI")
    local a2 = M.json_decode(action_invoke(M.json_encode({ action = "steam.verify_files", appid = "620" })))
    check(a2.ok == true and a2.uri == "steam://validate/620", "verify_files URI")
    check(#launches == 2, "2 launch.request broker calls")

    -- Unknown action fails cleanly
    local a3 = M.json_decode(action_invoke(M.json_encode({ action = "steam.bogus" })))
    check(a3.ok == false, "unknown action returns ok=false")

    -- ui.resolve: game.context_actions, settings.steam-library
    check(ui_resolve(M.json_encode({
        slot = "game.badges",
        game = { primary_source = "steam", store_game_id = "620", is_installed = true, install_size = 12884901888 },
    })) == "null", "the page already says the store and what is installed")

    local ui_actions = M.json_decode(ui_resolve(M.json_encode({
        slot = "game.context_actions",
        game = { primary_source = "steam", store_game_id = "620", is_installed = true },
    })))
    check(ui_actions.component == "actions" and #ui_actions.payload.actions == 2, "context actions count")
    check(ui_actions.payload.actions[1].label == "Ver en la tienda de Steam", "open store action")
    check(ui_actions.payload.actions[2].label == "Comprobar los archivos en Steam", "verify files action")

    local ui_settings = M.json_decode(ui_resolve(M.json_encode({ slot = "settings.steam-library" })))
    check(#ui_settings.payload.rows == 1 and ui_settings.payload.rows[1].value == "Nunca", "nothing yet, nothing missing")

    -- shutdown
    local stop_res = M.json_decode(shutdown("{}"))
    check(stop_res.ok == true, "shutdown ok")
end)

-- ============================================================================
-- Test 6b: Large Unquoted VDF O(n) Scanning Regression
-- ============================================================================

run_test("large_unquoted_vdf", function()
    local vdf_lines = { "AppState", "{" }
    for i = 1, 250 do
        vdf_lines[#vdf_lines + 1] = "key_" .. tostring(i) .. " val_" .. tostring(i)
    end
    vdf_lines[#vdf_lines + 1] = "}"
    local vparsed, verr = M.parse_vdf(table.concat(vdf_lines, "\n"))
    check(verr == nil and vparsed.AppState.key_250 == "val_250", "large unquoted VDF parsed cleanly")
end)

-- ============================================================================
-- Test 7: Strict Steam Media URL Allowlist
-- ============================================================================

run_test("strict_media_url_allowlist", function()
    local imports = {}
    make_mock_broker({
        ["media.import"] = function(p)
            imports[#imports + 1] = p
            return { ok = true }
        end,
    })

    -- Arbitrary undeclared HTTPS host MUST be rejected
    local evil_res = M.json_decode(metadata_resolve(M.json_encode({
        appid = "620",
        game_id = 42,
        import_media = true,
        appdetails_json = '{"620":{"success":true,"data":{"name":"Portal 2","background":"https://evil.example.com/bg.jpg"}}}',
    })))
    check(evil_res.ok == true, "metadata still resolves safely")
    check(#imports == 0, "undeclared HTTPS media host MUST NOT trigger media.import")
    check(#evil_res.warnings == 1, "rejection warning recorded")

    -- Declared Steam static CDN host MUST be accepted
    local good_res = M.json_decode(metadata_resolve(M.json_encode({
        appid = "620",
        game_id = 42,
        import_media = true,
        appdetails_json = '{"620":{"success":true,"data":{"name":"Portal 2","background":"https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/620/page_bg_raw.jpg"}}}',
    })))
    check(good_res.ok == true and #imports == 1, "declared Steam CDN host accepted")
    check(imports[1].url == "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/620/page_bg_raw.jpg", "CDN url preserved")
end)

-- ============================================================================
-- Test 8: Never Clobber Installed State Without Clean Local Scan
-- ============================================================================

run_test("preserve_install_state_without_clean_local_scan", function()
    local proposals = {}
    make_mock_broker({
        ["fs.read"] = function()
            error("disk offline")
        end,
        ["games.propose"] = function(p)
            proposals[#proposals + 1] = p
            return { ok = true }
        end,
    })

    -- Case A: Web-only sync (scan_local = false)
    local res_web = M.json_decode(library_sync(M.json_encode({
        scan_local = false,
        owned_games_json = '{"response":{"games":[{"appid":620,"name":"Portal 2","playtime_forever":100}]}}',
    })))
    check(res_web.ok == true and res_web.local_scan_clean == false, "web-only sync marks local_scan_clean=false")
    check(#proposals == 1, "one web-only proposal")
    check(proposals[1].preserve_local_install_state == true, "web-only must preserve local install state")
    check(proposals[1].is_installed == nil, "web-only must NOT emit is_installed=false")
    check(proposals[1].install_directory == nil, "web-only must NOT emit empty install_directory")

    -- Case B: Combined sync where local libraryfolders.vdf read fails
    proposals = {}
    local res_fail = M.json_decode(library_sync(M.json_encode({
        force = true,
        steam_root = "C:\\Steam",
        owned_games_json = '{"response":{"games":[{"appid":620,"name":"Portal 2","playtime_forever":100}]}}',
    })))
    check(res_fail.ok == true and res_fail.local_scan_clean == false, "failed local read marks local_scan_clean=false")
    check(#proposals == 1, "one proposal emitted")
    check(proposals[1].preserve_local_install_state == true, "failed local scan must preserve installed state")
    check(proposals[1].is_installed == nil, "failed local scan must NOT clobber is_installed")
    -- Case C: list_dir returning structured { ok = false, error = ... } or invalid entries
    -- MUST invalidate local_scan_clean and preserve installed state
    proposals = {}
    make_mock_broker({
        ["fs.read"] = function(p)
            if p.op == "read_file" and string.find(p.path, "libraryfolders.vdf", 1, true) then
                return { content = '"libraryfolders" { "0" { "path" "C:\\\\Steam" "apps" { } } }' }
            elseif p.op == "list_dir" then
                return { ok = false, error = "EACCES: permission denied" }
            end
            error("unexpected fs.read: " .. tostring(p.op))
        end,
        ["games.propose"] = function(p)
            proposals[#proposals + 1] = p
            return { ok = true }
        end,
    })
    local res_ld_err = M.json_decode(library_sync(M.json_encode({
        force = true,
        steam_root = "C:\\Steam",
        owned_games_json = '{"response":{"games":[{"appid":620,"name":"Portal 2","playtime_forever":100}]}}',
    })))
    check(res_ld_err.ok == true and res_ld_err.local_scan_clean == false, "list_dir ok=false must invalidate local_scan_clean")
    check(#proposals == 1 and proposals[1].preserve_local_install_state == true and proposals[1].is_installed == nil,
        "list_dir ok=false must preserve local install state")

    proposals = {}
    make_mock_broker({
        ["fs.read"] = function(p)
            if p.op == "read_file" and string.find(p.path, "libraryfolders.vdf", 1, true) then
                return { content = '"libraryfolders" { "0" { "path" "C:\\\\Steam" "apps" { } } }' }
            elseif p.op == "list_dir" then
                return { ok = true, entries = "not-a-table" }
            end
            error("unexpected fs.read")
        end,
        ["games.propose"] = function(p)
            proposals[#proposals + 1] = p
            return { ok = true }
        end,
    })
    local res_ld_bad = M.json_decode(library_sync(M.json_encode({
        force = true,
        steam_root = "C:\\Steam",
        owned_games_json = '{"response":{"games":[{"appid":620,"name":"Portal 2","playtime_forever":100}]}}',
    })))
    check(res_ld_bad.ok == true and res_ld_bad.local_scan_clean == false, "non-table list_dir entries must invalidate local_scan_clean")
    check(#proposals == 1 and proposals[1].preserve_local_install_state == true and proposals[1].is_installed == nil,
        "non-table list_dir entries must preserve local install state")

end)

run_test("preserve_install_state_on_bad_directory_listing", function()
    local proposals
    -- Case D: Malformed JSON shapes for fs.list_dir entries ({}, [null], [{}], ["ok", null])
    -- MUST ALL invalidate local_scan_clean and preserve installed state!
    local bad_list_dir_raws = {
        '{"ok":true,"entries":{}}',
        '{"ok":true,"entries":[null]}',
        '{"ok":true,"entries":[{}]}',
        '{"ok":true,"entries":["appmanifest_620.acf",null]}',
    }
    for idx = 1, #bad_list_dir_raws do
        local raw_dir_reply = bad_list_dir_raws[idx]
        proposals = {}
        host_call = function(method, params_json)
            local p = M.json_decode(params_json)
            if method == "kv.get" then return '{"found":false}' end
            if method == "fs.read" then
                if p.op == "read_file" then
                    return M.json_encode({ content = '"libraryfolders" { "0" { "path" "C:\\\\Steam" "apps" { } } }' })
                elseif p.op == "list_dir" then
                    return raw_dir_reply
                end
            elseif method == "games.propose" then
                proposals[#proposals + 1] = p
                return '{"ok":true}'
            end
            return '{"ok":true}'
        end
        local res_shape = M.json_decode(library_sync(M.json_encode({
            force = true,
            steam_root = "C:\\Steam",
            owned_games_json = '{"response":{"games":[{"appid":620,"name":"Portal 2","playtime_forever":100}]}}',
        })))
        check(res_shape.ok == true and res_shape.local_scan_clean == false,
            "invalid list_dir shape " .. raw_dir_reply .. " must set local_scan_clean=false")
        check(#proposals == 1 and proposals[1].preserve_local_install_state == true and proposals[1].is_installed == nil,
            "invalid list_dir shape " .. raw_dir_reply .. " must preserve local install state")
    end
end)

-- ============================================================================
-- Test 9: Collision-Free Idempotency Keys (kv.set, media.import, launch.request)
-- ============================================================================

run_test("collision_free_idempotency_keys", function()
    local kv_keys = {}
    local media_keys = {}
    local launch_keys = {}
    make_mock_broker({
        ["kv.set"] = function(p)
            kv_keys[#kv_keys + 1] = p.idempotency_key
            return { ok = true }
        end,
        ["media.import"] = function(p)
            media_keys[#media_keys + 1] = p.idempotency_key
            return { ok = true }
        end,
        ["launch.request"] = function(p)
            launch_keys[#launch_keys + 1] = p.idempotency_key
            return { ok = true }
        end,
    })

    -- Two different 1-game snapshots (same proposed=1, total=1) MUST get distinct kv.set keys
    library_sync(M.json_encode({
        scan_local = false,
        owned_games_json = '{"response":{"games":[{"appid":620,"name":"Portal 2","playtime_forever":10}]}}',
    }))
    library_sync(M.json_encode({
        scan_local = false,
        owned_games_json = '{"response":{"games":[{"appid":620,"name":"Portal 2","playtime_forever":25}]}}',
    }))
    check(#kv_keys == 2 and kv_keys[1] ~= kv_keys[2], "distinct sync snapshots must produce distinct kv.set idempotency keys")

    -- Two different background URLs for the same appid MUST get distinct media.import keys
    metadata_resolve(M.json_encode({
        appid = "620",
        game_id = 42,
        import_media = true,
        appdetails_json = '{"620":{"success":true,"data":{"name":"Portal 2","background":"https://cdn.akamai.steamstatic.com/a.jpg"}}}',
    }))
    metadata_resolve(M.json_encode({
        appid = "620",
        game_id = 42,
        import_media = true,
        appdetails_json = '{"620":{"success":true,"data":{"name":"Portal 2","background":"https://cdn.akamai.steamstatic.com/b.jpg"}}}',
    }))
    -- Two distinct target games importing the EXACT same URL MUST also get distinct keys
    metadata_resolve(M.json_encode({
        appid = "620",
        game_id = 99,
        import_media = true,
        appdetails_json = '{"620":{"success":true,"data":{"name":"Portal 2","background":"https://cdn.akamai.steamstatic.com/a.jpg"}}}',
    }))
    check(#media_keys == 3 and media_keys[1] ~= media_keys[2], "updated media URLs must produce distinct idempotency keys")
    check(media_keys[1] ~= media_keys[3], "distinct target games importing same URL must produce distinct idempotency keys")

    -- Repeated intentional launches get distinct keys; real reload/restart retains persisted kv launch_seq; explicit request_id retries stay idempotent
    local _, kv = make_mock_broker({
        ["launch.request"] = function(p)
            launch_keys[#launch_keys + 1] = p.idempotency_key
            return { ok = true }
        end,
    })
    local l1 = M.json_decode(action_invoke(M.json_encode({ action = "steam.open_store", appid = "620" })))
    check(l1.ok == true and kv.launch_seq == 1, "first launch persists launch_seq=1")
    -- Real worker restart: reload src/main.lua cleanly when source/loader is available so STATE resets to 0
    local loader = loadstring or load
    if type(_STEAM_LIBRARY_SOURCE) == "string" and type(loader) == "function" then
        local chunk, cerr = loader(_STEAM_LIBRARY_SOURCE)
        check(chunk ~= nil, "reload src/main.lua failed: " .. tostring(cerr))
        chunk()
    else
        shutdown("{}")
        initialize(M.json_encode({ protocol = 1 }))
    end
    local l2 = M.json_decode(action_invoke(M.json_encode({ action = "steam.open_store", appid = "620" })))
    check(l2.ok == true and kv.launch_seq == 2, "post-restart launch increments persisted launch_seq to 2")
    action_invoke(M.json_encode({ action = "steam.open_store", appid = "620", request_id = "req-abc" }))
    action_invoke(M.json_encode({ action = "steam.open_store", appid = "620", request_id = "req-abc" }))
    check(launch_keys[1] ~= launch_keys[2], "post-restart intentional launch must not collide with pre-restart key")
    check(launch_keys[3] == launch_keys[4], "same request_id retry must stay idempotent")

    -- Fail closed if kv.set("launch_seq") fails or omits affirmative ok=true:
    -- MUST reject {ok=false}, raw false, raw null, and raw {} without issuing launch.request!
    local bad_kv_raws = {
        '{"ok":false,"error":"kv store read-only"}',
        "false",
        "null",
        "{}",
    }
    for idx = 1, #bad_kv_raws do
        local raw_kv_reply = bad_kv_raws[idx]
        local blocked_launches = 0
        host_call = function(method, params_json)
            if method == "kv.get" then return '{"found":false}' end
            if method == "kv.set" then return raw_kv_reply end
            if method == "launch.request" then
                blocked_launches = blocked_launches + 1
                return '{"ok":true}'
            end
            return '{"ok":true}'
        end
        local lfail = M.json_decode(action_invoke(M.json_encode({ action = "steam.open_store", appid = "620" })))
        check(lfail.ok == false and lfail.error == "PlayCaddy no pudo guardar el paso anterior",
            "kv.set(launch_seq) returning " .. raw_kv_reply .. " must fail closed with its reason")
        check(blocked_launches == 0,
            "must NOT issue launch.request when kv.set returns " .. raw_kv_reply)
    end
end)

-- ============================================================================
-- Test 9a: Steam's folder as the app gives it
-- ============================================================================

run_test("steam_folder_from_the_app", function()
    -- The plugin names no drive for Steam's own folder; the app answers with the full path and whole entries.
    local asked = {}
    local disk = { [ROOT .. "libraryfolders.vdf"] = libraries({ "C:\\Steam" }, { "J:\\Juegos" }),
        [ROOT .. "appmanifest_620.acf"] = manifest(620, 4), ["J:\\Juegos\\steamapps\\appmanifest_70.acf"] = manifest(70, 4) }
    local steam = true
    local calls = make_mock_broker({ ["fs.read"] = function(p)
        asked[#asked + 1] = p.path
        local path = string.gsub(p.path, "^steamapps", "C:\\Steam\\steamapps")
        if not steam then return { ok = false, error = "not_found" } end
        if p.op == "read_file" then return { path = path, content = disk[path] } end
        local entries = {}
        for file in pairs(disk) do
            if string.sub(file, 1, #path) == path then
                entries[#entries + 1] = { name = string.sub(file, #path + 2), is_dir = false, size = 1, modified = 1 }
            end
        end
        return M.json_encode({ exists = true, entries = entries })
    end })
    initialize('{"protocol":1,"steam_root":""}')
    local res = M.json_decode(library_sync('{"sync_web_api":false}'))
    check(asked[1] == "steamapps\\libraryfolders.vdf", "asks without a drive")
    check(res.ok and res.local_scan_clean and res.local_installed == 2, "both libraries: " .. tostring(res.warnings[1]))
    local folders = {}
    for _, called in ipairs(calls) do
        if called.method == "games.propose" then folders[#folders + 1] = called.params.install_directory end
    end
    table.sort(folders)
    check(folders[1] == "C:\\Steam\\steamapps\\common\\Game620" and folders[2] == "J:\\Juegos\\steamapps\\common\\Game70", "where they are")
    -- Without Steam nothing is said about what is installed.
    steam = false
    calls = make_mock_broker({ ["fs.read"] = function() return { ok = false, error = "not_found" } end })
    res = M.json_decode(library_sync('{"owned_games_json":"{\\"response\\":{\\"games\\":[{\\"appid\\":620,\\"name\\":\\"Portal 2\\"}]}}"}'))
    check(res.ok and not res.local_scan_clean and #res.warnings == 0, "no Steam is no failure")
    for _, called in ipairs(calls) do
        check(called.method ~= "games.propose" or called.params.is_installed == nil, "and says nothing of what is installed")
    end
end)

-- ============================================================================
-- Test 9b: His card and his activity list, in his words
-- ============================================================================

run_test("card_and_progress_in_his_words", function()
    local answer, handle = { status = 200, body = '{"response":{"games":[{"appid":620,"name":"Portal 2"},{"appid":70,"name":"Half-Life"}]}}' }, true
    local calls = make_mock_broker({
        ["http.request"] = function() return answer end,
        ["auth.request"] = function() return handle and { ok = true, handle = "key-0" } or { ok = false } end,
    })
    local function rows(now)
        local out, before = {}, #calls
        for i, row in ipairs(M.json_decode(ui_resolve(M.json_encode({ slot = "settings.steam-library", now_s = now }))).payload.rows) do
            out[i] = row.label .. ": " .. row.value
        end
        for i = before + 1, #calls do
            check(calls[i].method == "kv.get", "a card may only look: " .. calls[i].method)
        end
        return table.concat(out, " | ")
    end
    local function last_message()
        for i = #calls, 1, -1 do
            if calls[i].method == "jobs.progress" then return calls[i].params.message end
        end
    end
    check(M.json_decode(library_sync('{"now_s":1000}')).ok == true, "sync")
    check(last_message() == "2 juegos puestos al día", "what was done")
    for _, case in ipairs({ { 1030, "Hace un momento" }, { 1060, "Hace 1 minuto" }, { 8200, "Hace 2 horas" }, { 260200, "Hace 3 días" } }) do
        check(rows(case[1]) == "Última actualización: " .. case[2] .. " | Juegos: 2", "the card: " .. rows(case[1]))
    end
    -- One that fails says why, and is no update.
    answer = { status = 403, body = "" }
    local failed = M.json_decode(library_sync('{"now_s":9000}'))
    check(failed.ok == false and failed.error == "no se pudieron pedir tus juegos: Steam no acepta tu clave", "the reason: " .. tostring(failed.error))
    check(last_message() == failed.error and rows(1030) == "Última actualización: Hace un momento | Juegos: 2", "the last one that worked")
    -- The app refuses auth.request while a card is drawn, so this comes from the update.
    handle = false
    check(M.json_decode(library_sync('{"now_s":9000}')).ok == true, "no keys, no failure")
    check(rows(9000) == "Última actualización: Hace un momento | Juegos: 0 | Falta: Tu clave y tu número de Steam. Escríbelos aquí y actualiza", "what is missing: " .. rows(9000))
end)

-- ============================================================================
-- Test 10: Strict Steam Store Provenance for UI Contributions
-- ============================================================================

run_test("strict_steam_store_provenance", function()
    make_mock_broker({})

    -- Non-Steam (GOG) game with a numeric store_game_id MUST NOT get Steam actions
    local gog_actions = ui_resolve(M.json_encode({
        slot = "game.context_actions",
        game = { primary_source = "gog", store_game_id = "1207658924", is_installed = true },
    }))
    check(gog_actions == "null", "GOG game with numeric store_game_id must get 0 Steam context actions")

    -- Unsourced numeric store_game_id alone must NOT be assumed Steam
    local unknown_actions = ui_resolve(M.json_encode({
        slot = "game.context_actions",
        game = { store_game_id = "620", is_installed = true },
    }))
    check(unknown_actions == "null", "unsourced numeric store_game_id must not be assumed Steam")

    -- Explicit Steam source entry in sources[] MUST resolve Steam actions
    local multi_actions = M.json_decode(ui_resolve(M.json_encode({
        slot = "game.context_actions",
        game = {
            primary_source = "gog",
            store_game_id = "1207658924",
            sources = { { plugin_id = "steam-library", store_game_id = "620" } },
            is_installed = true,
        },
    })))
    check(#multi_actions.payload.actions == 2,
        "explicit Steam source entry resolves Steam context actions")

    -- Canonical plugin_id primary_source = "steam-library" MUST resolve Steam actions
    local plugin_src_actions = M.json_decode(ui_resolve(M.json_encode({
        slot = "game.context_actions",
        game = { primary_source = "steam-library", store_game_id = "620", is_installed = true },
    })))
    check(#plugin_src_actions.payload.actions == 2,
        "primary_source='steam-library' must emit Steam context actions")

    -- Non-empty non-Steam sources[] MUST reject even when a stray steam_appid field is present
    local stray_actions = ui_resolve(M.json_encode({
        slot = "game.context_actions",
        game = {
            steam_appid = "620",
            sources = { { plugin_id = "gog-library", store_game_id = "1207658924" } },
            is_installed = true,
        },
    }))
    check(stray_actions == "null", "non-empty non-Steam sources[] must reject stray steam_appid")
end)

-- ============================================================================
-- Test 14: Retained Fingerprints With Windows Backslashes Serialize as Valid JSON
-- ============================================================================

run_test("kv_fingerprints_json_escapes_backslashes", function()
    local captured_kv_raw = nil
    local retained_fp = '620|Portal 2|1|C:\\Program Files (x86)\\Steam\\steamapps\\common\\Portal 2 "Special"|12345|600'
    host_call = function(method, params_json)
        if method == "kv.get" then
            return M.json_encode({
                found = true,
                value = { ["620"] = retained_fp },
            })
        elseif method == "kv.set" then
            captured_kv_raw = params_json
            return '{"ok":true}'
        end
        return '{"ok":true}'
    end
    local res = M.json_decode(library_sync(M.json_encode({
        scan_local = false,
        owned_games_json = '{"response":{"games":[{"appid":440,"name":"Team Fortress 2","playtime_forever":120}]}}',
    })))
    check(res.ok == true and res.proposed == 1, "sync proposed new game while retaining legacy fingerprint")
    check(type(captured_kv_raw) == "string", "kv.set payload captured")
    local decoded_kv, derr = M.json_decode(captured_kv_raw)
    check(derr == nil and type(decoded_kv) == "table" and type(decoded_kv.value) == "table",
        "kv.set raw JSON with retained Windows backslashes must decode cleanly: " .. tostring(derr))
    check(decoded_kv.value["620"] == retained_fp, "retained Windows path fingerprint preserved verbatim")
    check(type(decoded_kv.value["440"]) == "string" and #decoded_kv.value["440"] == 16, "new game fingerprint saved")
end)

-- ============================================================================
-- Test 15: Escaped Quotes in Broker HTTP Envelope & Unchanged Re-Sync
-- ============================================================================

run_test("escaped_quotes_envelope_and_unchanged_resync", function()
    -- Build a >=4 KiB broker HTTP envelope with escaped quotes & backslashes in "name" and "description"
    local items = {}
    for i = 1, 15 do
        items[i] = '{\\"appid\\":' .. tostring(30000 + i)
            .. ',\\"name\\":\\"Tom Clancy\'s \\\\\\"Splinter\\\\\\" Edition ' .. tostring(i) .. '\\"'
            .. ',\\"playtime_forever\\":' .. tostring(i * 5)
            .. ',\\"description\\":\\"Notes with \\\\\\"quotes\\\\\\" and C:\\\\\\\\Steam\\\\\\\\path ' .. string.rep("x", 260) .. '\\"}'
    end
    local envelope = '{"status":200,"body":"{\\"response\\":{\\"games\\":[' .. table.concat(items, ",") .. ']}}"}'
    check(#envelope >= 4096, "expected >=4 KiB escaped envelope")

    local proposed_names = {}
    local kv_store = {}
    host_call = function(method, params_json)
        local p = M.json_decode(params_json)
        if method == "http.request" then
            return envelope
        elseif method == "auth.request" then return '{"ok":true,"handle":"key-0"}'
        elseif method == "kv.get" then
            local v = kv_store[p.key]
            if v == nil then return '{"found":false}' end
            return M.json_encode({ found = true, value = v })
        elseif method == "kv.set" then
            kv_store[p.key] = p.value
            return '{"ok":true}'
        elseif method == "games.propose" then
            proposed_names[#proposed_names + 1] = p.name
            return '{"ok":true}'
        end
        return '{"ok":true}'
    end

    local request = '{"scan_local":false}'
    local first = M.json_decode(library_sync(request))
    check(first.ok == true and first.proposed == 15, "one sync proposes every game")
    check(proposed_names[1] == 'Tom Clancy\'s "Splinter" Edition 1',
        "escaped quotes inside name must decode verbatim: " .. tostring(proposed_names[1]))
    local again = M.json_decode(library_sync(request))
    check(again.ok == true and again.proposed == 0 and again.skipped_unchanged == 15, "an unchanged library proposes nothing")
end)

-- ============================================================================
-- Test 16: Spaced Playtime, Float Fallback & Absent rtime_last_played
-- ============================================================================

run_test("spaced_playtime_float_fallback_and_absent_last_played", function()
    local items = {}
    for i = 1, 14 do
        local pt = (i == 1) and " 120" or ((i == 2) and " 12.5" or (" " .. tostring(i * 10)))
        items[i] = '{\\"appid\\": ' .. tostring(40000 + i)
            .. ', \\"name\\": \\"Spaced \\\\\\"Game\\\\\\" ' .. tostring(i) .. '\\"'
            .. ', \\"playtime_forever\\":' .. pt
            .. ', \\"description\\": \\"No last played field ' .. string.rep("pad", 90) .. '\\"}'
    end
    local envelope = '{"status":200,"body":"{\\"response\\": {\\"games\\": [' .. table.concat(items, ", ") .. ']}}"}'
    check(#envelope >= 4096, "expected >=4 KiB spaced GetOwnedGames envelope")

    local proposed_by_id = {}
    host_call = function(method, params_json)
        local p = M.json_decode(params_json)
        if method == "http.request" then return envelope
        elseif method == "auth.request" then return '{"ok":true,"handle":"key-0"}'
        elseif method == "kv.get" then return '{"found":false}'
        elseif method == "games.propose" then
            proposed_by_id[p.store_game_id] = p
            return '{"ok":true}'
        end
        return '{"ok":true}'
    end

    local res = M.json_decode(library_sync(M.json_encode({
        scan_local = false,
        sync_web_api = true,
    })))
    check(res.ok == true and res.proposed == 14, "all 14 spaced games proposed")
    check(proposed_by_id["40001"] ~= nil and proposed_by_id["40001"].playtime_baseline_s == 7200,
        "spaced playtime_forever: 120 must yield 7200s, got " .. tostring(proposed_by_id["40001"] and proposed_by_id["40001"].playtime_baseline_s))
    check(proposed_by_id["40001"].name == 'Spaced "Game" 1', "escaped name preserved with spaced JSON")
    check(proposed_by_id["40002"] ~= nil and proposed_by_id["40002"].playtime_baseline_s == 750,
        "float playtime_forever: 12.5 must fall back accurately to 750s instead of coercing to 0, got " .. tostring(proposed_by_id["40002"] and proposed_by_id["40002"].playtime_baseline_s))
end)

-- ============================================================================
-- Test 17: Only a complete scan may say that a game is not installed
-- ============================================================================

run_test("only_a_complete_scan_reports_uninstalls", function()
    local both = libraries({ "C:\\Steam", "620" }, { "D:\\Games", "400" })
    local other = "D:\\Games\\steamapps\\"
    local function scan(files)
        local proposals = {}
        make_mock_broker({
            ["fs.read"] = steam_disk(files),
            ["games.propose"] = function(p)
                proposals[p.store_game_id] = p
                return { ok = true }
            end,
        })
        local res = M.json_decode(library_sync('{"force":true,"steam_root":"c:/steam/","owned_games_json":'
            .. '"{\\"response\\":{\\"games\\":[{\\"appid\\":400},{\\"appid\\":620},{\\"appid\\":220}]}}"}'))
        return res, proposals
    end
    local function complete()
        return {
            ["c:/steam/steamapps/libraryfolders.vdf"] = both,
            [ROOT .. "appmanifest_620.acf"] = manifest(620, 4),
            [other .. "appmanifest_400.acf"] = manifest(400, 4),
        }
    end

    local res, proposals = scan(complete())
    check(res.local_scan_clean == true and res.local_installed == 2, "both libraries read")
    check(proposals["220"].is_installed == false, "a complete scan reports what is not installed")

    -- The apps map lists one game; the folder holds a second one.
    local files = complete()
    files[ROOT .. "appmanifest_220.acf"] = manifest(220, 4)
    res, proposals = scan(files)
    check(res.local_scan_clean == true and proposals["220"].is_installed == true, "every manifest in the folder counts")

    -- What Steam installs to run games is no game, whether or not its manifest is there.
    local tools = { "228980", "250820", "1070560", "1391110", "1628350", "1493710", "1887720", "2348590", "2805730" }
    local with_tools = complete()
    with_tools["c:/steam/steamapps/libraryfolders.vdf"] = libraries({ "C:\\Steam", "620 228980 1493710" }, { "D:\\Games", "400" })
    for i = 2, #tools do
        with_tools[ROOT .. "appmanifest_" .. tools[i] .. ".acf"] = manifest(tonumber(tools[i]), 4)
    end
    res, proposals = scan(with_tools)
    check(res.local_scan_clean == true and res.local_installed == 2, "the tools of Steam are neither games nor missing")
    for _, id in ipairs(tools) do
        check(proposals[id] == nil, "a tool of Steam was proposed: " .. id)
    end

    -- A leftover manifest never hides the real install in another library.
    files[other .. "appmanifest_620.acf"] = manifest(620, 0)
    res, proposals = scan(files)
    check(res.local_scan_clean == true and proposals["620"].is_installed == true
        and proposals["620"].install_directory == "C:\\Steam\\steamapps\\common\\Game620", "the installed copy wins")

    local broken = {
        ["an empty folder list"] = function(f) f["c:/steam/steamapps/libraryfolders.vdf"] = "" end,
        ["a list without folders"] = function(f) f["c:/steam/steamapps/libraryfolders.vdf"] = '"libraryfolders" { }' end,
        ["a folder without a path"] = function(f)
            f["c:/steam/steamapps/libraryfolders.vdf"] = '"libraryfolders" { "0" { "path" "C:\\\\Steam" } "1" { "label" "D" } }'
        end,
        ["an unplugged drive"] = function(f) f[other .. "appmanifest_400.acf"] = nil end,
        -- Moved to the unplugged drive: only the leftover manifest can be read.
        ["a leftover of a moved game"] = function(f)
            f[ROOT .. "appmanifest_400.acf"] = manifest(400, 0)
            f[other .. "appmanifest_400.acf"] = nil
        end,
        ["a manifest that is gone"] = function(f)
            f["c:/steam/steamapps/libraryfolders.vdf"] = libraries({ "C:\\Steam", "620 220" }, { "D:\\Games", "400" })
        end,
        ["a manifest without StateFlags"] = function(f) f[other .. "appmanifest_400.acf"] = manifest(400) end,
        ["a manifest of another app"] = function(f) f[other .. "appmanifest_400.acf"] = manifest(500, 4) end,
        ["a truncated manifest"] = function(f) f[other .. "appmanifest_400.acf"] = '"AppState" { "appid" "400"' end,
    }
    for name, spoil in pairs(broken) do
        files = complete()
        spoil(files)
        res, proposals = scan(files)
        check(res.local_scan_clean == false and #res.warnings > 0, name .. " must leave the scan incomplete")
        for _, id in ipairs({ "220", "400" }) do
            local p = proposals[id]
            check(p.is_installed ~= false and (p.is_installed or p.preserve_local_install_state == true),
                name .. " must not report " .. id .. " as uninstalled")
        end
        check(proposals["500"] == nil, name .. " must not install another app")
    end

    -- Old Steam versions list only the libraries outside the Steam folder.
    files = complete()
    files["c:/steam/steamapps/libraryfolders.vdf"] = '"LibraryFolders" { "1" "D:\\\\Games" }'
    files["c:/steam/steamapps/appmanifest_620.acf"] = manifest(620, 4)
    res = scan(files)
    check(res.local_scan_clean == true and res.local_installed == 2, "the Steam folder itself is always read")
end)

-- ============================================================================
-- Test 18: A write counts only when the host confirms it
-- ============================================================================

run_test("writes_need_a_confirmation", function()
    local answers = {}
    local function sync()
        local saved
        host_call = function(method, params_json)
            if method == "kv.set" then
                saved = M.json_decode(params_json).value
            end
            return answers[method] or (method == "kv.get" and '{"found":false}' or '{"ok":true}')
        end
        local res = M.json_decode(library_sync(
            '{"scan_local":false,"owned_games_json":"{\\"response\\":{\\"games\\":[{\\"appid\\":620}]}}"}'))
        return res, saved
    end
    local refusals = { "false", "null", "{}", "[]", '"ok"', '{"accepted":false}', '{"ok":true,"error":"full"}',
        '{"ok":true,"queued":false}', '{"status":500}', '{"game_id":0}' }
    for _, raw in ipairs(refusals) do
        answers = { ["games.propose"] = raw }
        local res, saved = sync()
        check(res.ok == false and res.proposed == 0 and saved == nil, raw .. " must not store a fingerprint")
        answers = { ["kv.set"] = raw }
        check(#sync().warnings == 1, raw .. " must report the fingerprints as unsaved")
    end
    for _, raw in ipairs({ "true", '{"ok":true}', '{"success":true}', '{"accepted":true}', '{"game_id":7}', '{"status":200}' }) do
        answers = { ["games.propose"] = raw }
        local res, saved = sync()
        check(res.ok == true and saved["620"] ~= nil, raw .. " confirms a proposal")
    end

    -- Many proposals: each reply counts for itself, also when it resembles the last one.
    for _, case in ipairs({
        { '{"game_id":5}', '{"game_id":6}', '{"game_id":0}', '{"game_id":7}', proposed = 3 },
        { '{"accepted":true,"id":1}', '{"accepted":false,"id":2}', '{"accepted":true,"id":3}', '{"error":"full","id":4}', proposed = 2 },
        { '{"status":200}', '{"status":500}', '{"status":200}', '{"status":404}', proposed = 2 },
    }) do
        local sent = 0
        host_call = function(method)
            if method == "games.propose" then
                sent = sent + 1
                return case[sent]
            end
            return method == "kv.get" and '{"found":false}' or '{"ok":true}'
        end
        local res = M.json_decode(library_sync('{"scan_local":false,"owned_games_json":'
            .. '"{\\"response\\":{\\"games\\":[{\\"appid\\":1},{\\"appid\\":2},{\\"appid\\":3},{\\"appid\\":4}]}}"}'))
        check(res.proposed == case.proposed and #res.errors == 4 - case.proposed, case[2] .. " is judged on its own")
    end

    local media = '{"appid":"620","game_id":7,"import_media":true,"appdetails_json":"{\\"620\\":{\\"success\\":true,'
        .. '\\"data\\":{\\"name\\":\\"P\\",\\"background\\":\\"https://cdn.akamai.steamstatic.com/a.jpg\\"}}}"}'
    for _, raw in ipairs(refusals) do
        answers = { ["media.import"] = raw }
        sync()
        local res = M.json_decode(metadata_resolve(media))
        check(#res.imported_media == 0 and #res.warnings == 1, raw .. " must not count as an import")
        answers = { ["launch.request"] = raw }
        sync()
        res = M.json_decode(action_invoke('{"action":"steam.open_store","appid":"620"}'))
        check(res.ok == false, raw .. " must not count as a launch")
    end
end)

run_test('recent_minutes_change_the_fingerprint_but_not_the_lifetime_total', function()
    local recent, requests = 10, 0
    local calls, kv = make_mock_broker({
        ['http.request'] = function()
            requests = requests + 1
            return { status_code = 200, body = '{"response":{"games":[{"appid":42,"name":"Demo","playtime_forever":0,"playtime_2weeks":' .. recent .. '}]}}' }
        end,
    })
    local function sync() return M.json_decode(library_sync('{"scan_local":false}')).proposed end
    check(sync() == 1 and sync() == 0, 'unchanged recent minutes')
    recent = 11
    check(sync() == 1 and requests == 3, 'one owned-games call per sync')
    check(kv.playtime_2weeks['42'] == 11, 'remember recent minutes outside the proposal')
    for _, call in ipairs(calls) do
        if call.method == 'games.propose' then
            check(not call.params.playtime_baseline_s and not call.params.playtime_2weeks, 'no fabricated total or field')
        end
    end
end)

print("steam-library tests passed: " .. tostring(passed) .. "/" .. tostring(passed))
