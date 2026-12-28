-- Append to src/main.lua as a single sandbox chunk, then call run_test(1), run_test(2)... until nil, so that
-- each test has the steps of a call of its own. The app is a stand-in with the messages of plugin-v1.md.
local tests, passed, kv, queue, refused, library = {}, 0

function host_call(method, raw)
    local p = decode(raw)
    if method == refused then error('broker rejected request') end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    if method == 'games.query' then
        assert(p.include_hidden == false)
        local rows, wanted, more = {}, {}, false
        for _, id in ipairs(p.game_ids or {}) do wanted[id] = true end
        for _, game in ipairs(library) do
            local asked = p.game_ids and wanted[game.id] or not p.game_ids and game.id > p.after_id
            if asked and #rows == p.limit then more = true end
            if asked and #rows ~= p.limit then
                local row = {id = game.id}
                for _, field in ipairs(p.fields) do row[field] = game[field] end
                rows[#rows + 1] = encode(row)
            end
        end
        return '{"games":[' .. table.concat(rows, ',') .. '],"has_more":' .. tostring(more) .. '}'
    end
    assert(p.idempotency_key ~= '')
    if method == 'kv.set' then
        kv[p.key] = p.value and encode(p.value) or nil
        return '{"ok":true,"accepted":true,"stored":true}'
    end
    assert(method == 'jobs.enqueue', method)
    queue[#queue + 1] = {kind = p.kind, payload = p.payload}
    return '{"ok":true,"accepted":true,"queued":true,"job_id":9}'
end

local function press(job)
    return decode(action_invoke('{"action_id":"game-relations.rebuild","job_id":' .. job .. ',"game_id":1,"generated_at":"2026-12-28T10:00:00Z"}'))
end
local function run_queue()
    local last, jobs = nil, 0
    while queue[1] do last, jobs = decode(job_run(encode(table.remove(queue, 1)))), jobs + 1 end
    return last, jobs
end
local function relations(id)
    return decode(kv['related:' .. encode(math.floor(id / BLOCK))])[encode(id)]
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    kv, queue, refused, PAGE, STEPS = {}, {}, nil, 3, 9200000
    library = {{id = 1, series = {'Saga'}}, {id = 2, name = 'Wings', developers = {'D'}}, {id = 3, publishers = {'P'}},
        {id = 4, name = '<Four>', genres = {'adventure'}}, {id = 5, tags = {'space', 'SPACE', 'space'}}, {id = 6, genres = {'Adventure'}},
        {id = 7, developers = {'P'}}, {id = 9, name = 'Nine', series = {'Saga', 'saga'}, developers = {'D'}, publishers = {'P'},
        genres = {'Adventure'}, tags = {'space'}}}
    tests[n][2]()
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

test('ranks by weight over every page, without itself, repeated tags or another kind of term', function()
    assert(press(1).pending)
    assert(run_queue().games == 8)
    assert(relations(9) == '1,2,3,4,6' and relations(7) == '' and relations(4) == '6,9' and relations(5) == '9')
    assert(kv.work == nil and kv.terms == nil and kv.marks == nil and kv['ids:1'] == nil and kv['refs:3'] == nil)
end)

test('one game for each job gives the same as all in one', function()
    press(1)
    run_queue()
    local blocks = {kv['related:0'], kv['related:1']}
    STEPS = 5000
    press(2)
    local last, jobs = run_queue()
    assert(last.ok and jobs == 10 and kv['related:0'] == blocks[1] and kv['related:1'] == blocks[2])
end)

test('leaving common terms for last gives what adding everything up gives', function()
    library, PAGE = {}, 100
    for id = 1, 240 do
        library[id] = {id = id, genres = {'g' .. id % 3}, tags = {'all', 't' .. id % 7, 'u' .. id % 40}, developers = {'d' .. id % 60}}
    end
    press(1)
    run_queue()
    local worth = {genres = 2, tags = 1, developers = 8}
    for _, self in ipairs({1, 77, 240}) do
        local scored = {}
        for _, other in ipairs(library) do
            local score = 0
            for field, weight in pairs(worth) do
                for _, mine in ipairs(library[self][field]) do
                    for _, theirs in ipairs(other[field]) do score = score + (mine == theirs and weight or 0) end
                end
            end
            if other.id ~= self then scored[#scored + 1] = {id = other.id, score = score} end
        end
        table.sort(scored, function(a, b) return a.score > b.score or (a.score == b.score and a.id < b.id) end)
        local best = {}
        for i = 1, 5 do best[i] = scored[i].id end
        assert(relations(self) == table.concat(best, ','))
    end
end)

test('a new round replaces one that is half done', function()
    press(1)
    local old = table.remove(queue)
    press(2)
    assert(decode(job_run(encode(old))).superseded and run_queue().games == 8)
end)

test('a failure says so in plain words', function()
    for method, code in pairs({['games.query'] = 'library_unavailable', ['kv.set'] = 'not_saved', ['jobs.enqueue'] = 'not_queued'}) do
        refused = method
        local r = press(3)
        assert(not r.ok and r.code == code and r.error:find('^%u') and not r.error:find('_'))
    end
end)

test('a library too big for the index to be read back stops at once and leaves nothing behind', function()
    STEPS = 1
    press(1)
    local last = run_queue()
    assert(last.code == 'too_many' and #queue == 0 and next(kv) == nil)
end)

test('the page of a game lists its neighbours by the name they have now', function()
    local ask = '{"slot":"details.game-relations","game_id":9,"game":{"id":9}}'
    assert(ui_resolve(ask) == 'null')
    press(1)
    run_queue()
    local items = decode(ui_resolve(ask)).payload.items
    assert(#items == 2 and items[1].title == 'Wings' and items[1].game_id == 2 and items[2].title == '(Four)')
    local rows = decode(ui_resolve('{"slot":"settings.game-relations"}')).payload.rows
    assert(rows[1].value == '28/12/2026' and rows[2].value == '8')
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].id == 'game-relations.rebuild')
end)

-- Plain Lua has io and no step limit, so it can run them all at once.
if io then
    for n in ipairs(tests) do run_test(n) end
end
