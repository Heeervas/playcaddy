caddy.service('Play Next')

local KIND = 'Elegir qué jugar después'

local function text(value, limit) return type(value) == 'string' and #value <= limit and value:find('%S') ~= nil end

-- The output bound is constant, independent of library size.
local function rank(top, item, limit)
    local at = #top + 1
    while at > 1 do
        local prev = top[at - 1]
        if prev.score > item.score or (prev.score == item.score and prev.game_id < item.game_id) then break end
        if at <= limit then top[at] = prev end
        at = at - 1
    end
    if at <= limit then top[at] = item end
end

local facets = {'genres', 'developers', 'tags'}
local function seconds(game) return game.effective_playtime_s or 0 end

-- The labels of one facet, once each and without case.
local function terms(game, field)
    local out, used = {}, {}
    for _, label in ipairs(caddy.is_list(game[field]) and game[field] or {}) do
        local term = text(label, 128) and label:lower()
        if term and not used[term] then
            used[term] = true
            out[#out + 1] = term
        end
    end
    return out
end

-- Each term receives the playtime of its games. A score divides it by the strongest term of the same
-- facet, so metadata-rich games cannot win just by having more tags.
local function add_weights(taste, game)
    if seconds(game) == 0 then return end
    for _, field in ipairs(facets) do
        for _, term in ipairs(terms(game, field)) do
            local value = (taste.weights[field][term] or 0) + seconds(game)
            taste.weights[field][term] = value
            taste.peaks[field] = math.max(value, taste.peaks[field])
        end
    end
end

local function score(game, taste)
    local points = ((game.critic_score or 0) + (game.community_score or 0)) / 5
    for _, field in ipairs(facets) do
        if taste.peaks[field] > 0 then
            local best = 0
            for _, term in ipairs(terms(game, field)) do best = math.max(best, taste.weights[field][term] or 0) end
            points = points + 20 * best / taste.peaks[field]
        end
    end
    if seconds(game) == 0 then points = points + 5 end
    return math.floor(points * 10 + 0.5)
end

local TOP = 10
local POOL = 60 -- enough to choose from when his taste is mostly one studio
local function eligible(game)
    return game.completed ~= true and seconds(game) < 7200 and text(game.name, 256)
end

local function consider(picks, game, taste)
    if not eligible(game) then return end
    rank(picks, {game_id = game.id, score = score(game, taste), series = terms(game, 'series')[1],
        studio = terms(game, 'developers')[1]}, POOL)
end

-- The best ones, but one of each series and two of each studio, or the ten would be the same game ten times.
-- When that leaves places free, the best of the rest take them.
local function varied(pool)
    local used, chosen, out = {}, {}, caddy.list()
    local left = TOP
    local function free(name, most)
        return not name or (used[name] or 0) < most
    end
    for i, item in ipairs(pool) do
        local series, studio = item.series and 's' .. item.series, item.studio and 'd' .. item.studio
        if left > 0 and free(series, 1) and free(studio, 2) then
            chosen[i], left = true, left - 1
            for _, name in pairs({series, studio}) do used[name] = (used[name] or 0) + 1 end
        end
    end
    for i in ipairs(pool) do
        if left > 0 and not chosen[i] then chosen[i], left = true, left - 1 end
    end
    for i, item in ipairs(pool) do
        if chosen[i] then out[#out + 1] = {game_id = item.game_id, score = item.score} end
    end
    return out
end

-- The library is read twice, a page for each job: first what he plays most, then which games are like it.
local PAGE = 600 -- a page of richly tagged games takes about half of the steps of one call
local FIELDS = {
    taste = {'effective_playtime_s', 'genres', 'developers', 'tags'},
    picks = {'name', 'effective_playtime_s', 'genres', 'developers', 'series', 'tags', 'critic_score', 'community_score', 'completed'},
}

local function read_page(work)
    local games, after = caddy.page({after_id = work.after, limit = PAGE, fields = FIELDS[work.stage],
        include_hidden = false, hide_secondary_duplicates = true})
    for _, game in ipairs(games) do
        if work.stage == 'taste' then
            add_weights(work.taste, game)
        else
            consider(work.picks, game, work.taste)
        end
    end
    work.after, work.games = after, work.games + #games
    if after then return caddy.chain.next(work) end
    if work.stage == 'taste' then
        work.stage, work.after, work.games = 'picks', 0, 0
        return caddy.chain.next(work)
    end
    return caddy.chain.publish({picks = varied(work.picks), games = work.games, at = work.at})
end

local function start(request)
    local taste = {weights = {}, peaks = {}}
    for _, field in ipairs(facets) do
        taste.weights[field], taste.peaks[field] = {}, 0
    end
    return caddy.chain.start(KIND, {at = request.generated_at or '', stage = 'taste', after = 0, games = 0, taste = taste,
        picks = caddy.list()})
end

local function run(request) return caddy.chain.run(request, read_page) end

-- Nothing to do when a store is brought up to date.
function library_sync() return 'null' end
function job_run(raw) return caddy.answer(raw, run) end
function action_invoke(raw)
    return caddy.answer(raw, function(request)
        if request.action_id ~= 'play-next.refresh' then caddy.stop('Play Next no conoce esa acción') end
        return start(request)
    end)
end

-- The suggestions as the games are now: one he has hidden, removed, finished or played since is left out.
local function current(picks)
    local ids, out = {}, {}
    for i, pick in ipairs(picks) do ids[i] = pick.game_id end
    local games = caddy.games(ids, {fields = {'name', 'effective_playtime_s', 'completed'}, include_hidden = false,
        hide_secondary_duplicates = true})
    for _, id in ipairs(ids) do
        if games[id] and eligible(games[id]) then out[#out + 1] = games[id] end
    end
    return out
end

local function subtitle(game) return seconds(game) > 0 and 'Empezado' or 'Sin empezar' end

local function shelf()
    local last, cards = caddy.chain.live(), {}
    for i, game in ipairs(current(last and last.picks or {})) do
        cards[i] = {game_id = game.id, title = caddy.plain(game.name), subtitle = subtitle(game), badge = '#' .. i}
    end
    if #cards > 0 then return 'cards', {cards = cards} end
end

local function settings()
    local last = caddy.chain.live()
    local when, rows = {{label = 'Últimas sugerencias', value = last and caddy.day(last.at) or 'Nunca'}}, {}
    for i, game in ipairs(current(last and last.picks or {})) do
        rows[i] = {label = tostring(i), value = caddy.plain(game.name) .. ' · ' .. subtitle(game)}
    end
    local component, payload = caddy.button('play-next.refresh', 'Actualizar las sugerencias')
    if #rows == 0 then return 'metadata-rows', {rows = when}, component, payload end
    -- Two lists, so that the numbers stand beside the names.
    return 'metadata-rows', {rows = when}, 'metadata-rows', {rows = rows}, component, payload
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['fullscreen.home'] = shelf,
        ['settings.play-next'] = settings,
    })
end
