local ACTION = 'steam-metadata.refresh'
local DETAILS = 'https://store.steampowered.com/api/appdetails?l=english&cc=US&appids=990001'
local RECORD = '{"990001":{"success":true,"data":{"type":"game","name":"Moonlit Harbor 2","steam_appid":990001,"dlc":[990002],'
    .. '"about_the_game":"<h1>Sail<\\/h1><p>Two harbors &amp; one moon.<\\/p>","developers":["Studio Faro"],"publishers":["Casa Faro"],'
    .. '"metacritic":{"score":88,"url":"https:\\/\\/example.test"},"categories":[{"id":2,"description":"Single-player"}],'
    .. '"genres":[{"id":"1","description":"Action"},{"id":"4","description":"Casual"}],'
    .. '"screenshots":[{"id":0,"path_full":"https:\\/\\/example.test\\/s.jpg"}],"release_date":{"coming_soon":false,"date":"Apr 8, 2021"},'
    .. '"background_raw":"https:\\/\\/store.akamai.steamstatic.com\\/images\\/bg.jpg?t=1"}}}'

local function bought()
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({
        { game_id = 7, plugin_id = 'epic-library', store_game_id = 'abc' },
        { game_id = 7, plugin_id = 'steam-library', store_game_id = '990001' },
    }) })
    on(DETAILS, RECORD)
end

test('fills an empty Steam game from its own number', function()
    bought()
    same(press(ACTION).ok, true)
    same(#asked, 1, 'one request')
    same(row.description, '<h1>Sail</h1><p>Two harbors &amp; one moon.</p>')
    same(row.release_date, '2021-04-08')
    same(row.critic_score, 88)
    same(row.genres, json_array({ 'Action', 'Casual' }))
    same(row.features, json_array({ 'Single-player' }))
    same(row.developers, json_array({ 'Studio Faro' }))
    same(row.publishers, json_array({ 'Casa Faro' }))
    same(row.links[1].url, 'https://store.steampowered.com/app/990001')
    local art = 'https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/990001/'
    same(imported.cover, art .. 'library_600x900_2x.jpg')
    same(imported.background, 'https://store.akamai.steamstatic.com/images/bg.jpg?t=1')
    same(imported.logo, art .. 'logo.png')
    same(said_line, 'Steam ha puesto la descripción, la fecha, la nota de la crítica, los géneros, el estudio, la editora, '
        .. 'las características, un enlace, la portada, el fondo y el logotipo')
end)

test('pr37a: Steam skips an icon-only refresh without substituting store artwork', function()
    bought()
    local result = json_decode(metadata_resolve(json_encode({ game_id = row.id, game = row, now_s = NOW_S,
        images_only = true, fields = json_array(), roles = { 'icon' } })))
    same(result.status, 'skipped')
    same(#asked, 0)
    same(next(imported), nil)
end)

test('only an allowed raw background takes precedence over the library hero', function()
    bought()
    web[1].body = RECORD:gsub('store%.akamai%.steamstatic%.com', 'shared.fastly.steamstatic.com')
    same(press(ACTION).ok, true)
    same(imported.background, 'https://shared.fastly.steamstatic.com/images/bg.jpg?t=1')
    bought()
    web[1].body = RECORD:gsub('steamstatic%.com', 'steamstatic.com.evil.test')
    same(press(ACTION).ok, true)
    same(imported.background, 'https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/990001/library_hero.jpg')
end)

test('a second time changes nothing', function()
    bought()
    press(ACTION)
    local before = json_encode(row)
    imported = {}
    same(press(ACTION).message, 'Steam: no había nada nuevo para este juego')
    same(json_encode(row), before)
    same(next(imported), nil)
end)

test('his lists, pictures and own words stay', function()
    bought()
    row.genres, row.description, by_hand.description = json_array({ '🎯 Acción' }), 'Lo mío', true
    media = { { id = 1, role = 'background' } }
    press(ACTION)
    same(row.genres, json_array({ '🎯 Acción' }))
    same(row.description, 'Lo mío')
    same(imported.background, nil)
    same(said_line:match('ha puesto ([^;]*)'):find('descripción', 1, true), nil)
end)

test('finds by name only the same title of the same year', function()
    library({ id = 7, name = 'Moonlit Harbor™ 2', release_date = '2021-04-08' })
    on('https://store.steampowered.com/api/storesearch/', '{"total":2,"items":[{"type":"app","name":"Moonlit Harbor","id":990000},'
        .. '{"type":"app","name":"Moonlit Harbor 2","id":990001}]}')
    on(DETAILS, RECORD)
    same(press(ACTION).ok, true)
    same(row.critic_score, 88)
    library({ id = 7, name = 'Moonlit Harbor 2', release_date = '1994-01-01' })
    on('https://store.steampowered.com/api/storesearch/', '{"items":[{"type":"app","name":"Moonlit Harbor 2","id":990001}]}')
    on(DETAILS, RECORD)
    skips(press(ACTION), 'no_match', 'Steam tiene un juego con ese nombre, pero de otro año o de otra plataforma')
    same(row.critic_score, nil)
end)

test('expands the search but never retries a rate limit', function()
    local search = 'https://store.steampowered.com/api/storesearch/?l=english&cc=US&term='
    library({ id = 7, name = 'GTA VI' })
    on(search .. 'GTA%20VI', '{}', 429)
    same(press(ACTION).ok, false)
    same(#asked, 1)
    library({ id = 7, name = 'GTA VI' })
    on(search .. 'GTA%20VI', '{"items":[{"type":"app","name":"GTA V","id":1}]}')
    on(search .. 'Grand%20Theft%20Auto%20VI', '{"items":[{"type":"app","name":"Grand Theft Auto VI","id":990001}]}')
    on(DETAILS, (RECORD:gsub('Moonlit Harbor 2', 'Grand Theft Auto 6')))
    same(press(ACTION).ok, true)
    same(row.critic_score, 88)
    same(#asked, 3)
end)

test('does not choose between two games of one name', function()
    library({ id = 7, name = 'Moonlit Harbor 2' })
    on('https://store.steampowered.com/api/storesearch/', '{"items":[{"type":"app","name":"Moonlit Harbor 2","id":1},'
        .. '{"type":"app","name":"Moonlit Harbor 2","id":2}]}')
    skips(press(ACTION), 'ambiguous', 'Steam tiene 2 juegos con ese nombre y no está claro cuál es el tuyo')
end)

test('a saved link says which game it is, whatever he calls it', function()
    library({ id = 7, name = 'Desierto', links = json_array({ { name = 'Steam', url = 'https://store.steampowered.com/app/990001/x' } }) })
    on(DETAILS, RECORD)
    same(press(ACTION).ok, true)
    same(row.critic_score, 88)
    same(row.name, 'Desierto')
    same(#asked, 1)
end)

test('an artwork search offers what Steam has for a part of the title', function()
    library({ id = 7, name = 'The Elder Scrolls V' })
    on('https://store.steampowered.com/api/storesearch/', '{"items":[{"type":"app","name":"The Elder Scrolls V: Skyrim Special Edition","id":489830}]}')
    local found = search_art({ 'cover' })
    same(found.reason, 'no_match')
    same(found.suggestions, json_array({ { name = 'The Elder Scrolls V: Skyrim Special Edition', url = 'https://store.steampowered.com/app/489830' } }))
    same(press(ACTION).status, 'skipped', 'a refresh never takes it by itself')
    same(row.description, nil)
end)

test('a game that is no longer sold', function()
    bought()
    web = {}
    on(DETAILS, '{"990001":{"success":false}}')
    skips(press(ACTION), 'no_match', 'Steam no tiene ficha de este juego; puede que ya no esté a la venta')
end)

test('an answer that is not the data', function()
    bought()
    web = {}
    on(DETAILS, '<!DOCTYPE html><p>Hola</p>')
    fails(press(ACTION), 'Steam ha contestado algo que no se entiende')
    web = {}
    on(DETAILS, 'x', 503)
    fails(press(ACTION), 'Steam tiene un problema en este momento (respuesta 503); prueba más tarde')
end)

test('a queued job finds the game by itself', function()
    bought()
    same(queued('steam-metadata.refresh').ok, true)
    same(row.critic_score, 88)
end)

test('what he sees', function()
    bought()
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de Steam')
    same(view('settings.steam-metadata').payload.rows, json_array({ { label = 'Última consulta', value = 'Todavía ninguna' } }))
    press(ACTION)
    same(view('settings.steam-metadata').payload.rows, json_array({ { label = 'Última consulta', value = '1/1/2026' },
        { label = 'Juegos consultados', value = '1' } }))
    same(view('home.sections'), nil)
end)

test('a game of a console only is not looked for by its name', function()
    row.sources, row.links, row.platforms = nil, nil, json_array({ 'Nintendo Switch' })
    same(view('game.context_actions'), nil)
    skips(press(ACTION), 'not_applicable', 'Steam solo tiene juegos de PC, y este es de otra plataforma')
    row.platforms = json_array({ 'Nintendo Switch', 'PC (Windows)' })
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de Steam')
end)

test('two links to different games say nothing, and the title decides again', function()
    bought()
    row.sources, row.name = nil, 'Moonlit Harbor'
    row.links = json_array({ { url = 'https://store.steampowered.com/app/990001/x' }, { url = 'https://store.steampowered.com/app/5' } })
    on('https://store.steampowered.com/api/storesearch/', '{"items":[{"type":"app","name":"Moonlit Harbor 2","id":990001}]}')
    same(press(ACTION).reason, 'no_match')
    same(row.description, nil)
    row.links = json_array({ { name = 'Steam', url = 'https://store.steampowered.com/app/990001/x' } })
    row.name = 'Moonlit Harbor 2: Game of the Year Edition'
    same(press(ACTION).ok, true, 'an edition is the same game')
end)

test('a record of another game changes nothing', function()
    bought()
    web = {}
    on(DETAILS, (RECORD:gsub('"steam_appid":990001', '"steam_appid":990009')))
    same(press(ACTION).ok, false)
    same(row.description, nil)
    same(next(imported), nil)
    bought()
    row.sources[2].store_game_id = '0'
    web[1].start, web[1].body = DETAILS:gsub('990001', '0'), RECORD:gsub('990001', '0')
    same(press(ACTION).ok, false)
    same(next(imported), nil)
end)

test('a description without a word gives way to the short one, and never replaces his', function()
    bought()
    web = {}
    local empty = RECORD:gsub('"about_the_game":"[^"]*"', '"about_the_game":"<p>&nbsp;<\\\\/p><br>","short_description":"Two harbors."')
    on(DETAILS, empty)
    press(ACTION)
    same(row.description, 'Two harbors.')
    for _, code in ipairs({ '<style>p{color:red}</style>', '<SCRIPT async>if (a > 1) { go() }</SCRIPT > ', '<style>p{color:red}' }) do
        bought()
        web = {}
        on(DETAILS, (empty:gsub('<p>&nbsp;<\\\\/p><br>', (code:gsub('"', '\\\\%0')))))
        press(ACTION)
        same(row.description, 'Two harbors.', code)
    end
    web, row.description = {}, 'Lo de antes'
    on(DETAILS, (empty:gsub('Two harbors%.', ' ')))
    press(ACTION)
    same(row.description, 'Lo de antes')
end)

test('says what was saved, what stayed and what could not be done', function()
    bought()
    refused['media.import'] = 'bad_media'
    same(press(ACTION).ok, true)
    same(said_line:find('; no ha podido traer la portada, el fondo y el logotipo: ese archivo no es una imagen', 1, true) ~= nil, true, said_line)
    same(press(ACTION).ok, false, 'nothing but a picture that could not be brought')
    bought()
    row = { id = 7, name = row.name, sources = row.sources, description = 'Lo mío' }
    by_hand = { description = true }
    press(ACTION)
    same(said_line:find('; se queda lo que ya tenías en la descripción', 1, true) ~= nil, true, said_line)
end)

test('what could not be read again is not told as saved', function()
    bought()
    refused['games.query'] = function(p)
        return row.critic_score and 'failed'
    end
    same(press(ACTION).ok, false)
end)

test_link(ACTION, function()
    bought()
    row.sources, row.links = nil, json_array({ { name = 'Steam', url = 'https://store.steampowered.com/app/990001/x' } })
end, 'Steam')

test('search offers official originals and a validated raw alternative without importing', function()
    bought()
    local base = 'https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/990001/'
    local found = search_art({ 'cover', 'background', 'logo' }).candidates
    same(#found, 4)
    same(found[1].url, base .. 'library_600x900_2x.jpg')
    same(found[2].url, 'https://store.akamai.steamstatic.com/images/bg.jpg')
    same(found[3].url, base .. 'library_hero.jpg')
    same(found[4].url, base .. 'logo.png')
    same(found[4].source, 'steam-metadata')
    same(#search_art({ 'background', 'background' }, 1).candidates, 1)
    web[1].body = RECORD:gsub('%?t=1', '?token=private')
    local public = search_art({ 'background' }).candidates
    same(#public, 1)
    same(public[1].url, base .. 'library_hero.jpg')
    web[1].body = RECORD:gsub('steamstatic%.com', 'steamstatic.com.evil.test')
    local fallback = search_art({ 'background' }).candidates
    same(#fallback, 1)
    same(fallback[1].url, base .. 'library_hero.jpg')
end)

test('search rejects invalid subjects, roles, limits and mismatched Steam records', function()
    bought()
    for _, request in ipairs({ '{}', '{"game_id":7,"roles":"cover"}', '{"game_id":7,"roles":["cover"],"game":{"id":8}}' }) do
        same(json_decode(media_search(request)).ok, false)
    end
    for _, limit in ipairs({ 0, -1, 1.5, '2' }) do
        same(search_art({ 'cover' }, limit).ok, false)
    end
    row.sources[2].store_game_id = '0'
    same(search_art({ 'cover' }).ok, false)
    same(#asked, 0)
    bought()
    web[1].body = RECORD:gsub('"steam_appid":990001', '"steam_appid":990009')
    fails(search_art({ 'cover' }), 'Steam ha contestado con otro juego')
end)

local REVIEWS = 'steam-metadata.reviews'
local DLC = 'steam-metadata.dlc'
local REVIEW_URL = 'https://api.steampowered.com/IUserReviewsService/GetAppReviews/v1/?input_json=%7B%22appid%22%3A990001%2C'
local SUMMARY = '{"review_score_desc":"Muy positivas","total_positive":1940,"total_negative":60}'

test('Steam reviews and DLC coexist without applying metadata or refreshing from the page', function()
    bought()
    local actions = view('game.context_actions').payload.actions
    same({ actions[1].id, actions[2].id, actions[3].id }, { ACTION, REVIEWS, DLC })
    same(view('details.review-viewer'), nil)
    same(view('details.check-dlc'), nil)
    same(#asked, 0)
    on(REVIEW_URL, '{"response":{"query_summary":' .. SUMMARY .. ',"reviews":['
        .. '{"review":"[b]Great[/b]\\n<i>sea</i> [spoiler]yes[/spoiler]","voted_up":true,"votes_up":12},'
        .. '{"review":"  "},{"review":"No.","voted_up":false}]}}')
    same(press(REVIEWS).message, 'Steam: 2.000 reseñas, el 97 % positivas')
    same(kv['reviews:990001'].good, 1940)
    same(asked[1].auth_handle, nil)
    same(view('details.review-viewer').payload.items, json_array({
        { title = 'Muy positivas · 97 %', subtitle = '1.940 positivas y 60 negativas', meta = '1/1/2026' },
        { title = 'Great sea yes', subtitle = 'Lo recomienda', meta = 'Útil para 12' },
        { title = 'No.', subtitle = 'No lo recomienda' },
    }))
    same(press(DLC).message, 'Steam vende 1 extra')
    same(#view('game.badges').payload.badges, 1)
    web[1].body = RECORD:gsub('990002', '990003,990002')
    same(press(DLC).message, 'Steam vende 2 extras, 1 nuevo')
    same(view('game.badges').payload.badges, json_array({
        { label = 'Muy positivas · 97 %' }, { label = '1 extra nuevo', tone = 'accent' },
    }))
    same(view('details.check-dlc').payload.rows[2].value, '1')
    same(press(DLC).message, 'Steam vende 2 extras')
    same(#view('game.badges').payload.badges, 1)
    same(#asked, 4)
    same(row.description, nil)
    same(next(imported), nil)
end)

test('only three nonempty excerpts, cut between UTF-8 letters even in long reviews', function()
    bought()
    local long = '{"review":"a' .. string.rep('ñ', 400) .. '","voted_up":true}'
    on(REVIEW_URL, '{"query_summary":' .. SUMMARY .. ',"reviews":[' .. string.rep(long .. ',', 9) .. long .. ']}')
    same(press(REVIEWS).ok, true)
    local items = view('details.review-viewer').payload.items
    same(#items, 4)
    same(items[2].title, 'a' .. string.rep('ñ', 139) .. '…')
end)

test('no reviews, malformed totals and a missing record never overwrite a good answer', function()
    bought()
    on(REVIEW_URL, '{"query_summary":' .. SUMMARY .. '}')
    same(press(REVIEWS).ok, true)
    for _, body in ipairs({ '{}', '{"query_summary":{"total_positive":7,"total_negative":-1}}',
        '{"query_summary":{"total_positive":0,"total_negative":0},"reviews":[]}' }) do
        web[2].body = body
        same(press(REVIEWS).ok, false)
        same(view('game.badges').payload.badges[1].label, 'Muy positivas · 97 %')
    end
end)

test('only a Steam library ID enables store-specific actions, not a link or another store', function()
    bought()
    row.sources[2] = nil
    row.links = json_array({ { name = 'Steam', url = 'https://store.steampowered.com/app/990001' } })
    same(#view('game.context_actions').payload.actions, 1)
    same(press(REVIEWS).ok, false)
    same(press(DLC).ok, false)
    same(#asked, 0)
end)

test('a missing Steam DLC field means none, but a bad list or failed read keeps the last check', function()
    bought()
    same(press(DLC).ok, true)
    for _, value in ipairs({ '{}', 'false', '[{}]', '[0]', '[1.5]' }) do
        web[1].body = RECORD:gsub('%[990002%]', value)
        same(press(DLC).ok, false, value)
        same(view('details.check-dlc').payload.rows[1].value, '1')
    end
    web[1].body = RECORD:gsub('"dlc":%[990002%],', '')
    refused['kv.get'] = function(p) return p.key == 'extras:7' and 'failed' end
    same(press(DLC).ok, false)
    same(kv['extras:7'].ids, json_array({ '990002' }))
    refused = {}
    same(press(DLC).message, 'Steam no vende extras de este juego')
    same(view('details.check-dlc').payload.rows[1].value, 'Ninguno')
end)

finish_tests()
