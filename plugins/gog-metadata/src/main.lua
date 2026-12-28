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
    publishers = true, genres = true, name = true,
}

local function catalog(title)
    local body = caddy.fetch({ url = 'https://catalog.gog.com/v1/catalog?limit=10&page=1&productType=in:game,pack&query=like:'
        .. caddy.url_encode(title) }, CATALOG_KEEP)
    local rows = {}
    for _, item in ipairs(body and type(body.products) == 'table' and body.products or {}) do
        local id = string.match(tostring(item.id), '^%d+$')
        if id then
            rows[#rows + 1] = { id = id, name = item.title, dates = { item.releaseDate }, item = item }
        end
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

local function linked_product(game)
    return caddy.linked(game, '^https?://www%.gogdb%.org/product/(%d+)')
end

local function refresh(p)
    local game = caddy.game(p)
    local id = caddy.store_id(game, 'gog-library')
    local link = not id and linked_product(game)
    local item
    local searched = not id and not link
    if searched then
        if not caddy.metadata.on_pc(game) then
            caddy.stop('GOG solo tiene juegos de PC, y este es de otra plataforma')
        end
        local row = caddy.metadata.choose(game, catalog(game.name))
        id, item = row.id, row.item
    end
    local product = caddy.fetch({ url = 'https://api.gog.com/products/' .. (id or link) .. '?expand=description&locale=en-US' }, PRODUCT_KEEP)
    if not product then
        caddy.stop('GOG ya no tiene ficha de este juego')
    elseif product.id ~= tonumber(id or link) then
        caddy.stop('GOG ha contestado con otro juego')
    elseif link or searched then
        -- GOG says nothing of consoles, so a link in the copy for one is no mistake.
        caddy.metadata.check_title(game, { name = product.title, dates = { product.release_date or item and item.releaseDate } }, searched)
    end
    -- Only the catalogue knows the studio and the genres.
    if not item and (empty(game, 'developers') or empty(game, 'publishers') or empty(game, 'genres')) then
        for _, row in ipairs(catalog(product.title)) do
            if row.id == (id or link) then
                item = row.item
            end
        end
    end
    item = item or {}
    local texts = type(product.description) == 'table' and product.description or {}
    local page = type(product.links) == 'table' and product.links.product_card
    local background = type(product.images) == 'table' and product.images.background
    return caddy.metadata.complete(game, {
        description = caddy.list({ texts.full or '', texts.lead }), release_date = caddy.metadata.date(product.release_date or item.releaseDate),
        developers = text_of(item.developers), publishers = text_of(item.publishers), genres = text_of(item.genres),
        links = page and { { name = 'GOG', url = page } } or nil,
        pictures = { background = background and background:gsub('^//', 'https://') or nil },
    })
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if game.name and (caddy.metadata.on_pc(game) or caddy.store_id(game, 'gog-library') or linked_product(game)) then
                return caddy.button('gog-metadata.refresh', 'Traer los datos de GOG')
            end
        end,
        ['settings.gog-metadata'] = caddy.totals,
    })
end
