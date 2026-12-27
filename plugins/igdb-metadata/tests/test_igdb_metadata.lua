local request = '{"game_id":7,"igdb_id":42}'
local small = '{"status":200,"body":[{"id":42,"name":"Portal 2"}]}'
-- Concatenate with src/main.lua. The fixture broker handles JSON strings only.
local cases = {}
local calls, replies, cache, denied, auth_reply, settings
local function test(name, fn)
    cases[#cases + 1] = {name = name, run = fn}
end

-- Blood gives each invocation its own instruction budget.
function run_case(i)
    calls, replies, cache, denied, settings = {}, {}, nil, nil, nil
    auth_reply = '{"client_id":"example","access_token":"synthetic"}'
    cases[i].run()
    print('ok - ' .. cases[i].name)
end

function host_call(method, raw)
    calls[method] = calls[method] or {}
    local list = calls[method]
    list[#list + 1] = raw
    if denied == method then error('denied') end
    if method == 'http.request' then return replies[#list] end
    if method == 'games.query' then return '{"games":[{"id":9,"name":"Other"},{"id":7,"name":"Portal 2"}]}' end
    if method == 'auth.request' then return auth_reply end
    if method == 'kv.set' then cache = decode(raw).value end
    if method == 'kv.get' then return encode({value = settings or cache}) end
    return '{"ok":true,"error":null}'
end

local function call(method, index) return decode(calls[method][index or 1]) end
local function rejected(reason, input)
    local result = decode(metadata_resolve(input or request))
    assert(result.ok == false and result.error == reason, result.error or 'unexpected success')
    assert(not calls['games.propose'] and not calls['media.import'] and not calls['kv.set'])
end

test('protocol lifecycle, passive UI and unknown actions', function()
    assert(decode(initialize('{}')).protocol == 1 and decode(shutdown('{}')).ok)
    local sync = decode(library_sync('{}'))
    assert(sync.ok and sync.skipped)
    local item = decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1]
    assert(item.id == 'igdb-metadata.refresh' and item.label == 'Refresh IGDB metadata')
    assert(decode(ui_resolve('{"slot":"settings.igdb-metadata"}')).component == 'metadata-rows')
    assert(ui_resolve('{"slot":"other"}') == 'null')
    assert(not decode(action_invoke('{"action":"unknown"}')).ok and not next(calls))
end)

test('reject mismatched library identity and unsafe provider IDs before network access', function()
    rejected('invalid_game', '{"game_id":7,"game":{"id":2}}')
    rejected('invalid_id', '{"game_id":7,"igdb_id":"1;limit 500"}')
    assert(not next(calls))
end)

test('report rate limits and outages without retries or writes', function()
    replies = {'{"status_code":429,"error":"slow"}', '{"status":503,"body":null}'}
    rejected('rate_limited')
    rejected('server_error')
    assert(#calls['http.request'] == 2 and call('jobs.progress', 4).status == 'server_error')
end)

test('reject duplicate object keys even after null and Unicode escapes', function()
    assert(not pcall(decode, [[{"id":null,"\u0069d":42}]]))
    replies = {[[{"status":200,"body":"{\"id\":null,\"\\u0069d\":42}"}]]}
    rejected('invalid_response')
end)

test('denied proposals cannot populate caches or import artwork', function()
    denied, replies = 'games.propose', {small}
    assert(decode(metadata_resolve(request)).error == 'proposal_failed')
    assert(not calls['kv.set'] and not calls['media.import'])
end)

test('same write replays the same key; changed metadata produces a different key', function()
    replies = {small, small, (small:gsub('Portal 2', 'Portal 3'))}
    for i = 1, 3 do assert(decode(metadata_resolve(request)).ok) end
    local first = call('games.propose').idempotency_key
    local hex = first:match('^igdb%-metadata:games%.propose:%d+:(%x+)$')
    assert(hex and #hex == 16)
    assert(first == call('games.propose', 2).idempotency_key)
    assert(first ~= call('games.propose', 3).idempotency_key and first ~= call('kv.set').idempotency_key)
end)

test('client credentials, ID lookup, fractional scores, company roles and image IDs', function()
    replies = {[[{"status":200,"body":[{"id":42,"name":"Portal 2","summary":"Short","storyline":"Story","aggregated_rating":91.25,"total_rating":92.5,"first_release_date":1234567890,"genres":[{"name":"Puzzle"}],"themes":[{"name":"Sci-fi"}],"platforms":[{"name":"PC"}],"involved_companies":[{"developer":true,"company":{"name":"Dev"}},{"publisher":true,"company":{"name":"Pub"}}],"cover":{"image_id":"co1"},"artworks":[{"image_id":"ar2"}],"screenshots":[null,{"image_id":"sc3"},{"image_id":"../x"},{"url":"https://evil.com/x"}]}]}]]}
    local result = decode(job_run(request))
    assert(result.cached and result.imported == 3)
    local auth = call('auth.request')
    assert(auth.provider == 'twitch' and auth.grant_type == 'client_credentials' and auth.interactive == false)
    local post = call('http.request')
    assert(post.url == 'https://api.igdb.com/v4/games' and post.method == 'POST')
    assert(post.headers['Client-ID'] == 'example' and post.headers.Authorization == 'Bearer synthetic')
    assert(post.body:find('where id = 42;', 1, true))
    local data = call('games.propose').metadata
    assert(data.summary == 'Short' and data.storyline == 'Story' and data.first_release_date == 1234567890)
    assert(data.aggregated_rating == 91.25 and data.total_rating == 92.5)
    assert(data.developers[1] == 'Dev' and data.publishers[1] == 'Pub')
    assert(data.genres[1] == 'Puzzle' and data.platforms[1] == 'PC' and data.themes[1] == 'Sci-fi')
    assert(call('media.import').url == 'https://images.igdb.com/igdb/image/upload/t_cover_big/co1.jpg')
    assert(call('media.import', 2).url:find('/t_1080p/ar2.jpg', 1, true) and call('media.import', 3).kind == 'screenshot')
    for _, method in ipairs({'kv.set', 'games.propose', 'jobs.progress', 'media.import'}) do
        for _, raw in ipairs(calls[method]) do assert(not raw:find('synthetic')) end
    end
end)

test('user token mode escapes quotes and backslashes and removes query controls', function()
    settings = {grant_type = 'user_token', client_id = 'client1'}
    auth_reply = '{"token":"synthetic"}'
    replies = {[[{"status":200,"body":[{"id":42,"name":"A B C"}]}]]}
    local result = decode(action_invoke([[{"game_id":7,"action":"igdb-metadata.refresh","title":"A\";B\\\nC"}]]))
    assert(result.ok and call('auth.request').grant_type == 'user_token')
    local post = call('http.request')
    assert(post.headers['Client-ID'] == 'client1')
    assert(post.body:find([[search "A\";B\\ C"; limit 5;]], 1, true))
end)

test('missing or unsafe credentials never enter an HTTP header', function()
    denied = 'auth.request'
    rejected('auth_required')
    denied = nil
    auth_reply = [[{"access_token":"bad\r\nInjected: value","client_id":"example"}]]
    rejected('auth_required')
    assert(not calls['http.request'])
end)

test('null title falls back to library, ambiguous or different IDs never win', function()
    replies = {[[{"status":200,"body":[{"id":1,"name":"Portal 2"},{"id":42,"name":"Portal 2"}]}]], small}
    rejected('no_match', '{"game_id":7,"title":null}')
    assert(call('games.query').game_id == 7)
    rejected('no_match', '{"game_id":7,"igdb_id":1}')
end)

if not sandbox_runner then
    for i = 1, #cases do run_case(i) end
    print('igdb-metadata: ' .. #cases .. ' passed')
end
return #cases
