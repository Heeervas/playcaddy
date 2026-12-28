-- How a game is for him, with an option for each feeling in its menu. His notes and his score are the app's own.
caddy.service('MindGame')

local MOODS = { 'Divertido', 'Relajante', 'Emocionante', 'Tenso', 'Triste', 'Nostálgico', 'Frustrante', 'Aburrido' }

-- { moods = { name, ... }, at }, or nothing.
local function felt(game)
    local kept, reason = caddy.recall(game, 'moods')
    if reason then
        caddy.stop(caddy.explain(reason, 'no se ha podido leer lo que habías apuntado; prueba otra vez'), reason)
    end
    return kept or { moods = {} }
end

local function has(kept, mood)
    for i, name in ipairs(kept.moods) do
        if name == mood then
            return i
        end
    end
end

local function toggle(game, mood)
    local kept = felt(game)
    local at = has(kept, mood)
    if at then
        table.remove(kept.moods, at)
    else
        kept.moods[#kept.moods + 1] = mood
    end
    caddy.remember(game, 'moods', #kept.moods > 0 and { moods = caddy.list(kept.moods), at = caddy.now() } or nil)
    return caddy.finish(nil, game.name .. (at and ' ya no es ' or ' es ') .. mood:lower())
end

function action_invoke(raw)
    return caddy.answer(raw, function(request)
        local game = caddy.game(request)
        local mood = MOODS[tonumber(request.action_id:match('^mindgame%.mood%.(%d+)$')) or 0]
        return toggle(game, mood or caddy.stop('MindGame no conoce esa opción'))
    end)
end

local function menu(game)
    local kept, actions = felt(game), {}
    for i, mood in ipairs(MOODS) do
        actions[i] = { id = 'mindgame.mood.' .. i, label = mood, on = has(kept, mood) ~= nil }
    end
    return 'actions', { actions = actions }
end

local function on_page(game)
    local kept = felt(game)
    if kept.at then
        return 'metadata-rows', { rows = {
            { label = 'Para ti es', value = table.concat(kept.moods, ', ') }, { label = 'Apuntado el', value = caddy.day(kept.at) },
        } }
    end
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = menu, ['details.details'] = on_page,
        ['settings.mindgame'] = function()
            return 'metadata-rows', { rows = { { label = 'Cómo es cada juego para ti', value = 'Se apunta desde el menú del juego' },
                { label = 'Tus notas y tu puntuación', value = 'Se escriben al editar el juego' } } }
        end,
    })
end
