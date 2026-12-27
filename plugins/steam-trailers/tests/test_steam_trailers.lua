-- Run after src/main.lua in the same chunk (no file access in the sandbox).
-- run_test(n) runs one test, so each gets a full step budget like a real call.
local tests, passed, calls, store, http, refuse, library = {}, 0
local STREAM = 'https://video.akamai.steamstatic.com/store_trailers/620/9/ab12/1795770519/'
local LEGACY = 'https://video.akamai.steamstatic.com/store_trailers/77/'

function host_call(method, raw)
    local p = decode(raw)
    calls[method] = calls[method] or {}
    table.insert(calls[method], p)
    if method == 'kv.get' then return encode({value = store[p.key]}) end
    if method == 'kv.set' then store[p.key] = p.value end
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
    calls, store, refuse = {}, {}, nil
    library = '{"games":[{"id":7,"name":"Portal 2","primary_source":"steam","store_game_id":"620"}]}'
    http = function() return movies('620', {movie(77)}) end
    tests[n][2]()
    for _, method in ipairs({'launch.request', 'tool.run', 'ui.publish', 'auth.request'}) do assert(not calls[method]) end
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

local function run(extra)
    local p = {game_id = 7, force = true}
    for k, v in pairs(extra or {}) do p[k] = v end
    return decode(job_run(encode({kind = 'steam-trailers.fetch', job_id = 3, payload = p})))
end

local function imports() return calls['media.import'] or {} end

test('a click only queues background work', function()
    assert(decode(initialize('{}')).protocol == 1 and library_sync('{}') == 'null' and decode(shutdown('{}')).ok)
    assert(decode(action_invoke('{"action":"steam-trailers.fetch","game_id":7,"game":null}')).queued)
    local job = calls['jobs.enqueue'][1]
    assert(job.priority == 'background' and job.payload.game_id == 7 and #job.idempotency_key > 0)
    assert(not calls['http.request'] and not calls['media.import'])
    assert(not decode(action_invoke('{"action":"other","game_id":7}')).ok)
end)

test('new games are skipped until automatic fetching is on', function()
    assert(decode(metadata_resolve('{"game_id":7}')).skipped and not calls['jobs.enqueue'])
    action_invoke('{"action":"steam-trailers.configure","auto_fetch":true}')
    assert(decode(metadata_resolve('{"game_id":7}')).queued and calls['jobs.enqueue'][1].payload.force == false)
end)

test('480p uses plain files and reports passive progress', function()
    local result = run()
    assert(result.status == 'imported' and result.trailer == 'mp4' and #imports() == 2)
    assert(calls['http.request'][1].url == 'https://store.steampowered.com/api/appdetails?appids=620&filters=movies')
    assert(imports()[1].url == LEGACY .. 'movie480.mp4' and imports()[1].role == 'trailer')
    assert(imports()[2].url == STREAM .. 'microtrailer.mp4' and imports()[2].role == 'microtrailer')
    assert(imports()[1].idempotency_key ~= imports()[2].idempotency_key)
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

test('URLs outside the Steam video hosts never reach media.import', function()
    local bad = {'http://video.akamai.steamstatic.com/a.mp4', 'https://video.akamai.steamstatic.com.evil.com/a.mp4',
        'https://evil.com/a.mp4', 'https://user@video.akamai.steamstatic.com/a.mp4',
        'https://video.akamai.steamstatic.com:444/a.mp4', 'https://video.akamai.steamstatic.com\\@evil.com/a.mp4',
        'https://video.akamai.steamstatic.com/../a.mp4', 'https://video.akamai.steamstatic.com/a.mp4#x',
        'https://VIDEO.akamai.steamstatic.com/a.mp4', 'https://video.akamai.steamstatic.com/a.exe'}
    for _, url in ipairs(bad) do assert(not media_format(url), url) end
    assert(media_format('https://shared.fastly.steamstatic.com/a.mp4?t=1') == 'mp4')
    http = function() return movies('620', {movie(77, {mp4 = {['480'] = bad[3]}, hls_h264 = bad[2]})}) end
    run()
    for _, item in ipairs(imports()) do assert(item.url:sub(1, #LEGACY) == LEGACY) end
end)

test('429 and 5xx back off for every game, grow, and clear on success', function()
    http = function() return '{"status_code":429,"body":null}' end
    local result = run({now_s = 1000})
    assert(result.error == 'rate_limited' and result.retryable and result.retry_after_s == 60)
    assert(store['game:7'] == nil and not calls['media.import'])
    assert(run({now_s = 1030}).error == 'backing_off' and #calls['http.request'] == 1)
    http = function() return '{"status_code":503}' end
    result = run({now_s = 1060})
    assert(result.error == 'server_error' and result.retry_after_s == 120)
    http = function() return movies('620', {movie(77)}) end
    assert(run({now_s = 1180}).ok and store.backoff.attempts == nil)
end)

test('a rate limit during download stops the remaining URLs', function()
    refuse = function() return '{"status_code":429}' end
    assert(run().error == 'rate_limited' and #imports() == 1 and store['game:7'] == nil)
end)

test('failed downloads and broken replies are never remembered as answers', function()
    refuse = function() error('denied') end
    assert(run().error == 'import_failed' and store['game:7'] == nil)
    for _, reply in ipairs({'{"status_code":200,"body":"null"}', '{"status_code":200,"body":"<html>"}', '{}'}) do
        http = function() return reply end
        assert(not run().ok and store['game:7'] == nil)
    end
end)

test('Steam answers without trailers are remembered', function()
    http = function() return respond('{"620":{"success":true,"data":[]}}') end
    assert(run().error == 'no_trailers' and store['game:7'].status == 'no_trailers')
    assert(run({force = false}).cached and #calls['http.request'] == 1)
end)

test('title search accepts one exact match and a byte-vector body', function()
    library = '{"games":[{"id":7,"name":"Portal™ 2","primary_source":"gog","store_game_id":"620"}]}'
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
