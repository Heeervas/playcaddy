-- Pictures of a game in the exact size of each place. It needs the app to convert them (`media.transform`), which
-- it cannot do yet: until then an action says so, and no button is offered.
caddy.service('Imágenes')

local PRESETS = {
    ['media-tools.optimize_cover'] = { role = 'cover', from = 'cover', width = 600, height = 900, name = 'portada' },
    ['media-tools.optimize_background'] = { role = 'background', from = 'background', width = 1920, height = 1080, name = 'fondo' },
    ['media-tools.optimize_icon'] = { role = 'icon', from = 'icon', width = 256, height = 256, name = 'icono' },
}

local function optimize(p)
    local game = caddy.game(p)
    local preset = PRESETS[p.action_id or p.kind] or caddy.stop('esa tarea ya no existe')
    local row, unseen = caddy.find_game(game.id, { 'id', 'media' })
    if not row then
        caddy.stop('no se han podido mirar las imágenes de este juego; prueba otra vez', unseen)
    end
    local source
    for _, media in ipairs(type(row.media) == 'table' and row.media or {}) do
        if media.role == preset.from then
            source = media
        end
    end
    if not source then
        caddy.stop('este juego no tiene ' .. preset.name)
    end
    local made, reason = caddy.write('media.transform', {
        game_id = game.id, media_id = source.id, width = preset.width, height = preset.height, fit = 'cover',
    })
    if not made or type(made.handle) ~= 'string' then
        caddy.stop('PlayCaddy todavía no sabe cambiar el tamaño de las imágenes', reason)
    end
    local kept, why = caddy.write('media.import', { game_id = game.id, role = preset.role, handle = made.handle })
    if not kept then
        caddy.stop(caddy.explain(why, 'no se ha podido guardar la imagen nueva'), why)
    end
    return caddy.finish(game, 'La imagen ya tiene el tamaño justo')
end

function metadata_resolve()
    return '{"ok":true,"skipped":true}'
end

function action_invoke(raw)
    return caddy.answer(raw, optimize)
end
job_run = action_invoke

function ui_resolve()
    return 'null'
end
