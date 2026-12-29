caddy.service('Now Playing')

-- One small file in the plugin's own folder, for OBS or a Discord bridge: the name of the game while he plays, empty the rest of the time.
local FILE = 'now-playing.txt'

local function write(name)
    local done, why = caddy.write('fs.write', { scope = 'now-playing', path = FILE, atomic = true, content = name })
    return done or caddy.stop('No se pudo escribir a qué estás jugando', why)
end

function job_run(raw)
    return caddy.answer(raw, function(request)
        local game = request.event == 'game.started' and request.game
        -- A hidden game is never named where others may see it.
        write(game and not game.is_hidden and caddy.plain(game.name or '') or '')
        return { ok = true }
    end)
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['settings.now-playing'] = function()
            return 'text', { text = 'Mientras juegas, el archivo ' .. FILE .. ' de su carpeta tiene el nombre del juego. '
                .. 'Cuando no juegas está vacío, y nunca nombra un juego oculto.' }
        end,
    })
end
