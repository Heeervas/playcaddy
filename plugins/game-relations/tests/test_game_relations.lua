local passed, cache, keys, reject = 0, {}, {}
local games = [[{"games":[
    {"id":9,"series":"Saga","developers":["D"],"publishers":["P"],"genres":["Adventure"],"tags":["space"]},
    {"id":5,"tags":["space","SPACE","space"]},{"id":4,"genres":["adventure"]},
    {"id":3,"publishers":["P"]},{"id":2,"name":"Wings","developers":["D"]},{"id":1,"franchise":[" saga "]},
    {"id":7,"developers":["P"],"series":null},{"id":6,"genres":["Adventure"]}]}]]
function host_call(method, raw)
    if method == 'games.query' then return games end
    local p = decode(raw)
    if method == 'kv.get' then return encode({value = cache[p.key]}) end
    assert(method == 'kv.set')
    if reject == p.key then return '{"error":"quota"}' end
    cache[p.key], keys[p.key] = p.value, p.idempotency_key
    return '{"ok":true}'
end
local function test(name, fn)
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('weighted top N including ties, no self, repeated tag or cross-field boost', function()
    local r = decode(action_invoke('{"action":"game-relations.rebuild","top_n":6}'))
    assert(r.ok and r.saved == 8 and encode(cache['related:9'].related_ids) == '[1,2,3,4,6,5]')
    assert(encode(cache['related:7'].related_ids) == '[]')
end)

test('limit truncates results and invalidates write identity', function()
    local old = keys['related:9']
    assert(#old:match('^game%-relations:kv:%d+:(%x+)$') == 16)
    assert(decode(job_run('{"top_n":2}')).ok and old ~= keys['related:9'])
    local section = decode(ui_resolve('{"slot":"details.game-relations","game_id":9}')).payload
    assert(section.title == 'Related Games' and #section.rows == 2)
    assert(section.rows[2].game_id == 2 and section.rows[2].value == 'Wings')
end)

test('empty rebuild clears earlier links and collapses section', function()
    assert(decode(library_sync('{"games":[{"id":9}]}')).ok)
    assert(ui_resolve('{"slot":"details.game-relations","game_id":9}') == 'null')
end)

test('invalid inputs do not overwrite good results', function()
    assert(decode(job_run('{"top_n":11}')).error == 'invalid_top_n')
    assert(decode(job_run('{"games":[{"id":9},{"id":2,"tags":[false]}]}')).error == 'invalid_taxonomy')
    assert(#cache['related:9'].related_ids == 0)
end)

test('rejected cache write reports the first unsaved target', function()
    reject = 'related:5'
    local r = decode(job_run('{"games":[{"id":9},{"id":5}]}'))
    assert(not r.ok and r.saved == 1 and r.next_offset == 1)
    reject = nil
end)
