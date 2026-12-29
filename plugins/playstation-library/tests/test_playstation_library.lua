local NO_TROPHIES = '{"trophyTitles":null,"totalItemCount":0}'

-- `played` and `trophies` are bodies, or lists of them for each page in turn; `false` for one that is refused.
local function lists(played, trophies)
    local turn = { played = 0, trophies = 0 }
    return function(url)
        local which = url:find('/trophyTitles', 1, true) and 'trophies' or 'played'
        local body = which == 'trophies' and (trophies == nil and NO_TROPHIES or trophies) or which == 'played' and played
        turn[which] = turn[which] + 1
        if type(body) == 'table' then
            body = body[turn[which]]
        end
        return body or 'refused', body and 200 or 429
    end
end

local function page(total, ids)
    local titles = json_array()
    for id in ids:gmatch('%w+') do
        titles[#titles + 1] = { titleId = id, name = 'A' }
    end
    return json_encode({ titles = titles, totalItemCount = total })
end

test('without an account a sync does nothing, and the button says what to do', function()
    store_with()
    same(sync().ok, true)
    same(#sent, 0)
    same(kv.last, nil)
    fails(press('playstation.sync'), 'Entrar con tu cuenta de PlayStation todavía no se puede')
    fails(press('playstation.auth'), 'PlayStation no conoce esa acción')
    fails(press('playstation.other'), 'PlayStation no conoce esa acción')
    same(view('settings.playstation-library').payload.rows, { { label = 'Juegos en tu biblioteca, con los ocultos', value = '0' } })
end)

test('played games keep their id, hours and last day', function()
    store_with({}, lists('{"titles":[null,{"titleId":"CUSA12345_00","name":"Demo","category":"ps4_game","playDuration":"PT12H3M4S",'
        .. '"lastPlayedDateTime":"2024-06-05T05:01:02.321Z","concept":{"id":1,"name":"Wrong","media":{"images":[{}]}},"media":{}}],"totalItemCount":2}'))
    same(sync().ok, true)
    same(proposed().CUSA12345_00, { store_game_id = 'CUSA12345_00', name = 'Demo', platforms = { 'PS4' }, playtime_baseline_s = 43384,
        last_activity = '2024-06-05T05:01:02.321Z' })
    same(kv.last.account, true)
end)

-- A PS4 game added under the id of its trophies would be there twice.
test('trophies add only games of older consoles, and complete the rest by id', function()
    store_with({}, lists('{"titles":[{"titleId":"CUSA1","npCommunicationId":"NPWR1_00"}],"totalItemCount":1}',
        '{"trophyTitles":[{"npCommunicationId":"NPWR1_00","trophyTitleName":"One","trophyTitlePlatform":"PS4"},'
        .. '{"npCommunicationId":"NPWR2_00","trophyTitleName":"Two","trophyTitlePlatform":"PS5"},'
        .. '{"npCommunicationId":"NPWR3_00","trophyTitleName":"Three","trophyTitlePlatform":"PS3,PSVITA"}],"totalItemCount":3}'))
    same(sync().ok, true)
    local found, count = proposed()
    same({ count, found.CUSA1.name, found.NPWR3_00.platforms[2] }, { 2, 'One', 'Vita' })
end)

test('every page is read', function()
    store_with({}, lists({ page(3, 'A'), page(3, 'B'), page(3, 'C') }))
    same(sync().ok, true)
    same(select(2, proposed()), 3)
end)

test('a list that is not whole is said as far as it got, and what came is kept', function()
    for bodies, count in pairs({
        [{ page(3, 'A'), page(3, 'B'), page(3, '') }] = '2 de tus 3 juegos',
        [{ page(3, 'A'), page(3, 'B'), '{"titles":null,"totalItemCount":3}' }] = '2 de tus 3 juegos',
        [{ page(3, 'A'), page(3, 'B'), '<html>' }] = '2 de tus 3 juegos',
        [{ page(3, 'A'), page(3, 'B'), (' '):rep(890000) }] = '2 de tus 3 juegos',
        [{ page(3, 'A'), page(3, 'A'), page(3, 'C') }] = '1 de tus 3 juegos',
        [{ page(4, 'A,B'), page(4, 'B,C') }] = '3 de tus 4 juegos',
        [{ page(3, 'A'), page(4, 'B'), page(4, 'C,D') }] = '2 de tus 4 juegos',
        [{ page(3, 'A,B'), page(2, 'C') }] = '3 de tus juegos' }) do
        store_with({}, lists(bodies))
        fails(sync(), 'Se trajeron ' .. count .. ' de PlayStation, el resto sigue como estaba')
        same(select(2, proposed()), tonumber(count:match('%d+')))
        same(kv.last, nil)
    end
end)

test('one list that fails keeps what the other gave, and is a failure in plain words', function()
    store_with({}, lists('{"titles":[{"titleId":"CUSA1","name":"One"}],"totalItemCount":1}', false))
    fails(sync(), 'Tus juegos de PlayStation ya están, pero faltan las listas de trofeos')
    assert(proposed().CUSA1)
    refused['games.propose'] = 'failed'
    fails(press('playstation.sync'), 'No se pudieron guardar tus juegos de PlayStation')
    store_with({}, lists(false))
    fails(sync(), 'PlayStation no dio la lista de tus juegos, inténtalo más tarde')
end)

test('the button of a game writes only that game and its cover, and needs an account', function()
    local web = lists('{"titles":[{"titleId":"CUSA1","name":"One","imageUrl":"https://image.api.playstation.com/a.png"},'
        .. '{"titleId":"CUSA2","name":"Two","imageUrl":"https://image.api.playstation.com.evil.example/a"}],"totalItemCount":2}')
    store_with({}, web)
    on_copy('playstation-library', 'CUSA1')
    assert(not view('game.context_actions'))
    same(view('game.badges').payload.badges[1].label, 'PlayStation')
    same(press('playstation.refresh').ok, true)
    local found, count = proposed()
    same({ count, found.CUSA1.name, found.CUSA1.cover_url == nil }, { 1, 'One', true })
    same(imported, { cover = 'https://image.api.playstation.com/a.png' })
    same(view('game.context_actions').payload.actions[1].id, 'playstation.refresh')
    refused['media.import'] = 'failed'
    fails(press('playstation.refresh'), 'Las horas ya están, pero no se pudo traer la portada')
    on_copy('playstation-library', 'CUSA2')
    same(press('playstation.refresh').ok, true, 'a picture of another place is not asked for')
    on_copy('playstation-library', 'CUSA9')
    fails(press('playstation.refresh'), 'Tu cuenta de PlayStation no tiene datos de este juego')
    on_copy()
    assert(not view('game.context_actions'))
    fails(press('playstation.refresh'), 'Este juego no es de PlayStation')
    on_copy('playstation-library', 'CUSA1')
    account = false
    fails(press('playstation.refresh'), 'Entrar con tu cuenta de PlayStation todavía no se puede')
    assert(not view('game.context_actions'))
end)

test('durations: zero is not the same as missing or malformed', function()
    for text, seconds in pairs({ PT0S = 0, PT123H = 442800, P1DT2H = 93600, P1D = 86400, P = false, PT = false, P1DT = false, pt1h = false,
        P1dT2H = false, ['P-1D'] = false, ['PT1.5S'] = false, PT1S2H = false, PT1Mfoo = false, PT9007199254740992S = false }) do
        store_with({}, lists('{"titles":[{"titleId":"CUSA1","name":"One","playDuration":"' .. text .. '"}],"totalItemCount":1}'))
        sync()
        same(proposed().CUSA1.playtime_baseline_s, seconds or nil, text)
    end
end)

test('the settings say how many games there are', function()
    games({ { id = 1, store = 'playstation' }, { id = 2, store = 'playstation' }, { id = 3, store = 'steam' } })
    kv.last = { account = true, at = '2026-12-28T10:00:00Z' }
    local rows = view('settings.playstation-library').payload.rows
    same({ #rows, rows[2].value, rows[3].value }, { 3, '28/12/2026', '2' })
end)

local PLAYED = 'https://m.np.playstation.com/api/gamelist/v2/users/me/titles?categories=ps4_game,ps5_native_game&limit=100&offset='
local TROPHIES = 'https://m.np.playstation.com/api/trophy/v1/users/me/trophyTitles?limit=100&offset='
local LINKS = 'https://m.np.playstation.com/api/trophy/v1/users/me/titles/trophyTitles?npTitleIds='

test('server offsets and five-id lookups link trophies to played games without a name join', function()
    local replies = {
        [PLAYED .. '0'] = [[{"titles":[{"titleId":"CUSA1","category":"ps5_native_game","concept":{"name":"} quoted brace"}},
            {"titleId":"B","name":"Two"},{"titleId":"C","name":"Three"}],"nextOffset":10,"totalItemCount":6}]],
        [PLAYED .. '10'] = page(6, 'D E F'),
        [TROPHIES .. '0'] = [[{"trophyTitles":[{"npCommunicationId":"NP1","trophyTitleName":"One","trophyTitlePlatform":"PS3"}],"nextOffset":5}]],
        [TROPHIES .. '5'] = [[{"trophyTitles":[{"npCommunicationId":"NP6","trophyTitlePlatform":"PSVITA"}],"nextOffset":null}]],
        [LINKS .. 'CUSA1,B,C,D,E'] = [[{"titles":[{"npTitleId":"F","trophyTitles":[{"npCommunicationId":"NP1"}]},
            {"npTitleId":"CUSA1","trophyTitles":[{"npCommunicationId":"NP0"},{"npCommunicationId":"NP1"}]}]}]],
        [LINKS .. 'F'] = [[{"titles":[{"npTitleId":"F","trophyTitles":[{"npCommunicationId":"NP6"}]}]}]],
    }
    store_with({}, function(url) return replies[url] end)
    same(sync().ok, true)
    local found, count = proposed()
    same({ count, found.CUSA1.name, found.CUSA1.platforms, found.F.platforms }, { 6, 'One', { 'PS5' }, { 'Vita' } })
end)

test('non-advancing offsets stop both lists even on a short page', function()
    store_with({}, lists('{"titles":[{"titleId":"A","name":"A"}],"nextOffset":0}'))
    fails(sync(), 'Se trajeron 1 de tus juegos de PlayStation, el resto sigue como estaba')
    assert(proposed().A)
    store_with({}, lists(page(0, ''), '{"trophyTitles":[{"npCommunicationId":"NP","trophyTitlePlatform":"PS3"}],"nextOffset":0}'))
    fails(sync(), 'Se trajeron 1 de tus listas de trofeos de PlayStation, el resto sigue como estaba')
    assert(proposed().NP)
end)

test('missing trophy links report partial sync without losing played games', function()
    local web = lists(page(1, 'A'), '{"trophyTitles":[{"npCommunicationId":"NP","trophyTitlePlatform":"PS5"}]}')
    store_with({}, function(url)
        if url == LINKS .. 'A' then return 'refused', 429 end
        return web(url)
    end)
    fails(sync(), 'No se pudieron relacionar todos tus juegos de PlayStation con sus trofeos')
    same(proposed().A.name, 'A')
    same(kv.last, nil)
end)

finish_tests()
