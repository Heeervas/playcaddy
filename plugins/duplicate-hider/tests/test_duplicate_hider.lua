-- Append to src/main.lua as a single sandbox chunk, then call run_test(1), run_test(2)... until nil, so that
-- each test has the steps of a call of its own. The app is a stand-in with the messages of plugin-v1.md.
local tests, passed, kv, queue, groups, launched, refused, library = {}, 0

local function title_of(id)
    for _, game in ipairs(library) do
        if game.id == id then return game.name end
    end
end

function host_call(method, raw)
    local p = decode(raw)
    if method == refused then error('broker rejected request') end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    if method == 'games.query' then
        assert(p.include_hidden and p.hide_secondary_duplicates == false)
        local rows, more, primary = {}, false, nil
        for _, game in ipairs(library) do
            local asked = p.game_id and normalize(game.name) == normalize(title_of(p.game_id)) or not p.game_id and game.id > p.after_id
            if asked and #rows == p.limit then more = true end
            if asked and #rows ~= p.limit then
                local row = {id = game.id}
                for _, field in ipairs(p.fields) do row[field] = game[field] end
                rows[#rows + 1] = encode(row)
            end
        end
        for _, group in pairs(groups) do
            for _, id in ipairs(group.member_game_ids) do
                if id == p.game_id then primary = group.primary_game_id end
            end
        end
        return '{"games":[' .. table.concat(rows, ',') .. '],"has_more":' .. tostring(more)
            .. (primary and ',"primary_game_id":' .. primary or '') .. '}'
    end
    assert(p.idempotency_key ~= '')
    if method == 'kv.set' then
        kv[p.key] = p.value and encode(p.value) or nil
    elseif method == 'duplicates.propose' then
        groups[p.group_key] = p
    elseif method == 'launch.request' then
        launched[#launched + 1] = p
    else
        assert(method == 'jobs.enqueue', method)
        queue[#queue + 1] = {kind = p.kind, payload = p.payload}
    end
    return '{"ok":true,"accepted":true}'
end

local function click(action, id, job)
    return decode(action_invoke(encode({action_id = action, job_id = job or 1, request_id = 'job-' .. (job or 1), game_id = id, game = {id = id}})))
end
local function run_queue()
    local last, jobs = nil, 1
    while queue[1] do last, jobs = decode(job_run(encode(table.remove(queue, 1)))), jobs + 1 end
    return last, jobs
end
local function regroup_all(job)
    local first = click('duplicates.recompute', 5, job)
    assert(first.pending, first.code)
    return run_queue()
end
local function resolve(slot, id)
    local reply = decode(ui_resolve(encode({slot = slot, game_id = id, game = {id = id}})))
    return reply ~= null and reply.payload or nil
end
local function offered(id)
    local out = {}
    for i, action in ipairs(resolve('game.context_actions', id).actions) do out[i] = action.id:gsub('duplicates%.', '') end
    return table.concat(out, ' ')
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    kv, queue, groups, launched, refused, PAGE = {}, {}, {}, {}, nil, 2
    library = {{id = 2, name = 'QUEST   2', store = 'epic', is_installed = true}, {id = 5, name = 'Quest-2', store = 'gog', is_installed = true},
        {id = 6, name = 'Quest III', store = 'steam'}, {id = 8, name = '!!!'}, {id = 9, name = '  Quest™: II! ', store = 'steam'}}
    tests[n][2]()
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

test('a group is put together from every page', function()
    local last, jobs = regroup_all()
    assert(last.ok and last.grouped == 1 and last.games == 5 and jobs == 4)
    assert(groups['quest 2'].primary_game_id == 5 and encode(groups['quest 2'].member_game_ids) == '[2,5,9]')
    assert(next(kv) == nil)
end)

test('Roman numerals, trademarks and lone titles', function()
    PAGE = 100
    library = {{id = 1, name = 'Witcher® III: Wild Hunt'}, {id = 2, name = 'witcher 3 – wild hunt'}, {id = 3, name = 'I Am Alive'},
        {id = 4, name = '1 am alive'}, {id = 5, name = 'Victor'}, {id = 6, name = '5ictor'}, {id = 7, name = 'Mega Man X'}, {id = 8, name = 'Mega Man 10'}}
    assert(regroup_all().grouped == 1 and groups['witcher 3 wild hunt'])
end)

test('installed, then store, playtime, favourite and id decide which one is shown', function()
    PAGE = 100
    library = {{id = 1, name = 'A', store = 'steam'}, {id = 2, name = 'A', is_installed = true}, {id = 3, name = 'B', store = 'xbox-cloud'},
        {id = 4, name = 'B', store = 'xbox'}, {id = 5, name = 'C', is_favorite = true}, {id = 6, name = 'C', effective_playtime_s = 2},
        {id = 7, name = 'D'}, {id = 8, name = 'D', is_favorite = true}, {id = 9, name = 'E'}, {id = 10, name = 'E'}}
    regroup_all()
    local shown = {}
    for i, key in ipairs({'a', 'b', 'c', 'd', 'e'}) do shown[i] = groups[key].primary_game_id end
    assert(encode(shown) == '[2,4,6,8,9]')
end)

-- He hides copies by hand: one of those in front would take the game out of the library.
test('a copy he hid never goes first and cannot be put first', function()
    library[1].is_hidden, library[2].is_hidden = true, true
    regroup_all()
    assert(groups['quest 2'].primary_game_id == 9)
    assert(offered(9) == 'play.1 play.2' and click('duplicates.show.1', 9).code == 'hidden_copy')
    assert(resolve('details.game-relations', 9).rows[1].value == 'Instalada, la ocultaste')
end)

test('the buttons are in the manifest, name each copy and leave out what cannot be done', function()
    assert(offered(9) == 'play.1 play.2 show.1 show.2 show.3 recompute')
    regroup_all()
    assert(offered(9) == 'play.1 play.2 show.1 show.3' and offered(2) == 'play.2 show.1 show.3')
    assert(offered(6) == 'recompute')
    assert(resolve('game.context_actions', 9).actions[1].label == 'Jugar la copia: Epic')
    library[3].name = 'Quest 2'
    assert(resolve('game.context_actions', 9).actions[5].label == 'Mostrar en la biblioteca la copia: Steam (2)')
end)

test('his choice is shown and grouping again does not undo it', function()
    regroup_all()
    assert(click('duplicates.show.3', 5).game_id == 9 and groups['quest 2'].primary_game_id == 9)
    assert(regroup_all(2).ok and groups['quest 2'].primary_game_id == 9)
    click('duplicates.show.1', 5)
    assert(kv.choices == '[2]')
end)

test('playing another copy asks the app for exactly that one', function()
    assert(click('duplicates.play.1', 9, 7).ok and launched[1].game_id == 2 and launched[1].idempotency_key:find('job-7', 1, true))
    assert(click('duplicates.play.3', 2).code == 'not_installed' and click('duplicates.play.8', 2).code == 'no_copy' and #launched == 1)
    refused = 'launch.request'
    assert(click('duplicates.play.1', 9).error == 'No se pudo abrir esa copia')
end)

test('badges and details say where the copies are and which is shown', function()
    library[1].store = nil
    regroup_all()
    local badges = resolve('game.badges', 9).badges
    assert(#badges == 2 and badges[1].label == 'GOG' and badges[1].tone == 'accent' and badges[2].tone == 'body')
    local rows = resolve('details.game-relations', 9).rows
    assert(rows[1].label == 'Sin tienda' and rows[2].value == 'Instalada, es la que se muestra' and rows[3].value == 'Sin instalar')
    assert(not resolve('game.badges', 6) and not resolve('details.game-relations', 8))
end)

test('a new round replaces one that is half done', function()
    click('duplicates.recompute', 5, 1)
    local old = table.remove(queue)
    click('duplicates.recompute', 5, 2)
    assert(decode(job_run(encode(old))).superseded and run_queue().grouped == 1)
end)

test('a failure says so in plain words', function()
    for method, code in pairs({['games.query'] = 'library_unavailable', ['kv.set'] = 'not_saved', ['jobs.enqueue'] = 'not_queued'}) do
        refused = method
        local r = click('duplicates.recompute', 5)
        assert(not r.ok and r.code == code and r.error:find('^%u') and not r.error:find('_'))
    end
    refused = nil
    click('duplicates.recompute', 5)
    refused = 'duplicates.propose'
    assert(run_queue().code == 'not_saved' and click('duplicates.show.1', 5).code == 'not_saved' and not kv.choices)
end)

-- Plain Lua has io and no step limit, so it can run them all at once.
if io then
    for n in ipairs(tests) do run_test(n) end
end
