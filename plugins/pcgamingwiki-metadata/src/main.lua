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
        { parse = true, title = true, wikitext = true, ['*'] = true, error = true, code = true })
    if not body or type(body.error) == 'table' and body.error.code == 'missingtitle' then
        caddy.skip('no_match', 'PCGamingWiki no tiene página de este juego')
    end
    local page = body and body.parse
    local text = type(page) == 'table' and type(page.wikitext) == 'table' and page.wikitext['*']
    if type(text) ~= 'string' then
        caddy.stop('PCGamingWiki ha contestado algo que no se entiende')
    end
    return page.title, text
end

local function search(name)
    local body = caddy.fetch({ url = API .. 'query&list=search&srnamespace=0&srlimit=10&srprop=&srsearch=' .. caddy.url_encode(name) },
        { query = true, search = true, title = true })
    local rows = {}
    if body and (type(body.query) ~= 'table' or not caddy.is_list(body.query.search)) then
        caddy.stop('PCGamingWiki ha contestado algo que no se entiende')
    end
    for _, item in ipairs(body and body.query.search or {}) do
        rows[#rows + 1] = { name = item.title }
    end
    return rows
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

-- The page names the app it is about, so another Steam game is never taken for this one.
local function check(game, title, box, by_link)
    if not string.find(box, '{{Infobox game', 1, true) then
        caddy.skip('no_match', 'PCGamingWiki no tiene página de este juego')
    end
    local app, theirs = caddy.store_id(game, 'steam-library'), string.match(box, '|steam appid *= *(%d+)')
    if app and theirs then
        local others = ',' .. (string.match(box, '|steam appid side *= *([%d, ]+)') or ''):gsub(' ', '') .. ','
        if app ~= theirs and not string.find(others, ',' .. app .. ',', 1, true) then
            caddy.stop('la página «' .. title .. '» de PCGamingWiki es de otro juego de Steam')
        end
        return
    end
    caddy.metadata.check_title(game, { name = title, dates = { windows_date(box) } }, not by_link)
end

local function facts(game, title, text, linked)
    -- Everything about the game itself comes before the first heading.
    local box = string.sub(text, 1, (string.find(text, '\n==', 1, true) or #text + 1) - 1)
    check(game, title, box, linked)
    local fields, features, badges, added = parameters(text), {}, caddy.list(), {}
    for _, fact in ipairs(FACTS) do
        local value = (fields[fact.field] or ''):lower()
        if (value == 'true' or value == 'always on') and not added[fact.feature] then
            added[fact.feature] = true
            features[#features + 1] = fact.feature
            badges[#badges + 1] = fact.badge
        end
    end
    return {
        release_date = not game.release_date and windows_date(box) or nil,
        critic_score = not game.critic_score and metacritic(box) or nil,
        developers = rows_of(box, 'developer'), publishers = rows_of(box, 'publisher'),
        genres = split(rows_of(box, 'taxonomy/genres')), series = split(rows_of(box, 'taxonomy/series')),
        more_features = features,
        links = { { name = 'PCGamingWiki', url = 'https://www.pcgamingwiki.com/wiki/' .. caddy.url_encode((title:gsub(' ', '_'))) } },
    }, { badges = badges, engine = rows_of(box, 'engine')[1] }
end

local function refresh(p)
    local game = caddy.game(p)
    if not caddy.metadata.on_pc(game) then
        caddy.skip('not_applicable', 'PCGamingWiki solo tiene juegos de PC, y este es de otra plataforma')
    end
    local link = caddy.linked(game, '^https?://www%.pcgamingwiki%.com/wiki/([^?#]+)$')
    local title, text = page_text(link and caddy.url_encode((link:gsub('%%(%x%x)', function(hex)
        return string.char(tonumber(hex, 16))
    end))) or caddy.url_encode(caddy.metadata.choose(game, search).name))
    local fields, page = facts(game, title, text, link ~= nil)
    local done = caddy.metadata.complete(game, fields)
    caddy.remember(game, 'page', page)
    return done
end

local function title_for(game)
    if not caddy.metadata.on_pc(game) then return end
    local link = caddy.linked(game, '^https?://www%.pcgamingwiki%.com/wiki/([^?#]+)$')
    local title = link or (game.external_ids or {}).pcgw_page or game.name
    if type(title) ~= 'string' then return end
    title = title:gsub('%%(%x%x)', function(hex) return string.char(tonumber(hex, 16)) end):gsub('_', ' ')
    if #title > 0 and #title <= 240 and not title:find('[%c|]') then return title, link ~= nil end
end

local function batch(p, helpers)
    for start = 1, #p.games, 10 do
        local titles, wanted, linked, pages, aliases = {}, {}, {}, {}, {}
        local last = math.min(start + 9, #p.games)
        for i = start, last do
            wanted[i], linked[i] = title_for(p.games[i])
            if wanted[i] then titles[#titles + 1] = caddy.url_encode(wanted[i]) end
        end
        if #titles > 0 then
            local url = API .. 'query&prop=revisions&rvprop=content&rvslots=main&redirects=1&titles=' .. table.concat(titles, '%7C')
            local body = caddy.decode(caddy.fetch({ url = url }))
            local query = body and body.query
            if not query or not query.pages then caddy.stop('PCGamingWiki ha contestado algo que no se entiende') end
            for _, list in ipairs({ query.normalized or {}, query.redirects or {} }) do
                for _, alias in ipairs(list) do aliases[alias.from] = alias.to end
            end
            for _, page in pairs(query.pages) do
                if caddy.is_object(page) and page.title then pages[page.title] = page end
            end
        end
        for i = start, last do
            helpers.game(p.games[i], function(game)
                if not caddy.metadata.on_pc(game) then caddy.skip('not_applicable') end
                local title = wanted[i] or caddy.skip('needs_individual')
                for _ = 1, 5 do title = aliases[title] or title end
                local page = pages[title]
                local revision = page and page.revisions and page.revisions[1]
                if not revision then caddy.skip('needs_individual') end
                local main = revision.slots and revision.slots.main
                local text = main and (main['*'] or main.content)
                if type(text) ~= 'string' then caddy.stop('No se pudo leer la página') end
                local fields = facts(game, page.title, text, linked[i])
                return fields, { pcgw_page = page.title }
            end)
        end
    end
end

function metadata_resolve_batch(raw) return caddy.metadata_batch(raw, batch) end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

-- Batch resolution is read-only: Core saves the features, not a page in KV.
local function badge_labels(game)
    local page = caddy.recall(game, 'page')
    if type(page) == 'table' and type(page.badges) == 'table' then return page.badges end
    local features, labels = {}, {}
    for _, name in ipairs(type(game.features) == 'table' and game.features or {}) do
        features[name:lower()] = true
    end
    for _, fact in ipairs(FACTS) do
        local key = fact.feature:lower()
        if fact.badge and features[key] then
            labels[#labels + 1] = fact.badge
            features[key] = nil
        end
    end
    return labels
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if game.name and caddy.metadata.on_pc(game) then
                return caddy.button('pcgamingwiki-metadata.refresh', 'Ver qué admite en PC según PCGamingWiki')
            end
        end,
        ['game.badges'] = function(game)
            local badges = caddy.list()
            for _, label in ipairs(badge_labels(game)) do
                badges[#badges + 1] = { label = label }
            end
            if #badges > 0 then
                return 'badges', { badges = badges }
            end
        end,
        ['settings.pcgamingwiki-metadata'] = caddy.totals,
    })
end
