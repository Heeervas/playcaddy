caddy.service('Duplicate Hider')

local KIND = 'Agrupar las copias de toda la biblioteca'

-- What outlives a run: `choices`, the copies he put first; `said`, which games he said are the same or not; and
-- `made`, the groups of this plugin.
local function load(key)
    local value, why = caddy.load(key)
    if why then caddy.stop('No se pudo leer qué copias van juntas', why) end
    return value
end

local function save(key, value)
    local saved, why = caddy.write('kv.set', {key = key, value = value})
    if not saved then caddy.stop('No se pudo guardar qué copias van juntas', why) end
end

local romans = {i = '1', ii = '2', iii = '3', iv = '4', v = '5', vi = '6', vii = '7',
    viii = '8', ix = '9', xi = '11', xii = '12', xiii = '13', xiv = '14', xv = '15', xvi = '16'}

local function normalize(title)
    if type(title) ~= 'string' or #title > 256 then return '' end
    local name = title:lower()
    if name:find('[\128-\255]') then
        name = name:gsub('™', ''):gsub('®', ''):gsub('’', ''):gsub('–', ' '):gsub('—', ' ')
    end
    name = name:gsub("'", ''):gsub('[%p%s]+', ' ')
    local words = {}
    for word in name:gmatch('%S+') do
        -- Keep a leading I ("I Am Alive") or standalone X as a word.
        words[#words + 1] = (#words > 0 and romans[word]) or word
    end
    return table.concat(words, ' ')
end

-- From the store he would rather play on to the last one.
local stores = {'steam', 'gog', 'epic', 'ea', 'ubisoft', 'battlenet', 'xbox', 'playstation', 'xbox-cloud', 'amazon', 'oculus', 'other'}
local labels = {steam = 'Steam', gog = 'GOG', epic = 'Epic', ea = 'EA', ubisoft = 'Ubisoft', battlenet = 'Battle.net',
    xbox = 'Xbox', playstation = 'PlayStation', ['xbox-cloud'] = 'Xbox Cloud', amazon = 'Amazon', oculus = 'Oculus', other = 'Sin tienda'}
local ranks = {}
for rank, store in ipairs(stores) do ranks[store] = rank end

-- The year of a release, or nothing: his library has placeholders such as 9998.
local function year_of(game)
    local year = tonumber(tostring(game.release_date):match('^%d%d%d%d'))
    if year and year >= 1950 and year <= 2100 then return year end
end

local FIELDS = {'name', 'store', 'release_date', 'is_installed', 'is_hidden', 'is_favorite', 'effective_playtime_s'}
local function copy(game)
    local secs = math.max(0, math.floor(tonumber(game.effective_playtime_s) or 0))
    return {id = game.id, rank = ranks[game.store] or ranks.other, installed = game.is_installed == true,
        hidden = game.is_hidden == true, favorite = game.is_favorite == true, seconds = secs, year = year_of(game)}
end

-- A copy he hid himself never goes first: the game would disappear from the library.
local function preferred(a, b)
    if a.hidden ~= b.hidden then return b.hidden end
    if (a.chosen or false) ~= (b.chosen or false) then return a.chosen or false end
    if a.installed ~= b.installed then return a.installed end
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.seconds ~= b.seconds then return a.seconds > b.seconds end
    if a.favorite ~= b.favorite then return a.favorite end
    return a.id < b.id
end

-- What he said about two games, as `|3:7|12:40|` for the same and for not the same.
local function pair(a, b) return a < b and a .. ':' .. b or b .. ':' .. a end

local function read_said()
    local value = load('said')
    local answers = {same = {}, other = {}}
    for kind, found in pairs(answers) do
        for two in (value and value[kind] or ''):gmatch('%d+:%d+') do found[two] = true end
    end
    return answers
end

local function said_text(answers)
    local out = {}
    for kind, found in pairs(answers) do
        local all = {}
        for two in pairs(found) do all[#all + 1] = two end
        table.sort(all)
        out[kind] = table.concat(all, '|')
    end
    return out
end

local function by_id(a, b) return a.id < b.id end

-- The copies with one title in sets of the same game. What he said goes first, and a no before a yes. Then sets go
-- together by themselves when they have copies of equal years or one apart, or when the year of one is not known and
-- there is no doubt about which game it is. Everything goes by id, so the order of `members` changes nothing.
local function split(members, answers)
    local sets = {}
    for i, member in ipairs(members) do sets[i] = {member, windows = {}} end
    table.sort(sets, function(a, b) return a[1].id < b[1].id end)

    local function allowed(set, other)
        for _, a in ipairs(set) do
            for _, b in ipairs(other) do
                if answers.other[pair(a.id, b.id)] then return false end
            end
        end
        return true
    end
    local function join_all(reason)
        local i = 1
        while i < #sets do
            local joined = false
            for j = i + 1, #sets do
                if reason(sets[i], sets[j]) and allowed(sets[i], sets[j]) then
                    local other = table.remove(sets, j)
                    for _, member in ipairs(other) do sets[i][#sets[i] + 1] = member end
                    for window in pairs(other.windows) do sets[i].windows[window] = true end
                    joined = true
                    break
                end
            end
            -- A set that has grown may now go with one it had nothing to do with.
            i = joined and 1 or i + 1
        end
    end
    local function same(set, other)
        for _, a in ipairs(set) do
            for _, b in ipairs(other) do
                if answers.same[pair(a.id, b.id)] then return true end
            end
        end
        return false
    end
    local function near(set, other)
        for window in pairs(set.windows) do
            if other.windows[window] then return true end
        end
        return false
    end

    -- A window is a year and the next one, from the first year there is: 2009 and 2010 go together, 2011 does not.
    local by_year, first = {}, nil
    for _, set in ipairs(sets) do
        if set[1].year then by_year[#by_year + 1] = set end
    end
    table.sort(by_year, function(a, b) return a[1].year < b[1].year end)
    for _, set in ipairs(by_year) do
        if not first or set[1].year - first > 1 then first = set[1].year end
        set.windows[first] = true
    end
    join_all(same)
    join_all(near)
    local dated = 0
    for _, set in ipairs(sets) do dated = dated + (next(set.windows) and 1 or 0) end
    for _, set in ipairs(sets) do
        if dated <= 1 or not next(set.windows) then set.windows.unknown = true end
    end
    join_all(near)
    for _, set in ipairs(sets) do table.sort(set, by_id) end
    table.sort(sets, function(a, b) return a[1].id < b[1].id end)
    return sets
end

local MOST = 256 -- copies of one game that the app accepts

-- The groups that the copies of one title make, added to `wanted`. One that he has hidden whole has nothing to show,
-- and the app does not keep it. A title has no '#'.
local function add_groups(wanted, title, sets, chosen)
    for _, set in ipairs(sets) do
        if #set > 1 and #set <= MOST then
            local first, ids = nil, caddy.list()
            for i, member in ipairs(set) do
                member.chosen, ids[i] = chosen[member.id], member.id
                if not first or preferred(member, first) then first = member end
            end
            if not first.hidden then
                wanted[#wanted + 1] = {group_key = title .. '#' .. set[1].id, primary_game_id = first.id, member_game_ids = ids}
            end
        end
    end
end

local function propose(group)
    local done, why = caddy.write('duplicates.propose', group)
    -- A game he has removed since, or a group that the app has already undone: nothing is left to do.
    return done or why == 'not_found', why
end

-- Makes `wanted` be all the groups of this plugin. `made` has every group there may be before the app is asked for
-- it, and loses it only once it is gone.
local function commit(wanted)
    local now, all, kept, old = {}, {}, {}, {}
    for i, group in ipairs(wanted) do now[group.group_key], all[i], kept[i] = true, group.group_key, group.group_key end
    for name in tostring(load('made') or ''):gmatch('[^|]+') do
        if not now[name] then all[#all + 1], old[#old + 1] = name, name end
    end
    save('made', table.concat(all, '|'))
    for _, group in ipairs(wanted) do
        local done, why = propose(group)
        if not done then caddy.stop('No se pudo guardar qué copias van juntas', why) end
    end
    for _, name in ipairs(old) do
        if not propose({group_key = name, primary_game_id = 0, member_game_ids = caddy.list()}) then kept[#kept + 1] = name end
    end
    save('made', table.concat(kept, '|'))
    if #kept > #wanted then caddy.stop('Hay copias que no se pudieron separar, se intentará otra vez al agrupar') end
end

local function read_choices()
    local value, chosen = load('choices'), {}
    for _, id in ipairs(caddy.is_list(value) and value or {}) do chosen[id] = true end
    return chosen
end

-- The whole library is read a page for each job, and the last job groups it. Normalized titles have no ASCII
-- punctuation, so the pages are plain text, much cheaper to read back than JSON.
local function pack(games)
    local out = {}
    for _, game in ipairs(games) do
        local key = normalize(game.name)
        if key ~= '' then
            local item = copy(game)
            local marks = (item.installed and 'i' or '') .. (item.hidden and 'h' or '') .. (item.favorite and 'f' or '')
            out[#out + 1] = key .. '|' .. marks .. '|' .. item.id .. ',' .. item.rank .. ',' .. item.seconds .. ',' .. (item.year or 0)
        end
    end
    return table.concat(out, '/')
end

local function add_page(titles, text)
    for key, marks, id, rank, seconds, year in text:gmatch('([^|/]+)|(%a*)|(%d+),(%d+),(%d+),(%d+)') do
        local members = titles[key]
        if not members then
            members = {}
            titles[key] = members
            titles[#titles + 1] = key
        end
        members[#members + 1] = {id = tonumber(id), rank = tonumber(rank), seconds = tonumber(seconds),
            installed = marks:find('i', 1, true) ~= nil, hidden = marks:find('h', 1, true) ~= nil,
            favorite = marks:find('f', 1, true) ~= nil, year = year ~= '0' and tonumber(year) or nil}
    end
end

local function group_all(work)
    local titles, wanted = {}, {}
    for n = 1, work.pages do add_page(titles, caddy.chain.get('page:' .. n)) end
    local answers, chosen = read_said(), read_choices()
    -- `apart` has the copies of each title that is more than one game, for `look`.
    local apart = {}
    for _, title in ipairs(titles) do
        local sets = #titles[title] > 1 and split(titles[title], answers) or {}
        add_groups(wanted, title, sets, chosen)
        if #sets > 1 then
            local ids = {}
            for i, member in ipairs(titles[title]) do ids[i] = member.id end
            apart[#apart + 1] = table.concat(ids, ',')
        end
    end
    caddy.chain.put({apart = table.concat(apart, '|')}, true)
    commit(wanted)
    return caddy.chain.publish({games = work.games, grouped = #wanted, at = work.at})
end

local function step(work)
    if work.read then return group_all(work) end
    local games, after = caddy.page({after_id = work.after, limit = 1000, fields = FIELDS, include_hidden = true,
        hide_secondary_duplicates = false})
    work.after, work.games, work.pages, work.read = after, work.games + #games, work.pages + 1, not after
    caddy.chain.put({['page:' .. work.pages] = pack(games)})
    return caddy.chain.next(work)
end

local function regroup(request)
    return caddy.chain.start(KIND, {after = 0, games = 0, pages = 0, at = request.generated_at or ''})
end

function library_sync(raw) return caddy.answer(raw, regroup) end
function job_run(raw)
    return caddy.answer(raw, function(request) return caddy.chain.run(request, step) end)
end

-- The app finds the copies of a game by its group and by the letters of its title, for which Quest II is not Quest 2.
-- The last round knows the rest of those that are not grouped.
local function add_apart(id, games)
    local _, get = caddy.chain.live()
    local ids, known = {}, {}
    for _, game in ipairs(games) do known[game.id] = true end
    for copies in tostring(get and get('apart') or ''):gmatch('[^|]+') do
        if (',' .. copies .. ','):find(',' .. id .. ',', 1, true) then
            for other in copies:gmatch('%d+') do
                if not known[tonumber(other)] then ids[#ids + 1] = tonumber(other) end
            end
        end
    end
    local found = caddy.games(ids, {include_hidden = true, hide_secondary_duplicates = false, fields = FIELDS})
    for _, game in pairs(found) do games[#games + 1] = game end
end

local NO_COPY = 'Esa copia ya no está entre las de este juego'

-- The game with this id as it is now: `title`; `all`, the games with that title by id; `sets`, those that are the
-- same game; `mine`, the set it is in; and `shown`, which of that set the library shows, if they are grouped.
local function look(id)
    local reply, why = caddy.call('games.query', {game_id = id, include_duplicates = true, include_hidden = true,
        hide_secondary_duplicates = false, fields = FIELDS})
    if not reply or not caddy.is_list(reply.games) then caddy.stop('No se pudo leer tu biblioteca', why) end
    add_apart(id, reply.games)
    local answers = read_said()
    local it = {id = id, all = {}, answers = answers}
    for _, game in ipairs(reply.games) do
        if game.id == id then it.title = normalize(game.name) end
    end
    if not it.title or it.title == '' then caddy.stop(NO_COPY) end
    for _, game in ipairs(reply.games) do
        if normalize(game.name) == it.title then it.all[#it.all + 1] = copy(game) end
    end
    table.sort(it.all, by_id)
    it.sets = split(it.all, answers)
    for _, set in ipairs(it.sets) do
        for _, item in ipairs(set) do
            if item.id == id then it.mine = set end
        end
    end
    local seen = {}
    for _, item in ipairs(it.mine) do
        local store = labels[stores[item.rank]]
        seen[store] = (seen[store] or 0) + 1
        item.label = seen[store] > 1 and store .. ' (' .. seen[store] .. ')' or store
        if item.id == reply.primary_game_id and #it.mine > 1 then it.shown = item.id end
    end
    return it
end

-- The copy with this id among some of them, as they are now.
local function copy_of(copies, id)
    for _, item in ipairs(copies) do
        if item.id == id then return item end
    end
    caddy.stop(NO_COPY)
end

local function show(request, id)
    local it = look(request.game_id)
    local target = copy_of(#it.mine > 1 and it.mine or {}, id)
    if target.hidden then caddy.stop('Esa copia la ocultaste tú, muéstrala antes de ponerla delante') end
    -- His choice is kept, so that grouping everything again does not undo it.
    local chosen, choices = read_choices(), caddy.list()
    for _, item in ipairs(it.mine) do chosen[item.id] = nil end
    chosen[target.id] = true
    for id in pairs(chosen) do choices[#choices + 1] = id end
    table.sort(choices)
    save('choices', choices)
    if it.shown then -- At once. Grouping again after that makes sure, also when a round is at work.
        local groups = {}
        add_groups(groups, it.title, {it.mine}, chosen)
        propose(groups[1])
    end
    return regroup(request)
end

-- Remembers whether each game of one list is the same as each of the other. His last word on two games wins.
local function remember(request, it, some, others, same)
    local yes, no = it.answers.same, it.answers.other
    if not same then yes, no = no, yes end
    for _, a in ipairs(some) do
        for _, b in ipairs(others) do
            if a.id ~= b.id then yes[pair(a.id, b.id)], no[pair(a.id, b.id)] = true, nil end
        end
    end
    save('said', said_text(it.answers))
    return regroup(request)
end

local function same_game(request, id)
    local it = look(request.game_id)
    local target = copy_of(it.all, id)
    for _, set in ipairs(it.sets) do
        for _, item in ipairs(set) do
            if item == target then return remember(request, it, it.mine, set, true) end
        end
    end
end

local function other_game(request)
    local it = look(request.game_id)
    return remember(request, it, {{id = request.game_id}}, it.mine, false)
end

local function play(request, id)
    local it = look(request.game_id)
    local target = copy_of(#it.mine > 1 and it.mine or {}, id)
    if not target.installed then caddy.stop('Esa copia no está instalada en este PC') end
    local opened, why = caddy.write('launch.request', {game_id = target.id})
    if not opened then caddy.stop('No se pudo abrir esa copia', why) end
    return {ok = true, game_id = target.id}
end

local ACTIONS = {['duplicates.recompute'] = regroup, ['duplicates.split'] = other_game, ['duplicates.show'] = show,
    ['duplicates.same'] = same_game, ['duplicates.play'] = play}

function action_invoke(raw)
    return caddy.answer(raw, function(request)
        local action, id = tostring(request.action_id):match('^(duplicates%.%a+)%.?(%d*)$')
        if not ACTIONS[action] then caddy.stop('Duplicate Hider no conoce esa acción') end
        return ACTIONS[action](request, tonumber(id))
    end)
end

-- Each button carries the id of its copy: the copies may have changed since they were shown.
local PLACES = 8
local function buttons(it)
    local out, members, seen = {}, it.mine, false
    for _, item in ipairs(members) do seen = seen or not item.hidden end
    for place = 1, #members > 1 and math.min(PLACES, #members) or 0 do
        local item = members[place]
        if item.installed and item.id ~= it.id then
            out[#out + 1] = {id = 'duplicates.play.' .. item.id, label = 'Abrir la copia: ' .. item.label}
        end
    end
    for place = 1, #members > 1 and math.min(PLACES, #members) or 0 do
        local item = members[place]
        if not item.hidden and item.id ~= it.shown then
            out[#out + 1] = {id = 'duplicates.show.' .. item.id, label = 'Mostrar la copia: ' .. item.label}
        end
    end
    if it.shown then
        out[#out + 1] = {id = 'duplicates.split', label = #members > 2 and 'Mismo juego que las otras copias' or 'Mismo juego que la otra copia', on = true}
    end
    -- One for each of the other games with this title, named by its first copy.
    for place = 1, math.min(PLACES, #it.all) do
        local item = it.all[place]
        for _, set in ipairs(it.sets) do
            if set ~= it.mine and set[1] == item then
                local store = item.rank ~= ranks.other and ' (' .. labels[stores[item.rank]] .. ')' or ''
                out[#out + 1] = {id = 'duplicates.same.' .. item.id, label = 'Mismo juego: '
                    .. (item.year or 'sin año') .. store, on = false}
            end
        end
    end
    if not it.shown and #it.sets == 1 and seen then
        out[#out + 1] = {id = 'duplicates.recompute', label = 'Agrupar todas las copias'}
    end
    return out
end

-- Each store once, the one of the copy on show in colour. Having no store is not worth a badge.
local function store_badges(members, shown)
    local out, by_rank = {}, {}
    for _, item in ipairs(members) do
        if item.rank ~= ranks.other and not by_rank[item.rank] then
            by_rank[item.rank] = {label = labels[stores[item.rank]], tone = 'body'}
            out[#out + 1] = by_rank[item.rank]
        end
        if item.id == shown and by_rank[item.rank] then by_rank[item.rank].tone = 'accent' end
    end
    return out
end

local function status(item, shown)
    local out = {item.installed and 'Instalada' or 'Sin instalar'}
    if item.hidden then out[2] = 'la ocultaste' end
    if item.id == shown then out[#out + 1] = 'es la que se muestra' end
    return table.concat(out, ', ')
end

-- What there is to show, or nothing. Only a game with copies has more than buttons.
local function shown_as(component, field, items)
    if #items > 0 then return component, {[field] = items} end
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game) return shown_as('actions', 'actions', buttons(look(game.id))) end,
        ['game.badges'] = function(game)
            local it = look(game.id)
            return shown_as('badges', 'badges', #it.mine > 1 and store_badges(it.mine, it.shown) or {})
        end,
        ['details.game-relations'] = function(game)
            local it, rows = look(game.id), {}
            for i, item in ipairs(#it.mine > 1 and it.mine or {}) do rows[i] = {label = item.label, value = status(item, it.shown)} end
            return shown_as('metadata-rows', 'rows', rows)
        end,
    })
end
