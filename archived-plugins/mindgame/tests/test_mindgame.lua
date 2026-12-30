-- MindGame, against a stand-in for the app: tests/plugins/app.lua.
local function start()
    library({ id = 7, name = 'Faro' })
end

local function ticked()
    local found = {}
    for _, action in ipairs(view('game.context_actions').payload.actions) do
        assert(type(action.on) == 'boolean', 'the menu stays open only for an option that is on or off')
        found[#found + 1] = action.on and action.label or nil
    end
    return table.concat(found, ', ')
end

test('he says how a game is for him in its menu and takes a part of it back', function()
    start()
    same(view('details.details'), nil)
    same(#view('game.context_actions').payload.actions, 8)
    same(ticked(), '')
    same(press('mindgame.mood.2').message, 'Faro es relajante')
    press('mindgame.mood.6')
    same(view('details.details').payload.rows, { { label = 'Para ti es', value = 'Relajante, Nostálgico' }, { label = 'Apuntado el', value = '1/1/2026' } })
    same(ticked(), 'Relajante, Nostálgico')
    same(press('mindgame.mood.2').message, 'Faro ya no es relajante')
    same(view('details.details').payload.rows[1].value, 'Nostálgico')
    press('mindgame.mood.6')
    same(view('details.details'), nil)
    same(ticked(), '')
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
