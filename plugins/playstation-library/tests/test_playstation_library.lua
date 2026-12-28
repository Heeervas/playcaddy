-- Append to src/main.lua as a single sandbox chunk, then call run_test(1), run_test(2)... until nil, so that
-- each test has the steps of a call of its own. The app is a stand-in with the messages of plugin-v1.md.
local tests, passed, calls, kv, refused, files, web, library = {}, 0

function host_call(method, raw)
    local p = decode(raw)
    calls[#calls + 1] = {method = method, p = p}
    if refused[method] then error('broker rejected request') end
    if method == 'fs.read' then return encode({files = files}) end
    if method == 'auth.request' then
        assert(p.provider == plugin)
        return p.flow and '{"ok":true}' or '{"ok":true,"handle":"word"}'
    end
    if method == 'http.request' then
        assert(p.auth_handle == 'word' and p.timeout_ms <= 10000 and p.max_response_bytes <= 900000)
        return web(p.url)
    end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    if method == 'games.query' then return encode({games = library, has_more = false}) end
    if method == 'jobs.progress' then return '{"ok":true}' end
    assert(#p.idempotency_key > 0)
    if method == 'kv.set' then kv[p.key] = encode(p.value) end
    return '{"ok":true,"accepted":true,"game_id":7}'
end

local function sent(method)
    local out = {}
    for _, call in ipairs(calls) do
        if call.method == method then out[#out + 1] = call.p end
    end
    return out
end
-- Every game proposed, by its id in the store.
local function proposed()
    local out, count = {}, 0
    for _, p in ipairs(sent('games.propose')) do
        for _, row in ipairs(p.games or {p}) do
            assert(not out[row.store_game_id])
            out[row.store_game_id], count = row, count + 1
        end
    end
    return out, count
end
local function reply_with(body)
    return function() return encode({status_code = 200, body = body}) end
end

-- What the app sends: the work, or the row of a game with its sources.
local WORK = '"job_id":4,"request_id":"job-4","now_s":1798452000,"generated_at":"2026-12-28T10:00:00Z"'
local function row_of(id, on_pc)
    return '"game_id":7,"game":{"id":7,"name":"Demo","is_installed":' .. tostring(on_pc) .. ',"store_game_id":"other","sources":['
        .. '{"game_id":7,"plugin_id":"steam-library","store_game_id":"other"},{"game_id":7,"plugin_id":"' .. plugin .. '","store_game_id":"' .. id .. '"}]}'
end
local OTHER = '"game_id":8,"game":{"id":8,"is_installed":true,"store_game_id":"other","sources":[{"game_id":8,"plugin_id":"steam-library","store_game_id":"other"}]}'
local function press(action, about)
    return decode(action_invoke('{"kind":"action.invoke",' .. WORK .. ',"action_id":"' .. store .. '.' .. action .. '"' .. (about and ',' .. about or '') .. '}'))
end
local function background() return decode(library_sync('{"kind":"library.sync",' .. WORK .. '}')) end
local function resolve(slot, about)
    local reply = decode(ui_resolve('{"slot":"' .. slot .. '","now_s":1' .. (about and ',' .. about or '') .. '}'))
    return reply ~= null and reply.payload or nil
end
local function said_well(reply, code)
    return reply.ok == false and reply.code == code and reply.error == said[code] and reply.error:find('^%u') and not reply.error:find('_')
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    calls, kv, refused, files, web, library = {}, {}, {}, list(), nil, list()
    tests[n][2]()
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

test('without an account a sync does nothing, and the button says what to do', function()
    refused['auth.request'], refused['fs.read'] = true, true
    assert(background().ok and #sent('games.propose') == 0 and not kv.last)
    assert(said_well(press('sync'), 'no_account') and said_well(press('auth'), 'auth_failed'))
    assert(resolve('settings.' .. plugin).rows[1].value == 'Sin conectar')
end)

local function lists(played, trophies)
    return function(url)
        local body = url:find('/trophyTitles', 1, true) and (trophies or '{"trophyTitles":null,"totalItemCount":0}') or played
        return encode({status_code = 200, body = body})
    end
end

test('played games keep their id, hours and last day', function()
    web = lists('{"titles":[null,{"titleId":"CUSA12345_00","name":"Demo","category":"ps4_game","playDuration":"PT12H3M4S","lastPlayedDateTime":"2024-06-05T05:01:02.321Z","concept":{"id":1,"media":{"images":[{}]}},"media":{}}],"totalItemCount":2}')
    assert(background().ok)
    local row = proposed().CUSA12345_00
    assert(row.name == 'Demo' and row.platforms[1] == 'PS4' and row.playtime_baseline_s == 43384 and row.is_installed == nil)
    assert(row.last_activity == '2024-06-05T05:01:02.321Z' and #sent('media.import') == 0)
    assert(decode(kv.last).account)
end)

-- A PS4 game added under the id of its trophies would be there twice.
test('trophies add only games of older consoles, and complete the rest by id', function()
    web = lists('{"titles":[{"titleId":"CUSA1","npCommunicationId":"NPWR1_00"}],"totalItemCount":1}',
        '{"trophyTitles":[{"npCommunicationId":"NPWR1_00","trophyTitleName":"One","trophyTitlePlatform":"PS4"},{"npCommunicationId":"NPWR2_00","trophyTitleName":"Two","trophyTitlePlatform":"PS5"},{"npCommunicationId":"NPWR3_00","trophyTitleName":"Three","trophyTitlePlatform":"PS3,PSVITA"}],"totalItemCount":3}')
    assert(background().ok)
    local rows, count = proposed()
    assert(count == 2 and rows.CUSA1.name == 'One' and rows.NPWR3_00.platforms[2] == 'Vita')
end)

test('every page is read', function()
    web = function(url)
        local offset = tonumber(url:match('offset=(%d+)'))
        if url:find('/trophyTitles', 1, true) then return encode({status_code = 200, body = '{"trophyTitles":[],"totalItemCount":0}'}) end
        return encode({status_code = 200, body = '{"titles":[{"titleId":"CUSA' .. offset .. '","name":"A"}],"totalItemCount":3}'})
    end
    assert(background().ok and select(2, proposed()) == 3)
end)

test('a list that stops before its end is said as far as it got, and what came is kept', function()
    for _, last in ipairs({'{"titles":[],"totalItemCount":3}', '{"titles":null,"totalItemCount":3}', '<html>', (' '):rep(READABLE)}) do
        calls = {}
        web = function(url)
            local offset = tonumber(url:match('offset=(%d+)'))
            local body = offset == 2 and last or '{"titles":[{"titleId":"CUSA' .. offset .. '","name":"A"}],"totalItemCount":3}'
            if url:find('/trophyTitles', 1, true) then body = '{"trophyTitles":[],"totalItemCount":0}' end
            return encode({status_code = 200, body = body})
        end
        local reply = background()
        assert(reply.code == 'partial' and reply.error == 'Se trajeron 2 de tus 3 juegos de PlayStation, el resto sigue como estaba')
        assert(select(2, proposed()) == 2 and not kv.last)
    end
end)

test('a page sent twice, half repeated or with another total is not the whole list', function()
    local function page(total, ids)
        return '{"titles":[{"name":"A","titleId":"' .. ids:gsub(',', '"},{"name":"A","titleId":"') .. '"}],"totalItemCount":' .. total .. '}'
    end
    for answers, count in pairs({
        [{page(3, 'A'), page(3, 'A'), page(3, 'C')}] = '1 de tus 3 juegos',
        [{page(4, 'A,B'), page(4, 'B,C')}] = '3 de tus 4 juegos',
        [{page(3, 'A'), page(4, 'B'), page(4, 'C,D')}] = '2 de tus 4 juegos',
        [{page(3, 'A,B'), page(2, 'C')}] = '3 de tus juegos'}) do
        local n = 0
        calls, web = {}, function(url)
            if url:find('/trophyTitles', 1, true) then return '{"status_code":200,"body":"{\\"trophyTitles\\":[],\\"totalItemCount\\":0}"}' end
            n = n + 1
            return encode({status_code = 200, body = answers[n]})
        end
        assert(background().error == 'Se trajeron ' .. count .. ' de PlayStation, el resto sigue como estaba' and not kv.last)
    end
end)

test('one list that fails keeps what the other gave, and is a failure in plain words', function()
    local good = lists('{"titles":[{"titleId":"CUSA1","name":"One"}],"totalItemCount":1}')
    web = function(url) return url:find('/trophyTitles', 1, true) and '{"status_code":429,"body":""}' or good(url) end
    assert(said_well(background(), 'no_trophies') and proposed().CUSA1)
    refused['games.propose'] = true
    assert(said_well(press('sync'), 'not_saved'))
end)

test('the button of a game writes only that game and its cover, and needs an account', function()
    local about = row_of('CUSA1', false)
    assert(not resolve('game.context_actions', about) and resolve('game.badges', about).badges[1].label == 'PlayStation')
    web = lists('{"titles":[{"titleId":"CUSA1","name":"One","imageUrl":"https://image.api.playstation.com/a.png"},{"titleId":"CUSA2","name":"Two"}],"totalItemCount":2}')
    assert(press('refresh', about).ok and select(2, proposed()) == 1 and proposed().CUSA1.cover_url == nil)
    local picture = sent('media.import')[1]
    assert(picture.game_id == 7 and picture.role == 'cover' and picture.url == 'https://image.api.playstation.com/a.png')
    assert(resolve('game.context_actions', about).actions[1].id == 'playstation.refresh' and not resolve('game.context_actions', OTHER))
    refused['media.import'] = true
    assert(said_well(press('refresh', about), 'no_cover'))
    assert(said_well(press('refresh', row_of('CUSA9', false)), 'not_found') and said_well(press('refresh', OTHER), 'not_here'))
    refused['auth.request'] = true
    assert(said_well(press('refresh', about), 'no_account') and not resolve('game.context_actions', about))
end)

test('durations: zero is not the same as missing or malformed', function()
    assert(duration('PT0S') == 0 and duration('PT123H') == 442800 and duration('P1DT2H') == 93600 and duration('P1D') == 86400)
    for _, bad in ipairs({'P', 'PT', 'P1DT', 'pt1h', 'P1dT2H', 'P-1D', 'PT1.5S', 'PT1S2H', 'PT1Mfoo', 'PT9007199254740992S'}) do
        assert(duration(bad) == nil, bad)
    end
    assert(cover('https://image.api.playstation.com/a.png') and not cover('https://image.api.playstation.com.evil.example/a'))
end)

test('the settings say how many games there are', function()
    library = {{id = 1, store = store}, {id = 2, store = store}, {id = 3, store = 'steam'}, {id = 4}}
    kv.last = '{"account":true,"at":"2026-12-28T10:00:00Z"}'
    local rows = resolve('settings.' .. plugin).rows
    assert(#rows == 3 and rows[2].value == '28/12/2026' and rows[3].value == '2')
end)

-- Plain Lua has io and no step limit, so it can run them all at once.
if io then
    for n in ipairs(tests) do run_test(n) end
end
