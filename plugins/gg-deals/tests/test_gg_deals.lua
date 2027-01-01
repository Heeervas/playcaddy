local ACTION = 'gg-deals.refresh'
local function answer_with(prices)
    return '{"success":true,"data":{"990001":' .. prices .. '}}'
end

local function bought(prices)
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({ { game_id = 7, plugin_id = 'steam-library', store_game_id = '990001' } }) })
    keys['gg-deals'] = true
    on('https://api.gg.deals/v1/prices/by-steam-app-id/?region=es&ids=990001', answer_with(prices or '{"title":"Moonlit Harbor 2",'
        .. '"url":"https://gg.deals/game/moonlit-harbor-2/","prices":{"currentRetail":"1019.99","currentKeyshops":"7.05",'
        .. '"historicalRetail":"0.00","historicalKeyshops":null,"currency":"EUR"}}'))
end

test('keeps the prices of the Steam game', function()
    bought()
    same(press(ACTION).message, 'GG.deals: cuesta 1.019,99 €')
    same(asked[1].auth_handle, 'handle-gg-deals')
    same(view('game.badges').payload.badges, json_array({ { label = '1.019,99 €' } }))
    same(view('details.details').payload.rows, json_array({
        { label = 'Precio en tiendas oficiales', value = '1.019,99 €' }, { label = 'El más bajo en tiendas oficiales', value = 'Gratis' },
        { label = 'Precio en tiendas de claves', value = '7,05 €' }, { label = 'Precios del', value = '1/1/2026' },
    }))
end)

test('a game without prices', function()
    bought('null')
    fails(press(ACTION), 'GG.deals no sigue el precio de este juego')
    bought('{"prices":{"currentRetail":null,"currentKeyshops":null,"historicalRetail":null,"historicalKeyshops":null,"currency":"EUR"}}')
    fails(press(ACTION), 'GG.deals no tiene ahora ningún precio de este juego')
    same(view('game.badges'), nil)
end)

test('a game of another store', function()
    bought()
    row.sources[1].plugin_id = 'xbox-library'
    same(view('game.context_actions'), nil)
    fails(press(ACTION), 'este juego no es de tu biblioteca de Steam ni tiene un enlace a su página de Steam')
    row.links = json_array({ { name = 'Steam', url = 'https://store.steampowered.com/app/990001/x' } })
    same(view('game.context_actions').payload.actions[1].id, ACTION)
    same(press(ACTION).message, 'GG.deals: cuesta 1.019,99 €')
    same(view('game.badges').payload.badges[1].label, '1.019,99 €')
end)

test('what he sees', function()
    bought()
    same(view('game.context_actions').payload.actions[1].label, 'Mirar cuánto cuesta en GG.deals')
    same(view('settings.gg-deals').payload.rows[1].value, 'Todavía ninguna')
end)

test_key(ACTION, bought, 'GG.deals')
finish_tests()
