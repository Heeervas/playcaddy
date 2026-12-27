local request = '{"game_id":7,"gog_id":"42"}'
local small = '{"status":200,"body":{"id":42,"title":"Portal 2","genres":["Puzzle"]}}'
local product = [[{"status_code":200,"body":{"id":42,"title":"Portal 2","description":{"lead":"Short","full":"<p>Story</p>"},"release_date":"2011-04-19","images":{"icon":"//images-1.gog-statics.com/i.png","background":"https://images-2.gog-statics.com/b.jpg"},"screenshots":[null,{"formatter_template_url":"https://images.gog-statics.com/s_{formatter}.jpg"},{"url":"https://images.gog-statics.com.evil.com/s.jpg"},{"url":"https://images.gog-statics.com@evil.com/x"},{"url":"http://images.gog-statics.com/s"}]}}]]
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
    assert(item.id == 'gog-metadata.refresh' and item.label == 'Refresh GOG metadata')
    assert(decode(ui_resolve('{"slot":"settings.gog-metadata"}')).component == 'metadata-rows')
    assert(ui_resolve('{"slot":"other"}') == 'null')
    assert(not decode(action_invoke('{"action":"unknown"}')).ok and not next(calls))
end)

test('reject mismatched library identity and unsafe provider IDs before network access', function()
    rejected('invalid_game', '{"game_id":7,"game":{"id":2}}')
    rejected('invalid_id', '{"game_id":7,"gog_id":"1;limit 500"}')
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
    local hex = first:match('^gog%-metadata:games%.propose:%d+:(%x+)$')
    assert(hex and #hex == 16)
    assert(first == call('games.propose', 2).idempotency_key)
    assert(first ~= call('games.propose', 3).idempotency_key and first ~= call('kv.set').idempotency_key)
end)

test('catalog fallback, exact title, product details and CDN-only artwork', function()
    replies = {[[{"status":200,"body":{"products":[{"id":"2","title":"Portal 3"},{"title":"Portal 2","id":"42","coverVertical":"https://images.gog-statics.com/c.jpg","genres":[{"name":"Puzzle"}],"features":["Cloud saves"]}]}}]], product}
    local result = decode(action_invoke('{"game_id":7,"action":"gog-metadata.refresh","title":"PORTAL™: 2"}'))
    assert(result.cached and result.imported == 4 and result.external_id == '42')
    assert(call('http.request').url:find('query=portal%202', 1, true))
    assert(call('http.request', 2).url == 'https://api.gog.com/products/42?expand=downloads,description,screenshots,videos,related_products')
    local data = call('games.propose').metadata
    assert(data.description == 'Story' and data.short_description == 'Short' and data.release_date == '2011-04-19')
    assert(data.genres[1] == 'Puzzle' and data.features[1] == 'Cloud saves')
    assert(call('media.import').kind == 'cover' and call('media.import', 2).url == 'https://images-1.gog-statics.com/i.png')
    assert(call('media.import', 3).kind == 'background' and call('media.import', 4).url == 'https://images.gog-statics.com/s.jpg')
end)

test('direct product enrichment uses ID, not another edition', function()
    replies = {product, [[{"status":200,"body":{"products":[{"id":1,"genres":["Other"]},{"id":42,"genres":["Puzzle"]}]}}]]}
    denied = 'media.import'
    local result = decode(job_run(request))
    assert(result.error == 'media_failed' and result.proposed and not cache)
    assert(call('games.propose').metadata.genres[1] == 'Puzzle')
end)

test('ambiguous catalog hits and inconsistent product IDs fail closed', function()
    replies = {[[{"status":200,"body":{"products":[{"id":1,"title":"Portal 2"},{"id":2,"title":"Portal 2"}]}}]], small}
    rejected('no_match', '{"game_id":7,"title":null}')
    assert(call('games.query').game_id == 7)
    rejected('invalid_response', '{"game_id":7,"gog_id":2}')
end)

test('broker byte vectors decode as JSON and null object fields are absent', function()
    local bytes = {}
    local json = '{"id":42,"title":"Game","genres":["RPG"],"release_date":null}'
    for i = 1, #json do bytes[i] = json:byte(i) end
    replies = {encode({status_code = 200, body = bytes})}
    assert(decode(metadata_resolve(request)).ok)
    local data = call('games.propose').metadata
    assert(data.name == 'Game' and data.release_date == nil)
end)

test('empty HTML falls back to the lead and empty lists trigger ID-locked enrichment', function()
    replies = {[[{"status":200,"body":{"id":42,"title":"Game","genres":[],"features":[],"description":{"full":"<br> ","lead":"<p>Intro</p>"}}}]],
        [[{"status":200,"body":{"products":[{"id":1,"title":"Game","genres":["Other"]},{"id":42,"genres":["Puzzle"],"features":["Cloud saves"]}]}}]]}
    assert(decode(metadata_resolve(request)).ok)
    local data = call('games.propose').metadata
    assert(data.description == 'Intro' and data.short_description == 'Intro')
    assert(data.genres[1] == 'Puzzle' and data.features[1] == 'Cloud saves')
end)

if not sandbox_runner then
    for i = 1, #cases do run_case(i) end
    print('gog-metadata: ' .. #cases .. ' passed')
end
return #cases
