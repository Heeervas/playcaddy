-- LaunchBox Games Database. It has no public API: these are the two pages that anyone reads in a browser.
caddy.service('LaunchBox')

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

-- The cards of a search: number, title, platform and date.
local function cards(page)
    local rows = {}
    local at = string.find(page, CARD, 1, true)
    while at do
        local next_card = string.find(page, CARD, at + #CARD, true)
        local card = string.sub(page, at + #CARD, math.min((next_card or #page + 1) - 1, at + 6000))
        local heading = string.find(card, '<h3', 1, true)
        local name, platform = string.match(card, '^<h3[^>]*>([^<]*)</h3>%s*<p[^>]*>([^<]*)</p>', heading or 1)
        if name then
            rows[#rows + 1] = {
                id = string.match(card, '^[%w%-]+'), name = plain(name), platforms = { plain(platform) },
                dates = { caddy.metadata.date(string.match(card, '<h5[^>]*>([^<]*)</h5>')) },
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

local function overview(page)
    local start = string.find(page, 'id="overview"', 1, true)
    local stop_at = start and string.find(page, '<dl', start, true)
    local out = {}
    for text in (stop_at and string.sub(page, start, stop_at) or ''):gmatch('<p[^>]*>([^<]*)</p>') do
        if text ~= '' then
            out[#out + 1] = '<p>' .. text .. '</p>'
        end
    end
    return #out > 0 and table.concat(out) or nil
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

local function refresh(p)
    local game = caddy.game(p)
    local id = caddy.linked(game, '^https?://gamesdb%.launchbox%-app%.com/games/details/(%d[%w%-]*)$')
        or caddy.metadata.choose(game, cards(caddy.fetch({ url = SITE .. 'results/' .. caddy.url_encode(game.name) }) or '')).id
    local page = caddy.fetch({ url = SITE .. 'details/' .. id }) or caddy.stop('LaunchBox ya no tiene ficha de este juego')
    return caddy.metadata.complete(game, {
        description = overview(page), release_date = caddy.metadata.date(string.match(page, '<time datetime="([^"]*)"')),
        developers = field(page, 'Developers'), publishers = field(page, 'Publishers'), genres = field(page, 'Genre'),
        links = { { name = 'LaunchBox', url = SITE .. 'details/' .. id } },
        pictures = {
            cover = picture(page, 'Box - Front'), background = picture(page, 'Fanart - Background'), logo = picture(page, 'Clear Logo'),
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
