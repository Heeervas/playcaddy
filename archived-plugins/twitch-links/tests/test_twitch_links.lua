local ACTION = 'twitch-links.add'

local function played()
    library({ id = 7, name = "Capitán's Harbor: 2", links = json_array({ { name = 'Steam', url = 'https://store.steampowered.com/app/1' } }) })
    keys.twitch = true
    on("https://api.twitch.tv/helix/games?name=Capit%C3%A1n%27s%20Harbor%3A%202", '{"data":[{"id":"5","name":"Capitan\'s Harbor 2","box_art_url":"x","igdb_id":""}]}')
end

test('adds the link once Twitch confirms the page', function()
    played()
    same(press(ACTION).message, 'Twitch: enlace añadido')
    same(asked[1].auth_handle, 'handle-twitch')
    same(#row.links, 2)
    same(row.links[2].url, 'https://www.twitch.tv/directory/category/capitans-harbor-2')
    same(view('game.context_actions'), nil, 'no button once it is there')
    asked = {}
    same(press(ACTION).message, 'Este juego ya tiene su enlace a Twitch')
    same(#asked, 0)
    same(#row.links, 2)
end)

test('never makes up a page', function()
    played()
    web = {}
    on('https://api.twitch.tv/', '{"data":[]}')
    fails(press(ACTION), 'Twitch no tiene ninguna página que se llame exactamente así')
    same(#row.links, 1)
end)

test('says that his own links stay', function()
    played()
    by_hand.links = true
    same(press(ACTION).message, 'Los enlaces de este juego los pusiste tú, así que no se han tocado')
    same(#row.links, 1)
end)

test('what he sees', function()
    played()
    same(view('game.context_actions').payload.actions[1].label, 'Añadir el enlace a Twitch')
    same(view('settings.twitch-links').payload.rows[1].value, 'Todavía ninguna')
end)

test('what could not be read again is told as it is', function()
    played()
    refused['games.query'] = 'failed'
    same(press(ACTION).ok, false)
end)

test_key(ACTION, played, 'Twitch')
finish_tests()
