-- How many extras (DLC) the store sells for a game, and which are new since the last look.
caddy.service('La tienda')

local function shop_of(game)
    local app = caddy.store_id(game, 'steam-library')
    if app then
        return 'Steam', app
    end
    local product = caddy.store_id(game, 'gog-library')
    if product then
        return 'GOG', product
    end
    return nil
end

local function numbers(list)
    local out = caddy.list()
    for _, item in ipairs(type(list) == 'table' and list or {}) do
        local id = tonumber(type(item) == 'table' and item.id or item)
        out[#out + 1] = id and string.format('%d', id) or nil
    end
    return out
end

-- The numbers of the extras on sale.
local function extras(shop, id)
    if shop == 'Steam' then
        local body = caddy.fetch({ url = 'https://store.steampowered.com/api/appdetails?l=english&cc=US&appids=' .. id },
            { [id] = true, success = true, data = true, dlc = true })
        local record = body and body[id]
        if type(record) ~= 'table' or record.success ~= true or type(record.data) ~= 'table' then
            caddy.stop('Steam no tiene ficha de este juego; puede que ya no esté a la venta')
        end
        return numbers(record.data.dlc)
    end
    local product = caddy.fetch({ url = 'https://api.gog.com/products/' .. id .. '?locale=en-US' }, { dlcs = true, products = true, id = true })
        or caddy.stop('GOG ya no tiene ficha de este juego')
    return numbers(type(product.dlcs) == 'table' and product.dlcs.products)
end

local function key_of(game)
    return 'extras:' .. caddy.encode(game.id)
end

local function known(game)
    local data = game.id and caddy.load(key_of(game))
    return type(data) == 'table' and type(data.ids) == 'table' and data or nil
end

local function plural(count, one, many)
    return caddy.thousands(count) .. ' ' .. (count == 1 and one or many)
end

local function refresh(p)
    local game = caddy.game(p)
    local shop, id = shop_of(game)
    if not shop then
        caddy.stop('este juego no es de Steam ni de GOG, y las otras tiendas no enseñan sus extras')
    end
    caddy.service(shop)
    local ids, before = extras(shop, id), known(game)
    -- The first look has nothing to compare with, so nothing is new.
    local fresh = 0
    if before then
        local seen = {}
        for _, old in ipairs(before.ids) do
            seen[old] = true
        end
        for _, extra in ipairs(ids) do
            fresh = fresh + (seen[extra] and 0 or 1)
        end
    end
    caddy.store(key_of(game), { shop = shop, ids = ids, fresh = fresh, at = caddy.now() })
    return caddy.finish(game, #ids == 0 and shop .. ' no vende extras de este juego'
        or shop .. ' vende ' .. plural(#ids, 'extra', 'extras') .. (fresh > 0 and ', ' .. plural(fresh, 'nuevo', 'nuevos') or ''))
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            local shop = shop_of(game)
            if shop then
                return caddy.button('check-dlc.check', 'Mirar qué extras vende ' .. shop)
            end
        end,
        ['game.badges'] = function(game)
            local data = known(game)
            if data and (data.fresh or 0) > 0 then
                return 'badges', { badges = { { label = plural(data.fresh, 'extra nuevo', 'extras nuevos'), tone = 'accent' } } }
            end
        end,
        ['details.check-dlc'] = function(game)
            local data = known(game)
            if not data then
                return nil
            end
            local rows = { { label = 'Extras en ' .. data.shop, value = #data.ids > 0 and caddy.thousands(#data.ids) or 'Ninguno' } }
            if (data.fresh or 0) > 0 then
                rows[#rows + 1] = { label = 'Nuevos desde la vez anterior', value = caddy.thousands(data.fresh) }
            end
            rows[#rows + 1] = { label = 'Mirado el', value = caddy.day(data.at) }
            return 'metadata-rows', { rows = rows }
        end,
        ['settings.check-dlc'] = caddy.totals,
    })
end
