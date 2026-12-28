-- Append to src/main.lua as a single sandbox chunk, then call run_test(1), run_test(2)... until nil, so that
-- each test has the steps of a call of its own. The app is a stand-in with the messages of plugin-v1.md.
local tests, passed, kv, queue, groups, launched, refused, calls, cut, library = {}, 0

local function title_of(id)
    for _, game in ipairs(library) do
        if game.id == id then return game.name end
    end
end

local function letters(name) return (name:lower():gsub('™', ''):gsub('[%p%s]', '')) end

function host_call(method, raw)
    local p = decode(raw)
    calls = calls + 1
    if method == refused or cut and calls >= cut then error('failed') end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    if method == 'games.query' then
        assert(p.include_hidden and p.hide_secondary_duplicates == false)
        local rows, more, primary, together = {}, false, nil, {}
        for _, group in pairs(groups) do
            local ids, mine = {}, false
            for _, id in ipairs(group.member_game_ids) do ids[id], mine = true, mine or id == p.game_id end
            if mine then primary, together = group.primary_game_id, ids end
        end
        for _, id in ipairs(p.game_ids or {}) do together[id] = true end
        for _, game in ipairs(library) do
            -- The app compares only letters and digits.
            local asked = together[game.id] or p.game_id and letters(game.name) == letters(title_of(p.game_id))
                or not p.game_id and not p.game_ids and game.id > p.after_id
            if asked and #rows == p.limit then more = true end
            if asked and #rows ~= p.limit then
                local row = {id = game.id}
                for _, field in ipairs(p.fields) do row[field] = game[field] end
                rows[#rows + 1] = encode(row)
            end
        end
        return '{"games":[' .. table.concat(rows, ',') .. '],"has_more":' .. tostring(more)
            .. (primary and ',"primary_game_id":' .. primary or '') .. '}'
    end
    assert(p.idempotency_key ~= '')
    if method == 'kv.set' then
        kv[p.key] = p.value and encode(p.value) or nil
    elseif method == 'duplicates.propose' then
        for key, group in pairs(groups) do -- A game is in one group only, and a group of one goes.
            local left = {}
            for _, id in ipairs(group.member_game_ids) do
                local moved = false
                for _, member in ipairs(p.member_game_ids) do moved = moved or member == id end
                if not moved then left[#left + 1] = id end
            end
            group.member_game_ids = left
            if #left < 2 then groups[key] = nil end
        end
        groups[p.group_key] = #p.member_game_ids > 0 and p or nil
    elseif method == 'launch.request' then
        launched[#launched + 1] = p
    else
        assert(method == 'jobs.enqueue', method)
        for _, job in ipairs(queue) do
            if job.key == p.idempotency_key then return '{"ok":true,"accepted":true}' end
        end
        queue[#queue + 1] = {key = p.idempotency_key, kind = p.kind, payload = p.payload}
    end
    return '{"ok":true,"accepted":true}'
end

-- Every job has its own number, as in the app.
local last_job = 100
local function click(action, id, job)
    last_job = last_job + 1
    job = job or last_job
    return decode(action_invoke(encode({action_id = action, job_id = job, request_id = 'job-' .. job, game_id = id, game = {id = id}})))
end
local function summary() return decode(kv.live).summary end
-- The copies that are together, as `2,5,9>5 1,3>3`: the last is the one on show.
local function together()
    local out = {}
    for _, group in pairs(groups) do out[#out + 1] = table.concat(group.member_game_ids, ',') .. '>' .. group.primary_game_id end
    table.sort(out)
    return table.concat(out, ' ')
end
local function run_queue()
    local last, jobs = nil, 1
    while queue[1] do last, jobs = decode(job_run(encode(table.remove(queue, 1)))), jobs + 1 end
    return last, jobs
end
local function regroup_all(job)
    local first = click('duplicates.recompute', 5, job)
    assert(first.pending, first.code)
    local last, jobs = run_queue()
    return last, jobs - 1
end
local function press(job) return click('duplicates.recompute', 5, job) end
local function resolve(slot, id)
    local reply = decode(ui_resolve(encode({slot = slot, game_id = id, game = {id = id}})))
    return reply ~= null and reply.payload or nil
end
local function offered(id)
    local out = {}
    for i, action in ipairs(resolve('game.context_actions', id).actions) do out[i] = action.id:gsub('duplicates%.', '') end
    return table.concat(out, ' ')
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
    kv, queue, groups, launched, refused, PAGE = {}, {}, {}, {}, nil, 2
    library = {{id = 2, name = 'QUEST   2', store = 'epic', is_installed = true}, {id = 5, name = 'Quest-2', store = 'gog', is_installed = true},
        {id = 6, name = 'Quest III', store = 'steam'}, {id = 8, name = '!!!'}, {id = 9, name = '  Quest™: 2! ', store = 'steam'}}
    tests[n][2]()
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

test('a group is put together from every page', function()
    local last, jobs = regroup_all()
    assert(last.ok and summary().grouped == 1 and summary().games == 5 and jobs == 4)
    assert(together() == '2,5,9>5' and not kv.work and not kv.names)
end)

test('Roman numerals, trademarks and lone titles', function()
    PAGE = 100
    library = {{id = 1, name = 'Witcher® III: Wild Hunt'}, {id = 2, name = 'witcher 3 – wild hunt'}, {id = 3, name = 'I Am Alive'},
        {id = 4, name = '1 am alive'}, {id = 5, name = 'Victor'}, {id = 6, name = '5ictor'}, {id = 7, name = 'Mega Man X'}, {id = 8, name = 'Mega Man 10'}}
    assert(regroup_all().ok and together() == '1,2>1')
end)

test('installed, then store, playtime, favourite and id decide which one is shown', function()
    PAGE = 100
    library = {{id = 1, name = 'A', store = 'steam'}, {id = 2, name = 'A', is_installed = true}, {id = 3, name = 'B', store = 'xbox-cloud'},
        {id = 4, name = 'B', store = 'xbox'}, {id = 5, name = 'C', is_favorite = true}, {id = 6, name = 'C', effective_playtime_s = 2},
        {id = 7, name = 'D'}, {id = 8, name = 'D', is_favorite = true}, {id = 9, name = 'E'}, {id = 10, name = 'E'}}
    regroup_all()
    assert(together() == '1,2>2 3,4>4 5,6>6 7,8>8 9,10>9')
end)

-- He hides copies by hand: one of those in front would take the game out of the library.
test('a copy he hid never goes first and cannot be put first', function()
    library[1].is_hidden, library[2].is_hidden = true, true
    regroup_all()
    assert(together() == '2,5,9>9')
    assert(offered(9) == 'play.1 play.2 split' and click('duplicates.show.1', 9).code == 'hidden_copy')
    assert(resolve('details.game-relations', 9).rows[1].value == 'Instalada, la ocultaste')
    library[5].is_hidden = true
    assert(regroup_all().ok and together() == '' and offered(9) == 'play.1 play.2')
end)

test('the buttons are in the manifest, name each copy and leave out what cannot be done', function()
    assert(offered(9) == 'play.1 play.2 show.1 show.2 show.3 recompute')
    regroup_all()
    assert(offered(9) == 'play.1 play.2 show.1 show.3 split' and offered(2) == 'play.2 show.1 show.3 split')
    assert(offered(6) == 'recompute')
    assert(resolve('game.context_actions', 9).actions[1].label == 'Jugar la copia: Epic')
    library[3].name = 'Quest 2'
    assert(resolve('game.context_actions', 9).actions[5].label == 'Mostrar en la biblioteca la copia: Steam (2)')
end)

test('his choice is shown and grouping again does not undo it', function()
    regroup_all()
    assert(click('duplicates.show.3', 5).pending and together() == '2,5,9>9')
    run_queue()
    assert(regroup_all(2).ok and together() == '2,5,9>9')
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
    press(1)
    job_run(encode(table.remove(queue)))
    local old = table.remove(queue)
    press(2)
    job_run(encode(table.remove(queue, 1)))
    assert(decode(job_run(encode(old))).superseded and run_queue().ok and summary().grouped == 1)
end)

test('a failure says so in plain words', function()
    for method, code in pairs({['games.query'] = 'library_unavailable', ['kv.set'] = 'not_saved', ['jobs.enqueue'] = 'not_queued'}) do
        refused = method
        queue = {}
        local r = press(1)
        if r.ok then r = run_queue() end
        assert(not r.ok and r.code == code and r.error:find('^%u') and not r.error:find('_'))
    end
    refused, queue = nil, {}
    press(1)
    refused = 'duplicates.propose'
    assert(run_queue().code == 'not_saved')
end)

for part = 1, 8 do
    test('a cut at any point ends in the same groups, part ' .. part, function()
        PAGE = 3
        cut_everywhere(part, function() return encode(summary()) end, function() library[5].name = 'Quest III' end,
            {made = true})
        assert(together() == '2,5>5 6,9>6' and kv.made == '"quest 2#2|quest 3#6"')
    end)
end

test('a late retry of a finished run leaves the newer one alone', late_retry)

test('a cancelled round leaves what he sees, and the next one cleans up after it', function()
    cancel_half_way(together, 2)
end)

test('what cannot be read is a failure and not a newer round', function()
    press(1)
    refused = 'kv.get'
    local r = decode(job_run(encode(queue[1])))
    assert(not r.ok and r.code == 'not_read' and not r.superseded and r.error:find('^%u'))
end)

-- Games of the same name, `id:year:store` each.
local function named(list)
    library, PAGE = {}, 100
    for id, year, store in list:gmatch('(%d+):(%d*):(%a+)') do
        library[#library + 1] = {id = tonumber(id), name = 'Void', store = store, release_date = year ~= '' and year .. '-05-01' or nil}
    end
    regroup_all()
    return together()
end

test('the years say which copies are the same game by themselves', function()
    assert(named('1:2009:steam 2:2010:gog') == '1,2>1' and named('1:2009:steam 2:2011:gog') == '')
    assert(named('1:2009:steam 2:9998:gog 3::epic') == '1,2,3>1')
    assert(named('1:2009:steam 2:2025:epic 3:2009:gog') == '1,3>1')
    assert(named('1:2009:steam 2:2010:epic 3:2011:gog') == '1,2>1')
    -- With two games of that name, a copy without a year could be either.
    assert(named('1:2009:steam 2:2025:epic 3::gog 4:2009:ea') == '1,4>1')
end)

test('he says that two are the same game, and that lasts', function()
    named('1:2018:steam 2:2025:epic 3:2025:gog 4::ea')
    local actions = resolve('game.context_actions', 1).actions
    assert(#actions == 2 and actions[1].label == 'Es el mismo juego que el de 2025 (Epic)')
    assert(actions[2].label == 'Es el mismo juego que la copia sin año (EA)')
    assert(offered(3) == 'show.1 split same.1 same.4' and offered(4) == 'same.1 same.2')
    assert(#resolve('details.game-relations', 3).rows == 2 and not resolve('details.game-relations', 1))
    assert(click('duplicates.same.2', 1).pending and run_queue().ok)
    assert(together() == '1,2,3,4>1') -- The one without a year is no longer in doubt.
    assert(regroup_all(5).ok and together() == '1,2,3,4>1' and kv.made == '"void#1"')
end)

test('he says that one is not the same game, and that lasts until he says otherwise', function()
    regroup_all()
    assert(click('duplicates.split', 5).pending and run_queue().ok and together() == '2,9>2')
    assert(regroup_all(3).ok and together() == '2,9>2')
    assert(offered(5) == 'same.1' and click('duplicates.same.1', 5).ok and run_queue().ok and together() == '2,5,9>5')
    -- Of a group of two nothing is left, not even its name.
    table.remove(library, 5)
    regroup_all(4)
    click('duplicates.split', 5)
    assert(run_queue().ok and together() == '' and kv.made == '""')
end)

test('what he said goes before the years, and a no before a yes', function()
    named('1:2020:steam 2:2020:epic 3:2010:gog')
    assert(together() == '1,2>1' and click('duplicates.split', 1).ok and run_queue().ok)
    assert(offered(2):find('same.3', 1, true) and click('duplicates.same.3', 2).ok and run_queue().ok and together() == '2,3>3')
    assert(named('1:2020:steam 2:2020:epic 3:2020:gog') == '2,3>3')
    -- Copies he said nothing about go by their year with the sets he made, and his sets with each other.
    kv.said = '{"same":"1:2|3:4","other":""}'
    assert(named('1:2020:steam 2:2010:epic 3:2010:gog 4:2005:ea 5:2006:xbox') == '1,2,3,4,5>1')
    -- 1 is 2 and 2 is 3, but 1 is not 3. The order of the copies changes nothing, and his words stay.
    kv.said = '{"same":"1:2|2:3","other":"1:3"}'
    local said = kv.said
    for _, order in ipairs({{1, 2, 3}, {3, 2, 1}, {2, 3, 1}}) do
        local copies = {}
        for i, id in ipairs(order) do copies[i] = {id = id, year = 2020} end
        local sets = split(copies, read_said())
        assert(#sets == 2 and #sets[1] == 2 and sets[1][2].id == 2 and sets[2][1].id == 3)
    end
    for _, years in ipairs({{2001, 2010, 2020}, {2020, 2010, 2001}, {2010, 2010, 2010}, {'', '', ''}}) do
        assert(named('1:' .. years[1] .. ':steam 2:' .. years[2] .. ':epic 3:' .. years[3] .. ':gog') == '1,2>1' and kv.said == said)
    end
end)

test('two spellings of one title can be put together again', function()
    library = {{id = 1, name = 'Quest II', store = 'gog', release_date = '2004'}, {id = 2, name = 'Quest 2', release_date = '2015'},
        {id = 3, name = 'Solo III'}, {id = 4, name = 'Solo 3'}}
    regroup_all()
    assert(resolve('game.context_actions', 2).actions[1].label == 'Es el mismo juego que el de 2004 (GOG)')
    assert(resolve('game.context_actions', 1).actions[1].label == 'Es el mismo juego que el de 2015')
    assert(click('duplicates.same.2', 1).ok and run_queue().ok and together() == '1,2>1 3,4>3')
    assert(click('duplicates.split', 4).ok and run_queue().ok and together() == '1,2>1')
    assert(offered(4) == 'same.1' and click('duplicates.same.1', 4).ok and run_queue().ok and together() == '1,2>1 3,4>3')
end)

test('a round that read everything undoes the groups that are no longer there, and one that did not undoes none', function()
    regroup_all()
    groups.other = {group_key = 'other', primary_game_id = 20, member_game_ids = {20, 21}} -- Not from this plugin.
    library[1].name, library[2].name, library[5].name = 'Alpha', 'Beta', 'Gamma'
    press(2)
    refused = 'games.query'
    run_queue()
    assert(together() == '2,5,9>5 20,21>20')
    refused = nil
    assert(regroup_all(3).ok and together() == '20,21>20' and kv.made == '""')
end)

test('a group the app would not undo is remembered and tried again', function()
    regroup_all()
    library[1].name, library[2].name = 'Alpha', 'Beta'
    press(2)
    refused = 'duplicates.propose'
    local r = run_queue()
    assert(r.code == 'not_apart' and r.error:find('^%u') and kv.made == '"quest 2#2"')
    refused = nil
    assert(regroup_all(3).ok and together() == '' and kv.made == '""')
end)

-- Plain Lua has io and no step limit, so it can run them all at once.
if io then
    for n in ipairs(tests) do run_test(n) end
end
