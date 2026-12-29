local ACTION = 'launchbox-metadata.refresh'
local function card(id, name, platform, date)
    return '<div class="games-grid-card"><a class="list-item" href="/games/details/' .. id .. '"><img src="https://images.launchbox-app.com/x.jpg" />'
        .. '<div b-1 class="cardTitle">\n<h3 b-1>' .. name .. '</h3>\n   <p b-1>' .. platform .. '</p></div><span b-1>Released</span>\n<h5 b-1>' .. date .. '</h5></a></div>'
end
local RESULTS = '<!DOCTYPE html><title>Results</title>' .. card('11-moonlit-harbor-2', 'Moonlit Harbor 2', 'Nintendo Switch', 'June 28, 2021')
    .. card('12-moonlit-harbor-2', 'Moonlit Harbor 2', 'Windows', 'April 8, 2021') .. card('13-moonlit-harbor-2-ost', 'Moonlit Harbor 2 &amp; Friends', 'Windows', 'April 8, 2021')
local function picture_of(kind, address)
    return '<div class="group"><img src="' .. address .. '" class="m-auto" alt="Moonlit Harbor 2 - ' .. kind .. ' (World) - 600x900" loading="lazy"></div>'
end
local DETAILS = '<h1>Moonlit Harbor 2</h1><dl><dt> Release Date </dt><dd><time datetime="April 8, 2021">April 8, 2021</time></dd></dl>'
    .. '<dl><dt>Platform</dt><dd><a href="/platforms/games/84-Windows">Windows</a></dd></dl>'
    .. '<h2 id="overview" class="x"> Overview </h2><button>Edit</button><span><p data-v>Two harbors &amp; one moon.</p><p></p><p>Sail&#39;s up.</p></span>'
    .. '<dl class="mt-8">'
    .. '<div><dt class="u"> Developers </dt><dd class="m"><span><a href="x">Studio Faro</a></span></dd></div>'
    .. '<div><dt class="u"> Publishers </dt><dd><a href="x">Casa Faro</a></dd></div><div><dt class="u"> Genre </dt><dd><a href="y">Puzzle</a><a href="y">Action &amp; Aim</a></dd></div></dl>'
    .. picture_of('Box - 3D', 'https://images.launchbox-app.com//no.png') .. picture_of('Box - Front', 'https://images.launchbox-app.com//cover-1.jpg')
    .. picture_of('Clear Logo', 'https://gamesdb-images.launchbox-app.com/r2_logo.png') .. picture_of('Fanart - Background', 'https://images.launchbox-app.com//back.jpg')

local function owned()
    library({ id = 7, name = 'Moonlit Harbor 2', platforms = json_array({ '1. PC (Windows)', 'Nintendo Switch' }) })
    on('https://gamesdb.launchbox-app.com/games/results/Moonlit%20Harbor%202', RESULTS)
    on('https://gamesdb.launchbox-app.com/games/details/12-moonlit-harbor-2', DETAILS)
end

test('takes the game of his first platform', function()
    owned()
    same(press(ACTION).ok, true)
    same(row.description, '<p>Two harbors &amp; one moon.</p><p>Sail&#39;s up.</p>')
    same(row.release_date, '2021-04-08')
    same(row.developers, json_array({ 'Studio Faro' }))
    same(row.publishers, json_array({ 'Casa Faro' }))
    same(row.genres, json_array({ 'Puzzle', 'Action & Aim' }))
    same(imported.cover, 'https://images.launchbox-app.com/cover-1.jpg')
    same(imported.background, 'https://images.launchbox-app.com/back.jpg')
    same(imported.logo, 'https://gamesdb-images.launchbox-app.com/r2_logo.png')
    asked = {}
    same(press(ACTION).message, 'LaunchBox: no había nada nuevo para este juego')
    same(#asked, 1, 'the link saves the search')
end)

-- Reduced, reindexed LaunchBox fixture using the observed Cyberpunk 2077 front/background and Hollow Knight R2 logo.
local NUXT = [[<script type="application/json" id="__NUXT_DATA__" data-ssr="true">[
    ["ShallowReactive",1],{"data":2},[3,10,15],
    {"imageTypeName":4,"regionName":5,"imageFileName":6,"fullGameImageFileName":7,"fullGameImageWidth":8,"fullGameImageHeight":9},
    "Box - Front","North America","67a14ed5-764a-4d23-bb4a-07f1e1b944a0.jpg","f6fc9d0d-fae0-4831-8344-c907e4e3d064.jpg",1420,2005,
    {"imageTypeName":11,"fullGameImageFileName":12,"fullGameImageWidth":13,"fullGameImageHeight":14},
    "Fanart - Background","0603118b-b3d1-4bac-b059-b20e486bc25d.jpg",1920,1080,
    {"imageTypeName":16,"fullGameImageFileName":17,"fullGameImageWidth":18,"fullGameImageHeight":19},
    "Clear Logo","r2_1671fe20-31c5-4011-a07e-f89b5f0d9560.png",3841,1404,
    {"imageTypeName":4,"fullGameImageFileName":21,"fullGameImageWidth":22,"fullGameImageHeight":23},"preview.jpg",199,281,
    {"imageTypeName":11,"fullGameImageFileName":25,"fullGameImageWidth":18,"fullGameImageHeight":19},"strip.jpg",
    {"imageTypeName":16,"fullGameImageFileName":27,"fullGameImageWidth":18,"fullGameImageHeight":19},"../escape.png"
]</script>]]

test('originals beat gallery thumbnails and wider but poorly shaped images', function()
    owned()
    web[2].body = DETAILS:gsub('cover%-1.jpg', '67a14ed5-764a-4d23-bb4a-07f1e1b944a0.jpg') .. NUXT
    same(press(ACTION).ok, true)
    same(imported.cover, 'https://images.launchbox-app.com/f6fc9d0d-fae0-4831-8344-c907e4e3d064.jpg')
    same(imported.background, 'https://images.launchbox-app.com/0603118b-b3d1-4bac-b059-b20e486bc25d.jpg')
    same(imported.logo, 'https://gamesdb-images.launchbox-app.com/r2_1671fe20-31c5-4011-a07e-f89b5f0d9560.png')
end)

local function regional_art(preferred, localized)
    owned()
    local data = json_array()
    local function add(kind, region, file, w, h)
        local n = #data
        data[n + 1] = { imageTypeName = n + 1, regionName = n + 2, fullGameImageFileName = n + 3,
            fullGameImageWidth = n + 4, fullGameImageHeight = n + 5 }
        data[n + 2], data[n + 3], data[n + 4], data[n + 5], data[n + 6] = kind, region, file, w, h
    end
    add('Clear Logo', localized, 'large.png', 2000, 800)
    if preferred then
        add('Clear Logo', preferred, 'small.png', 1200, 400)
        add('Box - Front', preferred, 'small.jpg', 600, 900)
        add('Fanart - Background', preferred, 'hd.jpg', 1280, 720)
        add('Box - Front', localized, 'large.jpg', 1200, 1800)
        add('Fanart - Background', localized, '4k.jpg', 3840, 2160)
    end
    web[2].body = DETAILS .. '<script id="__NUXT_DATA__">' .. json_encode(data) .. '</script>'
    same(press(ACTION).ok, true)
end

test('region beats size for logos and fronts, but not backgrounds', function()
    for _, pair in ipairs({ { 'North America', 'Russia' }, { 'Europe', 'Japan' }, { 'World', 'Japan' },
        { ' Spain ', 'RUSSIA' }, { 'Spain', 'France' }, { 'France', 'Japan' } }) do
        regional_art(pair[1], pair[2])
        same(imported.logo, 'https://images.launchbox-app.com/small.png', pair[1])
        same(imported.cover, 'https://images.launchbox-app.com/small.jpg', pair[1])
        same(imported.background, 'https://images.launchbox-app.com/4k.jpg')
    end
end)

test('keeps the only localized logo', function()
    regional_art(nil, 'Japan')
    same(imported.logo, 'https://images.launchbox-app.com/large.png')
end)

test('invalid indices, paths and small originals never promote the gallery preview', function()
    owned()
    web[2].body = DETAILS .. NUXT:gsub('1420,2005', '187,280'):gsub('"imageTypeName":11', '"imageTypeName":-1')
        :gsub('"fullGameImageFileName":17', '"fullGameImageFileName":1000')
    same(press(ACTION).ok, true)
    same(next(imported), nil)
    same(row.developers[1], 'Studio Faro')
end)

test('malformed Nuxt data preserves facts but is never evaluated or replaced with previews', function()
    owned()
    web[2].body = DETAILS .. '<script id="__NUXT_DATA__">not JSON</script>'
    same(press(ACTION).ok, true)
    same(next(imported), nil)
    same(row.developers[1], 'Studio Faro')
end)

test('expands a search that returned the wrong sequel', function()
    library({ id = 7, name = 'RDR2' })
    local site = 'https://gamesdb.launchbox-app.com/games/'
    on(site .. 'results/RDR2', card('11', 'Red Dead Redemption', 'Windows', ''))
    on(site .. 'results/Red%20Dead%20Redemption%202', card('12', 'Red Dead Redemption II', 'Windows', ''))
    on(site .. 'details/12', (DETAILS:gsub('Moonlit Harbor 2', 'Red Dead Redemption 2')))
    same(press(ACTION).ok, true)
    same(row.links[1].url, site .. 'details/12')
    same(#asked, 3)
end)

test('does not choose without a platform', function()
    owned()
    row.platforms = nil
    skips(press(ACTION), 'ambiguous', 'LaunchBox tiene 2 juegos con ese nombre y no está claro cuál es el tuyo')
    row.platforms = json_array({ 'Sony PlayStation 2' })
    skips(press(ACTION), 'no_match', 'LaunchBox tiene un juego con ese nombre, pero de otro año o de otra plataforma')
    same(row.description, nil)
end)

test('no game with that name', function()
    owned()
    row.name = 'Moonlit'
    on('https://gamesdb.launchbox-app.com/games/results/Moonlit', '<!DOCTYPE html><p>Nothing</p>')
    skips(press(ACTION), 'no_match', 'LaunchBox no tiene ningún juego que se llame exactamente así')
end)

test('what he sees', function()
    owned()
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de LaunchBox')
    same(view('settings.launchbox-metadata').payload.rows[1].value, 'Todavía ninguna')
end)

test('a link to another game changes nothing', function()
    owned()
    row.name = 'Moonlit Harbor'
    row.links = json_array({ { name = 'LaunchBox', url = 'https://gamesdb.launchbox-app.com/games/details/12-moonlit-harbor-2' } })
    skips(press(ACTION), 'no_match', 'el enlace a LaunchBox de este juego lleva a otro que se llama «Moonlit Harbor 2»')
    same(row.description, nil)
end)

test('a page that is not of a game gives nothing, and never a link', function()
    owned()
    web[2].body = '<!DOCTYPE html><title>LaunchBox Games Database</title><h1>Moonlit Harbor 2</h1><p>Try again</p>'
    same(press(ACTION).ok, false)
    same(row.links, nil)
end)

test_link(ACTION, function()
    owned()
    row.release_date, row.platforms = nil, nil
    row.links = json_array({ { name = 'LaunchBox', url = 'https://gamesdb.launchbox-app.com/games/details/12-moonlit-harbor-2' } })
end, 'LaunchBox', true)

test('search collects Nuxt originals only, with independent preview paths and per-role caps', function()
    owned()
    same(#search_art({ 'cover' }).candidates, 0, 'gallery previews are never originals')
    local data = json_decode(NUXT:match('>(%[.*%])<'))
    for i = 1, 21 do
        local n = #data
        data[n + 1] = { imageTypeName = 4, fullGameImageFileName = n + 1, imageFileName = n + 2,
            fullGameImageWidth = 8, fullGameImageHeight = 9 }
        data[n + 2], data[n + 3] = 'front' .. i .. '.jpg', '../bad.png'
    end
    web[2].body = DETAILS .. '<script id="__NUXT_DATA__">' .. json_encode(data) .. '</script>'
    local found = search_art({ 'cover', 'logo' }, 30).candidates
    same(#found, 19)
    same(found[1].url, 'https://images.launchbox-app.com/f6fc9d0d-fae0-4831-8344-c907e4e3d064.jpg')
    same(found[1].thumb_url, 'https://images.launchbox-app.com/67a14ed5-764a-4d23-bb4a-07f1e1b944a0.jpg')
    same(found[1].width, 1420)
    same(found[1].height, 2005)
    same(found[2].role, 'logo')
    same(found[2].url, 'https://gamesdb-images.launchbox-app.com/r2_1671fe20-31c5-4011-a07e-f89b5f0d9560.png')
    same(found[3].thumb_url, nil)
    same(found[19].asset_id, 'front17.jpg')
    same(#search_art({ 'cover', 'background' }, 1).candidates, 2)
    row.platforms = nil
    same(search_art({ 'cover' }), { ok = true, candidates = json_array() })
end)

test('search offers alternate fronts but refresh prefers the official box over larger alternatives', function()
    owned()
    web[2].body = DETAILS .. [[<script id="__NUXT_DATA__">[
        {"imageTypeName":1,"fullGameImageFileName":2,"fullGameImageWidth":3,"fullGameImageHeight":4},
        "Fanart - Box - Front","fan.jpg",2160,2700,
        {"imageTypeName":6,"fullGameImageFileName":7,"fullGameImageWidth":8,"fullGameImageHeight":3},
        "Box - Front","official.jpg",1440,
        {"imageTypeName":10,"fullGameImageFileName":11,"fullGameImageWidth":3,"fullGameImageHeight":4},
        "Box - Front - Reconstructed","restored.jpg"
    ]</script>]]
    local found = search_art({ 'cover' }).candidates
    same(#found, 3)
    local styles = {}
    for _, item in ipairs(found) do styles[item.asset_id] = item.style end
    same(styles, { ['fan.jpg'] = 'alternate', ['official.jpg'] = 'official', ['restored.jpg'] = 'alternate' })
    same(press(ACTION).ok, true)
    same(imported.cover, 'https://images.launchbox-app.com/official.jpg')
end)

finish_tests()
