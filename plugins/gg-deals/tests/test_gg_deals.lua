-- Append to src/main.lua and run as a single sandbox chunk.
local request = '{"steam_app_id":42,"region":"es"}'
local details = '{"slot":"details.details","steam_app_id":42}'
local fixture = [[{"status_code":200,"body":{"success":true,"data":{"42":{"url":"https://gg.deals/game/sample/","prices":{"currentRetail":"14.99","currentKeyshops":11.5,"historicalRetail":"10.00","historicalKeyshops":"9.99","currency":"EUR"}},"77":null}}}]]
local passed, cache, requests, writes, reply, reject = 0
function host_call(method, raw)
    local p = decode(raw)
    if method == reject then error('denied') end
    if method == 'auth.request' and p.provider == 'gg-deals' then return '{"handle":"ticket"}' end
    if method == 'games.query' then return '{"games":[{"id":9,"steam_app_id":"42"}]}' end
    if method == 'http.request' then
        requests[#requests + 1] = p
        return reply
    end
    if method == 'kv.set' then
        writes[#writes + 1] = p
        cache[p.key] = p.value
        return '{"ok":true,"error":null}'
    end
    if method == 'kv.get' then return encode({value = cache[p.key]}) end
    error(method)
end

local function test(name, fn)
    cache, requests, writes, reply, reject = {}, {}, {}, fixture, nil
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('lifecycle, offline slots and unknown action', function()
    assert(decode(initialize('{}')).protocol == 1 and decode(shutdown('{}')).ok)
    assert(library_sync('{}') == 'null' and ui_resolve(details) == 'null')
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].id == 'gg-deals.refresh')
    assert(decode(ui_resolve('{"slot":"settings.gg-deals"}')).component == 'metadata-rows')
    assert(not decode(action_invoke('{"action":"unknown"}')).ok and #requests == 0)
end)

test('resolve from library, compare in cents and read back without a request', function()
    reply = fixture:gsub('/game/sample/', '/es/game/portal-2/')
    local result = decode(action_invoke('{"action":"gg-deals.refresh","game_id":9,"steam_app_id":null}'))
    assert(result.cached == 1 and requests[1].auth_handle == 'ticket')
    assert(requests[1].url == 'https://api.gg.deals/v1/prices/by-steam-app-id/?ids=42&region=es')
    local rows = decode(ui_resolve(details)).payload.rows
    assert(rows[1].value == '€14.99' and rows[2].value == '€11.50' and rows[3].value == '€9.99')
    assert(rows[4].value == 'https://gg.deals/es/game/portal-2/')
    local badge = decode(ui_resolve('{"slot":"game.badges","steam_app_id":42}'))
    assert(badge.payload.badges[1].label == '€14.99 · Low €9.99' and #requests == 1)
    assert(ui_resolve('{"slot":"game.badges","steam_app_id":42,"region":"us"}') == 'null')
end)

test('batch up to 100, correlate by ID, reject 101 and invalid input before HTTP', function()
    reply = fixture:gsub('/game/sample/', '/dlc/test/')
    local ids = {}
    for i = 1, 100 do ids[i] = i end
    local res = decode(job_run(encode({steam_app_ids = ids, region = 'eu'})))
    assert(res.cached == 1 and res.skipped == 99 and #writes == 1)
    assert(writes[1].value.url == 'https://gg.deals/dlc/test/')
    assert(requests[1].url:find('ids=' .. table.concat(ids, ',') .. '&region=eu', 1, true))
    ids[101] = 101
    assert(not decode(job_run(encode({steam_app_ids = ids}))).ok)
    assert(not decode(metadata_resolve('{"steam_app_id":"42&key=bad"}')).ok)
    assert(not decode(metadata_resolve('{"steam_app_id":42,"region":"uk"}')).ok and #requests == 1)
end)

test('free price, absent fields and regional currency', function()
    reply = [[{"status":200,"body":"{\"success\":true,\"data\":{\"42\":{\"prices\":{\"currentRetail\":null,\"currentKeyshops\":0}}}}"}]]
    assert(decode(job_run('{"steam_app_id":"42","region":"us"}')).cached == 1)
    local ui = decode(ui_resolve('{"slot":"game.badges","steam_app_id":42,"region":"us"}'))
    assert(ui.payload.badges[1].label == '$0.00')
end)

test('hostile offer links cannot reach cache or UI', function()
    for _, url in ipairs({'http://gg.deals/game/x/', 'https://gg.deals.evil.org/game/x/', 'https://gg.deals@evil.org/game/x/'}) do
        reply = fixture:gsub('https://gg%.deals/game/sample/', url)
        assert(decode(job_run(request)).ok and not writes[#writes].value.url)
    end
    cache[writes[1].key].url = 'https://gg.deals/game/../evil'
    assert(#decode(ui_resolve(details)).payload.rows == 3)
end)

test('retry keys are compact, deterministic and content sensitive', function()
    local offer = [[{"status":200,"body":{"success":true,"data":{"42":{"url":"https://gg.deals/game/sample/","prices":{"currentRetail":1}}}}}]]
    reply = offer
    job_run(request)
    job_run(request)
    reply = offer:gsub('Retail":1', 'Retail":2')
    job_run(request)
    reply = offer:gsub('/game/', '/pack/')
    job_run(request)
    local key = writes[1].idempotency_key
    assert(#key == 16 and key == writes[2].idempotency_key and key ~= writes[3].idempotency_key)
    assert(writes[1].value.url == 'https://gg.deals/game/sample/')
    assert(writes[4].value.url == 'https://gg.deals/pack/sample/' and key ~= writes[4].idempotency_key)
end)

test('auth, quota, service and cache failures are not successful refreshes', function()
    reject = 'auth.request'
    assert(decode(job_run(request)).error == 'auth_required' and #requests == 0)
    reject, reply = nil, '{"status_code":429}'
    assert(decode(job_run(request)).error == 'rate_limited')
    reply = '{"status_code":503}'
    assert(decode(job_run(request)).status_code == 503 and #requests == 2 and #writes == 0)
    reject, reply = 'kv.set', fixture
    assert(decode(job_run(request)).error == 'cache_failed')
end)

test('duplicate, malformed or negative prices preserve last good data', function()
    assert(decode(job_run(request)).ok)
    reply = fixture:gsub('"currentRetail":', '"currentRetail":null,"currentRetail":')
    assert(not decode(job_run(request)).ok)
    reply = fixture:gsub('14%.99', '-1')
    assert(not decode(job_run(request)).ok and #writes == 1)
end)

return passed
