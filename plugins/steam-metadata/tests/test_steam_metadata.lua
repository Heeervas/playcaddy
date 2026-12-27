local request = '{"game_id":7,"steam_appid":42}'
local small = [[{"status":200,"body":"{\"42\":{\"success\":true,\"data\":{\"steam_appid\":42,\"name\":\"Portal 2\"}}}"}]]
-- Concatenate with src/main.lua. The fixture broker handles JSON strings only.
local cases = {}
local calls, replies, cache, denied
local function test(name, fn)
    cases[#cases + 1] = {name = name, run = fn}
end

-- Blood gives each invocation its own instruction budget.
function run_case(i)
    calls, replies, cache, denied = {}, {}, nil, nil
    cases[i].run()
    print('ok - ' .. cases[i].name)
end

function host_call(method, raw)
    calls[method] = calls[method] or {}
    local list = calls[method]
    list[#list + 1] = raw
    if denied == method then error('denied') end
    if method == 'http.request' then return replies[#list] end
    if method == 'games.query' then return '{"games":[{"id":9,"name":"Other"},{"id":7,"name":"Portal 2"}]}' end
    if method == 'kv.set' then cache = decode(raw).value end
    if method == 'kv.get' then return encode({value = cache}) end
    return '{"ok":true,"error":null}'
end

local function call(method, index) return decode(calls[method][index or 1]) end
local function rejected(reason, input)
    local result = decode(metadata_resolve(input or request))
    assert(result.ok == false and result.error == reason, result.error or 'unexpected success')
    assert(not calls['games.propose'] and not calls['media.import'] and not calls['kv.set'])
end

test('protocol lifecycle, passive UI and unknown actions', function()
    assert(decode(initialize('{}')).protocol == 1 and decode(shutdown('{}')).ok)
    local sync = decode(library_sync('{}'))
    assert(sync.ok and sync.skipped)
    local item = decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1]
    assert(item.id == 'steam-metadata.refresh' and item.label == 'Refresh Steam Store metadata')
    assert(decode(ui_resolve('{"slot":"settings.steam-metadata"}')).component == 'metadata-rows')
    assert(ui_resolve('{"slot":"other"}') == 'null')
    assert(not decode(action_invoke('{"action":"unknown"}')).ok and not next(calls))
end)

test('reject mismatched library identity and unsafe provider IDs before network access', function()
    rejected('invalid_game', '{"game_id":7,"game":{"id":2}}')
    rejected('invalid_id', '{"game_id":7,"steam_appid":"1;limit 500"}')
    assert(not next(calls))
end)

test('report rate limits and outages without retries or writes', function()
    replies = {'{"status_code":429,"error":"slow"}', '{"status":503,"body":null}'}
    rejected('rate_limited')
    rejected('server_error')
    assert(#calls['http.request'] == 2 and call('jobs.progress', 4).status == 'server_error')
end)

test('reject duplicate object keys even after null and Unicode escapes', function()
    assert(not pcall(decode, [[{"id":null,"\u0069d":42}]]))
    replies = {[[{"status":200,"body":"{\"id\":null,\"\\u0069d\":42}"}]]}
    rejected('invalid_response')
end)

test('denied proposals cannot populate caches or import artwork', function()
    denied, replies = 'games.propose', {small}
    assert(decode(metadata_resolve(request)).error == 'proposal_failed')
    assert(not calls['kv.set'] and not calls['media.import'])
end)

test('same write replays the same key; changed metadata produces a different key', function()
    replies = {small, small, (small:gsub('Portal 2', 'Portal 3'))}
    for i = 1, 3 do assert(decode(metadata_resolve(request)).ok) end
    local first = call('games.propose').idempotency_key
    assert(#first > 0 and first == call('games.propose', 2).idempotency_key)
    assert(first ~= call('games.propose', 3).idempotency_key and first ~= call('kv.set').idempotency_key)
end)

test('parse store details, omit unsafe URLs and distinguish artwork writes', function()
    replies = {[[{"status_code":200,"body":{"42":{"success":true,"data":{"steam_appid":42,"name":"Portal 2","short_description":"Short","detailed_description":"<b>Story</b>","developers":["Dev"],"publishers":["Pub"],"release_date":{"date":"2011"},"genres":[{"description":"Puzzle"}],"categories":[{"description":"Co-op"}],"controller_support":"full","steam_deck_compatibility":{"category":3},"metacritic":{"score":95},"capsule_image":"https://shared.akamai.steamstatic.com/a.jpg","header_image":"https://shared.akamai.steamstatic.com/a.jpg","background":"https://cdn.akamai.steamstatic.com/b.jpg","screenshots":[null,{"path_full":"https://shared.fastly.steamstatic.com/c.jpg?t=1"},{"path_full":"https://shared.fastly.steamstatic.com@evil.com/x"},{"path_full":"https://cdn.akamai.steamstatic.com.evil.com/y"},{"path_full":"http://steamcdn-a.akamaihd.net/z"},{"path_full":"https://steamcdn-a.akamaihd.net/a\\b"}]}}}}]]}
    local result = decode(job_run(request))
    assert(result.imported == 4 and result.cached)
    assert(call('http.request').url:find('https://store.steampowered.com/api/appdetails?appids=42&', 1, true) == 1)
    local data = call('games.propose').metadata
    assert(data.name == 'Portal 2' and data.short_description == 'Short' and data.description == 'Story')
    assert(data.developers[1] == 'Dev' and data.publishers[1] == 'Pub' and data.genres[1] == 'Puzzle')
    assert(data.categories[1] == 'Co-op' and data.release_date == '2011' and data.critic_score == 95)
    assert(data.features[2] == 'Full controller support' and data.features[3] == 'Steam Deck Verified')
    assert(call('media.import').idempotency_key ~= call('media.import', 2).idempotency_key)
    assert(call('media.import', 4).kind == 'screenshot')
end)

test('storesearch by normalized library title, cache failure stays visible', function()
    denied = 'kv.set'
    replies = {[[{"status":200,"body":{"items":[{"name":"Portal 3","id":1},{"name":"PORTAL™ 2","id":42}]}}]], small}
    local result = decode(action_invoke('{"game_id":7,"title":null,"action":"steam-metadata.refresh"}'))
    assert(call('games.query').game_id == 7 and call('http.request').url:find('term=portal%202', 1, true))
    assert(result.ok and not result.cached and result.external_id == '42')
end)

test('ambiguous store search, missing app and mismatched ID cannot write', function()
    replies = {[[{"status":200,"body":{"items":[{"id":42,"name":"Portal 2"},{"id":43,"name":"Portal 2"}]}}]],
        '{"status":200,"body":{"42":{"success":false}}}', (small:gsub('steam_appid\\":42', 'steam_appid\\":1'))}
    rejected('no_match', '{"game_id":7,"title":"Portal 2"}')
    rejected('no_match')
    rejected('invalid_response')
end)

test('16 KiB HTML with JSON escapes fits one sandbox call and keeps the full description', function()
    -- Each paragraph is 128 bytes after JSON decoding, including the HTML tags.
    local prose = string.rep('Story ', 19) .. 'End!'
    local paragraph = '<p>' .. prose .. [[\"\\\n</p>]]
    replies = {'{"status":200,"body":{"42":{"success":true,"data":{"steam_appid":42,"name":"Game",'
        .. '"detailed_description":"' .. string.rep(paragraph, 128) .. '"}}}}'}
    assert(decode(metadata_resolve(request)).cached)
    local raw = calls['games.propose'][1]
    local size, digest = raw:match('^{"idempotency_key":"steam%-metadata:games%.propose:(%d+):(%x+)",')
    assert(size and #digest == 16 and tonumber(size) == #raw - raw:find(',', 1, true) + 1)
    local expected = string.rep(prose .. [[\"\\\n]], 128)
    local _, start = raw:find('"description":"', 1, true)
    assert(raw:sub(start + 1, start + #expected + 1) == expected .. '"')
end)

test('empty HTML falls through to about or short text', function()
    local details = [[{"status":200,"body":{"42":{"success":true,"data":{"steam_appid":42,"name":"Game","detailed_description":"<br> ","about_the_game":"<p>About</p>","short_description":"Short"}}}}]]
    replies = {details, (details:gsub('About', ''))}
    for i, expected in ipairs({'About', 'Short'}) do
        assert(decode(metadata_resolve(request)).ok)
        assert(call('games.propose', i).metadata.description == expected)
    end
end)

if not sandbox_runner then
    for i = 1, #cases do run_case(i) end
    print('steam-metadata: ' .. #cases .. ' passed')
end
return #cases
