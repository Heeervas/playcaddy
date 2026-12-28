test('says what the app cannot do yet, and offers no button', function()
    library({ id = 7, name = 'Moonlit Harbor 2' }, { { id = 3, role = 'cover', storage = 'file', origin = 'playnite', mime = 'image/jpeg' } })
    fails(press('media-tools.optimize_cover'), 'PlayCaddy todavía no sabe cambiar el tamaño de las imágenes')
    fails(press('media-tools.optimize_icon'), 'este juego no tiene icono')
    fails(press('media-tools.rotate'), 'esa tarea ya no existe')
    same(view('game.context_actions'), nil)
    same(#media, 1)
end)

test('a picture that cannot be looked for is not one that is missing', function()
    refused['games.query'] = 'failed'
    fails(press('media-tools.optimize_cover'), 'no se han podido mirar las imágenes de este juego; prueba otra vez')
end)

finish_tests()
