caddy.service('Game Relations')

local chain, is_list, is_object = caddy.chain, caddy.is_list, caddy.is_object
local byte, sub = string.byte, string.sub
local KIND = 'Relacionar los juegos de la biblioteca'

-- What one term in common is worth. The first letter keeps the kinds apart in the index.
local kinds = {{field = 'series', mark = 's', weight = 16}, {field = 'developers', mark = 'd', weight = 8},
    {field = 'publishers', mark = 'p', weight = 4}, {field = 'genres', mark = 'g', weight = 2}, {field = 'tags', mark = 't', weight = 1}}
local weight_of = {}
for _, kind in ipairs(kinds) do weight_of[kind.mark] = kind.weight end

local PAGE = 600        -- games indexed by one job
local STEPS = 9000000   -- of the 10 million a call has, by the estimates below
local BLOCK = 16        -- neighbours are stored for this many ids at a time
local TOP = 5

-- First each page of games becomes part of an index, then every game is scored against that index, which no longer
-- changes whatever happens to the library meanwhile.
-- Reading the index back is what every scoring job repeats, so it is written in the cheapest form there is:
-- each term is a number of three characters, and 0 ends the terms of a game.
local BASE, ZERO, MAX_TERMS = 44, 48, 44 * 44 * 44 - 1 -- '0' to '[', which JSON never escapes
local function packed(n)
    return string.char(ZERO + math.floor(n / (BASE * BASE)), ZERO + math.floor(n / BASE) % BASE, ZERO + n % BASE)
end

-- The terms known so far, numbered in the order they were found.
local function load_terms(work)
    local numbers, names = {}, {}
    if work.parts == 0 then return numbers, names end
    for term in chain.get('terms'):gmatch('[^|]+') do
        names[#names + 1] = term
        numbers[term] = #names
    end
    return numbers, names
end

-- The terms of a game, once each and without case.
local function pack_game(game, numbers, names)
    local used, out = {}, {}
    for _, kind in ipairs(kinds) do
        for _, label in ipairs(is_list(game[kind.field]) and game[kind.field] or {}) do
            local term = kind.mark .. label:lower():gsub('%s+', ' '):gsub('|', '¦')
            if not numbers[term] and #names < MAX_TERMS then
                names[#names + 1] = term
                numbers[term] = #names
            end
            if numbers[term] and not used[term] then
                used[term] = true
                out[#out + 1] = packed(numbers[term])
            end
        end
    end
    return table.concat(out) .. packed(0)
end

local function index_page(work)
    local games, after = caddy.page({after_id = work.after, limit = PAGE, include_hidden = false, hide_secondary_duplicates = true,
        fields = {'series', 'developers', 'publishers', 'genres', 'tags'}})
    local numbers, names = load_terms(work)
    local ids, refs = {}, {}
    for i, game in ipairs(games) do ids[i], refs[i] = game.id, pack_game(game, numbers, names) end
    work.games, work.parts = work.games + #ids, work.parts + 1
    local part, marks = work.parts, {}
    for i, term in ipairs(names) do marks[i] = term:sub(1, 1) end
    chain.put({terms = table.concat(names, '|'), marks = table.concat(marks),
        ['ids:' .. part] = table.concat(ids, ','), ['refs:' .. part] = table.concat(refs)})
    work.after = after or 0
    if not after then work.stage = 'score' end
    return chain.next(work)
end

-- Every term as the list of places of its games, and the set of terms of each game. The third result is
-- about what reading them cost.
local function load_index(work)
    local marks, ids, terms, has, spent = chain.get('marks'), {}, {}, {}, 0
    for n = 1, #marks do terms[n] = {weight = weight_of[sub(marks, n, n)]} end
    for n = 1, work.parts do
        local some_ids, refs = chain.get('ids:' .. n), chain.get('refs:' .. n)
        local place = #ids + 1
        for id in some_ids:gmatch('%d+') do ids[#ids + 1] = tonumber(id) end
        local mine = {}
        for i = 1, #refs, 3 do
            local a, b, c = byte(refs, i, i + 2)
            local entry = terms[((a - ZERO) * BASE + b - ZERO) * BASE + c - ZERO]
            if entry then
                entry[#entry + 1] = place
                mine[entry] = true
            else
                has[place], mine, place = mine, {}, place + 1
            end
        end
        spent = spent + #refs * 25
    end
    return ids, has, spent + #marks * 30
end

-- Puts a game among the best found, higher score first and then smaller id. `best` never passes TOP.
local function keep(best, place, score)
    local at = #best + 1
    while at > 1 and (best[at - 1].score < score or (best[at - 1].score == score and best[at - 1].place > place)) do
        if at <= TOP then best[at] = best[at - 1] end
        at = at - 1
    end
    if at <= TOP then best[at] = {place = place, score = score} end
end

local function shorter(a, b) return #a < #b end

-- Whether TOP of the games seen have more than `left`. The best ones were seen first.
local function decided(seen, scores, left)
    local above = 0
    for i = 1, #seen do
        if scores[seen[i]] > left then
            above = above + 1
            if above == TOP then return true end
        end
    end
    return false
end

-- The best neighbours of the game in one place, exactly, without adding up the whole library. Its terms go
-- from the rarest to the most common. As soon as TOP games have more than all the terms left could give,
-- only the games seen so far can still win, and each of those is dropped when it no longer can.
local function related(self, ids, has)
    local entries, left = {}, 0
    for entry in pairs(has[self]) do
        entries[#entries + 1] = entry
        left = left + entry.weight
    end
    table.sort(entries, shorter)
    local scores, seen, spent, used = {[self] = 0}, {}, 10000, 0
    for i, entry in ipairs(entries) do
        if #entry > 60 and #seen >= TOP then
            spent = spent + #seen * 10
            if decided(seen, scores, left) then break end
        end
        local weight = entry.weight
        for j = 1, #entry do
            local place = entry[j]
            local score = scores[place]
            if score then
                scores[place] = score + weight
            else
                scores[place] = weight
                seen[#seen + 1] = place
            end
        end
        spent, left, used = spent + #entry * 24, left - weight, i
    end
    local best, floor = {}, 0
    for i = 1, #seen do
        local place = seen[i]
        local most = scores[place] + left
        if most >= floor then
            local terms = has[place]
            for n = used + 1, #entries do
                if not terms[entries[n]] then most = most - entries[n].weight end
                if most < floor then break end
            end
            if most >= floor then
                keep(best, place, most)
                floor = best[TOP] and best[TOP].score or 0
            end
        end
    end
    spent = spent + #seen * 30
    for i, found in ipairs(best) do best[i] = ids[found.place] end
    return table.concat(best, ','), spent
end

-- `work.found` holds the neighbours of the ids of a block that a job left half done.
local function score_games(work)
    local ids, has, spent = load_index(work)
    if spent > STEPS * 0.75 then caddy.stop('Tu biblioteca tiene demasiados juegos para relacionarlos todos') end
    local first = work.after + 1
    for place = first, #ids do
        if spent > STEPS and place > first then
            work.after = place - 1
            return chain.next(work)
        end
        local block, neighbours, price = math.floor(ids[place] / BLOCK), related(place, ids, has)
        spent, work.found = spent + price, work.found or {}
        work.found[tostring(ids[place])] = neighbours
        if not ids[place + 1] or math.floor(ids[place + 1] / BLOCK) ~= block then
            chain.put({['related:' .. block] = work.found}, true)
            work.found = {}
        end
    end
    -- Cleaning up needs a call of its own.
    work.stage = 'publish'
    return chain.next(work)
end

local function step(work)
    if work.stage == 'index' then return index_page(work) end
    if work.stage == 'score' then return score_games(work) end
    return chain.publish({games = work.games, at = work.at})
end

local function start(request)
    return chain.start(KIND, {at = request.generated_at or '', stage = 'index', after = 0, games = 0, parts = 0})
end

local function run(request) return caddy.chain.run(request, step) end

function library_sync(raw) return caddy.answer(raw, start) end
function job_run(raw) return caddy.answer(raw, run) end
function action_invoke(raw)
    return caddy.answer(raw, function(request)
        if request.action_id ~= 'game-relations.rebuild' then caddy.stop('Game Relations no conoce esa acción') end
        return start(request)
    end)
end

-- Neighbours are stored as ids; the names are read now, and a game he has hidden or removed since is left out.
local function neighbours(game)
    local summary, get = chain.live()
    local block = summary and get('related:' .. math.floor(game.id / BLOCK))
    local ids, items = {}, {}
    for other in (is_object(block) and block[tostring(game.id)] or ''):gmatch('%d+') do ids[#ids + 1] = tonumber(other) end
    local games = caddy.games(ids, {fields = {'name'}, include_hidden = false})
    for _, id in ipairs(ids) do
        if games[id] and games[id].name then items[#items + 1] = {game_id = id, title = caddy.plain(games[id].name)} end
    end
    if #items > 0 then return 'list', {title = 'Juegos relacionados', items = items} end
end

local function settings()
    local summary = chain.live()
    local rows = {{label = 'Últimas relaciones', value = summary and caddy.day(summary.at) or 'Nunca'}}
    if summary then rows[2] = {label = 'Juegos relacionados entre sí', value = tostring(summary.games)} end
    return 'metadata-rows', {rows = rows}
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function() return caddy.button('game-relations.rebuild', 'Volver a relacionar los juegos de la biblioteca') end,
        ['settings.game-relations'] = settings,
        ['details.game-relations'] = neighbours,
    })
end
