local ACTION = 'screenscraper-metadata.refresh'
local function record(system, year)
    return '{"id":"501","noms":[{"region":"eu","text":"Moonlit Harbor 2"},{"region":"us","text":"Moonlit Harbor 2"},{"region":"jp","text":"Tsuki no Minato"}],'
        .. '"systeme":{"id":"4","text":"' .. system .. '"},"editeur":{"id":"1","text":"Casa Faro"},"developpeur":{"id":"2","text":"Studio Faro"},'
        .. '"synopsis":[{"langue":"en","text":"Two harbors."},{"langue":"es","text":"Dos puertos."}],"dates":[{"region":"us","text":"' .. year .. '-05-01"},'
        .. '{"region":"jp","text":"' .. year .. '-04-08"}],"genres":[{"id":"1","noms":[{"langue":"en","text":"Adventure"},{"langue":"es","text":"Aventura"}]}],'
        .. '"medias":[{"type":"box-2D","url":"https://neoclone.screenscraper.fr/api2/mediaJeu.php?devid=x&media=box"}]}'
end

local function found_game()
    library({ id = 7, name = 'Moonlit Harbor 2', platforms = json_array({ 'Nintendo 64' }) })
    keys.screenscraper = true
    on('https://api.screenscraper.fr/api2/jeuRecherche.php?output=json&softname=PlayCaddy&recherche=Moonlit%20Harbor%202',
        '{"header":{"success":"true"},"response":{"jeux":[' .. record('Megadrive', 1999) .. ',' .. record('Nintendo 64', 1998) .. ']}}')
end

test('takes the game of his platform, in his language', function()
    found_game()
    same(press(ACTION).ok, true)
    same(asked[1].auth_handle, 'handle-screenscraper')
    same(row.description, 'Dos puertos.')
    same(row.release_date, '1998-04-08')
    same(row.genres, json_array({ 'Aventura' }))
    same(row.developers, json_array({ 'Studio Faro' }))
    same(next(imported), nil, 'an address with the account in it is never imported')
    same(press(ACTION).message, 'ScreenScraper: no había nada nuevo para este juego')
end)

test('looks for a dump without the marks of its file', function()
    found_game()
    row.name = 'Moonlit Harbor 2 (USA) (Rev 1) [!]'
    same(press(ACTION).ok, true)
    same(#asked, 1)
    same(row.release_date, '1998-04-08')
end)

test('a game of another platform changes nothing', function()
    found_game()
    row.platforms = json_array({ 'Sony PlayStation 2' })
    skips(press(ACTION), 'no_match', 'ScreenScraper tiene un juego con ese nombre, pero de otro año o de otra plataforma')
    same(row.description, nil)
end)

test('no game with that name', function()
    found_game()
    web = {}
    on('https://api.screenscraper.fr/', '{"response":{"jeux":[{}]}}')
    skips(press(ACTION), 'no_match', 'ScreenScraper no tiene ningún juego que se llame exactamente así')
end)

test('looks up an expanded franchise after a miss', function()
    library({ id = 7, name = 'GTA VI' })
    keys.screenscraper = true
    local search = 'https://api.screenscraper.fr/api2/jeuRecherche.php?output=json&softname=PlayCaddy&recherche='
    on(search .. 'GTA%20VI', '{"response":{"jeux":[]}}')
    on(search .. 'Grand%20Theft%20Auto%20VI', '{"response":{"jeux":[' .. record('Windows', 2026):gsub('Moonlit Harbor 2', 'Grand Theft Auto VI') .. ']}}')
    same(press(ACTION).ok, true)
    same(row.description, 'Dos puertos.')
    same(#asked, 2)
end)

test('what he sees', function()
    found_game()
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de ScreenScraper')
    same(view('settings.screenscraper-metadata').payload.rows[1].value, 'Todavía ninguna')
end)

test_key(ACTION, found_game, 'ScreenScraper')
finish_tests()
