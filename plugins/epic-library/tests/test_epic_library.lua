-- Append to src/main.lua as a single sandbox chunk, then call run_test(1), run_test(2)... until nil, so that
-- each test has the steps of a call of its own. The app is a stand-in with the messages of plugin-v1.md.
local tests, passed, calls, kv, refused, files, web, library = {}, 0

function host_call(method, raw)
    local p = decode(raw)
    calls[#calls + 1] = {method = method, p = p}
    if refused[method] then error('broker rejected request') end
    if method == 'fs.read' then return encode({files = files}) end
    if method == 'auth.request' then
        assert(p.provider == plugin)
        return p.flow and '{"ok":true}' or '{"ok":true,"handle":"word"}'
    end
    if method == 'http.request' then
        assert(p.auth_handle == 'word' and p.timeout_ms <= 10000 and p.max_response_bytes <= 900000)
        return web(p.url)
    end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    if method == 'games.query' then return encode({games = library, has_more = false}) end
    if method == 'jobs.progress' then return '{"ok":true}' end
    assert(#p.idempotency_key > 0)
    if method == 'kv.set' then kv[p.key] = encode(p.value) end
    return '{"ok":true,"accepted":true,"game_id":7}'
end

local function sent(method)
    local out = {}
    for _, call in ipairs(calls) do
        if call.method == method then out[#out + 1] = call.p end
    end
    return out
end
-- Every game proposed, by its id in the store.
local function proposed()
    local out, count = {}, 0
    for _, p in ipairs(sent('games.propose')) do
        for _, row in ipairs(p.games or {p}) do
            assert(not out[row.store_game_id])
            out[row.store_game_id], count = row, count + 1
        end
    end
    return out, count
end
local function reply_with(body)
    return function() return encode({status_code = 200, body = body}) end
end

-- What the app sends: the work, or the row of a game with its sources.
local WORK = '"job_id":4,"request_id":"job-4","now_s":1798452000,"generated_at":"2026-12-28T10:00:00Z"'
local function row_of(id, on_pc)
    return '"game_id":7,"game":{"id":7,"name":"Demo","is_installed":' .. tostring(on_pc) .. ',"store_game_id":"other","sources":['
        .. '{"game_id":7,"plugin_id":"steam-library","store_game_id":"other"},{"game_id":7,"plugin_id":"' .. plugin .. '","store_game_id":"' .. id .. '"}]}'
end
local OTHER = '"game_id":8,"game":{"id":8,"is_installed":true,"store_game_id":"other","sources":[{"game_id":8,"plugin_id":"steam-library","store_game_id":"other"}]}'
local function press(action, about)
    return decode(action_invoke('{"kind":"action.invoke",' .. WORK .. ',"action_id":"' .. store .. '.' .. action .. '"' .. (about and ',' .. about or '') .. '}'))
end
local function background() return decode(library_sync('{"kind":"library.sync",' .. WORK .. '}')) end
local function resolve(slot, about)
    local reply = decode(ui_resolve('{"slot":"' .. slot .. '","now_s":1' .. (about and ',' .. about or '') .. '}'))
    return reply ~= null and reply.payload or nil
end
local function said_well(reply, code)
    return reply.ok == false and reply.code == code and reply.error == said[code] and reply.error:find('^%u') and not reply.error:find('_')
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    calls, kv, refused, files, web, library = {}, {}, {}, list(), nil, list()
    tests[n][2]()
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

local ID, URI = 'Example', 'com.epicgames.launcher://apps/Example?action=launch&silent=true'
local FILE = {path = 'Manifests/A.item', content = [[{"CatalogItemId":"c1","AppName":"Example","DisplayName":"Demo","InstallLocation":"C:/Demo","InstallSize":512}]]}
local WEB = [[{"records":[null,{"catalogItemId":"c1","appName":"Example","title":"Online"},{"catalogItemId":"c2","appName":"Second","metadata":{"title":"Online"}},{"catalogItemId":"c3"}]}]]

test('without an account a sync does nothing, and the button says what to do', function()
    refused['auth.request'], refused['fs.read'] = true, true
    assert(background().ok and #sent('games.propose') == 0 and not kv.last)
    assert(said_well(press('sync'), 'no_account') and said_well(press('auth'), 'auth_failed'))
    assert(resolve('settings.' .. plugin).rows[1].value == 'Sin conectar')
end)

test('the games on this PC are proposed as installed, with how to open them', function()
    refused['auth.request'], files = true, {FILE}
    assert(press('sync').ok and sent('fs.read')[1].scope == store)
    local row = proposed()[ID]
    assert(row.name == 'Demo' and row.is_installed == true and row.install_directory == 'C:/Demo')
    assert(row.actions[1].path == URI and row.actions[1].name == PLAY and row.actions[1].is_play_action)
    assert(decode(kv.last).account == false and #sent('http.request') == 0)
end)

test('the account adds the rest and never says that a game is not installed', function()
    files, web = {FILE}, reply_with(WEB)
    assert(background().ok)
    local rows = proposed()
    assert(rows[ID].is_installed and rows["Second"].name == 'Online' and rows["Second"].is_installed == nil)
    refused['fs.read'], calls = true, {}
    assert(background().ok and next((proposed())))
    for _, row in pairs(proposed()) do assert(row.is_installed == nil and row.install_directory == nil) end
    assert(resolve('settings.' .. plugin).rows[1].value == 'Conectada')
end)

test('an answer of the store that is no list, or a refused write, is a failure said in plain words', function()
    web = function() return '{"status_code":429,"body":"slow down"}' end
    assert(said_well(background(), 'web_failed'))
    web, files = reply_with('<html>'), {FILE}
    assert(said_well(background(), 'web_failed') and proposed()[ID])
    refused['games.propose'] = true
    assert(said_well(press('sync'), 'not_saved'))
    files, refused = {{path = 'x/unknown.txt', content = '?'}}, {['auth.request'] = true}
    assert(said_well(press('sync'), 'unreadable'))
end)

test('the button opens exactly the game of the row, under the id of this store', function()
    local about = row_of(ID, true)
    local action = resolve('game.context_actions', about).actions[1]
    assert(action.id == store .. '.play' and action.label == PLAY and resolve('game.badges', about).badges[1].label == label)
    assert(press('play', about).ok)
    local launch = sent('launch.request')[1]
    assert(launch.path == URI and launch.game_id == 7 and launch.idempotency_key:find('job-4', 1, true))
    refused['launch.request'] = true
    assert(said_well(press('play', about), 'not_launched'))
end)

test('no button for a game it cannot open', function()
    for _, about in ipairs({OTHER, row_of('bad id&x=1', true), row_of(ID, false)}) do
        assert(not resolve('game.context_actions', about) and not press('play', about).ok)
    end
    assert(not resolve('game.badges', OTHER) and #sent('launch.request') == 0 and said_well(press('play', OTHER), 'not_here'))
    assert(said_well(press('other'), 'unknown_action'))
end)

test('the settings say how many games there are', function()
    library = {{id = 1, store = store, is_installed = true}, {id = 2, store = store}, {id = 3, store = 'steam', is_installed = true}, {id = 4}}
    kv.last = '{"account":true,"at":"2026-12-28T10:00:00Z"}'
    local rows = resolve('settings.' .. plugin).rows
    assert(rows[2].value == '28/12/2026' and rows[3].value == '2' and rows[4].value == '1')
end)

test('the id is the AppName, extras and half installs are not games, and the .item file wins', function()
    refused['auth.request'] = true
    files = {{path = 'LauncherInstalled.dat', content = [[{"InstallationList":[{"AppName":"Example","InstallLocation":"D:/Other"},{"ArtifactId":"Solo","InstallLocation":"D:/Solo"}]}]]}, FILE,
        {path = 'B.item', content = '{"AppName":"Extra","MainGameAppName":"Example","DisplayName":"Extra","InstallLocation":"C:/Demo"}'},
        {path = 'C.item', content = '{"AppName":"Half","DisplayName":"Half","bIsIncompleteInstall":true}'}}
    assert(background().ok)
    local rows, count = proposed()
    assert(count == 2 and rows.Example.install_directory == 'C:/Demo' and rows.Example.install_size == 512 and rows.Solo.install_directory == 'D:/Solo')
end)

-- A game that is not here cannot be added without a name, and must not spoil the others.
test('a game without a name is sent alone', function()
    web = reply_with([[{"records":[{"appName":"Unnamed"},{"appName":"A","title":"A"},{"appName":"B","title":"B"}]}]])
    background()
    local writes = sent('games.propose')
    assert(#writes == 2 and writes[1].store_game_id == 'Unnamed' and #writes[2].games == 2)
end)

test('unsafe folders stay out', function()
    for _, path in ipairs({'\\\\server\\share', 'C:/a/../b', 'C:a', 'bad|dir', 'a:b'}) do assert(not safe_dir(path), path) end
    assert(safe_dir('D:\\Juegos\\Demo') and safe_dir('/opt/demo'))
end)

-- Plain Lua has io and no step limit, so it can run them all at once.
if io then
    for n in ipairs(tests) do run_test(n) end
end
