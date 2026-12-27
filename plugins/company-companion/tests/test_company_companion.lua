-- Append to src/main.lua and evaluate as one sandbox chunk.
local passed, cache, pages, queued, denied = 0
function host_call(method, raw)
    if method == denied then error('refused') end
    local p = decode(raw)
    if method == 'kv.set' then
        cache[p.key] = {raw = raw, value = p.value, idempotency_key = p.idempotency_key}
        return '{"ok":true}'
    end
    if method == 'games.query' then return pages[p.offset or p.game_id] end
    if method == 'kv.get' then return cache[p.key] and cache[p.key].raw or '{}' end
    if method == 'jobs.enqueue' then
        queued = p.payload
    else
        error('unexpected call')
    end
    return '{"ok":true,"error":null}'
end

local function test(name, fn)
    cache, pages, queued, denied = {}, {}, nil, nil
    fn()
    print('ok - ' .. name)
    passed = passed + 1
end

local snapshot = [[{"games":[
    {"id":1,"name":"One","developers":[" Acme ","ACME"],"publisher":"House","is_installed":true,
     "effective_playtime_s":5400,"user_score":90,"completion_status":"Completed"},
    {"id":2,"name":"Two","developer":"Acme","publisher":"House","rating":75,"playtime_s":1800},
    {"id":3,"name":"Three","publisher":"Acme","rating":null}
]}]]
local slot = '{"slot":"details.game-relations","game":{"id":1,"developer":"Acme","publisher":"House"}}'

test('lifecycle, manual refresh and settings', function()
    assert(decode(initialize()).protocol == 1 and decode(shutdown()).ok)
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].id == 'company-companion.refresh')
    assert(decode(ui_resolve('{"slot":"settings.company-companion"}')).component == 'metadata-rows')
    assert(ui_resolve('{"slot":"game.badges"}') == 'null')
end)

test('separate roles, count each game once and average rated games; collapse and deduplicate cached details', function()
    assert(decode(library_sync(snapshot)).ok)
    local d = cache['developer:acme'].value
    assert(d.owned == 2 and d.installed == 1 and d.total_hours == 2 and d.completed == 1)
    assert(d.average_rating == 82.5 and cache['publisher:house'].value.owned == 2)
    local publisher = cache['publisher:acme'].value
    assert(publisher.owned == 1 and publisher.average_rating == nil)
    assert(#cache['developer:acme'].idempotency_key == 16)

    local ui = decode(ui_resolve(slot))
    assert(ui.component == 'list' and #ui.payload.items == 1 and ui.payload.items[1].title == 'Two')
    assert(ui_resolve('{"slot":"details.game-relations","game":{"id":3,"publisher":"Acme"}}') == 'null')
    assert(decode(library_sync('{"games":[]}')).ok and ui_resolve(slot) == 'null')
end)

test('multi-page aggregation and retry never double count or publish early', function()
    pages[0] = '{"games":[{"id":1,"name":"One","developer":"Acme"}],"has_more":true,"revision":1}'
    pages[1] = '{"games":[{"id":2,"name":"Two","developer":"Acme"}],"revision":1,"has_more":false}'
    assert(decode(action_invoke('{"action":"company-companion.refresh"}')).pending)
    assert(queued.offset == 1 and not cache.current)
    assert(decode(job_run(encode(queued))).ok)
    assert(decode(job_run(encode(queued))).ok and cache['developer:acme'].value.owned == 2)
    pages[1] = '{"games":[],"revision":2}'
    assert(decode(job_run(encode(queued))).error == 'revision_changed')
end)

test('wrong actions, partial snapshots and duplicate game IDs never commit a cache', function()
    assert(not decode(action_invoke('{"action":"other"}')).ok)
    assert(not decode(library_sync('{"games":[],"has_more":true}')).ok)
    assert(not decode(library_sync('{"games":[{"id":1,"name":"A"},{"id":1,"name":"B"}]}')).ok)
    assert(not next(cache))
end)

test('failed cache write never claims success', function()
    denied = 'kv.set'
    assert(decode(metadata_resolve('{"games":[{"id":1,"name":"A","developer":"Dev"}]}')).error == 'cache_failed' and not next(cache))
end)

test('decoded arrays are independent and retain their JSON type', function()
    local a = decode('[]')
    a[1] = 7
    assert(encode(decode('[]')) == '[]' and encode(a) == '[7]' and encode(decode('{}')) == '{}')
end)

return passed
