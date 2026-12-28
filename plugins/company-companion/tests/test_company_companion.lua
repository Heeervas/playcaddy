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
    return decode(action_invoke('{"action_id":"company-companion.refresh","job_id":' .. job .. ',"game_id":1,"generated_at":"2026-12-28T10:00:00Z"}'))
end
local function run_queue()
    local last
    while queue[1] do last = decode(job_run(encode(table.remove(queue, 1)))) end
    return last
end
local function shown(id)
    for _, game in ipairs(library) do
        if game.id == id then
            local reply = decode(ui_resolve(encode({slot = 'details.game-relations', game_id = id, game = game})))
            return reply ~= null and reply.payload.items or nil
        end
    end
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
    kv, queue, refused, PAGE, BUCKETS, MERGED = {}, {}, nil, 2, 32, 8
    library = {{id = 1, name = 'One', developers = {'Ñandú  Soft'}, publishers = {'Big'}, is_installed = true, effective_playtime_s = 7200, user_score = 80},
        {id = 2, name = 'Two', developers = {'Ñandú Soft', 'ñandú soft'}, publishers = {'BIG'}, completed = true, effective_playtime_s = 1800, user_score = 91},
        {id = 3, name = 'Three', developers = {'Big'}}, {id = 4, name = 'Four'}, {id = 5, name = 'Five', publishers = {'big'}}}
    tests[n][2]()
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

test('totals and games are put together over every page and role', function()
    assert(press(1).pending)
    local last = run_queue()
    local summary = decode(kv.live).summary
    assert(last.ok and summary.games == 5 and summary.companies == 4 and kv.work == nil)
    for key in pairs(kv) do assert(not key:find('part:')) end
    local items = shown(1)
    assert(#items == 2 and items[1].title == 'Two' and items[1].subtitle == 'Ñandú Soft · estudio')
    assert(items[2].title == 'Five' and items[2].subtitle == 'Big · editora')
    assert(items[2].meta == '3 juegos, 1 instalado, 1 terminado, 2 h jugadas, nota media 86')
    assert(not shown(3) and not shown(4))
end)

-- The run on his library ended here: a page of six games with 25 companies was refused.
test('a page with many companies in few games is read like any other', function()
    PAGE = 6
    library = {}
    for id = 1, 6 do
        library[id] = {id = id, name = 'Game ' .. id, developers = {'Shared'}, publishers = {}}
        for n = 1, 12 do library[id].publishers[n] = 'Publisher ' .. id .. '-' .. n end
    end
    assert(press(1).pending and run_queue().ok and decode(kv.live).summary.companies == 73 and #shown(1) == 5)
end)

test('a new round replaces one that is half done', function()
    press(1)
    local first = table.remove(queue)
    job_run(encode(first))
    local old = table.remove(queue)
    press(2)
    job_run(encode(table.remove(queue, 1)))
    assert(decode(job_run(encode(old))).superseded and run_queue().ok and decode(kv.live).run:find('^2%-'))
end)

local function companies()
    local out = {encode(decode(kv.live).summary)}
    for place = 0, BUCKETS - 1 do out[#out + 1] = tostring(kv[decode(kv.live).run .. '/companies:' .. encode(place)]) end
    return table.concat(out)
end

for part = 1, 8 do
    test('a cut at any point ends in the same result, and he always sees a whole one, part ' .. part, function()
        BUCKETS, MERGED = 3, 2
        cut_everywhere(part, companies, function() library[5].publishers = {'New'} end)
    end)
end

test('a late retry of a finished run leaves the newer one alone', late_retry)

test('a cancelled run leaves what he sees, and the next one cleans up after it', function()
    cancel_half_way(companies, 4)
end)

test('what cannot be read is a failure and not a newer run', function()
    press(1)
    refused = 'kv.get'
    local r = decode(job_run(encode(queue[1])))
    assert(not r.ok and r.code == 'not_read' and not r.superseded and r.error:find('^%u'))
end)

test('a part that cannot be read stops the work, and what he sees stays', function()
    press(1)
    run_queue()
    local before = companies()
    press(2)
    for _ = 1, 3 do job_run(encode(table.remove(queue, 1))) end
    kv[decode(kv.names).run .. '/part:2:0'] = nil
    assert(run_queue().code == 'not_read' and companies() == before)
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

test('names are shown as they are now and as plain text', function()
    press(1)
    run_queue()
    library[2].name = '<b>x</b>javascript:alert(1)'
    assert(shown(1)[1].title == '(b)x(/b)javascript_alert(1)')
    library[2] = {id = 2}
    assert(#shown(1) == 1)
    local rows = decode(ui_resolve('{"slot":"settings.company-companion"}')).payload.rows
    assert(rows[1].value == '28/12/2026' and rows[2].value == '5' and rows[3].value == '4')
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].id == 'company-companion.refresh')
end)

-- Plain Lua has io and no step limit, so it can run them all at once.
if io then
    for n in ipairs(tests) do run_test(n) end
end
