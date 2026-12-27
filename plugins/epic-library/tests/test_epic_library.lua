-- Concatenate after src/main.lua; synthetic broker, no modules.
local file = {path = 'Example.item', content = [[{"CatalogItemId":"A1","AppName":"Example","DisplayName":"Demo\u2122","InstallLocation":"C:\\Demo","InstallSize":512,"LaunchExecutable":"Demo.exe"}]]}
local web = [[{"records":[null,{"catalogItemId":"A1","title":"Online","appName":"Example"}]}]]
local context = {source = 'epic', store_game_id = 'A1', app_name = 'Example'}
local uri = 'com.epicgames.launcher://apps/Example?action=launch&silent=true'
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
    assert(decode(ui_resolve('{"slot":"settings.epic-library"}')).component == 'metadata-rows')
    assert(decode(shutdown('{}')).ok and not next(calls))
end)

test('one proposal per ID, installed data wins and progress is passive', function()
    local result = decode(job_run('{"kind":"epic.sync","sync_web_api":true,"job_id":8}'))
    assert(result.ok and result.proposed == 1)
    assert(decode(calls['fs.read'][1]).scope == 'epic')
    assert(decode(calls['http.request'][1]).url:find('https://library-service.live.use1a.on.epicgames.com/', 1, true) == 1)
    local row = decode(calls['games.propose'][1])
    assert(row.plugin_id == 'epic-library' and row.store_game_id == context.store_game_id)
    assert(row.name == 'Demo™' and row.is_installed and row.install_directory == 'C:\\Demo')
    assert(row.launch_executable == 'Demo.exe' and row.actions[1].path == uri)
    assert(row.install_size == 512)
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
    p.web_json = '{"records":null,"records":[]}'
    assert(decode(library_sync(encode({scan_local = false, web_json = p.web_json}))).web_failed)
    assert(not calls['games.propose'])
    assert(decode('{"key":null}').key == nil)
end)

test('only interactive auth requests broker sign-in; secrets stay out of responses', function()
    assert(not decode(job_run('{"kind":"epic.auth"}')).ok and not next(calls))
    local action = '{"action":"epic.auth"}'
    assert(action_invoke(action) == '{"ok":true}')
    local auth = decode(calls['auth.request'][1])
    assert(auth.provider == 'epic-library' and auth.redirect_uri == 'playcaddy://auth/epic-library')
    denied = 'auth.request'
    assert(decode(action_invoke(action)).error == 'auth_failed')
end)

test('exact provenance for badges, action and launch, never just a matching ID', function()
    local p = {slot = 'game.badges', game = context}
    assert(decode(ui_resolve(encode(p))).payload.badges[1].id == 'epic-store')
    p.slot = 'game.context_actions'
    local act = decode(ui_resolve(encode(p))).payload.actions[1]
    local args = act.params
    args.action, args.request_id = act.id, 'click:1'
    assert(decode(action_invoke(encode(args))).ok)
    assert(decode(calls['launch.request'][1]).path == uri)
    args.source = 'not-epic'
    assert(not decode(action_invoke(encode(args))).ok and #calls['launch.request'] == 1)
    local encoded = encode(p)
    for _, source in ipairs({'null', '"not-epic"'}) do
        local raw = encoded:gsub('"source":"epic"', '"source":' .. source)
        assert(ui_resolve(raw) == 'null')
        assert(ui_resolve((raw:gsub('context_actions', 'badges'))) == 'null')
    end
end)

test('HTTP and write failures are not reported as success', function()
    http = '{"status_code":429}'
    denied = 'games.propose'
    local result = decode(action_invoke('{"action":"epic.sync","sync_web_api":true}'))
    assert(not result.ok and result.web_failed and result.rejected == 1 and result.proposed == 0)
    assert(decode(calls['jobs.progress'][2]).status == 'failed' and not calls['auth.request'])
end)

test('LauncherInstalled.dat merges by ItemId without shadowing richer item data', function()
    local dat = {path = 'LauncherInstalled.dat', content = {InstallationList = {
        {AppName = 'Example', ItemId = 'A1', InstallLocation = 'D:\\Other'},
        {AppName = 'Solo', ItemId = 'A2', InstallLocation = 'D:\\Solo'}}}}
    assert(decode(library_sync(encode({files = {dat, file}}))).proposed == 2)
    for _, write in ipairs(calls['games.propose']) do
        local row = decode(write)
        if row.store_game_id == 'A2' then
            assert(row.install_directory == 'D:\\Solo' and row.is_installed and row.app_name == 'Solo')
        else
            assert(row.install_directory == 'C:\\Demo' and row.install_size == 512)
        end
    end
end)

test('catalog supplies title and missing AppName, invalid launch identifiers fail closed', function()
    local row = decode(metadata_resolve([[{"store_game_id":"A1","web_json":{"records":[{"catalogItemId":"A1","appName":null}]},"catalog_json":{"A1":{"title":"Catalog","appName":"Example"}}}]]))
    assert(row.name == 'Catalog' and row.actions[1].path == uri)
    assert(ui_resolve('{"slot":"game.context_actions","source":"epic","store_game_id":"A1","app_name":"X?action=other"}') == 'null')
end)

test('a conflicting primary source cannot acquire Epic actions', function()
    local raw = [[{"slot":"game.context_actions","source":"epic","primary_source":"gog-library","store_game_id":"A1","app_name":"Example"}]]
    assert(ui_resolve(raw) == 'null')
end)

test('unsafe launch and installation paths stay out of proposals', function()
    local unsafe = {[[..\..\Windows\System32\cmd.exe]], 'powershell.exe', [[\\server\share\Game.exe]],
        'bin/Game&Other.exe', 'bin/../Game.exe', [[bin\PwSh.CmD. ]], 'C:Game.exe', '/Game.exe', 'G\tame.exe'}
    local item, rows = decode(file.content), {}
    local files = {{path = file.path, content = item}}
    for _, path in ipairs(unsafe) do
        item.LaunchExecutable = path
        assert(scan(files, rows) and rows.A1.launch_executable == nil, path)
    end
    item.InstallLocation = [[\\server\Games]]
    assert(not scan(files, {}))
end)

test('invalid catalog, app and installation fields fall through independently', function()
    local dat = {path = 'LauncherInstalled.dat', content = {InstallationList = setmetatable({
        {AppName = '', ArtifactId = 'Example', ItemId = 0, CatalogItemId = 'A1', InstallLocation = 'D:/Demo'}}, array)}}
    local rows = {}
    assert(scan({dat}, rows) and rows.A1.app_name == 'Example')
    local item = {catalogItemId = '', id = 'A1', title = 0, displayName = ' ', metadata = {title = 'Meta'},
        appName = 0, artifactId = ''}
    local catalog = {A1 = {title = '   ', appName = 'Example'}}
    local row = web_games(setmetatable({item}, array), {catalog_json = catalog}).A1
    assert(row.name == 'Meta' and row.app_name == 'Example')
end)

print('epic-library: ' .. passed .. ' passed')
return passed
