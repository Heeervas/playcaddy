local passed, calls, response, url, status, key, ownership, query, denied = 0
local steam = '{"game":{"id":3,"primary_source":"steam-library","store_game_id":"42","installed_dlc":[11,99]}}'
local fixture = [[{"status_code":200,"body":"{\"42\":{\"success\":true,\"data\":{\"dlc\":[11,12,12,13,14,15]}}}"}]]
function host_call(method, raw)
    calls = calls + 1
    if method == 'kv.set' and denied then return '{"ok":false}' end
    local p = decode(raw)
    if method == 'http.request' then
        url = p.url
        return response
    end
    if method == 'games.query' then return query end
    if method == 'kv.set' then
        status, key = p.value, p.idempotency_key
        return '{"ok":true}'
    end
    assert(method == 'kv.get')
    if p.key:match('^ownership:') then return ownership end
    return encode({value = status}) -- Deliberately return stale values across stores.
end
local function test(name, fn)
    calls, response, url, status, ownership, denied = 0, fixture, nil, nil, '{"value":null}', false
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('Steam intersects unique available IDs with installed and cached ownership', function()
    ownership = '{"value":{"owned_dlc":["12",11],"installed_dlc":[13]}}'
    local r = decode(metadata_resolve(steam))
    assert(r.ok and r.owned == 3 and r.unowned == 2 and r.total == 5)
    assert(url == 'https://store.steampowered.com/api/appdetails?appids=42&filters=dlc')
    local p = decode(steam)
    p.slot = 'game.badges'
    url = nil
    assert(decode(ui_resolve(encode(p))).payload.badges[1].label == 'DLC 3/5' and not url)
    for _, claims in ipairs({'"store":"gog","store_game_id":42','"store":"steam","store_game_id":43'}) do
        assert(ui_resolve('{"slot":"game.badges","game_id":3,' .. claims .. '}') == 'null')
    end
    local old = key
    assert(#key:match('^check%-dlc:kv:%d+:(%x+)$') == 16)
    ownership = '{"value":null}'
    assert(decode(job_run(steam)).owned == 1 and key ~= old)
end)

test('GOG action rehydrates game by ID and filters non-DLC products', function()
    query = '{"games":[{"id":2,"store":"steam"},{"id":3,"sources":[{"plugin_id":"gog-library","store_game_id":42}],"owned_dlc":[8]}]}'
    response = [[{"status_code":200,"body":{"id":42,"related_products":[{"id":8,"type":"dlc"},{"id":7,"is_dlc":false}]}}]]
    local r = decode(action_invoke('{"action":"check-dlc.check","plugin_id":"check-dlc","game_id":3}'))
    assert(r.ok and r.total == 1 and r.owned == 1)
    assert(url == 'https://api.gog.com/products/42?expand=downloads,related_products')
    assert(decode(ui_resolve('{"slot":"details.check-dlc","plugin_id":"check-dlc","game_id":3}')).payload.title == 'DLC Status')
end)

test('Epic never sends IDs to a different store', function()
    local r = decode(job_run('{"game_id":1,"store":"epic","epic_id":"ab-1","available_dlc":["z"],"owned_dlc":["z"]}'))
    assert(r.ok and r.owned == 1 and not url)
    assert(decode(job_run('{"game_id":1,"store":"epic","epic_id":"ab-1"}')).error == 'missing_local_catalog')
    assert(not url)
end)

test('ambiguous provenance fails before broker or UI access', function()
    for _, claims in ipairs({'"steam_app_id":42','"store":"gog","steam_app_id":42',
        '"store":"steam","primary_source":"epic","store_game_id":42',
        '"store":"steam","store_game_id":"42&x=1"','"store":"steam","game":{"id":4,"store_game_id":42}'}) do
        local raw = '{"slot":"game.context_actions","game_id":3,' .. claims .. '}'
        assert(decode(job_run(raw)).error == 'invalid_provenance' and ui_resolve(raw) == 'null')
    end
    assert(calls == 0)
end)

test('rate limits, server failures and malformed catalogs never cache false zeroes', function()
    for _, case in ipairs({{429,'rate_limited'},{503,'http_error'},{200,'invalid_response'}}) do
        response = encode({status_code = case[1], ok = case[1] == 200, body = 'bad'})
        assert(decode(job_run(steam)).error == case[2] and not status)
    end
    response = '{"status":200,"body":{"42":{"success":true,"data":{"dlc":{}}}}}'
    assert(decode(job_run(steam)).error == 'invalid_catalog' and not status)
end)

test('byte-vector response and cache rejection', function()
    local bytes = {}
    for c in ('{"42":{"success":true,"data":{"dlc":[]}}}'):gmatch('.') do bytes[#bytes + 1] = c:byte() end
    response = encode({status_code = 200, body = bytes})
    assert(decode(job_run(steam)).total == 0)
    response, denied = fixture, true
    assert(decode(job_run(steam)).error == 'cache_failed' and status.total == 0)
end)

test('GOG refuses unrelated product data or unclassified recommendations', function()
    local game = '{"game_id":3,"store":"gog","store_game_id":42}'
    response = '{"status":200,"body":{"id":43,"expanded_dlcs":[1]}}'
    assert(decode(job_run(game)).error == 'wrong_product')
    response = '{"status":200,"body":{"id":42,"related_products":[{"id":1}]}}'
    assert(decode(job_run(game)).error == 'invalid_catalog' and not status)
end)

test('dispatch plugin_id is not a source; nested plugin IDs must agree', function()
    local p = {plugin_id = 'check-dlc', action = 'check-dlc.check', slot = 'game.badges',
        game = {id = 3, plugin_id = 'steam-library', store_game_id = 42}}
    assert(decode(action_invoke(encode(p))).ok)
    assert(decode(ui_resolve(encode(p))).payload.badges[1].label == 'DLC 0/5')
    local before = calls
    p.game.sources = {{plugin_id = 'gog-library'}}
    assert(decode(action_invoke(encode(p))).error == 'invalid_provenance' and calls == before)
end)

test('Steam empty filtered data caches a zero count only for successful responses', function()
    for _, data in ipairs({'[]', '{}'}) do
        response = '{"status":200,"body":{"42":{"success":true,"data":' .. data .. '}}}'
        local r = decode(job_run(steam))
        assert(r.ok and r.total == 0 and r.owned == 0 and r.unowned == 0 and status.total == 0)
    end
    local old = status
    for _, entry in ipairs({'"success":false,"data":[]', '"success":true,"data":{"steam_appid":43}',
        '"success":true,"data":{"dlc":null}', '"success":true,"data":{"dlc":false}'}) do
        response = '{"status":200,"body":{"42":{' .. entry .. '}}}'
        assert(not decode(job_run(steam)).ok and status == old)
    end
end)
