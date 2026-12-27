-- Concatenate after src/main.lua. The fixture crosses the JSON-string boundary.
local passed, db, writes, denied, games, sessions = 0
function host_call(method, raw)
    local p = decode(raw)
    if method == denied then return '{"ok":false}' end
    if method == 'kv.get' then return encode({value = db[p.key]}) end
    if method == 'kv.set' then
        assert(#p.idempotency_key == 16 and p.idempotency_key:match('^%x+$'))
        writes[#writes + 1] = p
        db[p.key] = p.value
        return '{"ok":true,"error":null}'
    end
    if method == 'games.query' then return games end
    if method == 'sessions.query' then return sessions end
    error('unexpected call')
end

local function test(name, fn)
    db, writes, denied, games, sessions = {}, {}, nil, nil, nil
    local ok, err = pcall(fn)
    if not ok then error(name .. ': ' .. tostring(err)) end
    passed = passed + 1
    print('ok - ' .. name)
end

local function invoke(p) return decode(action_invoke(encode(p))) end
local function view(slot, id)
    local result = decode(ui_resolve(encode({slot = slot, game_id = id})))
    if result ~= null then return result.payload end
end

test('lifecycle and dispatch', function()
    assert(decode(initialize('{}')).protocol == 1 and library_sync('{}') == 'null')
    assert(metadata_resolve('{}') == 'null' and ui_resolve('{"slot":"other"}') == 'null')
    assert(view('game.context_actions').actions[1].id == 'year-in-review.generate')
    assert(invoke({action = 'unknown'}).error == 'unknown_action' and #writes == 0)
    assert(decode(shutdown('{}')).ok)
end)

local generate_action = {action = 'year-in-review.generate', year = 2026}

test('year boundaries, monthly cadence, dated milestones and no lifetime double count', function()
    games = [[{"games":[
        {"id":1,"name":"First","primary_source":"GOG","effective_playtime_s":900000,"genres":["RPG","RPG"],"completed_at":"2026-03-03"},
        {"id":2,"name":"Second","primary_source":"Steam","genres":["RPG"],"completed_at":"2025-01-02","favorite_added_at":"2026-04-04"}]}]]
    sessions = [[{"sessions":[
        {"game_id":1,"started_at":"2025-12-31","duration_s":8000},
        {"game_id":1,"started_at":"2026-01-01T10:00:00Z","duration_s":7200},
        {"game_id":1,"started_at":"2026-12-31","duration_s":3600},
        {"game_id":2,"year":2026,"month":12,"duration_s":1800},
        {"game_id":2,"started_at":"2027-01-01","duration_s":3600}]}]]
    assert(invoke(generate_action).ok)
    local report = db['review:2026']
    assert(report.played == 2 and report.total_s == 12600 and report.store == 'GOG')
    assert(report.completions == 1 and report.favorites_added == 1 and report.genres[1].seconds == 12600)
    assert(report.monthly_s[1] == 7200 and report.monthly_s[12] == 5400 and #report.monthly_s == 12)
    assert(view('fullscreen.home').cards[1].subtitle == '2 games · 3.5 h')
    assert(view('settings.year-in-review').rows[6].value == '3.0 h')
    assert(decode(job_run('{"year":2025}')).ok and db['review:2025'].total_s == 8000)
    assert(decode(ui_resolve('{"slot":"fullscreen.home","year":2026}')).payload.cards[1].badge == 'First')
end)

test('top five sorted by summed time with stable ties', function()
    games = [[{"games":[{"id":1,"name":"A"},{"id":2,"name":"B"},{"id":3,"name":"C"},{"id":4,"name":"D"},{"id":5,"name":"E"},{"id":6,"name":"F"},{"id":7,"name":"G"}]}]]
    local entries = {}
    for i = 1, 7 do
        entries[i] = string.format('{"game_id":%d,"year":2026,"month":1,"duration_s":%d}', i, i * 60)
    end
    entries[8] = '{"game_id":1,"year":2026,"month":2,"duration_s":360}'
    sessions = '{"sessions":[' .. table.concat(entries, ",") .. "]}"
    assert(invoke(generate_action).ok)
    local top = db['review:2026'].top
    assert(#top == 5 and top[1].game_id == 1 and top[2].game_id == 7 and top[5].game_id == 4)
end)

test('incomplete and rejected generations never replace a report; empty year collapses', function()
    games, sessions = '{"games":[]}', '{"sessions":[],"truncated":true}'
    assert(invoke(generate_action).error == 'sessions_unavailable')
    sessions, denied = '{"sessions":[]}', 'kv.set'
    assert(invoke(generate_action).error == 'write_failed' and #writes == 0)
    denied = nil
    assert(invoke(generate_action).ok and not view('fullscreen.home') and not view('settings.year-in-review'))
end)

test('genres fold once per game, keep first spelling, sort by time then name and stop at 16', function()
    local genres = {'RPG', 'rpg', 'Zebra', 'Alpha'}
    for i = 1, 16 do genres[#genres + 1] = string.format('Other%02d', i) end
    games = encode({games = {{id = 1, name = 'A', genres = genres}, {id = 2, name = 'B', genres = {'Rpg', 'Zebra'}}}})
    sessions = [[{"sessions":[{"game_id":1,"year":2026,"month":1,"duration_s":100},
        {"game_id":2,"year":2026,"month":1,"duration_s":50}]}]]
    assert(invoke(generate_action).ok)
    local rows = db['review:2026'].genres
    assert(#rows == 16 and rows[1].name == 'RPG' and rows[1].seconds == 150)
    assert(rows[2].name == 'Zebra' and rows[3].name == 'Alpha' and rows[16].name == 'Other13')
end)

test('JSON numbers must have a decimal integer part and complete fraction and exponent', function()
    assert(ui_resolve('{"slot":"other","n":-0.25E+2,"positive":1.25e-2}') == 'null')
    for _, token in ipairs({'0x10', '+1', '01', '-01', '.5', '1.', '1e', '1e+'}) do
        assert(not pcall(ui_resolve, '{"slot":"other","n":' .. token .. '}'), token)
    end
end)

test('compact and escaped keys cannot shadow a null field', function()
    assert(not pcall(ui_resolve, [[{"slot":null, "\u0073lot" : "game.context_actions"}]]))
end)

return tostring(passed)
