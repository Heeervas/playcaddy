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
    fn()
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
        elseif method == "jobs.progress" then
            return M.json_encode({ ok = true })
        end
        return M.json_encode({ ok = true })
    end
    return calls, kv_store
end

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

    -- Missing appid fails cleanly
    local _, err3 = M.parse_appmanifest_acf('"AppState" { "name" "NoId" }', "C:\\Steam")
    check(err3 ~= nil, "missing appid must fail")
end)

-- ============================================================================
-- Test 3: Steam Web API GetOwnedGames JSON Parser + Playtime Baseline
-- ============================================================================

run_test("owned_games_json_parser", function()
    local raw = [[
{
  "response": {
    "game_count": 2,
    "games": [
      {
        "appid": 620,
        "name": "Portal 2",
        "playtime_forever": 150,
        "rtime_last_played": 1701000000
      },
      {
        "appid": 570,
        "name": "Dota 2",
        "playtime_forever": 0,
        "rtime_last_played": 0
      }
    ]
  }
}
]]
    local games, err = M.parse_owned_games_json(raw)
    check(err == nil, "owned games parse failed: " .. tostring(err))
    check(#games == 2, "expected 2 owned games")
    check(games[1].appid == "620", "first appid")
    check(games[1].playtime_baseline_s == 9000, "150 min == 9000 s baseline")
    check(games[1].last_activity_unix == 1701000000, "last played unix")
    check(games[2].playtime_baseline_s == 0, "zero playtime")
    check(games[2].last_activity_unix == nil, "zero rtime_last_played normalized to nil")
end)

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
        ["fs.read"] = function(p)
            if string.find(p.path, "libraryfolders.vdf", 1, true) then
                return { content = vdf }
            elseif string.find(p.path, "appmanifest_620.acf", 1, true) then
                return { content = acf620 }
            end
            error("unexpected path: " .. tostring(p.path))
        end,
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
        steam_id = "76561198000000001",
        api_key = "ABCDEF1234567890ABCDEF1234567890",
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

    -- ui.resolve: game.badges, game.context_actions, settings.steam-library
    local ui_badges = M.json_decode(ui_resolve(M.json_encode({
        slot = "game.badges",
        game = { primary_source = "steam", store_game_id = "620", is_installed = true, install_size = 12884901888 },
    })))
    check(ui_badges.component == "badges" and #ui_badges.items == 2, "badges slot returns Steam + Installed")
    check(ui_badges.items[1].label == "Steam", "Steam badge label")
    check(string.find(ui_badges.items[2].label, "12.0 GB", 1, true) ~= nil, "size formatted in badge")

    local ui_actions = M.json_decode(ui_resolve(M.json_encode({
        slot = "game.context_actions",
        game = { primary_source = "steam", store_game_id = "620", is_installed = true },
    })))
    check(ui_actions.component == "actions" and #ui_actions.items == 2, "context actions count")
    check(ui_actions.items[1].label == "Open Steam Store", "open store action")
    check(ui_actions.items[2].label == "Verify Files" and ui_actions.items[2].enabled == true, "verify files action")

    local ui_settings = M.json_decode(ui_resolve(M.json_encode({ slot = "settings.steam-library" })))
    check(ui_settings.component == "metadata-rows" and #ui_settings.rows == 4, "settings rows")

    -- shutdown
    local stop_res = M.json_decode(shutdown("{}"))
    check(stop_res.ok == true, "shutdown ok")
end)

print("steam-library tests passed: " .. tostring(passed) .. "/" .. tostring(passed))
