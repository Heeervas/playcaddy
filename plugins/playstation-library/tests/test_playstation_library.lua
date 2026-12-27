-- Concatenate after src/main.lua. All fixtures and broker replies are synthetic.
local passed = 0
local calls, replies, denied
local function test(name, fn)
    calls, replies, denied = {}, {}, nil
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

function host_call(method, raw)
    if method == 'jobs.progress' then
        calls.progress = raw
        return 'true'
    end
    local params = decode(raw)
    calls[method] = calls[method] or {}
    local list = calls[method]
    list[#list + 1] = params
    if denied == method then error('denied') end
    if method == 'http.request' then return replies.http[#list] end
    return replies[method] or '{"ok":true,"error":null}'
end

local function proposals()
    local result = {}
    for _, row in ipairs(calls['games.propose']) do
        assert(row.plugin_id == 'playstation-library' and row.source == 'playstation')
        assert(not result[row.store_game_id] and #row.idempotency_key > 0)
        result[row.store_game_id] = row
    end
    return result
end

test('handshake, settings, shutdown and unknown handlers', function()
    assert(decode(initialize('{}')).protocol == 1)
    assert(decode(ui_resolve('{"slot":"settings.playstation-library"}')).component == 'metadata-rows')
    assert(not decode(action_invoke('{"action":"other.sync"}')).ok)
    assert(not decode(job_run('{"kind":"other.sync"}')).ok)
    assert(decode(shutdown('{}')).ok and not next(calls))
end)

test('explicit browser sign-in uses the provider callback and never returns secrets', function()
    replies['auth.request'] = '{"ok":true,"token":"private"}'
    local request = '{"action":"playstation.auth"}'
    local result = action_invoke(request)
    local auth = calls['auth.request'][1]
    assert(decode(result).ok and not result:find('private'))
    assert(auth.provider == 'playstation-library' and auth.flow == 'system_browser')
    assert(auth.redirect_uri == 'playcaddy://auth/playstation-library')
    denied = 'auth.request'
    assert(decode(action_invoke(request)).error == 'auth_failed')
end)

test('badges and actions require positive, unambiguous provenance', function()
    local badge = '{"slot":"game.badges","game":{"store_game_id":"CUSA12345","primary_source":"playstation"}}'
    assert(decode(ui_resolve(badge)).component == 'badges')
    assert(ui_resolve('{"slot":"game.badges","source":"not-playstation","store_game_id":"CUSA12345"}') == 'null')
    assert(ui_resolve('{"slot":"game.badges","plugin_id":"playstation-library","store_game_id":"CUSA12345"}') == 'null')
    assert(ui_resolve('{"slot":"game.context_actions","source":"playstation","source_plugin":"other","store_game_id":"CUSA12345"}') == 'null')
    assert(ui_resolve('{"slot":"game.context_actions","store_game_id":"CUSA12345"}') == 'null')
    assert(not next(calls))
end)

test('played and trophy titles merge only by identifiers; covers are imported by local ID', function()
    replies['games.propose'] = '{"ok":true,"game_id":65}'
    replies.http = {
        [[{"status_code":200,"body":{"titles":[null,{"titleId":"CUSA12345","name":"Game","playDuration":"PT12H3M4S","lastPlayedDateTime":"2024-06-05T05:01:02.321Z","imageUrl":null,"category":"ps4_game","npCommunicationId":"NPWR12345_00"}],"totalItemCount":17}}]],
        [[{"status_code":200,"body":{"trophyTitles":[{"npCommunicationId":"NPWR12345_00","trophyTitleName":"Different","trophyTitleIconUrl":"https://image.api.playstation.com/a.png"},{"npCommunicationId":"NPWR22222_00","trophyTitleName":"Game","trophyTitlePlatform":"PS3,PSVITA"}]}}]]}
    local result = decode(job_run('{"kind":"playstation.sync","offset":8}'))
    assert(result.ok and result.proposed == 2 and result.next_played_offset == 10)
    local http = calls['http.request']
    assert(http[1].url == 'https://m.np.playstation.com/api/gamelist/v2/users/me/titles?limit=8&offset=8')
    assert(http[2].url == 'https://m.np.playstation.com/api/trophy/v1/users/me/trophyTitles?limit=8&offset=8')
    assert(http[1].provider == 'playstation-library' and not calls['auth.request'])
    local rows = proposals()
    local row = rows.CUSA12345
    assert(row.name == 'Game' and row.platforms[1] == 'PS4' and row.playtime_baseline_s == 43384)
    assert(row.playtime_merge_policy == 'baseline_only_preserve_native' and row.is_installed == nil)
    assert(row.last_activity == '2024-06-05T05:01:02.321Z' and row.np_communication_id == 'NPWR12345_00')
    assert(rows.NPWR22222_00.platforms[1] == 'PS3' and rows.NPWR22222_00.platforms[2] == 'Vita')
    local media = calls['media.import'][1]
    assert(media.game_id == 65 and media.role == 'cover' and #media.idempotency_key > 0)
    assert(media.url == 'https://image.api.playstation.com/a.png' and not calls['launch.request'])
end)

test('ISO durations keep zero distinct from missing, malformed or out-of-order values', function()
    local item = {titleId = 'PPSA11111', platform = 'PS5'}
    local function read(s)
        item.playDuration = s
        local data = {store_game_id = 'PPSA11111', played_json = {titles = {item}}}
        local row = decode(metadata_resolve(encode(data)))
        assert(row.platforms[1] == 'PS5')
        return row.playtime_baseline_s
    end
    assert(read('PT0S') == 0 and read('PT123H') == 442800 and read('PT9M2S') == 542)
    assert(read('PT') == nil and read('PT1S2H') == nil and read('PT1Mfoo') == nil)
    assert(read('P1DT2H') == 93600 and read('P1D') == 86400)
    assert(duration('PT9007199254740991S') == 9007199254740991)
    for _, bad in ipairs({'P', 'P1DT', 'pt1h', 'P1dT2H',
        'P-1D', 'PT1.5S', 'PT9007199254740992S'}) do
        assert(duration(bad) == nil, bad)
    end
    assert(not next(calls))
end)

test('null title lists are empty only when the feed reports zero items', function()
    local result = decode(library_sync([[{"played_json":{"titles":null,"totalItemCount":0},
        "trophy_json":{"trophyTitles":null,"totalItemCount":0}}]]))
    assert(result.ok and result.proposed == 0 and not calls['games.propose'])
    local invalid = decode(library_sync('{"played_json":{"titles":null,"totalItemCount":1}}'))
    assert(not invalid.ok and invalid.played_failed)
end)

test('one failed service leaves usable records; reject lookalike cover hosts', function()
    replies.http = {'{"status_code":429}',
        [[{"status_code":200,"body":{"trophyTitles":[{"npCommunicationId":"NPWR12345_00","trophyTitleName":"Test","trophyTitleIconUrl":"https://image.api.playstation.com.evil.example/a"}]}}]]}
    replies['games.propose'] = '{"game_id":4}'
    local result = decode(library_sync('{}'))
    assert(not result.ok and result.played_failed and not result.trophy_failed and result.proposed == 1)
    assert(proposals().NPWR12345_00.cover_url == nil and not calls['media.import'])
    assert(decode(calls.progress).status == 'failed')
end)

test('context refresh is scoped to the selected game; a foreign source cannot write', function()
    local ui = decode(ui_resolve('{"slot":"game.context_actions","source":"playstation","store_game_id":"CUSA12345"}'))
    local action = ui.payload.actions[1]
    assert(action.id == 'playstation.refresh')
    local p = {action = action.id, source = 'other', store_game_id = action.params.store_game_id,
        played_json = {titles = {{titleId = 'CUSA12345'}, {titleId = 'CUSA99999'}}}}
    assert(not decode(action_invoke(encode(p))).ok and not next(calls))
    p.source = 'playstation'
    assert(decode(action_invoke(encode(p))).ok)
    assert(#calls['games.propose'] == 1 and proposals().CUSA12345)
end)

test('a rejected game cannot import media; retry keys reflect changed playtime', function()
    local item = {titleId = 'PPSA12345', imageUrl = 'https://image.api.playstation.com/cover', playDuration = 'PT5M'}
    local page = {played_json = {titles = {item}}}
    denied = 'games.propose'
    assert(decode(library_sync(encode(page))).rejected == 1 and not calls['media.import'])
    denied = nil
    assert(decode(library_sync(encode(page))).ok)
    item.playDuration = 'PT6M'
    assert(decode(library_sync(encode(page))).ok)
    local writes = calls['games.propose']
    assert(writes[1].idempotency_key == writes[2].idempotency_key)
    assert(writes[2].idempotency_key ~= writes[3].idempotency_key)
end)

return tostring(passed)
