-- Steam Store metadata. The store answers without a key.
-- The store does not publish a limit; people who measured it count 200 requests in five minutes.
caddy.service('Steam', 1.5)

local STORE = 'https://store.steampowered.com/api/'

-- The members that are read from the store's record of an app.
local KEEP = {
    success = true, data = true, steam_appid = true, name = true, type = true, about_the_game = true, short_description = true,
    release_date = true, date = true, coming_soon = true, developers = true, publishers = true, genres = true,
    categories = true, description = true, metacritic = true, score = true, background_raw = true,
}

local function details(app)
    if not app:match('^[1-9]%d*$') or #app > 10 or tonumber(app) > 4294967295 then
        caddy.stop('El número del juego en Steam no es válido')
    end
    -- The record comes under the app's own number.
    local keep = { [app] = true }
    for name in pairs(KEEP) do
        keep[name] = true
    end
    local body = caddy.fetch({ url = STORE .. 'appdetails?l=english&cc=US&appids=' .. app }, keep)
    local record = body and body[app]
    if not body or type(record) == 'table' and record.success == false then
        caddy.skip('no_match', 'Steam no tiene ficha de este juego; puede que ya no esté a la venta')
    elseif type(record) ~= 'table' or record.success ~= true or type(record.data) ~= 'table' then
        caddy.stop('Steam ha contestado algo que no se entiende')
    elseif record.data.steam_appid ~= tonumber(app) then
        caddy.stop('Steam ha contestado con otro juego')
    end
    return record.data
end

local function search(name)
    local body = caddy.fetch({ url = STORE .. 'storesearch/?l=english&cc=US&term=' .. caddy.url_encode(name) },
        { items = true, type = true, name = true, id = true })
    local rows = {}
    if body and not caddy.is_list(body.items) then
        caddy.stop('Steam ha contestado algo que no se entiende')
    end
    for _, item in ipairs(body and body.items or {}) do
        if item.type == 'app' and type(item.id) == 'number' and item.id > 0 and item.id <= 4294967295 and item.id % 1 == 0 then
            rows[#rows + 1] = { name = item.name, id = string.format('%d', item.id) }
        end
    end
    return rows
end

local function names(list)
    local out = {}
    for _, item in ipairs(type(list) == 'table' and list or {}) do
        out[#out + 1] = item.description
    end
    return out
end

local function linked_app(game)
    return caddy.linked(game, '^https?://store%.steampowered%.com/app/(%d+)')
end

local IMAGE_HOSTS = {
    ['store.akamai.steamstatic.com'] = true, ['shared.akamai.steamstatic.com'] = true, ['shared.fastly.steamstatic.com'] = true,
}

local function pictures(app, raw)
    local base = 'https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/' .. app .. '/'
    local hero = base .. 'library_hero.jpg'
    local host = type(raw) == 'string' and raw:match('^https://([%w%.%-]+)/[^/].*$')
    if not IMAGE_HOSTS[host] or raw:find('[%s%c#\\]') then
        raw = hero
    end
    return { cover = base .. 'library_600x900_2x.jpg', background = raw, logo = base .. 'logo.png' }, hero
end

local function lookup(game)
    local app = caddy.store_id(game, 'steam-library')
    local link = not app and linked_app(game)
    if not app and not link and not caddy.metadata.on_pc(game) then
        caddy.skip('not_applicable', 'Steam solo tiene juegos de PC, y este es de otra plataforma')
    end
    local found = not app and not link and caddy.metadata.choose(game, search).id
    local id = app or link or found
    local data = details(id)
    local released = data.release_date or {}
    if not app then
        -- Steam says nothing of consoles, so a link in the copy for one is no mistake.
        caddy.metadata.check_title(game, { name = data.name, dates = { caddy.metadata.date(released.date) } }, found)
        if found and data.type ~= 'game' then
            caddy.skip('not_applicable', 'lo que Steam tiene con ese nombre no es un juego')
        end
    end
    return id, data, released
end

function media_search(raw)
    return caddy.media_search(raw, function(p, wanted, emit)
        if not (wanted.cover or wanted.background or wanted.logo) then return end
        local id, data = lookup(caddy.game(p))
        local art, hero = pictures(id, data.background_raw)
        local function offer(role, url)
            emit({ role = role, url = url, source = 'steam-metadata', style = 'official' })
        end
        offer('cover', art.cover)
        -- Search handles are query-free. Steam appends a cache timestamp to the public path.
        offer('background', art.background:gsub('%?t=%d+$', ''))
        offer('background', hero)
        offer('logo', art.logo)
    end)
end

local function refresh(p)
    -- appdetails has wide capsules and achievement icons, not a square app icon.
    local roles = p.roles or p.fields
    if type(roles) == 'table' and #roles == 1 and roles[1] == 'icon'
        and (not p.roles or not p.fields or #p.fields == 0) then
        caddy.skip('no_asset', 'La tienda de Steam no ofrece el icono del juego')
    end
    local game = caddy.game(p)
    local id, data, released = lookup(game)
    return caddy.metadata.complete(game, {
        description = caddy.list({ data.about_the_game or '', data.short_description }),
        release_date = not released.coming_soon and caddy.metadata.date(released.date) or nil,
        critic_score = type(data.metacritic) == 'table' and data.metacritic.score or nil,
        developers = data.developers, publishers = data.publishers,
        genres = names(data.genres), features = names(data.categories),
        links = { { name = 'Steam', url = 'https://store.steampowered.com/app/' .. id } },
        pictures = pictures(id, data.background_raw),
    })
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if game.name and (caddy.metadata.on_pc(game) or caddy.store_id(game, 'steam-library') or linked_app(game)) then
                return caddy.button('steam-metadata.refresh', 'Traer los datos de Steam')
            end
        end,
        ['settings.steam-metadata'] = caddy.totals,
    })
end
