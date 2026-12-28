local library, is_object, text = caddy.library, caddy.is_object, caddy.library.text

local battlenet = {
    plugin = 'battlenet-library', store = 'battlenet', name = 'Battle.net', launcher = 'Battle.net', play = 'Jugar en Battle.net',
    files = { 'product.db', 'Agent/*.json' },
    note = { label = 'Juegos instalados en este PC', value = 'Por ahora PlayCaddy no puede leerlos' },
}

local ENDPOINT = 'https://account.battle.net/api/games'
local LOCAL_GROUPS = { 'products', 'productInstall', 'ProductInstall', 'product_install', 'installations', 'installs' }
local WEB_GROUPS = { 'games', 'gameAccounts', 'products' }
local KEEP = { games = true, gameAccounts = true, products = true, name = true, title = true, displayName = true, productName = true,
    productCode = true, ProductCode = true, product_code = true, product = true, code = true, uid = true }

-- The codes that Battle.net opens. Its other files use other names for some games, so a code that is not
-- here is left out: it could be a game that is already here.
local CODES = { pro = 'Pro', d3 = 'D3', fen = 'Fen', hero = 'Hero', s2 = 'S2', wow = 'WoW',
    wtcg = 'WTCG', s1 = 'S1', w3 = 'W3', osi = 'OSI', wow_classic = 'WoW_classic' }

function battlenet.id(value)
    if type(value) == 'string' and #value <= 32 and value:match('^[A-Za-z][A-Za-z0-9_]*$') then
        return CODES[value:lower()] or value
    end
end

function battlenet.address(id) return CODES[id:lower()] and 'battlenet://' .. CODES[id:lower()] end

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
    local code = item.productCode or item.ProductCode or item.product_code or item.product or item.code or item.uid
    return type(code) == 'string' and CODES[code:lower()]
end

-- The summary export is text; the Agent's own binary database cannot be read.
local function local_document(content)
    if content:find('^%s*[%[{]') then return (caddy.decode(content)) end
    local rows = caddy.list()
    for line in content:gmatch('[^\r\n]+') do
        local code, name, path = line:match('^([%w_]+)[|\t]([^|\t]*)[|\t]([^|\t]+)$')
        if not code then code, path = line:match('^([%w_]+)[=|\t]([^|\t]+)$') end
        if not code then return nil end
        rows[#rows + 1] = { productCode = code, name = name, installPath = path }
    end
    return rows
end

function battlenet.read(file, found)
    local items = records(local_document(file.content), LOCAL_GROUPS)
    for _, item in ipairs(items or {}) do
        local id = is_object(item) and identity(item)
        if id then
            local settings = is_object(item.settings) and item.settings or {}
            local name = found[id] and found[id].name or name_of(item)
            local place = library.folder(item.installPath or item.InstallPath or item.install_path or item.path
                or settings.installPath or settings.install_path)
            if place and item.installed ~= false and item.isInstalled ~= false then
                found[id] = library.installed(name, place, item.installSize)
            else
                found[id] = found[id] or {}
                found[id].name = name
            end
        end
    end
    return items ~= nil
end

function battlenet.games(handle)
    local items = records(library.fetch(ENDPOINT, handle, KEEP), WEB_GROUPS)
    if not items then return nil end
    local found = {}
    for _, item in ipairs(items) do
        local id = is_object(item) and identity(item)
        if id then found[id] = { name = name_of(item) } end
    end
    return found
end

library_sync, action_invoke, ui_resolve = library.plugin(battlenet)
