local ACTION = 'nexus-mods.check'
local API = 'https://api.nexusmods.com/v1/'

local function modded(name)
    library({ id = 7, name = name or 'Moonlit Harbor 2', platforms = json_array({ '1. PC (Windows)' }) })
    keys['nexus-mods'] = true
    on(API .. 'games/moonlitharbor2.json', '{"id":4,"name":"Moonlit Harbor 2","domain_name":"moonlitharbor2","mods":1204}')
    on(API .. 'user/tracked_mods.json', '[{"mod_id":5,"domain_name":"moonlitharbor2"},{"mod_id":6,"domain_name":"moonlitharbor2"},{"mod_id":7,"domain_name":"other"}]')
    on(API .. 'games/moonlitharbor2/mods/latest_updated.json', '[{"mod_id":7,"name":"x"},{"mod_id":6,"name":"y"}]')
end

test('counts the mods and the news of the followed ones', function()
    modded()
    same(press(ACTION).message, 'Nexus Mods: 1.204 mods, sigues 2 y 1 tienen novedades')
    same(asked[1].auth_handle, 'handle-nexus-mods')
    same(view('game.badges').payload.badges, json_array({ { label = '1 mod con novedades', tone = 'accent' } }))
    same(view('details.details').payload.rows, json_array({ { label = 'Mods en Nexus Mods', value = '1.204' }, { label = 'Mods que sigues', value = '2' },
        { label = 'De ellos, con novedades', value = '1' }, { label = 'Última consulta', value = '1/1/2026' } }))
end)

test('asks for no news when he follows nothing', function()
    modded()
    table.remove(web, 2)
    on(API .. 'user/tracked_mods.json', '[]')
    same(press(ACTION).message, 'Nexus Mods: 1.204 mods')
    same(#asked, 2)
    same(view('game.badges').payload.badges, json_array({ { label = '1.204 mods' } }))
end)

test('a page of another game is not taken for this one', function()
    modded()
    web = {}
    on(API .. 'games/moonlitharbor2.json', '{"name":"Moonlit Harbor II Redux","domain_name":"moonlitharbor2","mods":3}')
    fails(press(ACTION), 'Nexus Mods no tiene página de este juego')
    web = {}
    on(API, '{"message":"not found"}', 404)
    fails(press(ACTION), 'Nexus Mods no tiene página de este juego')
    same(view('game.badges'), nil)
end)

test('a page that he saved is the one, whatever its name', function()
    for _, url in ipairs({ 'https://www.nexusmods.com/skyrimspecialedition', 'https://www.nexusmods.com/games/skyrimspecialedition/',
        'https://www.nexusmods.com/skyrimspecialedition/mods/266?tab=files', 'https://nexusmods.com/games/skyrimspecialedition/mods' }) do
        modded('Skyrim')
        row.links = json_array({ { url = url } })
        on(API .. 'games/skyrimspecialedition.json', '{"name":"Skyrim Special Edition","domain_name":"skyrimspecialedition","mods":9}')
        same(press(ACTION).message, 'Nexus Mods: 9 mods', url)
    end
end)

test('finds the page under a shorter name only when a number says which game it is', function()
    modded('The Witcher 3: Wild Hunt')
    on(API .. 'games/witcher3.json', '{"name":"The Witcher 3","domain_name":"witcher3","mods":8}')
    on(API .. 'games/', '{}', 404)
    same(press(ACTION).message, 'Nexus Mods: 8 mods')
    same(asked[1].url, API .. 'games/thewitcher3wildhunt.json')
    modded('Fallout: New Vegas')
    on(API .. 'games/fallout.json', '{"name":"Fallout","domain_name":"fallout","mods":7}')
    on(API .. 'games/', '{}', 404)
    fails(press(ACTION), 'Nexus Mods no tiene página de este juego')
    same(#asked, 1)
end)

test('only a PC game has the button', function()
    modded()
    same(view('game.context_actions').payload.actions[1].label, 'Buscar sus mods en Nexus Mods')
    row.platforms = json_array({ 'Sony PlayStation 4' })
    same(view('game.context_actions'), nil)
    fails(press(ACTION), 'Nexus Mods solo tiene juegos de PC, y este es de otra plataforma')
    same(view('settings.nexus-mods').payload.rows[1].value, 'Todavía ninguna')
end)

test_key(ACTION, modded, 'Nexus Mods')
finish_tests()
