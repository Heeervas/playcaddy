local request = '{"game_id":7,"steam_appid":42}'
local cargo = '{"status":200,"body":{"cargoquery":[{"title":{"Page":"Portal 2"}}]}}'
local small = [[{"status":200,"body":{"parse":{"title":"Portal 2","wikitext":{"*":"|HDR = true\n"}}}}]]
-- Concatenate with src/main.lua. The fixture broker handles JSON strings only.
local cases = {}
local calls, replies, cache, denied
local function test(name, fn)
    cases[#cases + 1] = {name = name, run = fn}
end

-- Blood gives each invocation its own instruction budget.
function run_case(i)
    calls, replies, cache, denied = {}, {}, nil, nil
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
    if method == 'kv.set' then cache = decode(raw).value end
    if method == 'kv.get' then return encode({value = cache}) end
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
    assert(item.id == 'pcgamingwiki-metadata.refresh' and item.label == 'Refresh PCGamingWiki metadata')
    assert(decode(ui_resolve('{"slot":"settings.pcgamingwiki-metadata"}')).component == 'metadata-rows')
    assert(ui_resolve('{"slot":"other"}') == 'null')
    assert(not decode(action_invoke('{"action":"unknown"}')).ok and not next(calls))
end)

test('reject mismatched library identity and unsafe provider IDs before network access', function()
    rejected('invalid_game', '{"game_id":7,"game":{"id":2}}')
    rejected('invalid_id', '{"game_id":7,"steam_appid":"1;limit 500"}')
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
    denied, replies = 'games.propose', {cargo, small}
    assert(decode(metadata_resolve(request)).error == 'proposal_failed')
    assert(not calls['kv.set'] and not calls['media.import'])
end)

test('same write replays the same key; changed metadata produces a different key', function()
    replies = {cargo, small, cargo, small, cargo, (small:gsub('true', 'false'))}
    for i = 1, 3 do assert(decode(metadata_resolve(request)).ok) end
    local first = call('games.propose').idempotency_key
    local hex = first:match('^pcgamingwiki%-metadata:games%.propose:%d+:(%x+)$')
    assert(hex and #hex == 16)
    assert(first == call('games.propose', 2).idempotency_key)
    assert(first ~= call('games.propose', 3).idempotency_key and first ~= call('kv.set').idempotency_key)
end)

test('Cargo AppID lookup, technical template fields and offline cache badges', function()
    replies = {cargo, [[{"status":200,"body":{"parse":{"title":"Portal 2","wikitext":{"*":"{{Video\n| HDR = true\n|ultrawidescreen = yes\n| 120+ FPS = native\n|controller support = true\n{{Save game cloud syncing\n|gog galaxy = true\n|DRM = Steam\n|engine = Source\n|direct3d versions = 9, 11\n|vulkan = true\n}}"}}}}]]}
    local slot = '{"slot":"game.badges","game_id":7}'
    assert(ui_resolve(slot) == 'null')
    assert(decode(job_run(request)).cached)
    assert(call('http.request').url:find('Steam_AppID%20HOLDS%20%2742%27', 1, true))
    assert(call('http.request', 2).url:find('page=Portal%202', 1, true))
    local data = call('games.propose').metadata
    assert(data.links[1].url == 'https://www.pcgamingwiki.com/wiki/Portal_2')
    assert(data.engine == 'Source' and data.drm == 'Steam' and #data.tags == 9)
    assert(table.concat(data.features, ',') == 'HDR,Ultrawide,120+ FPS,Controller support,Cloud Saves,DirectX,Vulkan')
    local ui = decode(ui_resolve(slot))
    assert(ui.component == 'badges' and #ui.payload.badges == 4 and ui.payload.badges[1].label == 'HDR')
    assert(ui_resolve('{"slot":"game.badges","game_id":8}') == 'null' and #calls['http.request'] == 2)
end)

test('normalized library title only matches exact page and false features yield no badges', function()
    replies = {[[{"status":200,"body":{"query":{"search":[{"title":"Portal"},{"title":"Portal™ 2"}]}}}]],
        [[{"status":200,"body":{"parse":{"title":"Portal 2","wikitext":"|HDR = false\n|ultrawide=unknown\n|gog galaxy = true"}}}]]}
    local result = decode(action_invoke('{"game_id":7,"title":null,"action":"pcgamingwiki-metadata.refresh"}'))
    assert(result.ok and call('games.query').game_id == 7)
    assert(call('http.request').url:find('srsearch=portal%202', 1, true))
    assert(not call('games.propose').metadata.features and ui_resolve('{"slot":"game.badges","game_id":7}') == 'null')
end)

test('multiple pages and secondary request failures do not replace cache', function()
    replies = {[[{"status":200,"body":{"cargoquery":[{"title":{"Page":"One"}},{"title":{"Page":"Two"}}]}}]], cargo, '{"status":429}'}
    rejected('no_match')
    rejected('rate_limited')
end)

local function wiki(source)
    replies = {cargo, encode({status = 200, body = {parse = {title = 'Portal 2', wikitext = source}}})}
    assert(decode(metadata_resolve(request)).ok)
    return call('games.propose').metadata
end

test('empty wiki markup cannot create technical features or tags', function()
    local data = wiki('|direct3d versions = [[]]\n|vulkan versions = {}\n|engine = [[ ]]\n|drm = {}')
    assert(not data.features and not data.tags and not data.engine and not data.drm)
end)

test('inline Steam cloud parameter and closing braces on value lines', function()
    local data = wiki('{{Save game cloud syncing |steam = true}}\n{{Video\n|HDR = yes }}  ')
    assert(table.concat(data.features, ',') == 'HDR,Cloud Saves')
end)

test('closing a cloud template ends provider remapping', function()
    local data = wiki('{{Save game cloud syncing\n|steam = false}}\n|gog galaxy = true')
    assert(not data.features)
end)

if not sandbox_runner then
    for i = 1, #cases do run_case(i) end
    print('pcgamingwiki-metadata: ' .. #cases .. ' passed')
end
return #cases
