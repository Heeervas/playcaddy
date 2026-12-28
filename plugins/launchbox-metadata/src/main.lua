-- LaunchBox Games Database. It has no public API: these are the two pages that anyone reads in a browser.
-- It says nothing about a pace; these are whole pages, so one every two seconds.
caddy.service('LaunchBox', 2)

local SITE = 'https://gamesdb.launchbox-app.com/games/'

local ENTITIES = { amp = '&', quot = '"', apos = "'", lt = '<', gt = '>', nbsp = ' ' }

local function plain(text)
    text = tostring(text or ''):gsub('&(#?%w+);', function(name)
        local code = tonumber(string.match(name, '^#(%d+)$')) or tonumber(string.match(name, '^#[xX](%x+)$') or '', 16)
        return code and code < 1114112 and caddy.utf8(code) or ENTITIES[name]
    end)
    return (text:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', ''))
end

local CARD = 'href="/games/details/'

-- The cards of a search: number, title, platform and date. The page is long, so it is read in place and only once.
local function cards(page)
    local rows = {}
    local at = string.find(page, CARD, 1, true)
    while at do
        local next_card = string.find(page, CARD, at + #CARD, true)
        local heading = string.find(page, '<h3', at, true) or #page
        local name, platform = string.match(page, '^<h3[^>]*>([^<]*)</h3>%s*<p[^>]*>([^<]*)</p>', heading)
        if name and heading < (next_card or #page) then
            local date = string.find(page, '<h5', heading, true) or #page
            rows[#rows + 1] = {
                id = string.match(page, '^[%w%-]+', at + #CARD), name = plain(name), platforms = { plain(platform) },
                dates = { date < (next_card or #page) and caddy.metadata.date(string.match(page, '^<h5[^>]*>([^<]*)</h5>', date)) or nil },
            }
        end
        at = next_card
    end
    return rows
end

-- The names after a heading such as "Developers".
local function field(page, heading)
    local out = {}
    local start = string.find(page, '> ' .. heading .. ' </dt>', 1, true)
    local stop_at = start and string.find(page, '</dd>', start, true)
    for name in (stop_at and string.sub(page, start, stop_at) or ''):gmatch('>([^<>]+)</a>') do
        out[#out + 1] = plain(name)
    end
    return out
end

-- The description, and the rest of the page: the names and the pictures come after it, and it can be long.
local function overview(page)
    local start = string.find(page, 'id="overview"', 1, true)
    local stop_at = start and string.find(page, '<dl', start, true)
    local out = {}
    for text in (stop_at and string.sub(page, start, stop_at) or ''):gmatch('<p[^>]*>([^<]*)</p>') do
        if text ~= '' then
            out[#out + 1] = '<p>' .. text .. '</p>'
        end
    end
    return #out > 0 and table.concat(out) or nil, string.sub(page, stop_at or 1)
end

-- The first picture of a kind; the page names it in the picture's own description.
local function picture(page, kind)
    local mark = string.find(page, ' - ' .. kind .. ' (', 1, true)
    local host, path = nil, nil
    if mark then
        host, path = string.match(string.sub(page, math.max(1, mark - 600), mark), '.*<img src="https://([%w%-%.]+)/+([%w%-_%.]+)"')
    end
    return host and 'https://' .. host .. '/' .. path or nil
end

-- The game that a page is about, or nothing when it is not the page of a game.
local function title_of(page)
    local whole = string.find(page, 'id="overview"', 1, true) or string.find(page, '> Genre </dt>', 1, true)
    return whole and plain(string.match(page, '<h1[^>]*>([^<]+)</h1>')) or caddy.stop('LaunchBox no ha enseñado la ficha de este juego; prueba más tarde')
end

local function refresh(p)
    local game = caddy.game(p)
    local link = caddy.linked(game, '^https?://gamesdb%.launchbox%-app%.com/games/details/(%d[%w%-]*)$')
    local id = link or caddy.metadata.choose(game, function(name)
        return cards(caddy.fetch({ url = SITE .. 'results/' .. caddy.url_encode(name) }) or '')
    end).id
    local page = caddy.fetch({ url = SITE .. 'details/' .. id }) or caddy.stop('LaunchBox ya no tiene ficha de este juego')
    local title = title_of(page)
    local description, rest = overview(page)
    local released = caddy.metadata.date(string.match(page, '<time datetime="([^"]*)"'))
    caddy.metadata.check_title(game, { name = title, platforms = field(rest, 'Platform'), dates = { released } }, not link)
    return caddy.metadata.complete(game, {
        description = description, release_date = released,
        developers = field(rest, 'Developers'), publishers = field(rest, 'Publishers'), genres = field(rest, 'Genre'),
        links = { { name = 'LaunchBox', url = SITE .. 'details/' .. id } },
        pictures = {
            cover = picture(rest, 'Box - Front'), background = picture(rest, 'Fanart - Background'), logo = picture(rest, 'Clear Logo'),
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
                return caddy.button('launchbox-metadata.refresh', 'Traer los datos de LaunchBox')
            end
        end,
        ['settings.launchbox-metadata'] = caddy.totals,
    })
end
