-- Run after src/main.lua in the same chunk (no file access in the sandbox).
local passed = 0
local calls, response, denied, cache
local portal = [[{"status_code":200,"body":"{\"data\":[{\"game_id\":42,\"game_name\":\"Portal 2\",\"comp_main\":3600,\"comp_plus\":7200,\"comp_100\":10800}]}"}]]
local request = '{"game_id":7,"title":"Portal 2","job_id":8}'
local slot = '{"slot":"details.hltb","game_id":7}'

function host_call(method, raw)
    local p = decode(raw)
    calls[method] = calls[method] or {}
    local list = calls[method]
    list[#list + 1] = p
    if denied == method then error('broker rejected request') end
    if method == 'http.request' then return response end
    if method == 'games.query' then return '{"games":[{"id":7,"name":"Portal 2"}]}' end
    if method == 'kv.set' then cache = p.value end
    if method == 'kv.get' then return encode({value = cache}) end
    return '{"ok":true,"error":null}'
end

local function test(name, fn)
    calls, response, denied, cache = {}, portal, nil, nil
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

local function rejected(reason)
    local result = decode(metadata_resolve(request))
    assert(not result.ok and result.error == reason)
    assert(not calls['hltb.upsert'] and not calls['kv.set'])
    assert(calls['jobs.progress'][2].status == reason)
end

test('handshake, inert sync and shutdown', function()
    assert(decode(initialize('{}')).protocol == 1)
    assert(library_sync('{}') == 'null' and decode(shutdown('{}')).ok)
end)

test('normalize trademarks, punctuation, edition suffixes and encode the query', function()
    for _, suffix in ipairs({'GOTY', 'Definitive Edition', 'Game of the Year Edition'}) do
        local raw = '{"game_id":7,"title":"  PORTAL™®:  2 - ' .. suffix .. '!"}'
        assert(decode(metadata_resolve(raw)).ok)
    end
    for _, http in ipairs(calls['http.request']) do
        assert(http.url == 'https://howlongtobeat.com/search?q=portal%202')
    end
end)

test('parse escaped search JSON, write seconds, cache mapping and report progress', function()
    assert(decode(job_run(request)).cached)
    local write = calls['hltb.upsert'][1]
    assert(write.game_id == 7 and write.hltb_id == '42' and write.url == 'https://howlongtobeat.com/game/42')
    assert(write.main_story_s == 3600 and write.main_extra_s == 7200 and write.completionist_s == 10800)
    assert(#write.idempotency_key > 0 and #calls['kv.set'][1].idempotency_key > 0)
    assert(cache.title == 'portal 2' and cache.summary.game_id == 7)
    local events = calls['jobs.progress']
    assert(events[1].job_id == 8 and events[1].percent == 0 and events[2].percent == 100)
end)

test('broker byte-vector bodies decode as UTF-8 JSON, never as code', function()
    local json = [[{"data":[{"game_name":"Portal 2","game_id":42,"comp_plus":333}]}]]
    local bytes = {}
    for i = 1, #json do bytes[i] = json:byte(i) end
    response = encode({status_code = 200, body = bytes})
    assert(decode(metadata_resolve(request)).ok)
    assert(calls['hltb.upsert'][1].main_extra_s == 333)
end)

test('refresh action resolves an ID via games.query and retries use stable keys', function()
    assert(decode(action_invoke('{"action":"hltb.refresh","game_id":7}')).ok)
    assert(calls['games.query'][1].game_id == 7)
    metadata_resolve(request)
    local writes = calls['hltb.upsert']
    assert(writes[1].idempotency_key == writes[2].idempotency_key)
end)

test('unknown action and blank title cannot start a request', function()
    assert(not decode(action_invoke('{"action":"other"}')).ok)
    assert(not decode(metadata_resolve('{"game_id":1,"title":"™!!"}')).ok)
    assert(not decode(metadata_resolve('{"game_id":1,"game":{"id":2,"name":"Portal 2"}}')).ok)
    assert(not calls['http.request'])
end)

test('accept one typo but prefer an exact escaped Unicode match', function()
    response = [[{"status_code":200,"body":{"data":[{"game_name":"Portall 2","game_id":1,"comp_main":9}]}}]]
    assert(decode(metadata_resolve(request)).hltb_id == '1')
    response = [[{"status_code":200,"body":{"data":[{"game_name":"Portall 2","game_id":1,"comp_main":9},{"game_name":"Portal\u2122 2","game_id":2,"comp_main":15}]}}]]
    assert(decode(metadata_resolve(request)).hltb_id == '2')
end)

test('reject sequels, partial titles and unrelated games', function()
    response = [[{"status_code":200,"body":{"data":[{"game_name":"Portal 3","game_id":3,"comp_main":9},{"game_name":"Portal","game_id":1,"comp_main":12},{"game_name":"Portal 2 DLC","game_id":2,"comp_main":18}]}}]]
    rejected('no_match')
end)

test('ambiguous candidates do not overwrite existing data', function()
    response = [[{"status_code":200,"body":{"data":[{"game_name":"Portal 2","game_id":1,"comp_main":9},{"game_name":"Portal 2","game_id":2,"comp_main":18}]}}]]
    rejected('no_match')
end)

test('empty or invalid durations collapse without writing', function()
    response = [[{"status_code":200,"body":{"data":[{"game_name":"Portal 2","game_id":42,"comp_main":-1,"comp_plus":0,"comp_100":null}]}}]]
    rejected('no_durations')
    assert(ui_resolve(slot) == 'null')
end)

test('cached summary includes renderer entries without a second HTTP call', function()
    metadata_resolve(request)
    local ui = decode(ui_resolve(slot))
    local data = ui.payload
    assert(ui.component == 'duration-summary' and ui.slot == 'details.hltb')
    assert(data.main_story_s == 3600 and data.main_extra_s == 7200 and data.completionist_s == 10800)
    assert(data.hltb_id == '42' and data.url == 'https://howlongtobeat.com/game/42')
    assert(#data.entries == 3 and data.entries[2].seconds == 7200 and #calls['http.request'] == 1)
    assert(ui_resolve('{"slot":"details.hltb","game_id":8}') == 'null')
end)

test('null title and summary fall back to the library and cache', function()
    assert(decode(metadata_resolve('{"game_id":7,"title":null}')).cached)
    assert(calls['games.query'][1].game_id == 7)
    local ui = decode(ui_resolve('{"slot":"details.hltb","game_id":7,"hltb":null}'))
    assert(calls['kv.get'][1].key == 'hltb:7' and ui.payload.main_story_s == 3600)
end)

test('partial summary from Core only renders available times', function()
    local ui = decode(ui_resolve('{"slot":"details.hltb","hltb":{"hltb_id":"42","main_extra_s":300}}'))
    assert(#ui.payload.entries == 1 and ui.payload.entries[1].seconds == 300 and not next(calls))
end)

test('context action and settings are declarative and offline', function()
    local ui = decode(ui_resolve('{"slot":"game.context_actions"}'))
    assert(ui.payload.actions[1].id == 'hltb.refresh')
    assert(decode(ui_resolve('{"slot":"settings.hltb"}')).payload.rows[1].value == 'howlongtobeat.com')
    assert(not next(calls))
end)

test('429 is reported without retry', function()
    response = '{"status_code":429}'
    rejected('rate_limited')
    assert(#calls['http.request'] == 1)
end)

test('malformed provider JSON is not a successful lookup', function()
    response = [[{"status_code":200,"body":"{\"data\":[] trailing}"}]]
    rejected('invalid_response')
end)

test('a null field still counts as a duplicate key', function()
    response = [[{"status_code":200,"body":"{\"data\":null,\"data\":[]}"}]]
    rejected('invalid_response')
end)

test('broker failures cannot result in a cached false success', function()
    denied = 'http.request'
    rejected('request_failed')
    denied = 'hltb.upsert'
    assert(decode(metadata_resolve(request)).error == 'upsert_failed' and not calls['kv.set'])
    denied = 'kv.set'
    local result = decode(metadata_resolve(request))
    assert(result.ok and not result.cached)
end)

print('hltb: ' .. passed .. ' passed')
