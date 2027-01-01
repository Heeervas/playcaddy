-- What a Steam game costs now and the least it has cost, from GG.deals. The app adds the owner's key.
-- We have not found its limit written; when it wants a pause, the kit waits.
caddy.service('GG.deals', 1)

local KEEP = {
    success = true, data = true, url = true, prices = true, currentRetail = true, currentKeyshops = true,
    historicalRetail = true, historicalKeyshops = true, currency = true,
}

local function app_of(game)
    return caddy.store_id(game, 'steam-library') or caddy.linked(game, '^https?://store%.steampowered%.com/app/(%d+)')
end

-- Whole cents. Zero is a price: the game is free.
local function cents(price)
    price = tonumber(price)
    return price and price >= 0 and price < 100000 and math.floor(price * 100 + 0.5) or nil
end

local function money(amount, currency)
    if amount == 0 then
        return 'Gratis'
    end
    return string.format('%s,%02d %s', caddy.thousands(math.floor(amount / 100)), amount % 100, currency == 'EUR' and '€' or currency)
end

local function refresh(p)
    local game = caddy.game(p)
    local app = app_of(game) or caddy.stop('este juego no es de tu biblioteca de Steam ni tiene un enlace a su página de Steam')
    local keep = { [app] = true }
    for name in pairs(KEEP) do
        keep[name] = true
    end
    local body = caddy.fetch({
        url = 'https://api.gg.deals/v1/prices/by-steam-app-id/?region=es&ids=' .. app, auth_handle = caddy.key('gg-deals'),
    }, keep)
    local found = body and type(body.data) == 'table' and body.data[app]
    local prices = type(found) == 'table' and type(found.prices) == 'table' and found.prices
    if not prices then
        caddy.stop('GG.deals no sigue el precio de este juego')
    end
    local price = {
        currency = prices.currency or 'EUR', at = caddy.now(), url = found.url,
        shops = cents(prices.currentRetail), keys = cents(prices.currentKeyshops),
        shops_low = cents(prices.historicalRetail), keys_low = cents(prices.historicalKeyshops),
    }
    local now = price.shops or price.keys
    if not now and not price.shops_low and not price.keys_low then
        caddy.stop('GG.deals no tiene ahora ningún precio de este juego')
    end
    caddy.store('price:' .. app, price)
    return caddy.finish(game, now and 'GG.deals: cuesta ' .. money(now, price.currency) or 'GG.deals: ahora no se vende')
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

local function known(game)
    local app = app_of(game)
    local price = app and caddy.load('price:' .. app)
    return type(price) == 'table' and price.currency and price or nil
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if app_of(game) then
                return caddy.button('gg-deals.refresh', 'Mirar cuánto cuesta en GG.deals')
            end
        end,
        ['game.badges'] = function(game)
            local price = known(game)
            local now = price and (price.shops or price.keys)
            if now then
                return 'badges', { badges = { { label = money(now, price.currency) } } }
            end
        end,
        ['details.details'] = function(game)
            local price = known(game)
            if not price then
                return nil
            end
            local rows = {}
            for _, line in ipairs({
                { 'Precio en tiendas oficiales', price.shops }, { 'El más bajo en tiendas oficiales', price.shops_low },
                { 'Precio en tiendas de claves', price.keys }, { 'El más bajo en tiendas de claves', price.keys_low },
            }) do
                if line[2] then
                    rows[#rows + 1] = { label = line[1], value = money(line[2], price.currency) }
                end
            end
            rows[#rows + 1] = { label = 'Precios del', value = caddy.day(price.at) }
            return 'metadata-rows', { rows = rows }
        end,
        ['settings.gg-deals'] = caddy.totals,
    })
end
