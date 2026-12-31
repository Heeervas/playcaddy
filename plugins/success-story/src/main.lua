-- The owner's achievements in his Steam games. The app adds his key and his Steam number to each request.
-- Its terms allow 100,000 requests a day.
caddy.service('Steam', 1)

local API = 'https://api.steampowered.com/ISteamUserStats/'
-- The achievements that came from Playnite are filed under this name, with the same keys that Steam gives.
local FILED_AS = 'successstory'
local MIN_SESSION_SECONDS = 30

local function app_of(game)
    return caddy.store_id(game, 'steam-library')
end

-- Steam has had achievements since 2007. A date before that, or still to come, is no date.
local function moment(seconds)
    if type(seconds) ~= 'number' or seconds < 1167609600 or seconds > caddy.now() + 86400 then
        return nil
    end
    local day, month, year = string.match(caddy.day(seconds), '^(%d+)/(%d+)/(%d+)$')
    local rest = seconds % 86400
    return string.format('%s-%02d-%02dT%02d:%02d:%02dZ', year, tonumber(month), tonumber(day),
        math.floor(rest / 3600), math.floor(rest / 60) % 60, rest % 60)
end

-- Names, texts and pictures of every achievement of the game.
local function schema(app, handle)
    local body = caddy.fetch({ url = API .. 'GetSchemaForGame/v2/?l=spanish&appid=' .. app, auth_handle = handle }, {
        game = true, availableGameStats = true, achievements = true, name = true, displayName = true, description = true,
        hidden = true, icon = true, icongray = true,
    })
    local game = body and body.game
    local stats = type(game) == 'table' and game.availableGameStats
    return type(stats) == 'table' and type(stats.achievements) == 'table' and stats.achievements or {}
end

local function unlocked(app, handle)
    local body = caddy.fetch({ url = API .. 'GetPlayerAchievements/v1/?appid=' .. app, auth_handle = handle }, {
        playerstats = true, success = true, achievements = true, apiname = true, achieved = true, unlocktime = true,
    })
    local stats = body and body.playerstats
    if type(stats) ~= 'table' or stats.success ~= true or type(stats.achievements) ~= 'table' then
        caddy.stop('Steam no enseña tus logros de este juego; mira si tu perfil es público')
    end
    local out = {}
    for _, item in ipairs(stats.achievements) do
        local name = type(item) == 'table' and (item.achieved == 0 or item.achieved == 1) and item.apiname
        if name then
            -- Two answers about one achievement say nothing about it.
            out[name] = out[name] == nil and item or false
        end
    end
    return out
end

local function rarity(app)
    local body = caddy.fetch({ url = API .. 'GetGlobalAchievementPercentagesForApp/v2/?gameid=' .. app },
        { achievementpercentages = true, achievements = true, name = true, percent = true })
    local rates = body and body.achievementpercentages
    local out = {}
    for _, item in ipairs(type(rates) == 'table' and type(rates.achievements) == 'table' and rates.achievements or {}) do
        local percent = tonumber(item.percent)
        out[item.name or ''] = percent and percent >= 0 and percent <= 100 and percent or nil
    end
    return out
end

local function steam_handle(auto)
    if not auto then
        return caddy.key('steam')
    end
    local reply = caddy.call('auth.request', { provider = 'steam', interactive = false })
    if reply and reply.ok == true and type(reply.handle) == 'string' then
        return reply.handle
    end
    caddy.skip('missing_credentials', 'faltan las credenciales de Steam')
end

local function refresh(p)
    local auto = p.event == 'game.session_ended' or p.kind == 'game.session_ended'
    if auto and type(p.duration_s) == 'number' and p.duration_s < MIN_SESSION_SECONDS then
        caddy.skip('short_session', 'sesión demasiado corta')
    end
    local game = caddy.game(p)
    local app = app_of(game)
    if not app then
        if auto then
            caddy.skip('not_applicable', 'este juego no es de tu biblioteca de Steam')
        end
        caddy.stop('este juego no es de tu biblioteca de Steam')
    end
    local handle = steam_handle(auto)
    local list = schema(app, handle)
    if #list == 0 then
        if auto then
            caddy.skip('no_achievements', 'este juego no tiene logros en Steam')
        end
        caddy.stop('este juego no tiene logros en Steam')
    end
    local mine, rates = unlocked(app, handle), rarity(app)
    local rows, count = caddy.list(), 0
    for _, item in ipairs(list) do
        -- What the answer leaves out stays as it is stored: it may be one that he has.
        local own = mine[item.name]
        if own then
            local done = own.achieved == 1
            count = count + (done and 1 or 0)
            rows[#rows + 1] = {
                key = item.name, name = item.displayName, description = item.description,
                unlocked_icon = item.icon, locked_icon = item.icongray, unlocked = done,
                unlocked_at = done and moment(own.unlocktime) or nil, hidden = item.hidden and item.hidden == 1, rarity_percent = rates[item.name],
            }
        end
    end
    if #rows == 0 then
        caddy.stop('Steam no ha contestado con tus logros de este juego; prueba más tarde')
    end
    local reply, reason = caddy.write('achievements.upsert', { game_id = game.id, provider = FILED_AS, achievements = rows })
    if not reply then
        caddy.stop(caddy.explain(reason, 'PlayCaddy no ha podido guardar los logros'), reason)
    end
    if #rows < #list then
        return caddy.finish(game, 'Steam solo ha contestado con ' .. #rows .. ' de ' .. #list .. ' logros; los demás se quedan como estaban')
    end
    caddy.remember(game, 'achievements', { unlocked = count, total = #rows, at = caddy.now() })
    return caddy.finish(game, 'Steam: ' .. count .. ' de ' .. #rows .. ' logros conseguidos')
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

local function known(game)
    local data = caddy.recall(game, 'achievements')
    return type(data) == 'table' and tonumber(data.total) and data.total > 0 and data or nil
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if app_of(game) then
                return caddy.button('success-story.refresh', 'Actualizar los logros de Steam')
            end
        end,
        ['game.badges'] = function(game)
            local data = known(game)
            if data then
                return 'badges', { badges = { { label = math.floor(data.unlocked) .. ' de ' .. math.floor(data.total) .. ' logros' } } }
            end
        end,
        ['details.success-story'] = function(game)
            local data = known(game)
            if data then
                return 'progress', {
                    label = 'Logros a ' .. caddy.day(data.at), current = data.unlocked, total = data.total, unit = 'logros',
                }
            end
        end,
        ['fullscreen.game'] = function(game)
            local data = known(game)
            if data then
                return 'cards', { cards = { { title = 'Logros', subtitle = math.floor(data.unlocked) .. ' de ' .. math.floor(data.total),
                    badge = math.floor(100 * data.unlocked / data.total) .. ' %' } } }
            end
        end,
        ['settings.success-story'] = caddy.totals,
    })
end
