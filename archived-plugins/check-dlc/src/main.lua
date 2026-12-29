-- How many extras (DLC) the store sells for a game, and which are new since the last look.
-- For Steam's store people have measured 200 requests in five minutes; GOG publishes no limit.
caddy.service('La tienda', 1.5)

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

-- An answer that is not a list of extras must never pass for a game without them.
local function numbers(list)
    local out = caddy.list()
    if type(list) ~= 'table' or #list == 0 and caddy.encode(list) ~= '[]' then
        caddy.stop('la lista de extras ha llegado mal; se queda la que había')
    end
    for _, item in ipairs(list) do
        local id = type(item) == 'table' and item.id or item
        if type(id) ~= 'number' then
            caddy.stop('la lista de extras ha llegado mal; se queda la que había')
        end
        out[#out + 1] = string.format('%d', id)
    end
    return out
end

-- The numbers of the extras on sale.
local function extras(shop, id)
    if shop == 'Steam' then
        local body = caddy.fetch({ url = 'https://store.steampowered.com/api/appdetails?l=english&cc=US&appids=' .. id },
            { [id] = true, success = true, data = true, steam_appid = true, dlc = true })
        local record = body and body[id]
        if type(record) ~= 'table' or record.success ~= true or type(record.data) ~= 'table' then
            caddy.stop('Steam no tiene ficha de este juego; puede que ya no esté a la venta')
        elseif record.data.steam_appid ~= tonumber(id) then
            caddy.stop('Steam ha contestado con otro juego')
        end
        return numbers(record.data.dlc == nil and caddy.list() or record.data.dlc)
    end
    local product = caddy.fetch({ url = 'https://api.gog.com/products/' .. id .. '?locale=en-US' }, { dlcs = true, products = true, id = true })
        or caddy.stop('GOG ya no tiene ficha de este juego')
    if product.id ~= tonumber(id) then
        caddy.stop('GOG ha contestado con otro juego')
    end
    -- An empty list when there is none, else a record with the list inside.
    local dlcs = product.dlcs
    return numbers(type(dlcs) == 'table' and dlcs.products or dlcs)
end

local function known(game)
    local data, reason = caddy.recall(game, 'extras')
    return type(data) == 'table' and type(data.ids) == 'table' and data or nil, reason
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
    caddy.service(shop, 1.5)
    local before, reason = known(game)
    if reason then
        caddy.stop(caddy.explain(reason, 'PlayCaddy no ha podido mirar los extras que había la vez anterior; prueba otra vez'), reason)
    end
    local ids = extras(shop, id)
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
    caddy.remember(game, 'extras', { shop = shop, ids = ids, fresh = fresh, at = caddy.now() })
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
                return caddy.button('check-dlc.check', 'Comprobar qué extras vende ' .. shop)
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
            rows[#rows + 1] = { label = 'Última consulta', value = caddy.day(data.at) }
            return 'metadata-rows', { rows = rows }
        end,
        ['settings.check-dlc'] = caddy.totals,
    })
end
