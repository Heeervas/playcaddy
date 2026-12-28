-- Names that his library has written in two ways, "Eidos Montréal" and "Eidos-Montréal": it finds them all and joins the ones he says.
caddy.service('Metadata Utilities')

local LOOK = 'Buscar nombres escritos de dos maneras' -- the activity list says this while it works
-- What is compared, and the fields where it is written. Tags are left alone: a game may have more than one proposal can carry.
local KINDS = { genre = { 'genres' }, company = { 'developers', 'publishers' }, series = { 'series' } }
local FIELDS = { 'genres', 'developers', 'publishers', 'series' }
local BATCH = 64 -- games in one proposal, and names in one field

-- Two names are one when only signs, spaces, accents, capitals or an emoji tell them apart.
local function same_key(name)
    return caddy.metadata.title_key((name:gsub('[\240-\244][\128-\191]*', ''):gsub('\226[\128-\191][\128-\191]', ''):gsub('\239\184\143', '')))
end

-- { { kind, to, from = { names }, ids } }: what each name would become, and the games where it is.
local function twice(names)
    local found = caddy.list()
    for kind, all in pairs(names) do
        local groups = {}
        for name in pairs(all) do
            local key = same_key(name)
            groups[key] = groups[key] or {}
            table.insert(groups[key], name)
        end
        for key, group in pairs(groups) do
            if key ~= '' and #group > 1 then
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
    table.sort(found, function(a, b)
        return #a.ids > #b.ids or #a.ids == #b.ids and a.to < b.to
    end)
    return found
end

-- One page of the library: which games have each name.
local function look(state)
    local games, after = caddy.page({ after_id = state.after, limit = 1000, include_hidden = true, fields = FIELDS })
    local names = state.pages > 0 and caddy.chain.get('names:' .. state.pages) or { genre = {}, company = {}, series = {} }
    for _, game in ipairs(games) do
        for kind, fields in pairs(KINDS) do
            local seen = {}
            for _, field in ipairs(fields) do
                for _, name in ipairs(game[field] or {}) do
                    if not seen[name] then
                        seen[name] = true
                        names[kind][name] = names[kind][name] or caddy.list()
                        table.insert(names[kind][name], game.id)
                    end
                end
            end
        end
    end
    if after then
        caddy.chain.put({ ['names:' .. state.pages + 1] = names })
        return caddy.chain.next({ after = after, pages = state.pages + 1 })
    end
    local found = twice(names)
    caddy.chain.put({ found = found }, true)
    return caddy.chain.publish({ at = caddy.now(), count = #found })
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
            local names, seen, changed = caddy.list(), {}, false
            for _, name in ipairs(game[field] or {}) do
                local to = pairs_of[kind][name] or name
                changed = changed or to ~= name
                if not seen[to] then
                    names[#names + 1], seen[to] = to, true
                end
            end
            if changed and #names <= BATCH then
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
        for _, game in pairs(caddy.games(some, { include_hidden = true, fields = FIELDS })) do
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
        caddy.stop('la lista de nombres ha cambiado; abre otra vez los ajustes de este complemento')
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
    return caddy.finish(nil, 'Nombres juntados en ' .. count_of(#changes - left)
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
        offer('all', 'Juntar los ' .. #found .. ' de una vez')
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
