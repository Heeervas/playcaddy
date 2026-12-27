local request = '{"game":{"id":7,"name":"A & B"},"action":"rawg-metadata.refresh"}'
local fixture = [[{"status_code":200,"body":{"results":[null,{"name":"A & B","id":42,"description":null,
"released":"2015-01-03","genres":[{"name":"RPG"}],"tags":[null,{"name":"Short"}],
"platforms":[{"platform":{"name":"PC"}}],"background_image":"https://media.rawg.io/bg.jpg",
"short_screenshots":[{"id":-1,"image":"https://media.rawg.io/bg.jpg"},{"image":"https://media.rawg.io/a"},
{"image":"https://media.rawg.io/b"},{"image":"https://media.rawg.io.evil.org/c"},
{"image":"http://media.rawg.io/d"},{"image":"https://media.rawg.io/a#fragment"}]}]}}]]
local info = [[{"status":200,"body":"{\"id\":42,\"description_raw\":\"A \\u2605\",\"metacritic\":85,\"rating\":4.25}"}]]
-- Concatenate after src/main.lua. The fixture peer uses only the v1 JSON boundary.
local passed = 0
local calls, response, denied, auth, detail
function host_call(method, raw)
    local args = decode(raw)
    local list = calls[method] or {}
    list[#list + 1] = args
    calls[method] = list
    if denied == method then return '{"ok":false,"error":"denied"}' end
    if method == 'http.request' then
        if #list == 2 then return detail end
        return response
    end
    if method == 'games.query' then return '{"games":[{"id":7,"name":"A & B"}]}' end
    if method == 'auth.request' then return auth end
    return '{"ok":true,"error":null}'
end

local function test(name, fn)
    calls, denied, detail = {}, nil, nil
    response, auth = fixture, '{"handle":"ticket"}'
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('v1 lifecycle, inert sync and declarative slots', function()
    assert(decode(initialize('{}')).protocol == 1)
    local sync = decode(library_sync('{}'))
    assert(sync.ok and sync.skipped and decode(shutdown('{}')).ok)
    local menu = decode(ui_resolve('{"slot":"game.context_actions"}'))
    assert(menu.component == 'actions' and menu.payload.actions[1].id == provider .. '.refresh')
    local panel = decode(ui_resolve(encode({slot = 'settings.' .. provider})))
    assert(panel.component == 'metadata-rows' and panel.payload.rows[1].value)
    assert(ui_resolve('{"slot":"settings.other"}') == 'null' and not next(calls))
end)

test('reject mismatched IDs and unknown actions before broker access', function()
    assert(decode(job_run('{"game_id":2,"game":{"id":3}}')).error == 'invalid_game')
    assert(decode(action_invoke('{"action":"other"}')).error == 'unknown_action')
    assert(not next(calls))
end)

test('search then detail merges metadata, validates media and saves only public mapping', function()
    auth, detail = '{"api_key":"test &"}', info
    local r = decode(action_invoke(request))
    assert(r.ok and r.media_count == 3 and r.external_id == '42')
    assert(calls['auth.request'][1].provider == 'rawg-metadata')
    local http = calls['http.request']
    assert(http[1].url:find('search=A%20%26%20B', 1, true))
    assert(http[2].url == 'https://api.rawg.io/api/games/42?key=test%20%26')
    local fields = calls['games.propose'][1].fields
    assert(fields.description == 'A ★' and fields.rawg_rating == 4.25 and fields.metacritic == 85)
    assert(fields.genres[1] == 'RPG' and fields.tags[1] == 'Short' and fields.platforms[1] == 'PC')
    assert(fields.release_date == '2015-01-03')
    local media = calls['media.import']
    assert(media[1].kind == 'background' and media[2].kind == 'screenshot')
    assert(media[2].idempotency_key ~= media[3].idempotency_key)
    local mapping = calls['kv.set'][1]
    assert(mapping.value.rawg_id == '42' and not encode(mapping):find('test'))
end)

test('credential failure and provider errors cannot become success', function()
    denied = 'auth.request'
    assert(decode(job_run(request)).error == 'auth_required' and not calls['http.request'])
    denied, response = nil, '{"status":429,"retry_after_ms":1234}'
    local limited = decode(job_run(request))
    assert(limited.error == 'rate_limited' and limited.retry_after_ms == 1234)
    calls, detail, response = {}, response, fixture
    assert(decode(job_run(request)).retry_after_ms == 1234)
    calls, response = {}, '{"status":429,"retry_after_ms":-1}'
    local invalid = decode(job_run(request))
    assert(invalid.error == 'rate_limited' and invalid.retry_after_ms == nil)
    calls, response, detail = {}, fixture, '{"status_code":503}'
    local r = decode(metadata_resolve(request))
    assert(not r.ok and r.status_code == 503 and not calls['games.propose'] and not calls['kv.set'])
end)

test('mismatched detail and duplicate keys are rejected', function()
    detail = '{"status_code":200,"body":{"id":99}}'
    assert(decode(job_run(request)).error == 'invalid_response' and not calls['games.propose'])
    calls, response = {}, [[{"status_code":200,"body":"{\"results\":null,\"results\":[]}"}]]
    assert(decode(job_run(request)).error == 'invalid_response' and not calls['games.propose'])
end)

test('failed media import cannot publish a success mapping', function()
    detail, denied = info, 'media.import'
    assert(decode(metadata_resolve(request)).error == 'media_failed' and not calls['kv.set'])
end)

return passed
