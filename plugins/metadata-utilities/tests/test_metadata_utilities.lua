local passed, proposals, preview, reject, query = 0, {}
local fixture = [[{"games":[{"id":11,"genres":["RPG","role-playing"],"tags":["Steam Cloud"],
    "developers":["A Ltd.","A"],"publishers":["Pub"," PUB "],"series":null},
    {"id":12,"genres":["Adventure"],"tags":["Indie"]}]}]]
function host_call(method, raw)
    local p = decode(raw)
    if method == 'games.query' then
        query = p
        return fixture
    end
    if method == 'kv.get' then
        if p.key == 'rules' then return '{"value":{"developers":{"aliases":{"A Ltd.":"A"}}}}' end
        return encode({value = preview})
    end
    if method == 'kv.set' then preview = p.value
    elseif method == 'games.propose' then
        if #proposals == reject then return '{"ok":false}' end
        proposals[#proposals + 1] = p
    else error(method) end
    return '{"ok":true}'
end
local function test(name, fn)
    proposals, reject, query = {}, nil, nil
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('sync only previews, even with an apply flag', function()
    local r = decode(library_sync('{"dry_run":false}'))
    assert(query.game_id == nil)
    assert(r.ok and r.dry_run and preview.changed == 1 and preview.fields == 4 and #proposals == 0)
    local settings = decode(ui_resolve('{"slot":"settings.metadata-utilities"}'))
    assert(settings.payload.rows[2].value == '1 / 2')
end)

test('apply proposes only changed arrays including explicit empty arrays', function()
    local r = decode(action_invoke('{"action":"metadata-utilities.apply"}'))
    assert(r.proposed == 1 and #proposals[1].games == 1)
    local g = proposals[1].games[1]
    assert(g.id == 11 and encode(g.genres) == '["Role-Playing"]' and encode(g.tags) == '[]')
    assert(encode(g.developers) == '["A"]' and encode(g.publishers) == '["Pub"]' and not g.series)
    assert(decode(job_run(encode({games = {g}, dry_run = false}))).changed == 0 and #proposals == 1)
end)

test('custom merges and blocklists preserve delimiters in retry identities', function()
    for _, name in ipairs({'R|PG', 'R|PG', 'R:PG'}) do
        local rules = {genres = {aliases = {RPG = name}, blocklist = {'role-playing'}}}
        local r = decode(job_run(encode({game_id = 11, dry_run = false, rules = rules})))
        assert(r.proposed == 1 and proposals[#proposals].games[1].genres[1] == name)
    end
    local key = proposals[1].idempotency_key
    assert(key and key == proposals[2].idempotency_key and key ~= proposals[3].idempotency_key)
end)

test('invalid taxonomy and conflicting rules fail before any proposals', function()
    local r = decode(job_run('{"dry_run":false,"games":[{"id":1,"genres":["RPG"]},{"id":2,"tags":{}}]}'))
    assert(r.error == 'invalid_taxonomy')
    local bad = '{"dry_run":false,"rules":{"tags":{"aliases":{"a":"b","b":"c"}}}}'
    assert(decode(job_run(bad)).error == 'invalid_rules' and #proposals == 0)
end)

test('rejected second batch reports only submitted games', function()
    local games = {}
    for i = 1, 9 do games[i] = {id = i, genres = {'RPG'}} end
    reject = 1
    local r = decode(job_run(encode({games = games, dry_run = false})))
    assert(not r.ok and r.proposed == 8 and #proposals[1].games == 8)
end)

test('single-game actions scope the query and filter an overbroad reply', function()
    local raw = '{"action":"metadata-utilities.preview","game_id":11}'
    local r = decode(action_invoke(raw))
    assert(r.ok and r.scanned == 1 and preview.game_id == 11 and #proposals == 0)
    assert(query.game_id == 11 and query.include_hidden and query.hide_secondary_duplicates == false)
    query = nil
    r = decode(action_invoke('{"action":"metadata-utilities.apply","game_id":11}'))
    assert(query.game_id == 11 and r.proposed == 1 and proposals[1].games[1].id == 11)
end)
