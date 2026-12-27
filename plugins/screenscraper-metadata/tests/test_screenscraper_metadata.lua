local request = [[{"game_id":7,"platform_id":1,"rom":{"crc32":"abcdef12","filename":"A & B.zip",
"sha1":"0123456789abcdef0123456789abcdef01234567"},"action":"screenscraper-metadata.refresh"}]]
local fixture = [[{"status_code":200,"body":{"response":{"jeu":{"id":"42","systeme":{"id":"1"},
"synopsis":[{"langue":"en","text":"English"},null,{"langue":"es","text":"Español"}],
"developpeur":{"text":"Dev"},"editeur":{"text":"Pub"},"joueurs":{"text":"1-2"},
"dates":[{"text":"1998-01-01"}],"genres":[{"noms":[{"langue":"en","text":"RPG"}]}],
"medias":[{"type":"box-2D","url":"https://neoclone.screenscraper.fr/box.png"},
{"type":"wheel","url":"https://media.screenscraper.fr/logo.png"},
{"type":"mixrbv2","url":"https://media.screenscraper.fr/mix.png"},
{"type":"fanart","url":"https://media.screenscraper.fr/bg.jpg"},
{"type":"video","url":"https://media.screenscraper.fr/trailer.mp4"},
{"type":"video","url":"https://media.screenscraper.fr/vid?sspassword=hidden"},
{"type":"video","url":"https://media.screenscraper.fr@evil.org/vid"}]}}}}]]
-- Concatenate after src/main.lua. The fixture peer uses only the v1 JSON boundary.
local passed = 0
local calls, response, denied, auth
function host_call(method, raw)
    local args = decode(raw)
    local list = calls[method] or {}
    list[#list + 1] = args
    calls[method] = list
    if denied == method then return '{"ok":false,"error":"denied"}' end
    if method == 'http.request' then return response end
    if method == 'auth.request' then return auth end
    return '{"ok":true,"error":null}'
end

local function test(name, fn)
    calls, denied = {}, nil
    response, auth = fixture, '{"handle":"ticket"}'
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('v1 lifecycle, inert sync and declarative slots', function()
    assert(decode(initialize('{}')).protocol == 1)
    local sync = decode(library_sync('{}'))
    assert(sync.ok and sync.skipped and decode(shutdown('{}')).ok)
    local menu = decode(ui_resolve('{"slot":"game.context_actions"}'))
    assert(menu.component == 'actions' and menu.payload.actions[1].id == provider .. '.refresh')
    local panel = decode(ui_resolve(encode({slot = 'settings.' .. provider})))
    assert(panel.component == 'metadata-rows' and panel.payload.rows[1].value)
    assert(ui_resolve('{"slot":"settings.other"}') == 'null' and not next(calls))
end)

test('reject mismatched IDs and unknown actions before broker access', function()
    assert(decode(job_run('{"game_id":2,"game":{"id":3}}')).error == 'invalid_game')
    assert(decode(action_invoke('{"action":"other"}')).error == 'unknown_action')
    assert(not next(calls))
end)

test('encoded ROM identity, Spanish priority, English genre and five safe media kinds', function()
    local r = decode(action_invoke(request))
    assert(r.ok and r.media_count == 5)
    local http = calls['http.request'][1]
    assert(calls['auth.request'][1].provider == 'screenscraper-metadata' and http.auth_handle == 'ticket')
    assert(http.url:find('systemeid=1&romtype=rom&crc=ABCDEF12', 1, true))
    assert(http.url:find('sha1=0123456789ABCDEF0123456789ABCDEF01234567&romnom=A%20%26%20B.zip', 1, true))
    local fields = calls['games.propose'][1].fields
    assert(fields.description == 'Español' and fields.genres[1] == 'RPG' and fields.players == '1-2')
    assert(fields.developer == 'Dev' and fields.publisher == 'Pub' and fields.release_date == '1998-01-01')
    for i, kind in ipairs({'cover', 'logo', 'miximage', 'background', 'video'}) do
        assert(calls['media.import'][i].kind == kind)
    end
end)

test('filename only, English fallback and platform mismatch', function()
    local p = '{"game_id":7,"platform_id":1,"filename":"demo.bin"}'
    response = '{"status":200,"body":{"response":{"jeu":{"id":42,"synopsis":[{"langue":"en","text":"Game"}]}}}}'
    assert(decode(job_run(p)).ok and calls['games.propose'][1].fields.description == 'Game')
    response = fixture:gsub('"id":"1"', '"id":"2"')
    assert(decode(job_run(p)).error == 'system_mismatch' and #calls['games.propose'] == 1)
end)

test('reject paths, malformed hashes and missing system before auth', function()
    for _, p in ipairs({{platform_id = 1, filename = 'C:\\private.zip'}, {platform_id = 1, crc32 = 'BAD'},
        {platform_id = 1, sha1 = 'abc'}, {filename = 'valid.zip'},
        {platform_id = 1, game = {platform_id = 2}, rom = {filename = 'valid.zip'}}}) do
        p.game_id = 7
        assert(decode(job_run(encode(p))).error == 'invalid_rom')
    end
    assert(not next(calls))
end)

test('quota and server errors are distinct from no match', function()
    for _, code in ipairs({429, 430, 431, 503}) do
        response = encode({ok = false, status_code = code, retry_after_ms = 2500})
        local r = decode(metadata_resolve(request))
        local expected = {[429] = 'rate_limited', [430] = 'quota_exceeded', [431] = 'quota_exceeded', [503] = 'http_error'}
        assert(not r.ok and r.status_code == code and r.error == expected[code])
        assert(r.retry_after_ms == (code == 429 and 2500 or nil))
    end
    assert(not calls['games.propose'] and not calls['media.import'])
end)

test('compact byte response and invalid octets', function()
    local json = '{"response":{"jeu":{"id":4,"joueurs":{"text":"2"}}}}'
    local bytes = {}
    for i = 1, #json do bytes[i] = tostring(json:byte(i)) end
    response = '{"status_code":200,"body":[' .. table.concat(bytes, ',') .. ']}'
    assert(decode(job_run(request)).ok and calls['games.propose'][1].fields.players == '2')
    response = '{"status_code":200,"body":[123,256,125]}'
    assert(not decode(job_run(request)).ok and #calls['games.propose'] == 1)
end)

return passed
