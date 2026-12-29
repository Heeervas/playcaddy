local library, is_list, is_object, text = caddy.library, caddy.is_list, caddy.is_object, caddy.library.text

local playstation = { plugin = 'playstation-library', store = 'playstation', name = 'PlayStation' }

local PLAYED = 'https://m.np.playstation.com/api/gamelist/v2/users/me/titles?categories=ps4_game,ps5_native_game&'
local ROOT = 'https://m.np.playstation.com/api/trophy/v1/'
local TROPHY_API = ROOT .. 'users/me/'
local TROPHIES = TROPHY_API .. 'trophyTitles?'
local LINKS = TROPHY_API .. 'titles/trophyTitles?npTitleIds='
local KEEP = { titles = true, trophyTitles = true, totalItemCount = true, titleId = true, name = true, titleName = true, platform = true,
    nextOffset = true, npTitleId = true, category = true, lastPlayedDateTime = true, playDuration = true, imageUrl = true, npCommunicationId = true,
    playCount = true, subscriptionService = true, subscription = true, service = true, npServiceName = true,
    trophyTitlePlatform = true, trophyTitleName = true, trophyTitleIconUrl = true }

function playstation.id(value)
    if type(value) == 'string' and #value <= 64 and value:match('^[A-Za-z0-9][A-Za-z0-9_%-]*$') then return value:upper() end
end

-- Accept complete, ordered time components only. A missing duration is not zero.
local function duration(s)
    if type(s) ~= 'string' or #s > 32 or s:sub(1, 1) ~= 'P' then return nil end
    local days = s:match('^P(%d+)D')
    local pos = days and #days + 3 or 2
    local total = (tonumber(days) or 0) * 86400.0
    if s:sub(pos, pos) == 'T' then
        if pos == #s then return nil end
        pos = pos + 1
        local time = 0.0
        for _, unit in ipairs({'H', 'M', 'S'}) do
            local digits = s:match('^(%d+)' .. unit, pos)
            if digits then pos = pos + #digits + 1 end
            time = time * 60 + (tonumber(digits) or 0)
        end
        total = total + time
    elseif not days then
        return nil
    end
    if pos == #s + 1 and total > 0 and total <= 3153600000 then return total end
end

local platform_names = {PS3 = 'PS3', PS4 = 'PS4', PS5 = 'PS5', PS5_NATIVE = 'PS5', PSVITA = 'Vita', VITA = 'Vita'}
local function platforms(value)
    if not text(value) then return nil end
    local result, seen = {}, {}
    for token in value:upper():gmatch('[^,]+') do
        local key = token:gsub('%s', ''):gsub('_GAME$', '')
        local platform = platform_names[key]
        if platform and not seen[platform] then
            result[#result + 1] = platform
            seen[platform] = true
        end
    end
    if #result > 0 then return result end
end

local function cover(url)
    if text(url) and url:match('^https://image%.api%.playstation%.com/[^%s\\#]+$')
        and not url:find('[^!-~]') then return url end
end

local function played_at(value)
    if not text(value) then return nil end
    local zone = value:match('^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d(.*)$')
    if not zone then return nil end
    zone = zone:gsub('^%.%d+', '')
    if zone == 'Z' or zone:match('^[+-]%d%d:%d%d$') then return value end
end

-- The kit skips unwanted JSON fields structurally (a quoted brace in a description is not a delimiter).
-- Both lists and the trophy links share the same per-call byte and request budgets.
local function fetch(job, url)
    if job.room <= 0 or job.calls <= 0 then return nil end
    job.calls = job.calls - 1
    local page, size = library.fetch(url, job.handle, KEEP, job.room)
    if not is_object(page) then return nil end
    job.room = job.room - size
    return page
end

local PAGE = 100
local function all_pages(job, url, field, key)
    local found, offset, seen, unreadable = { items = {} }, 0, {}, 0
    while true do
        local page = fetch(job, url .. 'limit=' .. PAGE .. '&offset=' .. offset)
        if not page then return found end
        local items, total = page[field], page.totalItemCount
        local moved = found.total and total and total ~= found.total
        if total ~= nil then
            if type(total) ~= 'number' or total < 0 or total % 1 ~= 0 then return found end
            found.total = math.max(total, found.total or 0)
        end
        if not is_list(items) then
            found.whole = items == nil and total == 0 and not moved and page.nextOffset == nil
            return found
        end
        local before = #found.items
        for _, item in ipairs(items) do
            local id = is_object(item) and playstation.id(item[key])
            if not id then
                unreadable = unreadable + 1
            elseif not seen[id] then
                seen[id] = true
                found.items[#found.items + 1] = item
            end
        end
        if moved then return found end
        -- Offsets can jump past the number of records. Only infer one when the server omits it.
        local following = page.nextOffset
        if following ~= nil then
            if type(following) ~= 'number' or following % 1 ~= 0 or following <= offset or following > 2147483647 then return found end
            offset = following
        else
            offset = offset + #items
            if (found.total and offset >= found.total) or (not found.total and #items < PAGE) then
                found.whole = not found.total or #found.items + unreadable >= found.total
                return found
            end
        end
        if #found.items == before then return found end
    end
end

local function link(sets, np, id, service)
    local previous = sets[np]
    if previous == false or (previous and previous.id ~= id) then
        sets[np] = false -- ambiguous: never give one title another title's progress
    else
        sets[np] = { id = id, service = service or (previous and previous.service) }
    end
end

local function played_rows(played)
    local rows, by_trophies, missing, counts = {}, {}, {}, {}
    for _, item in ipairs(played) do
        local id = is_object(item) and playstation.id(item.titleId)
        if id then
            local row = { name = text(item.name) or text(item.titleName) }
            row.platforms = platforms(item.platform) or platforms(item.category)
            row.last_activity = played_at(item.lastPlayedDateTime)
            row.playtime_baseline_s = duration(item.playDuration)
            row.cover_url = cover(item.imageUrl)
            if item.subscriptionService == 'PS_PLUS' or item.subscription == 'PS_PLUS' or item.service == 'PS_PLUS'
                or (is_object(item.subscription) and item.subscription.service == 'PS_PLUS') then
                row.more_features = { 'PS Plus' }
            end
            local count = item.playCount
            if type(count) == 'number' and count > 0 and count <= 2147483647 and count % 1 == 0 then
                counts[id] = count
            end
            rows[id] = row
            local np = playstation.id(item.npCommunicationId)
            if np then
                link(by_trophies, np, id, item.npServiceName)
            else
                missing[#missing + 1] = id
            end
        end
    end
    return rows, by_trophies, missing, counts
end

-- A played title may have several trophy sets. Only accept links for IDs in this request, not by position.
local function link_trophies(job, by_trophies, missing)
    for first = 1, #missing, 5 do
        local last = math.min(first + 4, #missing)
        local page = fetch(job, LINKS .. table.concat(missing, ',', first, last))
        if not page or not is_list(page.titles) then return false end
        local requested = {}
        for i = first, last do requested[missing[i]] = true end
        for _, title in ipairs(page.titles) do
            local id = is_object(title) and playstation.id(title.npTitleId)
            if requested[id] and is_list(title.trophyTitles) then
                for _, trophy in ipairs(title.trophyTitles) do
                    local np = is_object(trophy) and playstation.id(trophy.npCommunicationId)
                    if np then link(by_trophies, np, id, trophy.npServiceName) end
                end
            end
        end
    end
    return true
end

-- The trophies of a PS4 or PS5 game do not say which game of the first list they are, so those only complete
-- what that list has. Older consoles are only in this one. Titles are never compared: two versions share it.
local function add_trophies(rows, by_trophies, trophies)
    for _, item in ipairs(trophies) do
        local np = is_object(item) and playstation.id(item.npCommunicationId)
        if np then
            local set, on = by_trophies[np], platforms(item.trophyTitlePlatform) or {}
            if set == nil and on[1] and not table.concat(on, ' '):find('PS[45]') then
                set = { id = np }
                by_trophies[np], rows[np] = set, {}
            end
            if set then
                local row = rows[set.id]
                set.service = item.npServiceName or set.service
                set.platform = on[1]
                row.name = row.name or text(item.trophyTitleName)
                row.platforms = row.platforms or (on[1] and on) or nil
                row.cover_url = row.cover_url or cover(item.trophyTitleIconUrl)
            end
        end
    end
end

-- Both lists put together, and the picture of each game.
local function read_all(handle)
    local job = { handle = handle, room = 230000, calls = 100 }
    local played = all_pages(job, PLAYED, 'titles', 'titleId')
    local trophies = all_pages(job, TROPHIES, 'trophyTitles', 'npCommunicationId')
    local rows, by_trophies, missing, counts = played_rows(played.items)
    trophies.linked = #trophies.items == 0 or link_trophies(job, by_trophies, missing)
    add_trophies(rows, by_trophies, trophies.items)
    local covers = {}
    for id, row in pairs(rows) do
        covers[id], row.cover_url = row.cover_url, nil
    end
    return rows, covers, played, trophies, by_trophies, counts
end

-- The list ended before its end: he reads how far it got.
local function partial(list, what)
    local total = list.total and list.total > #list.items and caddy.encode(list.total) .. ' ' or ''
    return 'Se trajeron ' .. #list.items .. ' de tus ' .. total .. what .. ' de PlayStation, el resto sigue como estaba'
end

local KIND = 'Trofeos de PlayStation'
local pending
function playstation.games(handle)
    local rows, _, played, trophies, sets, counts = read_all(handle)
    if not played.whole then
        if #played.items > 0 or #trophies.items > 0 then return rows, partial(played, 'juegos') end
        return nil
    end
    -- These are Sony's counts, not local launches. There is no count field in a v1 proposal.
    if next(counts) then caddy.write('kv.set', { key = 'play_count', value = counts }) end
    if trophies.whole and trophies.linked then
        for np, set in pairs(sets) do
            if set then
                local row = rows[set.id]
                local platform = set.platform or (row.platforms and row.platforms[1])
                local ps5 = set.service == 'trophy2' or (not set.service and platform == 'PS5')
                pending[#pending + 1] = { id = set.id, np = np, service = ps5 and 'trophy2' or 'trophy' }
            end
        end
        table.sort(pending, function(a, b)
            local x, y = rows[a.id].last_activity or '', rows[b.id].last_activity or ''
            return x > y or (x == y and a.np < b.np)
        end)
        for i = #pending, 16, -1 do pending[i] = nil end
    end
    return rows
end

-- The hours and the picture of the one game he is on.
local function refresh(request)
    local id = library.own_id(playstation, request.game) or caddy.stop('Este juego no es de PlayStation')
    local handle = library.account(playstation) or caddy.stop(library.no_account(playstation))
    caddy.call('jobs.progress', { job_id = request.job_id, status = 'Buscando tus juegos de PlayStation' })
    local rows, covers, played, trophies = read_all(handle)
    if not rows[id] then
        caddy.stop(played.whole and trophies.whole and trophies.linked and 'Tu cuenta de PlayStation no tiene datos de este juego'
            or 'PlayStation no dio la lista de tus juegos, inténtalo más tarde')
    end
    local _, refusal = library.propose({ [id] = rows[id] })
    if refusal then caddy.stop('No se pudieron guardar tus juegos de PlayStation', refusal) end
    if covers[id] then
        local done, reason = caddy.write('media.import', { game_id = request.game_id, role = 'cover', url = covers[id] })
        if not done then caddy.stop('Las horas ya están, pero no se pudo traer la portada', reason) end
    end
    caddy.store('last', { at = request.generated_at, account = true })
    return { ok = true }
end
playstation.actions = { refresh = refresh }

function playstation.button()
    if (caddy.load('last') or {}).account then
        return caddy.button('playstation.refresh', 'Traer las horas y la portada')
    end
end

local TROPHY_FIELDS = { trophies = true, trophyId = true, trophyName = true, trophyDetail = true, trophyIconUrl = true,
    trophyHidden = true, earned = true, earnedDateTime = true, trophyEarnedRate = true, nextOffset = true }

local function trophy_id(item)
    local id = is_object(item) and tonumber(item.trophyId)
    if id and id >= 0 and id <= 2147483647 and id % 1 == 0 then return string.format('%.0f', id) end
end

local function trophy_pages(job, url)
    local rows, offset = {}, 0
    for _ = 1, 3 do
        local suffix = offset == 0 and '' or '&offset=' .. offset
        local page, size = library.fetch(url .. suffix, job.handle, TROPHY_FIELDS, job.room)
        if not is_object(page) or not is_list(page.trophies) then return nil end
        job.room = job.room - size
        for _, item in ipairs(page.trophies) do
            if trophy_id(item) then rows[#rows + 1] = item end
        end
        local after = page.nextOffset
        if after == nil then return rows end
        if type(after) ~= 'number' or after <= offset or after > 2147483647 or after % 1 ~= 0 or job.room <= 0 then return nil end
        offset = after
    end
end

local function save_trophies(handle, game_id, set)
    local path = 'npCommunicationIds/' .. set.np .. '/trophyGroups/all/trophies?npServiceName=' .. set.service
    local job = { handle = handle, room = 280000 }
    local definitions = trophy_pages(job, ROOT .. path)
    if not definitions or #definitions == 0 or job.room <= 0 then return false end
    local progress = trophy_pages(job, TROPHY_API .. path)
    if not progress then return false end
    local by_id, rows = {}, caddy.list()
    for _, item in ipairs(progress) do by_id[trophy_id(item)] = item end
    for _, item in ipairs(definitions) do
        local id = trophy_id(item)
        local state = by_id[id]
        if state and type(state.earned) == 'boolean' then
            local rate = tonumber(state.trophyEarnedRate)
            local row = { key = set.np .. ':' .. id, unlocked = state.earned,
                unlocked_at = state.earned and played_at(state.earnedDateTime) or nil,
                rarity_percent = rate and rate >= 0 and rate <= 100 and rate or nil }
            if type(item.trophyHidden) == 'boolean' then row.hidden = item.trophyHidden end
            if not row.hidden or state.earned then
                row.name, row.description = text(item.trophyName), text(item.trophyDetail)
                row.unlocked_icon = text(item.trophyIconUrl)
            end
            rows[#rows + 1] = row
        end
    end
    if #rows > 0 then
        return caddy.write('achievements.upsert', { game_id = game_id, provider = 'playstation', achievements = rows })
    end
    return true
end

-- A fresh Lua budget per set. Queue only the next step so a refusal or rate limit stops the run.
local function enqueue(sets)
    if #sets > 0 then
        caddy.write('jobs.enqueue', { kind = KIND, payload = { sets = sets, at = caddy.now() } })
    end
end

function job_run(raw)
    return caddy.answer(raw, function(request)
        local sets = request.kind == KIND and request.payload and request.payload.sets
        if not is_list(sets) or #sets == 0 or #sets > 15 then return { ok = true } end
        local set = table.remove(sets, 1)
        if not playstation.id(set.np) or not playstation.id(set.id)
            or (set.service ~= 'trophy' and set.service ~= 'trophy2') then return { ok = true } end
        local handle = library.account(playstation)
        if not handle then return { ok = true } end
        local page = caddy.call('games.query', { store_game_id = set.id, fields = { 'sources' }, include_hidden = true })
        for _, game in ipairs(page and page.games or {}) do
            if library.own_id(playstation, game) == set.id then
                if not save_trophies(handle, game.id, set) then return { ok = true } end
                break
            end
        end
        enqueue(sets)
        return { ok = true }
    end)
end

-- The kit proposes games in batches; excluded copies have no positional game_id. Resolve by source after commit.
local function with_trophies(run)
    return function(raw)
        pending = {}
        local result = run(raw)
        if #pending > 0 and caddy.decode(result).ok then enqueue(pending) end
        pending = nil
        return result
    end
end

local sync, act, view = library.plugin(playstation)
library_sync, action_invoke, ui_resolve = with_trophies(sync), with_trophies(act), view
