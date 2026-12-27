local fixture = [[{"status_code":200,"body":{"games":[null,{"title":"Other"},{"game_id":42,"title":"A & B",
"description":"<p>Text</p>","moby_score":8.25,"genres":[{"genre_category":"Basic Genres","genre_name":"RPG"},
{"genre_category":"Perspective","genre_name":"Side view"}],"platforms":[{"platform_name":"PC","first_release_date":"2001"},
{"platform_name":"Mac","first_release_date":"1998"}],"sample_cover":{"image":"https://cdn.mobygames.com/a.jpg"},
"sample_screenshots":[{"image":"https://cdn.mobygames.com@evil.org/a"},{"image":"https://cdn.mobygames.com/s.jpg"}] }]}}]]
local function request(ms)
    return encode({game_id = 7, now_ms = ms, action = 'mobygames-metadata.refresh'})
end
-- Concatenate after src/main.lua. The fixture peer uses only the v1 JSON boundary.
local passed = 0
local calls, response, denied, state, auth
function host_call(method, raw)
    local args = decode(raw)
    local list = calls[method] or {}
    list[#list + 1] = args
    calls[method] = list
    if denied == method then return '{"ok":false,"error":"denied"}' end
    if method == 'http.request' then return response end
    if method == 'games.query' then return '{"games":[{"id":7,"name":"A & B"}]}' end
    if method == 'auth.request' then return auth end
    if method == 'kv.set' then state = args.value end
    if method == 'kv.get' then return encode({value = state}) end
    return '{"ok":true,"error":null}'
end

local function test(name, fn)
    calls, denied = {}, nil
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

test('key stays with HTTPS broker and Moby v1 fields retain precision', function()
    auth = '{"api_key":"test &"}'
    local r = decode(metadata_resolve(request(1000)))
    assert(r.ok and r.media_count == 2)
    assert(calls['auth.request'][1].provider == 'mobygames-metadata')
    assert(calls['http.request'][1].url == 'https://api.mobygames.com/v1/games?format=normal&limit=3&title=A%20%26%20B&api_key=test%20%26')
    local f = calls['games.propose'][1].fields
    assert(f.description:find('Text') and not f.description:find('<') and f.moby_score == 8.25)
    assert(f.genres[1] == 'RPG' and f.perspectives[1] == 'Side view')
    assert(f.platforms[2] == 'Mac' and f.release_date == '1998')
    assert(calls['media.import'][1].kind == 'cover' and calls['media.import'][2].kind == 'screenshot')
    assert(calls['kv.set'][1].value == 2000)
end)

test('all entry points share 1s reservation and 429 backoff', function()
    state = 2000
    response = '{"status":429,"retry_after_ms":5000,"ok":false}'
    assert(decode(action_invoke(request(1999))).retry_after_ms == 1 and not calls['http.request'])
    local r = decode(job_run(request(2000)))
    assert(not r.ok and r.status_code == 429 and state == 7000)
    assert(decode(metadata_resolve(request(6999))).error == 'rate_limited')
    response = '{"status_code":502}'
    assert(decode(action_invoke(request(7000))).status_code == 502 and #calls['http.request'] == 2)
    assert(not calls['games.propose'] and not calls['media.import'])
end)

test('persisted cooldown, missing clock, credentials and failed reservation fail closed', function()
    state = 12000
    assert(decode(job_run(request(9000))).retry_after_ms == 3000)
    assert(decode(job_run(request(nil))).error == 'clock_required')
    denied = 'kv.set'
    assert(decode(job_run(request(12000))).error == 'rate_state_unavailable')
    denied = 'auth.request'
    assert(decode(job_run(request(14000))).error == 'auth_required' and not calls['http.request'])
end)

test('ambiguous matches and rejected proposals never import media', function()
    response = '{"status":200,"body":{"games":[{"title":"A & B"},{"title":"a & b"}]}}'
    assert(decode(job_run(request(15000))).error == 'no_match' and not calls['games.propose'])
    response, denied = fixture, 'games.propose'
    assert(decode(job_run(request(16000))).error == 'proposal_failed' and not calls['media.import'])
end)

return passed
