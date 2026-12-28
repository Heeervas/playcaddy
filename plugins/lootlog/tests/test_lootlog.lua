-- LootLog, against a stand-in for the app: tests/plugins/app.lua.
local function start(extra)
    local game = { id = 7, name = 'Faro' }
    for name, value in pairs(extra or {}) do
        game[name] = value
    end
    library(game)
end

local function row_shown()
    local shown = view('details.details')
    return shown and shown.payload.rows[1].value
end

test('what Playnite knew is there from the start, and nothing else is guessed', function()
    start({ source_names = json_array({ 'Xbox Game Pass' }) })
    same(row_shown(), 'Con una suscripción (Xbox Game Pass), según Playnite')
    start({ source_names = json_array({ 'Xbox' }), tags = json_array({ 'gift', 'bundle' }) })
    same(row_shown(), nil)
end)

local function ticked()
    local found = {}
    for _, action in ipairs(view('game.context_actions').payload.actions) do
        assert(type(action.on) == 'boolean', 'the menu stays open only for an option that is on or off')
        found[#found + 1] = action.on and action.label or nil
    end
    return table.concat(found, ', ')
end

test('he says how he got it in the menu, changes it and takes it back', function()
    start({ source_names = json_array({ 'XCloud' }) })
    same(#view('game.context_actions').payload.actions, 5)
    same(ticked(), '', 'what Playnite knew is not something he noted')
    same(press('lootlog.record.gift').message, 'Apuntado cómo conseguiste Faro: regalado')
    same(row_shown(), 'Regalado, apuntado el 1/1/2026')
    same(ticked(), 'Me lo regalaron')
    same(view('settings.lootlog').payload.rows, { { label = 'Regalados', value = '1' } })
    press('lootlog.record.bought')
    same(ticked(), 'Lo compré')
    same(view('settings.lootlog').payload.rows, { { label = 'Comprados', value = '1' } })
    same(press('lootlog.record.bought').message, 'Olvidado cómo conseguiste Faro')
    same(ticked(), '')
    same(row_shown(), 'Con una suscripción (XCloud), según Playnite')
    fails(press('lootlog.record.none'), 'LootLog no conoce esa opción')
end)

test('what he had said is not lost when it cannot be read', function()
    start()
    press('lootlog.record.free')
    local before = json_encode(kv)
    refused['kv.get'] = 'failed'
    fails(press('lootlog.record.gift'), 'no se ha podido leer lo que habías apuntado; prueba otra vez')
    same(json_encode(kv), before)
end)

finish_tests()
