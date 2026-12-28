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
    -- The record comes under the app's own number.
    local keep = { [app] = true }
    for name in pairs(KEEP) do
        keep[name] = true
    end
    local body = caddy.fetch({ url = STORE .. 'appdetails?l=english&cc=US&appids=' .. app }, keep)
    local record = body and body[app]
    if type(record) ~= 'table' or record.success ~= true or type(record.data) ~= 'table' then
        caddy.stop('Steam no tiene ficha de este juego; puede que ya no esté a la venta')
    elseif record.data.steam_appid ~= tonumber(app) then
        caddy.stop('Steam ha contestado con otro juego')
    end
    return record.data
end

local function search(game)
    if not caddy.metadata.on_pc(game) then
        caddy.stop('Steam solo tiene juegos de PC, y este es de otra plataforma')
    end
    local body = caddy.fetch({ url = STORE .. 'storesearch/?l=english&cc=US&term=' .. caddy.url_encode(game.name) },
        { items = true, type = true, name = true, id = true })
    local rows = {}
    for _, item in ipairs(body and type(body.items) == 'table' and body.items or {}) do
        if item.type == 'app' and type(item.id) == 'number' and item.id > 0 then
            rows[#rows + 1] = { name = item.name, id = string.format('%d', item.id) }
        end
    end
    return caddy.metadata.choose(game, rows).id
end

local function names(list)
    local out = {}
    for _, item in ipairs(type(list) == 'table' and list or {}) do
        out[#out + 1] = item.description
    end
    return out
end

-- One year apart can still be the same release.
local function other_year(game, date)
    local ours = tonumber(string.match(tostring(game.release_date or ''), '^%d%d%d%d'))
    local theirs = tonumber(string.match(date or '', '^%d%d%d%d'))
    return ours ~= nil and theirs ~= nil and math.abs(ours - theirs) > 1
end

local function linked_app(game)
    return caddy.linked(game, '^https?://store%.steampowered%.com/app/(%d+)')
end

local function refresh(p)
    local game = caddy.game(p)
    local app = caddy.store_id(game, 'steam-library')
    local link = not app and linked_app(game)
    local found = not app and not link and search(game)
    local data = details(app or link or found)
    if link then
        caddy.metadata.check_title(game, data.name)
    elseif found then
        caddy.metadata.check_title(game, data.name, true)
        if data.type ~= 'game' or other_year(game, caddy.metadata.date((data.release_date or {}).date)) then
            caddy.stop('Steam tiene un juego con ese nombre, pero de otro año')
        end
    end
    local released = data.release_date or {}
    return caddy.metadata.complete(game, {
        description = caddy.list({ data.about_the_game or '', data.short_description }),
        release_date = not released.coming_soon and caddy.metadata.date(released.date) or nil,
        critic_score = type(data.metacritic) == 'table' and data.metacritic.score or nil,
        developers = data.developers, publishers = data.publishers,
        genres = names(data.genres), features = names(data.categories),
        links = { { name = 'Steam', url = 'https://store.steampowered.com/app/' .. (app or link or found) } },
        pictures = { background = data.background_raw },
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
