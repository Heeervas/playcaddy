-- The links of a game in order: the ones that do not open, the repeated ones and what is added to follow him.
caddy.service('Link Utilities')

-- Sites that open the same page with https and with or without "www.".
local SECURE = { ['steampowered.com'] = true, ['steamcommunity.com'] = true, ['gog.com'] = true, ['pcgamingwiki.com'] = true, ['igdb.com'] = true,
    ['wikipedia.org'] = true, ['twitch.tv'] = true, ['youtube.com'] = true, ['protondb.com'] = true, ['steamdb.info'] = true, ['epicgames.com'] = true }

local function is_tracking(pair)
    local name = pair:match('^[^=]*'):lower()
    return name == 'fbclid' or name == 'gclid' or name:sub(1, 4) == 'utm_'
end

local function without_tracking(url)
    local page, query, rest = url:match('^([^?#]*)%?([^#]*)(.*)$')
    if not query then
        return url
    end
    local kept, dropped = {}, false
    for pair in query:gmatch('[^&]+') do
        if is_tracking(pair) then
            dropped = true
        else
            kept[#kept + 1] = pair
        end
    end
    return dropped and page .. (#kept > 0 and '?' .. table.concat(kept, '&') or '') .. rest or url
end

-- The address as a browser would open it, or nothing when it is not one for a web page.
local function repaired(url)
    url = url:gsub('^%s+', ''):gsub('%s+$', ''):gsub('^steam://openurl/', '')
    local scheme, host, rest = url:match('^([hH][tT][tT][pP][sS]?)://([^/?#]+)(.*)$')
    if not host or host:find('[^%w%.%-:]') then
        return nil
    end
    scheme, host = scheme:lower(), host:lower()
    if scheme == 'http' and SECURE[host:match('[^%.]+%.[^%.]+$') or ''] then
        scheme = 'https'
    end
    rest = rest:gsub('[%c ]', function(sign)
        return string.format('%%%02X', sign:byte())
    end)
    return without_tracking(scheme .. '://' .. host .. rest)
end

-- What two addresses of one page have in common. A `/` at the end of a question is part of what it asks.
local function page_of(url)
    local page = url:gsub('^https?://', ''):gsub('^www%.', '')
    return page:find('[?#]') and page or (page:gsub('/$', ''))
end

-- The links as they would be, or nothing when they are fine or one of them cannot be understood: none may be lost.
local function tidy(game)
    local links, seen, changed = caddy.list(), {}, false
    for _, link in ipairs(game.links or {}) do
        local url = repaired(link.url)
        if not url or #url > 2048 then
            return nil
        end
        local first = seen[page_of(url)]
        if first then
            changed = true
            first.url = first.url:find('^https:') and first.url or url
        else
            links[#links + 1] = { name = link.name ~= '' and link.name or url:match('//([^/?#]+)'), url = url }
            seen[page_of(url)] = links[#links]
            changed = changed or url ~= link.url or link.name == ''
        end
    end
    local steam = caddy.store_id(game, 'steam-library')
    for page in pairs(seen) do
        if steam and (page .. '/'):find('steampowered.com/app/' .. steam .. '/', 1, true) then
            steam = nil
        end
    end
    if steam then
        links[#links + 1], changed = { name = 'Steam', url = 'https://store.steampowered.com/app/' .. steam }, true
    end
    return changed and #links <= 64 and links or nil
end

function action_invoke(raw)
    return caddy.answer(raw, function(request)
        local game = caddy.game(request)
        local links = tidy(game)
        if not links then
            return caddy.finish(nil, 'Los enlaces de ' .. game.name .. ' ya estaban en orden')
        end
        local reply, reason = caddy.write('games.propose', { game_id = game.id, links = links })
        if not reply then
            caddy.stop(caddy.explain(reason, 'no se han podido guardar los enlaces; prueba otra vez'), reason)
        end
        -- The app keeps what he wrote himself, without saying so.
        if tidy(caddy.find_game(game.id, { 'links', 'sources' }) or {}) then
            return caddy.finish(nil, 'Los enlaces de ' .. game.name .. ' se quedan como están, porque los cambiaste tú')
        end
        return caddy.finish(nil, 'Enlaces de ' .. game.name .. ' en orden')
    end)
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if tidy(game) then
                return caddy.button('link-utilities.tidy', 'Ordenar sus enlaces')
            end
        end,
        ['settings.link-utilities'] = function()
            return 'text', { text = 'Cuando un juego tiene enlaces que no se abren, repetidos o con rastreo, su menú ofrece ordenarlos.' }
        end,
    })
end
