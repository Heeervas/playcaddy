-- RAWG metadata (https://rawg.io). The app adds the owner's key.
-- 20,000 requests a month and nothing about a pace: https://rawg.io/apidocs
caddy.service('RAWG', 1)

local API = 'https://api.rawg.io/api/games'

local KEEP = {
    redirect = true, id = true, slug = true, name = true, description = true, released = true, metacritic = true, rating = true,
    genres = true, developers = true, publishers = true, background_image = true, results = true, platforms = true,
    platform = true,
}

local function names(list)
    local out = {}
    for _, item in ipairs(type(list) == 'table' and list or {}) do
        out[#out + 1] = type(item.platform) == 'table' and item.platform.name or item.name
    end
    return out
end

-- A game of RAWG as `caddy.metadata` compares it.
local function row_of(item)
    return { name = item.name, dates = { item.released }, platforms = names(item.platforms), item = item }
end

local function details(handle, slug)
    local data = caddy.fetch({ url = API .. '/' .. slug, auth_handle = handle }, KEEP)
    -- A game that changed its address answers only the new one.
    if data and data.redirect == true and string.match(tostring(data.slug), '^[%w-]+$') and data.slug ~= slug then
        data = caddy.fetch({ url = API .. '/' .. data.slug, auth_handle = handle }, KEEP)
    end
    return data or caddy.skip('no_match', 'RAWG ya no tiene ficha de este juego')
end

local function lookup(game)
    local slug = caddy.linked(game, '^https?://rawg%.io/games/([%w-]+)/?$')
    local handle = caddy.key('rawg')
    local data
    if slug then
        data = details(handle, slug)
        caddy.metadata.check_title(game, row_of(data))
    else
        local item = caddy.metadata.choose(game, function(name)
            local body = caddy.fetch({ url = API .. '?page_size=20&search_precise=true&search=' .. caddy.url_encode(name), auth_handle = handle }, KEEP)
            local rows = {}
            if body and not caddy.is_list(body.results) then
                caddy.stop('RAWG ha contestado algo que no se entiende')
            end
            for _, result in ipairs(body and body.results or {}) do
                rows[#rows + 1] = row_of(result)
            end
            return rows
        end).item
        slug = string.match(tostring(item.slug), '^[%w-]+$') or caddy.stop('RAWG ha contestado algo que no se entiende')
        data = details(handle, slug)
        if data.id ~= item.id then
            caddy.stop('RAWG ha contestado con otro juego')
        end
        caddy.metadata.check_title(game, row_of(data), true)
    end
    return data, slug
end

function media_search(raw)
    return caddy.media_search(raw, function(p, wanted, emit)
        if not wanted.background then return end
        local data = lookup(caddy.game(p))
        local url = data.background_image
        if type(url) == 'string' and url:match('^https://media%.rawg%.io/') then
            emit({ role = 'background', url = url, source = 'rawg-metadata' })
        end
    end)
end

local function refresh(p)
    local game = caddy.game(p)
    local data, slug = lookup(game)
    local rating = tonumber(data.rating) or 0
    return caddy.metadata.complete(game, {
        description = data.description, release_date = caddy.metadata.date(data.released), critic_score = tonumber(data.metacritic),
        community_score = rating > 0 and math.floor(rating * 20 + 0.5) or nil,
        genres = names(data.genres), developers = names(data.developers), publishers = names(data.publishers),
        links = { { name = 'RAWG', url = 'https://rawg.io/games/' .. (string.match(tostring(data.slug), '^[%w-]+$') or slug) } },
        pictures = { background = data.background_image },
    })
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if game.name then
                return caddy.button('rawg-metadata.refresh', 'Traer los datos de RAWG')
            end
        end,
        ['settings.rawg-metadata'] = caddy.totals,
    })
end
