local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object

local epic = {
    plugin = 'epic-library', store = 'epic', name = 'Epic Games', launcher = 'Epic Games Launcher', play = 'Jugar en Epic Games',
    files = { '*.item', 'LauncherInstalled.dat' },
}

local ENDPOINT = 'https://library-service.live.use1a.on.epicgames.com/library/api/public/items?includeMetadata=true&platform=Windows'
local PLAYTIME = 'https://library-service.live.use1a.on.epicgames.com/library/api/public/playtime/account/me/all'
local CATALOG = 'https://catalog-public-service-prod06.ol.epicgames.com/catalog/api/shared/namespace/'
local KEEP = { records = true, appName = true, title = true, metadata = true, responseMetadata = true, nextCursor = true,
    namespace = true, catalogItemId = true, sandboxType = true, buildVersion = true }

-- The AppName: what the launcher opens, and the id Playnite filed the same games under.
function epic.id(value)
    if type(value) == 'string' and #value <= 128 and value:match('^[a-zA-Z0-9][a-zA-Z0-9_.%-]*$') then return value end
end

function epic.address(id) return 'com.epicgames.launcher://apps/' .. id .. '?action=launch&silent=true' end

-- The kit keeps installed rows instead of their online counterparts. Enrich the winning rows of this call.
local installed
function epic.read(file, found)
    installed = found
    local item, name = caddy.decode(file.content), library.file_name(file.path)
    if not is_object(item) then return false end
    if name == 'launcherinstalled.dat' then
        if not is_list(item.InstallationList) then return false end
        for _, entry in ipairs(item.InstallationList) do
            local id = is_object(entry) and (epic.id(entry.AppName) or epic.id(entry.ArtifactId))
            -- A .item file knows more about the same game.
            if id and library.folder(entry.InstallLocation) and not found[id] then
                found[id] = library.installed(entry.DisplayName, entry.InstallLocation, entry.InstallSize)
            end
        end
        return true
    end
    local id, main = epic.id(item.AppName), library.text(item.MainGameAppName)
    if name:sub(-5) ~= '.item' or not id then return false end
    if item.bIsIncompleteInstall == true or (main and main ~= id) then return true end
    if not library.folder(item.InstallLocation) then return false end
    found[id] = library.installed(item.DisplayName, item.InstallLocation, item.InstallSize)
    return true
end

local function clean_title(value)
    if not library.text(value) then return nil end
    local title = value:gsub('™', ''):gsub('®', ''):gsub('^%s+', ''):gsub('%s+$', '')
    return library.text(title)
end

local function application(item)
    if item.mainGameItem ~= nil or not is_list(item.categories) then return false end
    local game = false
    for _, category in ipairs(item.categories) do
        local path = is_object(category) and category.path
        if path == 'plugins' or path == 'plugins/engine' or path == 'digitalextras' then return false end
        if path == 'games' or path == 'applications' then game = true end
    end
    return game
end

-- Keep the id order across pages. Several app names can share one catalog entry.
local function collect(item, groups, found)
    local app = is_object(item) and epic.id(item.appName)
    if not app then return end
    local namespace, id = epic.id(item.namespace), epic.id(item.catalogItemId)
    if namespace and namespace:lower() == 'ue' then return end
    if type(item.sandboxType) == 'string' and item.sandboxType:upper() == 'PRIVATE' then return end
    local meta = is_object(item.metadata) and item.metadata or {}
    local name = clean_title(item.title) or clean_title(meta.title)
    if not namespace or not id then
        -- Older responses have only an app name and optional title.
        found[app] = { name = name }
        return
    end
    local group = groups[namespace]
    if not group then
        group = { namespace = namespace, ids = {}, apps = {} }
        groups[namespace] = group
        groups[#groups + 1] = group
    end
    if not group.apps[id] then
        group.ids[#group.ids + 1] = id
        group.apps[id] = {}
    end
    group.apps[id][app] = { name = name }
end

-- One Lua call has a step limit. Bound both the bytes read and the number of small responses.
local function fetch(job, url, keep)
    if job.room <= 0 or job.calls <= 0 then return nil end
    job.calls = job.calls - 1
    local page, size = library.fetch(url, job.handle, keep, job.room)
    if not is_object(page) then return nil end
    job.room = job.room - size
    return page
end

local function pages(job, groups, found)
    local seen, url = {}, ENDPOINT
    while true do
        local page = fetch(job, url, KEEP)
        if not page or not is_list(page.records) then return false end
        for _, item in ipairs(page.records) do collect(item, groups, found) end
        local meta = page.responseMetadata
        if meta == nil then return true end
        if not is_object(meta) then return false end
        local cursor = meta.nextCursor
        if cursor == nil or cursor == '' then return true end
        if not library.text(cursor) or seen[cursor] then return false end
        seen[cursor] = true
        url = ENDPOINT .. '&cursor=' .. caddy.url_encode(cursor)
    end
end

local function enrich(job, group, found)
    local base = CATALOG .. group.namespace .. '/bulk/items?id='
    local complete = true
    for first = 1, #group.ids, 25 do
        local last = math.min(first + 24, #group.ids)
        local keep = { title = true, categories = true, path = true, mainGameItem = true }
        for i = first, last do keep[group.ids[i]] = true end
        local ids = table.concat(group.ids, '&id=', first, last)
        local items = fetch(job, base .. ids .. '&country=US&locale=en-US&includeMainGameDetails=true', keep)
        if not items then return nil end
        for i = first, last do
            local id = group.ids[i]
            local item = items[id]
            if not is_object(item) then
                complete = false
            elseif application(item) then
                local name = clean_title(item.title)
                for app, row in pairs(group.apps[id]) do
                    row.name = name or row.name
                    found[app] = row
                end
            end
        end
    end
    return complete
end

local function playtime(job, found)
    if job.calls <= 0 or job.room <= 0 then return end
    local stats = library.fetch(PLAYTIME, job.handle, { artifactId = true, totalTime = true }, job.room)
    if not is_list(stats) then return end
    for _, stat in ipairs(stats) do
        local id = is_object(stat) and epic.id(stat.artifactId)
        local game = id and (installed[id] or found[id])
        local seconds = game and stat.totalTime
        if type(seconds) == 'number' and seconds > 0 and seconds <= 3153600000 and seconds % 1 == 0 then
            game.playtime_baseline_s = math.max(game.playtime_baseline_s or 0, seconds)
        end
    end
end

function epic.games(handle)
    local job = { handle = handle, room = 550000, calls = 100 }
    local groups, found = {}, {}
    local complete = pages(job, groups, found)
    if not complete and #groups == 0 and not next(found) then return nil end
    for _, group in ipairs(groups) do
        local enriched = enrich(job, group, found)
        if not enriched then complete = false end
        -- A missing item is local to its batch; a refused request stops further traffic.
        if enriched == nil then break end
    end
    if not complete then return found, 'Puede faltar algún juego: Epic Games no dio la lista completa' end
    playtime(job, found)
    return found
end

local function with_inventory(run)
    return function(raw)
        installed = {}
        local result = run(raw)
        installed = nil
        return result
    end
end

-- Core probes the worker. Flags describe the adapter, not an active download.
epic.note = { label = 'Gestionar instalación', value = 'legendary (opcional) · Abrir en Epic si no está disponible' }
epic.actions = {
    manage = function(request)
        local id = library.own_id(epic, request.game)
        if not id then return { ok = false, error = 'Este juego no es de Epic' } end
        return { ok = true, store_game_id = id, fallback = 'Abrir en Epic',
            capabilities = { manage_installation = true, dlc = false, cloud_saves = true },
            message = 'Gestionar instalación: legendary (opcional) · Abrir en Epic' }
    end,
}

local sync, act, view = library.plugin(epic)
library_sync, action_invoke, ui_resolve = with_inventory(sync), with_inventory(act), view
