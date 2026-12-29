-- MobyGames metadata, from its API v1. The app adds the owner's key.
-- 360 requests an hour, and never two in one second: https://www.mobygames.com/info/api/
caddy.service('MobyGames', 10)

local API = 'https://api.mobygames.com/v1/games?format=normal&'

local KEEP = {
    games = true, game_id = true, title = true, description = true, moby_score = true, moby_url = true, genres = true,
    genre_category = true, genre_name = true, platforms = true, platform_name = true, first_release_date = true,
    sample_cover = true, image = true,
}

-- Its platforms carry one date each; the game's own is the first of them.
local function platforms(item)
    local names, dates, first = {}, {}, nil
    for _, platform in ipairs(type(item.platforms) == 'table' and item.platforms or {}) do
        local date = caddy.metadata.date(platform.first_release_date)
        names[#names + 1] = platform.platform_name
        dates[#dates + 1] = date
        if date and (not first or date < first) then
            first = date
        end
    end
    return names, dates, first
end

local function query(handle, params)
    local body = caddy.fetch({ url = API .. params, auth_handle = handle }, KEEP)
    local rows = {}
    if body and not caddy.is_list(body.games) then
        caddy.stop('MobyGames ha contestado algo que no se entiende')
    end
    for _, item in ipairs(body and body.games or {}) do
        local names, dates = platforms(item)
        rows[#rows + 1] = { name = item.title, platforms = names, dates = dates, item = item }
    end
    return rows
end

local function refresh(p)
    local game = caddy.game(p)
    local id = caddy.linked(game, '^https?://www%.mobygames%.com/game/(%d+)')
    local handle = caddy.key('mobygames')
    local found
    if id then
        local rows = query(handle, 'id=' .. id)
        found = rows[1] and rows[1].item or caddy.skip('no_match', 'MobyGames ya no tiene ficha de este juego')
        if found.game_id ~= tonumber(id) then
            caddy.stop('MobyGames ha contestado con otro juego')
        end
        caddy.metadata.check_title(game, rows[1])
    else
        found = caddy.metadata.choose(game, function(name)
            return query(handle, 'limit=10&title=' .. caddy.url_encode(name))
        end).item
    end
    local genres = {}
    for _, genre in ipairs(type(found.genres) == 'table' and found.genres or {}) do
        if genre.genre_category == 'Basic Genres' then
            genres[#genres + 1] = genre.genre_name
        end
    end
    local _, _, released = platforms(found)
    local score = tonumber(found.moby_score)
    return caddy.metadata.complete(game, {
        description = found.description, release_date = released, genres = genres,
        community_score = score and math.floor(score * 10 + 0.5) or nil,
        links = found.moby_url and { { name = 'MobyGames', url = found.moby_url } } or nil,
        pictures = { cover = type(found.sample_cover) == 'table' and found.sample_cover.image or nil },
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
                return caddy.button('mobygames-metadata.refresh', 'Traer los datos de MobyGames')
            end
        end,
        ['settings.mobygames-metadata'] = caddy.totals,
    })
end
