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

test('only retry a miss and verify the full title on the returned record', function()
    local api = 'https://api.rawg.io/api/games'
    local search = api .. '?page_size=20&search_precise=true&search='
    for short, title in pairs({ ['GTA VI'] = 'Grand Theft Auto 6', BG3 = "Baldur's Gate 3", RDR2 = 'Red Dead Redemption 2', TLOU = 'The Last of Us' }) do
        library({ id = 7, name = short })
        keys.rawg = true
        local found = json_encode({ results = { { id = 8, slug = 'correct', name = title } } })
        if short == 'GTA VI' then
            on(search .. 'GTA%20VI', '{"results":[{"name":"GTA V Mod"},{"name":"Grand Theft Auto IV"},{"name":"Grand Theft Auto"}]}')
            on(search .. 'Grand%20Theft%20Auto%20VI', found)
        else
            on(search .. short, found)
        end
        on(api .. '/correct', json_encode({ id = 8, name = title, metacritic = 91 }))
        same(press(ACTION).ok, true, short)
        same(row.critic_score, 91)
        same(#asked, short == 'GTA VI' and 3 or 2)
    end
end)

test('an empty search is a miss, a broken reply is not', function()
    library({ id = 7, name = 'Moonlit Harbor' })
    keys.rawg = true
    on('https://api.rawg.io/api/games?', '{"results":[]}')
    skips(press(ACTION), 'no_match', 'RAWG no tiene ningún juego que se llame exactamente así')
    web[1].body = '{}'
    fails(press(ACTION), 'RAWG ha contestado algo que no se entiende')
end)

test('what he sees', function()
    linked_game()
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de RAWG')
    same(view('settings.rawg-metadata').payload.rows[1].value, 'Todavía ninguna')
end)

test('a link to the game before it changes nothing', function()
    linked_game()
    row.name = 'Moonlit Harbor'
    skips(press(ACTION), 'no_match', 'el enlace a RAWG de este juego lleva a otro que se llama «Moonlit Harbor 2»')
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
    skips(press(ACTION), 'no_match', 'RAWG ha contestado con otro juego que se llama «Moonlit Harbor 3»')
    same(row.description, nil)
    by_name((RECORD:gsub('"id":1,', '"id":77,')))
    same(press(ACTION).ok, false, 'another number is another game')
    by_name(RECORD)
    row.release_date = '1999'
    skips(press(ACTION), 'no_match', 'RAWG tiene un juego con ese nombre, pero de otro año o de otra plataforma')
    same(row.description, nil)
    by_name(RECORD)
    row.release_date = '2024'
    same(press(ACTION).ok, true)
    same(row.critic_score, 88)
end)

test_link(ACTION, linked_game, 'RAWG', true)
test_key(ACTION, linked_game, 'RAWG')

test('search checks the requested role, key, host and retry envelope', function()
    linked_game()
    same(#search_art({ 'cover' }).candidates, 0)
    same(#asked, 0)
    local found = search_art({ 'background' }).candidates
    same(#found, 1)
    same(found[1].role, 'background')
    same(found[1].url, 'https://media.rawg.io/media/games/aa.jpg')
    same(found[1].source, 'rawg-metadata')
    same(asked[1].auth_handle, 'handle-rawg')
    web[1].body = RECORD:gsub('media%.rawg%.io', 'media.rawg.io.evil.test')
    same(#search_art({ 'background' }).candidates, 0)
    web[1].status, web[1].extra = 429, { retry_after_ms = 25000 }
    same(search_art({ 'background' }).retry_after_s, 25)
    keys = {}
    same(search_art({ 'background' }).ok, false)
    same(#asked, 3)
end)

finish_tests()
