-- Concatenate after src/main.lua; synthetic broker, no modules.
local file = {path = 'installerdata.xml', content = [[<?xml version="1.0"?><game><!-- <offerId>wrong</offerId> --><offerId> OFFER:42 </offerId><gameTitle locale="en">Demo™</gameTitle><installLocation>C:\Demo</installLocation><executable>Demo.exe</executable></game>]]}
local web = [[{"entitlements":[null,{"offerId":"OFFER:42","displayName":"Online","status":"ACTIVE"}]}]]
local context = {source = 'ea', store_game_id = 'OFFER:42'}
local uri = 'origin2://game/launch/?offerIds=OFFER:42'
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
    assert(decode(ui_resolve('{"slot":"settings.ea-library"}')).component == 'metadata-rows')
    assert(decode(shutdown('{}')).ok and not next(calls))
end)

test('one proposal per ID, installed data wins and progress is passive', function()
    local result = decode(job_run('{"kind":"ea.sync","sync_web_api":true,"job_id":8}'))
    assert(result.ok and result.proposed == 1)
    assert(decode(calls['fs.read'][1]).scope == 'ea')
    assert(decode(calls['http.request'][1]).url:find('https://api1.origin.com/', 1, true) == 1)
    local row = decode(calls['games.propose'][1])
    assert(row.plugin_id == 'ea-library' and row.store_game_id == context.store_game_id)
    assert(row.name == 'Demo™' and row.is_installed and row.install_directory == 'C:\\Demo')
    assert(row.launch_executable == 'Demo.exe' and row.actions[1].path == uri)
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
    p.web_json = '{"entitlements":null,"entitlements":[]}'
    assert(decode(library_sync(encode({scan_local = false, web_json = p.web_json}))).web_failed)
    assert(not calls['games.propose'])
    assert(decode('{"key":null}').key == nil)
end)

test('only interactive auth requests broker sign-in; secrets stay out of responses', function()
    assert(not decode(job_run('{"kind":"ea.auth"}')).ok and not next(calls))
    local action = '{"action":"ea.auth"}'
    assert(action_invoke(action) == '{"ok":true}')
    local auth = decode(calls['auth.request'][1])
    assert(auth.provider == 'ea-library' and auth.redirect_uri == 'playcaddy://auth/ea-library')
    denied = 'auth.request'
    assert(decode(action_invoke(action)).error == 'auth_failed')
end)

test('exact provenance for badges, action and launch, never just a matching ID', function()
    local p = {slot = 'game.badges', game = context}
    assert(decode(ui_resolve(encode(p))).payload.badges[1].id == 'ea-store')
    p.slot = 'game.context_actions'
    local act = decode(ui_resolve(encode(p))).payload.actions[1]
    local args = act.params
    args.action, args.request_id = act.id, 'click:1'
    assert(decode(action_invoke(encode(args))).ok)
    assert(decode(calls['launch.request'][1]).path == uri)
    args.source = 'not-ea'
    assert(not decode(action_invoke(encode(args))).ok and #calls['launch.request'] == 1)
    local encoded = encode(p)
    for _, source in ipairs({'null', '"not-ea"'}) do
        local raw = encoded:gsub('"source":"ea"', '"source":' .. source)
        assert(ui_resolve(raw) == 'null')
        assert(ui_resolve((raw:gsub('context_actions', 'badges'))) == 'null')
    end
end)

test('HTTP and write failures are not reported as success', function()
    http = '{"status_code":429}'
    denied = 'games.propose'
    local result = decode(action_invoke('{"action":"ea.sync","sync_web_api":true}'))
    assert(not result.ok and result.web_failed and result.rejected == 1 and result.proposed == 0)
    assert(decode(calls['jobs.progress'][2]).status == 'failed' and not calls['auth.request'])
end)

test('unbalanced XML, DTD and duplicate identities are not installations', function()
    for _, xml in ipairs({'<a><offerId>A</offerId>', '<!DOCTYPE a><a><offerId>A</offerId></a>',
        '<a><offerId>A</offerId><offerId>B</offerId></a>'}) do
        local raw = encode({files = {{path = 'installerdata.xml', content = xml}}})
        assert(decode(library_sync(raw)).local_failed)
    end
    assert(not calls['games.propose'])
end)

test('garbage, nested tags and malformed declarations fail closed', function()
    for _, xml in ipairs({'junk<a><offerId>A</offerId></a>', '<a x=<bad><offerId>A</offerId></a>',
        '<?xml version="1.0"><a><offerId>A</offerId></a>', '<a><?xml version="1.0"?><offerId>A</offerId></a>',
        '<?xmlbad?><a><offerId>A</offerId></a>'}) do
        assert(not installer(xml), xml)
    end
end)

test('install metadata, inactive entitlements, null offers and URI injection', function()
    local result = decode(library_sync([[{"files":[{"path":"D:/More/install.json","content":{"offerId":"OFFER:42","gameTitle":"More"}}],"web_json":{"entitlements":[{"offerId":null,"productId":"OFFER:42"},{"offerId":"BAD&x=3"},{"offerId":"B","status":"DISABLED"}]}}]]))
    assert(result.ok and result.proposed == 1 and decode(calls['games.propose'][1]).install_directory == 'D:/More')
end)

test('EA App scheme is explicit and never a caller-provided URI', function()
    local raw = [[{"action":"ea.play","source":"ea-library","store_game_id":"OFFER:42","request_id":"a","launch_scheme":"ea"}]]
    assert(decode(action_invoke(raw)).ok)
    assert(decode(calls['launch.request'][1]).path == 'ea://launchgame/OFFER:42')
end)

test('unsafe launch and installation paths stay out of proposals', function()
    local unsafe = {[[..\..\Windows\System32\cmd.exe]], 'powershell.exe', [[\\server\share\Game.exe]],
        'bin/Game&Other.exe', 'bin/../Game.exe', [[bin\PwSh.CmD. ]], 'C:Game.exe', '/Game.exe', 'G\tame.exe'}
    local info = {offerId = 'A', installLocation = [[\\server\Games]], installDir = 'bad|dir'}
    local files = {{path = 'C:/Demo/install.json', content = info}}
    for _, path in ipairs(unsafe) do
        info.executable = path
        local rows = {}
        assert(scan(files, rows) and rows.A.launch_executable == nil, path)
        assert(rows.A.install_directory == 'C:/Demo')
    end
end)

test('invalid offer, directory and title fields fall through independently', function()
    local info = {offerId = '', offerID = 'A', installLocation = 0, installDir = 'D:/Demo',
        displayName = '   ', gameTitle = 'Local'}
    local rows = {}
    assert(scan({{path = 'install.json', content = info}}, rows))
    local row = rows.A
    assert(row.store_game_id == 'A' and row.name == 'Local' and row.install_directory == 'D:/Demo')
    local item = {offerId = 0, offerID = '', productId = 'B', displayName = '', title = ' ', name = 'Web'}
    assert(web_games(setmetatable({item}, array)).B.name == 'Web')
end)

test('BOM and empty translations preserve the previous title', function()
    local xml = '\239\187\191' .. [[<?xml version="1.0"?><game><offerId>A</offerId>
        <gameTitle>First</gameTitle><gameTitle locale="es"> </gameTitle></game>]]
    local rows = {}
    assert(scan({{path = file.path, content = xml}}, rows) and rows.A.name == 'First')
end)

test('oversized XML fails locally without scanning or proposing', function()
    local xml = '<game><offerId>A</offerId></game>' .. string.rep(string.rep(' ', 256), 256)
    assert(not installer(xml))
    local raw = '{"files":[{"path":"installerdata.xml","content":"' .. xml .. '"}]}'
    assert(decode(library_sync(raw)).local_failed and not calls['games.propose'])
end)

print('ea-library: ' .. passed .. ' passed')
return passed
