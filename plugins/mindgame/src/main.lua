-- How a game made him feel, with a button for each feeling. His notes and his score are the app's own.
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
        if request.action_id == 'mindgame.open' then
            caddy.store('open', game.id)
            return caddy.finish(nil, 'Elige cómo es ' .. game.name .. ' para ti al final de su página')
        end
        local choice = request.action_id:match('^mindgame%.mood%.(%a+)$')
        if choice == 'done' then
            caddy.store('open', nil)
            return caddy.finish(nil, 'Apuntado cómo es ' .. game.name .. ' para ti')
        end
        local mood = MOODS[tonumber(request.action_id:match('^mindgame%.mood%.(%d+)$')) or 0]
        return toggle(game, mood or caddy.stop('MindGame no conoce esa opción'))
    end)
end

local function choices(game)
    if caddy.load('open') ~= game.id then
        return nil
    end
    local kept, actions = felt(game), {}
    for i, mood in ipairs(MOODS) do
        actions[i] = { id = 'mindgame.mood.' .. i, label = has(kept, mood) and 'Quitar «' .. mood .. '»' or mood }
    end
    actions[#actions + 1] = { id = 'mindgame.mood.done', label = 'Ya está' }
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
        ['game.context_actions'] = function()
            return caddy.button('mindgame.open', 'Apuntar cómo es para mí')
        end,
        ['details.details'] = on_page, ['details.notes'] = choices,
        ['settings.mindgame'] = function()
            return 'metadata-rows', { rows = { { label = 'Cómo es cada juego para ti', value = 'Se apunta desde el menú del juego' },
                { label = 'Tus notas y tu puntuación', value = 'Se escriben al editar el juego' } } }
        end,
    })
end
