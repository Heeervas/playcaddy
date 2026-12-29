local ONE, ALL = 'steam-trailers.fetch', 'steam-trailers.all'
local DETAILS = 'https://store.steampowered.com/api/appdetails?filters=movies&appids='
local CLIP = 'https://video.akamai.steamstatic.com/store_trailers/%d/microtrailer.mp4'

local function movies(app, ...)
    local list = json_array()
    for i, id in ipairs({ ... }) do
        list[i] = { id = math.abs(id), name = 'Launch', highlight = id > 0, hls_h264 = 'https://video.akamai.steamstatic.com/a/hls.m3u8' }
    end
    return json_encode({ [app] = { success = true, data = { movies = list } } })
end

local function owned(id, app)
    return { id = id, name = 'Moonlit Harbor ' .. id, sources = json_array({ { game_id = id, plugin_id = 'steam-library', store_game_id = app } }) }
end

local function shown(body)
    library(owned(7, '990001'))
    on(DETAILS .. '990001', body or movies('990001', -4, 5, 6))
end

test('brings the short clip of the video that Steam puts first', function()
    shown()
    same(press(ONE).message, 'Steam ha puesto el vídeo corto')
    same(imported.microtrailer, CLIP:format(5))
    -- None is highlighted: the first one.
    shown(movies('990001', -4, -8))
    press(ONE)
    same(imported.microtrailer, CLIP:format(4))
end)

test('Cyberpunk: two highlighted clips are missing, the third works', function()
    library(owned(7, '1091500'))
    on(DETAILS .. '1091500', movies('1091500', -1, 257474177, 257474177, 257472812, 257081132))
    local tried = {}
    refused['media.import'] = function(p)
        tried[#tried + 1] = p.url
        if #tried < 3 then return 'not_found' end
    end
    same(press(ONE).ok, true)
    same(tried, { CLIP:format(257474177), CLIP:format(257472812), CLIP:format(257081132) })
    same(imported.microtrailer, CLIP:format(257081132))
end)

test('only clip-specific refusals try another movie and at most three', function()
    for reason, count in pairs({ bad_media = 3, too_large = 3, offline = 1, cancelled = 1, rate_limited = 1, permission_denied = 1 }) do
        shown(movies('990001', 1, 2, -3, -4))
        local tried = 0
        refused['media.import'] = function()
            tried = tried + 1
            return reason
        end
        same(press(ONE).ok, false)
        same(tried, count, reason)
    end
end)

test('a game of another store is found by the link to its page in Steam', function()
    library({ id = 7, name = 'Moonlit Harbor 2', links = json_array({ { name = 'Steam', url = 'https://store.steampowered.com/app/990001/Moonlit/' } }) })
    on(DETAILS .. '990001', movies('990001', 5))
    same(view('game.context_actions').payload.actions[1].label, 'Traer el vídeo corto de Steam')
    same(press(ONE).ok, true)
    same(imported.microtrailer, CLIP:format(5))
end)

test('without a page in Steam there is no button, and a press says why', function()
    library({ id = 7, name = 'Moonlit Harbor 2' })
    same(view('game.context_actions'), nil)
    skips(press(ONE), 'not_applicable', 'no se sabe qué juego de Steam es: no viene de Steam ni tiene un enlace a su página')
end)

test('no video, no record, no clip, and the one he has stays', function()
    shown('{"990001":{"success":true,"data":[]}}')
    skips(press(ONE), 'no_asset', 'Steam no tiene ningún vídeo de este juego')
    shown('{"990001":{"success":false}}')
    skips(press(ONE), 'no_match', 'Steam no tiene ficha de este juego; puede que ya no esté a la venta')
    shown('{"990009":{"success":true,"data":{"movies":[{"id":5}]}}}')
    same(press(ONE).ok, false)
    shown()
    refused['media.import'] = 'not_found'
    skips(press(ONE), 'no_asset', 'Steam no tiene ningún vídeo corto de este juego')
    shown()
    METHODS['media.import'], refused.import = function() return { ok = true, accepted = true, kept = true } end, METHODS['media.import']
    same(press(ONE).message, 'Se queda el vídeo corto que ya tenía el juego')
    METHODS['media.import'] = refused.import
end)

-- ---- The whole library ----

local brought

local function shelve(count)
    local rows = {}
    for id = 1, count do
        rows[id] = owned(id, tostring(1000 + id))
        rows[id].media = json_array()
    end
    games(rows, 7)
    brought = {}
    METHODS['media.import'] = function(p)
        assert(p.role == 'microtrailer')
        brought[p.game_id] = p.url
        return { ok = true, accepted = true, imported = true, media_id = 1 }
    end
    for id = 1, count do
        on(DETAILS .. (1000 + id), movies(tostring(1000 + id), id))
    end
    return rows
end

-- Does the queue as the app does: a job that has to wait is done when its time comes.
local function work()
    local last, jobs, waits = nil, 0, 0
    while queue[1] do
        last, jobs = run_job(queue[1]), jobs + 1
        if last.retry_after_s then
            clock, waits = clock + last.retry_after_s, waits + 1
            assert(waits < 100, 'it waits for ever')
        else
            table.remove(queue, 1)
            if not last.ok then break end
        end
    end
    return last, jobs, waits
end

local function rows_shown()
    local rows = view('settings.steam-trailers').payload.rows
    return { rows[2].value, rows[3].value }
end

test('the button of the card brings one for each game that has no video at all', function()
    local rows = shelve(20)
    rows[2].media = json_array({ { id = 1, role = 'trailer' } })
    rows[3].media = json_array({ { id = 1, role = 'microtrailer' } })
    rows[4].media = json_array({ { id = 1, role = 'cover' } })
    rows[5].sources = json_array()
    assert(view('settings.steam-trailers').payload.text:find('2 MB', 1, true))
    same(press(ALL).ok, true)
    same(work().ok, true)
    same({ brought[1], brought[2], brought[3], brought[4], brought[5], brought[20] }, { CLIP:format(1), nil, nil, CLIP:format(4), nil, CLIP:format(20) })
    same(rows_shown(), { '17', '0' })
end)

test('it keeps the pace of the store, and a game without a clip does not stop the others', function()
    shelve(20)
    local put = METHODS['media.import']
    METHODS['media.import'] = function(p)
        if p.game_id == 3 then error('not_found', 0) end
        return put(p)
    end
    press(ALL)
    local from = clock
    local _, _, waits = work() -- three pages of the stand-in: 7, 7 and 6 games
    assert(waits >= 2 and clock - from >= 14 * 1.5, 'it has to wait between one group and the next')
    same(rows_shown(), { '19', '1' })
end)

test('without the web it stops and says so, and another press goes on with those that are missing', function()
    local rows = shelve(12)
    local put = METHODS['media.import']
    METHODS['media.import'] = function(p)
        if p.game_id == 10 then error('offline', 0) end
        return put(p)
    end
    press(ALL)
    local last = work()
    same(last.ok, false)
    assert(#last.error > 0 and not last.error:find('offline'), last.error)
    for id in pairs(brought) do rows[id].media = json_array({ { id = 1, role = 'microtrailer' } }) end
    queue, METHODS['media.import'] = {}, put
    clock = clock + 60
    press(ALL)
    same(work().ok, true)
    same(rows_shown(), { '3', '0' })
end)

test('the library uses runner-ups too and kept files are not new downloads', function()
    shelve(2)
    web[1].body = movies('1001', 1, 3)
    local put = METHODS['media.import']
    METHODS['media.import'] = function(p)
        if p.game_id == 2 then return { ok = true, kept = true } end
        if p.url == CLIP:format(1) then error('bad_media', 0) end
        return put(p)
    end
    press(ALL)
    same(work().ok, true)
    same(brought[1], CLIP:format(3))
    same(rows_shown(), { '1', '0' })
end)

test('nothing is missing', function()
    shelve(0)
    press(ALL)
    same(work().ok, true)
    same(rows_shown(), { '0', '0' })
end)

finish_tests()
