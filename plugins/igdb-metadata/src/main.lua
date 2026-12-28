-- IGDB metadata. The app signs each request with the owner's Twitch application.
-- Four requests a second: https://api-docs.igdb.com/#rate-limits
caddy.service('IGDB', 0.25)

local FIELDS = 'fields name,slug,url,summary,first_release_date,aggregated_rating,rating,cover.image_id,artworks.image_id,'
    .. 'genres.name,franchises.name,platforms.name,release_dates.y,'
    .. 'involved_companies.developer,involved_companies.publisher,involved_companies.company.name;'

local KEEP = {
    name = true, slug = true, url = true, summary = true, first_release_date = true, aggregated_rating = true, rating = true,
    cover = true, artworks = true, image_id = true, genres = true, franchises = true, platforms = true,
    release_dates = true, y = true, involved_companies = true, developer = true, publisher = true, company = true,
}

local function names(list, wanted)
    local out = {}
    for _, item in ipairs(type(list) == 'table' and list or {}) do
        if not wanted then
            out[#out + 1] = item.name
        elseif item[wanted] == true and type(item.company) == 'table' then
            out[#out + 1] = item.company.name
        end
    end
    return out
end

local function query(handle, text)
    return caddy.fetch({ url = 'https://api.igdb.com/v4/games', method = 'POST', auth_handle = handle, body = FIELDS .. text }, KEEP) or {}
end

local function image(item, size)
    local id = type(item) == 'table' and string.match(tostring(item.image_id or ''), '^%w+$')
    return id and 'https://images.igdb.com/igdb/image/upload/' .. size .. '/' .. id .. '.jpg' or nil
end

-- A game of IGDB as `caddy.metadata` compares it.
local function row_of(item)
    local dates = {}
    for _, date in ipairs(type(item.release_dates) == 'table' and item.release_dates or {}) do
        dates[#dates + 1] = date.y and string.format('%d', date.y) or nil
    end
    return { name = item.name, platforms = names(item.platforms), dates = dates, item = item }
end

local function refresh(p)
    local game = caddy.game(p)
    local slug = caddy.linked(game, '^https?://www%.igdb%.com/games/([%w-]+)/?$')
    local handle = caddy.key('twitch')
    local found
    if slug then
        found = query(handle, ' where slug = "' .. slug .. '"; limit 1;')[1]
            or caddy.stop('IGDB ya no tiene el juego al que lleva el enlace')
        if found.slug ~= slug then
            caddy.stop('IGDB ha contestado con otro juego')
        end
        caddy.metadata.check_title(game, row_of(found))
    else
        local rows = {}
        local title = game.name:gsub('["\\%c]', ' ')
        for _, item in ipairs(query(handle, ' search "' .. title .. '"; limit 20;')) do
            rows[#rows + 1] = row_of(item)
        end
        found = caddy.metadata.choose(game, rows).item
    end
    local released = tonumber(found.first_release_date)
    local day, month, year = string.match(released and caddy.day(released) or '', '^(%d+)/(%d+)/(%d+)$')
    return caddy.metadata.complete(game, {
        description = found.summary,
        release_date = year and string.format('%s-%02d-%02d', year, tonumber(month), tonumber(day)) or nil,
        critic_score = found.aggregated_rating and math.floor(found.aggregated_rating + 0.5) or nil,
        community_score = found.rating and math.floor(found.rating + 0.5) or nil,
        genres = names(found.genres), series = names(found.franchises),
        developers = names(found.involved_companies, 'developer'), publishers = names(found.involved_companies, 'publisher'),
        links = found.url and { { name = 'IGDB', url = found.url } } or nil,
        pictures = {
            cover = image(found.cover, 't_cover_big_2x'),
            background = image(type(found.artworks) == 'table' and found.artworks[1], 't_1080p'),
        },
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
                return caddy.button('igdb-metadata.refresh', 'Traer los datos de IGDB')
            end
        end,
        ['settings.igdb-metadata'] = caddy.totals,
    })
end
