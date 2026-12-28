-- Append to src/main.lua as a single sandbox chunk, then call run_test(1), run_test(2)... until nil, so that
-- each test has the steps of a call of its own. The app is a stand-in with the messages of plugin-v1.md.
local tests, passed, kv, queue, refused, calls, cut, library = {}, 0

function host_call(method, raw)
    local p = decode(raw)
    calls = calls + 1
    if method == refused or cut and calls >= cut then error('failed') end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    if method == 'games.query' then
        assert(p.include_hidden == false and p.hide_secondary_duplicates and #p.fields > 0)
        local rows, wanted, more = {}, {}, false
        for _, id in ipairs(p.game_ids or {}) do wanted[id] = true end
        for _, game in ipairs(library) do
            local asked = not game.is_hidden and (p.game_ids and wanted[game.id] or not p.game_ids and game.id > p.after_id)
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
    return decode(action_invoke('{"action_id":"play-next.refresh","job_id":' .. job .. ',"game_id":1,"generated_at":"2026-12-28T10:00:00Z"}'))
end
local function run_queue()
    local last
    while queue[1] do last = decode(job_run(encode(table.remove(queue, 1)))) end
    return last
end
local function summary() return encode(decode(kv.live).summary) end
local function view(slot)
    local result = decode(ui_resolve('{"slot":"' .. slot .. '","now_s":1}'))
    if result ~= null then return result.payload end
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
    -- The game that shows what he likes comes last, on another page than the ones it decides about.
    library = {{id = 2, name = 'Match', genres = {'rpg'}, developers = {'Studio'}, tags = {'Co-op'}, effective_playtime_s = 30},
        {id = 3, name = 'Done', completed = true, critic_score = 100, community_score = 100},
        {id = 4, name = 'Popular', critic_score = 100, community_score = 100},
        {id = 8, name = 'Other', genres = {'Sports'}, effective_playtime_s = 7200},
        {id = 9, name = 'Played', genres = {'RPG', 'RPG'}, developers = {'Studio'}, tags = {'Co-op'}, effective_playtime_s = 72000}}
    tests[n][2]()
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

test('taste is taken from the whole library before any game is scored', function()
    assert(press(1).pending)
    local last = run_queue()
    assert(last.ok and kv.work == nil and decode(kv.live).summary.games == 5)
    local picks = decode(kv.live).summary.picks
    assert(#picks == 2 and picks[1].game_id == 2 and picks[1].score == 600)
    assert(picks[2].game_id == 4 and picks[2].score == 450)
    local paged = summary()
    PAGE = 100
    press(2)
    run_queue()
    assert(summary() == paged)
end)

test('a new round replaces one that is half done', function()
    press(1)
    job_run(encode(table.remove(queue)))
    local old = table.remove(queue)
    press(2)
    job_run(encode(table.remove(queue, 1)))
    assert(decode(job_run(encode(old))).superseded and run_queue().ok and decode(kv.live).run:find('^2%-'))
end)

test('equal scores keep the older game first and only ten are kept', function()
    library = {}
    for id = 1, 14 do library[id] = {id = id, name = 'Game ' .. encode(id), critic_score = id == 14 and 90 or 50} end
    press(1)
    run_queue()
    local cards = view('fullscreen.home').cards
    assert(#cards == 10 and cards[1].game_id == 14 and cards[2].game_id == 1 and cards[10].game_id == 9)
end)

test('a failure keeps the last picks and says so in plain words', function()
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

for part = 1, 8 do
    test('a cut at any point ends in the same result, and he always sees a whole one, part ' .. part, function()
        cut_everywhere(part, summary, function() library[3].critic_score = 1 end)
    end)
end

test('a late retry of a finished run leaves the newer one alone', late_retry)

test('a cancelled run leaves what he sees, and the next one cleans up after it', function()
    cancel_half_way(summary, 2)
end)

test('what cannot be read is a failure and not a newer run', function()
    press(1)
    refused = 'kv.get'
    local r = decode(job_run(encode(queue[1])))
    assert(not r.ok and r.code == 'not_read' and not r.superseded and r.error:find('^%u'))
end)

test('a game he has hidden, removed, finished or played since is not offered any more', function()
    for id = 10, 14 do library[#library + 1] = {id = id, name = 'Game ' .. encode(id), critic_score = 50} end
    press(1)
    run_queue()
    assert(#view('fullscreen.home').cards == 7)
    library[6].is_hidden, library[7].completed, library[8].effective_playtime_s = true, true, 7200
    library[9].name = 'Renamed'
    table.remove(library, 10)
    local cards = view('fullscreen.home').cards
    assert(#cards == 3 and cards[3].title == 'Renamed' and #view('settings.play-next').rows == 4)
    for _, game in ipairs(library) do game.is_hidden = true end
    assert(not view('fullscreen.home'))
end)

test('the shelf and the settings show plain titles in Spanish', function()
    assert(not view('fullscreen.home') and view('settings.play-next').rows[1].value == 'Nunca')
    library[1].name = '<b>x</b>javascript:alert(1)'
    press(1)
    run_queue()
    local card, rows = view('fullscreen.home').cards[1], view('settings.play-next').rows
    assert(card.title == '(b)x(/b)javascript_alert(1)' and card.subtitle == 'Empezado')
    assert(rows[1].value == '28/12/2026' and rows[3].label == '2' and rows[3].value == 'Popular · Sin empezar')
    assert(view('game.context_actions').actions[1].id == 'play-next.refresh')
end)

test('JSON numbers must have a decimal integer part and complete fraction and exponent', function()
    assert(ui_resolve('{"slot":"other","n":-0.25E+2,"positive":1.25e-2}') == 'null')
    for _, token in ipairs({'0x10', '+1', '01', '-01', '.5', '1.', '1e', '1e+'}) do
        assert(not pcall(ui_resolve, '{"slot":"other","n":' .. token .. '}'), token)
    end
    assert(not pcall(ui_resolve, [[{"slot":null, "\u0073lot" : "game.context_actions"}]]))
end)

-- Plain Lua has io and no step limit, so it can run them all at once.
if io then
    for n in ipairs(tests) do run_test(n) end
end
