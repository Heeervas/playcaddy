-- IGDB metadata. The app signs each request with the owner's Twitch application.
-- Four requests a second: https://api-docs.igdb.com/#rate-limits
caddy.service('IGDB', 0.25)

local FIELDS = 'fields name,slug,url,videos.video_id,summary,first_release_date,aggregated_rating,rating,cover.image_id,artworks.image_id,'
    .. 'artworks.width,artworks.height,genres.name,franchises.name,platforms.name,release_dates.y,'
    .. 'involved_companies.developer,involved_companies.publisher,involved_companies.company.name;'

local KEEP = {
    id = true,
    name = true, slug = true, url = true, videos = true, video_id = true, summary = true, first_release_date = true, aggregated_rating = true, rating = true,
    width = true, height = true, cover = true, artworks = true, image_id = true, genres = true, franchises = true, platforms = true,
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
    local rows = caddy.fetch({ url = 'https://api.igdb.com/v4/games', method = 'POST', auth_handle = handle, body = FIELDS .. text }, KEEP)
    if rows and not caddy.is_list(rows) then caddy.stop('IGDB ha contestado algo que no se entiende') end
    return rows or {}
end

local function image(item, size)
    local id = type(item) == 'table' and string.match(tostring(item.image_id or ''), '^%w+$')
    return id and 'https://images.igdb.com/igdb/image/upload/' .. size .. '/' .. id .. '.jpg' or nil
end

-- Prefer HD, then the least cropping to 16:9. Older records may have no dimensions.
local function background(artworks)
    local best, distance, width, unknown
    local hd = false
    for _, art in ipairs(type(artworks) == 'table' and artworks or {}) do
        local url = image(art, 't_1080p')
        if url then
            local w, h = tonumber(art.width), tonumber(art.height)
            if w and h and w > h and h > 0 then
                local is_hd, delta = w >= 1280, math.abs(w / h - 16 / 9)
                local closer = not best or delta < distance or delta == distance and w > width
                if is_hd and not hd or is_hd == hd and closer then
                    best, distance, width, hd = url, delta, w, is_hd
                end
            elseif not w or not h then
                unknown = unknown or url
            end
        end
    end
    return best or unknown
end

-- A game of IGDB as `caddy.metadata` compares it.
local function row_of(item)
    local dates = {}
    for _, date in ipairs(type(item.release_dates) == 'table' and item.release_dates or {}) do
        dates[#dates + 1] = date.y and string.format('%d', date.y) or nil
    end
    local slug = type(item.slug) == 'string' and item.slug:match('^[%w-]+$')
    return { name = item.name, platforms = names(item.platforms), dates = dates, item = item,
        link = slug and 'https://www.igdb.com/games/' .. slug or nil }
end

local function lookup(game)
    local slug = caddy.linked(game, '^https?://www%.igdb%.com/games/([%w-]+)/?$')
    local handle = caddy.key('twitch')
    local found
    if slug then
        found = query(handle, ' where slug = "' .. slug .. '"; limit 1;')[1]
            or caddy.skip('no_match', 'IGDB ya no tiene el juego al que lleva el enlace')
        if found.slug ~= slug then
            caddy.stop('IGDB ha contestado con otro juego')
        end
    else
        found = caddy.metadata.choose(game, function(name)
            local rows = {}
            local title = name:gsub('["\\%c]', ' ')
            for _, item in ipairs(query(handle, ' search "' .. title .. '"; limit 20;')) do
                rows[#rows + 1] = row_of(item)
            end
            return rows
        end).item
    end
    return found
end

function media_search(raw)
    return caddy.media_search(raw, function(p, wanted, emit)
        if not (wanted.cover or wanted.background) then return end
        local found = lookup(caddy.game(p))
        local function offer(role, item, size, thumb)
            if not caddy.is_object(item) or type(item.image_id) ~= 'string' or #item.image_id > 128 then return end
            local url = image(item, size)
            if url then
                emit({ role = role, asset_id = item.image_id, source = 'igdb-metadata',
                    url = url, thumb_url = image(item, thumb), mime = 'image/jpeg' })
            end
        end
        if wanted.cover then offer('cover', found.cover, 't_cover_big_2x', 't_cover_big') end
        -- These dimensions describe the source, not the scaled rendition we ask for.
        if wanted.background and caddy.is_list(found.artworks) then
            for _, art in ipairs(found.artworks) do
                if caddy.is_object(art) then
                    local w, h = tonumber(art.width), tonumber(art.height)
                    if w and h and w > h and w >= 1280 and h >= 720 then
                        offer('background', art, 't_1080p', 't_screenshot_med')
                    end
                end
            end
        end
    end)
end

local function facts(game, found)
    local released = tonumber(found.first_release_date)
    local day, month, year = string.match(released and caddy.day(released) or '', '^(%d+)/(%d+)/(%d+)$')
    local links = found.url and { { name = 'IGDB', url = found.url } } or {}
    local video = caddy.is_list(found.videos) and found.videos[1]
    local id = type(video) == 'table' and video.video_id
    if type(id) == 'string' and #id == 11 and id:match('^[%w_%-]+$') then
        local url = 'https://www.youtube.com/watch?v=' .. id
        local known = false
        for _, link in ipairs(game.links or {}) do
            if link.url == url or link.url == 'https://youtu.be/' .. id or link.url == 'https://youtube.com/watch?v=' .. id then known = true end
        end
        if not known then links[#links + 1] = { name = 'YouTube', url = url } end
    end
    return {
        description = found.summary,
        release_date = year and string.format('%s-%02d-%02d', year, tonumber(month), tonumber(day)) or nil,
        critic_score = found.aggregated_rating and math.floor(found.aggregated_rating + 0.5) or nil,
        community_score = found.rating and math.floor(found.rating + 0.5) or nil,
        genres = names(found.genres), series = names(found.franchises),
        developers = names(found.involved_companies, 'developer'), publishers = names(found.involved_companies, 'publisher'),
        links = links,
        pictures = {
            cover = image(found.cover, 't_cover_big_2x'),
            background = background(found.artworks),
        },
    }
end

local function refresh(p)
    local game = caddy.game(p)
    return caddy.metadata.complete(game, facts(game, lookup(game)))
end

local function batch(p, helpers)
    local selectors, linked, records, handle = {}, {}, {}, nil
    for start = 1, #p.games, 20 do
        local slugs, ids = {}, {}
        for i = start, math.min(start + 19, #p.games) do
            local game = p.games[i]
            local known = game.external_ids or {}
            linked[i] = caddy.linked(game, '^https?://www%.igdb%.com/games/([%w-]+)/?$')
            local slug = linked[i] or known.igdb_slug
            local id = tostring(known.igdb or known.igdb_id or '')
            if type(slug) == 'string' and #slug <= 256 and slug:match('^[%w-]+$') then
                slugs[#slugs + 1] = '"' .. slug .. '"'
                selectors[i] = 'slug:' .. slug
            elseif #id <= 10 and id:match('^[1-9]%d*$') then
                ids[#ids + 1] = id
                selectors[i] = 'id:' .. id
            end
        end
        local filters = {}
        if #slugs > 0 then filters[1] = 'slug = (' .. table.concat(slugs, ',') .. ')' end
        if #ids > 0 then filters[#filters + 1] = 'id = (' .. table.concat(ids, ',') .. ')' end
        if #filters > 0 then
            handle = handle or caddy.key('twitch')
            local where = ' where ' .. table.concat(filters, ' | ') .. '; limit ' .. (#ids + #slugs) .. ';'
            for _, item in ipairs(query(handle, where)) do
                if caddy.is_object(item) and type(item.id) == 'number' and type(item.slug) == 'string' then
                    records['slug:' .. item.slug] = item
                    records['id:' .. string.format('%d', item.id)] = item
                end
            end
        end
    end
    for i, game in ipairs(p.games) do
        helpers.game(game, function()
            if not selectors[i] then caddy.skip('needs_individual') end
            local item = records[selectors[i]] or caddy.skip('no_match')
            if not linked[i] then caddy.metadata.check_title(game, row_of(item)) end
            return facts(game, item), { igdb = string.format('%d', item.id), igdb_slug = item.slug }
        end)
    end
end

function metadata_resolve_batch(raw) return caddy.metadata_batch(raw, batch) end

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
