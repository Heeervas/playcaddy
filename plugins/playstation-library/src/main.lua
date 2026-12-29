local library, is_list, is_object, text = caddy.library, caddy.is_list, caddy.is_object, caddy.library.text

local playstation = { plugin = 'playstation-library', store = 'playstation', name = 'PlayStation' }

local PLAYED = 'https://m.np.playstation.com/api/gamelist/v2/users/me/titles?categories=ps4_game,ps5_native_game&'
local TROPHY_API = 'https://m.np.playstation.com/api/trophy/v1/users/me/'
local TROPHIES = TROPHY_API .. 'trophyTitles?'
local LINKS = TROPHY_API .. 'titles/trophyTitles?npTitleIds='
local KEEP = { titles = true, trophyTitles = true, totalItemCount = true, titleId = true, name = true, titleName = true, platform = true,
    nextOffset = true, npTitleId = true, category = true, lastPlayedDateTime = true, playDuration = true, imageUrl = true, npCommunicationId = true,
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
    if pos == #s + 1 and total <= 9007199254740991 then return total end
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

local function played_rows(played)
    local rows, by_trophies, missing = {}, {}, {}
    for _, item in ipairs(played) do
        local id = is_object(item) and playstation.id(item.titleId)
        if id then
            local row = { name = text(item.name) or text(item.titleName) }
            row.platforms = platforms(item.platform) or platforms(item.category)
            row.last_activity = played_at(item.lastPlayedDateTime)
            row.playtime_baseline_s = duration(item.playDuration)
            row.cover_url = cover(item.imageUrl)
            rows[id] = row
            local np = playstation.id(item.npCommunicationId)
            if np then
                by_trophies[np] = row
            else
                missing[#missing + 1] = id
            end
        end
    end
    return rows, by_trophies, missing
end

-- A played title may have several trophy sets. Only accept links for IDs in this request, not by position.
local function link_trophies(job, rows, by_trophies, missing)
    for first = 1, #missing, 5 do
        local last = math.min(first + 4, #missing)
        local page = fetch(job, LINKS .. table.concat(missing, ',', first, last))
        if not page or not is_list(page.titles) then return false end
        local requested = {}
        for i = first, last do requested[missing[i]] = rows[missing[i]] end
        for _, title in ipairs(page.titles) do
            local row = is_object(title) and requested[playstation.id(title.npTitleId)]
            if row and is_list(title.trophyTitles) then
                for _, trophy in ipairs(title.trophyTitles) do
                    local np = is_object(trophy) and playstation.id(trophy.npCommunicationId)
                    if np then by_trophies[np] = row end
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
            local row, on = by_trophies[np], platforms(item.trophyTitlePlatform) or {}
            if not row and on[1] and not table.concat(on, ' '):find('PS[45]') then
                row = {}
                rows[np] = row
            end
            if row then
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
    local rows, by_trophies, missing = played_rows(played.items)
    trophies.linked = #trophies.items == 0 or link_trophies(job, rows, by_trophies, missing)
    add_trophies(rows, by_trophies, trophies.items)
    local covers = {}
    for id, row in pairs(rows) do
        covers[id], row.cover_url = row.cover_url, nil
    end
    return rows, covers, played, trophies
end

-- The list ended before its end: he reads how far it got.
local function partial(list, what)
    local total = list.total and list.total > #list.items and caddy.encode(list.total) .. ' ' or ''
    return 'Se trajeron ' .. #list.items .. ' de tus ' .. total .. what .. ' de PlayStation, el resto sigue como estaba'
end

-- What came, and the sentence about what did not.
function playstation.games(handle)
    local rows, _, played, trophies = read_all(handle)
    if not played.whole and #played.items > 0 then return rows, partial(played, 'juegos') end
    if not trophies.whole and #trophies.items > 0 then return rows, partial(trophies, 'listas de trofeos') end
    if not played.whole then return nil end
    if not trophies.whole then
        return #played.items > 0 and rows or nil, 'Tus juegos de PlayStation ya están, pero faltan las listas de trofeos'
    end
    if not trophies.linked then return rows, 'No se pudieron relacionar todos tus juegos de PlayStation con sus trofeos' end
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

library_sync, action_invoke, ui_resolve = library.plugin(playstation)
