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

test('he says how he got it, changes it and takes it back', function()
    start({ source_names = json_array({ 'XCloud' }) })
    same(view('details.notes'), nil, 'no buttons until he asks for them')
    same(press('lootlog.open').message, 'Elige cómo conseguiste Faro al final de su página')
    same(#view('details.notes').payload.actions, 5)
    same(press('lootlog.record.gift').message, 'Faro: regalado')
    same(view('details.notes'), nil)
    same(row_shown(), 'Regalado, apuntado el 1/1/2026')
    same(view('settings.lootlog').payload.rows, { { label = 'Regalados', value = '1' } })
    press('lootlog.record.bought')
    same(view('settings.lootlog').payload.rows, { { label = 'Comprados', value = '1' } })
    press('lootlog.open')
    same(#view('details.notes').payload.actions, 6)
    press('lootlog.record.none')
    same(row_shown(), 'Con una suscripción (XCloud), según Playnite')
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
