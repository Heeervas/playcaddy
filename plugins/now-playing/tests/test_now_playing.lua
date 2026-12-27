-- Concatenate after src/main.lua. Each case can also run as one Blood VM call.
local cache, files, keys, denied
local function reset()
    cache, files, keys, denied = nil, {}, {}, nil
    initialize('{}')
end

function host_call(method, raw)
    local p = decode(raw)
    if method == denied then return '{"ok":false}' end
    if method == 'kv.get' and p.key == 'recent' then return encode({value = cache}) end
    assert(#p.idempotency_key < 64)
    keys[method] = p.idempotency_key
    if method == 'fs.write' then
        assert(p.atomic and p.scope == 'now-playing')
        files[p.path] = p.content
    elseif method == 'kv.set' and p.key == 'recent' then
        cache = p.value
    else
        error('unexpected call')
    end
    return '{"ok":true,"error":null}'
end

local start = [[{"event":"game.started","game_id":7,"session_id":11,"title":"  Game\n\"One\" \\ \u2605  ","game":null}]]
local stop = [[{"event":"game.session_ended","game_id":7,"session_id":11}]]

function test_protocol()
    reset()
    assert(decode(initialize('{}')).protocol == 1 and decode(shutdown()).ok)
    assert(metadata_resolve('{}') == 'null' and library_sync('{}') == 'null')
    assert(decode(action_invoke('{}')).error == 'unknown_action')
    assert(decode(ui_resolve('{"slot":"settings.now-playing"}')).payload.rows[1].value == 'On')
    assert(not decode(job_run('{"event":"game.started","game_id":1,"game":{"id":2}}')).ok)
    assert(not cache and not next(files))
    return true
end

function test_invalid_input()
    reset()
    local raw = '{"event":"game.started","game_id":7,"game":{"id":false,"name":"Game"}}'
    assert(decode(job_run(raw)).error == 'invalid_game' and not cache and not next(files))
    for _, value in ipairs({'false', '"bad"', '42'}) do
        assert(not pcall(initialize, '{"privacy_mode":false,"settings":' .. value .. '}'))
    end
    assert(decode(ui_resolve('{"slot":"settings.now-playing"}')).payload.rows[1].value == 'On')
    return true
end

function test_plain_title()
    reset()
    local title = '> <b>Play</b> JaVaScRiPt: One VbScRiPt: Two DaTa:TeXt/HtMl Three <'
    assert(decode(job_run(encode({event = 'game.started', game_id = 7, title = title}))).playing)
    local expected = 'Play One Two Three'
    assert(files['status.txt'] == expected and decode(files['status.json']).title == expected)
    assert(cache.recent[1].title == expected)
    return true
end

function test_projection()
    reset()
    assert(decode(library_sync(start)).playing)
    local data = decode(files['status.json'])
    assert(data.playing and data.game_id == 7 and data.title == 'Game "One" \\ ★')
    assert(files['status.txt'] == data.title and cache.recent[1].title == data.title)
    local key = keys['kv.set']
    assert(not key:find('Game'))
    assert(job_run('{"event":"game.session_ended","game_id":7,"session_id":9}') == 'null')
    assert(files['status.txt'] == data.title)
    assert(not decode(job_run(stop)).playing and files['status.txt'] == '')
    assert(not decode(files['status.json']).title and #cache.recent == 1 and not cache.active)
    assert(decode(job_run(start)).playing and keys['kv.set'] ~= key and #cache.recent == 1)
    return true
end

function test_privacy()
    reset()
    assert(decode(job_run(start)).ok)
    for _, flag in ipairs({'"is_hidden":true', '"nsfw":true', '"tags":["NSFW"]'}) do
        local raw = '{"event":"game.started","game":{"id":7,"name":"Secret",' .. flag .. '}}'
        local result = decode(job_run(raw))
        assert(result.ok and not result.playing and #cache.recent == 0)
        assert(files['status.txt'] == '' and not decode(files['status.json']).game_id)
        assert(not encode(cache):find('Secret') and not encode(keys):find('Secret'))
    end
    return true
end

function test_private_session()
    reset()
    initialize('{"settings":{"privacy_mode":false}}')
    local raw = '{"event":"game.started","game_id":8,"session_id":11,"hidden":true,"title":"Opt in"}'
    assert(decode(job_run(raw)).playing)
    assert(files['status.txt'] == 'Opt in' and #cache.recent == 0)
    assert(not cache.active and not encode(cache):find('Opt in'))
    assert(job_run(stop) == 'null')
    assert(job_run('{"event":"game.session_ended","game_id":8,"session_id":9}') == 'null')
    assert(files['status.txt'] == 'Opt in' and cache.revision == 1)
    local ended = decode(job_run('{"event":"game.session_ended","game_id":8,"session_id":11}'))
    assert(ended.ok and not ended.playing and files['status.txt'] == '')
    assert(not cache.active_hash and not cache.session and #cache.recent == 0)
    return true
end

function test_limit()
    reset()
    local rows = {}
    for i = 1, 8 do rows[i] = {game_id = i + 10, title = string.rep('x', 256)} end
    cache = {recent = rows, revision = 41}
    assert(decode(job_run(start)).playing)
    assert(#cache.recent == 8 and cache.recent[1].game_id == 7 and cache.recent[8].game_id == 17)
    return true
end

function test_denial()
    reset()
    denied = 'kv.get'
    assert(decode(job_run(start)).error == 'read_failed' and not next(files))
    denied = 'fs.write'
    assert(decode(job_run(start)).error == 'projection_failed' and not cache)
    denied = 'kv.set'
    assert(decode(job_run(start)).error == 'cache_failed' and not cache)
    return true
end

function run_tests()
    local tests = {test_protocol, test_invalid_input, test_plain_title, test_projection,
        test_privacy, test_private_session, test_limit, test_denial}
    for _, check in ipairs(tests) do assert(check()) end
    print(#tests .. ' now-playing tests passed')
end
