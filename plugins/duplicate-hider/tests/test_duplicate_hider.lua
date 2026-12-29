local groups, launched

local function letters(name)
    return (name:lower():gsub('™', ''):gsub('[%p%s]', ''))
end

local function title_of(id)
    for _, game in ipairs(shelf) do
        if game.id == id then
            return game.name
        end
    end
end

-- With one game the app gives its group and the games whose title has the same letters and digits.
local by_page = METHODS['games.query']
METHODS['games.query'] = function(p)
    assert(p.include_hidden and p.hide_secondary_duplicates == false)
    if not p.game_id then
        return by_page(p)
    end
    local primary, together = nil, {}
    for _, group in pairs(groups) do
        local ids, mine = {}, false
        for _, id in ipairs(group.member_game_ids) do
            ids[id], mine = true, mine or id == p.game_id
        end
        if mine then
            primary, together = group.primary_game_id, ids
        end
    end
    local rows = json_array()
    for _, game in ipairs(shelf) do
        if together[game.id] or letters(game.name) == letters(title_of(p.game_id)) then
            rows[#rows + 1] = game
        end
    end
    return { games = rows, has_more = false, primary_game_id = primary }
end

METHODS['duplicates.propose'] = function(p)
    for key, group in pairs(groups) do -- A game is in one group only, and a group of one goes.
        local left = {}
        for _, id in ipairs(group.member_game_ids) do
            local moved = false
            for _, member in ipairs(p.member_game_ids) do
                moved = moved or member == id
            end
            if not moved then
                left[#left + 1] = id
            end
        end
        group.member_game_ids = left
        if #left < 2 then
            groups[key] = nil
        end
    end
    groups[p.group_key] = #p.member_game_ids > 0 and p or nil
    return { ok = true, accepted = true }
end

METHODS['launch.request'] = function(p)
    launched[#launched + 1] = p
    return { ok = true, accepted = true }
end

local function shelve(rows, size)
    games(rows, size)
    groups, launched = {}, {}
end

-- A quest in three stores, and two games that are alone.
local function quests()
    shelve({{id = 2, name = 'QUEST   2', store = 'epic', is_installed = true}, {id = 5, name = 'Quest-2', store = 'gog', is_installed = true},
        {id = 6, name = 'Quest III', store = 'steam'}, {id = 8, name = '!!!'}, {id = 9, name = '  Quest™: 2! ', store = 'steam'}}, 2)
end

local function click(action, id)
    about(id)
    return press(action)
end

local function regroup_all()
    assert(click('duplicates.recompute', shelf[1].id).pending)
    return run_queue()
end

local function resolve(slot, id)
    about(id)
    local shown = view(slot)
    return shown and shown.payload
end

-- The copies that are together, as `2,5,9>5 1,3>3`: the last is the one on show.
local function together()
    local out = {}
    for _, group in pairs(groups) do
        out[#out + 1] = table.concat(group.member_game_ids, ',') .. '>' .. group.primary_game_id
    end
    table.sort(out)
    return table.concat(out, ' ')
end

local function offered(id)
    local out = {}
    for i, action in ipairs(resolve('game.context_actions', id).actions) do
        out[i] = action.id:gsub('duplicates%.', '')
    end
    return table.concat(out, ' ')
end

test('a group is put together from every page', function()
    quests()
    local last, jobs = regroup_all()
    assert(last.ok and kv.live.summary.grouped == 1 and kv.live.summary.games == 5 and jobs == 4)
    assert(together() == '2,5,9>5' and not kv.work and not kv.names)
end)

test('Roman numerals, trademarks and lone titles', function()
    shelve({{id = 1, name = 'Witcher® III: Wild Hunt'}, {id = 2, name = 'witcher 3 – wild hunt'}, {id = 3, name = 'I Am Alive'},
        {id = 4, name = '1 am alive'}, {id = 5, name = 'Victor'}, {id = 6, name = '5ictor'}, {id = 7, name = 'Mega Man X'}, {id = 8, name = 'Mega Man 10'}})
    assert(regroup_all().ok and together() == '1,2>1')
end)

test('installed, then store, playtime, favourite and id decide which one is shown', function()
    shelve({{id = 1, name = 'A', store = 'steam'}, {id = 2, name = 'A', is_installed = true}, {id = 3, name = 'B', store = 'xbox-cloud'},
        {id = 4, name = 'B', store = 'xbox'}, {id = 5, name = 'C', is_favorite = true}, {id = 6, name = 'C', effective_playtime_s = 2},
        {id = 7, name = 'D'}, {id = 8, name = 'D', is_favorite = true}, {id = 9, name = 'E'}, {id = 10, name = 'E'}})
    regroup_all()
    assert(together() == '1,2>2 3,4>4 5,6>6 7,8>8 9,10>9')
end)

-- He hides copies by hand: one of those in front would take the game out of the library.
test('a copy he hid never goes first and cannot be put first', function()
    quests()
    shelf[1].is_hidden, shelf[2].is_hidden = true, true
    regroup_all()
    assert(together() == '2,5,9>9')
    same(offered(9), 'play.2 play.5 split')
    fails(click('duplicates.show.2', 9), 'Esa copia la ocultaste tú, muéstrala antes de ponerla delante')
    assert(resolve('details.game-relations', 9).rows[1].value == 'Instalada, la ocultaste')
    shelf[5].is_hidden = true
    assert(regroup_all().ok and together() == '' and offered(9) == 'play.2 play.5')
end)

test('the buttons are in the manifest, name each copy and leave out what cannot be done', function()
    quests()
    assert(offered(9) == 'play.2 play.5 show.2 show.5 show.9 recompute')
    regroup_all()
    assert(offered(9) == 'play.2 play.5 show.2 show.9 split' and offered(2) == 'play.5 show.2 show.9 split')
    assert(offered(6) == 'recompute')
    same(resolve('game.context_actions', 2).actions[4], { id = 'duplicates.split', label = 'Mismo juego que las otras copias', on = true })
    assert(resolve('game.context_actions', 9).actions[1].label == 'Abrir la copia: Epic')
    shelf[3].name = 'Quest 2'
    assert(resolve('game.context_actions', 9).actions[5].label == 'Mostrar la copia: Steam (2)')
end)

test('his choice is shown and grouping again does not undo it', function()
    quests()
    regroup_all()
    assert(click('duplicates.show.9', 5).pending and together() == '2,5,9>9')
    run_queue()
    assert(regroup_all().ok and together() == '2,5,9>9')
    click('duplicates.show.2', 5)
    assert(json_encode(kv.choices) == '[2]')
end)

test('playing another copy asks the app for exactly that one', function()
    quests()
    assert(click('duplicates.play.2', 9).ok and launched[1].game_id == 2)
    fails(click('duplicates.play.9', 2), 'Esa copia no está instalada en este PC')
    fails(click('duplicates.play.8', 2), 'Esa copia ya no está entre las de este juego')
    refused['launch.request'] = 'failed'
    fails(click('duplicates.play.2', 9), 'No se pudo abrir esa copia')
    same(#launched, 1)
end)

test('badges and details say where the copies are and which is shown', function()
    quests()
    shelf[1].store = nil
    regroup_all()
    local badges = resolve('game.badges', 9).badges
    assert(#badges == 2 and badges[1].label == 'GOG' and badges[1].tone == 'accent' and badges[2].tone == 'body')
    local rows = resolve('details.game-relations', 9).rows
    assert(rows[1].label == 'Sin tienda' and rows[2].value == 'Instalada, es la que se muestra' and rows[3].value == 'Sin instalar')
    assert(not resolve('game.badges', 6) and not resolve('details.game-relations', 8))
end)

test('a failure says so in plain words', function()
    quests()
    for method, sentence in pairs({ ['games.query'] = 'no se ha podido leer tu biblioteca', ['duplicates.propose'] = 'No se pudo guardar qué copias van juntas' }) do
        refused = { [method] = 'failed' }
        fails(regroup_all(), sentence)
    end
    refused = { ['games.query'] = 'failed' }
    fails(click('duplicates.show.2', 9), 'No se pudo leer tu biblioteca')
    refused = {}
    fails(click('duplicates.other', 9), 'Duplicate Hider no conoce esa acción')
end)

test('a cut at any point ends in the same groups', function()
    quests()
    page_size = 3
    cut_everywhere('duplicates.recompute', function() return json_encode(kv.live.summary) end, function() shelf[5].name = 'Quest III' end,
        { made = true })
    same({ together(), kv.made }, { '2,5>5 6,9>6', 'quest 2#2|quest 3#6' })
end)

-- Games of the same name, `id:year:store` each, and what he had `said` before.
local said
local function named(list)
    shelve({})
    kv.said = said
    for id, year, store in list:gmatch('(%d+):(%d*):(%a+)') do
        shelf[#shelf + 1] = {id = tonumber(id), name = 'Void', store = store, release_date = year ~= '' and year .. '-05-01' or nil}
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
    assert(#actions == 2 and actions[1].label == 'Mismo juego: 2025 (Epic)' and actions[1].on == false)
    assert(actions[2].label == 'Mismo juego: sin año (EA)')
    assert(offered(3) == 'show.2 split same.1 same.4' and offered(4) == 'same.1 same.2')
    assert(#resolve('details.game-relations', 3).rows == 2 and not resolve('details.game-relations', 1))
    assert(click('duplicates.same.2', 1).pending and run_queue().ok)
    assert(together() == '1,2,3,4>1') -- The one without a year is no longer in doubt.
    assert(regroup_all().ok and together() == '1,2,3,4>1' and kv.made == 'void#1')
end)

test('a button is about the copy it named, also when the copies are others by then', function()
    named('1:2018:steam 2:2025:epic 3:2025:gog')
    assert(offered(3) == 'show.2 split same.1')
    click('duplicates.same.1', 3) -- The menu stays open, and now game 1 goes before them.
    click('duplicates.show.2', 3)
    assert(run_queue().ok and together() == '1,2,3>2')
    fails(click('duplicates.show.7', 2), 'Esa copia ya no está entre las de este juego')
end)

test('he says that one is not the same game, and that lasts until he says otherwise', function()
    quests()
    regroup_all()
    assert(click('duplicates.split', 5).pending and run_queue().ok and together() == '2,9>2')
    assert(regroup_all().ok and together() == '2,9>2')
    assert(offered(5) == 'same.2' and click('duplicates.same.2', 5).ok and run_queue().ok and together() == '2,5,9>5')
    -- Of a group of two nothing is left, not even its name.
    table.remove(shelf, 5)
    regroup_all()
    click('duplicates.split', 5)
    assert(run_queue().ok and together() == '' and kv.made == '')
end)

test('what he said goes before the years, and a no before a yes', function()
    named('1:2020:steam 2:2020:epic 3:2010:gog')
    assert(together() == '1,2>1' and click('duplicates.split', 1).ok and run_queue().ok)
    assert(offered(2):find('same.3', 1, true) and click('duplicates.same.3', 2).ok and run_queue().ok and together() == '2,3>3')
    said = kv.said
    assert(named('1:2020:steam 2:2020:epic 3:2020:gog') == '2,3>3')
    -- Copies he said nothing about go by their year with the sets he made, and his sets with each other.
    said = { same = '1:2|3:4', other = '' }
    assert(named('1:2020:steam 2:2010:epic 3:2010:gog 4:2005:ea 5:2006:xbox') == '1,2,3,4,5>1')
    -- 1 is 2 and 2 is 3, but 1 is not 3. The order of the copies changes nothing, and his words stay.
    said = { same = '1:2|2:3', other = '1:3' }
    for _, years in ipairs({{2001, 2010, 2020}, {2020, 2010, 2001}, {2010, 2010, 2010}, {'', '', ''}}) do
        assert(named('1:' .. years[1] .. ':steam 2:' .. years[2] .. ':epic 3:' .. years[3] .. ':gog') == '1,2>1' and json_encode(kv.said) == json_encode(said))
    end
end)

test('two spellings of one title can be put together again', function()
    shelve({{id = 1, name = 'Quest II', store = 'gog', release_date = '2004'}, {id = 2, name = 'Quest 2', release_date = '2015'},
        {id = 3, name = 'Solo III'}, {id = 4, name = 'Solo 3'}})
    regroup_all()
    assert(resolve('game.context_actions', 2).actions[1].label == 'Mismo juego: 2004 (GOG)')
    assert(resolve('game.context_actions', 1).actions[1].label == 'Mismo juego: 2015')
    assert(click('duplicates.same.2', 1).ok and run_queue().ok and together() == '1,2>1 3,4>3')
    assert(click('duplicates.split', 4).ok and run_queue().ok and together() == '1,2>1')
    assert(offered(4) == 'same.3' and click('duplicates.same.3', 4).ok and run_queue().ok and together() == '1,2>1 3,4>3')
end)

test('a round that read everything undoes the groups that are no longer there, and one that did not undoes none', function()
    quests()
    regroup_all()
    groups.other = {group_key = 'other', primary_game_id = 20, member_game_ids = {20, 21}} -- Not from this plugin.
    shelf[1].name, shelf[2].name, shelf[5].name = 'Alpha', 'Beta', 'Gamma'
    click('duplicates.recompute', 6)
    refused['games.query'] = 'failed'
    run_queue()
    assert(together() == '2,5,9>5 20,21>20')
    refused = {}
    assert(regroup_all().ok and together() == '20,21>20' and kv.made == '')
end)

test('a group the app would not undo is remembered and tried again', function()
    quests()
    regroup_all()
    shelf[1].name, shelf[2].name = 'Alpha', 'Beta'
    click('duplicates.recompute', 6)
    refused['duplicates.propose'] = 'failed'
    local r = run_queue()
    assert(r.error == 'Hay copias que no se pudieron separar, se intentará otra vez al agrupar' and kv.made == 'quest 2#2')
    refused = {}
    assert(regroup_all().ok and together() == '' and kv.made == '')
end)

test('singletons are never grouped or hidden, and negative/float playtime stays safe', function()
    shelve({
        {id = 1, name = 'Solo Alpha', store = 'steam', is_installed = true, effective_playtime_s = -50},
        {id = 2, name = 'Solo Beta', store = 'gog', is_hidden = false, effective_playtime_s = 12.7},
        {id = 3, name = 'Shared Title', store = 'epic', is_hidden = true, is_installed = true, effective_playtime_s = 9999},
        {id = 4, name = 'Shared Title', store = 'gog', is_hidden = false, is_installed = false, effective_playtime_s = 0},
    }, 2)
    assert(regroup_all().ok)
    assert(together() == '3,4>4')
    -- Removing copy 3 leaves copy 4 as a singleton: group dissolves cleanly.
    table.remove(shelf, 3)
    assert(regroup_all().ok and together() == '' and kv.made == '')
end)

finish_tests()
