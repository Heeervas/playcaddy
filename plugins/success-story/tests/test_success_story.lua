-- Concatenate after src/main.lua. The VM runner can select one case per call.
local request = '{"game_id":7,"provider":"steam","store_game_id":"220"}'
local action = '{"game_id":7,"action":"success-story.refresh"}'
local steam = [[{"status_code":200,"body":{"playerstats":{"success":true,"achievements":[
    {"apiname":"A","achieved":1,"unlocktime":100,"percent":3},
    {"apiname":"B","achieved":1,"unlocktime":300,"percent":10},
    {"apiname":"C","achieved":1,"unlocktime":200,"percent":10.1},
    {"apiname":"D","achieved":0,"unlocktime":0}]}}}]]
local http, rates, cache, writes, urls, deny, status, provider, queried
function host_call(method, raw)
    local p = decode(raw)
    if method == deny then return '{"ok":false}' end
    if method == 'auth.request' then
        provider = p.provider
        return '{"user_id":"123","error":null}'
    end
    if method == 'games.query' then
        queried = true
        return '{"games":[{"id":7,"sources":[{"plugin_id":"steam","store_game_id":"220"}]}]}'
    end
    if method == 'http.request' then
        urls[#urls + 1] = p.url
        if p.url:find('GlobalAchievement', 1, true) then return rates end
        return http
    end
    if method == 'kv.set' then
        writes[#writes + 1] = p
        cache = p.value
    end
    if method == 'kv.get' then return encode({value = cache}) end
    if method == 'jobs.progress' then status = p.status end
    return '{"ok":true}'
end
local count, passed = 0, 0
local function test(name, fn)
    count = count + 1
    if only_case and only_case ~= count then return end
    http, rates, cache, writes, urls, deny, status, provider = steam, nil, nil, {}, {}, nil, nil, nil
    queried = false
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end
local function view(slot, component)
    return ui_resolve(encode({slot = slot, component = component, game_id = 7}))
end

test('protocol lifecycle and static declarations are offline', function()
    local sync = decode(library_sync('{}'))
    assert(decode(initialize('{}')).protocol == 1 and sync.ok and sync.skipped and decode(shutdown('{}')).ok)
    assert(decode(view('game.context_actions')).payload.actions[1].id == 'success-story.refresh')
    assert(decode(view('settings.success-story')).component == 'metadata-rows')
    assert(not decode(action_invoke(request)).ok and #urls == 0)
end)

test('Steam progress, exact rarity boundaries, recent and rarest unlocks', function()
    assert(decode(metadata_resolve(request)).cached and provider == 'steam')
    assert(urls[1] == 'https://api.steampowered.com/ISteamUserStats/GetPlayerAchievements/v1/?appid=220&steamid=123&l=english')
    assert(cache.unlocked == 3 and cache.total == 4 and cache.percentage == 75 and not cache.platinum)
    assert(cache.tiers.common == 1 and cache.tiers.rare == 1 and cache.tiers['ultra-rare'] == 1)
    assert(cache.recent[1].title == 'B' and cache.recent[1].unlocked_at == 300 and cache.rarest[1].title == 'A')
end)

test('Steam global percentages join by API name, not position', function()
    http = [[{"status_code":200,"body":"{\"playerstats\":{\"achievements\":[{\"apiname\":\"A\",\"achieved\":1,\"percent\":\"\"},{\"apiname\":\"B\",\"achieved\":1,\"percent\":null}]}}"}]]
    rates = [[{"status_code":200,"body":{"achievementpercentages":{"achievements":[{"name":"B","percent":95},{"name":"A","percent":1.5}]}}}]]
    assert(decode(job_run(request)).ok and #urls == 2)
    assert(cache.rarest[1].title == 'A' and cache.rarest[1].tier == 'ultra-rare' and cache.rarest[1].rarity_bp == 150)
    assert(cache.rarest[2].title == 'B' and cache.rarest[2].rarity_bp == 9500)
end)

test('GOG timestamps and null locked dates', function()
    http = [[{"status_code":200,"body":{"items":[{"name":"First","date_unlocked":"2025-01-01T10:20:30Z"},{"name":"Second","date_unlocked":null}]}}]]
    assert(decode(job_run('{"game_id":7,"provider":"gog","client_id":"99"}')).ok)
    assert(urls[1] == 'https://gameplay.gog.com/clients/99/users/123/achievements' and provider == 'gog')
    assert(cache.recent[1].unlocked_at == '2025-01-01T10:20:30Z' and cache.unlocked == 1 and cache.total == 2)
end)

test('Epic completion and fullscreen card', function()
    http = [[{"status_code":200,"body":{"achievements":[{"achievementId":"Winner","progress":100,"unlockTime":25}]}}]]
    assert(decode(job_run('{"game":{"id":7,"provider":"epic","deployment_id":"test-1"}}')).ok)
    assert(provider == 'epic' and urls[1] == 'https://api.epicgames.dev/achievements/v1/test-1/users/123/achievements')
    assert(cache.platinum and cache.percentage == 100 and decode(view('game.badges')).payload.badges[1].label == '100%')
    local card = decode(view('fullscreen.game')).payload.cards[1]
    assert(card.subtitle == '1/1 unlocked' and card.badge == '100%')
end)

test('RetroAchievements keyed results and computed global rarity', function()
    http = [[{"status_code":200,"body":{"NumDistinctPlayersCasual":100,"Achievements":{"2":{"Title":"Two","NumAwarded":2,"DateEarned":"2025-01-03 12:00:00"},"3":{"Title":"Three","DateEarned":"","DateEarnedHardcore":"2025-01-04 12:00:00"}}}}]]
    assert(decode(job_run('{"game_id":7,"provider":"retroachievements","ra_game_id":3}')).ok)
    assert(urls[1] == 'https://retroachievements.org/API/API_GetGameInfoAndUserProgress.php?g=3&u=123')
    assert(cache.unlocked == 2 and cache.total == 2 and cache.rarest[1].tier == 'ultra-rare')
    assert(cache.recent[1].unlocked_at == '2025-01-04 12:00:00')
end)

test('refresh lookup, cache-only progress and renderer list', function()
    assert(decode(action_invoke(action)).ok)
    local bar = decode(view('game.section'))
    assert(bar.slot == 'details.success-story' and bar.payload.current == 3 and bar.payload.total == 4)
    local list = decode(view('details.success-story', 'list'))
    assert(list.component == 'list' and list.payload.items[1].title == 'B' and list.payload.items[4].title == 'A')
    assert(decode(view('game.badges')).payload.badges[1].label == '3/4' and #urls == 1)
    assert(ui_resolve('{"slot":"game.badges","game_id":9}') == 'null')
end)

test('empty achievements invalidate old progress and never award platinum', function()
    assert(view('game.section') == 'null')
    job_run(request)
    http = '{"status_code":200,"body":{"playerstats":{"achievements":[]}}}'
    assert(decode(job_run(request)).ok and not cache.platinum)
    assert(view('game.section') == 'null' and view('game.badges') == 'null' and view('fullscreen.game') == 'null')
end)

test('identical writes replay but a changed timestamp changes identity', function()
    metadata_resolve(request)
    action_invoke(action)
    assert(#writes[1].idempotency_key <= 64)
    assert(writes[1].idempotency_key == writes[2].idempotency_key)
    http = steam:gsub('300', '301')
    job_run(request)
    assert(writes[3].idempotency_key ~= writes[2].idempotency_key)
end)

test('unsupported source, unsafe ID and mismatched local game never reach HTTP', function()
    assert(decode(job_run('{"game_id":7,"provider":"foreign","store_game_id":"1"}')).skipped)
    assert(decode(job_run('{"game_id":7,"provider":"epic","store_game_id":"../test"}')).skipped)
    for field, store in pairs({client_id = 'gog', deployment_id = 'epic', ra_game_id = 'retroachievements', appid = 'steam'}) do
        assert(decode(job_run(encode({game_id = 7, provider = store, [field] = '../bad'}))).skipped)
    end
    assert(not queried and not provider and #urls == 0)
    assert(not decode(job_run('{"game_id":7,"game":{"id":9}}')).ok)
end)

test('auth and cache denials do not manufacture success', function()
    deny = 'auth.request'
    assert(decode(job_run(request)).error == 'auth_required' and #urls == 0)
    deny = 'kv.set'
    assert(decode(job_run(request)).error == 'cache_failed' and not cache)
end)

test('partial and over-budget collections cannot award false platinum', function()
    http = '{"status_code":200,"body":{"total_count":2,"items":[{"name":"One","unlocked":true}]}}'
    assert(decode(job_run('{"game_id":7,"provider":"gog","client_id":"99"}')).error == 'invalid_response')
    http = '{"status_code":200,"body":{"playerstats":{"achievements":['
        .. string.rep('{"achieved":0,"name":"Locked"},', 400) .. '{"achieved":1,"name":"Final"}]}}}'
    assert(decode(job_run(request)).error == 'response_too_large' and not cache)
end)

test('429, 5xx and malformed achievements fail without writes', function()
    for _, case in ipairs({{'{"status_code":429}', 'rate_limited'}, {'{"status":502}', 'http_error'},
        {'{"status":200,"body":{"playerstats":{"success":false}}}', 'invalid_response'},
        {encode({status = 200, body = '{"playerstats":{"achievements":[{"apiname":"A","achieved":1,"unlocktime":02}]}}'}), 'invalid_response'},
        {'{"status":200,"body":{"playerstats":{"achievements":[null]}}}', 'invalid_response'}}) do
        http = case[1]
        local result = decode(job_run(request))
        assert(not result.ok and result.error == case[2] and status == case[2])
    end
    assert(#urls == 5 and #writes == 0)
end)

test('destination plugin ID does not mask an explicit Steam ID', function()
    assert(decode(job_run('{"game_id":7,"plugin_id":"success-story","steam_appid":220}')).cached)
    assert(not queried and cache.store_game_id == '220')
end)

test('provider aliases select the matching library source', function()
    for _, alias in ipairs({'Steam', 'steam-library'}) do
        assert(decode(job_run(encode({game_id = 7, provider = alias}))).cached)
    end
    assert(#urls == 2 and cache.provider == 'steam')
end)

test('highlight titles cannot trip the slot script guard', function()
    http = [[{"status_code":200,"body":{"items":[{"name":"First JaVaScRiPt:VBSCRIPT: data:Text/HTML \"Win\"","date_unlocked":12}]}}]]
    assert(decode(job_run('{"game_id":7,"provider":"gog","client_id":"99"}')).cached)
    assert(cache.recent[1].title == 'First "Win"')
    assert(decode(view('game.section', 'list')).payload.items[1].title == 'First "Win"')
end)

test('empty broker vector is an invalid body, not a transport failure', function()
    http = '{"status_code":200,"body":[]}'
    assert(decode(job_run(request)).error == 'invalid_response' and not cache)
end)

test('150 Steam achievements and global rates fit one refresh', function()
    local rows, percentages = {}, {}
    for i = 1, 150 do
        rows[i] = string.format('{"apiname":"ACH_WIN_%d","achieved":1,"unlocktime":%d,'
            .. '"name":"Win %d","description":"Complete the game"}', i, 1700000000 + i, i)
        percentages[i] = string.format('{"name":"ACH_WIN_%d","percent":12.5}', i)
    end
    http = '{"status_code":200,"body":{"playerstats":{"success":true,"achievements":[' .. table.concat(rows, ',') .. ']}}}'
    rates = '{"status_code":200,"body":{"achievementpercentages":{"achievements":[' .. table.concat(percentages, ',') .. ']}}}'
    assert(decode(job_run(request)).cached and cache.total == 150 and cache.tiers.common == 150)
    assert(cache.recent[1].title == 'Win 150' and cache.rarest[1].rarity_bp == 1250)
end)

print('success-story: ' .. passed .. ' passed')
return tostring(passed)
