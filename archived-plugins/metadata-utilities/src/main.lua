-- Names that his library has written in two ways, "Estudio Ánfora" and "Estudio-Ánfora": it finds them all and joins the ones he says.
caddy.service('Metadata Utilities')

local LOOK = 'Buscar nombres escritos de dos maneras' -- the activity list says this while it works
-- What is compared, and the fields where it is written. Tags are left alone: a game may have more than one proposal can carry.
local KINDS = { genre = { 'genres' }, company = { 'developers', 'publishers' }, series = { 'series' } }
local FIELDS = { 'genres', 'developers', 'publishers', 'series' }
local BATCH = 64 -- games in one proposal, and names in one field
local LONGEST = 256 -- bytes of a name that the app takes; a list with a longer one stays as it is
local SHARES = 8 -- the names are compared in so many jobs, because one could not read those of a whole library

-- Two names are one when only signs, spaces, accents, capitals or an emoji tell them apart.
local function same_key(name)
    return caddy.metadata.title_key((name:gsub('[\240-\244][\128-\191]*', ''):gsub('\226[\128-\191][\128-\191]', ''):gsub('\239\184\143', '')))
end

-- `into` is { genre = { key = { name = ids } }, ... }: the games of each name, next to the names that are the same.
local function add(into, kind, key, name, ids)
    into[kind][key] = into[kind][key] or {}
    local all = into[kind][key][name] or caddy.list()
    into[kind][key][name] = all
    for _, id in ipairs(ids) do
        all[#all + 1] = id
    end
end

-- { { kind, to, from = { names }, ids } }: what each name would become, and the games where it is.
local function twice(names)
    local found = caddy.list()
    for kind, keys in pairs(names) do
        for _, all in pairs(keys) do
            local group = {}
            for name in pairs(all) do
                group[#group + 1] = name
            end
            if #group > 1 then
                table.sort(group, function(a, b)
                    return #all[a] > #all[b] or #all[a] == #all[b] and a < b
                end)
                local pair = { kind = kind, to = table.remove(group, 1), from = caddy.list(group), ids = caddy.list() }
                for _, name in ipairs(group) do
                    for _, id in ipairs(all[name]) do
                        pair.ids[#pair.ids + 1] = id
                    end
                end
                found[#found + 1] = pair
            end
        end
    end
    return found
end

local function empty()
    return { genre = {}, company = {}, series = {} }
end

-- After the last page: the names of one share, from every page. What each share finds goes on to the next.
local function compare(state)
    local names, share = empty(), state.share
    for page = 1, state.pages do
        for kind, keys in pairs(caddy.chain.get('names:' .. page .. ':' .. share)) do
            for key, all in pairs(keys) do
                for name, ids in pairs(all) do
                    add(names, kind, key, name, ids)
                end
            end
        end
    end
    local found = share > 1 and caddy.chain.get('found:' .. share - 1) or caddy.list()
    for _, pair in ipairs(twice(names)) do
        found[#found + 1] = pair
    end
    if share < SHARES then
        caddy.chain.put({ ['found:' .. share] = found })
        return caddy.chain.next({ pages = state.pages, share = share + 1 })
    end
    table.sort(found, function(a, b)
        return #a.ids > #b.ids or #a.ids == #b.ids and a.to < b.to
    end)
    caddy.chain.put({ found = found }, true)
    return caddy.chain.publish({ at = caddy.now(), count = #found })
end

-- One page of the library: which games have each name.
local function look(state)
    if state.share then
        return compare(state)
    end
    local games, after = caddy.page({ after_id = state.after, limit = 500, include_hidden = true, fields = FIELDS })
    local shares, key_of = {}, {}
    for share = 1, SHARES do
        shares['names:' .. state.pages + 1 .. ':' .. share] = empty()
    end
    for _, game in ipairs(games) do
        for kind, fields in pairs(KINDS) do
            local seen = {}
            for _, field in ipairs(fields) do
                for _, name in ipairs(game[field] or {}) do
                    local key = key_of[name] or same_key(name)
                    key_of[name] = key
                    if not seen[name] and key ~= '' then
                        seen[name] = true
                        add(shares['names:' .. state.pages + 1 .. ':' .. key:byte() % SHARES + 1], kind, key, name, { game.id })
                    end
                end
            end
        end
    end
    caddy.chain.put(shares)
    return caddy.chain.next({ after = after, pages = state.pages + 1, share = not after and 1 or nil })
end

local function count_of(games)
    return games == 1 and '1 juego' or caddy.thousands(games) .. ' juegos'
end

local function start()
    return caddy.chain.start(LOOK, { after = 0, pages = 0 })
end

-- The fields of a game that change with these pairs, or nothing.
local function joined(game, pairs_of)
    local changes
    for kind, fields in pairs(KINDS) do
        for _, field in ipairs(fields) do
            local names, seen, changed, fits = caddy.list(), {}, false, true
            for _, name in ipairs(game[field] or {}) do
                local to = pairs_of[kind][name] or name
                fits = fits and #to <= LONGEST
                changed = changed or to ~= name
                if not seen[to] then
                    names[#names + 1], seen[to] = to, true
                end
            end
            if changed and fits and #names <= BATCH then
                changes = changes or { game_id = game.id }
                changes[field] = names
            end
        end
    end
    return changes
end

-- What would change in these games, as they are now.
local function changes_of(ids, pairs_of)
    local changes = {}
    for first = 1, #ids, 1000 do
        local some = {}
        for i = first, math.min(first + 999, #ids) do
            some[#some + 1] = ids[i]
        end
        for _, game in pairs(caddy.games(some, { include_hidden = true, fields = FIELDS }, true)) do
            changes[#changes + 1] = joined(game, pairs_of)
        end
    end
    table.sort(changes, function(a, b)
        return a.game_id < b.game_id
    end)
    return changes
end

local function join(at, which)
    local summary, get = caddy.chain.live()
    local found = summary and string.format('%.0f', summary.at) == at and get('found')
    if not found then
        caddy.stop('la lista de nombres ha cambiado; abre otra vez los ajustes de este plugin')
    end
    local pairs_of, ids, known = { genre = {}, company = {}, series = {} }, {}, {}
    for i, pair in ipairs(found) do
        if which == 'all' or tonumber(which) == i then
            for _, name in ipairs(pair.from) do
                pairs_of[pair.kind][name] = pair.to
            end
            for _, id in ipairs(pair.ids) do
                if not known[id] then
                    ids[#ids + 1], known[id] = id, true
                end
            end
        end
    end
    local changes = changes_of(ids, pairs_of)
    for first = 1, #changes, BATCH do
        local some = caddy.list()
        for i = first, math.min(first + BATCH - 1, #changes) do
            some[#some + 1] = changes[i]
        end
        local reply, reason = caddy.write('games.propose', { games = some })
        if not reply then
            caddy.stop(caddy.explain(reason, 'no se han podido cambiar todos los juegos; prueba otra vez'), reason)
        end
    end
    -- The app keeps what he wrote himself, without saying so.
    local left = #changes > 0 and #changes_of(ids, pairs_of) or 0
    start()
    return caddy.finish(nil, 'Nombres unificados en ' .. count_of(#changes - left)
        .. (left > 0 and '; en ' .. count_of(left) .. ' se quedan como los escribiste tú' or ''))
end

function action_invoke(raw)
    return caddy.answer(raw, function(request)
        local at, which = request.action_id:match('^metadata%-utilities%.join%.(%d+)%.(%w+)$')
        return at and join(at, which) or start()
    end)
end

function job_run(raw)
    return caddy.answer(raw, function(request)
        return caddy.chain.run(request, look)
    end)
end

local function card()
    local summary, get = caddy.chain.live()
    if not summary then
        return caddy.button('metadata-utilities.look', LOOK)
    end
    local actions, found = {}, get('found') or {}
    local function offer(which, label)
        actions[#actions + 1] = { id = string.format('metadata-utilities.join.%.0f.%s', summary.at, which), label = label }
    end
    if #found > 1 then
        offer('all', 'Unificar los ' .. #found .. ' de una vez')
    end
    for i, pair in ipairs(found) do
        offer(i, string.format('«%s» pasa a ser «%s» en %s', table.concat(pair.from, '» y «'), pair.to,
            count_of(#pair.ids)))
    end
    actions[#actions + 1] = { id = 'metadata-utilities.look', label = #found == 0 and 'Ningún nombre está escrito de dos maneras; buscar otra vez'
        or 'Buscar otra vez' }
    return 'actions', { actions = actions }
end

function ui_resolve(raw)
    return caddy.show(raw, { ['settings.metadata-utilities'] = card })
end
