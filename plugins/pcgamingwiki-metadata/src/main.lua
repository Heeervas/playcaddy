-- PCGamingWiki: what a game supports on a PC, from the text of its page.
-- It publishes no limit; a small wiki deserves one request every two seconds.
caddy.service('PCGamingWiki', 2)

local API = 'https://www.pcgamingwiki.com/w/api.php?format=json&action='

-- The page's own field, the name it has among the library's features and the one on the badge.
local FACTS = {
    { field = 'hdr', feature = 'HDR', badge = 'HDR' },
    { field = 'ultrawidescreen', feature = 'Ultra-widescreen', badge = 'Ultrapanorámico' },
    { field = '120 fps', feature = '120+ FPS', badge = '120 FPS' },
    { field = 'controller support', feature = 'Controller Support' },
    { field = 'full controller', feature = 'Full Controller Support' },
    { field = 'steam cloud', feature = 'Cloud Saves', badge = 'Guarda en la nube' },
    { field = 'gog galaxy', feature = 'Cloud Saves', badge = 'Guarda en la nube' },
    { field = 'epic games launcher', feature = 'Cloud Saves', badge = 'Guarda en la nube' },
}

local function page_text(title)
    local body = caddy.fetch({ url = API .. 'parse&prop=wikitext&redirects=1&page=' .. title },
        { parse = true, title = true, wikitext = true, ['*'] = true })
    local page = body and body.parse
    local text = type(page) == 'table' and type(page.wikitext) == 'table' and page.wikitext['*']
    if type(text) ~= 'string' then
        caddy.stop('PCGamingWiki no tiene página de este juego')
    end
    return page.title, text
end

local function search(game)
    local body = caddy.fetch({ url = API .. 'query&list=search&srnamespace=0&srlimit=10&srprop=&srsearch=' .. caddy.url_encode(game.name) },
        { query = true, search = true, title = true })
    local rows = {}
    for _, item in ipairs(body and type(body.query) == 'table' and body.query.search or {}) do
        rows[#rows + 1] = { name = item.title }
    end
    return caddy.url_encode(caddy.metadata.choose(game, rows).name)
end

-- `|name = value`, one on each line. The first one that says something wins.
local function parameters(text)
    local fields = {}
    for name, value in text:gmatch('\n|([%w ]-) *= *([^\n]*)') do
        if value ~= '' and not fields[name] then
            fields[name] = value
        end
    end
    return fields
end

-- The first value of every `{{Infobox game/row/<kind>|value|...}}`.
local function rows_of(box, kind)
    local out = {}
    for value in box:gmatch('{{Infobox game/row/' .. kind .. ' *| *([^|}\n]+)') do
        out[#out + 1] = string.match(value, '^(.-) *$')
    end
    return out
end

local function split(values)
    local out = {}
    for _, value in ipairs(values) do
        for name in value:gmatch('[^,]+') do
            out[#out + 1] = string.match(name, '^ *(.-) *$')
        end
    end
    return out
end

local function windows_date(box)
    return caddy.metadata.date(string.match(box, '{{Infobox game/row/date *| *Windows *| *([^|}\n]+)'))
end

local function metacritic(box)
    return tonumber(string.match(box, '{{Infobox game/row/reception *| *Metacritic *|[^|}\n]*| *(%d+)'))
end

-- One year apart can still be the same release.
local function other_year(game, date)
    local ours = tonumber(string.match(tostring(game.release_date or ''), '^%d%d%d%d'))
    local theirs = tonumber(string.match(date or '', '^%d%d%d%d'))
    return ours ~= nil and theirs ~= nil and math.abs(ours - theirs) > 1
end

-- The page names the app it is about, so another Steam game is never taken for this one.
local function check(game, title, box, by_link)
    if not string.find(box, '{{Infobox game', 1, true) then
        caddy.stop('PCGamingWiki no tiene página de este juego')
    end
    local app, theirs = caddy.store_id(game, 'steam-library'), string.match(box, '|steam appid *= *(%d+)')
    if app and theirs then
        local others = ',' .. (string.match(box, '|steam appid side *= *([%d, ]+)') or ''):gsub(' ', '') .. ','
        if app ~= theirs and not string.find(others, ',' .. app .. ',', 1, true) then
            caddy.stop('la página «' .. title .. '» de PCGamingWiki es de otro juego de Steam')
        end
        return
    end
    caddy.metadata.check_title(game, title, not by_link)
    if not by_link and other_year(game, windows_date(box)) then
        caddy.stop('PCGamingWiki tiene un juego con ese nombre, pero de otro año')
    end
end

local function refresh(p)
    local game = caddy.game(p)
    if not caddy.metadata.on_pc(game) then
        caddy.stop('PCGamingWiki solo tiene juegos de PC, y este es de otra plataforma')
    end
    local link = caddy.linked(game, '^https?://www%.pcgamingwiki%.com/wiki/([^?#]+)$')
    local title, text = page_text(link and caddy.url_encode((link:gsub('%%(%x%x)', function(hex)
        return string.char(tonumber(hex, 16))
    end))) or search(game))
    -- Everything about the game itself comes before the first heading.
    local box = string.sub(text, 1, (string.find(text, '\n==', 1, true) or #text + 1) - 1)
    check(game, title, box, link ~= nil)
    local fields, features, badges, added = parameters(text), {}, caddy.list(), {}
    for _, fact in ipairs(FACTS) do
        local value = (fields[fact.field] or ''):lower()
        if (value == 'true' or value == 'always on') and not added[fact.feature] then
            added[fact.feature] = true
            features[#features + 1] = fact.feature
            badges[#badges + 1] = fact.badge
        end
    end
    local done = caddy.metadata.complete(game, {
        release_date = not game.release_date and windows_date(box) or nil,
        critic_score = not game.critic_score and metacritic(box) or nil,
        developers = rows_of(box, 'developer'), publishers = rows_of(box, 'publisher'),
        genres = split(rows_of(box, 'taxonomy/genres')), series = split(rows_of(box, 'taxonomy/series')),
        more_features = features,
        links = { { name = 'PCGamingWiki', url = 'https://www.pcgamingwiki.com/wiki/' .. caddy.url_encode((title:gsub(' ', '_'))) } },
    })
    caddy.remember(game, 'page', { badges = badges, engine = rows_of(box, 'engine')[1] })
    return done
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if game.name and caddy.metadata.on_pc(game) then
                return caddy.button('pcgamingwiki-metadata.refresh', 'Ver qué admite en PC según PCGamingWiki')
            end
        end,
        ['game.badges'] = function(game)
            local page = caddy.recall(game, 'page')
            local badges = caddy.list()
            for _, label in ipairs(type(page) == 'table' and page.badges or {}) do
                badges[#badges + 1] = { label = label }
            end
            if #badges > 0 then
                return 'badges', { badges = badges }
            end
        end,
        ['settings.pcgamingwiki-metadata'] = caddy.totals,
    })
end
