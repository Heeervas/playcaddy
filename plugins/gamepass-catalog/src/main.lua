caddy.service('Game Pass')

-- Microsoft's lists for PC: the first says what is included, the other two add to it.
local URL = 'https://catalog.gamepass.com/sigls/v2?language=es-ES&market=ES&id='
local PC = '609d944c-d395-4c0a-9ea4-e9f39b52c1ad'
local LEAVING = 'cc7fc951-d00f-410e-9e02-5e4628e04163'
local EA = '1d33fbb9-b895-4732-a8ca-a55c8b99fa2c'

local function valid_product(id)
    return type(id) == 'string' and #id == 12 and not id:find('[^A-Z0-9]')
end

local function catalog(id)
    local rows, ids = caddy.fetch({url = URL .. id}, {id = true, siglId = true}), {}
    for i, row in ipairs(caddy.is_list(rows) and rows or {{}}) do
        if caddy.is_object(row) and valid_product(row.id) then
            ids[#ids + 1] = row.id
        elseif i ~= 1 or not caddy.is_object(row) or row.siglId ~= id then
            -- Only the first row may be something else: it describes the list.
            caddy.stop('El catálogo de Game Pass llegó con un formato que no se entiende')
        end
    end
    return ids
end

local function pack(ids) return ',' .. table.concat(ids, ',') .. ',' end
local function contains(ids, id) return type(ids) == 'string' and ids:find(',' .. id .. ',', 1, true) ~= nil end

-- One value takes the place of the whole catalog, and only when all three lists were read.
local function refresh(request)
    local included, leaving, ea = catalog(PC), catalog(LEAVING), catalog(EA)
    if #included == 0 then caddy.stop('El catálogo de Game Pass llegó vacío, inténtalo más tarde') end
    caddy.store('catalog', {at = request.generated_at, count = #included, leaving_count = #leaving,
        included = pack(included), leaving = pack(leaving), ea = pack(ea)})
    return {ok = true, count = #included}
end

function library_sync(raw) return caddy.answer(raw, refresh) end
function action_invoke(raw)
    return caddy.answer(raw, function(request)
        if request.action_id ~= 'gamepass-catalog.refresh' then caddy.stop('Game Pass no conoce esa acción') end
        return refresh(request)
    end)
end

-- The catalog knows a game by its product. Playnite wrote it only in the games of the cloud library, as
-- "XCloudGame__9NBLGGH4R315"; the ones of a PC carry their package name, and titles are never compared.
local function product(game)
    for _, source in ipairs(caddy.is_list(game.sources) and game.sources or {}) do
        local id = tostring(source.store_game_id):upper():gsub('^XCLOUDGAME__', '')
        if source.plugin_id:find('^xbox%-') and valid_product(id) then return id end
    end
end

-- The stored catalog and the product of the game, when it is in it.
local function included(game)
    local id = product(game)
    local stored = id and caddy.load('catalog')
    if stored and contains(stored.included, id) then return stored, id end
end

local function badges(game)
    local stored, id = included(game)
    if not stored then return nil end
    local out = {{label = 'Game Pass', tone = 'accent'}}
    if contains(stored.leaving, id) then out[2] = {label = 'Se va pronto de Game Pass', tone = 'warning'} end
    return 'badges', {badges = out}
end

local function details(game)
    local stored, id = included(game)
    if not stored then return nil end
    local rows = {{label = 'PC Game Pass', value = contains(stored.leaving, id) and 'Incluido, pero se va pronto' or 'Incluido'}}
    if contains(stored.ea, id) then rows[2] = {label = 'Llega con', value = 'EA Play'} end
    return 'metadata-rows', {rows = rows}
end

local function settings()
    local stored = caddy.load('catalog')
    local rows = {{label = 'Última actualización del catálogo', value = stored and caddy.day(stored.at) or 'Nunca'}}
    if stored then
        rows[2] = {label = 'Juegos incluidos en PC Game Pass', value = tostring(stored.count)}
        rows[3] = {label = 'Se van pronto', value = tostring(stored.leaving_count)}
    end
    return 'metadata-rows', {rows = rows}
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['settings.gamepass-catalog'] = settings,
        ['game.context_actions'] = function() return caddy.button('gamepass-catalog.refresh', 'Actualizar el catálogo de Game Pass') end,
        ['game.badges'] = badges,
        ['details.details'] = details,
    })
end
