-- Run after src/main.lua in the same chunk (no file access in the sandbox).
-- run_test(n) runs one test, so each gets a full step budget like a real call.
local tests, passed, calls, store, http, refuse, kv_reply, library = {}, 0
local STREAM = 'https://video.akamai.steamstatic.com/store_trailers/620/9/ab12/1795770519/'
local LEGACY = 'https://video.akamai.steamstatic.com/store_trailers/77/'

function host_call(method, raw)
    local p = decode(raw)
    calls[method] = calls[method] or {}
    table.insert(calls[method], p)
    if method == 'kv.get' then return encode({value = store[p.key]}) end
    if method == 'kv.set' then
        if kv_reply then return kv_reply(p) end
        store[p.key] = p.value
        return '{"ok":true}'
    end
    if method == 'games.query' then return library end
    if method == 'http.request' then return http(p.url) end
    if method == 'media.import' and refuse then return refuse(p) end
    return '{"ok":true}'
end

local function respond(body, status) return encode({status_code = status or 200, body = body}) end

local function movies(app, list) return respond(encode({[app] = {success = true, data = {movies = list}}})) end

local function movie(id, extra)
    local item = {id = id, highlight = true, hls_h264 = STREAM .. 'hls_264_master.m3u8?t=17'}
    for k, v in pairs(extra or {}) do item[k] = v end
    return item
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    calls, store, refuse, kv_reply = {}, {}, nil, nil
    library = '{"games":[{"id":7,"name":"Portal 2","primary_source":"steam","store_game_id":"620"}]}'
    http = function() return movies('620', {movie(77)}) end
    tests[n][2]()
    for _, method in ipairs({'launch.request', 'tool.run', 'ui.publish', 'auth.request'}) do assert(not calls[method]) end
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

local function run(extra, outer)
    local p = {game_id = 7, force = true}
    for k, v in pairs(extra or {}) do p[k] = v end
    local env = {kind = 'steam-trailers.fetch', job_id = 3, payload = p}
    for k, v in pairs(outer or {}) do env[k] = v end
    return decode(job_run(encode(env)))
end

local function imports() return calls['media.import'] or {} end

test('a click only queues background work and preserves provenance with compact keys', function()
    assert(decode(initialize('{}')).protocol == 1 and library_sync('{}') == 'null' and decode(shutdown('{}')).ok)
    assert(decode(action_invoke('{"action":"steam-trailers.fetch","game_id":7,"primary_source":"steam","store_game_id":"620","title":"Portal 2"}')).queued)
    local job = calls['jobs.enqueue'][1]
    assert(job.priority == 'background' and job.payload.game_id == 7)
    assert(job.payload.primary_source == 'steam' and job.payload.store_game_id == '620')
    assert(#job.idempotency_key > 0 and #job.idempotency_key <= 64)
    assert(not calls['http.request'] and not calls['media.import'])
    assert(not decode(action_invoke('{"action":"other","game_id":7}')).ok)
end)

test('new games are skipped until automatic fetching is on', function()
    assert(decode(metadata_resolve('{"game_id":7}')).skipped and not calls['jobs.enqueue'])
    action_invoke('{"action":"steam-trailers.configure","auto_fetch":true}')
    assert(decode(metadata_resolve('{"game_id":7}')).queued and calls['jobs.enqueue'][1].payload.force == false)
end)

test('480p uses plain files, compact idempotency keys, and reports passive progress', function()
    local result = run()
    assert(result.status == 'imported' and result.trailer == 'mp4' and #imports() == 2)
    assert(calls['http.request'][1].url == 'https://store.steampowered.com/api/appdetails?appids=620&filters=movies')
    assert(imports()[1].url == LEGACY .. 'movie480.mp4' and imports()[1].role == 'trailer')
    assert(imports()[2].url == STREAM .. 'microtrailer.mp4' and imports()[2].role == 'microtrailer')
    assert(imports()[1].idempotency_key ~= imports()[2].idempotency_key)
    assert(#imports()[1].idempotency_key <= 64 and #imports()[2].idempotency_key <= 64)
    local events = calls['jobs.progress']
    assert(events[1].job_id == 3 and events[1].percent == 0 and events[#events].percent == 100)
    run({force = false})
    assert(#calls['http.request'] == 1 and #imports() == 2)
end)

test('the newest movies fall back to the capped stream, declared as HLS', function()
    refuse = function(p) return p.format == 'mp4' and p.role == 'trailer' and '{"ok":false}' or '{"ok":true}' end
    assert(run().trailer == 'hls')
    local stream = imports()[2]
    assert(stream.mime == 'application/vnd.apple.mpegurl' and stream.max_height == 480)
end)

test('max and microtrailer-only quality', function()
    action_invoke('{"action":"steam-trailers.configure","quality":"max"}')
    run()
    assert(imports()[1].url == LEGACY .. 'movie_max.mp4' and imports()[1].max_height == nil)
    action_invoke('{"action":"steam-trailers.configure","quality":"microtrailer-only"}')
    calls['media.import'] = nil
    assert(run().status == 'imported' and #imports() == 1 and imports()[1].role == 'microtrailer')
    assert(not decode(action_invoke('{"action":"steam-trailers.configure","quality":"4k"}')).ok)
end)

test('URLs outside the 5 Steam video CDN hosts (incl. store.steampowered.com) never reach media.import', function()
    local bad = {'http://video.akamai.steamstatic.com/a.mp4', 'https://video.akamai.steamstatic.com.evil.com/a.mp4',
        'https://evil.com/a.mp4', 'https://store.steampowered.com/x.mp4',
        'https://user@video.akamai.steamstatic.com/a.mp4',
        'https://video.akamai.steamstatic.com:444/a.mp4', 'https://video.akamai.steamstatic.com\\@evil.com/a.mp4',
        'https://video.akamai.steamstatic.com/../a.mp4', 'https://video.akamai.steamstatic.com/a.mp4#x',
        'https://VIDEO.akamai.steamstatic.com/a.mp4', 'https://video.akamai.steamstatic.com/a.exe'}
    for _, url in ipairs(bad) do assert(not media_format(url), url) end
    assert(media_format('https://shared.fastly.steamstatic.com/a.mp4?t=1') == 'mp4')
    http = function()
        return movies('620', {movie(77, {mp4 = {['480'] = 'https://store.steampowered.com/x.mp4'}, hls_h264 = bad[2]})})
    end
    run()
    for _, item in ipairs(imports()) do
        assert(not item.url:find('store.steampowered.com', 1, true))
        assert(item.url:sub(1, #LEGACY) == LEGACY)
    end
end)

test('outer now_s is preserved, download 429s double backoff, and partial 429 propagates retry fields', function()
    -- Outer envelope now_s enforces backoff window.
    http = function() return '{"status_code":429,"body":null}' end
    local result = run({}, {now_s = 1000})
    assert(result.error == 'rate_limited' and result.retryable and result.retry_after_s == 60)
    assert(store['game:7'] == nil and not calls['media.import'])
    local early = run({}, {now_s = 1030})
    assert(early.error == 'backing_off' and early.retry_after_s == 30 and #calls['http.request'] == 1)
    -- Consecutive download-stage 429s MUST double backoff (60s -> 120s -> 240s) and NOT clear on appdetails 200!
    store = {}
    calls['http.request'], calls['media.import'] = nil, nil
    http = function() return movies('620', {movie(77)}) end
    refuse = function() return '{"status_code":429}' end
    local dl1 = run({}, {now_s = 2000})
    assert(dl1.error == 'rate_limited' and dl1.retryable and dl1.retry_after_s == 60 and #imports() == 1)
    local dl2 = run({}, {now_s = 2060})
    assert(dl2.error == 'rate_limited' and dl2.retryable and dl2.retry_after_s == 120)
    assert(store.backoff.attempts == 2)
    -- Partial result (trailer OK + microtrailer 429) must propagate retryable=true, reason, retry_after_s, and keep backoff!
    refuse = function(p) return p.role == 'microtrailer' and '{"status_code":429}' or '{"ok":true}' end
    local part = run({}, {now_s = 2180})
    assert(part.ok and part.status == 'partial' and part.trailer == 'mp4' and part.microtrailer == nil)
    assert(part.retryable == true and part.reason == 'rate_limited' and part.retry_after_s == 240)
    assert(store.backoff.attempts == 3)
    -- Clearing backoff happens ONLY when all requested downloads succeed.
    refuse = nil
    local ok_res = run({}, {now_s = 2420})
    assert(ok_res.ok and ok_res.status == 'imported' and store.backoff.attempts == nil)
end)

test('failed, 404 and null media.import replies are never cached', function()
    refuse = function() error('denied') end
    assert(run().error == 'import_failed' and store['game:7'] == nil)
    for _, bad_reply in ipairs({'{"status_code":404}', 'null'}) do
        refuse = function() return bad_reply end
        assert(run().error == 'import_failed' and store['game:7'] == nil, bad_reply)
    end
end)

test('contradictory media.import replies are rejected and never cached', function()
    for _, bad_reply in ipairs({'{"id":false}', '{"id":0,"accepted":false,"imported":false}', '{"ok":true,"imported":false}'}) do
        refuse = function() return bad_reply end
        assert(run().error == 'import_failed' and store['game:7'] == nil, bad_reply)
    end
end)

test('wrong-method media.import and stored=false/true on kv.set are enforced', function()
    for _, bad_reply in ipairs({'{"game_id":7}', '{"game_id":7,"success":false}', '{"ok":true,"stored":false}'}) do
        refuse = function() return bad_reply end
        assert(run().error == 'import_failed' and store['game:7'] == nil, bad_reply)
    end
    refuse = nil
    kv_reply = function() return '{"ok":true,"stored":false}' end
    assert(decode(action_invoke('{"action":"steam-trailers.configure","quality":"max"}')).error == 'state_failed')
    kv_reply = function(p) store[p.key] = p.value return '{"stored":true}' end
    assert(decode(action_invoke('{"action":"steam-trailers.configure","quality":"max"}')).ok)
end)

test('malformed Steam replies, empty object or null data.movies are never cached as answers', function()
    for _, reply in ipairs({
        '{"status_code":200,"body":"null"}',
        '{"status_code":200,"body":"<html>"}',
        '{}',
        respond('{"620":{}}'),
        respond('{"620":{"success":true}}'),
        respond('{"620":{"success":true,"data":{"movies":"bad"}}}'),
        respond('{"620":{"success":true,"data":{"movies":{}}}}'),
        respond('{"620":{"success":true,"data":{"movies":null}}}'),
        respond('{"620":{"success":true,"data":{"movies":{"id":77}}}}'),
    }) do
        http = function() return reply end
        local res = run()
        assert(not res.ok and store['game:7'] == nil, reply)
    end
end)

test('definitive Steam answers (success=false or empty data) are remembered', function()
    http = function() return respond('{"620":{"success":true,"data":[]}}') end
    assert(run().error == 'no_trailers' and store['game:7'].status == 'no_trailers')
    assert(run({force = false}).cached and #calls['http.request'] == 1)
    store = {}
    calls['http.request'] = nil
    http = function() return respond('{"620":{"success":false}}') end
    assert(run().error == 'not_found' and store['game:7'].status == 'not_found')
    assert(run({force = false}).cached and #calls['http.request'] == 1)
end)

test('strict Steam provenance rejects non-Steam and conflicting identities without HTTP calls', function()
    -- Non-Steam game with stray steam_appid MUST be rejected with zero HTTP calls!
    library = '{"games":[{"id":7,"name":"Portal 2","primary_source":"gog","steam_appid":620,"store_game_id":"620"}]}'
    local res = run()
    assert(not res.ok and res.error == 'not_steam' and not calls['http.request'] and not calls['media.import'])
    -- Conflicting payload source vs library Steam record MUST be rejected without HTTP calls!
    library = '{"games":[{"id":7,"name":"Portal 2","primary_source":"steam","store_game_id":"620"}]}'
    assert(decode(action_invoke('{"action":"steam-trailers.fetch","game_id":7,"primary_source":"gog","steam_appid":620}')).error == 'not_steam')
    assert(run({primary_source = 'gog', steam_appid = 620}).error == 'not_steam' and not calls['http.request'])
    -- Conflicting outer primary_source vs nested game.primary_source MUST be rejected!
    assert(decode(action_invoke('{"action":"steam-trailers.fetch","game_id":7,"primary_source":"gog","game":{"id":7,"primary_source":"steam","store_game_id":"620"}}')).error == 'not_steam')
    assert(run({primary_source = 'gog', game = {id = 7, primary_source = 'steam', store_game_id = '620'}}).error == 'not_steam' and not calls['http.request'])
    -- Fail closed when games.query returns null, empty, or fails (never fall through to Steam HTTP/media.import)!
    for _, bad_lib in ipairs({'null', '{"games":[]}', '{"error":"db_down"}'}) do
        library = bad_lib
        local r = run({primary_source = 'steam', store_game_id = '620', title = 'Portal 2'})
        assert(not r.ok and not calls['http.request'] and not calls['media.import'], bad_lib)
    end
    library = '{"games":[{"id":7,"name":"Portal 2","primary_source":"steam","store_game_id":"620"}]}'
    -- Conflicting steam_appid vs store_game_id MUST be rejected without HTTP calls!
    assert(run({steam_appid = 730}).error == 'conflicting_identity' and not calls['http.request'])
    -- Verified steam-library game without store_game_id may resolve via title search + byte-vector body.
    library = '{"games":[{"id":7,"name":"Portal™ 2","primary_source":"steam-library"}]}'
    local items = '{"items":[{"type":"app","name":"Portal 2 Soundtrack","id":5},{"type":"app","name":"PORTAL 2","id":620}]}'
    http = function(url)
        if url:find('appdetails', 1, true) then return movies('620', {movie(77)}) end
        return respond({items:byte(1, #items)})
    end
    assert(run().ok and calls['http.request'][1].url:find('term=Portal%E2%84%A2%202&', 1, true))
    items = items:gsub('Portal 2 Soundtrack', 'Portal 2')
    store = {}
    assert(run().error == 'ambiguous_match')
end)

test('settings and context action are declarative', function()
    local action = decode(ui_resolve('{"slot":"game.context_actions","game_id":7}')).payload.actions[1]
    assert(action.id == 'steam-trailers.fetch' and action.label == 'Fetch Steam trailer & microtrailer')
    assert(decode(ui_resolve('{"slot":"settings.steam-trailers"}')).payload.rows[1].value == '480p')
    assert(ui_resolve('{"slot":"home.sections"}') == 'null' and not calls['http.request'])
end)

-- Plain Lua has io and no step budget, so it can run the whole suite at once.
if io then
    for n in ipairs(tests) do run_test(n) end
    print('steam-trailers: ' .. passed .. ' passed')
end
