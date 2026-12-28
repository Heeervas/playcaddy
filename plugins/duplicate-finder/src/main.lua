caddy.service('Duplicate Finder')

local KIND = 'Buscar copias parecidas en la biblioteca'

-- Do not fold a leading pronoun (I Am Alive) or X (Mega Man X).
local romans = {i = '1', ii = '2', iii = '3', iv = '4', v = '5', vi = '6', vii = '7',
    viii = '8', ix = '9', xi = '11', xii = '12', xiii = '13', xiv = '14', xv = '15', xvi = '16'}
local editions = {'game of the year edition', 'game of the year', 'goty edition', 'goty',
    'definitive edition', 'definitive', 'remastered edition', 'remastered', 'directors cut'}

local function numbered(name)
    local words = {}
    for word in name:gmatch('%S+') do
        words[#words + 1] = (#words > 0 and romans[word]) or word
    end
    return table.concat(words, ' ')
end

local function title_keys(title)
    if type(title) ~= 'string' or #title > 256 then return end
    local name = title:lower()
    if name:find('[\128-\255]') then
        name = name:gsub('™', ''):gsub('®', ''):gsub('’', ''):gsub('–', ' '):gsub('—', ' ')
    end
    name = name:gsub("'", ''):gsub('[%p%s]+', ' '):gsub('^ ', ''):gsub(' $', '')
    if name == '' then return end
    local base, edition = name, ''
    for _, suffix in ipairs(editions) do
        if name:sub(-#suffix - 1) == ' ' .. suffix then
            base, edition = name:sub(1, -#suffix - 2), suffix
            break
        end
    end
    return numbered(base), name, base, edition
end

-- The year of a release, or nothing: his library has placeholders such as 9998.
local function year_of(game)
    local year = tonumber(tostring(game.release_date):match('^%d%d%d%d'))
    if year and year >= 1950 and year <= 2100 then return year end
end

-- One group for each normalized title: `ids` in library order, `names`, its spellings in the order found, and for
-- each id its year and the place of its name.
local function add_game(groups, game)
    local key, name, base, edition = title_keys(game.name)
    if not key then return end
    local group = groups[key]
    if not group then
        group = {ids = {}, names = {}, years = {}, named = {}}
        groups[key] = group
        groups[#groups + 1] = key
    end
    local place
    for i, seen in ipairs(group.names) do
        if seen == name then
            group.exact, place = true, i
            break
        end
    end
    if not place then
        if group.names[1] then
            local _, _, first_base, first_edition = title_keys(group.names[1])
            group.edition = group.edition or first_edition ~= edition
            group.numeral = group.numeral or first_base ~= base
        end
        place = #group.names + 1
        group.names[place] = name
    end
    local at = #group.ids + 1
    group.ids[at], group.years[at], group.named[at] = game.id, year_of(game) or 0, place
end

-- The groups so far as text, much cheaper to read back than nested JSON. Normalized titles have no ASCII
-- punctuation, so none of it needs escaping. Most groups have one spelling, equal to the key.
local function pack(groups)
    local out = {}
    for i, key in ipairs(groups) do
        local group, copies = groups[key], {}
        for n, id in ipairs(group.ids) do copies[n] = id .. ':' .. group.years[n] .. ':' .. group.named[n] end
        local names = table.concat(group.names, ';')
        out[i] = key .. '|' .. (group.exact and 'x' or '') .. (group.edition and 'e' or '') .. (group.numeral and 'n' or '')
            .. '|' .. table.concat(copies, ',') .. '|' .. (names ~= key and names or '')
    end
    return table.concat(out, '/')
end

local function unpack_groups(text)
    local groups = {}
    for key, marks, copies, names in text:gmatch('([^|/]+)|(%a*)|([%d:,]+)|([^/]*)') do
        local group = {ids = {}, names = {}, years = {}, named = {}}
        for id, year, place in copies:gmatch('(%d+):(%d+):(%d+)') do
            local at = #group.ids + 1
            group.ids[at], group.years[at], group.named[at] = tonumber(id), tonumber(year), tonumber(place)
        end
        if names == '' then names = key end
        for name in names:gmatch('[^;]+') do group.names[#group.names + 1] = name end
        if marks ~= '' then
            group.exact = marks:find('x', 1, true) ~= nil
            group.edition = marks:find('e', 1, true) ~= nil
            group.numeral = marks:find('n', 1, true) ~= nil
        end
        groups[key] = group
        groups[#groups + 1] = key
    end
    return groups
end

-- Copies with exactly one title and years two or more apart may be another game with the same name: Duplicate
-- Hider does not put those together by itself. Gives the first and the last year.
local function years_apart(group)
    local first, last = {}, {}
    for i, year in ipairs(group.years) do
        local title = numbered(group.names[group.named[i]])
        if year > 0 then
            first[title] = math.min(first[title] or year, year)
            last[title] = math.max(last[title] or year, year)
        end
    end
    for title, year in pairs(first) do
        if last[title] - year >= 2 then return year, last[title] end
    end
end

-- The report has every group; `undecided` are the games of those that may be more than one game.
local function finish(groups, work)
    local clusters, undecided = caddy.list(), caddy.list()
    for _, key in ipairs(groups) do
        local group = groups[key]
        if #group.ids > 1 then
            local apart = years_apart(group) ~= nil
            clusters[#clusters + 1] = {title = key, game_ids = group.ids, exact = group.exact or nil,
                edition = group.edition or nil, numeral = group.numeral or nil, apart = apart or nil}
            if apart then undecided[#undecided + 1] = {game_ids = group.ids} end
        end
    end
    caddy.chain.put({clusters = clusters, undecided = undecided}, true)
    return caddy.chain.publish({scanned = work.scanned, at = work.at, clusters = #clusters})
end

-- A page of titles fits in the steps of one call whatever their length.
local function scan_page(work)
    local games, after = caddy.page({after_id = work.after, limit = 1000, fields = {'name', 'release_date'}, include_hidden = true,
        hide_secondary_duplicates = false})
    local groups = unpack_groups(work.groups)
    for _, game in ipairs(games) do add_game(groups, game) end
    work.scanned = work.scanned + #games
    if not after then return finish(groups, work) end
    work.after, work.groups = after, pack(groups)
    return caddy.chain.next(work)
end

local function scan(request)
    return caddy.chain.start(KIND, {after = 0, scanned = 0, at = request.generated_at or '', groups = ''})
end

function library_sync(raw) return caddy.answer(raw, scan) end
function action_invoke(raw)
    return caddy.answer(raw, function(request)
        if request.action_id ~= 'duplicate-finder.scan' then caddy.stop('Duplicate Finder no conoce esa acción') end
        return scan(request)
    end)
end
function job_run(raw)
    return caddy.answer(raw, function(request) return caddy.chain.run(request, scan_page) end)
end

local function reasons(cluster)
    local out = {}
    if cluster.exact then out[#out + 1] = 'mismo título' end
    if cluster.edition then out[#out + 1] = 'otra edición' end
    if cluster.numeral then out[#out + 1] = 'otra forma de escribir el número' end
    if cluster.apart then out[#out + 1] = 'años distintos' end
    return table.concat(out, ', ')
end

-- The report keeps ids; the games are read now, with the names he gives them today. With `each`, only so many of a
-- cluster; without it, those he sees: neither hidden by him nor put behind another copy.
local SHOWN = 100
local MOST = 1000 -- games the app gives by their ids
local function read_games(clusters, each)
    local ids = {}
    for _, cluster in ipairs(clusters) do
        if #ids + #cluster.game_ids > MOST then break end
        for i = 1, each or #cluster.game_ids do ids[#ids + 1] = cluster.game_ids[i] end
    end
    return caddy.games(ids, {fields = {'name', 'release_date'}, include_hidden = each ~= nil, hide_secondary_duplicates = each == nil})
end

-- Those he still sees apart: he may have hidden one or said that they are the same game.
local function still_undecided(clusters)
    local games, out = read_games(clusters), {}
    for _, cluster in ipairs(clusters) do
        local now = {}
        for _, id in ipairs(cluster.game_ids) do
            if games[id] then add_game(now, games[id]) end
        end
        for _, key in ipairs(now) do
            local from, to = years_apart(now[key])
            if from then out[#out + 1] = {name = games[now[key].ids[1]].name, from = from, to = to} end
        end
    end
    return out
end

local function more(rows, hidden)
    if hidden > 0 then rows[#rows + 1] = {label = 'Y más', value = hidden .. ' juegos que no caben aquí'} end
end

local function settings()
    local summary, get = caddy.chain.live()
    if not summary then return 'metadata-rows', {rows = {{label = 'Última búsqueda', value = 'Nunca'}}} end
    local clusters, undecided = get('clusters') or {}, still_undecided(get('undecided') or {})
    local rows = {{label = 'Última búsqueda', value = caddy.day(summary.at) or 'Nunca'},
        {label = 'Juegos revisados', value = tostring(summary.scanned)},
        {label = 'Mismo título con años distintos, no se juntan solos', value = tostring(#undecided)}}
    for i = 1, math.min(SHOWN, #undecided) do
        local two = undecided[i]
        rows[#rows + 1] = {label = caddy.plain(two.name),
            value = 'Uno es de ' .. two.from .. ' y otro de ' .. two.to .. ', puede que no sean el mismo juego'}
    end
    more(rows, #undecided - SHOWN)
    rows[#rows + 1] = {label = 'Juegos con copias parecidas', value = tostring(#clusters)}
    local shown = {}
    for i = 1, math.min(SHOWN, #clusters) do shown[i] = clusters[i] end
    local games = read_games(shown, 1)
    for _, cluster in ipairs(shown) do
        local first = games[cluster.game_ids[1]]
        rows[#rows + 1] = {label = caddy.plain(first and first.name or cluster.title),
            value = #cluster.game_ids .. ' copias: ' .. reasons(cluster)}
    end
    more(rows, #clusters - SHOWN)
    return 'metadata-rows', {rows = rows}
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function() return caddy.button('duplicate-finder.scan', 'Buscar copias parecidas en la biblioteca') end,
        ['settings.duplicate-finder'] = settings,
    })
end
