-- Concatenate after src/main.lua. The VM runner can select one case per call.
local request = '{"game_id":7,"steam_appid":220,"now_s":100}'
local action = '{"action":"steam-reviews.refresh","game_id":7,"steam_appid":220,"now_ms":100000}'
local summary = '"query_summary":{"review_score_desc":"Overwhelmingly Positive","total_positive":96,"total_negative":4}'
local function response(rows)
    return '{"status_code":200,"body":{"success":1,' .. summary .. ',"reviews":[' .. rows .. ']}}'
end
local http, games, cache, writes, urls, deny, status
function host_call(method, raw)
    local p = decode(raw)
    if deny == method then return '{"ok":false}' end
    if method == 'games.query' then return games end
    if method == 'http.request' then
        urls[#urls + 1] = p.url
        return http
    end
    if method == 'kv.set' then
        writes[#writes + 1] = p
        cache = p.value
    end
    if method == 'kv.get' then return encode({value = cache}) end
    if method == 'jobs.progress' then status = p.status end
    return '{"ok":true,"error":null}'
end
local count, passed = 0, 0
local function test(name, fn)
    count = count + 1
    if only_case and only_case ~= count then return end
    http, games = response('{"votes_up":3,"review":"Great"}'), '{"games":[]}'
    cache, writes, urls, deny, status = nil, {}, {}, nil, nil
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end
local function view(slot, time)
    return ui_resolve(encode({slot = slot, game_id = 7, steam_appid = 220, now_s = time or 100}))
end

test('protocol lifecycle, settings and unknown action stay offline', function()
    local sync = decode(library_sync('{}'))
    assert(decode(initialize('{}')).protocol == 1 and sync.ok and sync.skipped and decode(shutdown('{}')).ok)
    assert(decode(ui_resolve('{"slot":"settings.steam-reviews"}')).component == 'metadata-rows')
    assert(decode(view('game.context_actions')).payload.actions[1].id == 'steam-reviews.refresh')
    assert(not decode(action_invoke(request)).ok and #urls == 0)
end)

test('no accidental Steam request, context action or stale badge for foreign games', function()
    assert(decode(job_run(request)).ok)
    for _, fields in ipairs({'"source":"gog","store_game_id":"220","appid":220',
        '"appid":220', '"game":{"id":7,"sources":[{"plugin_id":"epic","store_game_id":"220"}]}',
        '"steam_appid":"220?x"', '"steam_appid":0', '"steam_appid":220,"game":{"id":7,"steam_appid":440}'}) do
        local args = '{"game_id":7,' .. fields
        assert(decode(metadata_resolve(args .. '}')).skipped)
        assert(ui_resolve(args .. ',"slot":"game.badges"}') == 'null')
        assert(ui_resolve(args .. ',"slot":"game.context_actions"}') == 'null')
    end
    assert(#urls == 1 and #writes == 1)
end)

test('query uses only the matching library row and exact Steam source', function()
    games = [[{"games":[{"id":2,"steam_appid":9},{"id":7,"sources":[{"plugin_id":"steam-library","store_game_id":"220"}]}]}]]
    assert(decode(metadata_resolve('{"game_id":7,"game":null,"steam_app_id":null,"plugin_id":"steam-reviews"}')).ok)
    assert(urls[1] == 'https://store.steampowered.com/appreviews/220?json=1&num_per_page=5')
    assert(not decode(job_run('{"game_id":7,"game":{"id":2,"steam_appid":220}}')).ok and #urls == 1)
end)

test('summary and helpful excerpts are plain text, ranked and bounded on UTF-8 boundaries', function()
    http = response([[{"review":"low","votes_up":1},null,{"review":"<b>Great</b> [i]game[/i]\n","votes_up":9},
        {"review":"third","votes_up":2},{"votes_up":5,"review":"]] .. string.rep('a', 239) .. 'é"}')
    assert(decode(job_run(request)).cached)
    assert(cache.percentage == 96 and #cache.reviews == 3 and cache.reviews[1].review == 'Great game')
    assert(cache.reviews[2].review == string.rep('a', 239) and cache.reviews[3].review == 'third')
    local section = decode(view('game.section'))
    assert(section.slot == 'details.review-viewer' and section.payload.items[1].subtitle == '96 positive · 4 negative')
    assert(section.payload.items[2].title == 'Great game' and #urls == 1)
    assert(decode(view('game.badges')).payload.badges[1].label == 'Overwhelmingly Positive · 96%')
end)

test('TTL hits, exact expiry and manual refresh without changed-score key collisions', function()
    assert(view('details.review-viewer') == 'null')
    metadata_resolve(request)
    assert(writes[1].ttl_seconds == 86400 and #writes[1].idempotency_key <= 64)
    assert(decode(job_run('{"game_id":7,"steam_app_id":"220","now_s":86499}')).cached and #urls == 1)
    action_invoke(action)
    assert(#urls == 2 and writes[1].idempotency_key == writes[2].idempotency_key)
    http = response('{"votes_up":3,"review":"Different"}')
    action_invoke(action)
    assert(writes[2].idempotency_key ~= writes[3].idempotency_key)
    assert(view('game.badges', 86500) == 'null')
    assert(decode(job_run('{"game_id":7,"steam_appid":220,"now_s":86500}')).ok and #urls == 4)
    assert(writes[3].idempotency_key ~= writes[4].idempotency_key)
end)

test('a successful empty summary removes previously visible reviews', function()
    job_run(request)
    http = '{"status_code":200,"body":{"success":1,"query_summary":{"total_positive":0,"total_negative":0}}}'
    assert(decode(action_invoke(action)).ok and view('game.section') == 'null' and view('game.badges') == 'null')
end)

test('HTTP failures and malformed provider results do not overwrite or retry', function()
    for _, case in ipairs({{'{"status_code":429,"error":"slow"}', 'rate_limited'},
        {'{"status":503}', 'http_error'}, {'{"status":200,"body":"bad"}', 'invalid_response'},
        {'{"status":200,"body":{"success":0,' .. summary .. '}}', 'invalid_response'},
        {'{"status":200,"body":{"success":1,"query_summary":{"total_positive":-1,"total_negative":3}}}', 'invalid_response'}}) do
        http = case[1]
        local result = decode(job_run(request))
        assert(not result.ok and result.error == case[2] and status == case[2])
    end
    assert(#urls == 5 and #writes == 0)
end)

test('a failed cache write is reported, not a successful update', function()
    deny = 'kv.set'
    assert(decode(action_invoke(action)).error == 'cache_failed' and view('game.section') == 'null')
end)

test('compact broker bytes and escaped markup round trip without HTML', function()
    local json = [[{"success":1,]] .. summary .. [[,"reviews":[{"review":"\u003cb\u003eNice</b>"}]}]]
    local bytes = {}
    for i = 1, #json do bytes[i] = tostring(json:byte(i)) end
    http = '{"status_code":200,"body":[' .. table.concat(bytes, ',') .. ']}'
    assert(decode(job_run(request)).ok and cache.reviews[1].review == 'Nice')
    http = '{"status_code":200,"body":[256]}'
    assert(not decode(action_invoke(action)).ok and #writes == 1)
    http = '{"status_code":200,"body":[]}'
    assert(decode(action_invoke(action)).error == 'invalid_response' and #writes == 1)
end)

test('bounded scanning of a long review with malformed markup', function()
    http = response('{"review":"good' .. string.rep('<', 16000) .. '"}')
    assert(decode(job_run(request)).ok and cache.reviews[1].review == 'good')
end)

test('review text and score labels cannot trip the slot script guard', function()
    http = response([[{"review":"Great JaVaScRiPt:VBSCRIPT: Data:Text/HTML \"game\""}]]):gsub('Overwhelmingly', 'JavaScript:')
    assert(decode(job_run(request)).cached and cache.reviews[1].review == 'Great "game"')
    local items = decode(view('game.section')).payload.items
    assert(items[1].title == 'Positive · 96%' and items[2].title == 'Great "game"')
end)

test('positive summary without usable excerpts omits reviews', function()
    http = response('{"review":"<br>"}')
    assert(decode(job_run(request)).cached and cache.reviews == nil)
    assert(#decode(view('game.section')).payload.items == 1)
end)

print('steam-reviews: ' .. passed .. ' passed')
return tostring(passed)
