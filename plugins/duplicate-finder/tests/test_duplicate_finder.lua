-- Append to src/main.lua as a single sandbox chunk, then call run_test(1), run_test(2)... until nil, so that
-- each test has the steps of a call of its own. The app is a stand-in with the messages of plugin-v1.md.
local tests, passed, kv, queue, refused, calls, cut, library = {}, 0

function host_call(method, raw)
    local p = decode(raw)
    calls = calls + 1
    if method == refused or cut and calls >= cut then error('failed') end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    if method == 'games.query' then
        assert(encode(p.fields) == '["name","release_date"]')
        local rows, wanted, more = {}, {}, false
        for _, id in ipairs(p.game_ids or {}) do wanted[id] = true end
        for _, game in ipairs(library) do
            local seen = (p.include_hidden or not game.is_hidden) and not (p.hide_secondary_duplicates and game.is_secondary)
            if p.game_ids and wanted[game.id] and seen then rows[#rows + 1] = encode(game) end
            if not p.game_ids and game.id > p.after_id and seen then
                if #rows == p.limit then
                    more = true
                    break
                end
                rows[#rows + 1] = encode(game)
            end
        end
        return '{"games":[' .. table.concat(rows, ',') .. '],"has_more":' .. tostring(more) .. ',"total":' .. #library .. '}'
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
    return decode(action_invoke('{"action_id":"duplicate-finder.scan","job_id":' .. job .. ',"game_id":1,"generated_at":"2026-12-28T10:00:00Z"}'))
end

local function run_queue()
    local last
    while queue[1] do last = decode(job_run(encode(table.remove(queue, 1)))) end
    return last
end

local function report()
    local live = decode(kv.live)
    return encode(live.summary) .. tostring(kv[live.run .. '/clusters']) .. tostring(kv[live.run .. '/undecided'])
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
    kv, queue, refused, PAGE = {}, {}, nil, 2
    library = {{id = 1, name = 'Quest: II'}, {id = 2, name = 'QUEST II™'}, {id = 3, name = 'Quest 2 GOTY'},
        {id = 4, name = 'Mega Man X'}, {id = 5}, {id = 6, name = 'Mega Man 10'}, {id = 9, name = "Quest 2 Director's Cut"},
        {id = 12, name = 'Solo'}}
    tests[n][2]()
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

test('a library of several pages gives the same groups as one page', function()
    assert(press(1).pending)
    assert(run_queue().ok and decode(kv.live).summary.clusters == 1)
    local paged = report()
    PAGE = 100
    press(2)
    assert(run_queue().ok and report() == paged and kv.work == nil)
    local cluster = decode(kv['2-0/clusters'])[1]
    assert(encode(cluster.game_ids) == '[1,2,3,9]' and cluster.exact and cluster.edition and cluster.numeral)
end)

test('a new search replaces one that is half done', function()
    press(1)
    job_run(encode(table.remove(queue)))
    local old = table.remove(queue)
    press(2)
    job_run(encode(table.remove(queue, 1)))
    assert(decode(job_run(encode(old))).superseded and #queue == 1)
    assert(run_queue().ok and decode(kv.live).run:find('^2%-'))
end)

test('a failure keeps the last report and says so in plain words', function()
    press(1)
    run_queue()
    local before = kv.live
    for method, code in pairs({['games.query'] = 'library_unavailable', ['kv.set'] = 'not_saved', ['jobs.enqueue'] = 'not_queued'}) do
        refused = method
        queue = {}
        local r = press(3)
        if r.ok then r = run_queue() end
        assert(not r.ok and r.code == code and r.error:find('^%u') and not r.error:find('_') and kv.live == before)
    end
end)

test('the settings show when, how many and the names as they are now', function()
    local ask = '{"slot":"settings.duplicate-finder","now_s":1}'
    assert(decode(ui_resolve(ask)).payload.rows[1].value == 'Nunca')
    press(1)
    run_queue()
    library[1].name = 'Quest II, <renombrado>'
    local rows = decode(ui_resolve(ask)).payload.rows
    assert(rows[1].value == '28/12/2026' and rows[2].value == '8' and rows[3].value == '0' and rows[4].value == '1')
    assert(rows[5].label == 'Quest II, (renombrado)' and rows[5].value == '4 copias: mismo título, otra edición, otra forma de escribir el número')
    assert(decode(ui_resolve('{"slot":"game.context_actions","game_id":1}')).payload.actions[1].id == 'duplicate-finder.scan')
end)

for part = 1, 8 do
    test('a cut at any point ends in the same result, and he always sees a whole one, part ' .. part, function()
        cut_everywhere(part, report, function() library[8].name = 'Quest 2' end)
    end)
end

test('a late retry of a finished run leaves the newer one alone', late_retry)

test('a cancelled run leaves what he sees, and the next one cleans up after it', function()
    cancel_half_way(report, 2)
end)

test('what cannot be read is a failure and not a newer run', function()
    press(1)
    refused = 'kv.get'
    local r = decode(job_run(encode(queue[1])))
    assert(not r.ok and r.code == 'not_read' and not r.superseded and r.error:find('^%u'))
end)

test('games with one title and years apart have a section of their own that says why', function()
    library = {{id = 1, name = 'Void', release_date = '1993-12-10'}, {id = 2, name = 'Void', release_date = '2016'},
        {id = 3, name = 'Near II', release_date = '2009-12-31'}, {id = 4, name = 'Near 2', release_date = '2010-01-01'},
        {id = 5, name = 'Later', release_date = '2010'}, {id = 6, name = 'Later', release_date = '9998-01-01'}, {id = 7, name = 'Later'},
        {id = 8, name = 'Old', release_date = '2001'}, {id = 9, name = 'Old Remastered', release_date = '2015'}}
    press(1)
    run_queue()
    local rows = decode(ui_resolve('{"slot":"settings.duplicate-finder"}')).payload.rows
    assert(rows[3].label == 'Mismo título con años distintos, no se juntan solos' and rows[3].value == '1')
    assert(rows[4].label == 'Void' and rows[4].value == 'Uno es de 1993 y otro de 2016, puede que no sean el mismo juego')
    assert(rows[5].value == '4' and rows[6].value == '2 copias: mismo título, años distintos')
    for _, field in ipairs({'is_hidden', 'is_secondary'}) do
        library[2][field] = true
        assert(decode(ui_resolve('{"slot":"settings.duplicate-finder"}')).payload.rows[3].value == '0')
        library[2][field] = nil
    end
end)

test('JSON escapes quotes, backslashes, controls and DEL without altering UTF-8', function()
    local text = '"\\é' .. string.char(127)
    for i = 0, 31 do text = text .. string.char(i) end
    local json = encode(text)
    assert(not json:find('%c') and decode(json) == text)
end)

-- Plain Lua has io and no step limit, so it can run them all at once.
if io then
    for n in ipairs(tests) do run_test(n) end
end
