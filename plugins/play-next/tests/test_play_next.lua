-- Concatenate after src/main.lua. The fixture crosses the JSON-string boundary.
local passed, db, writes, denied, games = 0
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
    error('unexpected call')
end

local function test(name, fn)
    db, writes, denied, games = {}, {}, nil, nil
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
    assert(view('game.context_actions').actions[1].id == 'play-next.refresh')
    assert(invoke({action = 'unknown'}).error == 'unknown_action' and #writes == 0)
    assert(decode(shutdown('{}')).ok)
end)

local refresh_action = {action = 'play-next.refresh', top_n = 2}

test('playtime-weighted genre, developer and tag matches beat generic ratings', function()
    assert(not view('fullscreen.home'))
    games = [[{"games":[
        {"id":9,"name":"Played","genres":["RPG"],"developers":["Studio"],"tags":["Co-op"],"effective_playtime_s":72000},
        {"id":8,"name":"Other","genres":["Sports"],"effective_playtime_s":7200},
        {"id":4,"name":"Popular","critic_score":100,"community_score":100},
        {"id":2,"name":"Match","genres":["rpg"],"developers":["Studio"],"tags":["Co-op"],"effective_playtime_s":30},
        {"id":3,"name":"Done","completed":true,"critic_score":100},
        {"id":1,"name":"Hidden","is_hidden":true,"critic_score":100}]}]]
    assert(invoke(refresh_action).ok and invoke(refresh_action).ok)
    assert(writes[1].idempotency_key == writes[2].idempotency_key)
    games = nil
    local cards = view('fullscreen.home').cards
    assert(#cards == 2 and cards[1].title == 'Match' and cards[1].subtitle == 'Continue')
    assert(cards[2].game_id == 4 and view('settings.play-next').rows[2].value == 'Match · Continue')
end)

test('cold start, score ties and optional short-session boost', function()
    games = [[{"games":[{"id":3,"name":"Short","hltb_main_s":3600,"critic_score":60,"community_score":70},
        {"id":2,"name":"Second","critic_score":90,"community_score":90,"hltb_main_s":null},
        {"id":1,"name":"First","critic_score":90,"community_score":90}]}]]
    assert(decode(job_run('{"top_n":1}')).ok and view('fullscreen.home').cards[1].game_id == 1)
    assert(decode(job_run('{"short_session":true,"top_n":1}')).ok)
    assert(view('fullscreen.home').cards[1].game_id == 3)
    assert(writes[1].idempotency_key ~= writes[2].idempotency_key)
end)

test('partial query and rejected writes preserve picks; complete empty snapshot clears', function()
    assert(decode(job_run('{"games":[{"id":3,"name":"New"}]}')).ok)
    games = '{"games":[],"has_more":true}'
    assert(invoke(refresh_action).error == 'snapshot_unavailable')
    denied = 'kv.set'
    assert(decode(job_run('{"games":[]}')).error == 'write_failed')
    assert(view('fullscreen.home').cards[1].game_id == 3 and #writes == 1)
    denied = nil
    assert(decode(job_run('{"games":[]}')).ok and not view('fullscreen.home'))
end)

local tags_in, tags_out = '<spoiler>x</spoiler><Esc>', '(spoiler)x(/spoiler)(Esc)'
local uri_in, uri_out = 'javascript:alert(1)vbscript:xdata:text/html,x', 'javascript_alert(1)vbscript_xdata_text_html,x'

test('SQLite zero flags remain eligible, ones exclude hidden and completed games', function()
    games = [[{"games":[{"id":1,"name":"Open","is_hidden":0,"completed":0},
        {"id":2,"name":"Hidden","is_hidden":1},{"id":3,"name":"Done","completed":1}]}]]
    assert(invoke(refresh_action).ok)
    local picks = db.picks.picks
    assert(#picks == 1 and picks[1].game_id == 1)
end)

test('cached titles and subtitles render as plain text, never arbitrary KV fields', function()
    db.picks = {picks = {{game_id = 1, title = tags_in .. uri_in, score = 10,
        subtitle = 'VBScript:x\n', extra = '<div>'}}}
    local card = view('fullscreen.home').cards[1]
    assert(card.title == tags_out .. uri_out and card.subtitle == 'vbscript_x' and not card.extra)
    assert(view('settings.play-next').rows[2].value == card.title .. ' · vbscript_x')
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
