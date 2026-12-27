-- Append to src/main.lua and run as a single sandbox chunk.
local request = '{"game_id":7,"nexus_domain":"skyrim"}'
local details = '{"slot":"details.nexus-mods","game_id":7}'
local prefix = 'https://api.nexusmods.com/v1/'
local game = 'games/skyrim'
local passed, cache, requests, writes, reject, replies = 0
function host_call(method, raw)
    local p = decode(raw)
    if method == reject then error('denied') end
    if method == 'auth.request' and p.provider == 'nexus-mods' then return '{"handle":"ticket"}' end
    if method == 'games.query' then return '{"games":[{"id":7,"nexus_domain":"skyrim"}]}' end
    if method == 'http.request' then
        requests[#requests + 1] = p
        return assert(replies[p.url])
    end
    if method == 'kv.set' then
        writes[#writes + 1] = p
        cache[p.key] = p.value
        return '{"ok":true,"error":null}'
    end
    if method == 'kv.get' then return encode({value = cache[p.key]}) end
    error(method)
end

local function mock(path, body)
    replies[prefix .. path .. '.json'] = '{"status_code":200,"body":' .. body .. '}'
end

local function test(name, fn)
    cache, requests, writes, reject, replies = {}, {}, {}, nil, {}
    mock(game, '{"domain_name":"skyrim","mods":142}')
    mock('user/tracked_mods', '[]')
    mock(game .. '/mods/latest_updated', '[]')
    mock('user/endorsements', '[]')
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('lifecycle and collapsed or declarative offline slots', function()
    assert(decode(initialize('{}')).protocol == 1 and decode(shutdown('{}')).ok)
    assert(library_sync('{}') == 'null' and ui_resolve(details) == 'null')
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].label == 'Check Nexus Mods updates')
    assert(decode(ui_resolve('{"slot":"settings.nexus-mods"}')).component == 'metadata-rows')
    assert(not decode(action_invoke('{"action":"other"}')).ok and #requests == 0)
end)

test('resolve library domain and restrict updates and endorsements to this game', function()
    mock('user/tracked_mods', '[{"domain_name":"skyrim","mod_id":3},{"domain_name":"other","mod_id":5}]')
    mock(game .. '/mods/latest_updated', '[{"mod_id":5},{"mod_id":3},{"mod_id":3}]')
    mock('user/endorsements', '[{"domain_name":"skyrim","mod_id":4,"status":"Endorsed"},{"domain_name":"other","mod_id":5,"status":"Endorsed"}]')
    local res = decode(action_invoke('{"action":"nexus-mods.check","game_id":7,"nexus_domain":null}'))
    assert(res.summary.mods == 142 and res.summary.tracked == 1 and res.summary.updates == 1)
    assert(res.summary.endorsements == 1 and res.summary.latest_mod_id == 3)
    for _, req in ipairs(requests) do assert(req.auth_handle == 'ticket' and not req.url:find('ticket')) end
    assert(not encode(writes[1]):find('ticket'))
    local rows = decode(ui_resolve(details)).payload.rows
    assert(rows[6].value == 'https://www.nexusmods.com/skyrim/mods/3')
    local badge = decode(ui_resolve('{"slot":"game.badges","game_id":7}'))
    assert(badge.payload.badges[1].label == 'Updates: 1' and #requests == 4)
    assert(ui_resolve('{"slot":"details.nexus-mods","game_id":8}') == 'null')
end)

test('cache mapping is reusable and compact keys reflect changed summaries', function()
    assert(decode(metadata_resolve(request)).ok)
    reject = 'games.query'
    assert(decode(job_run('{"game_id":7}')).ok)
    mock(game, '{"domain_name":"skyrim","mods":143}')
    assert(decode(job_run(request)).ok)
    assert(#writes[1].idempotency_key == 16 and writes[1].idempotency_key == writes[2].idempotency_key)
    assert(writes[3].idempotency_key ~= writes[1].idempotency_key)
    assert(decode(ui_resolve('{"slot":"game.badges","game_id":7}')).payload.badges[1].label == 'Mods: 143')
end)

test('429 reports daily and hourly limits and stops immediately', function()
    replies[prefix .. game .. '.json'] = [[{"status_code":429,"headers":{"x-rl-daily-remaining":"0","X-RL-Hourly-Remaining":0,"Retry-After":"120","X-RL-Daily-Reset":"2026-01-02T00:00:00Z"}}]]
    local res = decode(job_run(request))
    assert(res.error == 'rate_limited' and res.status_code == 429 and res.quota.daily_remaining == 0)
    assert(res.quota.hourly_remaining == 0 and res.quota.retry_after == 120 and res.quota.daily_reset == '2026-01-02T00:00:00Z')
    assert(#requests == 1 and #writes == 0)
end)

test('a successful last-quota call does not start another request', function()
    replies[prefix .. 'user/tracked_mods.json'] = '{"status_code":200,"body":[],"headers":{"x-rl-hourly-remaining":"0"}}'
    assert(decode(job_run(request)).error == 'quota_exhausted' and #requests == 2 and #writes == 0)
end)

test('auth and hostile or mismatched domain failures prevent cache poisoning', function()
    reject = 'auth.request'
    assert(decode(job_run(request)).error == 'auth_required')
    reject = nil
    assert(not decode(job_run('{"game_id":7,"nexus_domain":"../other?key=x"}')).ok and #requests == 0)
    mock(game, '{"domain_name":"other","mods":2}')
    assert(not decode(job_run(request)).ok and #writes == 0)
end)

test('service error and malformed tracking data preserve prior summary', function()
    assert(decode(job_run(request)).ok)
    replies[prefix .. 'user/endorsements.json'] = '{"status_code":503}'
    assert(decode(job_run(request)).status_code == 503)
    mock('user/endorsements', '{}')
    assert(decode(job_run(request)).error == 'invalid_response' and #writes == 1)
    cache[writes[1].key].domain_name = 'evil.org/../'
    assert(ui_resolve(details) == 'null')
end)

test('broker byte vector response and cache denial', function()
    local bytes = {}
    local json = '{"domain_name":"skyrim","mods":24}'
    for i = 1, #json do bytes[i] = json:byte(i) end
    mock(game, encode(bytes))
    reject = 'kv.set'
    assert(decode(job_run(request)).error == 'cache_failed')
end)

return passed
