-- His years by their sessions: what the lounge's own page of the year does not show.
local EMPTY_YEARS = 5 -- after so many years without a session there are no older ones
local SHOWN = 5

local STORES = { steam = 'Steam', xbox = 'Xbox', epic = 'Epic', gog = 'GOG', playstation = 'PlayStation', ubisoft = 'Ubisoft', ea = 'EA',
    amazon = 'Amazon', battlenet = 'Battle.net', itchio = 'itch.io', nintendo = 'Nintendo', humble = 'Humble', rockstar = 'Rockstar' }

-- What the lounge leaves out of his hours (`only_a_tool` in ui/app/library.blood).
local PROGRAMS = { 'lossless scaling', 'steamvr', 'wallpaper engine', '3dmark', 'video player', 'media player', 'benchmark', 'pre-game editor' }
local PROGRAM_GENRES = { ['utilidades'] = true, ['utilities'] = true, ['utility'] = true, ['software'] = true, ['benchmark'] = true,
    ['video production'] = true, ['audio production'] = true, ['photo editing'] = true, ['animation & modeling'] = true,
    ['design & illustration'] = true, ['web publishing'] = true }

-- "🤠 Adventure" as the app shows it: "Adventure".
local function label(genre)
    local start = genre:find('[%w\195-\223]')
    return start and genre:sub(start) or genre
end

local function is_program(game)
    local title = game.name:lower()
    for _, word in ipairs(PROGRAMS) do
        if title:find(word, 1, true) then
            return true
        end
    end
    for _, genre in ipairs(game.genres or {}) do
        if not PROGRAM_GENRES[label(genre):lower()] then
            return false
        end
    end
    return #(game.genres or {}) > 0
end

-- Newest first: { year, seconds = { [game] = s } } for each year with sessions.
local function years()
    local found, empty = {}, 0
    local year = tonumber(caddy.day(caddy.now()):match('%d+$'))
    while empty < EMPTY_YEARS do
        local reply = caddy.call('sessions.query', { year = year })
        if not reply then
            caddy.stop('no se han podido leer tus sesiones')
        end
        local seconds = {}
        for _, played in ipairs(reply.sessions) do
            seconds[played.game_id] = (seconds[played.game_id] or 0) + played.duration_s
        end
        if next(seconds) then
            found[#found + 1], empty = { year = year, seconds = seconds }, 0
        else
            empty = empty + 1
        end
        year = year - 1
    end
    return found
end

-- The games of these years by their id, without the hidden ones and the programs.
local function played(list)
    local ids, seen = {}, {}
    for _, entry in ipairs(list) do
        for id in pairs(entry.seconds) do
            if not seen[id] then
                ids[#ids + 1], seen[id] = id, true
            end
        end
    end
    local games = caddy.games(ids, { fields = { 'name', 'genres', 'store' } })
    for id, game in pairs(games) do
        if is_program(game) then
            games[id] = nil
        end
    end
    return games
end

local function time(seconds)
    local minutes = math.floor(seconds / 60)
    if minutes < 60 then
        return math.max(minutes, 1) .. ' min'
    end
    return caddy.thousands(minutes / 60) .. ' h' .. (minutes % 60 > 0 and ' ' .. minutes % 60 .. ' min' or '')
end

local function on_page(game)
    local list = years()
    local games, rows = played(list), {}
    if is_program(game) then
        return nil
    end
    for _, entry in ipairs(list) do
        local mine = entry.seconds[game.id]
        if mine then
            local place = 1
            for id, seconds in pairs(entry.seconds) do
                if games[id] and seconds > mine then
                    place = place + 1
                end
            end
            rows[#rows + 1] = { label = tostring(entry.year), value = time(mine) .. (not games[game.id] and ''
                or place == 1 and ', tu juego del año' or ', el ' .. place .. '.º que más jugaste') }
        end
    end
    return #rows > 0 and 'metadata-rows' or nil, { rows = rows }
end

-- "Acción 40 h, Puzle 12 h": the ones with most time.
local function most(totals)
    local names = {}
    for name in pairs(totals) do
        names[#names + 1] = name
    end
    table.sort(names, function(a, b)
        return totals[a] > totals[b] or totals[a] == totals[b] and a < b
    end)
    for i, name in ipairs(names) do
        names[i] = i <= SHOWN and name .. ' ' .. time(totals[name]) or nil
    end
    return table.concat(names, ', ')
end

-- Games whose first session is of this year. For the oldest year nobody knows, because his history starts there.
local function first_time(list, at, games)
    local names, older = {}, {}
    for i = at + 1, #list do
        for id in pairs(list[i].seconds) do
            older[id] = true
        end
    end
    for id in pairs(list[at].seconds) do
        if games[id] and not older[id] then
            names[#names + 1] = games[id].name
        end
    end
    table.sort(names)
    return at < #list and table.concat(names, ', ') or ''
end

local function card()
    local list = years()
    local games, rows = played(list), {}
    for at = 1, math.min(2, #list) do
        local genres, stores = {}, {}
        for id, seconds in pairs(list[at].seconds) do
            local game = games[id]
            for _, genre in ipairs(game and game.genres or {}) do
                genre = label(genre)
                genres[genre] = (genres[genre] or 0) + seconds
            end
            local store = game and STORES[game.store]
            if store then
                stores[store] = (stores[store] or 0) + seconds
            end
        end
        local year = list[at].year
        rows[#rows + 1] = { label = 'Géneros de ' .. year, value = most(genres) }
        rows[#rows + 1] = { label = 'Tiendas de ' .. year, value = most(stores) }
        rows[#rows + 1] = { label = 'Con su primera sesión en ' .. year, value = first_time(list, at, games) }
    end
    if #rows == 0 then
        rows[1] = { label = 'Tus años', value = 'Aparecerán cuando tengas sesiones con fecha' }
    end
    return 'metadata-rows', { rows = rows }
end

function ui_resolve(raw)
    return caddy.show(raw, { ['details.details'] = on_page, ['settings.year-in-review'] = card })
end
