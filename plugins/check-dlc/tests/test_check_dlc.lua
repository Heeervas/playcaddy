local ACTION = 'check-dlc.check'
local STEAM = 'https://store.steampowered.com/api/appdetails?l=english&cc=US&appids=990001'

local function bought(dlc)
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({
        { game_id = 7, plugin_id = 'epic-library', store_game_id = 'abc' }, { game_id = 7, plugin_id = 'steam-library', store_game_id = '990001' },
    }) })
    on(STEAM, '{"990001":{"success":true,"data":{"name":"Moonlit Harbor 2","steam_appid":990001,"dlc":[' .. (dlc or '990002,990003') .. ']}}}')
end

test('counts the extras of a Steam game that is in two stores', function()
    bought()
    same(press(ACTION).message, 'Steam vende 2 extras')
    same(view('game.badges'), nil, 'the first look has nothing new')
    same(view('details.check-dlc').payload.rows, json_array({ { label = 'Extras en Steam', value = '2' }, { label = 'Mirado el', value = '1/1/2026' } }))
end)

test('says which are new since the last time', function()
    bought()
    press(ACTION)
    web = {}
    on(STEAM, '{"990001":{"success":true,"data":{"steam_appid":990001,"dlc":[990003,990004,990002]}}}')
    same(press(ACTION).message, 'Steam vende 3 extras, 1 nuevo')
    same(view('game.badges').payload.badges, json_array({ { label = '1 extra nuevo', tone = 'accent' } }))
    same(press(ACTION).message, 'Steam vende 3 extras')
    same(view('game.badges'), nil)
end)

test('a GOG game', function()
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({ { game_id = 7, plugin_id = 'gog-library', store_game_id = '1200000001' } }) })
    on('https://api.gog.com/products/1200000001', '{"id":1200000001,"dlcs":{"products":[{"id":1200000002,"link":"x"}]}}')
    same(view('game.context_actions').payload.actions[1].label, 'Mirar qué extras vende GOG')
    same(press(ACTION).message, 'GOG vende 1 extra')
    web = {}
    on('https://api.gog.com/', '{"id":1200000001,"dlcs":[]}')
    same(press(ACTION).message, 'GOG no vende extras de este juego')
end)

test('any other store', function()
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({ { game_id = 7, plugin_id = 'epic-library', store_game_id = 'abc' } }) })
    same(view('game.context_actions'), nil)
    fails(press(ACTION), 'este juego no es de Steam ni de GOG, y las otras tiendas no enseñan sus extras')
end)

test('what he sees', function()
    bought()
    same(view('game.context_actions').payload.actions[1].label, 'Mirar qué extras vende Steam')
    same(view('settings.check-dlc').payload.rows[1].value, 'Todavía ninguna')
end)

test('what is not a list of extras keeps the one it had', function()
    for _, body in ipairs({ '{"990001":{"success":true,"data":{"steam_appid":990001,"dlc":{}}}}', '{"990001":{"success":true,"data":{"steam_appid":990001,"dlc":"x"}}}',
        '{"990001":{"success":true,"data":{"steam_appid":990009,"dlc":[1]}}}', '{"990001":{"success":true,"data":{"steam_appid":990001,"dlc":[{}]}}}' }) do
        bought()
        press(ACTION)
        web = {}
        on(STEAM, body)
        same(press(ACTION).ok, false, body)
        bought()
        web = {}
        on(STEAM, body)
        same(press(ACTION).ok, false, body)
        same(view('details.check-dlc'), nil)
    end
    for _, body in ipairs({ '{"error":"unavailable"}', '{"id":1200000001}', '{"id":1200000001,"dlcs":{"products":{}}}', '{"id":5,"dlcs":[]}' }) do
        library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({ { game_id = 7, plugin_id = 'gog-library', store_game_id = '1200000001' } }) })
        on('https://api.gog.com/', '{"id":1200000001,"dlcs":{"products":[{"id":1200000002}]}}')
        press(ACTION)
        web = {}
        on('https://api.gog.com/', body)
        same(press(ACTION).ok, false, body)
        same(view('details.check-dlc').payload.rows[1].value, '1')
    end
end)

test('a list that cannot be read is not a first look', function()
    bought()
    press(ACTION)
    refused['kv.get'] = function(p)
        return p.key:find('^extras') and 'failed'
    end
    same(press(ACTION).ok, false)
end)

test('what it remembers of a game that he deleted is not shown on another', function()
    bought()
    press(ACTION)
    another_game()
    same(view('details.check-dlc'), nil)
end)

finish_tests()
