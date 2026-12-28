-- His ordered lists of games: the ones that came from Playnite's Listicles and the ones he names in the settings.
caddy.service('Listicles')

local SHOWN = 10 -- games of each list in the settings
local NAMED = 20 -- new lists, because each one is a button in the menu of every game

local settings = {}
function initialize(raw)
    settings = (caddy.decode(raw) or {}).settings or {}
end

local function key(name)
    return caddy.unaccent(name):lower()
end

local function is_named(list, lists)
    for i, other in ipairs(lists) do
        if key(other.name) == key(list.name) then
            return i
        end
    end
end

-- The lists as they came from Playnite: { name, ids } in his order.
local function migrated()
    local lists, places = {}, {}
    local games = caddy.page({ in_lists = true, include_hidden = true, fields = { 'lists' } })
    for _, game in ipairs(games) do
        for _, entry in ipairs(game.lists) do
            local at = is_named(entry, lists)
            if not at then
                at = #lists + 1
                lists[at], places[at] = { name = entry.name }, {}
            end
            table.insert(places[at], { id = game.id, place = entry.place })
        end
    end
    for i, list in ipairs(lists) do
        table.sort(places[i], function(a, b)
            return a.place < b.place
        end)
        list.ids = caddy.list()
        for n, entry in ipairs(places[i]) do
            list.ids[n] = entry.id
        end
    end
    table.sort(lists, function(a, b)
        return a.name < b.name
    end)
    return lists
end

-- All his lists, and those that this plugin keeps because he has changed them: they take the place of Playnite's.
local function all_lists()
    local kept, reason = caddy.load('lists')
    if reason then
        caddy.stop(caddy.explain(reason, 'no se han podido leer tus listas; prueba otra vez'), reason)
    end
    kept = kept or caddy.list()
    local lists = migrated()
    for _, list in ipairs(kept) do
        lists[is_named(list, lists) or #lists + 1] = list
    end
    local named = 0
    for name in (settings.names or ''):gmatch('[^,;]+') do
        name = name:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
        if name ~= '' and named < NAMED and not is_named({ name = name }, lists) then
            lists[#lists + 1], named = { name = name, ids = caddy.list() }, named + 1
        end
    end
    return lists, kept
end

local function place_of(game, list)
    for place, id in ipairs(list.ids) do
        if id == game.id then
            return place
        end
    end
end

-- Each takes the numbers of a list, the game and its place in it, and says what it did.
local CHANGES = {
    add = function(ids, game, place)
        if not place then
            ids[#ids + 1] = game.id
        end
        return 'está en'
    end,
    remove = function(ids, _, place)
        if place then
            table.remove(ids, place)
        end
        return 'ya no está en'
    end,
    up = function(ids, _, place)
        if place and place > 1 then
            ids[place - 1], ids[place] = ids[place], ids[place - 1]
        end
        return 'ha subido en'
    end,
}

function action_invoke(raw)
    return caddy.answer(raw, function(request)
        local game = caddy.game(request)
        local change, name = request.action_id:match('^listicles%.(%a+)%.(.+)$')
        local lists, kept = all_lists()
        local list = change and lists[is_named({ name = name }, lists) or 0]
        if not list then
            caddy.stop('esa lista ya no está; abre otra vez el menú del juego')
        end
        local did = CHANGES[change](list.ids, game, place_of(game, list))
        kept[is_named(list, kept) or #kept + 1] = list
        caddy.store('lists', kept)
        return caddy.finish(nil, string.format('%s %s «%s»', game.name, did, list.name))
    end)
end

local function menu(game)
    local actions = {}
    for _, list in ipairs((all_lists())) do
        local place = place_of(game, list)
        local function offer(change, label)
            actions[#actions + 1] = { id = 'listicles.' .. change .. '.' .. list.name, label = label .. ' «' .. list.name .. '»' }
        end
        if place then
            offer('remove', 'Quitar de')
        else
            offer('add', 'Añadir a')
        end
        if place and place > 1 then
            offer('up', 'Subir un puesto en')
        end
    end
    return #actions > 0 and 'actions' or nil, { actions = actions }
end

local function on_page(game)
    local items = {}
    for _, list in ipairs((all_lists())) do
        local place = place_of(game, list)
        if place then
            items[#items + 1] = { title = list.name, subtitle = 'Puesto ' .. place .. ' de ' .. #list.ids }
        end
    end
    return #items > 0 and 'list' or nil, { items = items }
end

local function card()
    local lists, items = all_lists(), {}
    for i, list in ipairs(lists) do
        local first = {}
        for n = 1, math.min(SHOWN, #list.ids) do
            first[n] = list.ids[n]
        end
        local games, names = caddy.games(first, { include_hidden = true, fields = { 'name' } }), {}
        for _, id in ipairs(first) do
            if games[id] then
                names[#names + 1] = #names + 1 .. '. ' .. games[id].name
            end
        end
        local rest = #list.ids - #first
        items[i] = { title = list.name, subtitle = #names == 0 and 'Vacía: añádele juegos desde su menú'
            or table.concat(names, ', ') .. (rest > 0 and ' y ' .. rest .. ' más' or '') }
    end
    if #items == 0 then
        return 'text', { text = 'Escribe el nombre de una lista y añádele juegos desde su menú.' }
    end
    return 'list', { items = items }
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = menu, ['details.game-relations'] = on_page, ['settings.listicles'] = card,
    })
end
