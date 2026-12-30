-- Metadata Utilities, against a stand-in for the app: tests/plugins/app.lua and shelf.lua. A proposal without `metadata`
-- replaces the lists it has.
local proposals

METHODS['games.propose'] = function(p)
    proposals = proposals + 1
    assert(#p.games <= 64)
    for _, change in ipairs(p.games) do
        about(change.game_id)
        for field, names in pairs(change) do
            if field ~= 'game_id' and not row.by_hand then
                row[field] = names
            end
        end
    end
    return { ok = true, accepted = true }
end

local function names(...)
    return json_array({ ... })
end

local function start()
    games({
        { id = 1, name = 'Faro', genres = names('🏰 Aventura', 'Puzle'), developers = names('Estudio Ánfora'), publishers = names('N+') },
        { id = 2, name = 'Mar', genres = names('Aventura', '🏰 Aventura'), developers = names('Estudio-Anfora'), publishers = names('N++') },
        { id = 3, name = 'Isla', genres = names('🏰 Aventura'), publishers = names('Estudio Ánfora'), is_hidden = true },
        { id = 4, name = 'Cala', genres = names('Aventura') },
    }, 3)
    proposals = 0
    press('metadata-utilities.look')
    run_queue()
end

local function buttons()
    local found = {}
    for i, action in ipairs(view('settings.metadata-utilities').payload.actions) do
        found[i] = action
    end
    return found
end

test('it finds the names, joins the pair he presses and looks again', function()
    start()
    local offered = buttons()
    same(#offered, 4)
    same(offered[1].label, 'Unificar los 2 de una vez')
    same(offered[2].label, '«Aventura» pasa a ser «🏰 Aventura» en 2 juegos')
    same(offered[3].label, '«Estudio-Anfora» pasa a ser «Estudio Ánfora» en 1 juego')
    same(press(offered[2].id).message, 'Nombres unificados en 2 juegos')
    same(shelf[2].genres, { '🏰 Aventura' })
    same(shelf[2].developers, { 'Estudio-Anfora' }, 'only the pair he pressed')
    run_queue()
    same(#buttons(), 2)
    fails(press(offered[3].id), 'la lista de nombres ha cambiado; abre otra vez los ajustes de este plugin')
end)

test('all at once, and what he wrote stays', function()
    start()
    shelf[4].by_hand = true
    same(press(buttons()[1].id).message, 'Nombres unificados en 1 juego; en 1 juego se quedan como los escribiste tú')
    same(shelf[2].developers, { 'Estudio Ánfora' })
    same(shelf[4].genres, { 'Aventura' })
    same(proposals, 1)
end)

test('a list with a name that is too long to be written back stays whole', function()
    start()
    local long = string.rep('a', 257)
    shelf[2].genres = names('Aventura', long)
    same(press(buttons()[2].id).message, 'Nombres unificados en 1 juego')
    same(shelf[2].genres, { 'Aventura', long })
    same(shelf[4].genres, { '🏰 Aventura' })
end)

test('it says nothing about games that it could not read again', function()
    start()
    local id = buttons()[1].id
    refused['games.query'] = 'failed'
    fails(press(id), 'no se ha podido leer tu biblioteca')
    same(proposals, 0)
end)

test('it says when a change could not be stored', function()
    start()
    refused['games.propose'] = 'failed'
    fails(press(buttons()[1].id), 'no se han podido cambiar todos los juegos; prueba otra vez')
end)

finish_tests()
