local ACTION = 'steam-trailers.fetch'
local DETAILS = 'https://store.steampowered.com/api/appdetails?l=english&cc=US&appids=990001'
local PIECES = '{"990001":{"success":true,"data":{"steam_appid":990001,"movies":[{"id":5,"name":"Launch","thumbnail":"x","dash_h264":"https://video.akamai.steamstatic.com/a/dash.mpd",'
    .. '"hls_h264":"https://video.akamai.steamstatic.com/a/hls.m3u8","highlight":true}]}}}'
local WHOLE = '{"990001":{"success":true,"data":{"steam_appid":990001,"movies":[{"id":5,"name":"Launch","webm":{"480":"http://video.akamai.steamstatic.com/a/480.webm",'
    .. '"max":"http://video.akamai.steamstatic.com/a/max.webm?t=1"},"highlight":true}]}}}'

local function bought(body)
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({ { game_id = 7, plugin_id = 'steam-library', store_game_id = '990001' } }) })
    on(DETAILS, body or WHOLE)
end

test('brings a trailer that is one file', function()
    bought()
    same(press(ACTION).message, 'Steam ha puesto el tráiler')
    same(imported.trailer, 'https://video.akamai.steamstatic.com/a/max.webm?t=1')
end)

test('its own queued job, with its kind and payload, does the same', function()
    bought()
    same(queued('steam-trailers.fetch').ok, true)
    same(imported.trailer, 'https://video.akamai.steamstatic.com/a/max.webm?t=1')
end)

test('says that a trailer in pieces cannot be kept, and offers no button for it', function()
    bought(PIECES)
    fails(press(ACTION), 'Steam solo ofrece este tráiler por trozos, y PlayCaddy todavía no sabe juntarlos')
    same(next(imported), nil)
    same(view('game.context_actions'), nil)
end)

test('no trailer, no record, no Steam', function()
    bought('{"990001":{"success":true,"data":{"steam_appid":990001}}}')
    fails(press(ACTION), 'Steam no tiene ningún tráiler de este juego')
    bought('{"990001":{"success":false}}')
    fails(press(ACTION), 'Steam no tiene ficha de este juego; puede que ya no esté a la venta')
    bought()
    row.sources = json_array()
    fails(press(ACTION), 'este juego no es de tu biblioteca de Steam')
end)

test('a record of another game brings nothing', function()
    bought((WHOLE:gsub('"steam_appid":990001', '"steam_appid":990009')))
    same(press(ACTION).ok, false)
    same(next(imported), nil)
end)

finish_tests()
