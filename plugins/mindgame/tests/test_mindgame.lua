-- MindGame, against a stand-in for the app: tests/plugins/app.lua.
local function start()
    library({ id = 7, name = 'Faro' })
end

test('he says how a game is for him and takes a part of it back', function()
    start()
    same(view('details.details'), nil)
    same(view('details.notes'), nil, 'no buttons until he asks for them')
    same(press('mindgame.open').message, 'Elige cómo es Faro para ti al final de su página')
    same(press('mindgame.mood.2').message, 'Faro es relajante')
    press('mindgame.mood.6')
    same(view('details.details').payload.rows, { { label = 'Para ti es', value = 'Relajante, Nostálgico' }, { label = 'Apuntado el', value = '1/1/2026' } })
    same(view('details.notes').payload.actions[2], { id = 'mindgame.mood.2', label = 'Quitar «Relajante»' })
    same(press('mindgame.mood.2').message, 'Faro ya no es relajante')
    same(view('details.details').payload.rows[1].value, 'Nostálgico')
    press('mindgame.mood.done')
    same(view('details.notes'), nil)
    press('mindgame.mood.6')
    same(view('details.details'), nil)
end)

test('nothing is lost when it cannot be read, and an unknown button does nothing', function()
    start()
    press('mindgame.mood.1')
    local before = json_encode(kv)
    fails(press('mindgame.mood.99'), 'MindGame no conoce esa opción')
    refused['kv.get'] = 'failed'
    fails(press('mindgame.mood.3'), 'no se ha podido leer lo que habías apuntado; prueba otra vez')
    same(json_encode(kv), before)
end)

finish_tests()
