-- Append to src/main.lua as a single sandbox chunk, then call run_test(1), run_test(2)... until nil, so that
-- each test has the steps of a call of its own. The app is a stand-in with the messages of plugin-v1.md.
local tests, passed, kv, queue, refused, calls, cut, library = {}, 0

function host_call(method, raw)
    local p = decode(raw)
    calls = calls + 1
    if method == refused or cut and calls >= cut then error('failed') end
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
    for _, job in ipairs(queue) do
        if job.key == p.idempotency_key then return '{"ok":true,"accepted":true,"queued":true,"job_id":9}' end
    end
    queue[#queue + 1] = {key = p.idempotency_key, kind = p.kind, payload = p.payload}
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
-- A value of the result he sees, as it is stored.
local function live(name)
    return kv.live and kv[decode(kv.live).run .. '/' .. name]
end
local function relations(id)
    return decode(live('related:' .. encode(math.floor(id / BLOCK))))[encode(id)]
end
local function all_relations()
    return (live('related:0') or '') .. (live('related:1') or '') .. encode(decode(kv.live).summary)
end

-- A press and everything it queues, cut at every call to the app in turn, as when the app closes: that job is then
-- done again. `part` of 8, for the steps of one call. `shown` gives as text what he sees, which must always be one of the two results, whole.
local function cut_everywhere(part, shown, change, own)
    press(1)
    run_queue()
    local before, first = shown(), {}
    for key, value in pairs(kv) do first[key] = value end
    change()
    press(2)
    calls = 0
    run_queue()
    local after, total = shown(), calls
    assert(before ~= after and total > 5)
    for n = part, total, 8 do
        kv, queue = {}, {}
        for key, value in pairs(first) do kv[key] = value end
        press(2)
        calls, cut = 0, n
        while queue[1] do
            local answer = decode(job_run(encode(queue[1])))
            if not cut or calls < cut then
                assert(answer.ok and not answer.superseded)
                table.remove(queue, 1)
            end
            if cut and calls >= cut then cut = nil end
            local now = shown()
            assert(now == before or now == after, 'cut at ' .. n)
        end
        assert(shown() == after, 'not finished after the cut at ' .. n)
        local live = decode(kv.live).run .. '/'
        for key in pairs(kv) do
            assert(key == 'live' or key:sub(1, #live) == live or own and own[key], key .. ' left by the cut at ' .. n)
        end
    end
end

-- A run that he cancelled changes nothing he sees, and the next one takes away what it left.
local function cancel_half_way(shown, jobs)
    press(1)
    run_queue()
    local before = shown()
    press(2)
    for _ = 1, jobs do assert(decode(job_run(encode(table.remove(queue, 1)))).pending) end
    queue = {}
    assert(kv.work and shown() == before)
    press(3)
    run_queue()
    assert(not kv.work)
    for key in pairs(kv) do assert(not key:find('^[12]%-'), key) end
end

-- A run that was cut while it cleaned up is done again when a newer one is already at work: that one must finish.
local function late_retry()
    press(1)
    local before, last
    while queue[1] do
        before = {}
        for key, value in pairs(kv) do before[key] = value end
        last, calls = encode(table.remove(queue, 1)), 0
        job_run(last)
    end
    kv, calls, cut = before, 0, calls
    job_run(last)
    cut = nil
    assert(decode(kv.live).run:find('^1%-') and kv.work)
    press(2)
    job_run(encode(table.remove(queue, 1)))
    local names, work = kv.names, kv.work
    assert(decode(job_run(last)).ok and names and work and kv.names == names and kv.work == work)
    local answer = run_queue()
    assert(answer.ok and not answer.superseded and decode(kv.live).run:find('^2%-') and not kv.work)
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    calls, cut = 0, nil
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
    assert(run_queue().ok and decode(kv.live).summary.games == 8)
    assert(relations(9) == '1,2,3,4,6' and relations(7) == '' and relations(4) == '6,9' and relations(5) == '9')
    local left = 0
    for _ in pairs(kv) do left = left + 1 end
    assert(left == 2 and live('related:0')) -- The result and what points to it.
end)

test('one game for each job gives the same as all in one', function()
    press(1)
    run_queue()
    local before = all_relations()
    STEPS = 5000
    press(2)
    local last, jobs = run_queue()
    assert(last.ok and jobs == 12 and all_relations() == before)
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
    assert(decode(job_run(encode(old))).pending and #queue == 2)
    assert(run_queue().ok and decode(kv.live).run:find('^2%-') and relations(9) == '1,2,3,4,6')
end)

test('a failure says so in plain words', function()
    for method, code in pairs({['games.query'] = 'library_unavailable', ['kv.set'] = 'not_saved', ['jobs.enqueue'] = 'not_queued'}) do
        refused = method
        queue = {}
        local r = press(3)
        if r.ok then r = run_queue() end
        assert(not r.ok and r.code == code and r.error:find('^%u') and not r.error:find('_'))
    end
end)

test('a library too big for the index to be read back stops at once and changes nothing he sees', function()
    press(1)
    run_queue()
    local before = all_relations()
    STEPS = 1
    press(2)
    assert(run_queue().code == 'too_many' and #queue == 0 and all_relations() == before)
end)

for part = 1, 8 do
    test('a cut at any point ends in the same result, and he always sees a whole one, part ' .. part, function()
        cut_everywhere(part, all_relations, function() library[8].series = nil end)
    end)
end

test('a late retry of a finished run leaves the newer one alone', late_retry)

test('a cancelled run leaves what he sees, and the next one cleans up after it', function()
    cancel_half_way(all_relations, 3)
end)

test('what cannot be read is a failure and not a newer run', function()
    press(1)
    refused = 'kv.get'
    local r = decode(job_run(encode(queue[1])))
    assert(not r.ok and r.code == 'not_read' and not r.superseded and r.error:find('^%u'))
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
