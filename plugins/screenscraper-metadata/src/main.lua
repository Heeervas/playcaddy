-- ScreenScraper metadata, by title and platform. The app adds the owner's account.
-- Each account has its own limit, which we have not seen written; when it is spent, the kit waits.
caddy.service('ScreenScraper', 2)

local API = 'https://api.screenscraper.fr/api2/jeuRecherche.php?output=json&softname=PlayCaddy&recherche='

local KEEP = {
    response = true, jeux = true, id = true, noms = true, text = true, region = true, langue = true, systeme = true,
    editeur = true, developpeur = true, synopsis = true, dates = true, genres = true,
}

local function list(value)
    return type(value) == 'table' and value or {}
end

-- His language, else English.
local function localized(rows)
    local english
    for _, row in ipairs(list(rows)) do
        if row.langue == 'es' then
            return row.text
        elseif row.langue == 'en' then
            english = row.text
        end
    end
    return english
end

local function name_of(item)
    return type(item) == 'table' and type(item.text) == 'string' and { item.text } or nil
end

-- One row for each name of a game: it has one for every region.
local function rows_of(games)
    local rows = {}
    for _, item in ipairs(games) do
        local dates, seen = {}, {}
        for _, date in ipairs(list(item.dates)) do
            dates[#dates + 1] = caddy.metadata.date(date.text)
        end
        for _, name in ipairs(list(item.noms)) do
            local key = caddy.metadata.title_key(name.text)
            if not seen[key] then
                seen[key] = true
                rows[#rows + 1] = { name = name.text, dates = dates, platforms = name_of(item.systeme), item = item }
            end
        end
    end
    return rows
end

local function refresh(p)
    local game = caddy.game(p)
    local handle = caddy.key('screenscraper')
    local found = caddy.metadata.choose(game, function(name)
        local body = caddy.fetch({ url = API .. caddy.url_encode(name), auth_handle = handle }, KEEP)
        local games = body and list(body.response).jeux
        if body and not caddy.is_list(games) then caddy.stop('ScreenScraper ha contestado algo que no se entiende') end
        return rows_of(games or {})
    end).item
    local genres, released = {}, nil
    for _, genre in ipairs(list(found.genres)) do
        genres[#genres + 1] = localized(genre.noms)
    end
    for _, date in ipairs(list(found.dates)) do
        local day = caddy.metadata.date(date.text)
        if day and (not released or day < released) then
            released = day
        end
    end
    -- Its pictures come from addresses that carry the account, so they are left alone.
    return caddy.metadata.complete(game, {
        description = localized(found.synopsis), release_date = released, genres = genres,
        developers = name_of(found.developpeur), publishers = name_of(found.editeur),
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
                return caddy.button('screenscraper-metadata.refresh', 'Traer los datos de ScreenScraper')
            end
        end,
        ['settings.screenscraper-metadata'] = caddy.totals,
    })
end
