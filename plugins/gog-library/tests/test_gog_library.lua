-- Concatenate after src/main.lua; synthetic broker, no modules.
local file = {path = 'C:\\Demo\\goggame-42.info', content = [[{"gameId":"42","name":"Demo\u2122","playTasks":[null,{"path":"manual.pdf"},{"isPrimary":true,"path":"Demo.exe","workingDir":"bin"}]}]]}
local web = [[{"products":[null,{"id":42,"title":"Online"}]}]]
local context = {source = 'gog', store_game_id = '42'}
local uri = 'goggalaxy://openGameView/42'
local passed, calls, denied, http = 0
local web_reply = encode({status_code = 200, body = web})
local files_reply = encode({files = {file}})

function host_call(method, raw)
    local list = calls[method] or {}
    calls[method] = list
    list[#list + 1] = raw
    if method == denied then error('denied') end
    if method == 'fs.read' then return files_reply end
    if method == 'http.request' then return http end
    if method == 'auth.request' then return '{"ok":true,"token":"private"}' end
    return 'true'
end

local function test(name, fn)
    calls, denied, http = {}, nil, web_reply
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('lifecycle and settings stay offline', function()
    assert(decode(initialize('{}')).protocol == 1)
    assert(decode(ui_resolve('{"slot":"settings.gog-library"}')).component == 'metadata-rows')
    assert(decode(shutdown('{}')).ok and not next(calls))
end)

test('one proposal per ID, installed data wins and progress is passive', function()
    local result = decode(job_run('{"kind":"gog.sync","sync_web_api":true,"job_id":8}'))
    assert(result.ok and result.proposed == 1)
    assert(decode(calls['fs.read'][1]).scope == 'gog')
    assert(decode(calls['http.request'][1]).url:find('https://embed.gog.com/', 1, true) == 1)
    local row = decode(calls['games.propose'][1])
    assert(row.plugin_id == 'gog-library' and row.store_game_id == context.store_game_id)
    assert(row.name == 'Demo™' and row.is_installed and row.install_directory == 'C:\\Demo')
    assert(row.launch_executable == 'Demo.exe' and row.actions[1].path == uri)
    assert(row.working_dir == 'bin')
    local events = calls['jobs.progress']
    assert(decode(events[1]).job_id == 8 and decode(events[2]).percent == 100 and not calls['auth.request'])
end)

test('web-only and failed scans never clear local state', function()
    local first = decode(library_sync('{"scan_local":false,"sync_web_api":true}'))
    assert(first.ok and not calls['fs.read'])
    denied = 'fs.read'
    local second = decode(library_sync('{"sync_web_api":true}'))
    assert(not second.ok and second.local_failed and second.proposed == 1)
    for _, write in ipairs(calls['games.propose']) do
        assert(not write:find('is_installed', 1, true) and not write:find('install_directory', 1, true))
        local row = decode(write)
        assert(row.name == 'Online' and row.is_installed == nil and row.install_size == nil)
        assert(row.install_directory == nil and row.launch_executable == nil)
    end
end)

test('retry keys are stable but a changed payload has a different key', function()
    local raw = '{"scan_local":false,"web_json":' .. web .. '}'
    library_sync(raw)
    library_sync(raw)
    library_sync((raw:gsub('Online', 'Updated')))
    local writes = calls['games.propose']
    local function key(i) return assert(writes[i]:match('"idempotency_key":"([^"]+)"')) end
    local first = key(1)
    assert(#first <= 64 and first == key(2) and first ~= key(3))
end)

test('null object fields fall back; duplicate after null rejects the page', function()
    local p = {store_game_id = context.store_game_id, web_json = web}
    assert(decode(metadata_resolve(encode(p))).name == 'Online')
    p.web_json = '{"products":null,"products":[]}'
    assert(decode(library_sync(encode({scan_local = false, web_json = p.web_json}))).web_failed)
    assert(not calls['games.propose'])
    assert(decode('{"key":null}').key == nil)
end)

test('only interactive auth requests broker sign-in; secrets stay out of responses', function()
    assert(not decode(job_run('{"kind":"gog.auth"}')).ok and not next(calls))
    local action = '{"action":"gog.auth"}'
    assert(action_invoke(action) == '{"ok":true}')
    local auth = decode(calls['auth.request'][1])
    assert(auth.provider == 'gog-library' and auth.redirect_uri == 'playcaddy://auth/gog-library')
    denied = 'auth.request'
    assert(decode(action_invoke(action)).error == 'auth_failed')
end)

test('exact provenance for badges, action and launch, never just a matching ID', function()
    local p = {slot = 'game.badges', game = context}
    assert(decode(ui_resolve(encode(p))).payload.badges[1].id == 'gog-store')
    p.slot = 'game.context_actions'
    local act = decode(ui_resolve(encode(p))).payload.actions[1]
    local args = act.params
    args.action, args.request_id = act.id, 'click:1'
    assert(decode(action_invoke(encode(args))).ok)
    assert(decode(calls['launch.request'][1]).path == uri)
    args.source = 'not-gog'
    assert(not decode(action_invoke(encode(args))).ok and #calls['launch.request'] == 1)
    local encoded = encode(p)
    for _, source in ipairs({'null', '"not-gog"'}) do
        local raw = encoded:gsub('"source":"gog"', '"source":' .. source)
        assert(ui_resolve(raw) == 'null')
        assert(ui_resolve((raw:gsub('context_actions', 'badges'))) == 'null')
    end
end)

test('HTTP and write failures are not reported as success', function()
    http = '{"status_code":429}'
    denied = 'games.propose'
    local result = decode(action_invoke('{"action":"gog.sync","sync_web_api":true}'))
    assert(not result.ok and result.web_failed and result.rejected == 1 and result.proposed == 0)
    assert(decode(calls['jobs.progress'][2]).status == 'failed' and not calls['auth.request'])
end)

test('primary spelling, null workingDir fallback and mismatched filename', function()
    local info = {path = 'goggame-42.info', content = [[{"gameId":42,"workingDir":"fallback","playTasks":[{"primary":true,"path":"Game.exe","workingDir":null}]}]]}
    assert(decode(library_sync(encode({files = {info}}))).ok)
    assert(decode(calls['games.propose'][1]).working_dir == 'fallback')
    info.path = 'goggame-5.info'
    assert(decode(library_sync(encode({files = {info}}))).local_failed)
    assert(#calls['games.propose'] == 1)
end)

test('account IDs deduplicate, unsafe and imprecise numeric IDs cannot launch', function()
    local result = decode(library_sync([[{"scan_local":false,"web_json":{"owned":[42,null,"42",0,9007199254740992,"43/other"]}}]]))
    assert(result.proposed == 1 and decode(calls['games.propose'][1]).actions[1].path == uri)
end)

test('oversized account page is rejected before proposals', function()
    local raw = [[{"scan_local":false,"web_json":{"owned":[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17]}}]]
    assert(decode(library_sync(raw)).error == 'page_too_large' and not calls['games.propose'])
end)

test('unsafe launch and installation paths stay out of proposals', function()
    local unsafe = {[[..\..\Windows\System32\cmd.exe]], 'powershell.exe', [[\\server\share\Game.exe]],
        'bin/Game&Other.exe', 'bin/../Game.exe', [[bin\PwSh.CmD. ]], 'C:Game.exe', '/Game.exe', 'G\tame.exe'}
    local task = {primary = true, path = 'bin/Game.exe', workingDir = 'a&b'}
    local first = {primary = true}
    local info = {gameId = 42, workingDir = [[..\outside]], playTasks = setmetatable({first, task}, array)}
    local files = {{path = [[\\server\Games\goggame-42.info]], content = info}}
    for _, path in ipairs(unsafe) do
        first.path = path
        local rows = {}
        assert(scan(files, rows))
        local row = rows['42']
        assert(row.launch_executable == 'bin/Game.exe', path)
        assert(row.working_dir == nil and row.install_directory == nil)
    end
end)

test('invalid product IDs and titles yield to valid alternatives', function()
    for _, invalid in ipairs({0, '', '   '}) do
        local item = {id = invalid, gameId = 42, title = invalid, name = 'Fallback'}
        local rows = web_games(setmetatable({item}, array))
        assert(rows['42'].name == 'Fallback')
    end
end)

print('gog-library: ' .. passed .. ' passed')
return passed
