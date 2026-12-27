-- Run after src/main.lua in the same chunk (no file access in the sandbox).
-- run_test(n) runs one test, so each gets a full step budget like a real call.
local tests, passed, calls, store, media, denied, custom_reply, made = {}, 0

function host_call(method, raw)
    local p = decode(raw)
    calls[method] = calls[method] or {}
    table.insert(calls[method], p)
    if denied and denied(method, p) then error('rejected') end
    if custom_reply then
        local override = custom_reply(method, p)
        if override ~= nil then return override end
    end
    if method == 'kv.get' then return encode({value = store[p.key]}) end
    if method == 'kv.set' then store[p.key] = p.value end
    if method == 'games.query' then return '{"games":[{"id":7,"media":' .. media .. '}]}' end
    if method == 'media.transform' then return made or encode({handle = 'h1', width = p.width, height = p.height}) end
    return '{"ok":true}'
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    calls, store, denied, custom_reply, made = {}, {}, nil, nil, nil
    media = [=[[{"id":1,"role":"cover","width":660,"height":930,"mime":"image/jpeg"},
        {"id":2,"role":"background","width":1920,"height":1080,"mime":"image/png"},{"id":3,"role":"icon"},
        {"id":4,"role":"logo"},{"id":5,"role":"background","width":2560,"height":1440},
        {"id":6,"role":"background"},{"id":8,"role":"background"}]]=]
    tests[n][2]()
    assert(not calls['http.request'] and not calls['tool.run'] and not calls['launch.request'])
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

local function act(action, extra)
    local p = {action = 'media-tools.' .. action, game_id = 7}
    for k, v in pairs(extra or {}) do p[k] = v end
    return decode(action_invoke(encode(p)))
end

local function run_last()
    local queue = calls['jobs.enqueue']
    return decode(job_run(encode(queue[#queue])))
end

test('a click checks the source and queues, the job converts and imports', function()
    assert(decode(initialize('{}')).protocol == 1 and library_sync('{}') == 'null' and decode(shutdown('{}')).ok)
    assert(act('optimize_cover').queued and not calls['media.transform'])
    assert(calls['jobs.enqueue'][1].priority == 'background' and run_last().status == 'imported')
    local convert, import = calls['media.transform'][1], calls['media.import'][1]
    assert(convert.width == 600 and convert.height == 900 and convert.format == 'webp' and convert.quality == 85)
    assert(import.handle == 'h1' and import.role == 'cover' and import.replace_policy == 'atomic_new_file')
    assert(#convert.idempotency_key > 0 and convert.idempotency_key ~= import.idempotency_key)
end)

test('hero, icon and splash presets keep the original background', function()
    for i, name in ipairs({'hero', 'icon', 'splash'}) do
        assert(act('optimize_' .. name).ok and run_last().ok)
        assert(calls['media.import'][i].role == name)
    end
    local list = calls['media.transform']
    assert(list[1].width == 1920 and list[1].height == 620 and list[1].overlay_media_id == nil)
    assert(list[2].format == 'png' and list[2].width == 256 and list[2].quality == nil)
    assert(list[3].height == 1080 and list[3].overlay_media_id == 4)
end)

test('reject wrong shapes, tiny, unsupported and missing sources before queueing', function()
    local cases = {{'"width":460,"height":215', 'aspect_mismatch'}, {'"width":200,"height":300', 'too_small'},
        {'"width":0,"height":900', 'invalid_dimensions'}, {'"width":600', 'invalid_dimensions'},
        {'"mime":"image/svg+xml"', 'unsupported_format'}}
    for _, case in ipairs(cases) do
        media = '[{"id":1,"role":"cover",' .. case[1] .. '}]'
        assert(act('optimize_cover').error == case[2], case[2])
    end
    assert(act('optimize_icon').error == 'missing_source' and act('optimize_x').error == 'unknown_preset')
    assert(not calls['jobs.enqueue'])
end)

test('an exact match is left alone', function()
    media = '[{"id":1,"role":"cover","width":600,"height":900,"mime":"image/webp"}]'
    act('optimize_cover')
    assert(run_last().status == 'already_optimal' and not calls['media.transform'])
end)

test('unconfirmed, 404, null or failed conversions/writes never succeed', function()
    act('optimize_cover')
    made = '{"handle":"h1","width":600,"height":899}'
    assert(run_last().error == 'unverified_result')
    made = '{"handle":""}'
    assert(run_last().error == 'transform_failed' and not calls['media.import'])
    made = '{"handle":"h1","width":600,"height":900,"success":false}'
    assert(run_last().error == 'transform_failed' and not calls['media.import'])
    made = '{"handle":"h1","width":600,"height":900,"stored":false}'
    assert(run_last().error == 'transform_failed' and not calls['media.import'])
    made, denied = nil, function(method) return method == 'media.import' end
    assert(run_last().error == 'import_failed')
    denied = nil
    for _, bad_reply in ipairs({'{"status_code":404}', 'null', '{"id":false}',
        '{"id":0,"accepted":false,"imported":false}', '{"ok":true,"imported":false}',
        '{"game_id":7}', '{"game_id":7,"success":false}', '{"ok":true,"stored":false}'}) do
        custom_reply = function(method)
            if method == 'media.import' then return bad_reply end
        end
        assert(run_last().error == 'import_failed', bad_reply)
    end
    custom_reply = function(method)
        if method == 'kv.set' then return '{"ok":true,"stored":false}' end
    end
    assert(act('configure', {format = 'png'}).error == 'state_failed')
    custom_reply = function(method, p)
        if method == 'kv.set' then store[p.key] = p.value return '{"stored":true}' end
    end
    assert(act('configure', {format = 'png'}).ok)
end)

test('format settings are validated and every change is a new write', function()
    assert(act('configure', {format = 'png'}).ok and act('configure', {format = 'webp', quality = 70}).ok)
    assert(act('configure', {format = 'png', quality = 70}).ok)
    local writes = calls['kv.set']
    assert(writes[1].idempotency_key ~= writes[3].idempotency_key)
    assert(act('configure', {format = 'bmp'}).error == 'invalid_setting' and act('configure', {quality = 101}).error)
    act('optimize_cover')
    run_last()
    assert(calls['media.transform'][1].format == 'png' and calls['media.transform'][1].quality == nil)
end)

test('shuffle shows every background once per cycle', function()
    assert(act('set_rotation', {media_ids = {2, 5, 6, 8}, order = 'shuffle'}).images == 4)
    local shown = {}
    for _ = 1, 4 do
        assert(decode(metadata_resolve('{"event":"game.played","game_id":7}')).queued)
        shown[run_last().media_id] = true
    end
    assert(shown[2] and shown[5] and shown[6] and shown[8])
    local list = calls['media.import']
    assert(list[1].role == 'background' and list[1].idempotency_key ~= list[2].idempotency_key)
end)

test('a repeated rotation job does not skip an image', function()
    act('set_rotation', {media_ids = {2, 5}, trigger = 'manual'})
    assert(metadata_resolve('{"event":"game.played","game_id":7}') == 'null')
    assert(act('rotate').queued and run_last().media_id == 2)
    assert(run_last().status == 'superseded' and #calls['media.import'] == 1)
end)

test('rotation passes over a deleted or refused image and fails when all are gone', function()
    act('set_rotation', {media_ids = {2, 5}})
    act('rotate')
    denied = function(method, p) return method == 'media.import' and p.media_id == 2 end
    assert(run_last().media_id == 5)
    denied = function(method) return method == 'media.import' end
    act('rotate')
    assert(run_last().error == 'import_failed')
end)

test('playlists enforce artwork-only entries and re-verify eligibility on rotate', function()
    media = [=[[{"id":2,"role":"background","width":1920,"height":1080,"mime":"image/png"},
        {"id":5,"role":"screenshot","width":1920,"height":1080,"mime":"image/webp"},
        {"id":6,"mime":"image/jpeg","width":1920,"height":1080},
        {"id":9,"role":"trailer"},
        {"id":10,"role":"soundtrack"},
        {"id":11,"role":"background","mime":"application/octet-stream"},
        {"id":12,"role":"other"}]]=]
    -- Reject trailer, soundtrack, unknown MIME, and unknown role without image MIME!
    for _, bad_id in ipairs({9, 10, 11, 12}) do
        assert(act('set_rotation', {media_ids = {2, bad_id}}).error == 'invalid_playlist', 'bad id ' .. bad_id)
    end
    -- Accept eligible artwork role and positively verified image MIME!
    assert(act('set_rotation', {media_ids = {2, 5, 6}}).images == 3)
    -- Now mutate Core media so id=2 becomes a trailer before rotate executes!
    media = [=[[{"id":2,"role":"trailer","mime":"video/mp4"},
        {"id":5,"role":"screenshot","width":1920,"height":1080,"mime":"image/webp"},
        {"id":6,"mime":"image/jpeg","width":1920,"height":1080}]]=]
    assert(act('rotate').queued)
    local res = run_last()
    assert(res.ok and res.media_id == 5 and res.skipped == 1)
    assert(#calls['media.import'] == 1 and calls['media.import'][1].media_id == 5)
end)

test('playlists only accept distinct usable images of the game', function()
    for _, ids in ipairs({{2}, {2, 2}, {2, 99}, {2, 'x'}}) do
        assert(act('set_rotation', {media_ids = ids}).error == 'invalid_playlist')
    end
    assert(act('set_rotation', {media_ids = {2, 5}, order = 'random'}).error == 'invalid_rule')
    assert(act('rotate').error == 'no_rotation' and metadata_resolve('{"game_id":7}') == 'null')
    act('set_rotation', {media_ids = {2, 5}})
    assert(#decode(ui_resolve('{"slot":"game.context_actions","game_id":7}')).payload.actions == 5)
    act('set_rotation', {clear = true})
    assert(#decode(ui_resolve('{"slot":"game.context_actions","game_id":7}')).payload.actions == 4)
    assert(decode(ui_resolve('{"slot":"settings.media-tools"}')).payload.rows[1].value == 'WebP, quality 85')
end)

-- Plain Lua has io and no step budget, so it can run the whole suite at once.
if io then
    for n in ipairs(tests) do run_test(n) end
    print('media-tools: ' .. passed .. ' passed')
end
