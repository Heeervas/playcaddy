local ACTION = 'gog-metadata.refresh'
local PRODUCT = '{"id":1200000001,"title":"Moonlit Harbor 2 — Remastered","slug":"moonlit_harbor_2","links":'
    .. '{"product_card":"https://www.gog.com/game/moonlit_harbor_2"},"release_date":"2021-04-08T01:00:00+0200",'
    .. '"images":{"background":"//images-4.gog-statics.com/aa.jpg","logo":"//images-3.gog-statics.com/bb.jpg"},'
    .. '"description":{"lead":"<p>Sail</p>","full":"<p>Sail far</p>"}}'
local CATALOG = '{"pages":1,"products":[{"id":"1200000001","title":"Moonlit Harbor 2 — Remastered","productType":"game",'
    .. '"releaseDate":"2021.04.08","developers":["Studio Faro"],"publishers":["Casa Faro"],"genres":[{"name":"Adventure","slug":"adventure"}]},'
    .. '{"id":"1200000009","title":"Moonlit Harbor 2","productType":"game","releaseDate":"1999.01.02","developers":["Otro"],"publishers":[],"genres":[]}]}'

local function bought()
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({ { game_id = 7, plugin_id = 'gog-library', store_game_id = '1200000001' } }) })
    on('https://api.gog.com/products/1200000001?', PRODUCT)
    on('https://catalog.gog.com/v1/catalog?', CATALOG)
end

test('fills a GOG game from its own number', function()
    bought()
    same(press(ACTION).ok, true)
    same(row.description, '<p>Sail far</p>')
    same(row.release_date, '2021-04-08')
    same(row.developers, json_array({ 'Studio Faro' }))
    same(row.genres, json_array({ 'Adventure' }))
    same(row.links[1].url, 'https://www.gog.com/game/moonlit_harbor_2')
    same(imported.background, 'https://images-4.gog-statics.com/aa.jpg')
    local before = json_encode(row)
    same(press(ACTION).message, 'GOG: no había nada nuevo para este juego')
    same(json_encode(row), before)
end)

test('catalogue artwork by matching ID even with all the lists filled', function()
    bought()
    row.developers, row.publishers, row.genres = json_array({ 'a' }), json_array({ 'b' }), json_array({ 'c' })
    local catalog = json_decode(CATALOG)
    local item = catalog.products[1]
    item.coverVertical, item.galaxyBackgroundImage = '//images.gog-statics.com/front.jpg', 'https://images.gog-statics.com/galaxy.jpg'
    item.logo = '//images.gog-statics.com/logo.png'
    catalog.products[2].logo = '//images.gog-statics.com/other.png'
    catalog.products[1], catalog.products[2] = catalog.products[2], item
    web[2].body = json_encode(catalog)
    same(press(ACTION).ok, true)
    same(imported.cover, 'https://images.gog-statics.com/front.jpg')
    same(imported.background, 'https://images.gog-statics.com/galaxy.jpg')
    same(imported.logo, 'https://images.gog-statics.com/logo.png')
end)

test('one request is enough when only the text is missing', function()
    bought()
    row.developers, row.publishers, row.genres = json_array({ 'a' }), json_array({ 'b' }), json_array({ 'c' })
    media = { { role = 'cover' }, { role = 'background' }, { role = 'logo' } }
    press(ACTION)
    same(#asked, 1)
end)

test('uses the year between two games of one name', function()
    library({ id = 7, name = 'Moonlit Harbor 2', release_date = '1999' })
    on('https://catalog.gog.com/v1/catalog?', CATALOG)
    on('https://api.gog.com/products/1200000009?', '{"id":1200000009,"title":"Moonlit Harbor 2","description":{"full":"Old"},"release_date":null}')
    same(press(ACTION).ok, true)
    same(row.description, 'Old')
    same(row.release_date, '1999-01-02')
    library({ id = 7, name = 'Moonlit Harbor 2', release_date = '2010' })
    on('https://catalog.gog.com/v1/catalog?', CATALOG)
    skips(press(ACTION), 'no_match', 'GOG tiene un juego con ese nombre, pero de otro año o de otra plataforma')
end)

test('a matching catalogue date counts even when the product has a much earlier access date', function()
    library({ id = 7, name = 'Moonlit Harbor 2 Remastered', release_date = '2021' })
    on('https://catalog.gog.com/v1/catalog?', CATALOG)
    on('https://api.gog.com/products/1200000001?', (PRODUCT:gsub('2021', '2014')))
    same(press(ACTION).ok, true)
    same(row.description, '<p>Sail far</p>')
end)

test('tries the expanded name after an empty catalogue', function()
    library({ id = 7, name = 'BG3' })
    local search = 'https://catalog.gog.com/v1/catalog?limit=10&page=1&productType=in:game,pack&query=like:'
    on(search .. 'BG3', '{"products":[]}')
    on(search .. 'Baldur%27s%20Gate%203', json_encode({ products = { { id = '123', title = "Baldur's Gate 3" } } }))
    on('https://api.gog.com/products/123?', json_encode({ id = 123, title = "Baldur's Gate III", description = { full = 'A journey' } }))
    same(press(ACTION).ok, true)
    same(row.description, 'A journey')
    same(#asked, 3)
end)

test('a game that GOG no longer has', function()
    bought()
    web = {}
    on('https://api.gog.com/', '{"error":"not_found"}', 404)
    skips(press(ACTION), 'no_match', 'GOG ya no tiene ficha de este juego')
end)

test('what he sees', function()
    bought()
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de GOG')
    same(view('settings.gog-metadata').payload.rows[1].value, 'Todavía ninguna')
end)

test('a game of a console only is not looked for by its name', function()
    row.sources, row.links, row.platforms = nil, nil, json_array({ 'Nintendo Switch' })
    same(view('game.context_actions'), nil)
    skips(press(ACTION), 'not_applicable', 'GOG solo tiene juegos de PC, y este es de otra plataforma')
    row.platforms = json_array({ 'Nintendo Switch', 'PC (Windows)' })
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de GOG')
end)

local function linked_game(name)
    library({ id = 7, name = name, links = json_array({ { name = 'GOGDB', url = 'https://www.gogdb.org/product/1200000001' } }) })
    on('https://api.gog.com/products/1200000001?', PRODUCT)
    on('https://catalog.gog.com/v1/catalog?', CATALOG)
end

test('neither a link nor an own copy needs the same title', function()
    linked_game('Moonlit Harbor 2')
    same(press(ACTION).ok, true)
    assert(row.description)
    row.links, row.name = nil, 'Moonlit Harbor'
    local found = search_art({ 'cover' })
    same(found.reason, 'no_match')
    assert(found.suggestions[1].url:find('^https://www%.gogdb%.org/product/%d+$'))
end)

test('a record of another game changes nothing', function()
    bought()
    web = {}
    on('https://api.gog.com/products/1200000001?', (PRODUCT:gsub('1200000001', '1200000005')))
    on('https://catalog.gog.com/v1/catalog?', CATALOG)
    same(press(ACTION).ok, false)
    same(row.description, nil)
end)

test('only a number of the catalogue enters an address', function()
    library({ id = 7, name = 'Moonlit Harbor 2' })
    on('https://catalog.gog.com/v1/catalog?', '{"products":[{"id":"../../me","title":"Moonlit Harbor 2"}]}')
    on('https://api.gog.com/', PRODUCT)
    same(press(ACTION).ok, false)
    same(#asked, 1, 'one request')
end)

test('a description without a word gives way to the short one, and never replaces his', function()
    bought()
    web = {}
    on('https://api.gog.com/products/1200000001?', (PRODUCT:gsub('<p>Sail far</p>', '<p></p>')))
    on('https://catalog.gog.com/v1/catalog?', CATALOG)
    press(ACTION)
    same(row.description, '<p>Sail</p>')
end)

test_link(ACTION, function()
    linked_game('Moonlit Harbor 2 Remastered')
end, 'GOG')

test('search joins by product ID and keeps both distinct background sources', function()
    bought()
    local catalog = json_decode(CATALOG)
    local item = catalog.products[1]
    local host = 'https://images.gog-statics.com/'
    item.coverVertical, item.galaxyBackgroundImage, item.logo = host .. 'c.jpg', host .. 'b.jpg', host .. 'l.png'
    catalog.products[2].coverVertical = host .. 'other.jpg'
    catalog.products[1], catalog.products[2] = catalog.products[2], item
    web[2].body = json_encode(catalog)
    local found = search_art({ 'cover', 'background', 'logo' }).candidates
    same(#found, 4)
    same(found[1].url, host .. 'c.jpg')
    same(found[2].url, host .. 'b.jpg')
    same(found[3].url, 'https://images-4.gog-statics.com/aa.jpg')
    same(found[4].url, host .. 'l.png')
    same(found[4].source, 'gog-metadata')
    same(#search_art({ 'background' }, 1).candidates, 1)
    item.galaxyBackgroundImage = found[3].url
    item.coverVertical = 'https://images.gog-statics.com.evil.test/c.jpg'
    web[2].body = json_encode(catalog)
    same(#search_art({ 'cover', 'background' }).candidates, 1)
    web[1].body = PRODUCT:gsub('1200000001', '1200000002')
    same(search_art({ 'logo' }).ok, false)
end)

local DLC = 'gog-metadata.dlc'
local EXTRA = '{"id":1200000001,"dlcs":{"products":[{"id":1200000002}]}}'

test('GOG DLC compares public listings, not ownership, without any catalogue or metadata writes', function()
    bought()
    web = {}
    on('https://api.gog.com/products/1200000001?locale=en-US', EXTRA)
    same(view('game.context_actions').payload.actions[2].id, DLC)
    same(press(DLC).message, 'GOG vende 1 extra')
    same(#asked, 1)
    same(asked[1].auth_handle, nil)
    same(view('game.badges'), nil)
    web[1].body = EXTRA:gsub('1200000002', '1200000003')
    same(press(DLC).message, 'GOG vende 1 extra, 1 nuevo')
    same(view('game.badges').payload.badges[1].label, '1 extra nuevo')
    same(view('details.check-dlc').payload.rows[2].value, '1')
    web[1].body = '{"id":1200000001,"dlcs":[]}'
    same(press(DLC).message, 'GOG no vende extras de este juego')
    same(view('game.badges'), nil)
    same(view('details.check-dlc').payload.rows[1].value, 'Ninguno')
    same(#asked, 3)
    same(row.description, nil)
    same(next(imported), nil)
end)

test('GOG preserves its list on wrong game, malformed DLC, or failed cache read', function()
    bought()
    web[1].body = EXTRA
    same(press(DLC).ok, true)
    for _, body in ipairs({ '{"id":5,"dlcs":[]}', '{"id":1200000001}', '{"id":1200000001,"dlcs":{"products":{}}}',
        '{"id":1200000001,"dlcs":{"products":[{}]}}' }) do
        web[1].body = body
        same(press(DLC).ok, false, body)
        same(view('details.check-dlc').payload.rows[1].value, '1')
    end
    web[1].body = '{"id":1200000001,"dlcs":[]}'
    refused['kv.get'] = function(p) return p.key == 'extras:7' and 'failed' end
    same(press(DLC).ok, false)
    same(kv['extras:7'].ids, json_array({ '1200000002' }))
end)

test('a GOGDB link alone offers metadata, never a GOG DLC check', function()
    linked_game('Moonlit Harbor 2 Remastered')
    same(#view('game.context_actions').payload.actions, 1)
    same(press(DLC).ok, false)
    same(#asked, 0)
end)

test('a different GOG product on the same row starts a fresh baseline, including wide IDs', function()
    bought()
    web[1].body = EXTRA
    same(press(DLC).ok, true)
    row.sources[1].store_game_id = '5000000001'
    same(view('details.check-dlc'), nil)
    on('https://api.gog.com/products/5000000001?', '{"id":5000000001,"dlcs":{"products":[{"id":5000000002}]}}')
    same(press(DLC).message, 'GOG vende 1 extra')
    same(kv['extras:7'].ids, json_array({ '5000000002' }))
    same(view('game.badges'), nil)
end)

finish_tests()
