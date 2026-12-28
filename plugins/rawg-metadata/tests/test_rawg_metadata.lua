local ACTION = 'rawg-metadata.refresh'
local RECORD = '{"id":1,"slug":"moonlit-harbor-2","name":"Moonlit Harbor 2","description":"<p>Two harbors.</p>","metacritic":88,"released":"2021-04-08",'
    .. '"background_image":"https://media.rawg.io/media/games/aa.jpg","rating":4.06,"platforms":[{"platform":{"id":4,"name":"PC"}}],'
    .. '"genres":[{"id":4,"name":"Action"}],"developers":[{"id":1,"name":"Studio Faro"}],"publishers":[{"id":2,"name":"Casa Faro"}]}'

local function linked_game()
    library({ id = 7, name = 'Moonlit Harbor 2', links = json_array({ { name = 'RAWG', url = 'https://rawg.io/games/moonlit-harbor-2' } }) })
    keys.rawg = true
    on('https://api.rawg.io/api/games/moonlit-harbor-2', RECORD)
end

test('fills the game its link names, with a key it never sees', function()
    linked_game()
    same(press(ACTION).ok, true)
    same(asked[1].auth_handle, 'handle-rawg')
    same(row.description, '<p>Two harbors.</p>')
    same(row.critic_score, 88)
    same(row.community_score, 81)
    same(row.release_date, '2021-04-08')
    same(row.genres, json_array({ 'Action' }))
    same(row.developers, json_array({ 'Studio Faro' }))
    same(imported.background, 'https://media.rawg.io/media/games/aa.jpg')
    same(press(ACTION).message, 'RAWG: no había nada nuevo para este juego')
end)

test('follows a game to its new address', function()
    linked_game()
    row.links[1].url = 'https://rawg.io/games/moonlit-2'
    on('https://api.rawg.io/api/games/moonlit-2', '{"redirect":true,"slug":"moonlit-harbor-2"}')
    same(press(ACTION).ok, true)
    same(row.critic_score, 88)
end)

test('uses the platform and the year between games of one name', function()
    library({ id = 7, name = 'Moonlit Harbor 2', release_date = '2021', platforms = json_array({ 'PC (Windows)' }) })
    keys.rawg = true
    on('https://api.rawg.io/api/games?', '{"count":3,"results":[{"slug":"a","name":"Moonlit Harbor 2","released":"1999-01-01","platforms":[{"platform":{"name":"PC"}}]},'
        .. '{"slug":"b","name":"Moonlit Harbor 2","released":"2021-04-08","platforms":[{"platform":{"name":"Nintendo Switch"}}]},'
        .. '{"id":1,"slug":"moonlit-harbor-2","name":"Moonlit Harbor 2","released":"2021-04-08","platforms":[{"platform":{"name":"PC"}}]}]}')
    on('https://api.rawg.io/api/games/moonlit-harbor-2', RECORD)
    same(press(ACTION).ok, true)
    same(row.release_date, '2021-04-08')
end)

test('what he sees', function()
    linked_game()
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de RAWG')
    same(view('settings.rawg-metadata').payload.rows[1].value, 'Todavía ninguna')
end)

test('a link to the game before it changes nothing', function()
    linked_game()
    row.name = 'Moonlit Harbor'
    same(press(ACTION).ok, false)
    same(row.description, nil)
end)

test('a new address that leads to another game changes nothing', function()
    local function by_name(record)
        library({ id = 7, name = 'Moonlit Harbor 2' })
        keys.rawg = true
        on('https://api.rawg.io/api/games?', '{"results":[{"id":1,"slug":"moonlit-2","name":"Moonlit Harbor 2"}]}')
        on('https://api.rawg.io/api/games/moonlit-2', '{"redirect":true,"slug":"moonlit-harbor-2"}')
        on('https://api.rawg.io/api/games/moonlit-harbor-2', record)
    end
    by_name((RECORD:gsub('"name":"Moonlit Harbor 2"', '"name":"Moonlit Harbor 3"')))
    same(press(ACTION).ok, false)
    same(row.description, nil)
    by_name((RECORD:gsub('"id":1,', '"id":77,')))
    same(press(ACTION).ok, false, 'another number is another game')
    by_name(RECORD)
    same(press(ACTION).ok, true)
end)

test_link(ACTION, linked_game, 'RAWG', true)
test_key(ACTION, linked_game, 'RAWG')
finish_tests()
