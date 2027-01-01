-- GOG metadata. The store answers without a key.
-- It publishes no limit. When it wants a pause it says for how long, and the kit waits.
caddy.service('GOG', 1)

local function text_of(rows)
    local out = {}
    for _, row in ipairs(type(rows) == 'table' and rows or {}) do
        out[#out + 1] = type(row) == 'table' and row.name or row
    end
    return out
end

local CATALOG_KEEP = {
    products = true, id = true, title = true, productType = true, releaseDate = true, developers = true,
    publishers = true, genres = true, name = true, coverVertical = true, galaxyBackgroundImage = true, logo = true,
}

local function catalog(title)
    local body = caddy.fetch({ url = 'https://catalog.gog.com/v1/catalog?limit=10&page=1&productType=in:game,pack&query=like:'
        .. caddy.url_encode(title) }, CATALOG_KEEP)
    local rows = {}
    if body and not caddy.is_list(body.products) then
        caddy.stop('GOG ha contestado algo que no se entiende')
    end
    for _, item in ipairs(body and body.products or {}) do
        local id = string.match(tostring(item.id), '^%d+$')
        if not id then caddy.stop('GOG ha contestado algo que no se entiende') end
        rows[#rows + 1] = { id = id, name = item.title, dates = { item.releaseDate }, item = item,
            link = 'https://www.gogdb.org/product/' .. id }
    end
    return rows
end

local PRODUCT_KEEP = {
    id = true, title = true, release_date = true, links = true, product_card = true, images = true, background = true,
    description = true, full = true, lead = true,
}

local function empty(game, name)
    return type(game[name]) ~= 'table' or #game[name] == 0
end

local function needs_art(game, request)
    if request.refresh_eligible then return true end
    local row = caddy.find_game(game.id, { 'id', 'media' })
    local missing = { cover = true, background = true, logo = true }
    for _, file in ipairs(row and row.media or {}) do
        missing[file.role] = nil
    end
    return next(missing) ~= nil
end

local function picture(url)
    if type(url) ~= 'string' or url:find('[%s%c#\\]') then return nil end
    url = url:gsub('^//', 'https://')
    if url:match('^https://images%.gog%-statics%.com/[^/]') or url:match('^https://images%-[1-4]%.gog%-statics%.com/[^/]') then
        return url
    end
end

local function linked_product(game)
    return caddy.linked(game, '^https?://www%.gogdb%.org/product/(%d+)')
end

local function lookup(game, p, searching)
    local id = caddy.store_id(game, 'gog-library')
    local link = not id and linked_product(game)
    local item
    local searched = not id and not link
    if searched then
        if not caddy.metadata.on_pc(game) then
            caddy.skip('not_applicable', 'GOG solo tiene juegos de PC, y este es de otra plataforma')
        end
        local row = caddy.metadata.choose(game, catalog)
        id, item = row.id, row.item
    end
    local product = caddy.fetch({ url = 'https://api.gog.com/products/' .. (id or link) .. '?expand=description&locale=en-US' }, PRODUCT_KEEP)
    if not product then
        caddy.skip('no_match', 'GOG ya no tiene ficha de este juego')
    elseif product.id ~= tonumber(id or link) then
        caddy.stop('GOG ha contestado con otro juego')
    elseif link or searched then
        -- GOG says nothing of consoles, so a link in the copy for one is no mistake.
        caddy.metadata.check_title(game, { name = product.title, dates = { product.release_date, item and item.releaseDate } }, searched)
    end
    -- The catalogue also has the vertical cover, Galaxy background and full logo.
    if not item and (searching or empty(game, 'developers') or empty(game, 'publishers') or empty(game, 'genres') or needs_art(game, p)) then
        for _, row in ipairs(catalog(product.title)) do
            if row.id == (id or link) then
                item = row.item
                break
            end
        end
    end
    item = item or {}
    return product, item
end

function media_search(raw)
    return caddy.media_search(raw, function(p, wanted, emit)
        if not (wanted.cover or wanted.background or wanted.logo) then return end
        local product, item = lookup(caddy.game(p), p, true)
        local function offer(role, url)
            emit({ role = role, url = picture(url), source = 'gog-metadata', style = 'official' })
        end
        offer('cover', item.coverVertical)
        offer('background', item.galaxyBackgroundImage)
        offer('background', type(product.images) == 'table' and product.images.background)
        offer('logo', item.logo)
    end)
end

local function refresh(p)
    local game = caddy.game(p)
    local product, item = lookup(game, p)
    local texts = type(product.description) == 'table' and product.description or {}
    local page = type(product.links) == 'table' and product.links.product_card
    local background = type(product.images) == 'table' and product.images.background
    return caddy.metadata.complete(game, {
        description = caddy.list({ texts.full or '', texts.lead }), release_date = caddy.metadata.date(product.release_date or item.releaseDate),
        developers = text_of(item.developers), publishers = text_of(item.publishers), genres = text_of(item.genres),
        links = page and { { name = 'GOG', url = page } } or nil,
        pictures = {
            cover = picture(item.coverVertical), background = picture(item.galaxyBackgroundImage) or picture(background),
            logo = picture(item.logo),
        },
    })
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end

local function owned_id(game)
    local id = caddy.store_id(game, 'gog-library')
    -- The public product response uses numbers, so compare only exact integers.
    if id and #id <= 16 and id:sub(1, 1) ~= '0' and tonumber(id) <= 9007199254740991 then return id end
end

-- Store-specific history: a changed store ID starts a new baseline, not a sale.
local function known_extras(game, id)
    local data, reason = caddy.recall(game, 'extras')
    if reason then return nil, reason end
    if caddy.is_object(data) and data.product == id and caddy.is_list(data.ids) then return data end
end

local function count(n, one, many)
    return caddy.thousands(n) .. ' ' .. (n == 1 and one or many)
end

local function check_dlc(game, id)
    local before, reason = known_extras(game, id)
    if reason then caddy.stop(caddy.explain(reason, 'No se ha podido leer la lista anterior de extras'), reason) end
    local product = caddy.fetch({ url = 'https://api.gog.com/products/' .. id .. '?locale=en-US' },
        { dlcs = true, products = true, id = true }) or caddy.stop('GOG ya no tiene ficha de este juego')
    if product.id ~= tonumber(id) then caddy.stop('GOG ha contestado con otro juego') end
    local list = product.dlcs
    if caddy.is_object(list) then list = list.products end
    local invalid = 'La lista de extras ha llegado mal; se queda la que había'
    if not caddy.is_list(list) then caddy.stop(invalid) end
    local ids, seen, fresh = caddy.list(), {}, 0
    if before then
        for _, old in ipairs(before.ids) do seen[old] = true end
    end
    for _, item in ipairs(list) do
        local number = caddy.is_object(item) and item.id or item
        if type(number) ~= 'number' or number <= 0 or number > 9007199254740991 or number % 1 ~= 0 then
            caddy.stop(invalid)
        end
        local extra = string.format('%.0f', number)
        ids[#ids + 1] = extra
        if before and not seen[extra] then fresh = fresh + 1 end
    end
    caddy.remember(game, 'extras', { shop = 'GOG', product = id, ids = ids, fresh = fresh, at = caddy.now() })
    if #ids == 0 then return caddy.finish(game, 'GOG no vende extras de este juego') end
    local line = 'GOG vende ' .. count(#ids, 'extra', 'extras')
    if fresh > 0 then line = line .. ', ' .. count(fresh, 'nuevo', 'nuevos') end
    return caddy.finish(game, line)
end

local function dlc_rows(game)
    local id = owned_id(game)
    local data = id and known_extras(game, id)
    if not data then return end
    local rows = { { label = 'Extras en GOG', value = #data.ids > 0 and caddy.thousands(#data.ids) or 'Ninguno' } }
    if data.fresh > 0 then
        rows[#rows + 1] = { label = 'Nuevos desde la vez anterior', value = caddy.thousands(data.fresh) }
    end
    rows[#rows + 1] = { label = 'Última consulta', value = caddy.day(data.at) }
    return 'metadata-rows', { rows = rows }
end

local function invoke(p)
    if p.action_id == 'gog-metadata.refresh' then return refresh(p) end
    local game = caddy.game(p)
    local id = owned_id(game) or caddy.stop('Este juego no es de tu biblioteca de GOG')
    if p.action_id == 'gog-metadata.dlc' then return check_dlc(game, id) end
    caddy.stop('Acción desconocida')
end

function action_invoke(raw) return caddy.answer(raw, invoke) end
job_run = metadata_resolve

local function actions(game)
    local owned = owned_id(game)
    if not owned and not (game.name and (caddy.metadata.on_pc(game) or linked_product(game))) then return end
    local buttons = { { id = 'gog-metadata.refresh', label = 'Traer los datos de GOG' } }
    if owned then
        buttons[#buttons + 1] = { id = 'gog-metadata.dlc', label = 'Comprobar qué extras vende GOG' }
    end
    return 'actions', { actions = buttons }
end

local function badges(game)
    local id = owned_id(game)
    if not id then return end
    local data = known_extras(game, id)
    if data and data.fresh > 0 then
        local badge = { label = count(data.fresh, 'extra nuevo', 'extras nuevos'), tone = 'accent' }
        return 'badges', { badges = { badge } }
    end
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = actions,
        ['game.badges'] = badges,
        ['details.check-dlc'] = dlc_rows,
        ['settings.gog-metadata'] = caddy.totals,
    })
end
