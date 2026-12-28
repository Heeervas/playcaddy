-- Mods for a game on Nexus Mods, and which of the ones the owner follows were updated. The app adds his key.
-- 20,000 requests a day, then 500 an hour:
-- https://help.nexusmods.com/article/105-i-have-reached-a-daily-or-hourly-limit-api-requests-have-been-consumed-rate-limit-exceeded-what-does-this-mean
caddy.service('Nexus Mods', 1)

local API = 'https://api.nexusmods.com/v1/'
local KEEP = { name = true, domain_name = true, mods = true, mod_id = true }

-- Nexus Mods names its pages after the title, without spaces: a guess that its answer has to confirm.
local function domain_of(game)
    return caddy.linked(game, '^https?://w*%.?nexusmods%.com/([%l%d]+)/?$') or (caddy.metadata.title_key(game.name):gsub('[^%l%d]', ''))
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
    local domain = domain_of(game)
    if not string.match(domain, '^[%l%d]+$') then
        caddy.stop('Nexus Mods no tiene página de este juego')
    end
    local handle = caddy.key('nexus-mods')
    local page = caddy.fetch({ url = API .. 'games/' .. domain .. '.json', auth_handle = handle }, KEEP)
    if not page or caddy.metadata.title_key(page.name) ~= caddy.metadata.title_key(game.name) then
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
