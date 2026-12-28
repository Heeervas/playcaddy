-- Concatenate after src/main.lua. The app is a stand-in with the messages of plugin-v1.md.
local passed, kv, queue, refused, library = 0

function host_call(method, raw)
    local p = decode(raw)
    if method == refused then error('broker rejected request') end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    if method == 'games.query' then
        assert(p.include_hidden == false and p.hide_secondary_duplicates and #p.fields > 0)
        local rows, more = {}, false
        for _, game in ipairs(library) do
            if game.id > p.after_id and #rows == p.limit then more = true end
            if game.id > p.after_id and #rows < p.limit then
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
    return decode(action_invoke('{"action_id":"play-next.refresh","job_id":' .. job .. ',"game_id":1,"generated_at":"2026-12-28T10:00:00Z"}'))
end
local function run_queue()
    local last
    while queue[1] do last = decode(job_run(encode(table.remove(queue, 1)))) end
    return last
end
local function view(slot)
    local result = decode(ui_resolve('{"slot":"' .. slot .. '","now_s":1}'))
    if result ~= null then return result.payload end
end

local function test(name, fn)
    kv, queue, refused, PAGE = {}, {}, nil, 2
    -- The game that shows what he likes comes last, on another page than the ones it decides about.
    library = {{id = 2, name = 'Match', genres = {'rpg'}, developers = {'Studio'}, tags = {'Co-op'}, effective_playtime_s = 30},
        {id = 3, name = 'Done', completed = true, critic_score = 100, community_score = 100},
        {id = 4, name = 'Popular', critic_score = 100, community_score = 100},
        {id = 8, name = 'Other', genres = {'Sports'}, effective_playtime_s = 7200},
        {id = 9, name = 'Played', genres = {'RPG', 'RPG'}, developers = {'Studio'}, tags = {'Co-op'}, effective_playtime_s = 72000}}
    local ok, err = pcall(fn)
    if not ok then error(name .. ': ' .. tostring(err)) end
    passed = passed + 1
    print('ok - ' .. name)
end

test('taste is taken from the whole library before any game is scored', function()
    assert(press(1).pending)
    local last = run_queue()
    assert(last.ok and last.games == 5 and kv.work == nil)
    local picks = decode(kv.picks).picks
    assert(#picks == 2 and picks[1].game_id == 2 and picks[1].score == 600 and picks[1].started)
    assert(picks[2].game_id == 4 and picks[2].score == 450 and not picks[2].started)
    local paged = kv.picks
    PAGE = 100
    press(2)
    run_queue()
    assert(kv.picks == paged)
end)

test('a new round replaces one that is half done', function()
    press(1)
    local old = table.remove(queue)
    press(2)
    assert(decode(job_run(encode(old))).superseded and run_queue().picks == 2)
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
    local before = kv.picks
    for method, code in pairs({['games.query'] = 'library_unavailable', ['kv.set'] = 'not_saved', ['jobs.enqueue'] = 'not_queued'}) do
        refused = method
        local r = press(3)
        assert(not r.ok and r.code == code and r.error:find('^%u') and not r.error:find('_') and kv.picks == before)
    end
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

return tostring(passed)
