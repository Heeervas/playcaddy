-- Listicles, against a stand-in for the app: tests/plugins/app.lua and shelf.lua.
local function start(names)
    games({
        { id = 1, name = 'Faro', lists = json_array({ { name = 'Para el verano', place = 3 } }) }, { id = 2, name = 'Mar' },
        { id = 5, name = 'Isla', is_hidden = true, lists = json_array({ { name = 'Para el verano', place = 1 } }) },
    })
    initialize(json_encode({ protocol = 1, settings = { names = names } }))
    about(2)
end

-- The stand-in gives every game; the app only those of a list.
local every = METHODS['games.query']
METHODS['games.query'] = function(p)
    local reply = every(p)
    if p.in_lists then
        local some = json_array()
        for _, game in ipairs(reply.games) do
            some[#some + 1] = game.lists and game or nil
        end
        reply.games = some
    end
    return reply
end

local function labels()
    local found = {}
    for i, action in ipairs((view('game.context_actions') or { payload = { actions = {} } }).payload.actions) do
        found[i] = action.label
    end
    return table.concat(found, ', ')
end

test('the list from Playnite is there from the start, in his order', function()
    start()
    same(view('settings.listicles').payload, { items = { { title = 'Para el verano', subtitle = '1. Isla, 2. Faro' } } })
    same(labels(), 'Añadir a «Para el verano»')
    same(view('details.game-relations'), nil)
    about(1)
    same(view('details.game-relations').payload.items[1].subtitle, 'Puesto 2 de 2')
    same(labels(), 'Quitar de «Para el verano», Subir un puesto en «Para el verano»')
end)

test('he changes the list from Playnite and it stays as he left it', function()
    start()
    same(press('listicles.add.Para el verano').message, 'Mar está en «Para el verano»')
    same(press('listicles.add.Para el verano').ok, true, 'twice is once')
    same(press('listicles.up.Para el verano').message, 'Mar ha subido en «Para el verano»')
    about(5)
    same(press('listicles.remove.Para el verano').message, 'Isla ya no está en «Para el verano»')
    same(view('settings.listicles').payload.items[1].subtitle, '1. Mar, 2. Faro')
    same(kv.lists, { { name = 'Para el verano', ids = { 2, 1 } } })
end)

test('a new list is a name in the settings, and one that has games stays without it', function()
    start(' Con  amigos, para el VERANO,, ')
    same(labels(), 'Añadir a «Para el verano», Añadir a «Con amigos»')
    press('listicles.add.Con amigos')
    initialize('{"protocol":1,"settings":{}}')
    same(view('details.game-relations').payload.items, { { title = 'Con amigos', subtitle = 'Puesto 1 de 1' } })
end)

test('nothing is stored when the lists cannot be read or the list is gone', function()
    start()
    fails(press('listicles.add.Otra'), 'esa lista ya no está; abre otra vez el menú del juego')
    refused['kv.get'] = 'failed'
    fails(press('listicles.add.Para el verano'), 'no se han podido leer tus listas; prueba otra vez')
    same(kv.lists, nil)
end)

finish_tests()
