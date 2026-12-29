local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object

local gog = {
    plugin = 'gog-library', store = 'gog', name = 'GOG', launcher = 'GOG Galaxy', play = 'Abrir en GOG Galaxy',
    files = { 'goggame-*.info' },
    always = true, -- the page of a game opens whether it is on this PC or not
}

local RELEASES = 'https://galaxy-library.gog.com/users/me/releases'
local PRODUCTS = 'https://api.gog.com/products/'
local KEEP = { client_id = true, clientId = true, items = true, platform_id = true, external_id = true, title = true, next_page_token = true }

function gog.id(value)
    if type(value) == 'number' and value > 0 and value <= 9007199254740991 and value % 1 == 0 then return ('%.0f'):format(value) end
    if type(value) == 'string' and #value <= 20 and value:match('^[1-9]%d*$') then return value end
end

-- Only use explicit Galaxy client ids. A product id is not evidence of a matching client.
local clients
local function remember_client(id, item)
    local client = gog.id(item.client_id) or gog.id(item.clientId)
    if client then
        if clients[id] == nil then clients[id] = client end
        if clients[id] ~= client then clients[id] = false end
    end
end

-- Galaxy has no address that starts a game, only the one of its page.
function gog.address(id) return 'goggalaxy://openGameView/' .. id end

function gog.read(file, found)
    local id, info = library.file_name(file.path):match('^goggame%-(%d+)%.info$'), caddy.decode(file.content)
    if not id or not is_object(info) or gog.id(info.gameId) ~= id then return false end
    -- An extra has its own file beside the one of its game.
    local root = gog.id(info.rootGameId)
    if not root or root == id then
        found[id] = library.installed(info.name, file.path:match('^(.*)[/\\]'), info.installSize)
        remember_client(id, info)
    end
    return true
end

-- Count both release pages and product lookups against one Lua call's limits.
local function fetch(job, url, keep)
    if job.calls <= 0 or job.room <= 0 then return nil end
    job.calls = job.calls - 1
    -- Unlike library.fetch, keep the status: a delisted product must not block later titles.
    local reply = caddy.call('http.request', { url = url, auth_handle = job.handle,
        timeout_ms = job.timeout or 10000, max_response_bytes = math.min(job.room, 900000) })
    if not reply or type(reply.body) ~= 'string' then
        job.room = 0
        return nil
    end
    job.room = job.room - #reply.body
    if reply.status_code == 404 then return nil, 'not_found' end
    if reply.status_code ~= 200 then
        job.calls = 0
        return nil
    end
    local page = caddy.decode(reply.body, keep)
    if is_object(page) or is_list(page) then return page end
end

-- A page can contain only games from linked accounts. Only the cursor decides whether to continue.
local function releases(job, found, ids)
    local url, seen = RELEASES, {}
    while true do
        local page = fetch(job, url, KEEP)
        if not page or not is_list(page.items) then return false end
        for _, item in ipairs(page.items) do
            local id = is_object(item) and item.platform_id == 'gog' and gog.id(item.external_id)
            if id then
                if not found[id] then
                    ids[#ids + 1] = id
                    found[id] = {}
                end
                remember_client(id, item)
                found[id].name = found[id].name or library.text(item.title)
            end
        end
        local token = page.next_page_token
        if token == nil or token == '' then return true end
        if not library.text(token) or seen[token] then return false end
        seen[token] = true
        url = RELEASES .. '?page_token=' .. caddy.url_encode(token)
    end
end

-- Cache public product metadata, not ownership or cursors. The next sync can spend its budget on new IDs.
local function product_title(job, id)
    local key = 'title.en-US.' .. id
    local cached = caddy.load(key)
    if is_object(cached) then
        remember_client(id, cached)
        cached = cached.title
    end
    if library.text(cached) then return cached end
    local product, reason = fetch(job, PRODUCTS .. id .. '?locale=en-US', { title = true, id = true, client_id = true, clientId = true })
    if not product then return nil, reason end
    if not is_object(product) or (product.id ~= nil and gog.id(product.id) ~= id) then return nil end
    remember_client(id, product)
    local title = library.text(product.title)
    if title then
        local value = clients[id] and { title = title, client_id = clients[id] } or title
        caddy.write('kv.set', { key = key, value = value })
    end
    return title
end

local pending
function gog.games(handle)
    local job = { handle = handle, room = 4000000, calls = 100 }
    local found, ids = {}, {}
    local complete = releases(job, found, ids)
    if not complete and #ids == 0 then return nil end
    for _, id in ipairs(ids) do
        local game = found[id]
        if not game.name then
            local reason
            game.name, reason = product_title(job, id)
            if not game.name then
                found[id] = nil
                if reason ~= 'not_found' then complete = false end
            end
        end
    end
    if not complete then return found, 'Puede faltar algún juego: no se pudo completar la sincronización de GOG' end
    for _, id in ipairs(ids) do
        if found[id] and clients[id] then pending[#pending + 1] = { id = id, client = clients[id] } end
        if #pending == 15 then break end
    end
    return found
end

local KIND = 'Logros de GOG'
local function achievement(item)
    if not is_object(item) then return nil end
    local key = library.text(item.achievement_key or item.achievementKey or item.AchievementKey)
    if not key then return nil end
    local date = library.text(item.date_unlocked or item.dateUnlocked or item.DateUnlocked)
    local rate = tonumber(item.rarity or item.Rarity)
    local visible = item.visible
    if visible == nil then visible = item.Visible end
    local row = { key = key, name = library.text(item.name or item.Name), description = library.text(item.description or item.Description),
        unlocked_icon = library.text(item.image_url_unlocked or item.imageUrlUnlocked or item.ImageUrlUnlocked),
        locked_icon = library.text(item.image_url_locked or item.imageUrlLocked or item.ImageUrlLocked),
        rarity_percent = rate and rate >= 0 and rate <= 100 and rate or nil }
    if type(visible) == 'boolean' then row.hidden = not visible end
    if date and date:match('^20%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d') then
        row.unlocked, row.unlocked_at = true, date
    end
    return row
end

local function achievements(job, title)
    local page = caddy.call('games.query', { store_game_id = title.id, fields = { 'sources' }, include_hidden = true })
    for _, game in ipairs(page and page.games or {}) do
        if library.own_id(gog, game) == title.id then
            local url = 'https://gameplay.gog.com/clients/' .. title.client .. '/users/me/achievements'
            local body = fetch(job, url)
            local items = is_list(body) and body or body and (body.items or body.achievements or body.Items)
            if not is_list(items) then return end
            local rows = caddy.list()
            for _, item in ipairs(items) do rows[#rows + 1] = achievement(item) end
            if #rows > 0 then
                caddy.write('achievements.upsert', { game_id = game.id, provider = 'gog', achievements = rows })
            end
            return
        end
    end
end

function job_run(raw)
    return caddy.answer(raw, function(request)
        local titles = request.kind == KIND and request.payload and request.payload.titles
        if not is_list(titles) or #titles > 15 then return { ok = true } end
        local job = { handle = library.account(gog), calls = 15, room = 280000, timeout = 3000 }
        for _, title in ipairs(titles) do
            if not job.handle or job.calls <= 0 or job.room <= 0 then break end
            if gog.id(title.client) and gog.id(title.id) then achievements(job, title) end
        end
        return { ok = true }
    end)
end

-- Release discovery and title lookups get their full budget before optional work starts.
local function with_clients(run)
    return function(raw)
        clients, pending = {}, {}
        local result = run(raw)
        if #pending > 0 and caddy.decode(result).ok then
            caddy.write('jobs.enqueue', { kind = KIND, payload = { titles = pending, at = caddy.now() } })
        end
        clients, pending = nil, nil
        return result
    end
end

-- Core probes the worker. Flags describe the adapter, not an active download.
gog.note = { label = 'Gestionar instalación', value = 'gogdl (opcional) · Abrir en GOG si no está disponible' }
gog.actions = {
    manage = function(request)
        local id = library.own_id(gog, request.game)
        if not id then return { ok = false, error = 'Este juego no es de GOG' } end
        return { ok = true, store_game_id = id, fallback = 'Abrir en GOG',
            capabilities = { manage_installation = true, dlc = true, cloud_saves = false },
            message = 'Gestionar instalación: gogdl (opcional) · Abrir en GOG' }
    end,
}

local sync, act, view = library.plugin(gog)
library_sync, action_invoke, ui_resolve = with_clients(sync), with_clients(act), view
