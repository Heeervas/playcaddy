-- Mods for a game on Nexus Mods, and which of the ones the owner follows were updated. The app adds his key.
-- 20,000 requests a day, then 500 an hour:
-- https://help.nexusmods.com/article/105-i-have-reached-a-daily-or-hourly-limit-api-requests-have-been-consumed-rate-limit-exceeded-what-does-this-mean
caddy.service('Nexus Mods', 1)

local API = 'https://api.nexusmods.com/v1/'
local KEEP = { name = true, domain_name = true, mods = true, mod_id = true }

-- The page of a link he saved: of the game itself, or of one of its mods.
local SITE = '^https?://w*%.?nexusmods%.com/'
local SECTIONS = { games = true, mods = true, users = true, news = true, about = true, search = true }

local function linked_domain(game)
    for _, path in ipairs({ 'games/([%l%d]+)/?$', 'games/([%l%d]+)[/?#]', '([%l%d]+)/?$', '([%l%d]+)[/?#]' }) do
        local domain = caddy.linked(game, SITE .. path)
        if domain and not SECTIONS[domain] then
            return domain
        end
    end
end

-- Nexus Mods names its pages after the title, without spaces and often without its article or what follows a colon
-- ("The Witcher 3: Wild Hunt" is witcher3). Only a title with a number is cut: "Fallout" is not "Fallout: New Vegas".
-- All of them are guesses that the name of the page has to confirm.
local function guesses(game)
    local titles, domains, known = { game.name or '' }, {}, {}
    local head = titles[1]:match('^(.-)%s*:') or titles[1]:match('^(.-)%s+%-%s')
    if head and (head:find('%d$') or head:find('%s[IVX]+$')) then
        titles[2] = head
    end
    for i, title in ipairs(titles) do
        titles[caddy.metadata.title_key(title)] = true
        titles[i] = title:gsub('^[Tt][Hh][Ee]%s+', '')
        for _, name in ipairs({ title, titles[i] }) do
            local domain = caddy.metadata.title_key(name):gsub('[^%l%d]', '')
            if domain ~= '' and not known[domain] then
                known[domain] = true
                domains[#domains + 1] = domain
            end
        end
    end
    return domains, titles
end

local function page_of(game, handle)
    local function ask(domain)
        return caddy.fetch({ url = API .. 'games/' .. domain .. '.json', auth_handle = handle }, KEEP)
    end
    local linked = linked_domain(game)
    if linked then
        return ask(linked), linked
    end
    local domains, titles = guesses(game)
    for _, domain in ipairs(domains) do
        local page = ask(domain)
        if page and titles[caddy.metadata.title_key(page.name)] then
            return page, domain
        end
    end
end

local function on_pc(game)
    local platforms = type(game.platforms) == 'table' and game.platforms or {}
    for _, name in ipairs(platforms) do
        local low = name:lower()
        if string.find(low, 'windows', 1, true) or low == 'pc' then
            return true
        end
    end
    return #platforms == 0 and game.name ~= nil
end

-- How many of the mods he follows are among the ones updated lately.
local function updates(domain, tracked, latest)
    local follows, count, updated = {}, 0, 0
    for _, mod in ipairs(tracked) do
        if mod.domain_name == domain and mod.mod_id and not follows[mod.mod_id] then
            follows[mod.mod_id] = true
            count = count + 1
        end
    end
    for _, mod in ipairs(count > 0 and latest() or {}) do
        if follows[mod.mod_id] then
            updated = updated + 1
        end
    end
    return count, updated
end

local function refresh(p)
    local game = caddy.game(p)
    if not on_pc(game) then
        caddy.stop('Nexus Mods solo tiene juegos de PC, y este es de otra plataforma')
    end
    local handle = caddy.key('nexus-mods')
    local page, domain = page_of(game, handle)
    if not page then
        caddy.stop('Nexus Mods no tiene página de este juego')
    end
    local tracked = caddy.fetch({ url = API .. 'user/tracked_mods.json', auth_handle = handle }, KEEP) or {}
    local follows, updated = updates(domain, tracked, function()
        return caddy.fetch({ url = API .. 'games/' .. domain .. '/mods/latest_updated.json', auth_handle = handle }, KEEP) or {}
    end)
    local mods = tonumber(page.mods) or 0
    caddy.remember(game, 'mods', { domain = domain, mods = mods, follows = follows, updated = updated, at = caddy.now() })
    return caddy.finish(game, 'Nexus Mods: ' .. caddy.thousands(mods) .. ' mods' .. (follows > 0 and ', sigues ' .. follows
        .. ' y ' .. updated .. ' tienen novedades' or ''))
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

local function known(game)
    local data = caddy.recall(game, 'mods')
    return type(data) == 'table' and data.mods and data or nil
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if on_pc(game) then
                return caddy.button('nexus-mods.check', 'Buscar sus mods en Nexus Mods')
            end
        end,
        ['game.badges'] = function(game)
            local data = known(game)
            if data and data.updated > 0 then
                return 'badges', { badges = { { label = math.floor(data.updated) .. (data.updated == 1 and ' mod con novedades'
                    or ' mods con novedades'), tone = 'accent' } } }
            elseif data and data.mods > 0 then
                return 'badges', { badges = { { label = caddy.thousands(data.mods) .. ' mods' } } }
            end
        end,
        ['details.details'] = function(game)
            local data = known(game)
            if not data then
                return nil
            end
            local rows = { { label = 'Mods en Nexus Mods', value = caddy.thousands(data.mods) } }
            if data.follows > 0 then
                rows[#rows + 1] = { label = 'Mods que sigues', value = caddy.thousands(data.follows) }
                rows[#rows + 1] = { label = 'De ellos, con novedades', value = caddy.thousands(data.updated) }
            end
            rows[#rows + 1] = { label = 'Última consulta', value = caddy.day(data.at) }
            return 'metadata-rows', { rows = rows }
        end,
        ['settings.nexus-mods'] = caddy.totals,
    })
end
