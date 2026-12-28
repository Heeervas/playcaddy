caddy.service('Company Companion')

local chain = caddy.chain
local KIND = 'Repasar los estudios y las editoras'

-- Each company of a game once per role: publishing a title is not a development credit.
local roles = {{field = 'developers', mark = 'd', name = 'estudio'}, {field = 'publishers', mark = 'p', name = 'editora'}}
local function companies(game)
    local out, seen = {}, {}
    for _, role in ipairs(roles) do
        for _, label in ipairs(caddy.is_list(game[role.field]) and game[role.field] or {}) do
            local name = label:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
            local key = role.mark .. ':' .. name:lower()
            if name ~= '' and not seen[key] then
                seen[key] = true
                out[#out + 1] = {key = key, name = name, role = role.name}
            end
        end
    end
    return out
end

-- Companies are stored by bucket, so that a page of a game reads only a few small values.
local BUCKETS = 32
local function bucket(key)
    local sum = 0
    for i = 1, #key do sum = (sum * 31 + key:byte(i)) % 65521 end
    return sum % BUCKETS
end

local SAMPLE = 6 -- the game he looks at is one of them, so five others are left
local counts = {'owned', 'installed', 'seconds', 'completed', 'score', 'rated'}
local function add_game(buckets, game)
    for _, company in ipairs(companies(game)) do
        local place = bucket(company.key)
        buckets[place] = buckets[place] or {}
        local d = buckets[place][company.key]
        if not d then
            d = {name = company.name, owned = 0, installed = 0, seconds = 0, completed = 0, score = 0, rated = 0, games = {}}
            buckets[place][company.key] = d
        end
        d.owned = d.owned + 1
        d.seconds = d.seconds + (game.effective_playtime_s or 0)
        if game.is_installed == true then d.installed = d.installed + 1 end
        if game.completed == true then d.completed = d.completed + 1 end
        if game.user_score then d.score, d.rated = d.score + game.user_score, d.rated + 1 end
        if #d.games < SAMPLE then d.games[#d.games + 1] = game.id end
    end
end

-- Each page of games leaves what it adds to every bucket in `part:<page>:<bucket>`; then the parts of each bucket
-- are put together.
local PAGE = 500
local MERGED = 8 -- buckets put together by one job

local function read_page(work)
    local games, after = caddy.page({after_id = work.after, limit = PAGE, include_hidden = false, hide_secondary_duplicates = true,
        fields = {'developers', 'publishers', 'is_installed', 'effective_playtime_s', 'completed', 'user_score'}})
    local buckets, parts = {}, {}
    for _, game in ipairs(games) do add_game(buckets, game) end
    work.games, work.parts = work.games + #games, work.parts + 1
    -- Also the empty ones: a part that is not there is then always a failure.
    for place = 0, BUCKETS - 1 do parts['part:' .. work.parts .. ':' .. place] = buckets[place] or {} end
    chain.put(parts)
    work.after = after or 0
    if not after then work.stage = 'merge' end
    return chain.next(work)
end

local function merge(work)
    for place = work.after, math.min(work.after + MERGED, BUCKETS) - 1 do
        local all = {}
        for n = 1, work.parts do
            for company, d in pairs(chain.get('part:' .. n .. ':' .. place)) do
                local sum = all[company]
                if sum then
                    for _, count in ipairs(counts) do sum[count] = sum[count] + d[count] end
                    for _, id in ipairs(d.games) do
                        if #sum.games < SAMPLE then sum.games[#sum.games + 1] = id end
                    end
                else
                    all[company] = d
                    work.companies = work.companies + 1
                end
            end
        end
        chain.put({['companies:' .. place] = all}, true)
    end
    work.after = work.after + MERGED
    if work.after < BUCKETS then return chain.next(work) end
    return chain.publish({games = work.games, companies = work.companies, at = work.at})
end

local function step(work)
    if work.stage == 'read' then return read_page(work) end
    return merge(work)
end

local function start(request)
    return chain.start(KIND, {at = request.generated_at or '', stage = 'read', after = 0, games = 0, parts = 0, companies = 0})
end

local function run(request) return caddy.chain.run(request, step) end

function library_sync(raw) return caddy.answer(raw, start) end
function job_run(raw) return caddy.answer(raw, run) end
function action_invoke(raw)
    return caddy.answer(raw, function(request)
        if request.action_id ~= 'company-companion.refresh' then caddy.stop('Company Companion no conoce esa acción') end
        return start(request)
    end)
end

local function counted(n, one, many) return n .. ' ' .. (n == 1 and one or many) end

local function about(d)
    local out = {counted(d.owned, 'juego', 'juegos')}
    if d.installed > 0 then out[#out + 1] = counted(d.installed, 'instalado', 'instalados') end
    if d.completed > 0 then out[#out + 1] = counted(d.completed, 'terminado', 'terminados') end
    if d.seconds >= 3600 then out[#out + 1] = math.floor(d.seconds / 3600) .. ' h jugadas' end
    if d.rated > 0 then out[#out + 1] = 'nota media ' .. math.floor(d.score / d.rated + 0.5) end
    return table.concat(out, ', ')
end

-- The other games of the companies of this one, each once, under the first company they share.
local function details(game)
    local items, shown, ids, seen = {}, {}, {}, {}
    local summary, get = chain.live()
    if not summary or not game.id then return nil end
    seen[game.id] = true
    for _, company in ipairs(companies(game)) do
        local stored = get('companies:' .. bucket(company.key))
        local d = caddy.is_object(stored) and stored[company.key]
        for _, other in ipairs(d and d.games or {}) do
            if not seen[other] then
                seen[other] = true
                ids[#ids + 1] = other
                items[#items + 1] = {game_id = other, subtitle = caddy.plain(d.name) .. ' · ' .. company.role, meta = about(d)}
            end
        end
    end
    local games = caddy.games(ids, {fields = {'name'}, include_hidden = false})
    for _, item in ipairs(items) do
        local other = games[item.game_id]
        if other and other.name then
            item.title = caddy.plain(other.name)
            shown[#shown + 1] = item
        end
    end
    if #shown > 0 then return 'list', {title = 'Más de este estudio o editora', items = shown} end
end

local function settings()
    local summary = chain.live()
    local rows = {{label = 'Último repaso', value = summary and caddy.day(summary.at) or 'Nunca'}}
    if summary then
        rows[2] = {label = 'Juegos repasados', value = tostring(summary.games)}
        rows[3] = {label = 'Estudios y editoras', value = tostring(summary.companies)}
    end
    return 'metadata-rows', {rows = rows}
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function() return caddy.button('company-companion.refresh', 'Volver a repasar los estudios y editoras') end,
        ['settings.company-companion'] = settings,
        ['details.game-relations'] = details,
    })
end
