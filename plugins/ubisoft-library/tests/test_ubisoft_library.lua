-- Concatenate after src/main.lua. All fixtures and broker replies are synthetic.
local passed = 0
local calls, replies, denied
local function test(name, fn)
    calls, replies, denied = {}, {}, nil
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

function host_call(method, raw)
    if method == 'jobs.progress' then
        calls.progress = raw
        return 'true'
    end
    local params = decode(raw)
    calls[method] = calls[method] or {}
    local list = calls[method]
    list[#list + 1] = params
    if denied == method then error('denied') end
    if method == 'http.request' then return replies.http[#list] end
    return replies[method] or '{"ok":true,"error":null}'
end

local function proposals()
    local result = {}
    for _, row in ipairs(calls['games.propose']) do
        assert(row.plugin_id == 'ubisoft-library' and row.source == 'ubisoft')
        assert(not result[row.store_game_id] and #row.idempotency_key > 0)
        result[row.store_game_id] = row
    end
    return result
end

test('handshake, settings, shutdown and unknown handlers', function()
    assert(decode(initialize('{}')).protocol == 1)
    assert(decode(ui_resolve('{"slot":"settings.ubisoft-library"}')).component == 'metadata-rows')
    assert(not decode(action_invoke('{"action":"other.sync"}')).ok)
    assert(not decode(job_run('{"kind":"other.sync"}')).ok)
    assert(decode(shutdown('{}')).ok and not next(calls))
end)

test('explicit browser sign-in uses the provider callback and never returns secrets', function()
    replies['auth.request'] = '{"ok":true,"token":"private"}'
    local request = '{"action":"ubisoft.auth"}'
    local result = action_invoke(request)
    local auth = calls['auth.request'][1]
    assert(decode(result).ok and not result:find('private'))
    assert(auth.provider == 'ubisoft-library' and auth.flow == 'system_browser')
    assert(auth.redirect_uri == 'playcaddy://auth/ubisoft-library')
    denied = 'auth.request'
    assert(decode(action_invoke(request)).error == 'auth_failed')
end)

test('badges and actions require positive, unambiguous provenance', function()
    local badge = '{"slot":"game.badges","game":{"store_game_id":"42","primary_source":"ubisoft"}}'
    assert(decode(ui_resolve(badge)).component == 'badges')
    assert(ui_resolve('{"slot":"game.badges","source":"not-ubisoft","store_game_id":"42"}') == 'null')
    assert(ui_resolve('{"slot":"game.badges","plugin_id":"ubisoft-library","store_game_id":"42"}') == 'null')
    assert(ui_resolve('{"slot":"game.context_actions","source":"ubisoft","source_plugin":"other","store_game_id":"42"}') == 'null')
    assert(ui_resolve('{"slot":"game.context_actions","store_game_id":"42"}') == 'null')
    assert(not next(calls))
end)

local web = {games = {{launchId = '42', name = 'Test', installPath = 'C:/Wrong', installed = false}}}

test('web-only proposals never overwrite local state, even with misleading fields', function()
    local summary = decode(library_sync(encode({scan_local = false, web_json = web})))
    local row = proposals()['42']
    assert(summary.ok and summary.proposed == 1 and not calls['fs.read'])
    assert(row.name == 'Test' and row.is_installed == nil and row.install_directory == nil)
    assert(row.actions[1].path == 'uplay://launch/42/0' and row.actions[1].is_play_action)
end)

test('empty record arrays succeed but empty objects fail for both sources', function()
    assert(#scan({files = {{content = ' [ ] '}}}) == 0)
    assert(#web_page({web_json = '[]'}, {}) == 0)
    assert(scan({files = {{content = '{}'}}}) == nil)
    assert(web_page({web_json = '{}'}, {}) == nil)
end)

test('broken file discards partial install data but still reports successful account writes', function()
    replies['fs.read'] = encode({files = {{content = {launchId = '42', installPath = 'D:/Test'}},
        {content = '{broken'}}})
    replies.http = {encode({status_code = 200, body = encode(web)})}
    local result = decode(job_run('{"kind":"ubisoft.sync","sync_web_api":true}'))
    assert(calls['fs.read'][1].scope == 'ubisoft' and calls['http.request'][1].provider == 'ubisoft-library')
    assert(not result.ok and result.local_failed and not result.web_failed and result.proposed == 1)
    local row = proposals()['42']
    assert(row.is_installed == nil and row.install_directory == nil)
    assert(decode(calls.progress).status == 'failed' and not calls['auth.request'])
end)

test('web failure does not suppress valid installs or turn a rejected proposal into success', function()
    replies.http = {'{"status_code":429}'}
    replies['games.propose'] = 'null'
    local result = decode(action_invoke(encode({action = 'ubisoft.sync', sync_web_api = true,
        files = {{content = {launchId = '42', installPath = 'D:/Test'}}}})))
    assert(not result.ok and result.web_failed and result.rejected == 1 and result.proposed == 0)
    assert(proposals()['42'].is_installed)
end)

test('metadata selection has no writes and invalid IDs cannot create launch URIs', function()
    local request = {store_game_id = '42', web_json = web}
    assert(decode(metadata_resolve(encode(request))).actions[1].path == 'uplay://launch/42/0')
    request.store_game_id = '42/../../bad'
    assert(metadata_resolve(encode(request)) == 'null' and not next(calls))
end)

test('retries preserve keys but different names and directories cannot collide', function()
    local function key(name, path)
        local file = {content = {launchId = '42', name = name, installPath = path}}
        assert(decode(library_sync(encode({files = {file}}))).ok)
        local writes = calls['games.propose']
        return writes[#writes].idempotency_key
    end
    local original = key('Alpha:Beta', 'X:/Game')
    assert(original == key('Alpha:Beta', 'X:/Game'))
    assert(original ~= key('Alpha', 'Beta:X:/Game'))
    assert(original ~= key('Alpha:Beta', 'Y:/Game'))
end)

test('launch uses only a safe canonical identifier, exact store and per-click key', function()
    local ui = decode(ui_resolve('{"slot":"game.context_actions","source":"ubisoft","store_game_id":"42"}'))
    local action = ui.payload.actions[1]
    local p = action.params
    p.action, p.request_id, p.path = action.id, 'click:"1"', 'file:///other'
    assert(decode(action_invoke(encode(p))).ok)
    p.request_id = 'click:2'
    assert(decode(action_invoke(encode(p))).ok)
    p.source = 'other'
    assert(not decode(action_invoke(encode(p))).ok)
    p.source, p.store_game_id = 'ubisoft', '42?unsafe'
    assert(not decode(action_invoke(encode(p))).ok)
    local launches = calls['launch.request']
    assert(#launches == 2 and launches[1].path == 'uplay://launch/42/0')
    assert(launches[1].idempotency_key:find('click:"1"', 1, true))
    assert(launches[1].idempotency_key ~= launches[2].idempotency_key)
end)

test('numeric UUID spaces are valid but zero and padded decimal IDs are not', function()
    local uuid = '12345678-1234-4234-8234-123456789012'
    local function lookup(id)
        return metadata_resolve('{"store_game_id":"' .. id .. '","web_json":[{"spaceId":"' .. id .. '"}]}')
    end
    assert(decode(lookup(uuid)).actions[1].path == 'uplay://launch/' .. uuid .. '/0')
    for _, id in ipairs({'0', '00', '042'}) do assert(lookup(id) == 'null') end
end)

test('configurations link account spaces and separate numeric install manifests', function()
    local files = {{path = 'installs/42.json', content = {gameId = 42, installDir = 'D:/Test', installSize = 700}},
        {path = 'cache/configurations/a', content = [[{"configurations":[{"spaceId":"space-one","launchId":42,"name":null,"title":"Title"}]}]]}}
    local account = [[{"ownedGames":[null,{"spaceId":"SPACE-ONE","name":"Other"},{"spaceId":"space-two","name":"Title"}]}]]
    local result = decode(library_sync(encode({files = files, web_json = account})))
    assert(result.ok and result.proposed == 2)
    local rows = proposals()
    assert(rows['42'].name == 'Title' and rows['42'].install_size == 700)
    assert(rows['42'].install_directory == 'D:/Test' and rows['42'].actions[1].path == 'uplay://launch/42/0')
    assert(not rows['space-two'].is_installed and rows['space-two'].actions[1].path == 'uplay://launch/space-two/0')
end)

return tostring(passed)
