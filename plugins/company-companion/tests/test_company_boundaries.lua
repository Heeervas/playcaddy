-- Append to src/main.lua in a separate sandbox chunk.
local passed = 0
local function test(name, fn)
    fn()
    print('ok - ' .. name)
    passed = passed + 1
end

test('related game labels cannot inject markup, schemes or controls; blank titles collapse', function()
    local raw = ui_resolve([[{"slot":"details.game-relations","game_id":1,"games":[
        {"id":1,"name":"One","developer":"<div>Studio\u0001VbScript:"},
        {"id":2,"name":"<img>Two\u0000JaVaScript:DaTa:TeXt/HTML\u007f","developer":"<div>Studio\u0001VbScript:"},
        {"id":3,"name":"\u0002\u001f","developer":"<div>Studio\u0001VbScript:"}]}]])
    local items = decode(raw).payload.items
    assert(#items == 1 and items[1].title:find('Two') and items[1].subtitle:find('Studio'))
    local labels = (items[1].title .. items[1].subtitle):lower()
    assert(not labels:find('[%c<>]') and not labels:find('javascript:') and not labels:find('vbscript:')
        and not labels:find('data:text/html'))
end)

test('details cap inline games even when there are few credits', function()
    local games = {{id = 1, name = 'One', developer = 'A'}, {id = 2, name = 'Two', developer = 'A'}}
    local p = {slot = 'details.game-relations', game_id = 1, games = games}
    for i = 3, 24 do games[i] = {id = i, name = 'Other'} end
    assert(ui_resolve(encode(p)) ~= 'null')
    games[25] = {id = 25, name = 'Extra'}
    assert(ui_resolve(encode(p)) == 'null')
end)

-- A matching generation must not make malformed broker data trustworthy.
local generation = '0123456789abcdef'
local cached, writes
function host_call(method, raw)
    if method == 'kv.get' then
        if decode(raw).key == 'current' then return encode({value = generation}) end
        return cached
    end
    if method == 'games.query' then return '{"games":[{"id":2,"name":"Two","developer":"Acme"}]}' end
    writes = true
    return '{"ok":true}'
end

test('corrupt matching dossiers collapse details and cannot advance a refresh', function()
    local slot = '{"slot":"details.game-relations","game":{"id":1,"developer":"Acme"}}'
    local d = {generation = generation, name = 'Acme', role = 'developer', games = {{id = 2, name = 'Two'}},
        last_offset = 0, owned = 1, installed = 0, seconds = 0, total_hours = 0, completed = 0, rated = 0, score = 0}
    cached = encode({value = d})
    assert(ui_resolve(slot) ~= 'null')
    for _, field in ipairs({'owned', 'name', 'average_rating', 'games'}) do
        local original = d[field]
        d[field] = false
        cached = encode({value = d})
        assert(ui_resolve(slot) == 'null', field)
        d[field] = original
    end
    d.games[1] = false
    cached = encode({value = d})
    assert(ui_resolve(slot) == 'null')
    d.games[1] = {id = 2, name = 'Two'}
    d.last_offset = 'bad'
    cached = encode({value = d})
    assert(decode(job_run(encode({offset = 1, generation = generation}))).error == 'invalid_snapshot' and not writes)
end)

return passed
