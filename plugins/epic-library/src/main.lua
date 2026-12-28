local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object

local epic = {
    plugin = 'epic-library', store = 'epic', name = 'Epic Games', launcher = 'Epic Games Launcher', play = 'Jugar en Epic Games',
    files = { '*.item', 'LauncherInstalled.dat' },
}

local ENDPOINT = 'https://library-service.live.use1a.on.epicgames.com/library/api/public/items?includeMetadata=true'
local KEEP = { records = true, appName = true, title = true, metadata = true }

-- The AppName: what the launcher opens, and the id Playnite filed the same games under.
function epic.id(value)
    if type(value) == 'string' and #value <= 128 and value:match('^[a-zA-Z0-9][a-zA-Z0-9_.%-]*$') then return value end
end

function epic.address(id) return 'com.epicgames.launcher://apps/' .. id .. '?action=launch&silent=true' end

function epic.read(file, found)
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

function epic.games(handle)
    local page = library.fetch(ENDPOINT, handle, KEEP)
    local items = is_object(page) and page.records
    if not is_list(items) then return nil end
    local found = {}
    for _, item in ipairs(items) do
        local id = is_object(item) and epic.id(item.appName)
        local meta = id and is_object(item.metadata) and item.metadata or {}
        if id then found[id] = { name = library.text(item.title) or library.text(meta.title) } end
    end
    return found
end

library_sync, action_invoke, ui_resolve = library.plugin(epic)
