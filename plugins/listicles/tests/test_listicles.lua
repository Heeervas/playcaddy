-- Concatenate after src/main.lua. The fixture crosses the JSON-string boundary.
local passed, db, writes, denied, games, queries = 0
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
    if method == 'games.query' then
        queries = queries + 1
        return games
    end
    error('unexpected call')
end

local function test(name, fn)
    db, writes, denied, games, queries = {}, {}, nil, nil, 0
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
    assert(view('game.context_actions').actions[1].id == 'listicles.add')
    assert(invoke({action = 'unknown'}).error == 'unknown_action' and #writes == 0)
    assert(decode(shutdown('{}')).ok)
end)

local function change(action, id, rank, name)
    return invoke({action = 'listicles.' .. action, game_id = id, rank = rank, list = name or 'Backlog'})
end

test('add, insert at rank and move in both directions', function()
    assert(not view('settings.listicles') and not view('details.game-relations', 3))
    assert(change('add', 1).ok and change('add', 3).ok and change('add', 2, 2).ok)
    assert(change('add', 2).ok and #writes == 3)
    assert(view('details.game-relations', 2).items[1].rank == 2)
    assert(change('reorder', 3, 1).ok)
    games = '{"games":[{"id":3,"name":"Orbit"}]}'
    local items = view('settings.listicles').items
    assert(queries == 1 and items[1].subtitle == 'Orbit' and items[2].subtitle == 'Game 1')
    assert(#items == 3 and items[1].game_id == 3 and items[2].game_id == 1 and items[3].game_id == 2)
    assert(change('reorder', 3, 3).ok and view('game.badges', 3).badges[1].label == 'Backlog #3')
end)

test('independent memberships and removing the final member', function()
    assert(change('add', 1).ok and change('add', 1, 1, 'RPG').ok)
    assert(#view('game.badges', 1).badges == 2)
    assert(change('remove', 1).ok and change('remove', 1).ok)
    assert(view('details.game-relations', 1).items[1].title == 'RPG')
    assert(change('remove', 1, nil, 'RPG').ok and not view('settings.listicles'))
    assert(not view('game.badges', 1))
end)

test('missing membership, invalid rank and corrupt reads do not rewrite lists', function()
    assert(change('add', 1).ok)
    assert(change('reorder', 2, 1).error == 'not_a_member')
    assert(change('reorder', 1, 0).error == 'invalid_rank')
    denied = 'kv.set'
    assert(change('remove', 1).error == 'write_failed')
    denied, db.lists = nil, {{name = 'Bad', ids = {1, 1}}}
    assert(change('add', 2).error == 'lists_unavailable' and #writes == 1)
end)

local tags_in, tags_out = '<spoiler>x</spoiler><Esc>', '(spoiler)x(/spoiler)(Esc)'
local uri_in, uri_out = 'javascript:alert(1)vbscript:xdata:text/html,x', 'javascript_alert(1)vbscript_xdata_text_html,x'

test('list and member names are plain text on every surface', function()
    assert(change('add', 1, nil, tags_in .. uri_in).ok)
    games = encode({games = {{id = 1, name = 'Java\nScript:' .. tags_in .. uri_in}}})
    local item = view('settings.listicles').items[1]
    assert(item.title == tags_out .. uri_out and item.subtitle == 'javascript_' .. tags_out .. uri_out)
    assert(view('game.badges', 1).badges[1].label == item.title .. ' #1')
    assert(view('details.game-relations', 1).items[1].title == item.title)
end)

test('empty membership never queries the entire library or overwrites corrupt lists', function()
    db.lists = {{name = 'Empty', ids = setmetatable({}, array)}}
    assert(not view('settings.listicles') and queries == 0)
    assert(change('add', 1).error == 'lists_unavailable' and #writes == 0)
end)

test('JSON numbers must have a decimal integer part and complete fraction and exponent', function()
    assert(ui_resolve('{"slot":"other","n":-0.25E+2,"positive":1.25e-2}') == 'null')
    for _, token in ipairs({'0x10', '+1', '01', '-01', '.5', '1.', '1e', '1e+'}) do
        assert(not pcall(ui_resolve, '{"slot":"other","n":' .. token .. '}'), token)
    end
end)

return tostring(passed)
