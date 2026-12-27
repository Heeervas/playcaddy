-- Append to src/main.lua as a single sandbox chunk.
local passed, report, identity, denied = 0
local games = [[{"games":[{"id":1,"name":"Quest: II"},{"id":2,"name":"QUEST II™"},
    {"id":3,"name":"Quest 2 GOTY"},{"id":4,"name":"Quest 2 Definitive Edition"},
    {"id":5,"name":"Quest II Remastered"},{"id":6,"name":"Quest 2 Director's Cut"},
    {"id":7,"name":"Mega Man X"},{"id":8,"name":"Mega Man 10"},{"id":9,"name":null}]}]]
function host_call(method, raw)
    local p = decode(raw)
    if method == 'games.query' then
        assert(p.include_hidden and p.hide_secondary_duplicates == false)
        return games
    end
    assert(p.key == 'report')
    if method == 'kv.set' then
        if denied then return '{"ok":false}' end
        report, identity = p.value, p.idempotency_key
        return '{"ok":true,"error":null}'
    end
    assert(method == 'kv.get')
    return encode({value = report})
end
local function test(name, fn)
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('find similar copies scans all stores but excludes self and X/10', function()
    local actions = decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions
    local r = decode(action_invoke(encode({action = actions[1].id, game_id = 1})))
    assert(r.ok and r.scanned == 9 and r.clusters == 1 and encode(r.similar) == '[2,3,4,5,6]')
    local c = report.clusters[1]
    assert(c.title == 'quest 2' and c.exact and c.edition and c.numeral)
end)

test('report reads persisted clusters', function()
    local rows = decode(ui_resolve('{"slot":"settings.duplicate-finder"}')).payload.rows
    assert(rows[1].value == '1' and rows[2].value:find('1,2,3,4,5,6', 1, true))
end)

test('retries are stable; an empty scan clears stale clusters', function()
    local key = identity
    assert(decode(library_sync(games)).ok and key and key == identity)
    assert(decode(job_run('{"games":[]}')).clusters == 0 and identity ~= key)
    assert(encode(report.clusters) == '[]')
end)

test('reject partial or ambiguous snapshots before cache replacement', function()
    local old = report
    assert(decode(job_run('{"games":[],"has_more":true}')).error == 'partial_snapshot')
    assert(decode(job_run('{"games":[{"id":1},{"id":1}]}')).error == 'invalid_game')
    assert(old == report)
end)

test('report rejection is not success', function()
    denied = true
    assert(decode(job_run('{"games":[]}')).error == 'cache_failed')
end)

test('JSON escapes quotes, backslashes, controls and DEL without altering UTF-8', function()
    local text = '"\\é' .. string.char(127)
    for i = 0, 31 do text = text .. string.char(i) end
    local json = encode(text)
    assert(not json:find('%c') and decode(json) == text)
end)
