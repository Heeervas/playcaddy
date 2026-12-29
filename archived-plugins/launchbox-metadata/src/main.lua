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
    local start = string.find(page, '>%s*' .. heading .. '%s*</dt>')
    local stop_at = start and string.find(page, '</dd>', start, true)
    for name in (stop_at and string.sub(page, start, stop_at) or ''):gmatch('>([^<>]+)</a>') do
        out[#out + 1] = plain(name)
    end
    return out
end

-- The description can be long. Company names and genres come after it.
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

local IMAGES, R2 = 'images.launchbox-app.com', 'gamesdb-images.launchbox-app.com'
local FORMATS = { jpg = true, jpeg = true, png = true, webp = true }
local ROLES = {
    ['Box - Front'] = 'cover', ['Fanart - Box - Front'] = 'cover', ['Box - Front - Reconstructed'] = 'cover',
    ['Fanart - Background'] = 'background', ['Clear Logo'] = 'logo',
}

local function image_url(host, file)
    if host ~= IMAGES and host ~= R2 then return nil end
    local extension = file:match('^[%w_%-]+%.(%w+)$')
    if extension and FORMATS[extension:lower()] then return 'https://' .. host .. '/' .. file end
end

-- Only older pages without a Nuxt payload use the gallery directly.
local function gallery(page, kind)
    local mark = string.find(page, ' - ' .. kind .. ' (', 1, true)
    local host, path = nil, nil
    if mark then
        host, path = string.match(string.sub(page, math.max(1, mark - 600), mark), '.*<img src="https://([%w%-%.]+)/+([%w%-_%.]+)"')
    end
    return image_url(host, path)
end

local IMAGE_FIELDS = {
    imageTypeName = true, regionName = true, imageFileName = true, fullGameImageFileName = true,
    fullGameImageWidth = true, fullGameImageHeight = true,
}

-- Nuxt's object members are zero-based references, not dimensions or filenames themselves.
-- Resolve only scalar slots, never traverse the graph (it may contain cycles).
local function scalar(data, index, kind)
    if type(index) == 'number' and index >= 0 and index < #data and index % 1 == 0 then
        local value = data[index + 1]
        if type(value) == kind then return value end
    end
end

local function quality(role, w, h, file)
    if not w or not h or w <= 0 or h <= 0 or w > 65535 or h > 65535 or w % 1 ~= 0 or h % 1 ~= 0 then return nil end
    local ratio = w / h
    if role == 'cover' then
        if w < 400 then return nil end
        if ratio >= 0.65 and ratio <= 0.80 then return 3 end
        return w < h and 2 or 1
    elseif role == 'background' then
        if w < 800 or w <= h then return nil end
        local hd = w >= 1280 and h >= 720
        if math.abs(ratio - 16 / 9) < 0.1 then return hd and 4 or 2 end
        return hd and 3 or 1
    end
    return (w > h and 2 or 0) + (file:lower():match('%.png$') and 1 or 0)
end

local function file_url(file)
    if file and #file <= 128 then
        return image_url(file:sub(1, 3) == 'r2_' and R2 or IMAGES, file)
    end
end

local REGION_TIERS = {
    [''] = 3, world = 3, ['north america'] = 3, ['united states'] = 3, europe = 3,
    ['united kingdom'] = 3, spain = 3, australia = 3, canada = 3,
    russia = 1, japan = 1, korea = 1, ['south korea'] = 1, china = 1, taiwan = 1,
    ['hong kong'] = 1, asia = 1, greece = 1, ukraine = 1, thailand = 1, israel = 1,
    ['saudi arabia'] = 1, ['united arab emirates'] = 1,
}

local function region_tier(region, role)
    local name = (region or ''):match('^%s*(.-)%s*$'):lower()
    local world = name == '' or name == 'world'
    -- For backgrounds, only use World to break an exact size tie.
    if role == 'background' then return 0, world end
    return REGION_TIERS[name] or 2, world
end

local function outranks(prev, rank, tier, area, world)
    if not prev then return true end
    if rank ~= prev.rank then return rank > prev.rank end
    if tier ~= prev.tier then return tier > prev.tier end
    if area ~= prev.area then return area > prev.area end
    return world and not prev.world
end

local function consider(data, item, wanted, best, pictures, emit)
    local kind = scalar(data, item.imageTypeName, 'string')
    local role = ROLES[kind]
    if not role or wanted and not wanted[role] then return end
    local file = scalar(data, item.fullGameImageFileName, 'string')
    local url = file_url(file)
    if not url then return end
    local w = scalar(data, item.fullGameImageWidth, 'number')
    local h = scalar(data, item.fullGameImageHeight, 'number')
    local rank = quality(role, w, h, file)
    if not rank then return end
    local official = kind == 'Box - Front'
    if emit then
        local style
        if role == 'cover' then style = official and 'official' or 'alternate' end
        emit({ role = role, asset_id = file, source = 'launchbox-metadata', url = url, style = style,
            thumb_url = file_url(scalar(data, item.imageFileName, 'string')), width = w, height = h })
        return
    end
    -- Automatic refresh prefers any eligible official front over alternate ranks 1–3.
    if official then rank = rank + 3 end
    local tier, world = region_tier(scalar(data, item.regionName, 'string'), role)
    local area = w * h
    if outranks(best[role], rank, tier, area, world) then
        best[role] = { rank = rank, tier = tier, area = area, world = world }
        pictures[role] = url
    end
end

local function pictures(page, wanted, emit)
    local _, start = page:find([[<script[^>]*%sid%s*=%s*["']__NUXT_DATA__["'][^>]*>]])
    if not start then
        if emit then return end
        return { cover = gallery(page, 'Box - Front'), background = gallery(page, 'Fanart - Background'), logo = gallery(page, 'Clear Logo') }
    end
    -- A broken or oversized payload is not permission to promote gallery thumbnails.
    local stop = page:find('</script>', start, true)
    if not stop or stop - start - 1 > 256 * 1024 then return {} end
    local data = caddy.decode(page:sub(start + 1, stop - 1), IMAGE_FIELDS)
    local best, out = {}, {}
    if caddy.is_list(data) then
        for _, item in ipairs(data) do
            if type(item) == 'table' and item.imageTypeName then
                consider(data, item, wanted, best, out, emit)
            end
        end
    end
    return out
end

-- The game that a page is about, or nothing when it is not the page of a game.
local function title_of(page)
    local whole = string.find(page, 'id="overview"', 1, true) or string.find(page, '> Genre </dt>', 1, true)
    return whole and plain(string.match(page, '<h1[^>]*>([^<]+)</h1>')) or caddy.stop('LaunchBox no ha enseñado la ficha de este juego; prueba más tarde')
end

local function lookup(game)
    local link = caddy.linked(game, '^https?://gamesdb%.launchbox%-app%.com/games/details/(%d[%w%-]*)$')
    local id = link or caddy.metadata.choose(game, function(name)
        return cards(caddy.fetch({ url = SITE .. 'results/' .. caddy.url_encode(name) }) or '')
    end).id
    local page = caddy.fetch({ url = SITE .. 'details/' .. id }) or caddy.skip('no_match', 'LaunchBox ya no tiene ficha de este juego')
    local title = title_of(page)
    local released = caddy.metadata.date(string.match(page, '<time datetime="([^"]*)"'))
    caddy.metadata.check_title(game, { name = title, platforms = field(page, 'Platform'), dates = { released } }, not link)
    return page, id, released
end

function media_search(raw)
    return caddy.media_search(raw, function(p, wanted, emit)
        if not (wanted.cover or wanted.background or wanted.logo) then return end
        local page = lookup(caddy.game(p))
        pictures(page, wanted, emit)
    end)
end

local function refresh(p)
    local game = caddy.game(p)
    local page, id, released = lookup(game)
    local description, rest = overview(page)
    return caddy.metadata.complete(game, {
        description = description, release_date = released,
        developers = field(rest, 'Developers'), publishers = field(rest, 'Publishers'), genres = field(rest, 'Genre'),
        links = { { name = 'LaunchBox', url = SITE .. 'details/' .. id } },
        pictures = pictures(page),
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
