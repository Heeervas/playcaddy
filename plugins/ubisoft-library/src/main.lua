local library, is_object, text = caddy.library, caddy.is_object, caddy.library.text

local ubisoft = {
    plugin = 'ubisoft-library', store = 'ubisoft', name = 'Ubisoft Connect', launcher = 'Ubisoft Connect', play = 'Jugar en Ubisoft Connect',
    files = { 'installed.json' }, -- the app makes it from the registry of Windows
}

local ENDPOINT = 'https://public-ubiservices.ubi.com/v1/profiles/me/games'
local WEB_GROUPS = { 'games', 'ownedGames', 'products' }
local KEEP = { games = true, ownedGames = true, products = true, name = true, title = true, displayName = true, productName = true,
    launchId = true, launch_id = true, uplayId = true, launchGameId = true, gameId = true, id = true }

-- The number that Ubisoft Connect launches, and the one Playnite filed the same games under.
function ubisoft.id(value)
    if type(value) == 'number' and value > 0 and value <= 9007199254740991 and value % 1 == 0 then return ('%.0f'):format(value) end
    if type(value) == 'string' and #value <= 20 and value:match('^[1-9]%d*$') then return value end
end

function ubisoft.address(id) return 'uplay://launch/' .. id .. '/0' end

function ubisoft.read(file, found)
    local rows = caddy.decode(file.content)
    if not caddy.is_list(rows) then return false end
    for _, row in ipairs(rows) do
        local id = is_object(row) and ubisoft.id(row.id)
        if id then found[id] = library.installed(row.name, row.path) end
    end
    return true
end

-- The records of a document: a list, one of the known members or the document itself.
local function records(document, groups)
    if caddy.is_list(document) then return document end
    if not is_object(document) then return nil end
    local out, found = {}, false
    for _, group in ipairs(groups) do
        if caddy.is_list(document[group]) then
            found = true
            for _, item in ipairs(document[group]) do out[#out + 1] = item end
        end
    end
    return found and out or { document }
end

local function name_of(item)
    return text(item.name) or text(item.title) or text(item.displayName) or text(item.productName)
end

local function identity(item)
    return ubisoft.id(item.launchId or item.launch_id or item.uplayId or item.launchGameId or item.gameId or item.id)
end

-- A space without a number is left out: it could be a game that is already here under its number.
function ubisoft.games(handle)
    local items = records(library.fetch(ENDPOINT, handle, KEEP), WEB_GROUPS)
    if not items then return nil end
    local found = {}
    for _, item in ipairs(items) do
        local id = is_object(item) and identity(item)
        if id then found[id] = { name = name_of(item) } end
    end
    return found
end

library_sync, action_invoke, ui_resolve = library.plugin(ubisoft)
