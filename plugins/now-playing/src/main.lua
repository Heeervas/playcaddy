-- What he is playing, for OBS or Discord. It needs two things that the app does not have yet: see README.md.
function ui_resolve(raw)
    return caddy.show(raw, {
        ['settings.now-playing'] = function()
            return 'text', { text = 'Todavía no hace nada: PlayCaddy aún no avisa a los complementos cuando empiezas o terminas de jugar.' }
        end,
    })
end
